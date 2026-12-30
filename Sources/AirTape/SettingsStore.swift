import Foundation

enum Output: String, Codable { case m4a, wav }
enum Mode: String, Codable { case stereoSplit, monoMix }
enum Provider: String, Codable { case m4Transcript, openaiCompatible }

enum ASRCapability: String, Codable, Sendable { case unknown, asyncEnhanced, openaiStandard, appleOnDevice }

struct ASRProfile: Codable, Identifiable {
  static var apple: Self {
    Self(name: L10n.text("Apple 本机转写（免配置）", "Apple On-Device (No Setup)"), baseURL: "", language: "auto", detectedCapability: .appleOnDevice)
  }
  var id = UUID()
  var displayName: String { displayName(language: L10n.current) }

  func displayName(language: ResolvedLanguage) -> String {
    switch name {
    case "本地转写服务", "Local Transcription": L10n.text("本地转写服务", "Local Transcription", language: language)
    case "OpenAI 兼容服务", "OpenAI-Compatible": L10n.text("OpenAI 兼容服务", "OpenAI-Compatible", language: language)
    case "Apple 本地离线转写（免配置）", "Apple 本机转写（免配置）", "Apple On-Device (No Setup)": L10n.text("Apple 本机转写（免配置）", "Apple On-Device (No Setup)", language: language)
    default: name
    }
  }
  var name: String
  var providerType: Provider = .openaiCompatible
  var baseURL: String
  var apiKey = ""
  var model = "whisper-1"
  var scene = "meeting"
  var language = "zh"
  var enableDiarization = true
  var numSpeakers = 0
  var enablePolish = true
  var hotwords = ""
  var detectedCapability: ASRCapability = .unknown
}

extension ASRProfile {
  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? id
    name = try values.decode(String.self, forKey: .name)
    baseURL = try values.decode(String.self, forKey: .baseURL)
    apiKey = try values.decodeIfPresent(String.self, forKey: .apiKey) ?? apiKey
    model = try values.decodeIfPresent(String.self, forKey: .model) ?? model
    scene = try values.decodeIfPresent(String.self, forKey: .scene) ?? scene
    language = try values.decodeIfPresent(String.self, forKey: .language) ?? language
    enableDiarization = try values.decodeIfPresent(Bool.self, forKey: .enableDiarization) ?? enableDiarization
    numSpeakers = try values.decodeIfPresent(Int.self, forKey: .numSpeakers) ?? numSpeakers
    enablePolish = try values.decodeIfPresent(Bool.self, forKey: .enablePolish) ?? enablePolish
    hotwords = try values.decodeIfPresent(String.self, forKey: .hotwords) ?? hotwords
    providerType = try values.decodeIfPresent(Provider.self, forKey: .providerType) ?? .openaiCompatible
    detectedCapability = try values.decodeIfPresent(ASRCapability.self, forKey: .detectedCapability)
      ?? (providerType == .m4Transcript ? .asyncEnhanced : .openaiStandard)
  }
}

struct Preferences: Codable {
  var appLanguage = AppLanguage.system
  var globalHotKeyEnabled = true
  var hasCompletedOnboarding = false
  var micNoiseFilter = true
  var micDeviceUID = ""
  var hideDockIcon = false
  var archiveDirectory = URL.documentsDirectory.appending(path: "MeetingRecordings")
  var organizeByMonth = true
  var outputFormat = Output.m4a
  var channelMode = Mode.stereoSplit
  var autoUploadAfterStop = false
  var hasSeededAppleOnDevice = true
  var asrProfiles: [ASRProfile] = [
    .apple,
    ASRProfile(name: L10n.text("本地转写服务", "Local Transcription"), providerType: .m4Transcript, baseURL: "http://127.0.0.1:8765", language: "auto"),
    ASRProfile(
      name: L10n.text("OpenAI 兼容服务", "OpenAI-Compatible"), providerType: .openaiCompatible,
      baseURL: "https://api.openai.com/v1", detectedCapability: .openaiStandard),
  ]
  var selectedASRProfileID: UUID
  init() { selectedASRProfileID = asrProfiles[0].id }
  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    appLanguage = try values.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system
    globalHotKeyEnabled = try values.decodeIfPresent(Bool.self, forKey: .globalHotKeyEnabled) ?? true
    hasCompletedOnboarding = try values.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? true
    micNoiseFilter = try values.decodeIfPresent(Bool.self, forKey: .micNoiseFilter) ?? true
    micDeviceUID = try values.decodeIfPresent(String.self, forKey: .micDeviceUID) ?? ""
    hideDockIcon = try values.decodeIfPresent(Bool.self, forKey: .hideDockIcon) ?? false
    archiveDirectory = try values.decode(URL.self, forKey: .archiveDirectory)
    organizeByMonth = try values.decode(Bool.self, forKey: .organizeByMonth)
    outputFormat = try values.decode(Output.self, forKey: .outputFormat)
    channelMode = try values.decode(Mode.self, forKey: .channelMode)
    autoUploadAfterStop = try values.decode(Bool.self, forKey: .autoUploadAfterStop)
    asrProfiles = try values.decode([ASRProfile].self, forKey: .asrProfiles)
    hasSeededAppleOnDevice = try values.decodeIfPresent(Bool.self, forKey: .hasSeededAppleOnDevice) ?? false
    if !hasSeededAppleOnDevice {
      if !asrProfiles.contains(where: { $0.detectedCapability == .appleOnDevice }) {
        asrProfiles.append(.apple)
      }
      hasSeededAppleOnDevice = true
    }
    selectedASRProfileID = try values.decode(UUID.self, forKey: .selectedASRProfileID)
  }
  var index: Int { asrProfiles.firstIndex { $0.id == selectedASRProfileID } ?? 0 }
  var active: ASRProfile { asrProfiles[index] }
}

protocol Storage {
  func read(_ key: String) throws -> Data?
  func write(_ data: Data, _ key: String) throws
}

struct LocalFiles: Storage {
  let root = URL.applicationSupportDirectory.appending(path: "me.escraft.airtape")
  func read(_ key: String) throws -> Data? {
    let url = root.appending(path: key)
    return FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
  }
  func write(_ data: Data, _ key: String) throws {
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = root.appending(path: key)
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }
}

struct SettingsStore {
  let storage: any Storage
  func load() throws -> Preferences {
    guard let data = try storage.read("settings.json") else { return Preferences() }
    var p = try JSONDecoder().decode(Preferences.self, from: data)
    let keys = try storage.read("credentials.json").map {
      try JSONDecoder().decode([String: String].self, from: $0)
    }
    for i in p.asrProfiles.indices {
      p.asrProfiles[i].apiKey = keys?[p.asrProfiles[i].id.uuidString] ?? ""
    }
    return p
  }
  func save(_ value: Preferences) throws {
    var p = value
    var keys = [String: String]()
    for i in p.asrProfiles.indices {
      keys[p.asrProfiles[i].id.uuidString] = p.asrProfiles[i].apiKey
      p.asrProfiles[i].apiKey = ""
    }
    try storage.write(JSONEncoder().encode(keys), "credentials.json")
    try storage.write(JSONEncoder().encode(p), "settings.json")
  }
}

struct Failure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
