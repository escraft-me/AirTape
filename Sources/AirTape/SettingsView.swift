import SwiftUI

struct SettingsView: View {
  @ObservedObject var app: AppViewModel
  @State private var guide = false
  @State private var result = ""
  @State private var testing = false
  var body: some View {
    TabView(selection: $app.settingsTab) {
      general.tabItem { Label(L10n.text("通用与录制", "General"), systemImage: "slider.horizontal.3") }.tag(SettingsTab.general)
      speech.tabItem { Label(L10n.text("语音转写", "Transcription"), systemImage: "text.bubble") }.tag(SettingsTab.speech)
    }.frame(width: 560, height: 540).onAppear {
      app.refreshInputDevices()
    }
  }
  private var general: some View {
    let p = $app.prefs
    return Form {
      Section(L10n.text("应用行为", "App Behavior")) {
        Picker(L10n.text("语言", "Language"), selection: p.appLanguage) {
          Text(L10n.text("跟随系统", "Follow System")).tag(AppLanguage.system)
          Text(verbatim: "简体中文").tag(AppLanguage.zhHans)
          Text(verbatim: "English").tag(AppLanguage.en)
        }
        Toggle(L10n.text("使用 ⌥⌘R 开始或停止录音", "Use ⌥⌘R to start or stop recording in any app"), isOn: p.globalHotKeyEnabled)
        Toggle(isOn: p.hideDockIcon) {
          SettingsLabel(L10n.text("隐藏 Dock 图标", "Hide Dock Icon"), L10n.text("关闭主窗口后，可从菜单栏控制 AirTape。", "Control AirTape from the menu bar after closing the main window."))
        }
      }
      Section(L10n.text("权限与诊断", "Permissions & Diagnostics")) {
        Button(L10n.text("查看权限设置…", "Review Permissions…")) { guide = true }
          .sheet(isPresented: $guide) { OnboardingView(app: app) { guide = false }.environment(\.locale, app.locale) }
        HStack {
          Button(L10n.text("复制诊断信息", "Copy Diagnostics")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(DiagnosticExporter.report(app), forType: .string)
          }
          Button(L10n.text("导出诊断信息…", "Export Diagnostics…")) {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "AirTape-diagnostics.txt"
            if panel.runModal() == .OK, let url = panel.url {
              app.perform { try DiagnosticExporter.report(app).write(to: url, atomically: true, encoding: .utf8) }
            }
          }
        }
      }
      Section(L10n.text("麦克风与降噪", "Microphone & Noise Reduction")) {
        LabeledContent(L10n.text("默认麦克风", "Default Microphone")) {
          HStack(spacing: 6) {
            MicPicker(app: app).frame(width: 210)
            IconAction(L10n.text("刷新设备", "Refresh Devices"), "arrow.clockwise", action: app.refreshInputDevices)
          }
        }
        Toggle(isOn: p.micNoiseFilter) {
          SettingsLabel(L10n.text("麦克风降噪", "Microphone Noise Reduction"), L10n.text("仅作用于麦克风音轨，滤除 85 Hz 以下低频震动与 100 Hz 电流声。", "Filters out vibrations below 85 Hz and 100 Hz hum on the microphone track only."))
        }.disabled(app.busy || app.writer != nil)
      }.disabled(app.busy)
      Section {
        LabeledContent {
          HStack(spacing: 8) {
            Button(L10n.text("打开", "Open"), action: app.openFolder)
            Button(L10n.text("更改…", "Change…")) {
              let panel = NSOpenPanel()
              panel.canChooseDirectories = true
              panel.canChooseFiles = false
              panel.canCreateDirectories = true
              if panel.runModal() == .OK, let url = panel.url { app.prefs.archiveDirectory = url }
            }
          }.fixedSize()
        } label: {
          let path = app.prefs.archiveDirectory.path
          VStack(alignment: .leading, spacing: 2) {
            Text(L10n.text("录音文件夹", "Recordings Folder"))
            Text((path as NSString).abbreviatingWithTildeInPath)
              .font(.caption).foregroundStyle(.secondary)
              .lineLimit(1).truncationMode(.middle).help(path)
          }
        }
        Toggle(isOn: p.organizeByMonth) {
          SettingsLabel(L10n.text("按月分目录保存", "Organize by Month"), L10n.text("自动归入 YYYY-MM 子目录，便于按月检索。", "Saves recordings in folders named YYYY-MM."))
        }
        Picker(L10n.text("录音格式", "Recording Format"), selection: p.outputFormat) {
          Text("M4A").tag(Output.m4a)
          Text("WAV").tag(Output.wav)
        }.pickerStyle(.segmented)
        Picker(L10n.text("声道模式", "Channels"), selection: p.channelMode) {
          Text(L10n.text("双声道分轨（左系统音 / 右麦克风）", "Stereo (Left: System, Right: Mic)")).tag(Mode.stereoSplit)
          Text(L10n.text("单声道混音", "Mono Mix")).tag(Mode.monoMix)
        }
      } header: {
        Text(L10n.text("录音与归档", "Recording & Storage"))
      } footer: {
        Text(L10n.text("M4A 约 58 MB/小时（推荐，适合直接发送转写）；WAV 为 48 kHz 无损格式，双声道约 690 MB/小时。", "M4A uses about 58 MB per hour and is recommended for transcription. Lossless 48 kHz stereo WAV uses about 690 MB per hour."))
      }.disabled(app.busy || app.writer != nil || !app.transfers.isEmpty)
    }.formStyle(.grouped).scrollBounceBehavior(.basedOnSize)
  }
  private func add(_ profile: ASRProfile) {
    app.prefs.asrProfiles.append(profile)
    app.prefs.selectedASRProfileID = profile.id
  }
  private var speech: some View {
    let p = $app.prefs
    let profile = p.asrProfiles[app.prefs.index]
    let current = app.prefs.active
    let offline = current.detectedCapability == .appleOnDevice
    return Form {
      Section {
        Toggle(isOn: p.autoUploadAfterStop) {
          SettingsLabel(L10n.text("录音结束后自动转写", "Transcribe Automatically"), offline ? L10n.text("保存后在本机自动转写。", "Transcribe locally on this Mac after saving.") : L10n.text("保存录音后自动使用当前转写服务生成逐字稿。", "Automatically transcribe recordings with the selected service after saving."))
        }.disabled(app.writer != nil || app.busy)
      } header: {
        Text(L10n.text("工作流", "Automation"))
      }
      Section {
        LabeledContent(L10n.text("当前服务", "Current Service")) {
          HStack(spacing: 6) {
            Picker(L10n.text("当前服务", "Current Service"), selection: p.selectedASRProfileID) {
              ForEach(app.prefs.asrProfiles) { Text($0.displayName).tag($0.id) }
            }.labelsHidden()
            Menu {
              Button(ASRProfile.apple.name) { add(.apple) }
              Button(L10n.text("自定义 / OpenAI 兼容服务", "Custom / OpenAI-Compatible")) {
                add(ASRProfile(name: L10n.text("新转写服务", "New Transcription Service"), baseURL: "", language: "auto"))
              }
            } label: { Label(L10n.text("新增服务", "Add Service"), systemImage: "plus") }
            .labelStyle(.iconOnly).fixedSize().help(L10n.text("新增服务", "Add Service"))
            IconAction(L10n.text("删除当前服务", "Remove Current Service"), "minus") {
              var prefs = app.prefs
              prefs.asrProfiles.remove(at: prefs.index)
              prefs.selectedASRProfileID = prefs.asrProfiles[0].id
              app.prefs = prefs
            }.disabled(app.prefs.asrProfiles.count == 1)
          }
        }
        TextField(L10n.text("名称", "Name"), text: Binding(
          get: { app.prefs.active.displayName },
          set: { profile.name.wrappedValue = $0 }
        ))
        if offline {
          Picker(L10n.text("语言", "Language"), selection: profile.language) {
            let systemID = OnDeviceTranscriber.resolvedLocaleIdentifier(for: "auto")
            Text(L10n.text("跟随系统（\(systemID)）", "Follow System (\(systemID))")).tag("auto")
            Text(L10n.text("中文", "Chinese")).tag("zh")
            Text(L10n.text("英文", "English")).tag("en")
          }
          SpeechModelControls(language: current.language)
            .id([current.language, app.prefs.selectedASRProfileID.uuidString, app.language.rawValue])
        } else {
          TextField(L10n.text("服务地址", "Service URL"), text: Binding(
            get: { current.baseURL },
            set: { address in
              guard address != current.baseURL else { return }
              var updated = current
              updated.baseURL = address
              updated.detectedCapability = .unknown
              profile.wrappedValue = updated
              result = ""
            }), prompt: Text(L10n.text("http://127.0.0.1:8765 或 https://api.openai.com/v1", "http://127.0.0.1:8765 or https://api.openai.com/v1")))
          SecureField(L10n.text("API 密钥", "API Key"), text: profile.apiKey, prompt: Text(L10n.text("本地服务可留空", "Optional for local services")))
          if current.detectedCapability != .asyncEnhanced {
            TextField(L10n.text("模型", "Model"), text: profile.model, prompt: Text("whisper-1"))
          }
          LabeledContent(L10n.text("连接与协议", "Connection")) {
            HStack(spacing: 8) {
              switch current.detectedCapability {
              case .appleOnDevice: EmptyView()
              case .asyncEnhanced: Badge(text: L10n.text("增强模式", "Enhanced"), color: Palette.green)
              case .openaiStandard: Badge(text: L10n.text("OpenAI 兼容", "OpenAI-Compatible"), color: .accentColor)
              case .unknown: Badge(text: L10n.text("未检测", "Not Checked"), color: .secondary)
              }
              if !result.isEmpty { Badge(text: result, color: Palette.red).help(result) }
              if testing { ProgressView().controlSize(.small) }
              Button(L10n.text("测试连接", "Test Connection")) {
                testing = true
                result = ""
                Task {
                  defer { testing = false }
                  do {
                    let res = try await ASRClient().testConnection(current)
                    var updated = current
                    updated.detectedCapability = res.capability
                    updated.providerType = res.capability == .asyncEnhanced ? .m4Transcript : .openaiCompatible
                    profile.wrappedValue = updated
                  } catch {
                    result = L10n.errorMessage(error)
                  }
                }
              }
            }
          }
        }
      } header: {
        Text(L10n.text("转写服务", "Transcription Service"))
      } footer: {
        Text(offline ? L10n.text("无需配置，音频保留在本机。首次使用可能需要联网下载语音模型。", "Audio stays on this Mac. You may need an internet connection to download the speech model the first time.") : L10n.text("支持 OpenAI /v1/audio/transcriptions 接口。本地服务可不填 API 密钥。支持 /api/jobs 的服务会自动启用实时进度、说话人分离和智能精校。", "Supports OpenAI’s /v1/audio/transcriptions endpoint. Local services may omit the API key. Services with /api/jobs support also provide live progress, speaker identification, and Smart Polish."))
      }.disabled(testing)
      if !offline {
        Section(L10n.text("转写参数", "Transcription Options")) {
          Picker(L10n.text("语言", "Language"), selection: profile.language) {
              Text(L10n.text("中英自动", "Auto (ZH/EN)")).tag("auto")
              Text(L10n.text("中文", "Chinese")).tag("Chinese")
              Text(L10n.text("英文", "English")).tag("English")
              if !["auto", "Chinese", "English"].contains(current.language) {
                Text(current.language == "zh" ? L10n.text("中文 (zh)", "Chinese (zh)") : current.language).tag(current.language)
              }
            }
          TextField(L10n.text("提示词", "Keywords / Prompt"), text: profile.hotwords)
        }.disabled(testing)
        if current.detectedCapability != .openaiStandard {
          Section(L10n.text("增强转写选项", "Enhanced Options")) {
            Picker(L10n.text("场景", "Scene"), selection: profile.scene) {
              Text(L10n.text("多人会议", "Meeting")).tag("meeting")
              Text(L10n.text("看病问诊", "Medical Visit")).tag("medical")
              Text(L10n.text("通用录音", "General")).tag("general")
            }
            Toggle(L10n.text("说话人分离", "Identify Speakers"), isOn: profile.enableDiarization)
            LabeledContent(L10n.text("预期人数", "Expected Speakers")) {
              Stepper(current.numSpeakers == 0 ? L10n.text("自动", "Automatic") : String(current.numSpeakers),
                      value: profile.numSpeakers, in: 0...100)
            }.disabled(!current.enableDiarization)
            Toggle(isOn: profile.enablePolish) {
              SettingsLabel(L10n.text("智能精校", "Smart Polish"), L10n.text("去除口语赘词并整理段落，保留原始数字与术语。", "Removes filler words while preserving numbers and terminology."))
            }
          }.disabled(testing)
        }
      }
    }.formStyle(.grouped).scrollBounceBehavior(.basedOnSize)
      .onChange(of: app.language) { _, _ in result = "" }
      .onChange(of: current.language) { _, _ in result = "" }
      .onChange(of: current.apiKey) { _, _ in result = "" }
      .onChange(of: app.prefs.selectedASRProfileID) { _, _ in result = "" }
  }
}

