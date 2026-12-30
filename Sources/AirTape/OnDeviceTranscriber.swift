import Speech
import AVFoundation

enum OnDeviceModelState: Equatable, Sendable {
  case ready(localeID: String)
  case needsDownload(localeID: String)
  case unsupportedOS
  case unsupportedLanguage(localeID: String)
}

enum OnDeviceModelError: LocalizedError, Equatable, Sendable {
  case unsupportedOS
  case unsupportedLanguage(localeID: String)
  case downloadFailed(localeID: String, isNetworkError: Bool)
  case emptyTranscript

  var errorDescription: String? {
    switch self {
    case .unsupportedOS:
      L10n.text("Apple 本机转写需要 macOS 26+", "Apple on-device transcription requires macOS 26+")
    case .unsupportedLanguage(let id):
      L10n.text("此设备不支持本机转写（\(id)），请选择其他语言或服务。", "On-device transcription is unavailable for \(id) on this Mac. Choose another language or service.")
    case .downloadFailed(let localeID, _):
      L10n.text("离线语音模型下载失败（\(localeID)）。若使用代理或 VPN，请临时切直连或放行 *.apple.com 后重试；也可前往「系统设置 → 键盘 → 听写」添加对应语言离线语音包。",
        "Failed to download the on-device speech model (\(localeID)). If using a proxy or VPN, bypass *.apple.com or switch to a direct connection and retry—or add the language in System Settings → Keyboard → Dictation.")
    case .emptyTranscript:
      L10n.text("未识别到有效语音内容，请确认音频有声且转写语言设置正确。",
        "No speech detected. Check that the audio is audible and matches the selected transcription language.")
    }
  }
}

enum OnDeviceTranscriber {
  static func resolveLocale(for language: String) -> Locale {
    switch language.lowercased() {
    case "zh", "chinese": Locale(identifier: "zh_CN")
    case "en", "english": Locale(identifier: "en_US")
    default: .current
    }
  }

  static func resolvedLocaleIdentifier(for language: String) -> String {
    resolveLocale(for: language).identifier
  }

  static func formatMarkdown(title: String, segments: [(start: Double, text: String)]) -> String {
    let lines = segments.compactMap { segment -> String? in
      let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      let t = segment.start.isFinite ? Int(min(max(0, segment.start), Double(Int32.max))) : 0
      let stamp = t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
        : String(format: "%02d:%02d", t / 60, t % 60)
      return "- [\(stamp)] \(text)"
    }
    return "# \(title)\n\n" + lines.joined(separator: "\n")
  }

  static func systemLocaleMismatchHint(selectedLanguage: String,
    preferredLanguages: [String] = Locale.preferredLanguages, currentLocale: Locale = .current,
    resolvedLocaleID: String) -> String? {
    guard selectedLanguage.lowercased() == "auto",
      preferredLanguages.contains(where: { $0.lowercased().hasPrefix("zh") }),
      resolvedLocaleID.lowercased().prefix(while: { $0 != "_" && $0 != "-" }) == "en"
    else { return nil }
    return L10n.text("当前「跟随系统」实际使用 \(resolvedLocaleID)（英语）模型；如需转写中文录音，建议直接选择「中文」。",
      "Follow System currently resolves to \(resolvedLocaleID) (English). Choose Chinese explicitly to transcribe Mandarin recordings.")
  }

  static func modelState(for language: String) async -> OnDeviceModelState {
    guard #available(macOS 26.0, *) else { return .unsupportedOS }
    guard let (transcriber, locale) = await module(language) else {
      return .unsupportedLanguage(localeID: resolvedLocaleIdentifier(for: language))
    }
    switch await AssetInventory.status(forModules: [transcriber]) {
    case .installed: return .ready(localeID: locale.identifier)
    case .unsupported: return .unsupportedLanguage(localeID: locale.identifier)
    default: return .needsDownload(localeID: locale.identifier)
    }
  }

