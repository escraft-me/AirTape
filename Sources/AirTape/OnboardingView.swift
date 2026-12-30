import SwiftUI
import AVFoundation

struct OnboardingView: View {
  @ObservedObject var app: AppViewModel
  let finish: () -> Void
  @State private var permissions = false
  @State private var status = PermissionChecker.microphone
  @Environment(\.scenePhase) private var phase

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Image(systemName: permissions ? "lock.shield" : "waveform.circle.fill")
        .font(.system(size: 44)).foregroundStyle(Color.accentColor)
      Text(permissions ? L10n.text("开启录音权限", "Set Up Permissions") : L10n.text("欢迎使用 AirTape", "Welcome to AirTape")).font(.largeTitle.bold())
      if permissions {
        Label(status == .authorized ? L10n.text("麦克风已授权", "Microphone Access Granted") : L10n.text("麦克风 · 录制自己的声音", "Microphone · Record your voice"), systemImage: "mic")
        if status == .notDetermined {
          Button(L10n.text("允许麦克风访问", "Allow Microphone Access")) {
            Task {
              _ = await PermissionChecker.request()
              status = PermissionChecker.microphone
            }
          }
        } else if status != .authorized {
          Button(L10n.text("麦克风访问受限，打开系统设置", "Open Microphone Settings")) { PermissionChecker.open(PermissionChecker.mic) }
        }
        Divider()
        Label(L10n.text("系统音频 · 录制对方的声音", "System Audio · Record other participants"), systemImage: "speaker.wave.2")
        Text(L10n.text("首次录制时，请允许 AirTape 录制系统音频。你可以在系统设置的“屏幕与系统音频录制”中管理权限。", "Allow AirTape to record system audio when prompted. You can change this in System Settings under Screen & System Audio Recording.")).foregroundStyle(.secondary)
        Button(L10n.text("打开系统设置", "Open System Settings")) { PermissionChecker.open(PermissionChecker.system) }
      } else {
        Label(L10n.text("直接录制系统声音，无需虚拟声卡", "Record system audio without a virtual audio device"), systemImage: "speaker.wave.2")
        Label(L10n.text("双声道分轨，分别保留自己与对方的声音", "Keep your microphone and system audio on separate channels"), systemImage: "waveform")
        Label(L10n.text("录音保存在这台 Mac 上", "Store recordings on this Mac"), systemImage: "lock")
        Label(L10n.text("使用 Apple 本机转写（macOS 26+）或 OpenAI 兼容服务", "Transcribe on this Mac (macOS 26+) or with an OpenAI-compatible service"), systemImage: "text.bubble")
      }
      Divider()
      HStack {
        Button(permissions ? L10n.text("上一步", "Back") : L10n.text("稍后设置", "Set Up Later")) {
          if permissions { permissions = false } else { finish() }
        }
        Spacer()
        Button(permissions ? L10n.text("完成", "Done") : L10n.text("继续", "Continue")) {
          if permissions { finish() } else { permissions = true }
        }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
      }
    }.environment(\.locale, app.locale).padding(28).frame(width: 470)
      .onChange(of: phase) { _, _ in status = PermissionChecker.microphone }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        status = PermissionChecker.microphone
      }
  }
}
