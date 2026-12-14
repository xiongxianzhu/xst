#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" apps/macos/Info.plist)
scripts/macos.sh build
bundle=build/xst.app
icon=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$bundle/Contents/Info.plist")
if [[ ! -s "$bundle/Contents/Resources/$icon" || "$bundle/Contents/Resources/$icon" -nt "$bundle" ]]; then
  echo '应用图标缺失或应用包修改时间早于图标，Dock 可能沿用旧图标' >&2
  exit 1
fi
# The command-line test bundle resolves resources next to its executable.
cp apps/common/colors.json build/
cp -R build/xst.app/Contents/Resources/shell-integration build/
cp build/xst.app/Contents/Helpers/xst-settings.app/Contents/Resources/{ClassicPreview,CursorCatPreview,DockPrompt,DockCursorCat,MenuPromptTemplate*,MenuCursorCatTemplate*}.png build/
bash scripts/compile-macos.sh test "$(uname -m)" build/test-macos target/release/libxst_core.a
TERMINFO="$PWD/build/xst.app/Contents/Resources/terminfo" build/test-macos
