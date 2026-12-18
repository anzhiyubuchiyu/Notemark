; Notemark Windows 安装包脚本（Inno Setup 6.5+）
; 编译入口：installer\build-installer.ps1
; 也可以手工编译：iscc /DAppVersion=1.0.0 apps\notemark_desktop\installer\notemark.iss
; ChineseSimplified.isl 取自 Inno Setup 上游 Files/Languages/ChineseSimplified.isl（6.5+）。

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

#define AppName "Notemark"
#define AppExeName "notemark_desktop.exe"
#define AppIdValue "{{90C113CD-AFBB-42E0-8877-63D3EE0FBE5C}"

[Setup]
AppId={#AppIdValue}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppName}
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
OutputDir=..\dist
OutputBaseFilename=Notemark-{#AppVersion}-setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes
RestartApplications=no
VersionInfoVersion={#AppVersion}.0
VersionInfoProductName={#AppName}
VersionInfoProductVersion={#AppVersion}
VersionInfoDescription={#AppName} Setup

[Languages]
Name: "chinesesimplified"; MessagesFile: "ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

; 整个 Release 目录必须一起安装：exe 依赖 dll、data\flutter_assets、Pi worker 与 Codebase Memory 引擎。
[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent

; 卸载只强制清理安装目录；用户数据由 [Code] 段的卸载询问决定是否删除。
[UninstallDelete]
Type: filesandordirs; Name: "{app}"

; 卸载时在结束页询问是否删除两份用户数据目录：
;   %APPDATA%\Notemark      内容数据（空间库、附件、设置）
;   %APPDATA%\com.notemark  AI 配置（偏好、供应商、技能、提示词）
; 默认不删除；只有用户明确勾选才递归移除，且只删这两个固定目录。
[Code]
var
  DeleteAppDataCheckbox: TNewCheckBox;

procedure InitializeUninstallProgressForm;
var
  Page: TNewNotebookPage;
begin
  Page := UninstallProgressForm.InnerNotebook.ActivePage;

  DeleteAppDataCheckbox := TNewCheckBox.Create(UninstallProgressForm);
  DeleteAppDataCheckbox.Parent := Page;
  DeleteAppDataCheckbox.Left := 23;
  DeleteAppDataCheckbox.Top := 100;
  DeleteAppDataCheckbox.Width := 420;
  DeleteAppDataCheckbox.Caption := '删除用户数据（%APPDATA%\Notemark 与 %APPDATA%\com.notemark），此操作不可撤销';
  DeleteAppDataCheckbox.Checked := False;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  AppData: string;
  DataDir: string;
  AiConfigDir: string;
begin
  // usUninstall 阶段进度窗体仍在，读取勾选状态安全；默认不勾选即保留数据。
  if CurUninstallStep <> usUninstall then
    Exit;
  if (DeleteAppDataCheckbox = nil) or (not DeleteAppDataCheckbox.Checked) then
    Exit;

  AppData := ExpandConstant('{appdata}');
  DataDir := AddBackslash(AppData) + 'Notemark';
  AiConfigDir := AddBackslash(AppData) + 'com.notemark';

  if DirExists(DataDir) then
    DelTree(DataDir, True, True, True);
  if DirExists(AiConfigDir) then
    DelTree(AiConfigDir, True, True, True);
end;
