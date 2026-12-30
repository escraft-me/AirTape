import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  weak var model: AppViewModel?
  var openMain: (() -> Void)?
  var openSettings: (() -> Void)?
  private var statusBar: StatusBarController?
  weak var mainWindow: NSWindow?
  weak var settingsWindow: NSWindow?

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard let app = model else { return }
    app.applyDockPolicy()
    statusBar = StatusBarController(app: app, openMain: { [weak self] in self?.showMain() },
                                    openSettings: { [weak self] in self?.showSettings() })
  }

  func showMain() {
    present(\.mainWindow, action: openMain)
  }

  private func showSettings() {
    present(\.settingsWindow, action: openSettings)
  }

  private func present(_ key: KeyPath<AppDelegate, NSWindow?>, action: (() -> Void)?) {
    statusBar?.hide()
    NSApp.activate(ignoringOtherApps: true)
    action?()
    DispatchQueue.main.async { [weak self] in
      guard let window = self?[keyPath: key] else { return }
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
    }
  }

  func applicationWillTerminate(_ notification: Notification) { model?.shortcut.unregister() }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let model, model.writer != nil || model.busy || model.savingProgress != nil || !model.transfers.isEmpty else {
      return .terminateNow
    }
    let alert = NSAlert()
    alert.messageText = L10n.text("正在录制或转写中", "Recording or Transcription in Progress")
    alert.informativeText = L10n.text("现在退出可能会中断当前录音或转写任务。", "Quitting now may interrupt active recordings or transcriptions.")
    alert.addButton(withTitle: L10n.text("继续运行", "Keep Running"))
    alert.addButton(withTitle: L10n.text("仍要退出", "Quit Anyway"))
    return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    showMain()
    return false
  }
}

@main struct AirTapeApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @StateObject private var app = AppViewModel()
  @Environment(\.openWindow) private var openWindow

  @Environment(\.openSettings) private var openSettings

  var body: some Scene {
    let _ = delegate.model = app
    let _ = delegate.openMain = { [openWindow] in openWindow(id: "main") }
    let _ = delegate.openSettings = { [openSettings] in openSettings() }
    Window("AirTape", id: "main") {
      MainWindowView(app: app)
        .environment(\.locale, app.locale)
        .sheet(isPresented: Binding(get: { !app.prefs.hasCompletedOnboarding }, set: {
          if !$0 { app.prefs.hasCompletedOnboarding = true }
        })) { OnboardingView(app: app) { app.prefs.hasCompletedOnboarding = true }.environment(\.locale, app.locale) }
        .background(WindowReference { [weak delegate] in delegate?.mainWindow = $0 })
        .frame(minWidth: 800, minHeight: 560)
    }
    .defaultSize(width: 960, height: 640)
    .commands {
      CommandGroup(after: .newItem) {
        Button(L10n.text("导入音频…", "Import Audio…", language: app.language)) {
          app.promptImportAudio()
        }
        .keyboardShortcut("i", modifiers: .command)
      }
      CommandGroup(after: .windowArrangement) {
        Button(L10n.text("打开主窗口", "Open AirTape", language: app.language)) {
          delegate.showMain()
        }
        .keyboardShortcut("0", modifiers: .command)
      }
    }

    Settings {
      SettingsView(app: app)
        .environment(\.locale, app.locale)
        .background(WindowReference { [weak delegate] in delegate?.settingsWindow = $0 })
    }
  }
}

private struct WindowReference: NSViewRepresentable {
  let attach: (NSWindow) -> Void

  final class Probe: NSView {
    var attach: ((NSWindow) -> Void)?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let window { attach?(window) }
    }
  }

  func makeNSView(context: Context) -> Probe {
    let view = Probe()
    view.attach = attach
    return view
  }

  func updateNSView(_ view: Probe, context: Context) {}
}
