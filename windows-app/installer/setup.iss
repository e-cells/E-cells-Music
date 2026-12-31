; 易格音乐 (E-Cells Music) Inno Setup 6 安装包脚本
; 支持 x86 / x64 / arm64 三架构单文件极小化安装包构建
; 用法示例:
;   ISCC.exe /DAppVersion=2.3.0 /DArch=x64 /DExePath=..\dist\ecells-music-v2.3.0-windows-x64.exe setup.iss

#ifndef AppVersion
  #define AppVersion "2.3.0"
#endif

#ifndef Arch
  #define Arch "x64"
#endif

#ifndef ExePath
  #define ExePath "..\dist\ecells-music-v" + AppVersion + "-windows-" + Arch + ".exe"
#endif

#define AppName "易格音乐"
#define AppNameEn "ECellsMusic"
#define AppPublisher "易格音乐 (E-Cells Music)"
#define AppExeName "ECellsMusic.exe"
#define AppURL "https://github.com/ecells-music"

[Setup]
; 保持三个架构共享同一 AppId，方便覆盖升级与统一卸载记录
AppId={{8E3C6A2D-5B91-4E7C-9D4A-2F1A8B6E4C01}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion} ({#Arch})
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}
AppUpdatesURL={#AppURL}
DefaultDirName={autopf}\{#AppNameEn}
DefaultGroupName={#AppName}
AllowNoIcons=yes
OutputDir=..\dist
OutputBaseFilename=ecells-music-v{#AppVersion}-windows-{#Arch}-setup
SetupIconFile=app.ico
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName} {#AppVersion}

; 默认当前用户免 UAC 安装，同时允许用户切换为“所有用户安装”
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog

; 极小体积高压缩比配置 (LZMA2)
Compression=lzma2/ultra64
SolidCompression=yes
LZMAUseSeparateProcess=yes

; 现代简洁向导外观
WizardStyle=modern
DisableWelcomePage=no
DisableProgramGroupPage=auto

; 与主程序单实例互斥锁保持一致，安装/卸载时自动提醒关闭运行中的客户端
AppMutex=Local\ECellsMusicWindowsSingleInstance
CloseApplications=yes
RestartApplications=no

; 按架构精确限制目标系统
#if Arch == "x64"
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#elif Arch == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#endif

; 版本信息嵌入到安装程序 EXE 属性中
VersionInfoVersion={#AppVersion}.0
VersionInfoProductName={#AppName}
VersionInfoProductVersion={#AppVersion}
VersionInfoDescription={#AppName} Windows 安装程序 ({#Arch})
VersionInfoCompany={#AppPublisher}

[Languages]
Name: "chinesesimp"; MessagesFile: "compiler:Default.isl,ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "autostart"; Description: "{cm:AutoStartProgram,{#AppName}}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#ExePath}"; DestDir: "{app}"; DestName: "{#AppExeName}"; Flags: ignoreversion

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExeName}"; IconFilename: "{app}\{#AppExeName}"
Name: "{group}\{cm:UninstallProgram,{#AppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; IconFilename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Registry]
; 开机自启（仅当用户勾选时写入当前用户 Run 项，卸载时自动清理）
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "{#AppNameEn}"; ValueData: """{app}\{#AppExeName}"""; Flags: uninsdeletevalue; Tasks: autostart

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