private struct SettingsLabel: View {
  let title: String
  let subtitle: String

  init(_ title: String, _ subtitle: String) {
    self.title = title
    self.subtitle = subtitle
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
      Text(subtitle).font(.caption).foregroundStyle(.secondary)
    }
  }
}

private struct SpeechModelControls: View {
  let language: String
  @State private var state: OnDeviceModelState?
  @State private var downloadError: String?
  @State private var fraction: Double?
  @State private var operation = Operation()

  private struct Operation: Equatable {
    let id = UUID()
    var download = false
  }

  private var localeID: String {
    switch state {
    case .ready(let id), .needsDownload(let id), .unsupportedLanguage(let id): id
    default: OnDeviceTranscriber.resolvedLocaleIdentifier(for: language)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let hint = OnDeviceTranscriber.systemLocaleMismatchHint(selectedLanguage: language, resolvedLocaleID: localeID) {
        Label {
          Text(hint).foregroundStyle(.secondary)
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.amber)
        }.font(.caption).fixedSize(horizontal: false, vertical: true)
      }
      LabeledContent(L10n.text("语音模型", "Speech Model")) {
        HStack(spacing: 6) {
          switch state {
          case .ready(let id):
            Badge(text: L10n.text("已就绪 · \(id)", "Ready · \(id)"), color: Palette.green)
            refresh
          case .needsDownload(let id):
            Badge(text: L10n.text("未下载 · \(id)", "Not Installed · \(id)"), color: Palette.amber)
            if let fraction {
              ProgressView().controlSize(.small)
              Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            } else if downloadError == nil {
              Button(L10n.text("下载模型", "Download Model")) { startDownload() }
            }
            refresh.disabled(fraction != nil)
          case .unsupportedLanguage(let id):
            Badge(text: L10n.text("当前语言不支持 · \(id)", "Not Supported · \(id)"), color: .secondary)
          case .unsupportedOS:
            Badge(text: L10n.text("需要 macOS 26+", "Requires macOS 26+"), color: .secondary)
          case nil: ProgressView().controlSize(.small)
          }
        }.controlSize(.small)
      }
      if downloadError != nil || state == .needsDownload(localeID: localeID) {
        VStack(alignment: .leading, spacing: 8) {
          if let downloadError {
            Label(downloadError, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
          }
          Text(L10n.text("若下载失败，请先确认代理或 VPN 已对 *.apple.com 放行直连后重试；也可在「系统设置 → 键盘 → 听写」中添加对应语言离线语音包，再点击刷新。",
            "If downloading fails, bypass *.apple.com in your proxy or VPN and retry. Alternatively, add the language in System Settings → Keyboard → Dictation, then refresh."))
            .foregroundStyle(.secondary)
          HStack {
            if downloadError != nil {
              Button(L10n.text("重试下载", "Retry Download")) { startDownload() }
            }
            Button(L10n.text("打开系统听写设置…", "Open Keyboard & Dictation…"), action: PermissionChecker.openDictationSettings)
          }.controlSize(.small)
        }.font(.caption).fixedSize(horizontal: false, vertical: true)
          .padding(10).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
      }
    }.onDisappear {
      fraction = nil
      downloadError = nil
      operation = Operation()
    }.task(id: operation) { [operation] in
      if operation.download {
        do {
          let id = try await OnDeviceTranscriber.downloadModel(for: language) { value in
            Task { @MainActor in
              guard self.operation == operation, fraction != nil else { return }
              fraction = value
            }
          }
          guard !Task.isCancelled else { return }
          state = .ready(localeID: id)
        } catch {
          guard !Task.isCancelled else { return }
          if !(error is CancellationError) { downloadError = L10n.errorMessage(error) }
        }
        fraction = nil
      } else {
        let status = await OnDeviceTranscriber.modelState(for: language)
        if !Task.isCancelled { state = status }
      }
    }
  }

  private var refresh: some View {
    IconAction(L10n.text("刷新模型状态", "Refresh Model Status"), "arrow.clockwise") {
      downloadError = nil
      state = nil
      operation = Operation()
    }
  }

  private func startDownload() {
    downloadError = nil
    fraction = 0
    operation = Operation(download: true)
  }
}
