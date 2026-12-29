; 使用 Inno Setup 6.7.4，在本目录用 ISCC /DChineseFile=简体中文语言包路径 online.iss 编译。
; 语言包取自 https://raw.githubusercontent.com/jrsoftware/issrc/is-6_7_4/Files/Languages/Unofficial/ChineseSimplified.isl
; 发布时将本文件指定的原始 ZIP 和生成的安装器一并上传到同一标签。
#define Version "1.3.1"
#define Folder "kiloguard-" + Version
#define Archive Folder + "-windows-x64.zip"
#define Site "https://github.com/sumusangan/KiloGuard"
#define Digest "b0bcaf3d8db6e260981b4ddb645152d579435f5cdb7431b73d6d8be778568100"
#define ExpandedSize 47373395
#ifndef ChineseFile
  #error 请用 /DChineseFile 指定简体中文语言文件
#endif
#if LowerCase(GetSHA256OfFile(ChineseFile)) != "7d544b9bb1d142cfa11f2e5d3cc8abe2e55f8e066c5124e3772675aa236e1278"
  #error 简体中文语言文件校验失败
#endif

[Setup]
AppId=KiloGuard.Online
AppName=KiloGuard
AppVersion={#Version}
AppPublisher=KiloGuard
AppPublisherURL={#Site}
AppUpdatesURL={#Site}/releases
DefaultDirName={localappdata}\Programs\KiloGuard
DefaultGroupName=KiloGuard
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DisableProgramGroupPage=yes
DisableWelcomePage=no
DisableDirPage=no
UsePreviousAppDir=yes
AllowNoIcons=yes
ArchiveExtraction=full
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#Folder}\KiloGuard.exe
OutputBaseFilename={#Folder}-online-setup
WizardStyle=modern
CloseApplications=no
RestartApplications=no
Compression=lzma2/max
SolidCompression=yes

[Languages]
Name: "zh"; MessagesFile: "{#ChineseFile}"

[Messages]
WelcomeLabel2=安装程序将在这台电脑上安装 KiloGuard {#Version}。%n%n点击“安装”后，将从 GitHub 下载约 18 MiB 的 Windows 客户端，校验文件并自动解压。%n%n首次启动时，如缺少音频组件，客户端会提示另行下载约 54 MiB。请保持网络连接。
ReadyLabel1=点击“安装”从 GitHub 下载并校验 KiloGuard {#Version}，然后安装到所选目录。

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; Flags: unchecked

[Files]
Source: "{#Site}/releases/download/v{#Version}/{#Archive}"; DestDir: "{app}"; DestName: "{#Archive}"; ExternalSize: {#ExpandedSize}; Hash: "{#Digest}"; Flags: external download extractarchive ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\KiloGuard"; Filename: "{app}\{#Folder}\KiloGuard.exe"; WorkingDir: "{app}\{#Folder}"
Name: "{userdesktop}\KiloGuard"; Filename: "{app}\{#Folder}\KiloGuard.exe"; WorkingDir: "{app}\{#Folder}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#Folder}\KiloGuard.exe"; WorkingDir: "{app}\{#Folder}"; Description: "启动 KiloGuard"; Flags: nowait postinstall skipifsilent
