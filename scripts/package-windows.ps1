param([string]$Compiler)
$ErrorActionPreference = 'Stop'
Push-Location (Split-Path -Parent $PSScriptRoot)
try {
    if (!$Compiler) {
        $Compiler = @((Get-Command ISCC.exe -ErrorAction SilentlyContinue).Source,
            "$env:LOCALAPPDATA/Programs/Inno Setup 6/ISCC.exe",
            "${env:ProgramFiles(x86)}/Inno Setup 6/ISCC.exe") |
            Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    }
    if (!$Compiler) { throw '需要 Inno Setup 6，请安装或使用 -Compiler 指定 ISCC.exe。' }
    & "$PSScriptRoot/test-windows.ps1"
    $metadata = cargo metadata --locked --no-deps --format-version 1 | ConvertFrom-Json
    $version = ($metadata.packages | Where-Object name -eq 'xst-core').version
    $dir = New-Item -ItemType Directory -Force build/windows-prereqs
    foreach ($url in 'https://aka.ms/vs/17/release/vc_redist.x64.exe',
            'https://aka.ms/windowsappsdk/2.7/2.7.0/windowsappruntimeinstall-x64.exe') {
        $file = Join-Path $dir.FullName ([Uri]$url).Segments[-1]
        if (!(Test-Path -LiteralPath $file)) { Invoke-WebRequest $url -OutFile $file }
        $signature = Get-AuthenticodeSignature $file
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '^CN=Microsoft Corporation,') {
            throw "运行库签名无效：$file"
        }
    }
    & $Compiler "/DAppVersion=$version" "$PSScriptRoot/windows-setup.iss"
    if ($LASTEXITCODE) { throw 'Windows 安装包生成失败' }
    $installer = Get-Item "build/xst-$version-windows-x64-setup.exe"
    $digest = (Get-FileHash $installer.FullName).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText("$($installer.FullName).sha256", "$digest  $($installer.Name)`n", [Text.Encoding]::ASCII)
} finally { Pop-Location }
