; Burjex Prime Terminal - Windows installer (Inno Setup 6). Built by Codemagic (workflow windows-desktop):
;   iscc /DAppVersion=1.0.0 windows\installer\burjex_prime.iss
; Installs for the current user (no administrator password needed), adds Start menu and desktop shortcuts and an
; uninstaller, and starts the terminal when it finishes.

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

[Setup]
; Never change AppId: Windows uses it to upgrade / uninstall the same app.
AppId={{6F3C2A1E-8B4D-4E7A-9C51-2D7E0B9A4F13}
AppName=Burjex Prime Terminal
AppVersion={#AppVersion}
AppVerName=Burjex Prime Terminal {#AppVersion}
AppPublisher=Burjex Prime
AppPublisherURL=https://burjexprime.net
AppSupportURL=https://burjexprime.net
DefaultDirName={autopf}\Burjex Prime Terminal
DefaultGroupName=Burjex Prime
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir=..\..\build\installer
; A fixed name: on the server it is replaced by each new version, and the portal's download button keeps working.
OutputBaseFilename=BurjexPrime-Terminal-Setup
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\BurjexPrime.exe
UninstallDisplayName=Burjex Prime Terminal
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Burjex Prime Terminal"; Filename: "{app}\BurjexPrime.exe"
Name: "{autodesktop}\Burjex Prime Terminal"; Filename: "{app}\BurjexPrime.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\BurjexPrime.exe"; Description: "{cm:LaunchProgram,Burjex Prime Terminal}"; Flags: nowait postinstall skipifsilent
