#define AppVersion "1.2.0"
[Setup]
AppId=PRadar.Windows
AppName=PRadar
AppVersion={#AppVersion}
AppPublisher=codesigner
AppPublisherURL=https://github.com/codesigner/PRadar
DefaultDirName={localappdata}\Programs\PRadar
DefaultGroupName=PRadar
PrivilegesRequired=lowest
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.19041
SetupIconFile=PRadar.ico
UninstallDisplayIcon={app}\PRadar.exe
OutputDir=..\build
OutputBaseFilename=PRadar-{#AppVersion}-win-x64-Setup
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked
Name: "startup"; Description: "Open PRadar at login"; Flags: unchecked

[Files]
Source: "..\build\PRadar-{#AppVersion}-win-x64\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\PRadar"; Filename: "{app}\PRadar.exe"
Name: "{userdesktop}\PRadar"; Filename: "{app}\PRadar.exe"; Tasks: desktopicon
Name: "{userstartup}\PRadar"; Filename: "{app}\PRadar.exe"; Parameters: "--startup"; Tasks: startup

[Run]
Filename: "{app}\PRadar.exe"; Description: "{cm:LaunchProgram,PRadar}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: files; Name: "{userstartup}\PRadar.lnk"
