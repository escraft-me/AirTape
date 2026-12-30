import AVFoundation
import AppKit

enum PermissionChecker {
  static var microphone: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
  static func request() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }
  static let dictation = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
  static let dictationFallback = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard?Dictation")!
  @MainActor static func openDictationSettings() {
    if !NSWorkspace.shared.open(dictation) { NSWorkspace.shared.open(dictationFallback) }
  }
  static let mic = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
  static let system = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
  @MainActor static func open(_ url: URL) { NSWorkspace.shared.open(url) }
}
