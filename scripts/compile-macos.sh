#!/bin/bash
set -euo pipefail
mode=$1 arch=$2 output=$3 core=${4:-}
target="$arch-apple-macosx$MACOSX_DEPLOYMENT_TARGET"
src=apps/macos
flags=(-swift-version 6 -parse-as-library -target "$target" -O -whole-module-optimization -Xlinker -dead_strip)
files=("$src"/{Interface,Config,Shortcuts,Windows,GlassDialog,Menus,CapsuleField,Session,SettingsPipe}.swift)
if [[ $mode != helper ]]; then
  flags+=(-D TERMINAL)
  files+=("$src"/{App,Workspace,DockPanel,ResourceMonitor,OTPPanel,SFTPBrowser,Terminal,SettingsProcess,Updates}.swift "$core")
fi
if [[ $mode != app ]]; then
  flags+=(-D SETTINGS)
  files+=("$src"/{Settings,SSHPassword,RemoteHostsView}.swift)
fi
case $mode in
  app) files+=("$src/Main.swift") ;;
  helper) files+=("$src/settings-helper/Main.swift") ;;
  test) files+=("$src/tests/macos.swift") ;;
  *) exit 2 ;;
esac
xcrun swiftc "${flags[@]}" -I "$src/Platform" "${files[@]}" -o "$output"