  static func downloadModel(for language: String,
    progress: (@Sendable (Double) -> Void)? = nil) async throws -> String {
    try Task.checkCancellation()
    guard #available(macOS 26.0, *) else { throw OnDeviceModelError.unsupportedOS }
    guard let (transcriber, locale) = await module(language) else {
      try Task.checkCancellation()
      throw OnDeviceModelError.unsupportedLanguage(localeID: resolvedLocaleIdentifier(for: language))
    }
    let id = locale.identifier
    do {
      let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
      try Task.checkCancellation()
      guard let request else { return id }
      DiagLog.shared.write("On-device model download started locale=\(id)")
      try await withThrowingTaskGroup(of: Void.self) { group in
        defer { group.cancelAll() }
        if let progress {
          group.addTask {
            while !Task.isCancelled {
              progress(request.progress.fractionCompleted)
              try await Task.sleep(for: .milliseconds(250))
            }
          }
        }
        try await request.downloadAndInstall()
      }
      try Task.checkCancellation()
      DiagLog.shared.write("On-device model download succeeded locale=\(id)")
      return id
    } catch {
      let ns = error as NSError
      if Task.isCancelled || error is CancellationError || (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled) {
        throw CancellationError()
      }
      DiagLog.shared.write("On-device model download failed locale=\(id) domain=\(ns.domain) code=\(ns.code)")
      let network = ns.domain == NSURLErrorDomain || ns.localizedDescription.localizedCaseInsensitiveContains("Network Error")
        || (ns.domain == "SFSpeechErrorDomain" && ns.code == 12)
        || (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.domain == NSURLErrorDomain
      throw OnDeviceModelError.downloadFailed(localeID: id, isNetworkError: network)
    }
  }

  static func hasNonEmptyTranscript(_ segments: [(start: Double, text: String)]) -> Bool {
    segments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  @available(macOS 26.0, *)
  private static func module(_ language: String) async -> (SpeechTranscriber, Locale)? {
    guard SpeechTranscriber.isAvailable,
      let locale = await SpeechTranscriber.supportedLocale(equivalentTo: resolveLocale(for: language))
    else { return nil }
    return (SpeechTranscriber(locale: locale, preset: .transcription), locale)
  }

  @available(macOS 26.0, *)
  static func transcribe(_ url: URL, language: String, progress: @escaping @Sendable (TransferLabel) -> Void) async throws {
    _ = try await downloadModel(for: language) { fraction in
      let suffix = fraction > 0 ? " \(Int(min(1, fraction) * 100))%" : ""
      progress(TransferLabel("下载离线语音模型" + suffix, "Downloading speech model" + suffix))
    }
    guard let (transcriber, _) = await module(language) else {
      throw OnDeviceModelError.unsupportedLanguage(localeID: resolvedLocaleIdentifier(for: language))
    }
    try Task.checkCancellation()
    progress(TransferLabel("本机转写中", "Transcribing on device"))
    let file = try AVAudioFile(forReading: url)
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    try await withTaskCancellationHandler {
      async let segments = collect(transcriber)
      do {
        _ = try await analyzer.analyzeSequence(from: file)
        try Task.checkCancellation()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let collected = try await segments
        try Task.checkCancellation()
        guard hasNonEmptyTranscript(collected) else { throw OnDeviceModelError.emptyTranscript }
        let markdown = formatMarkdown(title: url.deletingPathExtension().lastPathComponent,
                                      segments: collected)
        try Task.checkCancellation()
        try markdown.write(to: url.sidecar, atomically: true, encoding: .utf8)
      } catch {
        await analyzer.cancelAndFinishNow()
        throw error
      }
    } onCancel: {
      Task { await analyzer.cancelAndFinishNow() }
    }
  }

  @available(macOS 26.0, *)
  private static func collect(_ transcriber: SpeechTranscriber) async throws -> [(Double, String)] {
    var segments = [(Double, String)]()
    for try await result in transcriber.results {
      try Task.checkCancellation()
      segments.append((result.range.start.seconds, String(result.text.characters)))
    }
    return segments
  }
}
