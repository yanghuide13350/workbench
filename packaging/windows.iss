#define AppVersion "1.1.1"
[Setup]
AppId={{738758C3-5672-49D8-A985-991B1D543D55}
AppName=工作台
AppVersion={#AppVersion}
DefaultDirName={localappdata}\Programs\GitWorkbench
DefaultGroupName=工作台
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=GitWorkbench-{#AppVersion}-Windows-Setup
SetupIconFile=workbench.ico
UninstallDisplayIcon={app}\GitWorkbench.exe
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
WizardStyle=modern
[Files]
Source: "..\dist\GitWorkbench\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"
[Icons]
Name: "{group}\工作台"; Filename: "{app}\GitWorkbench.exe"
Name: "{autodesktop}\工作台"; Filename: "{app}\GitWorkbench.exe"; Tasks: desktopicon
[Run]
Filename: "{app}\GitWorkbench.exe"; Description: "Launch Git Workbench"; Flags: nowait postinstall skipifsilent
