param([ValidateSet('build','run')][string]$Action = 'run', [string]$OutputDirectory = 'build/windows')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
    if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
        $finder = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
        $vs = & $finder -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if (-not $vs) { throw '需要安装 Visual Studio C++ 桌面开发工具。' }
        Import-Module (Join-Path $vs 'Common7\Tools\Microsoft.VisualStudio.DevShell.dll')
        Enter-VsDevShell -VsInstallPath $vs -SkipAutomaticLocation -DevCmdArguments '-arch=x64 -host_arch=x64' | Out-Null
    }
    & "$PSScriptRoot/windows-winui.ps1"
    cargo build --release --locked -p xst-core -p xst-proxy
    if ($LASTEXITCODE) { throw 'Rust 构建失败' }
    $out = (New-Item -ItemType Directory -Path $OutputDirectory -Force).FullName
    Copy-Item -LiteralPath target/release/xst-proxy.exe -Destination $out
    $metadata = cargo metadata --locked --no-deps --format-version 1 | ConvertFrom-Json
    $version = ($metadata.packages | Where-Object name -eq 'xst-core').version
    if ($version -notmatch '^\d+\.\d+\.\d+$') { throw '无效的 xst-core 版本' }
    "#define XST_VERSION L`"$version`"" | Set-Content -Encoding ascii (Join-Path $out 'xst_version.h')
    # Use the same named color roles as the macOS client at build time.
    $themes = Get-Content -Raw -Encoding utf8 apps/common/colors.json | ConvertFrom-Json
    $presets = foreach ($theme in $themes.PSObject.Properties) {
        $presetName = $theme.Name
        foreach ($variant in $theme.Value.PSObject.Properties) {
            $roles = foreach ($color in $variant.Value) {
                if ($color -notmatch '^(#[0-9A-Fa-f]{6}|)$') { throw "无效配色：$presetName" }
                'L"' + $color + '"'
            }
            if ($roles.Count -ne 8) { throw "配色方案格式错误：$presetName" }
            '{L"' + $presetName + '", L"' + $variant.Name + '", {' + ($roles -join ',') + '}},'
        }
    }
    if (!$presets) { throw '配色预设为空' }
    $presets | Set-Content -Encoding utf8 (Join-Path $out 'xst_presets.inc')
    rc.exe /nologo /i apps/windows /fo "$out/xst.res" apps/windows/xst.rc
    if ($LASTEXITCODE) { throw 'Windows 图标编译失败' }
    cl.exe /nologo /utf-8 /std:c++20 /EHsc /O2 /MT /DUNICODE /D_UNICODE apps/windows/console.cpp "/Fo$out/" "/Fe$out/xst-console.exe"
    if ($LASTEXITCODE) { throw 'Windows 控制台助手编译失败' }
    cl.exe /nologo /utf-8 /std:c++20 /bigobj /await:strict "/I$out" /Ibuild/winui-headers /DNTDDI_VERSION=0x0A00000B /EHsc /O2 /MD /DUNICODE /D_UNICODE /D_WIN32_WINNT=0x0A00 /Icrates/xst-core/include apps/windows/main.cpp apps/windows/settings.cpp apps/windows/glass.cpp apps/windows/tools.cpp apps/windows/winui.cpp apps/windows/updates.cpp apps/windows/remote.cpp apps/windows/askpass.cpp "/Fo$out\" "/Fe$out/xst.exe" "$out/xst.res" /link build/winui-headers/Microsoft.WindowsAppRuntime.Bootstrap.lib /SUBSYSTEM:WINDOWS target/release/xst_core.lib d2d1.lib d3d11.lib dwmapi.lib dwrite.lib windowscodecs.lib imm32.lib comctl32.lib uxtheme.lib dwmapi.lib gdi32.lib ole32.lib shell32.lib advapi32.lib user32.lib gdi32.lib userenv.lib ws2_32.lib bcrypt.lib ntdll.lib uuid.lib credui.lib secur32.lib dbghelp.lib iphlpapi.lib pdh.lib windowsapp.lib OneCoreUAP.lib comdlg32.lib shlwapi.lib shcore.lib
    if ($LASTEXITCODE) { throw 'Windows 客户端构建失败' }
    Copy-Item -LiteralPath build/winui-headers/Microsoft.WindowsAppRuntime.Bootstrap.dll -Destination $out
    Copy-Item -LiteralPath assets/xterm-xst.terminfo -Destination $out
    if ($Action -eq 'run') { & "$out/xst.exe" }
} finally { Pop-Location }
