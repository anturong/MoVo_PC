; MoVo PC installer (Inno Setup 6)
; Auto-close old version on upgrade / keep user config / firewall allow / optional autostart

#define MyAppName "MoVo PC"
#define MyAppVersion "1.0.10"
#define MyAppExeName "MoVo PC.exe"

[Setup]
AppId={{B7E4A9C2-3D51-4F6E-8A2B-9C0D1E2F3A4B}}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher=anturong
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
UninstallDisplayIcon={app}\{#MyAppExeName}
OutputDir=installer
OutputBaseFilename=MoVoPC-Setup-{#MyAppVersion}
SetupIconFile=app_new.ico
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=admin
CloseApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "startup"; Description: "Start MoVo PC automatically at login"; GroupDescription: "Background service:"

[Files]
; Program files (exclude user data so upgrades keep it)
Source: "dist\MoVo PC\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion; Excludes: "config.json,data,data\*"
; User config: keep existing on upgrade (port / toggles / paired devices)
Source: "dist\MoVo PC\config.json"; DestDir: "{app}"; Flags: onlyifdoesntexist
Source: "dist\MoVo PC\data\*"; DestDir: "{app}\data"; Flags: onlyifdoesntexist recursesubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "MoVo PC"; ValueData: """{app}\{#MyAppExeName}"""; Tasks: startup; Flags: uninsdeletevalue

[Run]
; Allow inbound traffic for this program (port-agnostic, survives port changes)
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""MoVo PC"""; Flags: runhidden
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""MoVo PC"" dir=in action=allow program=""{app}\{#MyAppExeName}"" enable=yes"; Flags: runhidden
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""MoVo PC"""; Flags: runhidden; RunOnceId: "DelFirewall"

[Code]
// Auto-close running instance and fully clean old install (keep user config)
procedure CleanOldInstall;
var
  AppDir, OldDir: String;
begin
  AppDir := ExpandConstant('{app}');
  OldDir := AppDir + '_old';
  if DirExists(AppDir) then
  begin
    DelTree(OldDir, True, True, True);
    // Move entire old dir aside (fast, same volume)
    if RenameFile(AppDir, OldDir) then
    begin
      ForceDirectories(AppDir);
      // Restore user config and data
      if FileExists(OldDir + '\config.json') then
        RenameFile(OldDir + '\config.json', AppDir + '\config.json');
      if DirExists(OldDir + '\data') then
        RenameFile(OldDir + '\data', AppDir + '\data');
      // Remove all remaining stale files of the old version
      DelTree(OldDir, True, True, True);
    end;
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ResultCode: Integer;
begin
  Result := '';
  // 1. Silently kill any running instance (no popup)
  Exec(ExpandConstant('{cmd}'),
    '/C taskkill /IM "MoVo PC.exe" /F >nul 2>&1',
    '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Sleep(800);
  // 2. Wipe old version, keep config.json + data
  CleanOldInstall;
end;

// Kill process on uninstall too
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  ResultCode: Integer;
begin
  if CurUninstallStep = usUninstall then
  begin
    Exec(ExpandConstant('{cmd}'),
      '/C taskkill /IM "MoVo PC.exe" /F >nul 2>&1',
      '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
    Sleep(500);
  end;
end;
