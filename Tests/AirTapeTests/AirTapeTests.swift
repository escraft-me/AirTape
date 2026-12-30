import AVFoundation
import XCTest
import os

@testable import AirTape

private final class Memory: Storage {
  var values = [String: Data]()
  func read(_ key: String) throws -> Data? { values[key] }
  func write(_ data: Data, _ key: String) throws { values[key] = data }
}

private func fixture() throws -> URL {
  let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(
    path: UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

final class AirTapeTests: XCTestCase {
  func testFinalizeReportsProgress() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    for format in [Output.m4a, .wav] {
      let session = Session(title: "progress", mode: .stereoSplit, format: format, monthly: false)
      let dir = session.directory(root)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let frames = 4 * session.sampleRate
      try Data(repeating: 12, count: frames * 4).write(to: dir.appending(path: "audio.pcm"))
      let values = OSAllocatedUnfairLock(initialState: [Double]())
      let url = try RecordingWriter.finalize(session, root: root) { value in
        values.withLock { $0.append(value) }
      }
      let updates = values.withLock { $0 }
      XCTAssertEqual(updates.first, 0)
      XCTAssertEqual(updates.last, 1)
      XCTAssertTrue(updates.contains { $0 > 0 && $0 < 1 })
      XCTAssertLessThanOrEqual(updates.count, 101)
      XCTAssertTrue(zip(updates, updates.dropFirst()).allSatisfy { $0 < $1 })
      let audio = try AVAudioFile(forReading: url)
      XCTAssertEqual(audio.processingFormat.channelCount, 2)
      XCTAssertEqual(Double(audio.length) / audio.processingFormat.sampleRate, 4, accuracy: 0.05)
    }
  }

  @MainActor
  func testAsyncTickAndClose() async throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var prefs = Preferences()
    prefs.archiveDirectory = root
    prefs.outputFormat = .wav
    let origin = mach_absolute_time()
    let writer = try RecordingWriter(prefs, title: "async", system: true, mic: false,
      micNoiseFilter: false, origin: origin)
    writer.submit([0.5, -0.5], rate: 48000, time: origin, track: 0)
    let (levels, _) = try await writer.tickAsync()
    XCTAssertGreaterThan(levels[0], -100)
    try await writer.closeAsync()
    let pcm = writer.session.directory(root).appending(path: "audio.pcm")
    XCTAssertEqual(Array(try Data(contentsOf: pcm).prefix(4)), [255, 63, 1, 192])
    let url = try RecordingWriter.finalize(writer.session, root: root)
    XCTAssertGreaterThanOrEqual(try AVAudioFile(forReading: url).length, 2)
  }

  func testFilterRecoversFromInvalidSamples() {
    var filter = MicAudioFilter()
    for rate in [8000.0, 16000, 44100, 48000, 96000] {
      var samples: [Float] = [.nan, .infinity, -.infinity, 0.5]
      samples += repeatElement(0, count: Int(rate))
      filter.process(&samples, sampleRate: rate)
      XCTAssertTrue(samples.allSatisfy { $0.isFinite && abs($0) < 1 })
      XCTAssertGreaterThan(samples[3], 0.1)
      XCTAssertTrue(samples.suffix(100).allSatisfy { abs($0) < 1e-20 })
    }
  }

  func testSingleSource() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var prefs = Preferences()
    prefs.archiveDirectory = root
    for track in 0...1 {
      let origin = mach_absolute_time()
      let writer = try RecordingWriter(prefs, title: "solo", system: track == 0, mic: track == 1,
                                       micNoiseFilter: false, origin: origin)
      writer.submit([1, -1, 0.5], rate: 48000, time: origin, track: track)
      try writer.close()
      XCTAssertEqual(writer.session.channels, 1)
      let data = try Data(contentsOf: writer.session.directory(root).appending(path: "audio.pcm"))
      XCTAssertEqual(data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self).prefix(3)) }, [32767, -32767, 16383])
    }
  }

  func testEarlyTimestampPreservesBothBuffers() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var prefs = Preferences()
    prefs.archiveDirectory = root
    let origin = mach_absolute_time()
    let writer = try RecordingWriter(prefs, title: "early", micNoiseFilter: false, origin: origin)
    for value: Float in [0.5, -0.5] {
      writer.submit(Array(repeating: value, count: 4800), rate: 48000, time: origin, track: 1)
    }
    try writer.close()
    let data = try Data(contentsOf: writer.session.directory(root).appending(path: "audio.pcm"))
    let mic = data.withUnsafeBytes { bytes in
      stride(from: 1, to: bytes.count / 2, by: 2).map { bytes.bindMemory(to: Int16.self)[$0] }
    }
    XCTAssertEqual(Array(mic.prefix(9600)), Array(repeating: Int16(16383), count: 4800)
      + Array(repeating: Int16(-16383), count: 4800))
  }

  func testRenameAndSidecarOwnership() throws {
    let root = try fixture()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let library = RecordingLibrary(root: root)
    let original = root.appending(path: "original.wav")
    try Data([1]).write(to: original)
    try Data([2]).write(to: original.sidecar)
    let title = "2026-12-29_090507_" + String(repeating: "A", count: 50)
    try library.rename(original, to: title)
    let renamed = root.appending(path: title + ".wav")
    try library.rename(renamed, to: title.lowercased())
    let lower = root.appending(path: title.lowercased() + ".wav")
    let names = try fm.contentsOfDirectory(atPath: root.path)
    XCTAssertEqual(Set(names), [lower.lastPathComponent, lower.sidecar.lastPathComponent])
    XCTAssertEqual(try Data(contentsOf: lower.sidecar), Data([2]))
    try Data([3]).write(to: root.appending(path: "other.m4a"))
    XCTAssertThrowsError(try library.rename(lower, to: "other"))
    XCTAssertEqual(try Data(contentsOf: lower), Data([1]))
  }

  func testPendingNewestFirst() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    for n in [1, 3, 2] {
      var session = Session(title: String(n), mode: .stereoSplit, format: .wav, monthly: false)
      session.start = Date(timeIntervalSince1970: Double(n))
      let folder = session.directory(root)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try JSONEncoder().encode(session).write(to: folder.appending(path: "metadata.json"))
    }
    XCTAssertEqual(RecordingLibrary(root: root).pending().map(\.title), ["3", "2", "1"])
  }

  func testClock() {
    for seconds in [Double.nan, .infinity, -.infinity, -1, 0] {
      XCTAssertEqual(AppViewModel.clock(seconds), "00:00")
    }
    XCTAssertEqual(AppViewModel.clock(312.9), "05:12")
    XCTAssertEqual(AppViewModel.clock(3599), "59:59")
    XCTAssertEqual(AppViewModel.clock(3600), "1:00:00")
    XCTAssertEqual(AppViewModel.clock(45296), "12:34:56")
  }

  func testScanUsesFilenameTimeThenModificationDate() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let names = ["2026-06-01_120001_new.wav", "renamed.wav", "2026-06-01_115959_old.wav"]
    for (index, name) in names.enumerated() {
      let url = root.appending(path: name)
      let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
      let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
      buffer.frameLength = 1
      buffer.floatChannelData?[0][0] = 0
      try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
      let components = DateComponents(year: 2026, month: 6, day: 1, hour: 11 + index)
      let modified = try XCTUnwrap(Calendar.current.date(from: components))
      try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
    XCTAssertEqual(RecordingLibrary(root: root).scan().map { $0.id.lastPathComponent }, names)
  }

  func testRecordingDisplay() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
    let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 29)))
    func recording(_ filename: String) -> Recording {
      Recording(id: URL(fileURLWithPath: filename), date: now, size: 0, duration: 0, transcript: false)
    }

    let item = recording("2026-12-29_090507_周三评审.m4a")
    XCTAssertEqual(item.displayTitle, "周三评审")
    XCTAssertTrue(item.matches("周三评审"))
    XCTAssertTrue(item.matches("2026-12-29_090507_周三评审.m4a"))
    XCTAssertEqual(item.shortTimeLabel(relativeTo: now, calendar: calendar, language: .zhHans), "今天 09:05:07")
    XCTAssertEqual(item.shortTimeLabel(relativeTo: now, calendar: calendar, language: .en), "Today 09:05:07")
    let yesterday = recording("2026-12-28_235959_会议.m4a")
    XCTAssertEqual(yesterday.shortTimeLabel(relativeTo: now, calendar: calendar, language: .zhHans), "昨天 23:59")
    XCTAssertEqual(yesterday.shortTimeLabel(relativeTo: now, calendar: calendar, language: .en), "Yesterday 23:59")
    let older = recording("2026-01-02_130405_会议.m4a")
    XCTAssertEqual(older.shortTimeLabel(relativeTo: now, calendar: calendar), "01/02 13:04")
    let renamed = recording("Project_Review.v2.wav")
    XCTAssertEqual(renamed.displayTitle, "Project_Review.v2")
    XCTAssertEqual(renamed.shortTimeLabel(relativeTo: now, calendar: calendar, language: .zhHans), "今天 00:00:00")
  }

  func testClamshellWarning() {
    let builtin = "BuiltInMicrophoneDevice"
    XCTAssertTrue(AudioCaptureEngine.clamshellWarning(micEnabled: true, resolvedUID: builtin,
      clamshellClosed: true, language: .en).contains("built-in microphone"))
    for enabled in [true, false] {
      for closed in [true, false] {
        for uid in [builtin, "usb", nil] {
          let expected = enabled && closed && uid == builtin
            ? "合盖时内置麦克风已断开。请打开屏幕或使用外接麦克风。" : ""
          XCTAssertEqual(AudioCaptureEngine.clamshellWarning(micEnabled: enabled,
            resolvedUID: uid, clamshellClosed: closed, language: .zhHans), expected)
        }
      }
    }
  }

  func testDiagLog() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "logs/airtape.log")
    let log = DiagLog(fileURL: url)
    log.write("start")
    DispatchQueue.concurrentPerform(iterations: 20) { log.write("switch \($0)") }
    let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
    XCTAssertEqual(lines.count, 21)
    XCTAssertNotNil(ISO8601DateFormatter().date(from: String(lines[0].prefix(20))))
    XCTAssertTrue(lines[0].hasSuffix(" start"))
    try Data(repeating: 65, count: 256 * 1024 + 1).write(to: url)
    log.write("stop")
    let rotated = try String(contentsOf: url, encoding: .utf8)
    XCTAssertLessThan(rotated.utf8.count, 1024)
    XCTAssertFalse(rotated.utf8.contains(0))
    XCTAssertTrue(rotated.hasSuffix(" stop\n"))
  }

  func testLiveLanguageLabels() {
    let previous = L10n.current
    defer { L10n.set(previous) }
    let profile = ASRProfile.apple
    let label = TransferLabel("下载逐字稿", "Downloading transcript")
    L10n.set(.zhHans)
    XCTAssertEqual(label.text, "下载逐字稿")
    XCTAssertEqual(profile.displayName, "Apple 本机转写（免配置）")
    L10n.set(.en)
    XCTAssertEqual(label.text, "Downloading transcript")
    XCTAssertEqual(profile.displayName, "Apple On-Device (No Setup)")
    XCTAssertEqual(L10n.current.locale.identifier, "en_US")
    XCTAssertEqual(ResolvedLanguage.zhHans.locale, Locale(identifier: "zh_Hans"))
  }

  func testInterfaceLanguage() throws {
    for code in ["zh-Hans-CN", "zh-Hant-TW"] {
      XCTAssertEqual(AppLanguage.system.resolve(preferredLanguages: [code]), .zhHans)
      XCTAssertEqual(AppLanguage.en.resolve(preferredLanguages: [code]), .en)
    }
    for code in ["ja-JP", "en-US"] {
      XCTAssertEqual(AppLanguage.system.resolve(preferredLanguages: [code]), .en)
      XCTAssertEqual(AppLanguage.zhHans.resolve(preferredLanguages: [code]), .zhHans)
    }
    XCTAssertEqual(AppLanguage.system.resolve(preferredLanguages: []), .en)
    XCTAssertEqual(RecordingLibrary.clean("", language: .en), "Recording")
    XCTAssertEqual(RecordingLibrary.clean("", language: .zhHans), "录音")
    XCTAssertEqual(L10n.recordingCount(1, language: .en), "1 recording")
    XCTAssertEqual(L10n.recordingCount(2, language: .en), "2 recordings")
    XCTAssertEqual(L10n.characterCount(1, language: .en), "1 char")
    var prefs = Preferences()
    XCTAssertEqual(prefs.appLanguage, .system)
    prefs.asrProfiles[0].name = "My Service"
    for language in [AppLanguage.en, .zhHans] {
      prefs.appLanguage = language
      let data = try JSONEncoder().encode(prefs)
      let restored = try JSONDecoder().decode(Preferences.self, from: data)
      XCTAssertEqual(restored.appLanguage, language)
      XCTAssertEqual(restored.active.name, "My Service")
    }
  }

  func testPreferences() throws {
    let memory = Memory()
    let store = SettingsStore(storage: memory)
    var p = try store.load()
    XCTAssertTrue(p.organizeByMonth)
    XCTAssertFalse(p.autoUploadAfterStop)
    XCTAssertEqual(p.outputFormat, .m4a)
    XCTAssertEqual(p.channelMode, .stereoSplit)
    XCTAssertEqual(p.active.detectedCapability, .appleOnDevice)
    XCTAssertEqual(p.asrProfiles.map(\.baseURL), ["", "http://127.0.0.1:8765", "https://api.openai.com/v1"])
    XCTAssertEqual(p.asrProfiles.map(\.name), [ASRProfile.apple.name, L10n.text("本地转写服务", "Local Transcription"), L10n.text("OpenAI 兼容服务", "OpenAI-Compatible")])
    XCTAssertEqual(p.active.language, "auto")
    XCTAssertEqual(p.asrProfiles.map { $0.providerType.rawValue }, ["openaiCompatible", "m4Transcript", "openaiCompatible"])
    XCTAssertEqual(p.asrProfiles.map(\.detectedCapability), [.appleOnDevice, .unknown, .openaiStandard])
    try store.save(p)
    var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(memory.values["settings.json"])) as? [String: Any])
    legacy.removeValue(forKey: "appLanguage")
    var profiles = try XCTUnwrap(legacy["asrProfiles"] as? [[String: Any]])
    for i in profiles.indices { profiles[i].removeValue(forKey: "detectedCapability") }
    legacy["asrProfiles"] = Array(profiles.dropFirst())
    legacy["selectedASRProfileID"] = p.asrProfiles[1].id.uuidString
    memory.values["settings.json"] = try JSONSerialization.data(withJSONObject: legacy)
    XCTAssertEqual(try store.load().appLanguage, .system)
    XCTAssertEqual(try store.load().asrProfiles.map(\.detectedCapability), [.asyncEnhanced, .openaiStandard])
    p.selectedASRProfileID = p.asrProfiles[2].id
    p.asrProfiles[2].apiKey = "private-token"
    p.organizeByMonth = false
    try store.save(p)
    XCTAssertFalse(
      String(decoding: try XCTUnwrap(memory.values["settings.json"]), as: UTF8.self).contains(
        "private-token"))
    let saved = try store.load()
    XCTAssertEqual(saved.active.apiKey, "private-token")
    XCTAssertFalse(saved.organizeByMonth)
    XCTAssertEqual(saved.active.model, "whisper-1")
  }
  func testDockPreference() throws {
    let memory = Memory()
    let store = SettingsStore(storage: memory)
    var prefs = Preferences()
    prefs.hideDockIcon = true
    try store.save(prefs)
    XCTAssertTrue(try store.load().hideDockIcon)

    let data = try XCTUnwrap(memory.values["settings.json"])
    var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    legacy.removeValue(forKey: "hideDockIcon")
    memory.values["settings.json"] = try JSONSerialization.data(withJSONObject: legacy)
    let loaded = try store.load()
    XCTAssertFalse(loaded.hideDockIcon)
    XCTAssertEqual(loaded.selectedASRProfileID, prefs.selectedASRProfileID)
  }

  func testMicrophonePreference() throws {
    let memory = Memory()
    let store = SettingsStore(storage: memory)
    var prefs = try store.load()
    XCTAssertEqual(prefs.micDeviceUID, "")
    prefs.micDeviceUID = "usb:123"
    try store.save(prefs)
    XCTAssertEqual(try store.load().micDeviceUID, prefs.micDeviceUID)
    let data = try XCTUnwrap(memory.values["settings.json"])
    var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    legacy.removeValue(forKey: "micDeviceUID")
    memory.values["settings.json"] = try JSONSerialization.data(withJSONObject: legacy)
    XCTAssertEqual(try store.load().micDeviceUID, "")
  }

  @MainActor
  func testSwitchMicrophoneWithoutCapture() {
    let capture = AudioCaptureEngine()
    let builtIn = AudioInputDevice(uid: "internal", name: "Mic", deviceID: 7, isDefault: true)
    let usb = AudioInputDevice(uid: "usb", name: "Mic", deviceID: 9, isDefault: false)
    capture.switchMicrophone(to: usb.uid)
    XCTAssertEqual(capture.selectedUID, usb.uid)
    XCTAssertEqual(AudioCaptureEngine.resolve([builtIn], selectedUID: capture.selectedUID), builtIn)
    XCTAssertEqual(AudioCaptureEngine.resolve([builtIn, usb], selectedUID: capture.selectedUID), usb)
    capture.switchMicrophone(to: "")
    XCTAssertEqual(capture.selectedUID, "")
    XCTAssertFalse(capture.micOffline)
  }

  func testInputRouting() {
    let builtIn = AudioInputDevice(uid: "internal", name: "Mic", deviceID: 7, isDefault: true)
    let usb = AudioInputDevice(uid: "usb", name: "Mic", deviceID: 9, isDefault: false)
    XCTAssertEqual(AudioCaptureEngine.resolve([usb, builtIn], selectedUID: ""), builtIn)
    XCTAssertEqual(AudioCaptureEngine.resolve([builtIn], selectedUID: usb.uid), builtIn)
    XCTAssertEqual(AudioCaptureEngine.resolve([builtIn, usb], selectedUID: usb.uid), usb)
    XCTAssertNil(AudioCaptureEngine.resolve([], selectedUID: usb.uid))
  }

  func testSystemRouting() {
    func needsReconnect(_ uid: String?, _ rate: Double?) -> Bool {
      AudioCaptureEngine.shouldReconnectSystem(
        boundUID: "usb", boundRate: 48000, currentUID: uid, currentRate: rate)
    }
    XCTAssertFalse(needsReconnect("usb", 48000))
    XCTAssertTrue(needsReconnect("internal", 48000))
    XCTAssertTrue(needsReconnect("usb", 16000))
    XCTAssertTrue(needsReconnect(nil, nil))
    XCTAssertTrue(needsReconnect("usb", nil))
  }

  func testMicJitterProducesContinuousAudio() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var prefs = Preferences()
    prefs.archiveDirectory = root
    prefs.channelMode = .stereoSplit
    let origin = mach_absolute_time()
    let writer = try RecordingWriter(prefs, title: "jitter", micNoiseFilter: false, origin: origin)
    let rate = Double(RecordingWriter.rate)
    let wave = (0..<32768).map { Float(0.8 * sin(2 * Double.pi * 440 * Double($0) / rate + 0.2)) }
    for i in stride(from: 0, to: wave.count, by: 512) {
      let jitter = i == 0 ? 0.0 : (i.isMultiple(of: 1024) ? -0.003 : 0.003)
      let time = origin + AVAudioTime.hostTime(forSeconds: Double(i) / rate + jitter)
      writer.submit(Array(wave[i..<(i + 512)]), rate: rate, time: time, track: 1)
    }
    try writer.close()
    let data = try Data(contentsOf: writer.session.directory(root).appending(path: "audio.pcm"))
    let frames = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    let mic = stride(from: 1, to: frames.count, by: 2).map { frames[$0] }
    XCTAssertEqual(mic, wave.map { Int16($0 * 32767) })
    let peak = zip(mic, mic.dropFirst()).map { abs(Int($0) - Int($1)) }.max()
    XCTAssertEqual(Double(try XCTUnwrap(peak)), 2 * 0.8 * 32767 * sin(.pi * 440 / rate), accuracy: 2)
  }

  func testMicAudioFilterAttenuatesHumAndPreservesSpeech() {
    var filter = MicAudioFilter()
    func gain(_ hz: Double) -> Float {
      filter.reset()
      var tone = (0..<48000).map { Float(sin(2 * Double.pi * hz * Double($0) / 48000)) }
      let reference = PCM.db(tone)
      filter.process(&tone, sampleRate: 48000)
      return PCM.db(Array(tone.suffix(24000))) - reference
    }
    XCTAssertLessThan(gain(100), -18)
    XCTAssertLessThan(gain(30), -15)
    XCTAssertEqual(gain(1000), 0, accuracy: 0.5)
  }

  func testMicNoiseFilterPreference() throws {
    var prefs = Preferences()
    prefs.micNoiseFilter = false
    let data = try JSONEncoder().encode(prefs)
    XCTAssertFalse(try JSONDecoder().decode(Preferences.self, from: data).micNoiseFilter)
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json.removeValue(forKey: "micNoiseFilter")
    let legacy = try JSONSerialization.data(withJSONObject: json)
    XCTAssertTrue(try JSONDecoder().decode(Preferences.self, from: legacy).micNoiseFilter)
  }

  func testSystemRateChanges() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var prefs = Preferences()
    prefs.archiveDirectory = root
    prefs.channelMode = .stereoSplit
    let origin = mach_absolute_time()
    let writer = try RecordingWriter(prefs, title: "handoff", micNoiseFilter: false, origin: origin)
    var elapsed = 0.0
    var expected = [Int16]()
    for (rate, value) in [(48000, Float(0.5)), (16000, Float(-0.5)), (48000, Float(1))] {
      let time = origin + AVAudioTime.hostTime(forSeconds: elapsed)
      writer.submit(Array(repeating: value, count: 1024), rate: Double(rate), time: time, track: 0)
      elapsed += 1024.0 / Double(rate)
      let end = Int((elapsed * Double(RecordingWriter.rate)).rounded())
      expected += repeatElement(Int16(value * 32767), count: end - expected.count)
    }
    writer.submit(Array(repeating: 1, count: expected.count), rate: Double(RecordingWriter.rate), time: origin, track: 1)
    try writer.close()
    let data = try Data(contentsOf: writer.session.directory(root).appending(path: "audio.pcm"))
    XCTAssertEqual(data.count, expected.count * 4)
    let frames = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    for i in expected.indices {
      guard frames[2 * i] == expected[i], frames[2 * i + 1] == 32767 else {
        return XCTFail("Unexpected PCM at frame \(i)")
      }
    }
  }

  func testPCM() {
    XCTAssertEqual(PCM.mix([1, 0], [-1, 1], split: true), [32767, -32767, 0, 32767])
    XCTAssertEqual(PCM.mix([1, 0], [-1, 1], split: false), [0, 16383])
    XCTAssertEqual(PCM.db([0.5, -0.5]), -6.0206, accuracy: 0.001)
    XCTAssertEqual(PCM.db([0]), -100)
  }
  func testLegacySessionRate() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var prefs = Preferences()
    prefs.archiveDirectory = root
    prefs.outputFormat = .wav
    let writer = try RecordingWriter(prefs, title: "legacy")
    writer.submit([Float](repeating: 0.5, count: 1024), rate: Double(RecordingWriter.rate),
                  time: mach_absolute_time(), track: 0)
    try writer.close()
    let data = try JSONEncoder().encode(writer.session)
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json.removeValue(forKey: "sampleRate")
    let legacy = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: json))
    let url = try RecordingWriter.finalize(legacy, root: root)
    XCTAssertEqual(try AVAudioFile(forReading: url).fileFormat.sampleRate, 44100)
  }

  func testRecoveryAndLibrary() throws {
    let root = try fixture()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    var p = Preferences()
    p.archiveDirectory = root
    let library = RecordingLibrary(root: root)
    for format in [Output.m4a, .wav] {
      p.outputFormat = format
      p.organizeByMonth = format == .m4a
      p.channelMode = format == .m4a ? .stereoSplit : .monoMix
      let writer = try RecordingWriter(p, title: "a/b")
      writer.submit(
        [Float](repeating: 0.5, count: RecordingWriter.rate), rate: Double(RecordingWriter.rate), time: mach_absolute_time(), track: 0)
      try writer.close()
      let s = try XCTUnwrap(library.pending().first)
      XCTAssertEqual(s.sampleRate, RecordingWriter.rate)
      let handle = try FileHandle(forWritingTo: s.directory(root).appending(path: "audio.pcm"))
      try handle.seekToEnd()
      try handle.write(contentsOf: Data([1]))
      try handle.close()
      let url = try RecordingWriter.finalize(s, root: root)
      XCTAssertEqual(
        url.deletingLastPathComponent().lastPathComponent,
        format == .wav ? root.lastPathComponent : String(url.lastPathComponent.prefix(7)))
      XCTAssertEqual(try AVAudioFile(forReading: url).fileFormat.channelCount, UInt32(s.channels))
      XCTAssertTrue(library.pending().isEmpty)
    }
    let files = library.scan()
    XCTAssertEqual(files.count, 2)
    XCTAssertTrue(files[0].date >= files[1].date)
    XCTAssertTrue(files.allSatisfy { $0.duration >= 0.99 && $0.size > 0 })
    let url = files[0].id
    try Data("test".utf8).write(to: url.sidecar)
    try library.rename(url, to: "renamed")
    let item = try XCTUnwrap(library.scan().first { $0.id.lastPathComponent.hasPrefix("renamed.") })
    XCTAssertTrue(item.transcript)
    XCTAssertTrue(item.matches("  NAMEd "))
    XCTAssertTrue(item.matches(" "))
    XCTAssertFalse(item.matches("missing"))
    var moved = [URL]()
    try library.trash(item.id) { path in
      moved.append(path)
      try fm.moveItem(at: path, to: root.appending(path: "." + path.lastPathComponent))
    }
    XCTAssertEqual(moved, [item.id, item.id.sidecar])
    XCTAssertEqual(library.scan().count, 1)
  }
}

