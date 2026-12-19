#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
configuration="${1:-release}"
case "$configuration" in
  release|debug) ;;
  *) echo "Usage: $0 [release|debug]" >&2; exit 2 ;;
esac

output="${MIBIVU_OUTPUT_DIR:-$root/dist}"
scratch="${MIBIVU_BUILD_DIR:-$root/.build}"
args=(--package-path "$root" --scratch-path "$scratch" --configuration "$configuration" --product Mibivu)
if [[ "${MIBIVU_DISABLE_SWIFTPM_SANDBOX:-}" == 1 ]]; then
  args+=(--disable-sandbox)
fi
if [[ "${MIBIVU_UNIVERSAL:-}" == 1 ]]; then
  args+=(--arch arm64 --arch x86_64)
fi

swift build "${args[@]}"
bin="$(swift build "${args[@]}" --show-bin-path)"
mkdir -p "$output"
workspace="$(mktemp -d "${TMPDIR:-/tmp}/mibivu-app.XXXXXXXX")"
trap 'rm -rf "$workspace"' EXIT

iconset="$workspace/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$root/Assets/AppIcon.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size * 2))" "$((size * 2))" "$root/Assets/AppIcon.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done

stage="$workspace/Mibivu.app"
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
icon="$stage/Contents/Resources/AppIcon.icns"
if ! iconutil -c icns "$iconset" -o "$icon" 2>"$workspace/iconutil.log"; then
  /usr/bin/python3 "$root/Scripts/pack-icns.py" "$iconset" "$icon"
fi
install -m 644 "$iconset/icon_128x128@2x.png" "$stage/Contents/Resources/BrandMark.png"
install -m 755 "$bin/Mibivu" "$stage/Contents/MacOS/Mibivu"
install -m 644 "$root/Assets/Info.plist" "$stage/Contents/Info.plist"
install -m 644 "$root/LICENSE" "$stage/Contents/Resources/LICENSE"
if [[ -n "${MIBIVU_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${MIBIVU_VERSION}" "$stage/Contents/Info.plist"
fi
if [[ -n "${MIBIVU_BUILD:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${MIBIVU_BUILD}" "$stage/Contents/Info.plist"
fi
if [[ -n "${MIBIVU_GITHUB_REPO:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :MibivuGitHubRepository ${MIBIVU_GITHUB_REPO}" "$stage/Contents/Info.plist"
fi
if [[ -n "${MIBIVU_UPDATER_PUBLIC_KEY:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :MibivuUpdaterPublicKey ${MIBIVU_UPDATER_PUBLIC_KEY}" "$stage/Contents/Info.plist"
fi
plutil -lint "$stage/Contents/Info.plist"
codesign_identity="${MIBIVU_CODESIGN_IDENTITY:--}"
codesign --force --sign "$codesign_identity" "$stage"
codesign --verify --strict "$stage"
rm -rf "$output/Mibivu.app"
ditto "$stage" "$output/Mibivu.app"
echo "$output/Mibivu.app"
if [[ "${MIBIVU_ARCHIVE:-}" == 1 ]]; then
  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$stage/Contents/Info.plist")"
  archive="$output/Mibivu-${version}.zip"
  rm -f "$archive" "${archive}.sha256" "${archive}.sig"
  ditto -c -k --sequesterRsrc --keepParent "$output/Mibivu.app" "$archive"
  (cd "$output" && shasum -a 256 "$(basename "$archive")" > "$(basename "$archive").sha256")
  echo "$archive"
  echo "${archive}.sha256"
  if [[ -n "${MIBIVU_UPDATER_PRIVATE_KEY:-}" ]]; then
    /usr/bin/swift "$root/Scripts/update-sign.swift" sign "$archive" "${archive}.sig"
    pub_key="$(/usr/libexec/PlistBuddy -c 'Print :MibivuUpdaterPublicKey' "$stage/Contents/Info.plist" 2>/dev/null || true)"
    if [[ -n "$pub_key" ]]; then
      /usr/bin/swift "$root/Scripts/update-sign.swift" verify "$archive" "${archive}.sig" "$pub_key"
    fi
    echo "${archive}.sig"
  fi
fi
