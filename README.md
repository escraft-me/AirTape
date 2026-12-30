# AirTape

[Website](https://airtape.escraft.me) · [简体中文](README.zh-CN.md) · [Releases](https://github.com/escraft-me/AirTape/releases) · [MIT](LICENSE)

Record both sides of a Mac call in one file. With everyone’s consent, press **⌥⌘R** to start and again to save. The default archive is `~/Documents/MeetingRecordings`.

<p align="center">
  <img src="docs/screenshots/main-window.png" alt="AirTape main window" width="70%" />
  &nbsp;
  <img src="docs/screenshots/menubar.png" alt="AirTape menu bar popover" width="26%" />
</p>

## Homebrew

```sh
brew install --cask --no-quarantine escraft-me/tap/airtape
```

`--no-quarantine` skips Gatekeeper quarantine for the ad-hoc signed v1.0.0 build. Verify the [published SHA-256](Homebrew/airtape.rb) before installing.

## Download & Gatekeeper (v1.0.0 · Apple Silicon · Ad-Hoc Signed)

On macOS 14.2 or later, download **AirTape-1.0.0.dmg** from [GitHub Releases](https://github.com/escraft-me/AirTape/releases) and drag AirTape to Applications. This build is ad-hoc signed and has yet to be notarized by Apple. If Gatekeeper blocks it, verify the DMG against the [published SHA-256](Homebrew/airtape.rb) before removing quarantine in Terminal.

```sh
xattr -dr com.apple.quarantine /Applications/AirTape.app
```

## Recording and transcription

- Select an app or the entire system. Core Audio Process Tap requires no BlackHole, meeting bot or screen recording. Allow system audio access and optionally enable your mic.
- Keep playback on the left and mic on the right at 48 kHz, or mix to mono. An 85 Hz high-pass filter and 100 Hz notch reduce mic rumble and hum. Save M4A or WAV in 65,536-frame chunks with live progress while the interface stays responsive.
- AirTape follows your system language. Switch between English and Simplified Chinese in Settings → General without restarting.
- New installations select Apple on-device transcription. On macOS 26+ with a supported locale, AirTape detects SpeechAnalyzer models, guides downloads and Dictation recovery, and flags locale mismatches.
- Bring your own local server or OpenAI-compatible endpoint. Automatic transcription starts off. When you transcribe, the selected service receives the audio. Markdown transcripts appear beside recordings in the cached, searchable library. Each failed recording shows its own error.
- Settings → General → Copy Diagnostics produces a zero-PII report with fixed event categories. Review it before sharing.

## Build from source

With Xcode 26+ and the macOS 26+ SDK, run from the repository root. The package script builds the app and disk image in `deliverables/`.

```sh
git clone https://github.com/escraft-me/AirTape.git
cd AirTape
swift test
bash scripts/package_dmg.sh
```

[Privacy](PRIVACY.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md)