private final class Mock: URLProtocol, @unchecked Sendable {
  private static let failedOnce = OSAllocatedUnfairLock(initialState: Set<String?>())
  static let deletes = OSAllocatedUnfairLock(initialState: 0)
  private static let pending = OSAllocatedUnfairLock(initialState: Set<String?>())

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let url = request.url!
    let local = url.path.hasPrefix("/api")
    var code = 200
    let reply: String
    switch url.path {
    case "/api/health":
      XCTAssertEqual(request.timeoutInterval, 8)
      XCTAssertEqual(request.httpMethod, "GET")
      if url.host == "fallback.test" {
        code = 404
        reply = "{}"
      } else {
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer abc")
        reply = url.host == "limit.test" ? #"{"status":"ok","max_upload_mb":1.0}"# : #"{"status":"ok","asr_model":"test"}"#
      }
    case "/v1/models": reply = "{}"
    case "/api/jobs", "/v1/audio/transcriptions":
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), url.host == "fallback.test" ? nil : "Bearer abc")
      XCTAssertTrue(
        request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix(
          "multipart/form-data; boundary=") == true)
      var body = request.httpBody ?? Data()
      if let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
          let n = stream.read(&buf, maxLength: 4096)
          if n <= 0 { break }
          body.append(contentsOf: buf.prefix(n))
        }
      }
      let text = String(decoding: body, as: UTF8.self)
      for field in local
        ? [
          "file", "scene", "language", "enable_diarization", "num_speakers", "enable_polish",
          "normalize_audio", "hotwords",
        ] : ["file", "model", "language", "prompt"]
      {
        XCTAssertTrue(text.contains("name=\"\(field)\""), field)
      }
      XCTAssertTrue(text.contains("fixture"))
      XCTAssertTrue(text.contains("meeting.wav"))
      if !local { XCTAssertEqual(request.timeoutInterval, 1800) }
      if url.host == "html.test" {
        reply = "  <HtMl>bad gateway"
        break
      }
      if local {
        _ = Self.pending.withLock { $0.insert(url.host) }
      }
      reply =
        local ? #"{"job_id":"123"}"# : (url.host == "plain.test" ? "words" : #"{"text":"words"}"#)
    case "/api/jobs/123":
      if request.httpMethod == "DELETE" {
        Self.deletes.withLock { $0 += 1 }
        reply = "{}"
        break
      }
      XCTAssertEqual(url.query, "summary=1")
      if Self.failedOnce.withLock({ $0.insert(url.host).inserted }) {
        code = 502
        reply = "gateway"
        break
      }
      let firstPoll = Self.pending.withLock { $0.remove(url.host) != nil }
      reply = firstPoll
        ? #"{"status":"running","stage":"精校文本","percent":72,"detail":"14/20"}"#
        : #"{"status":"done"}"#
    case "/api/jobs/123/export":
      XCTAssertTrue(url.query?.contains("format=md") == true)
      XCTAssertTrue(
        url.query?.contains(url.host == "plain.test" ? "variant=raw" : "variant=polished") == true)
      reply = "# words"
    default:
      XCTFail(url.absoluteString)
      reply = ""
    }
    client?.urlProtocol(
      self,
      didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!,
      cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(reply.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}

final class NetworkTests: XCTestCase {
  func testASRProgressLabel() {
    XCTAssertEqual(ASRClient.progressLabel(stage: nil, percent: nil, detail: nil, status: "queued", language: .en), "Queued")
    XCTAssertEqual(ASRClient.progressLabel(stage: nil, percent: 30, detail: nil, status: "running", language: .en), "Transcribing 30%")
    XCTAssertEqual(
      ASRClient.progressLabel(stage: " 精校文本 ", percent: 72, detail: " 14/20 ", status: "running", language: .zhHans),
      "精校文本 72% · 14/20")
    XCTAssertEqual(
      ASRClient.progressLabel(stage: "语音识别", percent: 45, detail: nil, status: nil, language: .zhHans), "语音识别 45%")
    XCTAssertEqual(
      ASRClient.progressLabel(stage: " ", percent: 0, detail: nil, status: "queued", language: .zhHans), "排队中")
    XCTAssertEqual(
      ASRClient.progressLabel(stage: nil, percent: nil, detail: nil, status: "running", language: .zhHans), "转写中")
    XCTAssertEqual(
      ASRClient.progressLabel(stage: nil, percent: 0, detail: nil, status: "running", language: .zhHans), "转写中 0%")
  }

  func testRejectedUploads() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [Mock.self]
    let client = ASRClient(session: URLSession(configuration: config), pollDelay: .zero)
    let dir = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "meeting.wav")
    for var p in Preferences().asrProfiles where p.detectedCapability != .appleOnDevice {
      let local = p.providerType == .m4Transcript
      p.baseURL = local ? "HTTP://limit.test" : "HTTP://html.test"
      p.apiKey = "abc"
      p.hotwords = "test"
      _ = try await client.testConnection(p)
      try (local ? Data(count: 1_048_577) : Data("fixture".utf8)).write(to: url)
      do {
        try await client.uploadAndTranscribe(url, p) { _ in }
        XCTFail("Unexpected transcript")
      } catch {
        XCTAssertTrue(error.localizedDescription.contains(local ? L10n.text("服务端上传上限", "server upload limit") : "HTML"))
      }
      XCTAssertFalse(FileManager.default.fileExists(atPath: url.sidecar.path))
    }
  }

  func testAdapters() async throws {
    Mock.deletes.withLock { $0 = 0 }
    defer { XCTAssertEqual(Mock.deletes.withLock { $0 }, 2) }
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [Mock.self]
    let client = ASRClient(session: URLSession(configuration: config), pollDelay: .zero)
    let dir = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "meeting.wav")
    try Data("fixture".utf8).write(to: url)
    for var p in Preferences().asrProfiles where p.detectedCapability != .appleOnDevice {
      p.apiKey = "abc"
      p.hotwords = "test"
      for host in ["HTTP://plain.test", "https://json.test/v1/"] {
        let enhanced = p.providerType == .m4Transcript
        p.baseURL = enhanced ? host : "https://fallback.test/v1"
        p.apiKey = enhanced ? "abc" : ""
        p.detectedCapability = .unknown
        p.enablePolish = host.contains("json")
        let result = try await client.testConnection(p)
        XCTAssertEqual(result.capability, enhanced ? .asyncEnhanced : .openaiStandard)
        XCTAssertEqual(result.maxUploadMB, enhanced ? 500 : nil)
        let updates = OSAllocatedUnfairLock(initialState: [String]())
        try await client.uploadAndTranscribe(url, p) { status in
          updates.withLock { $0.append(status) }
        }
        if p.providerType == .m4Transcript {
          XCTAssertTrue(updates.withLock { $0.contains(L10n.text("精校文本 72% · 14/20", "Polishing transcript 72% · 14/20")) })
        }
        XCTAssertEqual(
          try String(contentsOf: url.sidecar, encoding: .utf8),
          p.providerType == .m4Transcript ? "# words" : "words")
      }
    }
  }
}

final class ReleaseTests: XCTestCase {
  func testSystemLocaleMismatchHint() {
    let previous = L10n.current
    defer { L10n.set(previous) }
    for language in [ResolvedLanguage.zhHans, .en] {
      L10n.set(language)
      let hint = OnDeviceTranscriber.systemLocaleMismatchHint(selectedLanguage: "auto",
        preferredLanguages: ["en-CN", "zh-Hans-CN"], currentLocale: Locale(identifier: "en_IN"),
        resolvedLocaleID: "en_IN")
      XCTAssertTrue(hint?.contains(language == .zhHans ? "中文" : "Chinese") == true)
    }
    XCTAssertNil(OnDeviceTranscriber.systemLocaleMismatchHint(selectedLanguage: "zh",
      preferredLanguages: ["zh"], resolvedLocaleID: "en_IN"))
    XCTAssertNil(OnDeviceTranscriber.systemLocaleMismatchHint(selectedLanguage: "auto",
      preferredLanguages: ["en_US"], resolvedLocaleID: "en_US"))
    XCTAssertNil(OnDeviceTranscriber.systemLocaleMismatchHint(selectedLanguage: "auto",
      preferredLanguages: ["zh"], resolvedLocaleID: "zh_CN"))
  }

  func testOnDeviceModelErrorMessages() {
    let previous = L10n.current
    defer { L10n.set(previous) }
    for language in [ResolvedLanguage.zhHans, .en] {
      L10n.set(language)
      let message = L10n.errorMessage(OnDeviceModelError.downloadFailed(localeID: "en_IN", isNetworkError: true))
      XCTAssertTrue(message.contains("*.apple.com"))
      XCTAssertTrue(message.contains(language == .zhHans ? "听写" : "Dictation"))
      XCTAssertFalse(OnDeviceModelError.emptyTranscript.localizedDescription.isEmpty)
    }
  }

  func testLegacyAppleOnDeviceSeeding() throws {
    var prefs = Preferences()
    prefs.asrProfiles.removeAll { $0.detectedCapability == .appleOnDevice }
    prefs.selectedASRProfileID = try XCTUnwrap(prefs.asrProfiles.first?.id)
    let selected = prefs.selectedASRProfileID
    let data = try JSONEncoder().encode(prefs)
    let decoder = JSONDecoder()
    XCTAssertFalse(try decoder.decode(Preferences.self, from: data).asrProfiles.contains { $0.detectedCapability == .appleOnDevice })
    var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    legacy.removeValue(forKey: "hasSeededAppleOnDevice")
    let migrated = try decoder.decode(Preferences.self, from: JSONSerialization.data(withJSONObject: legacy))
    XCTAssertTrue(migrated.hasSeededAppleOnDevice)
    XCTAssertEqual(migrated.selectedASRProfileID, selected)
    XCTAssertEqual(migrated.asrProfiles.last?.detectedCapability, .appleOnDevice)
    let saved = try decoder.decode(Preferences.self, from: JSONEncoder().encode(migrated))
    XCTAssertEqual(saved.asrProfiles.filter { $0.detectedCapability == .appleOnDevice }.count, 1)
  }

  func testHasNonEmptyTranscript() {
    XCTAssertFalse(OnDeviceTranscriber.hasNonEmptyTranscript([]))
    XCTAssertFalse(OnDeviceTranscriber.hasNonEmptyTranscript([(0, ""), (1, " \n\t")]))
    XCTAssertTrue(OnDeviceTranscriber.hasNonEmptyTranscript([(0, " "), (1, " 你好 ")]))
  }

  func testMarkdown() {
    XCTAssertEqual(OnDeviceTranscriber.formatMarkdown(title: "Test",
      segments: [(0, " \n"), (5.8, " Hi "), (3599, "中"), (3600, "End")]),
      "# Test\n\n- [00:05] Hi\n- [59:59] 中\n- [1:00:00] End")
  }

  func testLocale() {
    for code in ["auto", "unknown"] {
      XCTAssertEqual(OnDeviceTranscriber.resolveLocale(for: code), .current)
    }
    for code in ["zh", "Chinese"] {
      XCTAssertEqual(OnDeviceTranscriber.resolveLocale(for: code).identifier, "zh_CN")
    }
    for code in ["en", "English"] {
      XCTAssertEqual(OnDeviceTranscriber.resolveLocale(for: code).identifier, "en_US")
    }
  }

  func testMigration() throws {
    var p = Preferences()
    XCTAssertFalse(p.hasCompletedOnboarding)
    XCTAssertTrue(p.globalHotKeyEnabled)
    p.globalHotKeyEnabled = false
    let data = try JSONEncoder().encode(p)
    let loaded = try JSONDecoder().decode(Preferences.self, from: data)
    XCTAssertFalse(loaded.globalHotKeyEnabled)
    XCTAssertFalse(loaded.hasCompletedOnboarding)
    XCTAssertEqual(loaded.active.detectedCapability, .appleOnDevice)
    XCTAssertEqual(loaded.active.baseURL, "")
    XCTAssertEqual(loaded.active.language, "auto")
    var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    old.removeValue(forKey: "hasCompletedOnboarding")
    old.removeValue(forKey: "globalHotKeyEnabled")
    let migrated = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: old))
    XCTAssertTrue(migrated.hasCompletedOnboarding)
    XCTAssertTrue(migrated.globalHotKeyEnabled)
  }

  func testPrivacy() {
    var p = Preferences()
    p.selectedASRProfileID = p.asrProfiles[2].id
    p.asrProfiles[2].apiKey = "secretKey"
    p.asrProfiles[2].baseURL = "https://user:password@example.org/?token=private"
    p.micDeviceUID = "privateDevice"
    let log = "date Recording stop\nMic error: /tmp/private/BoardMeeting.wav secretKey transcript https://user:password@example.org/?token=private"
    let report = DiagnosticExporter.buildReport(preferences: p, inputCount: 3, hasDefault: true,
      lidClosed: false, log: log)
    XCTAssertTrue(report.contains(L10n.text("录音已停止", "recording stopped", language: p.appLanguage.resolve())))
    for secret in ["secretKey", "example.org", "password", "private", "BoardMeeting", "transcript", "/Users/"] {
      XCTAssertFalse(report.contains(secret))
    }
  }

  func testLibraryCache() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "test.wav")
    let cache = root.appending(path: "cache.json")
    let library = RecordingLibrary(root: root, cacheURL: cache)
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441))
    buffer.frameLength = 441
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    XCTAssertEqual(library.scan().first?.duration, 0.01)
    func seed() throws {
      var dict = try JSONDecoder().decode([String: [String: Double]].self, from: Data(contentsOf: cache))
      dict[url.path]?["duration"] = 99
      try JSONEncoder().encode(dict).write(to: cache)
    }
    try seed()
    try Data().write(to: url.sidecar)
    XCTAssertEqual(library.scan().first?.duration, 99)
    XCTAssertEqual(library.scan().first?.transcript, true)
    let date = Date(timeIntervalSince1970: 1234567890)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    XCTAssertEqual(library.scan().first?.duration, 0.01)
    try seed()
    let handle = try FileHandle(forWritingTo: url)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data([0, 0]))
    try handle.close()
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    XCTAssertNotEqual(try XCTUnwrap(library.scan().first).duration, 99)
    try FileManager.default.removeItem(at: url)
    XCTAssertTrue(library.scan().isEmpty)
    XCTAssertTrue(try JSONDecoder().decode([String: [String: Double]].self, from: Data(contentsOf: cache)).isEmpty)
  }

  func testRecordingAgentContext() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))

    let stampedURL = URL(fileURLWithPath: "/tmp/recordings/2026-12-30_180028_Design Sync.m4a")
    let stamped = Recording(
      id: stampedURL,
      date: Date(timeIntervalSince1970: 0),
      size: 1024,
      duration: 3991,
      transcript: true
    )
    XCTAssertEqual(
      stamped.agentContext(characterCount: 30728, calendar: calendar),
      [
        "Title: Design Sync",
        "Recorded: 2026-12-30 18:00:28",
        "Duration: 1:06:31",
        "Characters: 30728",
        "Transcript: /tmp/recordings/2026-12-30_180028_Design Sync.md",
        "Audio: /tmp/recordings/2026-12-30_180028_Design Sync.m4a",
      ].joined(separator: "\n")
    )

    let plainURL = URL(fileURLWithPath: "/tmp/recordings/Standup.wav")
    let fallbackDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9, minute: 5, second: 3)))
    let plain = Recording(
      id: plainURL,
      date: fallbackDate,
      size: 512,
      duration: 125,
      transcript: false
    )
    XCTAssertEqual(
      plain.agentContext(calendar: calendar),
      [
        "Title: Standup",
        "Recorded: 2026-12-31 09:05:03",
        "Duration: 02:05",
        "Audio: /tmp/recordings/Standup.wav",
      ].joined(separator: "\n")
    )
  }

  func testImportAudio() throws {
    let root = try fixture()
    let external = try fixture()
    defer {
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: external)
    }

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
    let library = RecordingLibrary(root: root)

    func writeWav(at url: URL) throws {
      let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
      let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410))
      buffer.frameLength = 4410
      try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    // 1. Valid external WAV into YYYY-MM/ folder with timestamp prefix; original preserved.
    let src = external.appending(path: "ClientCall.wav")
    try writeWav(at: src)
    let first = try library.importAudio(from: src, organizeByMonth: true, calendar: calendar)
    XCTAssertTrue(FileManager.default.fileExists(atPath: src.path))
    XCTAssertTrue(first.deletingLastPathComponent().lastPathComponent.range(of: #"^\d{4}-(0[1-9]|1[012])$"#, options: .regularExpression) != nil)
    XCTAssertTrue(first.lastPathComponent.hasSuffix("_ClientCall.wav"))
    let scannedFirst = library.scan()
    XCTAssertEqual(scannedFirst.count, 1)
    XCTAssertEqual(scannedFirst[0].displayTitle, "ClientCall")
    XCTAssertGreaterThan(scannedFirst[0].duration, 0)

    // 2. Duplicate import avoids collision via "-2" suffix.
    let second = try library.importAudio(from: src, organizeByMonth: true, calendar: calendar)
    XCTAssertNotEqual(second.path, first.path)
    XCTAssertTrue(second.deletingPathExtension().lastPathComponent.hasSuffix("_ClientCall-2"))
    XCTAssertEqual(library.scan().count, 2)

    // 3. Re-importing file already inside root/YYYY-MM returns same URL without duplicating.
    let same = try library.importAudio(from: first, organizeByMonth: true, calendar: calendar)
    XCTAssertEqual(same.standardizedFileURL.path, first.standardizedFileURL.path)
    XCTAssertEqual(library.scan().count, 2)

    // 4. Pre-timestamped external file is not double-prefixed.
    let stampedSrc = external.appending(path: "2026-12-30_180028_External.wav")
    try writeWav(at: stampedSrc)
    let stampedDest = try library.importAudio(from: stampedSrc, organizeByMonth: true, calendar: calendar)
    XCTAssertEqual(stampedDest.deletingLastPathComponent().lastPathComponent, "2026-12")
    XCTAssertEqual(stampedDest.lastPathComponent, "2026-12-30_180028_External.wav")

    let alias = external.appending(path: "Alias.wav")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: src)
    let imported = try library.importAudio(from: alias, organizeByMonth: false)
    XCTAssertEqual(try imported.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile, true)
    let monthLink = root.appending(path: "2025-01")
    try FileManager.default.createSymbolicLink(at: monthLink, withDestinationURL: external)
    let linkedSource = external.appending(path: "2025-01-01_120000_Test.wav")
    try writeWav(at: linkedSource)
    XCTAssertThrowsError(try library.importAudio(from: linkedSource, organizeByMonth: true, calendar: calendar))
    XCTAssertFalse(library.scan().contains { $0.id.lastPathComponent == linkedSource.lastPathComponent })

    // 5. Unsupported and corrupt/empty files throw.
    let txt = external.appending(path: "notes.txt")
    try Data("hello".utf8).write(to: txt)
    XCTAssertThrowsError(try library.importAudio(from: txt, organizeByMonth: true, calendar: calendar))

    let corrupt = external.appending(path: "broken.mp3")
    try Data().write(to: corrupt)
    XCTAssertThrowsError(try library.importAudio(from: corrupt, organizeByMonth: true, calendar: calendar))
  }

  func testASRMimeTypes() {
    XCTAssertEqual(ASRClient.mimeType(for: URL(fileURLWithPath: "/tmp/a.AAC")), "audio/aac")
    XCTAssertEqual(ASRClient.mimeType(for: URL(fileURLWithPath: "/tmp/a.wav")), "audio/wav")
    XCTAssertEqual(ASRClient.mimeType(for: URL(fileURLWithPath: "/tmp/a.m4a")), "audio/mp4")
    XCTAssertEqual(ASRClient.mimeType(for: URL(fileURLWithPath: "/tmp/a.mp3")), "audio/mpeg")
    XCTAssertEqual(ASRClient.mimeType(for: URL(fileURLWithPath: "/tmp/a.flac")), "audio/flac")
    XCTAssertEqual(ASRClient.mimeType(for: URL(fileURLWithPath: "/tmp/a.aiff")), "audio/aiff")
    XCTAssertEqual(ASRClient.mimeType(for: URL(fileURLWithPath: "/tmp/a.caf")), "audio/x-caf")
    XCTAssertEqual(ASRClient.mimeType(for: URL(fileURLWithPath: "/tmp/a.bin")), "application/octet-stream")
  }
}
