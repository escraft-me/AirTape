import SwiftUI

struct MenuBarView: View {
  static let width: CGFloat = 348
  @ObservedObject var app: AppViewModel
  let openMain: () -> Void
  let openSettings: () -> Void
  let dismiss: () -> Void
  let onHeightChange: (CGFloat) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      VStack(spacing: 10) {
        StatusLine(app: app)
        if app.writer != nil {
          Text(app.elapsed).font(.system(size: 30, weight: .semibold)).monospacedDigit()
          Meters(app: app)
        }
        RecordingButton(app: app)
      }.menuCard(padding: 12)

      VStack(spacing: 8) {
        let locked = app.busy || app.writer != nil
        source(L10n.text("系统音源", "System"), "speaker.wave.2", $app.captureSystem, locked: locked) {
          SystemSourcePicker(app: app).disabled(locked)
          IconAction(L10n.text("刷新应用", "Refresh Apps"), "arrow.clockwise", action: app.refreshApps).disabled(locked)
        }
        Divider().opacity(0.5)
        source(L10n.text("麦克风", "Mic"), "mic", $app.mic, locked: locked) {
          MicPicker(app: app).disabled(app.busy)
          IconAction(L10n.text("刷新设备", "Refresh Devices"), "arrow.clockwise", action: app.refreshInputDevices).disabled(app.busy)
        }
      }.menuCard()

      ClamshellBanner(app: app)
      if !app.message.isEmpty { FeedbackRow(app: app).menuCard() }
      if !app.recordings.isEmpty { recent }
      VStack(spacing: 2) {
        MenuActionRow(title: L10n.text("打开主窗口", "Open AirTape"), systemImage: "macwindow", shortcut: "⌘0") {
          dismiss()
          openMain()
        }
        MenuActionRow(title: L10n.text("设置…", "Settings…"), systemImage: "gearshape", shortcut: "⌘,") {
          dismiss()
          openSettings()
        }
        Divider().padding(.horizontal, 6).padding(.vertical, 2)
        MenuActionRow(title: L10n.text("退出 AirTape", "Quit AirTape"), systemImage: "power", shortcut: "⌘Q", role: .destructive) {
          dismiss()
          NSApp.terminate(nil)
        }
      }
    }
    .padding(10)
    .environment(\.locale, app.locale)
    .frame(width: Self.width)
    .fixedSize(horizontal: false, vertical: true)
    .background {
      GeometryReader { geometry in
        Color.clear.preference(key: PanelHeight.self, value: geometry.size.height)
      }
    }
    .onPreferenceChange(PanelHeight.self, perform: onHeightChange)
    .panelSurface()
  }

  private func source<Controls: View>(_ title: String, _ icon: String, _ enabled: Binding<Bool>,
                                      locked: Bool, @ViewBuilder controls: () -> Controls) -> some View {
    HStack(spacing: 6) {
      Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
      Text(title).lineLimit(1).frame(width: 58, alignment: .leading)
      Toggle(title, isOn: enabled).labelsHidden().toggleStyle(.switch).controlSize(.mini).disabled(locked)
      if enabled.wrappedValue {
        controls().controlSize(.small).lineLimit(1)
      } else {
        Spacer()
      }
    }.frame(height: 26)
  }

  private var recent: some View {
    VStack(spacing: 8) {
      HStack {
        Text(L10n.text("最近录音", "Recent Recordings")).font(.caption.weight(.medium)).foregroundStyle(.secondary).fixedSize()
        Spacer()
        Text(app.prefs.active.displayName).font(.caption2).foregroundStyle(.tertiary)
          .lineLimit(1).help(app.prefs.active.displayName)
      }
      ForEach(app.recordings.prefix(3)) { item in
        HStack(alignment: .center, spacing: 8) {
          PlayButton(app: app, url: item.id, diameter: 28)
          VStack(alignment: .leading, spacing: 2) {
            Text(item.displayTitle)
              .font(.system(size: 13, weight: .semibold))
              .lineLimit(1).truncationMode(.tail)
            Text(item.shortTimeLabel + " · " + AppViewModel.clock(item.duration))
              .font(.system(size: 11)).monospacedDigit()
              .foregroundStyle(Palette.muted).lineLimit(1)
          }
          .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
          .layoutPriority(1)
          if let transfer = app.transfers[item.id] {
            HStack(spacing: 4) {
              ProgressView().controlSize(.mini)
              Text(transfer.status).font(.caption).monospacedDigit()
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: 110, alignment: .trailing)
                .help(transfer.profile + " · " + transfer.status)
              IconAction(L10n.text("取消转写", "Cancel Transcription"), "xmark") { app.cancelUpload(item.id) }
            }.fixedSize(horizontal: true, vertical: false).layoutPriority(2)
          } else if item.transcript {
            Button(L10n.text("逐字稿", "Transcript")) { NSWorkspace.shared.open(item.id.sidecar) }
              .secondaryCapsule(compact: true).fixedSize().layoutPriority(2)
          } else {
            Button(L10n.text("转写", "Transcribe")) { app.upload(item.id) }
              .secondaryCapsule(compact: true).fixedSize().layoutPriority(2)
              .help(L10n.transcribeWith(app.prefs.active.displayName))
          }
          IconAction(L10n.text("在 Finder 中显示", "Reveal in Finder"), "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([item.id])
          }
        }
        .help(item.id.lastPathComponent)
      }
    }.menuCard()
  }
}

