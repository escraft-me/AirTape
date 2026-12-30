import AppKit
import AVFoundation
import CoreAudio
import IOKit

private func check(_ status: OSStatus) throws {
  if status != noErr { throw Failure(L10n.text("Core Audio \(status)，请检查系统音频录制权限及音源", "Core Audio error \(status). Check the audio source and system audio recording permission.")) }
}

private func property<T: BitwiseCopyable>(
  _ device: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T,
  scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
) throws {
  var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
  var size = UInt32(MemoryLayout<T>.size)
  try withUnsafeMutableBytes(of: &value) {
    try check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0.baseAddress!))
  }
}

struct AudioInputDevice: Identifiable, Hashable, Sendable {
  var id: String { uid }
  let uid: String
  let name: String
  let deviceID: AudioObjectID
  let isDefault: Bool
}

private let systemID = AudioObjectID(kAudioObjectSystemObject)
private func key(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
  .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
}

// The same block and queue must be used to unregister each HAL listener.
private final class HALMonitor {
  private let block: AudioObjectPropertyListenerBlock
  private let expected: Int
  private let object: AudioObjectID
  private var addresses = [AudioObjectPropertyAddress]()
  init(_ object: AudioObjectID, _ selectors: [AudioObjectPropertySelector],
    changed: @escaping @MainActor @Sendable () -> Void) {
    expected = selectors.count
    self.object = object
    block = { _, _ in Task { @MainActor in changed() } }
    for selector in selectors {
      var address = key(selector)
      if AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr {
        addresses.append(address)
      }
    }
  }
  var complete: Bool { addresses.count == expected }
  deinit {
    for var address in addresses {
      AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
    }
  }
}

