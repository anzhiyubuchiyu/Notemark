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

; 整个 Release 目录必须一起安装：exe 依赖 dll、data\flutter_assets、Pi worker 与 AOCI 引擎。
[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent

; 卸载只清理安装目录；用户数据在 %APPDATA% 下，安装包不会删除。
[UninstallDelete]
Type: filesandordirs; Name: "{app}"