#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(cat VERSION)
if [[ -n ${NOTARY_PROFILE:-} && ${DEVELOPER_ID:--} == - ]]; then
  echo "Set DEVELOPER_ID for notarization." >&2
  exit 1
fi
bash scripts/build_app.sh
mkdir -p deliverables/AirTape-build
stage=$(mktemp -d "$PWD/deliverables/AirTape-build/dmg.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/image"
ditto deliverables/AirTape.app "$stage/image/AirTape.app"
ln -s /Applications "$stage/image/Applications"
image="$stage/AirTape-$version.dmg"
hdiutil create -volname AirTape -srcfolder "$stage/image" -format UDZO -fs HFS+ "$image"
if [[ -n ${NOTARY_PROFILE:-} ]]; then
  xcrun notarytool submit "$image" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$image"
fi
hdiutil verify "$image"
mv -f "$image" deliverables/