@MainActor
final class AudioCaptureEngine {
  private static func deviceIDs() -> [AudioObjectID] {
    var address = key(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(systemID, &address, 0, nil, &size) == noErr, size > 0
    else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
    guard !ids.isEmpty,
      ids.withUnsafeMutableBytes({
        AudioObjectGetPropertyData(systemID, &address, 0, nil, &size, $0.baseAddress!)
      }) == noErr
    else { return [] }
    return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
  }

  static func listInputDevices() -> [AudioInputDevice] {
    let ids = deviceIDs()
    var current: AudioObjectID = 0
    try? property(systemID, kAudioHardwarePropertyDefaultInputDevice, &current)
    return ids.compactMap { id in
      var config = key(kAudioDevicePropertyStreamConfiguration)
      config.mScope = kAudioDevicePropertyScopeInput
      var bytes: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(id, &config, 0, nil, &bytes) == noErr,
        bytes >= MemoryLayout<AudioBufferList>.size
      else { return nil }
      let storage = UnsafeMutableRawPointer.allocate(
        byteCount: Int(bytes), alignment: MemoryLayout<AudioBufferList>.alignment)
      defer { storage.deallocate() }
      guard AudioObjectGetPropertyData(id, &config, 0, nil, &bytes, storage) == noErr else {
        return nil
      }
      let buffers = UnsafeMutableAudioBufferListPointer(
        storage.assumingMemoryBound(to: AudioBufferList.self))
      guard buffers.contains(where: { $0.mNumberChannels > 0 }) else { return nil }
      func string(_ selector: AudioObjectPropertySelector) -> String? {
        var value: Unmanaged<CFString>?
        try? property(id, selector, &value)
        return value?.takeRetainedValue() as String?
      }
      guard let uid = string(kAudioDevicePropertyDeviceUID), !uid.isEmpty,
        let name = string(kAudioObjectPropertyName)
      else { return nil }
      return AudioInputDevice(uid: uid, name: name, deviceID: id, isDefault: current == id)
    }
  }
  private var monitor: HALMonitor?
  private(set) var selectedUID = ""

  func switchMicrophone(to uid: String) {
    DiagLog.shared.write("Mic selection changed")
    selectedUID = uid
    guard micEnabled else { return }
    retry?.cancel()
    retry = nil
    fallback = nil
    connect()
  }

  private var connected: AudioObjectID?
  private var generation = 0
  private enum MicFallback {
    case unavailable(String), disconnected(String)
  }
  private var fallback: MicFallback?
  var notice: String {
    switch fallback {
    case .unavailable(let name):
      L10n.text("目标麦克风不可用，已回退到默认麦克风 ", "Microphone unavailable. Using the default microphone: ") + name
    case .disconnected(let name):
      L10n.text("所选麦克风未连接，正在使用 ", "Selected microphone disconnected. Using ") + name
    case nil: ""
    }
  }
  func observeInputs(_ changed: @escaping @MainActor @Sendable () -> Void) {
    monitor = HALMonitor(systemID, [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices]) { [weak self] in
      if let self, micEnabled, target()?.deviceID != connected {
        DiagLog.shared.write("Input route changed")
        reconnect()
      }
      changed()
    }
  }
  private func target() -> AudioInputDevice? {
    Self.resolve(Self.listInputDevices(), selectedUID: selectedUID)
  }
  nonisolated static func resolve(_ devices: [AudioInputDevice], selectedUID: String)
    -> AudioInputDevice?
  {
    return devices.first { $0.uid == selectedUID } ?? devices.first { $0.isDefault }
  }
  private var micEnabled = false
  private var tap: AudioObjectID = 0
  private var device: AudioObjectID = 0
  private var proc: AudioDeviceIOProcID?
  private var playbackClient: AVAudioEngine?
  private let microphone = MicSession()
  private(set) var boundMicUID: String?
  private(set) var boundMicName: String?
  private var retry: Task<Void, Never>?
  private var writer: RecordingWriter?
  private(set) var micOffline = false

  private func process(_ pid: pid_t) throws -> AudioObjectID {
    var pid = pid
    var id: AudioObjectID = 0
    var size: UInt32 = 4
    var key = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    try check(AudioObjectGetPropertyData(1, &key, 4, &pid, &size, &id))
    guard id != 0 else { throw Failure(L10n.text("请先让所选应用播放声音", "Start playing audio in the selected app first.")) }
    return id
  }

  func start(_ sink: RecordingWriter, system: Bool = true, pid: pid_t? = nil, mic: Bool, micDeviceUID: String? = nil) throws {
    guard system || mic else { throw Failure(L10n.text("请至少开启一个音源", "Enable at least one audio source")) }
    writer = sink
    targetPID = pid
    do {
      if system {
        systemActive = true
        try connectSystemTap()
      }
      if mic {
        selectedUID = micDeviceUID ?? ""
        micEnabled = true
        if monitor == nil { observeInputs {} }
        connect()
      }
    } catch {
      stop()
      throw error
    }
  }
  private var targetPID: pid_t?
  private var systemActive = false
  private(set) var systemOffline = false
  private var selectedAppQuit = false
  var systemNotice: String {
    selectedAppQuit ? L10n.text("所选应用已退出，系统音暂停", "The selected app quit. System audio is paused.") : ""
  }
  private var systemGeneration = 0
  private var boundOutputDeviceID: AudioObjectID = 0
  private var boundOutputUID = ""
  private var boundSampleRate: Double = 0
  private var outputMonitor: HALMonitor?
  private var rateMonitor: HALMonitor?
  private var systemRetry: Task<Void, Never>?

  nonisolated static func shouldReconnectSystem(
    boundUID: String, boundRate: Double, currentUID: String?, currentRate: Double?
  ) -> Bool {
    currentUID != boundUID || currentRate != boundRate
  }

  private func currentOutput() -> (id: AudioObjectID, uid: String, rate: Double)? {
    var id: AudioObjectID = 0
    var value: Unmanaged<CFString>?
    var rate = 0.0
    do {
      try property(systemID, kAudioHardwarePropertyDefaultOutputDevice, &id)
      guard id != 0, Self.deviceIDs().contains(id) else { return nil }
      try property(id, kAudioDevicePropertyNominalSampleRate, &rate)
      try property(id, kAudioDevicePropertyDeviceUID, &value)
      guard let uid = value?.takeRetainedValue() as String?, !uid.isEmpty, rate > 0 else { return nil }
      return (id, uid, rate)
    } catch { return nil }
  }

  private func checkSystemOutput() {
    // Creating our own aggregate also fires a devices notification.
    let output = currentOutput()
    if output?.id != boundOutputDeviceID || Self.shouldReconnectSystem(
      boundUID: boundOutputUID, boundRate: boundSampleRate,
      currentUID: output?.uid, currentRate: output?.rate)
    {
      DiagLog.shared.write("Output changed; rebuilding system tap")
      reconnectSystemTap()
    }
  }

  private func reconnectSystemTap() {
    systemRetry?.cancel()
    guard systemActive else { return }
    systemOffline = true
    disconnectSystemTap()
    var nextGeneration = systemGeneration
    systemRetry = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(500))
      while !Task.isCancelled {
        guard let self, systemActive, systemGeneration == nextGeneration else { return }
        if let pid = targetPID, NSRunningApplication(processIdentifier: pid) == nil {
          selectedAppQuit = true
          DiagLog.shared.write("Selected app quit")
          systemOffline = false
          systemActive = false
          return
        }
        do {
          try connectSystemTap()
          return
        } catch {
          DiagLog.shared.write("System retry failed: \((error as NSError).code)")
          disconnectSystemTap()
          nextGeneration = systemGeneration
          try? await Task.sleep(for: .milliseconds(750))
        }
      }
    }
  }

  private func connectSystemTap() throws {
    guard let sink = writer else { throw Failure(L10n.text("录音已结束", "Recording has ended")) }
    let description: CATapDescription
    // Register our audio client with HAL before resolving our process object.
    let client = AVAudioEngine()
    playbackClient = client
    _ = client.outputNode
    if let pid = targetPID {
      description = CATapDescription(stereoMixdownOfProcesses: [try process(pid)])
    } else {
      let own = try process(getpid())
      description = CATapDescription(stereoGlobalTapButExcludeProcesses: [own])
    }
    description.isPrivate = true
    description.muteBehavior = .unmuted
    try check(AudioHardwareCreateProcessTap(description, &tap))
    guard let output = currentOutput() else { throw Failure(L10n.text("找不到输出设备", "No output device found")) }
    boundOutputDeviceID = output.id
    boundOutputUID = output.uid
    boundSampleRate = output.rate
    let outputUID = output.uid
    let token = systemGeneration
    let changed: @MainActor @Sendable () -> Void = { [weak self] in
      guard let self, systemActive, systemGeneration == token else { return }
      checkSystemOutput()
    }
    outputMonitor = HALMonitor(systemID, [
      kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices
    ], changed: changed)
    rateMonitor = HALMonitor(output.id, [kAudioDevicePropertyNominalSampleRate], changed: changed)
    guard outputMonitor?.complete == true, rateMonitor?.complete == true else {
      throw Failure(L10n.text("无法监听输出设备", "Unable to monitor the output device"))
    }
    let config: [String: Any] = [
      kAudioAggregateDeviceMainSubDeviceKey: outputUID,
      kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
      kAudioAggregateDeviceNameKey: "AirTape",
      kAudioAggregateDeviceUIDKey: UUID().uuidString,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceTapListKey: [
        [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
          as [String: Any]
      ],
    ]
    try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &device))
    var format = AudioStreamBasicDescription()
    try property(tap, kAudioTapPropertyFormat, &format)
    guard format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32,
      format.mSampleRate.isFinite, format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
      format.mSampleRate > 0
    else { throw Failure(L10n.text("不支持的音频格式", "Unsupported audio format")) }
    let rate = format.mSampleRate
    try check(
      AudioDeviceCreateIOProcIDWithBlock(&proc, device, DispatchQueue(label: "AirTape.tap")) {
        _, input, stamp, _, _ in
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = list.first, let data = first.mData else { return }
        let channels = max(1, Int(first.mNumberChannels))
        let source = data.assumingMemoryBound(to: Float.self)
        let right =
          list.count > 1 && list[1].mDataByteSize >= first.mDataByteSize
          ? list[1].mData?.assumingMemoryBound(to: Float.self) : nil
        let count = Int(first.mDataByteSize) / 4 / channels
        var samples = [Float](repeating: 0, count: count)
        for i in samples.indices {
          let left = source[i * channels]
          samples[i] = (left + (right?[i] ?? source[i * channels + channels - 1])) / 2
        }
        let timestamp = stamp.pointee
        let duration = AVAudioTime.hostTime(forSeconds: Double(count) / rate)
        let time = timestamp.mFlags.contains(.hostTimeValid)
          ? timestamp.mHostTime : mach_absolute_time() - duration
        sink.submit(samples, rate: rate, time: time, track: 0)
      })
    try check(AudioDeviceStart(device, proc))
    DiagLog.shared.write("System output: \(rate) Hz")
    systemOffline = false
    checkSystemOutput()
  }

  private func disconnectSystemTap() {
    systemGeneration += 1
    let resources = TapResources(output: outputMonitor, rate: rateMonitor, client: playbackClient)
    outputMonitor = nil
    rateMonitor = nil
    boundOutputDeviceID = 0
    boundOutputUID = ""
    boundSampleRate = 0
    playbackClient = nil
    let device = self.device
    let proc = self.proc
    let tap = self.tap
    self.device = 0
    self.proc = nil
    self.tap = 0
    Self.halTeardown.async {
      withExtendedLifetime(resources) {}
      Self.teardownHAL(device: device, proc: proc, tap: tap)
    }
  }

  // Transfer ownership only. Listener removal and engine destruction can both wait on HAL.
  private struct TapResources: @unchecked Sendable {
    let output: HALMonitor?
    let rate: HALMonitor?
    let client: AVAudioEngine?
  }

  private static let halTeardown = DispatchQueue(label: "AirTape.hal.teardown")

  nonisolated static func teardownHAL(device: AudioObjectID, proc: AudioDeviceIOProcID?, tap: AudioObjectID) {
    if let proc {
      AudioDeviceStop(device, proc)
      AudioDeviceDestroyIOProcID(device, proc)
    }
    if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
    if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
  }

  private func disconnect() {
    generation += 1
    connected = nil
    boundMicUID = nil
    boundMicName = nil
    microphone.stop()
  }

  private func reconnect() {
    guard micEnabled else { return }
    disconnect()
    fallback = nil
    micOffline = true
    retry?.cancel()
    retry = Task { [weak self] in
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { self?.connect() }
    }
  }

  private func connect() {
    disconnect()
    guard let sink = writer else { return }
    guard let input = target() else {
      DiagLog.shared.write("No microphone available")
      reconnect()
      return
    }
    connected = input.deviceID
    micOffline = true
    let token = generation
    let preferred = selectedUID
    microphone.start(input, sink: sink) { [weak self] result in
      guard let self, generation == token, micEnabled else { return }
      switch result {
      case let .bound(uid, name):
        boundMicUID = uid
        boundMicName = name
        micOffline = false
        if uid != input.uid {
          fallback = .unavailable(name)
        } else if !preferred.isEmpty && preferred != uid {
          fallback = .disconnected(name)
        } else {
          fallback = nil
        }
        DiagLog.shared.write("Mic bound")
        if !notice.isEmpty { DiagLog.shared.write("Using fallback microphone") }
      case let .failed(reason):
        DiagLog.shared.write("Mic error: \(reason)")
        reconnect()
      }
    }
  }

  nonisolated static func isClamshellClosed() -> Bool {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard service != 0 else { return false }
    defer { IOObjectRelease(service) }
    return IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString,
      kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
  }

  nonisolated static func clamshellWarning(micEnabled: Bool, resolvedUID: String?,
    clamshellClosed: Bool, language: ResolvedLanguage = L10n.current) -> String {
    guard micEnabled, resolvedUID == "BuiltInMicrophoneDevice", clamshellClosed else { return "" }
    return L10n.text("合盖时内置麦克风已断开。请打开屏幕或使用外接麦克风。", "The built-in microphone is disconnected while the lid is closed. Open the lid or use an external microphone.", language: language)
  }
  func stop() {
    micEnabled = false
    fallback = nil
    micOffline = false
    retry?.cancel()
    disconnect()
    systemActive = false
    systemRetry?.cancel()
    systemRetry = nil
    disconnectSystemTap()
    targetPID = nil
    systemOffline = false
    selectedAppQuit = false
    writer = nil
  }
}

