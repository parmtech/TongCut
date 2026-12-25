; TongCut Windows installer (Inno Setup template, I4).
; Build after `flutter build windows --release`. Unsigned until the
; owner has a code-signing certificate (see release/SIGNING.md);
; sign the installer too once a cert exists.
#define MyAppName "TongCut"
#define MyAppVersion "1.0.0"
#define MyAppPublisher "Parmtech"
#define MyAppExeName "tongcut.exe"

[Setup]
AppId={{AU.PARMTECH.TONGCUT}}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\TongCut
DefaultGroupName=TongCut
OutputBaseFilename=TongCut-{#MyAppVersion}-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesInstallIn64BitMode=x64compatible

[Files]
Source: "..\..\apps\tongcut\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{group}\TongCut"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\TongCut"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked
