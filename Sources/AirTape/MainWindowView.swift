import SwiftUI

private enum LibraryFilter: Hashable, CaseIterable {
  case all, transcribed, pending

  var label: String {
    switch self {
    case .all: L10n.text("全部", "All")
    case .transcribed: L10n.text("已转写", "Transcribed")
    case .pending: L10n.text("待转写", "Pending")
    }
  }
}

struct MainWindowView: View {
  @ObservedObject var app: AppViewModel
  @State private var columnVisibility: NavigationSplitViewVisibility = .all
  @State private var filter = LibraryFilter.all
  @State private var query = ""
  @State private var isDropTargeted = false
  @Environment(\.openSettings) private var openSettings
  var body: some View {
    NavigationSplitView(columnVisibility: $columnVisibility) {
      VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 12) {
          VStack(spacing: 8) {
            StatusLine(app: app)
            Spacer(minLength: 4)
            Text(app.elapsed)
              .font(.system(size: 40, weight: .semibold))
              .monospacedDigit()
              .tracking(-0.8)
            Spacer(minLength: 4)
            Meters(app: app)
            RecordingButton(app: app)
              .padding(.top, 4)
          }
          .frame(minHeight: 166, maxHeight: .infinity)
          .modifier(CardSurface(role: .sidebar, padding: 16))
          ClamshellBanner(app: app)
          FeedbackRow(app: app)
          if app.pending.count > 1 {
            ScrollView { pendingRows }.frame(maxHeight: 72)
          } else if !app.pending.isEmpty {
            pendingRows
          }
          CaptureCard(app: app).controlSize(app.pending.isEmpty ? .regular : .small)
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 12)
        Divider()
        sidebarFooter
      }
      .navigationSplitViewColumnWidth(min: 310, ideal: 346, max: 380)
    } detail: {
      library
        .navigationTitle(L10n.text("录音库", "Recordings"))
        .navigationSubtitle(L10n.recordingCount(app.recordings.count))
        .toolbar {
          ToolbarItemGroup(placement: .primaryAction) {
            Group {
              Button(L10n.text("导入音频…", "Import Audio…"), systemImage: "plus", action: app.promptImportAudio)
                .help(L10n.text("导入外部音频（⌘I）", "Import External Audio (⌘I)"))
              Button(L10n.text("刷新", "Refresh"), systemImage: "arrow.clockwise", action: app.refresh).help(L10n.text("刷新", "Refresh"))
              Button(L10n.text("打开录音文件夹", "Open Recordings Folder"), systemImage: "folder", action: app.openFolder).help(L10n.text("打开录音文件夹", "Open Recordings Folder"))
              Button(L10n.text("设置", "Settings"), systemImage: "gearshape") { openSettings() }.help(L10n.text("设置", "Settings"))
            }
            .labelStyle(.iconOnly)
            .imageScale(.medium)
          }
        }
    }
    .onAppear {
      app.refreshApps()
      app.refresh()
      app.refreshInputDevices()
    }
  }
  private var sidebarFooter: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 0) {
        Button {
          app.settingsTab = .speech
          openSettings()
        } label: {
          Badge(text: L10n.text("转写 · ", "Transcribe · ") + app.prefs.active.displayName, color: Palette.blue)
        }
        Spacer(minLength: 6)
        Badge(
          text: app.prefs.outputFormat.rawValue.uppercased()
            + (app.prefs.micNoiseFilter ? L10n.text(" · 降噪", " · Noise Reduction") : ""))
      }
      Button {
        app.openFolder()
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "folder")
          Text(app.prefs.archiveDirectory.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }.help(app.prefs.archiveDirectory.path)
    }
    .buttonStyle(.plain)
    .font(.system(size: 12))
    .foregroundStyle(Palette.muted)
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
  }

  private var pendingRows: some View {
    VStack(spacing: 4) {
      ForEach(app.pending) { session in
        HStack {
          Text(L10n.text("录音中断 · ", "Interrupted · ") + session.title).lineLimit(1)
          Spacer()
          Button(L10n.text("恢复", "Recover")) { Task { await app.recover(session) } }.secondaryCapsule(compact: true)
          IconAction(L10n.text("丢弃", "Discard"), "trash") {
            app.perform {
              try FileManager.default.trashItem(
                at: session.directory(app.prefs.archiveDirectory), resultingItemURL: nil)
              app.refresh()
            }
          }
        }.disabled(app.busy || app.writer != nil).padding(.horizontal, 6).background(
          Palette.amber.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
      }
    }
  }
  private var library: some View {
    VStack(spacing: 14) {
      if !app.recordings.isEmpty {
        HStack(spacing: 12) {
          HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
              .foregroundStyle(.secondary)
              .font(.system(size: 13))
            TextField(L10n.text("搜索录音", "Search recordings"), text: $query)
              .textFieldStyle(.plain)
            if !query.isEmpty {
              Button {
                query = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .foregroundStyle(.secondary)
              }
              .buttonStyle(.plain)
              .help(L10n.text("清除搜索", "Clear search"))
            }
          }
          .padding(.horizontal, 9)
          .frame(height: 28)
          .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
              .allowsHitTesting(false)
          )
          .frame(minWidth: 140, maxWidth: .infinity)
          Picker(L10n.text("转写状态", "Transcription Status"), selection: $filter) {
            ForEach(LibraryFilter.allCases, id: \.self) { Text($0.label).tag($0) }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .fixedSize()
        }
      }
      let results = app.recordings.filter {
        $0.matches(query) && (filter == .all || $0.transcript == (filter == .transcribed))
      }
      if results.isEmpty {
        VStack(spacing: 12) {
          let empty = app.recordings.isEmpty
          Image(systemName: empty ? "waveform.badge.mic" : "magnifyingglass").font(
            .system(size: 40, weight: .light)
          ).foregroundStyle(Palette.blue)
          Text(empty ? L10n.text("暂无录音", "No Recordings") : L10n.text("没有匹配的录音", "No Matching Recordings")).font(.system(size: 18, weight: .semibold))
          Text(empty ? L10n.text("停止并保存后，你的第一条录音会出现在这里。", "Your first recording will appear here when you stop and save it.") : L10n.text("试试其他标题或日期。", "Try another title or date.")).foregroundStyle(Palette.muted)
          if empty {
            Button(L10n.text("导入音频…", "Import Audio…"), systemImage: "waveform.badge.plus", action: app.promptImportAudio)
              .labelStyle(.titleAndIcon)
              .secondaryCapsule()
          }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 12) {
            ForEach(results) { item in LibraryRow(app: app, item: item) }
          }
        }
      }
    }
    .padding([.horizontal, .bottom], 24)
    .padding(.top, app.recordings.isEmpty ? 24 : 16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .textBackgroundColor))
    .overlay {
      if isDropTargeted {
        ZStack {
          RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Palette.blue.opacity(0.08))
            .overlay(
              RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Palette.blue.opacity(0.65), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            )
            .padding(14)
          Label(L10n.text("松开以导入音频", "Drop to Import Audio"), systemImage: "waveform.badge.plus")
            .labelStyle(.titleAndIcon)
            .multilineTextAlignment(.center)
            .font(.headline)
            .foregroundStyle(.primary)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
        }
        .allowsHitTesting(false)
      }
    }
    .dropDestination(for: URL.self) { items, _ in
      let fileURLs = items.filter(\.isFileURL)
      guard !fileURLs.isEmpty else { return false }
      app.importAudio(from: fileURLs)
      return true
    } isTargeted: { targeted in
      isDropTargeted = targeted
    }
  }
}

