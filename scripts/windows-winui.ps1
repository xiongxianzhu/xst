# Generate the C++/WinRT projection for the installed Windows App Runtime.
# WebView2 supplies referenced metadata only; xst does not host a browser.
$ErrorActionPreference='Stop'
$runtime=Get-AppxPackage Microsoft.WindowsAppRuntime.2 | Where-Object {
    $_.Architecture -eq 'X64' -and ([version]$_.Version) -ge [version]'2.7.0.0'
} | Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
if(!$runtime){throw '请安装 Windows App Runtime 2.7 x64，下载入口见 README。'}
$tool=(Get-Command cppwinrt.exe -ErrorAction Stop).Source
$headers=Join-Path (Get-Location) 'build/winui-headers'
$cache=(New-Item -ItemType Directory -Force build/winui-sdk).FullName
$stamp=Join-Path $headers '.projection'
$version="$($runtime.PackageFullName) $tool 2.7.0-bootstrap"
if((Test-Path $stamp) -and (Get-Content $stamp -Raw).Trim() -eq $version){return}
Add-Type -AssemblyName System.IO.Compression.FileSystem
function Extract-Metadata($id,$release,$hash,$archive,$entry,$destination){
    $file=Join-Path $cache $archive
    if(!(Test-Path $file) -or (Get-FileHash $file).Hash -ne $hash){
        Invoke-WebRequest "https://api.nuget.org/v3-flatcontainer/$id/$release/$id.$release.nupkg" -OutFile "$file.download"
        if((Get-FileHash "$file.download").Hash -ne $hash){throw "$id 校验失败"}
        Move-Item -LiteralPath "$file.download" -Destination $file -Force
    }
    $zip=[IO.Compression.ZipFile]::OpenRead($file)
    try{
        New-Item -ItemType Directory -Force (Split-Path $destination) | Out-Null
        [IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry($entry),$destination,$true)
    }finally{$zip.Dispose()}
}
$web=Join-Path $cache 'Microsoft.Web.WebView2.Core.winmd'
Extract-Metadata 'microsoft.web.webview2' '1.0.3719.77' '2F6BE3A10A1A8D6D1FDE986AF4131DAB344F8181FFFE75590824E0F4B037ED73' 'web.zip' 'lib/Microsoft.Web.WebView2.Core.winmd' $web
Extract-Metadata 'microsoft.windowsappsdk.interactiveexperiences' '2.7.0' '5DF51FD9E30A6093F737698AE8AD4E8D62D87F7081B00AA6A4EA0B893F03E1C2' 'interop.zip' 'include/winrt/Microsoft.UI.Interop.h' "$headers/winrt/Microsoft.UI.Interop.h"
$bootstrap = 'Microsoft.WindowsAppRuntime.Bootstrap'
foreach ($entry in @('include/MddBootstrap.h', "lib/native/x64/$bootstrap.lib", "runtimes/win-x64/native/$bootstrap.dll")) {
    Extract-Metadata 'microsoft.windowsappsdk.foundation' '2.7.0' '4131660BDA7476EEF751CE134C9847B5A79E4051809BFFBF9DD171F4246AFDF8' 'foundation.zip' $entry (Join-Path $headers ([IO.Path]::GetFileName($entry)))
}
$inputs=@('-in','sdk','-in',$web)
foreach($name in 'Microsoft.UI.Xaml','Microsoft.UI','Microsoft.UI.Text','Microsoft.Graphics','Microsoft.Foundation','Microsoft.Windows.ApplicationModel.Resources'){
    $inputs+=@('-in',(Join-Path $runtime.InstallLocation "$name.winmd"))
}
& $tool @inputs -ref $runtime.InstallLocation -out $headers
if($LASTEXITCODE){throw 'C++/WinRT 投影生成失败'}
Set-Content $stamp $version
