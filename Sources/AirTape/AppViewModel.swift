import AVFoundation
import SwiftUI

enum SettingsTab: Hashable { case general, speech }

struct TransferErrorState: Equatable, Sendable {
  let message: String
  let isOnDeviceModelDownloadFailure: Bool
}

struct TransferState: Sendable {
  let id = UUID()
  let service: ASRProfile
  var profile: String { service.displayName }
  var progress: TransferLabel
  var status: String { progress.text }
}

@MainActor
final class AppViewModel: ObservableObject {
  var language: ResolvedLanguage { prefs.appLanguage.resolve() }
  var locale: Locale { language.locale }

  @Published var prefs = Preferences() {
    didSet {
      if oldValue.appLanguage != prefs.appLanguage {
        L10n.set(language)
        refreshClamshellWarning()
        message = ""
        silent = ""
      }
      if oldValue.micDeviceUID != prefs.micDeviceUID {
        if writer != nil, mic {
          capture.switchMicrophone(to: prefs.micDeviceUID)
        }
        refreshClamshellWarning()
      }
      if oldValue.hideDockIcon != prefs.hideDockIcon { applyDockPolicy() }
      if oldValue.globalHotKeyEnabled != prefs.globalHotKeyEnabled { configureShortcut() }
      perform { try store.save(prefs) }
      if oldValue.archiveDirectory != prefs.archiveDirectory { refresh() }
    }
  }
  @Published var pid: pid_t = 0
  @Published var apps = [NSRunningApplication]()
  @Published var captureSystem = true
  var canStartRecording: Bool { captureSystem || mic }
  var captureModeLabel: String {
    if captureSystem && mic { return prefs.channelMode == .stereoSplit ? L10n.text("双声道分轨", "Stereo Split") : L10n.text("单声道混音", "Mono Mix") }
    if captureSystem { return L10n.text("仅系统音", "System Audio Only") }
    return mic ? L10n.text("仅麦克风", "Microphone Only") : L10n.text("未选音源", "No Audio Source")
  }
  @Published var mic = true {
    didSet { refreshClamshellWarning() }
  }
  @Published private(set) var clamshellMicWarning = ""

  private var checkingLid = false

  private func refreshClamshellWarning() {
    guard !checkingLid else { return }
    checkingLid = true
    Task { [weak self] in
      let closed = await Task.detached(priority: .utility) {
        AudioCaptureEngine.isClamshellClosed()
      }.value
      self?.checkingLid = false
      self?.applyClamshellWarning(closed)
    }
  }

  private func applyClamshellWarning(_ closed: Bool) {
    let uid = capture.boundMicUID ?? AudioCaptureEngine.resolve(inputDevices,
      selectedUID: prefs.micDeviceUID)?.uid
    let warning = AudioCaptureEngine.clamshellWarning(micEnabled: mic, resolvedUID: uid,
      clamshellClosed: closed)
    guard warning != clamshellMicWarning else { return }
    clamshellMicWarning = warning
    DiagLog.shared.write(warning.isEmpty ? "Clamshell warning cleared" : "Clamshell warning active")
  }
  @Published var title = ""
  @Published var writer: RecordingWriter?
  @Published private(set) var savingProgress: Double?
  private var savingSession: UUID?
  var isSaving: Bool { savingProgress != nil }
  @Published var busy = false
  @Published var levels: [Float] = [-100, -100]
  @Published var silent = ""
  @Published var elapsed = "00:00"
  @Published var message = ""
  @Published var pending = [Session]()
  @Published var recordings = [Recording]()
  @Published var playing: URL?
  @Published var settingsTab: SettingsTab = .general
  @Published var transferErrors = [URL: TransferErrorState]()

  func dismissTransferError(_ url: URL) { transferErrors[url] = nil }

