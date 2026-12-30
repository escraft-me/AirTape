import AppKit

enum DiagnosticExporter {
  @MainActor static func report(_ app: AppViewModel) -> String {
    app.refreshInputDevices()
    return buildReport(preferences: app.prefs, inputCount: app.inputDevices.count,
      hasDefault: app.inputDevices.contains { $0.isDefault }, lidClosed: AudioCaptureEngine.isClamshellClosed(),
      log: (try? String(contentsOf: DiagLog.shared.fileURL, encoding: .utf8)) ?? "")
  }

  static func buildReport(preferences p: Preferences, inputCount: Int, hasDefault: Bool,
                          lidClosed: Bool, log: String) -> String {
    #if arch(arm64)
    let cpu = "arm64"
    #else
    let cpu = "x86_64"
    #endif
    let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    let version = raw.wholeMatch(of: /^[0-9]+\.[0-9]+\.[0-9]+$/) == nil ? "1.0.0" : raw
    let language = p.appLanguage.resolve()
    func label(_ zh: String, _ en: String) -> String { L10n.text(zh, en, language: language) }
    func flag(_ value: Bool) -> String { value ? label("是", "Yes") : label("否", "No") }
    // Only emit constants. Even a device name or localized error can contain secrets.
    let events = log.split(separator: "\n").suffix(80).map { line -> String in
      switch String(line).split(separator: " ", maxSplits: 1).last.map(String.init) ?? "" {
      case "Recording stop": label("录音已停止", "recording stopped")
      case "Mic permission denied": label("麦克风访问被拒绝", "microphone denied")
      case "Input route changed": label("输入设备已更改", "input changed")
      case "Output changed; rebuilding system tap": label("输出设备已更改", "output changed")
      case "No microphone available": label("麦克风不可用", "microphone unavailable")
      default: label("[已隐藏]", "[redacted]")
      }
    }
    return """
    AirTape \(version)
    macOS \(ProcessInfo.processInfo.operatingSystemVersionString) / \(cpu)
    \(label("输入设备", "Inputs")): \(inputCount), \(label("默认设备可用", "Default available")): \(flag(hasDefault))
    \(label("自选麦克风", "Custom microphone")): \(flag(!p.micDeviceUID.isEmpty))
    \(label("已合盖", "Lid closed")): \(flag(lidClosed))
    \(p.channelMode == .stereoSplit ? label("双声道分轨", "Stereo Split") : label("单声道混音", "Mono Mix")) / \(p.outputFormat.rawValue.uppercased())
    \(label("降噪", "Noise reduction")): \(flag(p.micNoiseFilter)), \(label("快捷键", "Shortcut")): \(flag(p.globalHotKeyEnabled))
    \(label("事件（按时间顺序）", "Events (oldest first)")):
    \(events.joined(separator: "\n"))
    """
  }
}