private enum PanelHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = nextValue()
  }
}

private extension View {
  func menuCard(padding: CGFloat = 10) -> some View {
    self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  @ViewBuilder
  func panelSurface() -> some View {
    let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
    if #available(macOS 26.0, *) {
      glassEffect(.regular, in: shape)
    } else {
      background(.regularMaterial, in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5).allowsHitTesting(false))
    }
  }
}

struct MenuActionRow: View {
  let title: String
  let systemImage: String
  let shortcut: String?
  let role: ButtonRole?
  let action: () -> Void
  @State private var hovered = false

  init(title: String, systemImage: String, shortcut: String? = nil, role: ButtonRole? = nil,
       action: @escaping () -> Void) {
    self.title = title
    self.systemImage = systemImage
    self.shortcut = shortcut
    self.role = role
    self.action = action
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    let fill = Color.primary.opacity(0.08)
    Button(role: role, action: action) {
      HStack {
        Image(systemName: systemImage).frame(width: 16)
        Text(title).foregroundStyle(role == .destructive && hovered ? Color.red : Color.primary)
        Spacer()
        if let shortcut {
          Text(shortcut).font(.caption).foregroundStyle(.tertiary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: 28)
      .padding(.horizontal, 8)
      .background(hovered ? fill : .clear, in: shape)
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
  }
}

struct StatusLine: View {
  @ObservedObject var app: AppViewModel
  @State private var pulse = false
  var body: some View {
    let live = app.writer != nil
    HStack {
      HStack(spacing: 6) {
        if let progress = app.savingProgress {
          let pct = Int(progress * 100)
          ProgressView().controlSize(.mini)
          Text(L10n.text("正在保存 \(pct)%", "Saving \(pct)%"))
        } else if live {
          Circle().fill(Palette.red).frame(width: 7, height: 7).opacity(pulse ? 0.4 : 1)
            .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { pulse = true } }
            .onDisappear { pulse = false }
          Text(L10n.text("正在录制", "Recording"))
        } else {
          Circle().fill(Palette.muted).frame(width: 7, height: 7)
          Text(L10n.text("就绪", "Ready"))
        }
      }.foregroundStyle(app.isSaving ? Color.accentColor : live ? Palette.red : Palette.muted).padding(.horizontal, 9).padding(
        .vertical, 4
      ).background(Color.primary.opacity(0.06), in: Capsule())
      Spacer()
      Text(app.captureModeLabel).foregroundStyle(Palette.muted)
    }.font(.system(size: 12, weight: .medium))
  }
}
struct Meters: View {
  @ObservedObject var app: AppViewModel
  var body: some View {
    VStack(spacing: 6) {
      ForEach(0..<2, id: \.self) { i in
        let off = (i == 0 && !app.captureSystem) || (i == 1 && !app.mic)
        let live = app.writer != nil && !off
        let db = app.levels[i]
        HStack(spacing: 10) {
          Text(i == 0 ? L10n.text("系统音", "System") : L10n.text("麦克风", "Mic")).frame(width: 48, alignment: .leading)
          SegmentedLevelMeter(db: live ? db : -100, color: i == 0 ? Palette.blue : Palette.green)
          Text(off ? L10n.text("已关闭", "Off") : !live ? L10n.text("待机", "Idle") : db < -60 ? "< -60 dB" : "\(Int(db)) dB")
            .monospacedDigit()
            .foregroundStyle(Palette.muted).frame(width: 56, alignment: .trailing)
        }.font(.system(size: 12))
      }
    }
  }
}
struct RecordingButton: View {
  @ObservedObject var app: AppViewModel
  var body: some View {
    let live = app.writer != nil
    Button {
      Task { await app.toggle() }
    } label: {
      HStack {
        if let progress = app.savingProgress {
          let pct = Int(progress * 100)
          ProgressView().controlSize(.small)
          Text(pct == 0 ? L10n.text("正在保存录音…", "Saving Recording…")
            : L10n.text("正在保存录音… \(pct)%", "Saving Recording… \(pct)%"))
        } else {
          Label(live ? L10n.text("停止并保存", "Stop & Save") : L10n.text("开始录音", "Start Recording"), systemImage: live ? "stop.fill" : "record.circle")
        }
      }.font(.headline).frame(maxWidth: .infinity, minHeight: 38)
    }
    .recordingPillStyle(recording: live).disabled(app.busy || app.isSaving || (!live && !app.canStartRecording))
    if !live && !app.canStartRecording {
      Text(L10n.text("请至少开启一个音源", "Enable at least one audio source")).font(.caption).foregroundStyle(.secondary)
    }
    if !app.silent.isEmpty {
      Label(app.silent, systemImage: "exclamationmark.triangle.fill").font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Palette.ink).padding(10).background(
          Palette.amber.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
  }
}
struct FeedbackRow: View {
  @ObservedObject var app: AppViewModel
  var body: some View {
    if !app.message.isEmpty {
      HStack {
        Text(app.message).lineLimit(3).font(.caption).help(app.message)
        Spacer()
        IconAction(L10n.text("关闭", "Close"), "xmark") { app.message = "" }
      }
    }
  }
}
struct PlayButton: View {
  @ObservedObject var app: AppViewModel
  let url: URL
  var diameter: CGFloat = 32
  @State private var hover = false
  var body: some View {
    let live = app.playing == url
    Button(live ? L10n.text("暂停", "Pause") : L10n.text("播放", "Play"), systemImage: live ? "pause.fill" : "play.fill") { app.play(url) }
      .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Palette.blue).frame(
        width: diameter, height: diameter
      ).background(Palette.blue.opacity(hover ? 0.18 : 0.09), in: Circle()).onHover { hover = $0 }
      .disabled(app.writer != nil || app.busy)
  }
}

struct ClamshellBanner: View {
  @ObservedObject var app: AppViewModel
  var body: some View {
    if !app.clamshellMicWarning.isEmpty {
      Label(app.clamshellMicWarning, systemImage: "exclamationmark.triangle.fill")
        .font(.callout.weight(.medium)).foregroundStyle(Palette.red)
        .fixedSize(horizontal: false, vertical: true).padding(10)
        .background(Palette.amber.opacity(0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
  }
}
