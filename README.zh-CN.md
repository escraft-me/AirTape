# AirTape

[官网](https://airtape.escraft.me) · [English](README.md) · [下载](https://github.com/escraft-me/AirTape/releases) · [MIT 许可](LICENSE)

将 Mac 通话双方的声音录进同一个文件。征得参与者同意后，按 **⌥⌘R** 开始，再按一次保存。默认目录为 `~/Documents/MeetingRecordings`。

<p align="center">
  <img src="docs/screenshots/main-window.png" alt="AirTape 主窗口" width="70%" />
  &nbsp;
  <img src="docs/screenshots/menubar.png" alt="AirTape 状态栏面板" width="26%" />
</p>

## Homebrew 安装

```sh
brew install --cask --no-quarantine escraft-me/tap/airtape
```

`--no-quarantine` 用于跳过 Gatekeeper 隔离检查，适用于 v1.0.0 临时签名版本。安装前请先核对[安装包 SHA-256](Homebrew/airtape.rb)。

## 下载与 Gatekeeper（v1.0.0 · Apple 芯片 · Ad-Hoc 签名）

在 macOS 14.2 及以上版本，从 [GitHub Releases](https://github.com/escraft-me/AirTape/releases) 下载 **AirTape-1.0.0.dmg**，将 AirTape 拖入“应用程序”。此版本采用临时签名，尚未通过 Apple 公证。如果 Gatekeeper 拦截，请先核对[安装包 SHA-256](Homebrew/airtape.rb)，确认一致后在终端执行以下命令解除隔离。

```sh
xattr -dr com.apple.quarantine /Applications/AirTape.app
```

## 录音与转写

- Core Audio Process Tap 可采集指定应用或整个系统的声音，无需 BlackHole、会议机器人或屏幕录制。授权系统音频后，可按需开启麦克风。
- 48 kHz 分轨立体声将系统声音放在左声道、麦克风放在右声道，也可混为单声道。麦克风默认使用 85 Hz 高通和 100 Hz 陷波滤波器。后台每批处理 65,536 帧，保存 M4A 或 WAV 时实时显示进度，界面可继续操作。
- 界面默认跟随系统，可在“设置 → 通用”即时切换简体中文和英文，无需重启。
- 首次安装默认使用 Apple 本机转写。在 macOS 26 及以上版本支持的语言环境中，AirTape 自动检测 SpeechAnalyzer 模型，引导下载或通过“听写”恢复，并提示语言区域不匹配的问题。
- 可接入自建本地服务或兼容 OpenAI 的接口。自动转写默认关闭，调用服务时会向所选端点发送音频。Markdown 文稿与录音保存在同一目录。录音库支持缓存、搜索和筛选，每条录音单独显示错误提示。
- 在“设置 → 通用 → 复制诊断信息”生成去除个人身份信息的报告，仅保留预设事件类别和环境摘要，分享前请检查内容。

## 从源码构建

安装 Xcode 26 及以上版本和 macOS 26 及以上 SDK。打包脚本会在 `deliverables/` 生成应用和磁盘映像。

```sh
git clone https://github.com/escraft-me/AirTape.git
cd AirTape
swift test
bash scripts/package_dmg.sh
```

[隐私](PRIVACY.md) · [安全](SECURITY.md) · [贡献指南](CONTRIBUTING.md) · [更新日志](CHANGELOG.md)