// All mutable session state is confined to lifecycle. AVFoundation holds its delegate weakly.
private final class MicSession: @unchecked Sendable {
  enum Event: Sendable {
    case bound(String, String)
    case failed(String)
  }
  private let lifecycle = DispatchQueue(label: "AirTape.mic.session")
  private let samples = DispatchQueue(label: "AirTape.mic.samples")
  private var session: AVCaptureSession?
  private var receiver: MicReceiver?
  private var observer: NSObjectProtocol?

  func stop() {
    lifecycle.async { self.teardown() }
  }

  private func teardown() {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    session?.stopRunning()
    session = nil
    receiver = nil
  }

  func start(_ input: AudioInputDevice, sink: RecordingWriter,
    report: @escaping @MainActor @Sendable (Event) -> Void) {
    lifecycle.async { [self] in
      teardown()
      do {
        guard let device = AVCaptureDevice(uniqueID: input.uid) ?? AVCaptureDevice.default(for: .audio)
        else { throw Failure(L10n.text("找不到麦克风", "No microphone found")) }
        let source = try AVCaptureDeviceInput(device: device)
        let capture = AVCaptureSession()
        guard capture.canAddInput(source) else { throw Failure(L10n.text("无法添加麦克风输入", "Unable to add microphone input")) }
        capture.addInput(source)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
          AVFormatIDKey: kAudioFormatLinearPCM,
          AVLinearPCMBitDepthKey: 32,
          AVLinearPCMIsFloatKey: true,
          AVLinearPCMIsBigEndianKey: false,
          AVLinearPCMIsNonInterleaved: false,
          AVNumberOfChannelsKey: 1,
        ]
        guard capture.canAddOutput(output) else { throw Failure(L10n.text("无法添加麦克风输出", "Unable to add microphone output")) }
        let delegate = MicReceiver(sink)
        receiver = delegate
        output.setSampleBufferDelegate(delegate, queue: samples)
        capture.addOutput(output)
        session = capture
        observer = NotificationCenter.default.addObserver(
          forName: AVCaptureSession.runtimeErrorNotification, object: capture, queue: nil
        ) { notification in
          let code = (notification.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.code ?? 0
          Task { @MainActor in report(.failed("AVCaptureSession runtime error \(code)")) }
        }
        capture.startRunning()
        guard capture.isRunning else { throw Failure(L10n.text("麦克风启动失败", "Unable to start the microphone")) }
        let event = Event.bound(device.uniqueID, device.localizedName)
        Task { @MainActor in report(event) }
      } catch {
        teardown()
        let code = (error as NSError).code
        let reason = "AVCapture input \(code)"
        Task { @MainActor in report(.failed(reason)) }
      }
    }
  }
}