struct SystemSourcePicker: View {
  @ObservedObject var app: AppViewModel
  var body: some View {
    Picker(L10n.text("系统音源", "System Audio"), selection: $app.pid) {
      Text(L10n.text("全部系统音频", "All System Audio")).tag(pid_t(0))
      ForEach(app.apps, id: \.processIdentifier) { item in
        Label {
          Text(item.localizedName ?? String(item.processIdentifier))
        } icon: {
          if let icon = item.icon {
            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
          }
        }.tag(item.processIdentifier)
      }
    }.labelsHidden().frame(maxWidth: .infinity)
  }
}

struct MicPicker: View {
  @ObservedObject var app: AppViewModel
  var body: some View {
    Picker(L10n.text("麦克风设备", "Microphone"), selection: $app.prefs.micDeviceUID) {
      Text(L10n.text("跟随系统默认（\(app.defaultInputDeviceName)）", "System Default (\(app.defaultInputDeviceName))")).tag("")
      ForEach(app.inputDevices) { input in Text(input.name).tag(input.uid) }
      if !app.prefs.micDeviceUID.isEmpty
        && !app.inputDevices.contains(where: { $0.uid == app.prefs.micDeviceUID })
      {
        Text(L10n.text("设备离线 · 使用系统默认", "Device offline · Using default")).tag(app.prefs.micDeviceUID)
      }
    }.labelsHidden().lineLimit(1).frame(maxWidth: .infinity)
  }
}
private struct CaptureCard: View {
  @ObservedObject var app: AppViewModel
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      let locked = app.busy || app.writer != nil
      VStack(alignment: .leading, spacing: 4) {
        Text(L10n.text("录音标题", "Title")).fontWeight(.medium)
        TextField(L10n.text("可选，留空按时间命名", "Optional, defaults to timestamp"), text: $app.title).disabled(locked).textFieldStyle(.plain)
          .padding(.horizontal, 9).padding(.vertical, 5).background(
            Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Toggle(L10n.text("系统音源", "System Audio"), isOn: $app.captureSystem).toggleStyle(.switch).controlSize(.small).disabled(locked)
          Spacer()
          Button(action: app.refreshApps) {
            Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
          }
          .buttonStyle(.borderless)
          .foregroundStyle(Palette.muted)
          .help(L10n.text("刷新应用", "Refresh Apps"))
          .disabled(locked || !app.captureSystem)
        }
        SystemSourcePicker(app: app).disabled(locked || !app.captureSystem)
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Toggle(L10n.text("麦克风", "Microphone"), isOn: $app.mic).toggleStyle(.switch).controlSize(.small)
            .disabled(locked)
          Spacer()
          Button(action: app.refreshInputDevices) {
            Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
          }
          .buttonStyle(.borderless)
          .foregroundStyle(Palette.muted)
          .help(L10n.text("刷新设备", "Refresh Devices"))
          .disabled(!app.mic || app.busy)
        }
        MicPicker(app: app).disabled(!app.mic || app.busy)
      }
    }.modifier(CardSurface(role: .sidebar, padding: 14))
  }
}

