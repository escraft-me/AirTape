# Contributing

Use Xcode 26 or later with the macOS 26+ SDK. Run `swift test` and `bash scripts/package_dmg.sh` from the repository root. Test with generated audio or consenting speakers. Use AIRTAPE_BUNDLE_ID for a separate test identity and select a temporary archive.

Keep Swift 6 concurrency checks enabled. Guard new OS APIs and exercise the 14.2 fallback. Check light and dark appearances, keyboard navigation, denied permissions and cancellation. Include a regression test for behavior changes. Describe the failure, fix and verification in your pull request.

Use synthetic fixtures. Omit personal paths, device names, keys, recordings and transcripts. Report security issues privately through GitHub Security Advisories when enabled.

## Releases for [escraft-me/AirTape](https://github.com/escraft-me/AirTape)

Update VERSION and CHANGELOG.md. For v1.0.0, build on Apple Silicon with DEVELOPER_ID and NOTARY_PROFILE unset. Run `bash scripts/package_dmg.sh` and check the executable with `file deliverables/AirTape.app/Contents/MacOS/AirTape`. Document ad-hoc signing and Gatekeeper in the release notes.

For a notarized release, set DEVELOPER_ID to your Developer ID Application identity and NOTARY_PROFILE to a stored notarytool profile. Run the same packaging script, then validate the stapled DMG with `xcrun stapler validate deliverables/AirTape-1.0.0.dmg` for version 1.0.0.

Compute `shasum -a 256` on the final DMG after any stapling. Update Homebrew/airtape.rb, check its syntax and upload those exact bytes to the matching version tag. Test installation on a clean Mac before publishing the tap.