private final class MicReceiver: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
  private let sink: RecordingWriter
  init(_ sink: RecordingWriter) { self.sink = sink }

  func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection) {
    let arrival = mach_absolute_time()
    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    let now = CMClockGetTime(CMClockGetHostTimeClock())
    guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
      let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
      format.mFormatID == kAudioFormatLinearPCM, format.mChannelsPerFrame == 1,
      format.mBitsPerChannel == 32, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
      format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
      format.mSampleRate.isFinite, format.mSampleRate > 0 else { return }
    // Mono PCM fits the single inline AudioBuffer. Core Media owns the payload.
    var list = AudioBufferList()
    var block: CMBlockBuffer?
    guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sampleBuffer,
      bufferListSizeNeededOut: nil, bufferListOut: &list,
      bufferListSize: MemoryLayout<AudioBufferList>.size, blockBufferAllocator: nil,
      blockBufferMemoryAllocator: nil, flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
      blockBufferOut: &block) == noErr, list.mNumberBuffers == 1,
      let data = list.mBuffers.mData else { return }
    let bytes = Int(list.mBuffers.mDataByteSize)
    guard bytes > 0, bytes.isMultiple(of: MemoryLayout<Float32>.stride) else { return }
    let samples = withExtendedLifetime(block) {
      Array(UnsafeRawBufferPointer(start: data, count: bytes).bindMemory(to: Float32.self))
    }
    let hostPTS = connection.inputPorts.first?.clock.map {
      CMSyncConvertTime(pts, from: $0, to: CMClockGetHostTimeClock())
    } ?? .invalid
    let delta = CMTimeSubtract(hostPTS, now).seconds
    let offset = pts.isNumeric && delta.isFinite && abs(delta) <= 1 ? delta : -Double(samples.count) / format.mSampleRate
    let start = AVAudioTime.seconds(forHostTime: arrival) + offset
    guard start >= 0, start < AVAudioTime.seconds(forHostTime: UInt64.max) else { return }
    let hostTime = AVAudioTime.hostTime(forSeconds: start)
    sink.submit(samples, rate: format.mSampleRate, time: hostTime, track: 1)
  }
}