struct LibraryRow: View {
  @Environment(\.openSettings) private var openSettings
  @ObservedObject var app: AppViewModel
  let item: Recording
  @State private var editing = false
  @State private var title = ""
  @State private var hover = false
  private enum CopyFeedback { case info, markdown }
  @State private var copied: CopyFeedback?
  @State private var copyResetTask: Task<Void, Never>?
  @State private var preview = false
  @State private var markdown = ""
  var url: URL { item.id }
  var name: String { url.deletingPathExtension().lastPathComponent }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        if editing {
          TextField(L10n.text("名称", "Name"), text: $title).onSubmit { save() }
          Button(L10n.text("确定", "Save")) { save() }
          Button(L10n.text("取消", "Cancel")) { editing = false }
        } else {
          Text(item.displayTitle).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            .truncationMode(.middle)
            .help(url.lastPathComponent)
          Badge(text: url.pathExtension.uppercased())
          if item.transcript { Badge(text: L10n.text("已转写", "Transcribed"), color: Palette.green) }
        }
      }
      let size = ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)
      Text(item.shortTimeLabel + " · " + AppViewModel.clock(item.duration) + " · " + size)
        .font(.system(size: 12))
        .foregroundStyle(Palette.muted).monospacedDigit()
      if app.playing == url {
        HStack {
          Slider(
            value: Binding(get: { app.playbackTime }, set: { app.seek(to: $0) }),
            in: 0...max(0.01, app.playbackDuration)
          ).accessibilityLabel(L10n.text("播放进度", "Playback Position"))
          Text(
            AppViewModel.clock(app.playbackTime) + " / " + AppViewModel.clock(app.playbackDuration)
          ).font(.caption).monospacedDigit()
        }
      }
      actions
      if let err = app.transferErrors[url] {
        HStack(alignment: .top) {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.amber)
          VStack(alignment: .leading, spacing: 6) {
            Text(err.message).font(.caption).fixedSize(horizontal: false, vertical: true)
            if err.isOnDeviceModelDownloadFailure {
              ViewThatFits(in: .horizontal) {
                HStack { recoveryButtons }.fixedSize()
                VStack(alignment: .leading) { recoveryButtons }
              }.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
          IconAction(L10n.text("关闭", "Dismiss"), "xmark") { app.dismissTransferError(url) }
        }.padding(10).background(Palette.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
    }.modifier(CardSurface(hovered: hover)).onHover { hover = $0 }
      .sheet(isPresented: $preview) {
        VStack(alignment: .leading, spacing: 16) {
          HStack(spacing: 8) {
            Text(item.displayTitle).lineLimit(1).truncationMode(.tail).font(.headline)
              .help(item.displayTitle)
            Spacer(minLength: 8)
            Badge(text: L10n.characterCount(markdown.count), color: .secondary).fixedSize()
            IconAction(L10n.text("关闭", "Close"), "xmark") { preview = false }
          }
          HStack(spacing: 8) {
            Button(copied == .info ? L10n.text("已复制", "Copied") : L10n.text("复制信息", "Copy Info")) {
              copyWithFeedback(item.agentContext(characterCount: markdown.count), .info)
            }
            .help(L10n.text("复制标题、时长、逐字稿与音频文件路径，方便粘贴给 AI Agent", "Copy title, duration, transcript path, and audio path for AI agents"))
            .fixedSize()
            Button(copied == .markdown ? L10n.text("已复制", "Copied") : L10n.text("复制全文", "Copy All")) {
              copyWithFeedback(markdown, .markdown)
            }
            .fixedSize()
            Button(L10n.text("外部打开", "Open")) { NSWorkspace.shared.open(url.sidecar) }
              .help(L10n.text("在外部应用中打开逐字稿", "Open transcript in default app"))
              .fixedSize()
          }.secondaryCapsule()
          Divider()
          ScrollView {
            Text(
              (try? AttributedString(
                markdown: markdown,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(markdown)
            ).textSelection(.enabled).lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading)
          }
        }.padding(24).frame(width: 640, height: 480)
          .onDisappear {
            copyResetTask?.cancel()
            copied = nil
          }
      }
  }
  @ViewBuilder private var recoveryButtons: some View {
    Button(L10n.text("转写设置", "Transcription Settings")) {
      app.settingsTab = .speech
      openSettings()
    }
    Button(L10n.text("系统听写设置", "Dictation Settings"), action: PermissionChecker.openDictationSettings)
  }

  private var actions: some View {
    HStack(spacing: 8) {
      PlayButton(app: app, url: url)
      if let transfer = app.transfers[url] {
        ProgressView().controlSize(.small)
        Text(transfer.profile + " · " + transfer.status)
          .monospacedDigit().lineLimit(1).truncationMode(.tail)
          .help(transfer.profile + " · " + transfer.status)
        IconAction(L10n.text("取消转写", "Cancel Transcription"), "xmark") { app.cancelUpload(url) }
      } else if item.transcript {
        Button(L10n.text("查看逐字稿", "View Transcript")) {
          app.perform {
            markdown = try String(contentsOf: url.sidecar, encoding: .utf8)
            preview = true
          }
        }.secondaryCapsule()
      } else {
        Button(L10n.text("转写", "Transcribe"), systemImage: "text.bubble") { app.upload(url) }.help(L10n.transcribeWith(app.prefs.active.displayName)).secondaryCapsule().disabled(editing)
      }
      Spacer()
      IconAction(L10n.text("在 Finder 中显示", "Reveal in Finder"), "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
      IconAction(L10n.text("重命名", "Rename"), "pencil") {
        title = name
        editing = true
      }.disabled(app.transfers[url] != nil)
      Menu {
        Button(L10n.text("重新转写", "Transcribe Again")) { app.upload(url) }.disabled(!item.transcript || editing)
        if item.transcript {
          Button(L10n.text("复制逐字稿信息", "Copy Transcript Info")) {
            let count = (try? String(contentsOf: url.sidecar, encoding: .utf8))?.count
            copy(item.agentContext(characterCount: count))
          }
          Button(L10n.text("复制逐字稿路径", "Copy Transcript Path")) { copy(url.sidecar.path) }
        }
        Button(L10n.text("复制音频路径", "Copy Audio Path")) { copy(url.path) }
        Divider()
        Button(L10n.text("移至废纸篓", "Move to Trash"), role: .destructive) {
          if app.playing == url { app.stopPlayback() }
          app.perform { try app.library.trash(url); app.dismissTransferError(url) }
          app.refresh()
        }
      } label: {
        Image(systemName: "ellipsis").frame(width: 28, height: 28)
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(
        app.transfers[url] != nil)
    }
  }
  private func save() {
    guard app.transfers[url] == nil else { editing = false; return }
    app.perform {
      try app.library.rename(url, to: title)
      app.dismissTransferError(url)
      if app.playing == url { app.stopPlayback() }
      editing = false
      app.refresh()
    }
  }
  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
  private func copyWithFeedback(_ text: String, _ feedback: CopyFeedback) {
    copy(text)
    copied = feedback
    copyResetTask?.cancel()
    copyResetTask = Task {
      try? await Task.sleep(for: .seconds(1.8))
      guard !Task.isCancelled else { return }
      copied = nil
    }
  }
}
