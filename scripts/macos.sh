#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" apps/macos/Info.plist)
mode=${1:-run}
case "$mode" in build|run|dmg|pkg) ;; *) echo '用法：scripts/macos.sh [build|run|dmg|pkg] [arm64|x86_64]' >&2; exit 2;; esac
case "${2:-}" in
  arm64) target=aarch64-apple-darwin ;;
  x86_64) target=x86_64-apple-darwin ;;
  '') target= ;;
  *) echo 'macOS 架构应为 arm64 或 x86_64' >&2; exit 2 ;;
esac
if [[ -n "$target" ]]; then
  cargo build --locked --release --target "$target"
  core="target/$target/release/libxst_core.a"
else
  cargo build --locked --release
  core=target/release/libxst_core.a
fi
arch=$(lipo -archs "$core")
bundle="$PWD/build/xst.app"
contents="$bundle/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" build/xst.iconset
cp -R apps/macos/shell-integration "$contents/Resources/"
rm -rf "$contents/Resources/terminfo"
mkdir -p "$contents/Resources/terminfo"
cp assets/xterm-xst.terminfo "$contents/Resources/"
/usr/bin/tic -x -o "$contents/Resources/terminfo" assets/xterm-xst.terminfo
cp apps/macos/Info.plist "$contents/Info.plist"
if [[ -n "${XST_RELEASE_REPOSITORY:-}" ]]; then
  [[ "$XST_RELEASE_REPOSITORY" =~ ^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$ ]] || { echo '更新仓库应为 owner/repo' >&2; exit 2; }
  /usr/libexec/PlistBuddy -c "Set :XSTReleaseRepository $XST_RELEASE_REPOSITORY" "$contents/Info.plist"
fi
mac_icon="assets/icons/cursor-cat/xst-white.svg"
for size in 16 32 128 256 512; do
  for factor in 1 2; do
    suffix=''
    if [[ $factor == 2 ]]; then suffix='@2x'; fi
    dest="build/xst.iconset/icon_${size}x${size}${suffix}.png"
    sips -s format png -z "$((size*factor))" "$((size*factor))" "$mac_icon" --out "$dest" >/dev/null
  done
done
icon_hash=$(shasum -a 256 "$mac_icon" | cut -c1-16)
icon="TerminalPrompt-$icon_hash.icns"
iconutil -c icns build/xst.iconset -o "$contents/Resources/$icon"
/usr/libexec/PlistBuddy -c "Set :CFBundleIconFile $icon" "$contents/Info.plist"
for previous in "$contents/Resources"/TerminalPrompt*.icns "$contents/Resources/xst.icns"; do
  if [[ -f "$previous" && "$previous" != "$contents/Resources/$icon" ]]; then unlink "$previous"; fi
done
# The Dock and settings previews share a precomposed, inset tile for each style.
build_icon_resources() {
  local artwork=$1 menu_source=$2 dock=$3 menu=$4 scale suffix
  {
    cat <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256" viewBox="0 0 512 512">
  <defs><clipPath id="dockTile"><rect x="48" y="48" width="416" height="416" rx="90"/></clipPath></defs>
  <g clip-path="url(#dockTile)"><g transform="translate(48 48) scale(0.8125)">
SVG
    cat "$artwork"
    echo '  </g></g></svg>'
  } > "build/$dock.svg"
  sips -s format png "build/$dock.svg" --out "$contents/Resources/$dock.png" >/dev/null
  for scale in 1 2; do
    suffix=''
    if [[ $scale == 2 ]]; then suffix='@2x'; fi
    sips -s format png -z "$((18*scale))" "$((18*scale))" "$menu_source" \
      --out "$contents/Resources/${menu}${suffix}.png" >/dev/null
  done
}
build_icon_resources "assets/xst-white.svg" "assets/MenuPromptTemplate.svg" DockPrompt MenuPromptTemplate
build_icon_resources "$mac_icon" "assets/icons/cursor-cat/MenuPromptTemplate.svg" DockCursorCat MenuCursorCatTemplate
xcrun clang -arch "$arch" -Icrates/xst-core/include -fobjc-arc -O2 -Wl,-dead_strip -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" \
  apps/macos/{main,App,Config,Language,Session,SettingsProcess,Shortcuts,SFTPBrowser,Terminal,Updates,Wallpaper,Workspace,XSTWindow,CapsuleField}.m "$core" -framework UniformTypeIdentifiers -framework ImageIO -framework Cocoa \
  -framework QuartzCore -framework CoreText -framework CoreGraphics -o "$contents/MacOS/xst"
