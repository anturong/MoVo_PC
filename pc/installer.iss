; MoVo PC installer (Inno Setup 6)
; 保留完整安装向导与进度条；中文文案 + 品牌图 + 版本资源，避免「裸英文向导」观感
; 文件必须保存为 UTF-8 with BOM，否则 ISCC 会按 ANSI 读中文导致乱码

#define MyAppName "MoVo PC"
; 打包产物目录（默认 dist\MoVo PC，可用 /DPayloadDir= 覆盖，
; 这样就能输出到新目录、不用先删掉旧的 dist）
#ifndef PayloadDir
  #define PayloadDir "dist\MoVo PC"
#endif
; 版本号单点：从 version.txt 读（ISPP ReadIni；SourcePath 是本 .iss 所在目录）。
; PC 版本独立演进，与手机端 App 版本号无关。
#define MyAppVersion ReadIni(SourcePath + "\version.txt", "Version", "Number", "")
#define MyAppPublisher "anturong"
#define MyAppExeName "MoVo PC.exe"

[Setup]
AppId={{B7E4A9C2-3D51-4F6E-8A2B-9C0D1E2F3A4B}}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL=https://github.com/anturong/MoVo_PC
AppSupportURL=https://github.com/anturong/MoVo_PC/issues
AppUpdatesURL=https://github.com/anturong/MoVo_PC/releases
AppComments=手机变电脑输入法 / 麦克风，MoVo PC 端服务与历史剪贴板
AppContact=anturong
VersionInfoVersion={#MyAppVersion}.0
VersionInfoProductVersion={#MyAppVersion}.0
VersionInfoCompany={#MyAppPublisher}
VersionInfoProductName={#MyAppName}
VersionInfoDescription=MoVo PC 安装程序（手机输入法 PC 端）
VersionInfoCopyright=Copyright (C) 2026 {#MyAppPublisher}
VersionInfoOriginalFileName=MoVoPC-Setup-{#MyAppVersion}.exe
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
UninstallDisplayIcon={app}\{#MyAppExeName}
OutputDir=installer
OutputBaseFilename=MoVoPC-Setup-{#MyAppVersion}
SetupIconFile=app_new.ico
WizardImageFile=wizard_large.bmp
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=admin
; 关掉 RestartManager：它关不掉 PyInstaller onefile 的「引导器 + 真身」父子进程对，
; 只会报 "unable to automatically close all applications" 然后整单回滚。
; 旧进程改在 [Code] PrepareToInstall 里用 taskkill /T 硬关。
CloseApplications=no
RestartApplications=no
; 以下页面一律不禁用，安装进度条完整保留
DisableWelcomePage=no
DisableDirPage=no
DisableProgramGroupPage=no
DisableReadyPage=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Messages]
SetupAppTitle=MoVo PC 安装程序
SetupWindowTitle=MoVo PC 安装程序 - %1
UninstallAppTitle=MoVo PC 卸载程序
ButtonNext=下一步(&N) >
ButtonBack=< 上一步(&B)
ButtonInstall=开始安装(&I)
ButtonFinish=完成(&F)
ButtonCancel=取消
ClickNext=点击「下一步」继续，或点击「取消」退出安装。
WelcomeLabel1=欢迎使用 MoVo PC 安装向导
WelcomeLabel2=本向导将把 MoVo PC {#MyAppVersion} 安装到您的电脑。%n%nMoVo PC 是手机变电脑输入法 / 麦克风的 PC 端服务，搭配手机端 App 使用。%n%n安装前建议先关闭正在运行的 MoVo PC，向导会自动处理。%n%n继续前请确认本软件来自 anturong 的 MoVo_PC 仓库。
SelectDirLabel3=安装程序将把 MoVo PC 安装到以下文件夹。
SelectDirBrowseLabel=要安装到其它文件夹，请点击「浏览」并选择该文件夹。
ReadyLabel1=安装程序已准备就绪，即将把 MoVo PC 安装到您的电脑。
ReadyLabel2a=点击「开始安装」继续安装；如需修改设置，请点击「上一步」。
InstallingLabel=正在安装 MoVo PC，请稍候。下方进度条显示当前安装进度。
StatusExtractFiles=正在释放文件...
StatusCreateIcons=正在创建快捷方式...
StatusRunProgram=正在完成安装...
FinishedHeadingLabel=MoVo PC 安装向导已完成
FinishedLabel=MoVo PC 已成功安装到您的电脑。%n%n程序会在系统托盘运行，右键托盘图标可查看二维码、设置端口、打开历史剪贴板与运行日志。
FinishedLabelNoIcons=MoVo PC 已成功安装到您的电脑。
ExitSetupTitle=退出安装
ExitSetupMessage=安装尚未完成。如果现在退出，程序将不会被安装。%n%n您可以稍后再次运行安装程序完成安装。%n%n确定退出安装吗？
ConfirmUninstall=确定要完全卸载 %1 及其所有组件吗？
BrowseDialogTitle=选择目标文件夹
DirExistsTitle=文件夹已存在
DirDoesntExistTitle=文件夹不存在
TranslatorNote=
WizardSelectDir=选择安装文件夹
SelectDirDesc=要将 MoVo PC 安装到哪个文件夹？
ButtonBrowse=浏览(&R)...
DiskSpaceMBLabel=至少需要 [mb] MB 可用磁盘空间。
DiskSpaceGBLabel=至少需要 [gb] GB 可用磁盘空间。
WizardSelectTasks=选择附加任务
SelectTasksDesc=需要执行哪些附加任务？
SelectTasksLabel2=请选择安装期间要执行的附加任务，然后点击「下一步」。
WizardSelectProgramGroup=选择开始菜单文件夹
SelectStartMenuFolderDesc=安装程序应将快捷方式放在哪里？
SelectStartMenuFolderLabel3=安装程序将在以下开始菜单文件夹中创建快捷方式。
SelectStartMenuFolderBrowseLabel=要继续，请点击「下一步」。如需选择其它文件夹，请点击「浏览」。
NoProgramGroupCheck2=不创建开始菜单文件夹(&D)
WizardReady=准备安装
ReadyMemoUserInfo=用户信息：
ReadyMemoDir=安装位置：
ReadyMemoType=安装类型：
ReadyMemoComponents=已选组件：
ReadyMemoGroup=开始菜单文件夹：
ReadyMemoTasks=附加任务：
WizardPreparing=准备安装
PreparingDesc=安装程序正在准备将 MoVo PC 安装到您的电脑。
WizardInstalling=正在安装
ExtractingLabel=正在释放文件...
ClickFinish=点击「完成」退出安装。

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "快捷方式："
Name: "startup"; Description: "开机时自动启动 MoVo PC"; GroupDescription: "后台服务："

[Files]
; Program files (exclude user data so upgrades keep it)
Source: "{#PayloadDir}\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion; Excludes: "config.json,data,data\*"
; User config: keep existing on upgrade (port / toggles / paired devices)
Source: "{#PayloadDir}\config.json"; DestDir: "{app}"; Flags: onlyifdoesntexist
Source: "{#PayloadDir}\data\*"; DestDir: "{app}\data"; Flags: onlyifdoesntexist recursesubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "MoVo PC"; ValueData: """{app}\{#MyAppExeName}"""; Tasks: startup; Flags: uninsdeletevalue

[Run]
; Allow inbound traffic for this program (port-agnostic, survives port changes)
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""MoVo PC"""; Flags: runhidden
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""MoVo PC"" dir=in action=allow program=""{app}\{#MyAppExeName}"" enable=yes"; Flags: runhidden
Filename: "{app}\{#MyAppExeName}"; Description: "启动 MoVo PC"; Flags: nowait postinstall

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""MoVo PC"""; Flags: runhidden; RunOnceId: "DelFirewall"

[Code]
// ── C 位功能介绍横幅：一次一条，每 2.6 秒轮换 ──────────────────────────
// 定时器用官方 CodeDll.iss 的 SetTimer + 内置 CreateCallback 写法，无需第三方 DLL
const
  FEATURE_COUNT = 5;
  BANNER_MS = 2600;
  BRAND_BG = $0018140F;      // 左侧大图底色 (15,20,24)：欢迎/完成页横幅同色，连成一片
  BANNER_LIGHT = $00F2F7EE;  // 内页浅底：淡绿白，白底页面上不再是黑贴纸
  BRAND_TXT = $00F0EDE6;     // 深底上的浅色字
  BANNER_TXT = $00231C15;    // 浅底上的深色字 (#151C23)
  BRAND_ACC = $00A3CC4E;     // 品牌绿

var
  BannerBand: TNewStaticText;
  BannerAccent: TNewStaticText;
  BannerText: TNewStaticText;
  BannerIndex: Integer;
  TimerID: Longword;
  BannerDelta: Integer;
  BannerHeight: Integer;
  BannerTextH: Integer;
  BannerBottom: Integer;
  BrandW1, BrandW2, BrandW3: TNewStaticText;  // 欢迎页
  BrandF1, BrandF2, BrandF3: TNewStaticText;  // 完成页

function SetTimer(hWnd, nIDEvent, uElapse, lpTimerFunc: Longword): Longword;
  external 'SetTimer@user32.dll stdcall';
function KillTimer(hWnd, nIDEvent: Longword): Bool;
  external 'KillTimer@user32.dll stdcall';

function FeatureAt(I: Integer): String;
begin
  case I of
    0: Result := '  1/5   手机当手写板，手写直接上屏';
    1: Result := '  2/5   手机变电脑输入法 / 无线麦克风';
    2: Result := '  3/5   共享剪贴板：手机与 PC 双向同步';
    3: Result := '  4/5   16 条历史剪贴板，可拖到其它软件';
    4: Result := '  5/5   局域网 WSS 加密，断线自动重连';
  else
    Result := '';
  end;
end;

// 左侧品牌文字改成系统字体真控件，不再烧进位图（位图字缩放后发虚）。
// 欢迎页/完成页各有独立大图容器，两套控件分别挂到各自容器上。
function MakeBrand(AParent: TWinControl; ACaption: String; ASize: Integer;
  ABold, AAccent: Boolean; AY, AH: Integer): TNewStaticText;
var
  BW, BH: Integer;
begin
  BW := WizardForm.WizardBitmapImage.Width;
  BH := WizardForm.WizardBitmapImage.Height;
  Result := TNewStaticText.Create(WizardForm);
  Result.Parent := AParent;
  Result.Caption := ACaption;
  Result.AutoSize := False;
  Result.Color := BRAND_BG;
  Result.Font.Name := 'Microsoft YaHei';
  if ABold then Result.Font.Style := [fsBold];
  if AAccent then
    Result.Font.Color := BRAND_ACC
  else
    Result.Font.Color := BRAND_TXT;
  Result.Font.Size := ASize;
  Result.Alignment := taLeftJustify;
  Result.SetBounds(BW * 20 div 164, BH * AY div 314,
                   BW * 124 div 164, BH * AH div 314);
end;

procedure BannerTimerProc(A1, A2, A3, A4: Longword);
begin
  if BannerText = nil then Exit;
  if WizardForm = nil then Exit;
  BannerIndex := (BannerIndex + 1) mod FEATURE_COUNT;
  BannerText.Caption := FeatureAt(BannerIndex);
end;

// 左侧大图只在欢迎页/完成页出现，其它页内容区从 InnerNotebook.Left 起。
// 横幅在这两页要让开大图宽度，右边界始终与正文对齐。
procedure PositionBanner(CurPageID: Integer);
var
  L, T, R, W, H, Pad: Integer;
  Dark: Boolean;
begin
  // 欢迎页/完成页左侧有大图：横幅跟着大图同一个黑，视觉上连成一片
  Dark := (CurPageID = wpWelcome) or (CurPageID = wpFinished);
  R := WizardForm.InnerNotebook.Left + WizardForm.InnerNotebook.Width;
  if Dark then
    L := WizardForm.WizardBitmapImage.Left + WizardForm.WizardBitmapImage.Width
  else
    L := WizardForm.InnerNotebook.Left;
  W := R - L;
  T := WizardForm.PageDescriptionLabel.Top + WizardForm.PageDescriptionLabel.Height + (BannerDelta div 8);
  H := BannerHeight;
  // 色带和文字都用静态文本（TPanel 的自定义底色在向导里不生效，会露出系统灰）
  if Dark then
  begin
    BannerBand.Color := BRAND_BG;
    BannerText.Color := BRAND_BG;
    BannerText.Font.Color := BRAND_TXT;
    Pad := 0;
    BannerAccent.SetBounds(-200, -200, 6, H);
  end
  else
  begin
    BannerBand.Color := BANNER_LIGHT;
    BannerText.Color := BANNER_LIGHT;
    BannerText.Font.Color := BANNER_TXT;
    Pad := 16;
    BannerAccent.Color := BRAND_ACC;
    BannerAccent.SetBounds(L, T, 6, H);
  end;
  BannerBand.SetBounds(L, T, W, H);
  // 静态文本是顶部对齐的，按实测字高手动做垂直居中
  BannerText.SetBounds(L + Pad, T + (H - BannerTextH) div 2, W - Pad, BannerTextH);
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if BannerBand <> nil then PositionBanner(CurPageID);
  // 大图只在欢迎页/完成页出现，品牌文字跟着各自页面显示
  if BrandW1 <> nil then
  begin
    BrandW1.Visible := (CurPageID = wpWelcome);
    BrandW2.Visible := (CurPageID = wpWelcome);
    BrandW3.Visible := (CurPageID = wpWelcome);
    BrandF1.Visible := (CurPageID = wpFinished);
    BrandF2.Visible := (CurPageID = wpFinished);
    BrandF3.Visible := (CurPageID = wpFinished);
  end;
end;

procedure InitializeWizard();
var
  D: Integer;
begin
  // 右上角小图位彻底留白：隐藏控件，而不是删图片文件（删了会露出 Inno 默认图标）
  WizardForm.WizardSmallBitmapImage.Visible := False;

  D := WizardForm.PageDescriptionLabel.Height;
  BannerDelta := D;
  // 横幅高度：比描述行略高，容得下 12 号黑体（最小 38，避免小字号环境下切字）
  BannerHeight := D - (D div 6);
  if BannerHeight < 38 then BannerHeight := 38;
  WizardForm.InnerNotebook.Top := WizardForm.InnerNotebook.Top + D * 2;
  WizardForm.InnerNotebook.Height := WizardForm.InnerNotebook.Height - D * 2;

  BannerBand := TNewStaticText.Create(WizardForm);
  BannerBand.Parent := WizardForm;
  BannerBand.AutoSize := False;
  BannerBand.Caption := ' ';
  BannerBand.Color := BANNER_LIGHT;
  BannerBand.SetBounds(0, 0, 0, 0);
  // 浅底内页左侧的品牌绿竖条（深色页隐藏，免得把大图和横幅切开）
  BannerAccent := TNewStaticText.Create(WizardForm);
  BannerAccent.Parent := WizardForm;
  BannerAccent.AutoSize := False;
  BannerAccent.Caption := ' ';
  BannerAccent.Color := BRAND_ACC;
  BannerAccent.SetBounds(0, 0, 0, 0);
  BannerText := TNewStaticText.Create(WizardForm);
  BannerText.Parent := WizardForm;
  BannerText.AutoSize := False;
  BannerText.Caption := FeatureAt(0);
  BannerText.Font.Name := '黑体';
  BannerText.Font.Style := [fsBold];
  BannerText.Font.Color := $00F0EDE6;
  BannerText.Font.Size := 12;
  BannerText.Alignment := taLeftJustify;
  // 先量出「黑体 12 号加粗」的真实像素行高，后面按它垂直居中
  BannerText.AutoSize := True;
  BannerText.Caption := '1/5  手机当手写板';
  BannerTextH := BannerText.Height;
  BannerText.AutoSize := False;
  BannerText.Caption := FeatureAt(0);

  // 横幅底边：欢迎页/完成页正文原先被压住第一行，露半个字
  BannerBottom := WizardForm.PageDescriptionLabel.Top
                  + WizardForm.PageDescriptionLabel.Height
                  + (D div 8) + BannerHeight;
  WizardForm.WelcomeLabel2.Top := BannerBottom + 10;
  WizardForm.FinishedLabel.Top := BannerBottom + 10;

  // 浏览按钮不吃 [Messages] 的 ButtonBrowse，直接改控件文本
  WizardForm.DirBrowseButton.Caption := '浏览(&R)...';
  WizardForm.GroupBrowseButton.Caption := '浏览(&R)...';

  // 左侧品牌文字：欢迎页一套、完成页一套（各挂自己的大图容器）
  BrandW1 := MakeBrand(WizardForm.WizardBitmapImage.Parent,
    'MoVo PC', 18, True, False, 112, 30);
  BrandW2 := MakeBrand(WizardForm.WizardBitmapImage.Parent,
    'P C   S E R V I C E', 9, False, True, 144, 20);
  BrandW3 := MakeBrand(WizardForm.WizardBitmapImage.Parent,
    'v {#MyAppVersion}  -  anturong', 10, True, False, 266, 22);
  BrandF1 := MakeBrand(WizardForm.WizardBitmapImage2.Parent,
    'MoVo PC', 18, True, False, 112, 30);
  BrandF2 := MakeBrand(WizardForm.WizardBitmapImage2.Parent,
    'P C   S E R V I C E', 9, False, True, 144, 20);
  BrandF3 := MakeBrand(WizardForm.WizardBitmapImage2.Parent,
    'v {#MyAppVersion}  -  anturong', 10, True, False, 266, 22);
  BrandF1.Visible := False;
  BrandF2.Visible := False;
  BrandF3.Visible := False;

  BannerIndex := 0;
  PositionBanner(wpWelcome);
  TimerID := SetTimer(0, 0, BANNER_MS, CreateCallback(@BannerTimerProc));
end;

procedure DeinitializeSetup();
begin
  if TimerID <> 0 then KillTimer(0, TimerID);
  TimerID := 0;
  BannerText := nil;
  BannerBand := nil;
  BannerAccent := nil;
  BrandW1 := nil; BrandW2 := nil; BrandW3 := nil;
  BrandF1 := nil; BrandF2 := nil; BrandF3 := nil;
end;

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
  // 1. 静默结束旧进程
  //    悬浮窗是独立 exe，不杀会占住文件导致升级时替换失败、且旧窗口还留在桌面。
  //    必须直接调 taskkill.exe：走 cmd 时是 OEM 代码页，中文进程名会乱码；
  //    而且 "MoVo *.exe" 这种通配符匹配不到「MoVo 剪贴板.exe」。/T 连子进程一起收。
  Exec(ExpandConstant('{sys}\taskkill.exe'),
    '/F /T /IM "MoVo PC.exe"', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec(ExpandConstant('{sys}\taskkill.exe'),
    '/F /T /IM "MoVo 剪贴板.exe"', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Sleep(900);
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
