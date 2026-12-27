#ifndef AppVersion
#error Supply AppVersion from the Cargo package version
#endif
[Setup]
AppId=xst-terminal
AppName=xst
AppVersion={#AppVersion}
VersionInfoVersion={#AppVersion}.0
DefaultDirName={code:DefaultInstallDir}
DisableDirPage=no
CloseApplications=yes
CloseApplicationsFilter=xst.exe
RestartApplications=no
PrivilegesRequired=lowest
ChangesEnvironment=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
UninstallDisplayIcon={app}\xst.exe
SetupIconFile=..\assets\icons\cursor-cat\xst.ico
OutputDir=..\build
OutputBaseFilename=xst-{#AppVersion}-windows-amd64
Compression=lzma2/fast
WizardStyle=modern
LanguageDetectionMethod=uilanguage
UsePreviousLanguage=no
ShowLanguageDialog=no
[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "chinesesimplified"; MessagesFile: "ChineseSimplified.isl"
[CustomMessages]
english.LaunchXst=Launch xst
chinesesimplified.LaunchXst=立即启动 xst
english.DesktopShortcut=Create a desktop shortcut
chinesesimplified.DesktopShortcut=创建桌面快捷方式
english.VcError=Microsoft Visual C++ Runtime installation failed (%1).
chinesesimplified.VcError=Microsoft Visual C++ 运行库安装失败（%1）。
english.AppRuntimeError=Windows App Runtime installation failed (%1).
chinesesimplified.AppRuntimeError=Windows App Runtime 安装失败（%1）。
[Files]
Source: "..\build\windows\Microsoft.WindowsAppRuntime.Bootstrap.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\xst-proxy.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\xst-console.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\xst.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\xterm-xst.terminfo"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows-prereqs\vc_redist.x64.exe"; Flags: dontcopy
Source: "..\build\windows-prereqs\windowsappruntimeinstall-x64.exe"; Flags: dontcopy
[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\App Paths\xst.exe"; ValueType: string; ValueData: "{app}\xst.exe"; Flags: uninsdeletevalue uninsdeletekeyifempty
[Icons]
Name: "{userprograms}\xst"; Filename: "{app}\xst.exe"; WorkingDir: "{%USERPROFILE}"
[Run]
Filename: "{app}\xst.exe"; WorkingDir: "{%USERPROFILE}"; Description: "{cm:LaunchXst}"; Flags: postinstall nowait skipifsilent
[UninstallDelete]
Type: files; Name: "{userdesktop}\xst.lnk"; Check: ShortcutPointsToApp
[Code]
const
  EnvironmentKey = 'Environment';
  InstallerKey = 'Software\xst';
var
  DesktopChoice: TNewCheckBox;

#include "windows-path.iss"

function DefaultInstallDir(Param: String): String;
begin
  if DirExists('D:\') then Result := 'D:\xst'
  else Result := ExpandConstant('{localappdata}\Programs\xst');
end;

function ShortcutPointsToApp: Boolean;
var
  Shell, Link: Variant;
  Path: String;
begin
  Result := False;
  Path := ExpandConstant('{userdesktop}\xst.lnk');
  if FileExists(Path) then
    try
      Shell := CreateOleObject('WScript.Shell');
      Link := Shell.CreateShortcut(Path);
      Result := CompareText(Link.TargetPath, ExpandConstant('{app}\xst.exe')) = 0;
    except
      Log(GetExceptionMessage);
    end;
end;

procedure InitializeWizard;
begin
  DesktopChoice := TNewCheckBox.Create(WizardForm);
  DesktopChoice.Parent := WizardForm.FinishedPage;
  DesktopChoice.Caption := CustomMessage('DesktopShortcut');
  DesktopChoice.Left := WizardForm.RunList.Left;
  DesktopChoice.Top := WizardForm.RunList.Top;
  DesktopChoice.Width := WizardForm.RunList.Width;
  DesktopChoice.Height := ScaleY(24);
  DesktopChoice.TabOrder := WizardForm.RunList.TabOrder + 1;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if CurPageID = wpFinished then begin
    DesktopChoice.Top := WizardForm.RunList.Top + ScaleY(28);
    DesktopChoice.Visible := WizardForm.RunList.Visible;
    DesktopChoice.Enabled := not FileExists(ExpandConstant('{userdesktop}\xst.lnk'));
    DesktopChoice.Checked := ShortcutPointsToApp;
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then InstallPath;
  if (CurStep = ssDone) and not WizardSilent and DesktopChoice.Checked and DesktopChoice.Enabled then
    if not FileExists(ExpandConstant('{userdesktop}\xst.lnk')) then
      try
        CreateShellLink(ExpandConstant('{userdesktop}\xst.lnk'), 'xst', ExpandConstant('{app}\xst.exe'),
          '', ExpandConstant('{%USERPROFILE}'), ExpandConstant('{app}\xst.exe'), 0, SW_SHOWNORMAL);
      except
        MsgBox(GetExceptionMessage, mbError, MB_OK);
      end;
end;

procedure CurUninstallStepChanged(CurStep: TUninstallStep);
begin
  if CurStep = usUninstall then UninstallPath;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
  InstalledVersion: Int64;
begin
  if not GetPackedVersion(ExpandConstant('{sys}\msvcp140.dll'), InstalledVersion) or
     (ComparePackedVersion(InstalledVersion, PackVersionComponents({#StringChange(GetVersionNumbersString("..\build\windows-prereqs\vc_redist.x64.exe"), ".", ",")})) < 0) then begin
  ExtractTemporaryFile('vc_redist.x64.exe');
  if not ShellExec('', ExpandConstant('{tmp}\vc_redist.x64.exe'), '/install /quiet /norestart', '', SW_HIDE, ewWaitUntilTerminated, Code) or
     ((Code <> 0) and (Code <> 1638) and (Code <> 3010)) then begin
    Result := FmtMessage(CustomMessage('VcError'), [IntToStr(Code)]);
    Exit;
  end;
  NeedsRestart := Code = 3010;
  end;
  ExtractTemporaryFile('windowsappruntimeinstall-x64.exe');
  if not Exec(ExpandConstant('{tmp}\windowsappruntimeinstall-x64.exe'), '--quiet', '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
    Result := FmtMessage(CustomMessage('AppRuntimeError'), [IntToStr(Code)]);
end;