helper="$contents/Helpers/xst-settings.app"
mkdir -p "$helper/Contents/MacOS" "$helper/Contents/Resources"
cp "$contents/Info.plist" "$helper/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.quwei.xst.settings' -c 'Set :CFBundleExecutable xst-settings' -c 'Set :CFBundleName xst Settings' -c 'Delete :CFBundleIconFile' -c 'Add :LSUIElement bool true' "$helper/Contents/Info.plist"
cp "$contents"/Resources/{DockPrompt,DockCursorCat,MenuPromptTemplate*,MenuCursorCatTemplate*}.png "$helper/Contents/Resources/"
sips -z 80 80 assets/xst.png --out "$helper/Contents/Resources/ClassicPreview.png" >/dev/null
sips -z 80 80 assets/icons/cursor-cat/xst.png --out "$helper/Contents/Resources/CursorCatPreview.png" >/dev/null
xcrun clang -arch "$arch" -fobjc-arc -O2 -Wl,-dead_strip -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" -Iapps/macos \
  apps/macos/settings-helper/main.m apps/macos/{Settings,RemoteHostsView,SSHPassword,Config,Language,Shortcuts,Session,Wallpaper,XSTWindow,CapsuleField}.m \
  -framework UniformTypeIdentifiers -framework ImageIO -framework Cocoa -framework CoreText -framework QuartzCore -framework Security -o "$helper/Contents/MacOS/xst-settings"
xcrun clang -arch "$arch" -fobjc-arc -O2 -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" apps/macos/install-update.m \
  -framework Foundation -framework Security -o "$contents/Helpers/xst-install"
codesign --force --sign - "$contents/Helpers/xst-install"
codesign --force --sign - "$helper"
codesign --force --sign - "$bundle"
echo "$bundle"
if [[ $mode == run ]]; then open "$bundle"; fi

if [[ $mode == pkg ]]; then python3 scripts/package-macos.py "$bundle"; fi

if [[ $mode == dmg ]]; then
  version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$contents/Info.plist")
  stage=$(mktemp -d "$PWD/build/.dmg.XXXXXX")
  trap 'rm -rf "$stage"' EXIT
  mkdir "$stage/payload"
  ditto "$bundle" "$stage/payload/xst.app"
  ln -s /Applications "$stage/payload/Applications"
  image="build/xst-$version-$arch.dmg"
  # Leave room for HFS+ metadata even when the application itself is very small.
  payload_kib=$(du -sk "$stage/payload" | awk '{print $1}')
  size_mib=$(( (payload_kib + 1023) / 1024 + 32 ))
  for attempt in 1 2 3; do
    candidate="$stage/installer-$attempt.dmg"
    echo "Creating $image (HFS+, ${size_mib} MiB, attempt $attempt/3)"
    if hdiutil create -fs HFS+ -size "${size_mib}m" -format UDZO -volname "xst $version" \
        -srcfolder "$stage/payload" "$candidate"; then
      break
    else
      status=$?
      if [[ $attempt == 3 ]]; then exit "$status"; fi
      sleep "$((attempt * 2))"
    fi
  done
  hdiutil verify "$candidate"
  mv "$candidate" "$image"
  echo "$PWD/$image"
fi
