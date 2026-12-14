#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" apps/macos/Info.plist)
scripts/macos.sh build
# The command-line test bundle resolves resources next to its executable.
cp -R build/xst.app/Contents/Resources/shell-integration build/
cp build/xst.app/Contents/Helpers/xst-settings.app/Contents/Resources/{ClassicPreview,CursorCatPreview,DockPrompt,DockCursorCat,MenuPromptTemplate*,MenuCursorCatTemplate*}.png build/
xcrun clang -Icrates/xst-core/include -fobjc-arc -O1 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" -Iapps/macos \
  apps/macos/tests/macos.m apps/macos/{App,Terminal,Config,Session,Settings,RemoteHostsView,SSHPassword,SettingsProcess,SFTPBrowser,Updates,Language,Shortcuts,Wallpaper,Workspace,XSTWindow,CapsuleField}.m target/release/libxst_core.a \
  -framework UniformTypeIdentifiers -framework ImageIO -framework Cocoa -framework CoreText -framework CoreGraphics \
  -framework QuartzCore -framework Security -o build/test-macos
TERMINFO="$PWD/build/xst.app/Contents/Resources/terminfo" build/test-macos
