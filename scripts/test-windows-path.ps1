using namespace Microsoft.Win32
param([string]$Compiler = "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe")
$ErrorActionPreference = 'Stop'
$logic = (Resolve-Path -LiteralPath "$PSScriptRoot\windows-path.iss").Path
$id = 'xst-test-' + [guid]::NewGuid().ToString()
$temp = [IO.Path]::GetTempPath().TrimEnd('\')
$work = (New-Item -ItemType Directory -Path (Join-Path $temp $id)).FullName
$rootKey = "Software\$id"
$envKey = "$rootKey\Environment"
$setup = "$work\setup.exe"
Write-Host "测试目录 $work | HKCU\$rootKey"

# 只安装占位文件，不创建卸载注册项、快捷方式，不调用真实安装包。
@"
[Setup]
AppId=$id
AppName=$id
AppVersion=1.0
DefaultDirName=$work\default
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UsePreviousAppDir=no
CreateUninstallRegKey=no
CloseApplications=no
RestartApplications=no
DisableProgramGroupPage=yes
OutputDir=.
OutputBaseFilename=setup
[Files]
Source: "probe.txt"; DestDir: "{app}"
[Code]
const
  EnvironmentKey = '$envKey';
  InstallerKey = '$rootKey\Installer';
#include "$logic"
procedure CurStepChanged(Step: TSetupStep);
begin
  if Step = ssPostInstall then InstallPath;
end;
procedure CurUninstallStepChanged(Step: TUninstallStep);
begin
  if Step = usUninstall then UninstallPath;
end;
"@ | Set-Content -LiteralPath "$work\probe.iss" -Encoding utf8BOM
Set-Content -LiteralPath "$work\probe.txt" -Value $id
& $Compiler /Q "$work\probe.iss"
if ($LASTEXITCODE -or !(Test-Path -LiteralPath $setup)) { throw '测试包编译失败' }

function Invoke-Probe([string]$Directory, [switch]$Uninstall) {
    $program = if ($Uninstall) { "$Directory\unins000.exe" } else { $setup }
    $log = "$work\$([guid]::NewGuid()).log"
    $options = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=""$log""")
    if (!$Uninstall) { $options += "/DIR=""$Directory""" }
    $process = Start-Process -FilePath $program -WorkingDirectory $work -ArgumentList $options -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "$program exit $($process.ExitCode), $log" }
    if ((Test-Path -LiteralPath "$Directory\probe.txt") -eq [bool]$Uninstall) { throw "占位文件状态异常 $log" }
}

function Assert-ProbePath($Expected, $Kind) {
    $key = [Registry]::CurrentUser.OpenSubKey($envKey)
    $value = $type = $null
    if ($key) {
        try {
            $value = $key.GetValue('Path', $null, [RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($null -ne $value) { $type = $key.GetValueKind('Path').ToString() }
        } finally { $key.Dispose() }
    }
    if ($Expected -cne $value -or ($Kind -and $type -ne $Kind)) {
        throw "预期 [$Kind] <$Expected>，实际 [$type] <$value>"
    }
}

$previousRoot = $env:XST_PATH_TEST_ROOT
if ([Registry]::CurrentUser.OpenSubKey($rootKey)) { throw '测试键意外存在' }
try {
    $app = "$work\首次 xst"
    Invoke-Probe $app
    Assert-ProbePath $app
    Invoke-Probe $app -Uninstall
    Assert-ProbePath $null
    Write-Host 'PASS 原先无 Path，卸载后仍不存在'

    foreach ($kind in 'ExpandString','String') {
        $original = '%LOCALAPPDATA%\工具 路径;%未展开%\Bin;C:\Program Files\Other;;"C:\A;B";' + ('C:\Other;' * 150)
        $key = [Registry]::CurrentUser.CreateSubKey($envKey)
        try { $key.SetValue('Path', $original, [RegistryValueKind]$kind) } finally { $key.Dispose() }
        $app = "$work\$kind xst"
        $next = "$work\$kind new xst"
        foreach ($dir in $app,$app,$next) {
            Invoke-Probe $dir
            Assert-ProbePath "$dir;$original" $kind
        }
        Invoke-Probe $next -Uninstall
        Assert-ProbePath $original $kind
        Write-Host "PASS $kind 首装、重装、换目录、卸载"
    }

    $env:XST_PATH_TEST_ROOT = $work
    $app = "$work\已有 xst"
    $existing = '"%XST_PATH_TEST_ROOT%\已有 XST\"'
    $key = [Registry]::CurrentUser.CreateSubKey($envKey)
    try { $key.SetValue('Path', "C:\Tools;$existing;%USERPROFILE%\My Bin", [RegistryValueKind]::ExpandString) } finally { $key.Dispose() }
    foreach ($step in 'install','reinstall','uninstall') {
        Invoke-Probe $app -Uninstall:($step -eq 'uninstall')
        Assert-ProbePath "$existing;C:\Tools;%USERPROFILE%\My Bin" 'ExpandString'
    }
    Write-Host 'PASS 已有用户条目前移，重装和卸载后保留'
} finally {
    $env:XST_PATH_TEST_ROOT = $previousRoot
    [Registry]::CurrentUser.DeleteSubKeyTree($rootKey, $false)
}
if ([IO.Path]::GetDirectoryName($work) -eq $temp -and [IO.Path]::GetFileName($work) -eq $id) {
    Remove-Item -LiteralPath $work -Force -Recurse
}
