#!/bin/bash
set -euo pipefail
echo_project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$echo_project_dir"
source "$echo_project_dir/scripts/local-signing.sh"
echo_sign_identity="$(recho_resolve_signing_identity)"
echo_sign_requirement="$(recho_designated_requirement "$echo_sign_identity")"
echo_configuration="${ECHO_CONFIGURATION:-release}"
echo_keep_staging="${ECHO_KEEP_STAGING:-0}"
[[ "$echo_keep_staging" == "0" || "$echo_keep_staging" == "1" ]] || {
  echo "ECHO_KEEP_STAGING 只接受 0 或 1。" >&2; exit 1;
}
echo_version="$(cat VERSION)"
echo_build_number="$(cat BUILD_NUMBER)"
[[ "$echo_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid VERSION" >&2; exit 1; }
[[ "$echo_build_number" =~ ^[0-9]+$ ]] || { echo "Invalid BUILD_NUMBER" >&2; exit 1; }
echo_destination="${1:-$echo_project_dir/dist}"
echo_cache="${ECHO_BUILD_CACHE:-/private/tmp/echo-dictation-build-cache}"
mkdir -p "$echo_cache"
mkdir -p "$echo_destination" "$echo_cache/clang-cache" "$echo_cache/swift-cache" "$echo_cache/cache" "$echo_cache/config" "$echo_cache/security"
export CLANG_MODULE_CACHE_PATH="$echo_cache/clang-cache"
export SWIFT_MODULECACHE_PATH="$echo_cache/swift-cache"
swift build --build-system native --scratch-path "$echo_cache/native" --disable-sandbox \
  --cache-path "$echo_cache/cache" --config-path "$echo_cache/config" --security-path "$echo_cache/security" \
  -j 2 -c "$echo_configuration"
echo_binary_dir="$(swift build --build-system native --scratch-path "$echo_cache/native" --disable-sandbox \
  --cache-path "$echo_cache/cache" --config-path "$echo_cache/config" --security-path "$echo_cache/security" \
  -c "$echo_configuration" --show-bin-path)"
echo_staging_dir="$(mktemp -d /private/tmp/echo-dictation-bundle.XXXXXX)"
echo_app="$echo_staging_dir/Recho.app"
trap 'if [[ "$echo_keep_staging" == "1" ]]; then printf "验证应用保留于：%s\n" "$echo_app"; else rm -rf "$echo_staging_dir"; fi' EXIT
mkdir -p "$echo_app/Contents/MacOS" "$echo_app/Contents/Resources"
cp "$echo_binary_dir/Recho" "$echo_app/Contents/MacOS/Recho"
cp LICENSE "$echo_app/Contents/Resources/LICENSE-GPT-Voice.txt"
cat > "$echo_app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Recho</string>
<key>CFBundleIdentifier</key><string>${RECHO_BUNDLE_ID}</string>
<key>CFBundleName</key><string>Recho</string>
<key>CFBundleDisplayName</key><string>Recho</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${echo_version}</string>
<key>CFBundleVersion</key><string>${echo_build_number}</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSMicrophoneUsageDescription</key><string>按下录音后使用麦克风。录音先保存在这台 Mac，结束后上传至 ChatGPT 转成文字。音频与文字保留到你主动删除。</string>
</dict></plist>
PLIST
echo_iconset="$echo_cache/EchoIcon.iconset"
mkdir -p "$echo_iconset"
swift scripts/generate-icon.swift "$echo_iconset/icon_512x512@2x.png" 1024
for echo_size in 16 32 128 256 512; do
  sips -z "$echo_size" "$echo_size" "$echo_iconset/icon_512x512@2x.png" \
    --out "$echo_iconset/icon_${echo_size}x${echo_size}.png" >/dev/null
  echo_double=$((echo_size * 2))
  if [[ "$echo_double" != 1024 ]]; then
    sips -z "$echo_double" "$echo_double" "$echo_iconset/icon_512x512@2x.png" \
      --out "$echo_iconset/icon_${echo_size}x${echo_size}@2x.png" >/dev/null
  fi
done
iconutil -c icns "$echo_iconset" -o "$echo_app/Contents/Resources/AppIcon.icns"
xattr -dr com.apple.FinderInfo "$echo_app" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$echo_app" 2>/dev/null || true
codesign --force --sign "$echo_sign_identity" --keychain "$(recho_signing_keychain)" \
  --timestamp=none --identifier "$RECHO_BUNDLE_ID" --requirements "=$echo_sign_requirement" "$echo_app"
codesign --verify --strict -R="${echo_sign_requirement#designated => }" "$echo_app"
echo_actual_requirement="$(codesign -d -r- "$echo_app" 2>&1 | sed -n 's/^[# ]*designated => /designated => /p')"
[[ "$echo_actual_requirement" == "$echo_sign_requirement" ]] || {
  echo "签名身份未绑定固定证书，停止打包。" >&2; exit 1;
}
printf '固定签名证书：%s\n' "$echo_sign_identity"
"$echo_app/Contents/MacOS/Recho" --diagnose
ln -s /Applications "$echo_staging_dir/Applications"
hdiutil create -volname "Recho" -srcfolder "$echo_staging_dir" -ov -format UDZO \
  "$echo_destination/Recho_${echo_version}_AppleSilicon.dmg"
printf '\n已构建：%s\n' "$echo_destination/Recho_${echo_version}_AppleSilicon.dmg"
