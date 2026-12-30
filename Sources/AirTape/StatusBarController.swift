import AppKit
import Combine
import SwiftUI

@MainActor
private final class StatusPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

@MainActor
final class StatusBarController: NSObject {
  private let app: AppViewModel
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let panel = StatusPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
  private var subscriptions = Set<AnyCancellable>()
  private var monitors: [Any] = []

  init(app: AppViewModel, openMain: @escaping () -> Void, openSettings: @escaping () -> Void) {
    self.app = app
    super.init()
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.isMovableByWindowBackground = false
    panel.hidesOnDeactivate = false
    let host = NSHostingView(rootView: MenuBarView(
      app: app, openMain: openMain, openSettings: openSettings,
      dismiss: { [weak self] in self?.hide() },
      onHeightChange: { [weak self] height in self?.resize(height) }))
    host.sizingOptions = [.intrinsicContentSize]
    panel.contentView = host
    statusItem.button?.target = self
    statusItem.button?.action = #selector(toggle)
    app.$writer.map { $0 != nil }.removeDuplicates()
      .combineLatest(app.$savingProgress.map { $0 != nil }.removeDuplicates(), app.$elapsed.removeDuplicates(), app.$prefs.map(\.appLanguage).removeDuplicates())
      .sink { [weak self] recording, saving, elapsed, language in
        self?.updateButton(recording: recording, saving: saving, elapsed: elapsed, language: language.resolve())
      }.store(in: &subscriptions)
  }

  isolated deinit {
    removeMonitors()
    panel.orderOut(nil)
    NSStatusBar.system.removeStatusItem(statusItem)
  }

  private func updateButton(recording: Bool, saving: Bool, elapsed: String, language: ResolvedLanguage) {
    guard let button = statusItem.button else { return }
    if recording {
      let symbol = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: L10n.text("正在录制", "Recording", language: language))
      let image = symbol?.withSymbolConfiguration(.init(paletteColors: [.white, .systemRed]))
      image?.isTemplate = false
      button.image = image
      button.imagePosition = .imageLeading
      button.attributedTitle = NSAttributedString(string: " " + elapsed, attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
      ])
    } else {
      let image = NSImage(systemSymbolName: "waveform", accessibilityDescription: saving ? L10n.text("正在保存录音", "Saving recording", language: language) : "AirTape")
      image?.isTemplate = true
      button.image = image
      button.title = ""
      button.attributedTitle = NSAttributedString(string: "")
      button.imagePosition = .imageOnly
    }
  }

  @objc private func toggle() {
    if panel.isVisible { hide() } else { show() }
  }

  private func show() {
    guard let button = statusItem.button, let window = button.window, let screen = window.screen,
          let host = panel.contentView else { return }
    app.refreshInputDevices()
    app.refreshApps()
    app.refresh()
    let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
    let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
    let width = MenuBarView.width
    let x = min(max(anchor.midX - width / 2, bounds.minX), bounds.maxX - width)
    let top = min(anchor.minY - 6, screen.visibleFrame.maxY)
    let height = min(ceil(host.fittingSize.height), top - bounds.minY)
    panel.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: true)
    panel.makeKeyAndOrderFront(nil)
    panel.invalidateShadow()
    installMonitors()
  }

  private func resize(_ measured: CGFloat) {
    guard panel.isVisible, measured > 0 else { return }
    var frame = panel.frame
    let bottom = panel.screen.map { $0.visibleFrame.minY + 8 } ?? 0
    let height = min(ceil(measured), frame.maxY - bottom)
    guard height > 0, frame.height != height else { return }
    frame.origin.y = frame.maxY - height
    frame.size.height = height
    panel.setFrame(frame, display: true)
    panel.invalidateShadow()
  }

  func hide() {
    removeMonitors()
    panel.orderOut(nil)
  }

  private func installMonitors() {
    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
    if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
      Task { @MainActor in self?.hide() }
    }) {
      monitors.append(global)
    }
    // AppKit delivers local event monitors synchronously on the main thread.
    if let local = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown), handler: {
      [weak self] event in
      let consumed = MainActor.assumeIsolated {
        guard let self, self.panel.isVisible else { return false }
        if event.type == .keyDown {
          guard event.keyCode == 53 else { return false }
          self.hide()
          return true
        }
        if let win = event.window, win != self.panel, win != self.statusItem.button?.window,
           !NSStringFromClass(type(of: win)).contains("Menu") {
          self.hide()
        }
        return false
      }
      return consumed ? nil : event
    }) {
      monitors.append(local)
    }
  }

  private func removeMonitors() {
    monitors.forEach { NSEvent.removeMonitor($0) }
    monitors.removeAll()
  }
}
