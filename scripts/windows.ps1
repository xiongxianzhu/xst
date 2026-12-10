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
    cargo build --release --locked -p xst-core
    if ($LASTEXITCODE) { throw 'Rust 构建失败' }
    $out = (New-Item -ItemType Directory -Path $OutputDirectory -Force).FullName
    rc.exe /nologo /i apps/windows /fo "$out/xst.res" apps/windows/xst.rc
    if ($LASTEXITCODE) { throw 'Windows 图标编译失败' }
    cl.exe /nologo /utf-8 /std:c++20 /bigobj /await:strict /Ibuild/winui-headers /DNTDDI_VERSION=0x0A00000B /EHsc /O2 /MD /DUNICODE /D_UNICODE /D_WIN32_WINNT=0x0A00 /Icrates/xst-core/include apps/windows/main.cpp apps/windows/winui.cpp apps/windows/remote.cpp apps/windows/askpass.cpp "/Fo$out\" "/Fe$out/xst.exe" "$out/xst.res" /link /SUBSYSTEM:WINDOWS target/release/xst_core.lib d2d1.lib dwmapi.lib dwrite.lib windowscodecs.lib imm32.lib comctl32.lib ole32.lib shell32.lib advapi32.lib user32.lib gdi32.lib userenv.lib ws2_32.lib bcrypt.lib ntdll.lib uuid.lib windowsapp.lib OneCoreUAP.lib comdlg32.lib shlwapi.lib shcore.lib
    if ($LASTEXITCODE) { throw 'Windows 客户端构建失败' }
    Copy-Item -LiteralPath assets/xterm-xst.terminfo -Destination $out
    if ($Action -eq 'run') { & "$out/xst.exe" }
} finally { Pop-Location }