  @Published var transfers = [URL: TransferState]()
  @Published var inputDevices = [AudioInputDevice]()
  @Published var playbackTime = 0.0
  @Published var playbackDuration = 0.0
  private var progress: Task<Void, Never>?
  var defaultInputDeviceName: String { inputDevices.first { $0.isDefault }?.name ?? L10n.text("无可用设备", "No Devices Available") }
  var activeMicLabel: String {
    if !mic { return L10n.text("已关闭", "Off") }
    if capture.micOffline { return L10n.text("重连中", "Reconnecting") }
    if let name = capture.boundMicName { return name }
    return inputDevices.first { $0.uid == prefs.micDeviceUID }?.name ?? defaultInputDeviceName
  }
  var sourceName: String {
    pid == 0 ? L10n.text("全部系统音频", "All System Audio") : apps.first { $0.processIdentifier == pid }?.localizedName ?? L10n.text("指定应用", "Selected App")
  }
  func refreshInputDevices() {
    inputDevices = AudioCaptureEngine.listInputDevices()
    refreshClamshellWarning()
  }
  func openFolder() {
    perform {
      try FileManager.default.createDirectory(
        at: prefs.archiveDirectory, withIntermediateDirectories: true)
      NSWorkspace.shared.open(prefs.archiveDirectory)
    }
  }
  func promptImportAudio() {
    let panel = NSOpenPanel()
    panel.title = L10n.text("导入外部音频", "Import Audio Files")
    panel.prompt = L10n.text("导入", "Import")
    panel.allowsMultipleSelection = true
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = RecordingLibrary.allowedContentTypes
    guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
    importAudio(from: panel.urls)
  }
  @discardableResult
  func importAudio(from urls: [URL]) -> Task<Void, Never> {
    let files = urls.filter(\.isFileURL)
    guard !files.isEmpty else { return Task {} }
    let library = self.library
    let organizeByMonth = prefs.organizeByMonth
    let language = self.language
    return Task { [weak self] in
      let result = await Task.detached(priority: .userInitiated) { () -> (imported: [URL], failed: Int, firstError: String?) in
        var imported = [URL]()
        var failed = 0
        var firstError: String?
        for url in files {
          do {
            imported.append(try library.importAudio(from: url, organizeByMonth: organizeByMonth, language: language))
          } catch {
            failed += 1
            if firstError == nil { firstError = L10n.errorMessage(error) }
          }
        }
        return (imported, failed, firstError)
      }.value
      guard let self else { return }
      DiagLog.shared.write("Imported audio count=\(result.imported.count) failed=\(result.failed)")
      if !result.imported.isEmpty && result.failed == 0 {
        message = result.imported.count == 1
          ? L10n.text("已导入 ", "Imported ") + result.imported[0].lastPathComponent
          : L10n.text("已导入 \(result.imported.count) 条音频", "Imported \(result.imported.count) audio files")
      } else if !result.imported.isEmpty && result.failed > 0 {
        message = L10n.text("已导入 \(result.imported.count) 条，\(result.failed) 条失败", "Imported \(result.imported.count), \(result.failed) failed")
      } else {
        message = result.firstError ?? L10n.text("导入失败", "Import failed")
      }
      refresh()
    }
  }
  private let store: SettingsStore
  private let capture = AudioCaptureEngine()
  private var player: AVAudioPlayer?
  private var timer: Task<Void, Never>?
  var library: RecordingLibrary { RecordingLibrary(root: prefs.archiveDirectory, cacheURL: LocalFiles().root.appending(path: "library-cache.json")) }

  init(store: SettingsStore = SettingsStore(storage: LocalFiles())) {
    self.store = store
    do { prefs = try store.load() } catch { message = L10n.errorMessage(error) }
    L10n.set(language)
    configureShortcut()
    refreshInputDevices()
    capture.observeInputs { [weak self] in self?.refreshInputDevices() }
    Task { [weak self] in
      while let _ = self {
        try? await Task.sleep(for: .seconds(2))
        self?.refreshClamshellWarning()
      }
    }
    refresh()
  }
  func applyDockPolicy() {
    guard NSApp != nil else { return }
    NSApp?.setActivationPolicy(prefs.hideDockIcon ? .accessory : .regular)
    if !prefs.hideDockIcon { NSApp?.activate(ignoringOtherApps: true) }
  }

  func perform(_ action: () throws -> Void) {
    do { try action() } catch { message = L10n.errorMessage(error) }
  }
  func refreshApps() {
    apps = NSWorkspace.shared.runningApplications.filter {
      $0.activationPolicy == .regular && $0.processIdentifier != getpid()
    }
    if writer == nil && !busy && !apps.contains(where: { $0.processIdentifier == pid }) {
      pid = 0
    }
  }
  let shortcut = GlobalHotKey()
  private func configureShortcut() {
    shortcut.unregister()
    if prefs.globalHotKeyEnabled {
      perform { try shortcut.register { [weak self] in Task { await self?.toggle() } } }
    }
  }

  private var generation = 0
  private var scanTask: Task<Void, Never>?
  func refresh() {
    generation += 1
    let ticket = generation
    let library = self.library
    let previous = scanTask
    scanTask = Task {
      await previous?.value
      guard generation == ticket else { return }
      let snapshot = await Task.detached(priority: .userInitiated) {
        (library.pending(), library.scan())
      }.value
      guard generation == ticket else { return }
      pending = snapshot.0.filter { $0.id != writer?.session.id }
      recordings = snapshot.1
    }
  }
  func toggle() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    message = ""
    if let writer {
      DiagLog.shared.write("Recording stop")
      capture.stop()
      timer?.cancel()
      timer = nil
      savingProgress = 0
      defer { savingProgress = nil }
      elapsed = "00:00"
      self.writer = nil
      levels = [-100, -100]
      silent = ""
      do {
        try await writer.closeAsync()
        await finalize(writer.session, automatic: true)
      } catch {
        DiagLog.shared.write("Recording close failed: \((error as NSError).code)")
        message = L10n.errorMessage(error)
        refresh()
      }
      return
    }
    guard canStartRecording else { message = L10n.text("请至少开启一个音源", "Enable at least one audio source"); return }
    stopPlayback()
    if mic, !(await AVCaptureDevice.requestAccess(for: .audio)) {
      DiagLog.shared.write("Mic permission denied")
      message = L10n.text("请允许麦克风访问，或关闭麦克风后重试", "Allow microphone access or turn off the microphone and try again.")
      return
    }
    do {
      let sink = try RecordingWriter(prefs, title: title, system: captureSystem, mic: mic, micNoiseFilter: prefs.micNoiseFilter)
      do {
        try capture.start(
          sink, system: captureSystem, pid: pid == 0 ? nil : pid, mic: mic, micDeviceUID: prefs.micDeviceUID)
      } catch {
        try? await sink.closeAsync()
        try? FileManager.default.removeItem(at: sink.session.directory(sink.root))
        throw error
      }
      DiagLog.shared.write("Recording start system=\(captureSystem) mic=\(mic) pid=\(pid)")
      writer = sink
      elapsed = "00:00"
      timer = Task { [weak self] in
        while !Task.isCancelled {
          guard let self else { return }
          do {
            let (db, last) = try await sink.tickAsync()
            guard !Task.isCancelled else { return }
            levels = db
            elapsed = Self.clock(-sink.session.start.timeIntervalSinceNow)
            var warnings = [String]()
            if capture.systemOffline { warnings.append(L10n.text("系统音重连中", "Reconnecting system audio")) }
            if !capture.systemNotice.isEmpty { warnings.append(capture.systemNotice) }
            if captureSystem && last[0].timeIntervalSinceNow < -30 { warnings.append(L10n.text("系统音静音超过 30 秒", "System audio silent for over 30s")) }
            if mic && last[1].timeIntervalSinceNow < -30 { warnings.append(L10n.text("麦克风静音超过 30 秒", "Microphone silent for over 30s")) }
            if mic && capture.micOffline {
              warnings.append(L10n.text("麦克风重连中", "Reconnecting microphone"))
            } else if mic && !capture.notice.isEmpty {
              warnings.append(capture.notice)
            }
            silent = warnings.joined(separator: " · ")
          } catch {
            guard !Task.isCancelled else { return }
            DiagLog.shared.write("Recording aborted: \((error as NSError).code)")
            capture.stop()
            busy = true
            try? await sink.closeAsync()
            busy = false
            silent = ""
            elapsed = "00:00"
            levels = [-100, -100]
            writer = nil
            message = L10n.errorMessage(error)
            refresh()
            return
          }
          try? await Task.sleep(for: .milliseconds(150))
        }
      }
    } catch {
      elapsed = "00:00"
      DiagLog.shared.write("Recording start failed: \((error as NSError).code)")
      message = L10n.errorMessage(error)
    }
  }
  nonisolated static func clock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0, seconds < Double(Int.max) else { return "00:00" }
    let total = Int(seconds)
    let minutesAndSeconds = String(format: "%02d:%02d", total / 60 % 60, total % 60)
    return total >= 3600 ? "\(total / 3600):" + minutesAndSeconds : minutesAndSeconds
  }
  func recover(_ s: Session, automatic: Bool = false) async {
    guard !busy else { return }
    await finalize(s, automatic: automatic)
  }

  private func finalize(_ s: Session, automatic: Bool) async {
    busy = true
    if !isSaving { savingProgress = 0 }
    let saveID = s.id
    savingSession = saveID
    defer {
      savingSession = nil
      savingProgress = nil
      busy = false
      refresh()
    }
    let root = prefs.archiveDirectory
    do {
      let url = try await Task.detached(priority: .userInitiated) {
        try RecordingWriter.finalize(s, root: root) { fraction in
          DispatchQueue.main.async {
            if self.savingSession == saveID, let current = self.savingProgress, fraction > current {
              self.savingProgress = fraction
            }
          }
        }
      }.value
      message = L10n.text("已保存 ", "Saved ") + url.lastPathComponent
      if automatic && prefs.autoUploadAfterStop { upload(url) }
    } catch { message = L10n.errorMessage(error) }
  }
  private var transferTasks = [URL: Task<Void, Never>]()

  func cancelUpload(_ url: URL) {
    transferTasks.removeValue(forKey: url)?.cancel()
    transfers[url] = nil
  }

  func upload(_ url: URL) {
    guard transfers[url] == nil else { return }
    dismissTransferError(url)
    let profile = prefs.active
    transfers[url] = TransferState(service: profile, progress: profile.detectedCapability == .appleOnDevice ? TransferLabel("准备转写", "Preparing transcription") : TransferLabel("准备上传", "Preparing upload"))
    let id = transfers[url]?.id
    transferTasks[url] = Task {
      defer {
        if !Task.isCancelled {
          transferTasks[url] = nil
          transfers[url] = nil
        }
        refresh()
      }
      do {
        let progress: @Sendable (TransferLabel) -> Void = { [self] status in
          Task { @MainActor in
            guard self.transfers[url]?.id == id else { return }
            self.transfers[url]?.progress = status
          }
        }
        if profile.detectedCapability == .appleOnDevice {
          guard #available(macOS 26.0, *) else { throw OnDeviceModelError.unsupportedOS }
          try await OnDeviceTranscriber.transcribe(url, language: profile.language, progress: progress)
        } else {
          try await ASRClient().transcribe(url, profile, progress)
        }
        try Task.checkCancellation()
        message = L10n.text("已保存 ", "Saved ") + url.sidecar.lastPathComponent
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled else { return }
        let isDownloadFailure: Bool
        if case .downloadFailed = error as? OnDeviceModelError {
          isDownloadFailure = true
        } else {
          isDownloadFailure = false
        }
        message = L10n.errorMessage(error)
        transferErrors[url] = TransferErrorState(message: message, isOnDeviceModelDownloadFailure: isDownloadFailure)
        let ns = error as NSError
        DiagLog.shared.write("Transcription failed domain=\(ns.domain) code=\(ns.code)")
      }
    }
  }
  func stopPlayback() {
    progress?.cancel()
    player?.stop()
    player = nil
    playing = nil
    playbackTime = 0
    playbackDuration = 0
  }
  func seek(to seconds: Double) {
    guard let player, seconds.isFinite else { return }
    player.currentTime = min(player.duration, max(0, seconds))
    playbackTime = player.currentTime
  }
  func play(_ url: URL) {
    guard writer == nil, !busy else { return }
    progress?.cancel()
    if playing == url {
      player?.pause()
      playing = nil
      return
    }
    if player?.url != url { stopPlayback() }
    perform {
      if player == nil { player = try AVAudioPlayer(contentsOf: url) }
      guard let player, player.play() else { throw Failure(L10n.text("无法播放", "Unable to play audio")) }
      playing = url
      playbackDuration = player.duration
      playbackTime = player.currentTime
      progress = Task { [weak self] in
        while !Task.isCancelled {
          guard let self else { return }
          guard player.isPlaying else {
            stopPlayback()
            return
          }
          playbackTime = player.currentTime
          try? await Task.sleep(for: .milliseconds(200))
        }
      }
    }
  }
}
