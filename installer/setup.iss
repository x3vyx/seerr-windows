; Seerr for Windows. Installs the app that build\stage.mjs staged, then hands
; over to Register-Seerr.ps1 for everything that touches Windows itself.
;
;   ISCC /DAppVersion=3.5.2 /DStage=..\stage setup.iss
;
; Silent installs accept /DATADIR="D:\Seerr" and /PORT=5055.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef Stage
  #define Stage "..\stage"
#endif
#define Repo "https://github.com/x3vyx/seerr-windows"

[Setup]
; Identifies the install. Changing it would install a second copy next to the
; existing one instead of upgrading it.
AppId={{B5F0A1C2-4D9E-4A2A-9A3F-2C4F5E8B7A11}
AppName=Seerr
AppVersion={#AppVersion}
AppVerName=Seerr {#AppVersion}
AppPublisher=Seerr for Windows (unofficial)
AppPublisherURL={#Repo}
AppSupportURL={#Repo}/issues
AppUpdatesURL={#Repo}/releases
DefaultDirName={autopf}\Seerr
DisableProgramGroupPage=yes
PrivilegesRequired=admin
SetupArchitecture=x64
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
SetupIconFile=seerr.ico
UninstallDisplayName=Seerr
UninstallDisplayIcon={app}\seerr.ico
; The default appends, so the log would grow by a full file list on every update.
; [UninstallDelete] removes the whole folder anyway.
UninstallLogMode=overwrite
OutputDir=Output
OutputBaseFilename=Seerr-{#AppVersion}-windows-x64-setup
Compression=lzma2/ultra64
SolidCompression=yes
; The service is stopped in PrepareToInstall, so there is nothing left to close.
CloseApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "autoupdate"; Description: "Keep Seerr updated automatically (checks daily at 04:00)"

[InstallDelete]
; A build must not inherit files from the one before it.
Type: filesandordirs; Name: "{app}\app"
; Left by installers from before the app was staged file by file.
Type: filesandordirs; Name: "{app}\node"
Type: filesandordirs; Name: "{app}\service"
Type: filesandordirs; Name: "{app}\updater"
Type: files;          Name: "{app}\install-service.cmd"
Type: files;          Name: "{app}\uninstall-service.cmd"
Type: filesandordirs; Name: "{autoprograms}\Seerr"

[Files]
Source: "{#Stage}\app\*";      DestDir: "{app}\app"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Stage}\node.exe";   DestDir: "{app}";     Flags: ignoreversion
Source: "nssm.exe";            DestDir: "{app}";     Flags: ignoreversion
Source: "seerr.ico";           DestDir: "{app}";     Flags: ignoreversion
Source: "Register-Seerr.ps1";  DestDir: "{app}";     Flags: ignoreversion
Source: "Update-Seerr.ps1";    DestDir: "{app}";     Flags: ignoreversion

[Icons]
Name: "{autoprograms}\Seerr"; Filename: "http://localhost:{code:GetPort}/"; IconFilename: "{app}\seerr.ico"

[Registry]
; Where the data lives, so the next install and the updater can find it.
Root: HKLM; Subkey: "SOFTWARE\Seerr"; ValueType: string; ValueName: "DataDir"; \
  ValueData: "{code:GetDataDir}"; Flags: uninsdeletekey

[Run]
Filename: "http://localhost:{code:GetPort}/"; Description: "Open Seerr in your browser"; \
  Flags: postinstall shellexec skipifsilent nowait

[UninstallRun]
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; \
  Parameters: "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ""{app}\Register-Seerr.ps1"" -Remove"; \
  Flags: runhidden waituntilterminated; RunOnceId: "UnregisterSeerr"

[UninstallDelete]
; The update cache and whatever Seerr wrote into its app folder. The data
; folder is somewhere else and is kept.
Type: filesandordirs; Name: "{app}"

[Code]
var
  DataDirPage: TInputDirWizardPage;
  PortPage: TInputQueryWizardPage;

// The port the service already uses, so an upgrade keeps it. NSSM stores the
// service's environment as a REG_MULTI_SZ, which arrives NUL-separated.
function GetInstalledPort: string;
var
  Environment, Digits: string;
  I: Integer;
begin
  Result := '5055';
  if not RegQueryMultiStringValue(HKEY_LOCAL_MACHINE,
      'SYSTEM\CurrentControlSet\Services\Seerr\Parameters',
      'AppEnvironmentExtra', Environment) then Exit;

  Environment := #0 + Environment;
  I := Pos(#0 + 'PORT=', Environment);
  if I = 0 then Exit;

  Digits := '';
  I := I + Length(#0 + 'PORT=');
  while (I <= Length(Environment)) and (Environment[I] >= '0') and (Environment[I] <= '9') do begin
    Digits := Digits + Environment[I];
    I := I + 1;
  end;
  if Digits <> '' then Result := Digits;
end;

procedure InitializeWizard;
var
  DataDir, Port: string;
begin
  DataDirPage := CreateInputDirPage(wpSelectDir,
    'Data folder',
    'Where should Seerr keep its database, settings and logs?',
    'This folder is kept when Seerr is updated or uninstalled.' + #13#10 + #13#10 +
    'It has to be on a local drive: the database does not work reliably ' +
    'over a network share.',
    False, '');
  DataDirPage.Add('');

  DataDir := ExpandConstant('{param:DATADIR|}');
  if DataDir = '' then
    RegQueryStringValue(HKEY_LOCAL_MACHINE, 'SOFTWARE\Seerr', 'DataDir', DataDir);
  if DataDir = '' then
    DataDir := ExpandConstant('{commonappdata}\Seerr');
  DataDirPage.Values[0] := DataDir;

  PortPage := CreateInputQueryPage(DataDirPage.ID,
    'Port',
    'Which port should Seerr listen on?',
    'Seerr will be at http://localhost:<port>/ and the port is opened in ' +
    'Windows Firewall so other devices on your network can reach it.');
  PortPage.Add('Port:', False);

  Port := ExpandConstant('{param:PORT|}');
  if Port = '' then Port := GetInstalledPort();
  PortPage.Values[0] := Port;
end;

function IsLocalPath(const Path: string): Boolean;
begin
  Result := (Length(Path) >= 3) and (Path[2] = ':') and (Path[3] = '\');
end;

function IsPort(const S: string): Boolean;
var
  N: Integer;
begin
  N := StrToIntDef(S, 0);
  Result := (N >= 1) and (N <= 65535) and (IntToStr(N) = S);
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if (CurPageID = DataDirPage.ID) and not IsLocalPath(DataDirPage.Values[0]) then begin
    SuppressibleMsgBox('Choose a folder on a local drive, for example D:\Seerr.', mbError, MB_OK, IDOK);
    Result := False;
  end;
  if (CurPageID = PortPage.ID) and not IsPort(PortPage.Values[0]) then begin
    SuppressibleMsgBox('Enter a port number between 1 and 65535.', mbError, MB_OK, IDOK);
    Result := False;
  end;
end;

// Without the trailing backslash: before a closing quote it would escape the
// quote on the command line built below.
function GetDataDir(Param: string): string;
begin
  Result := RemoveBackslash(DataDirPage.Values[0]);
end;

function GetPort(Param: string): string;
begin
  Result := PortPage.Values[0];
end;

// node.exe and nssm.exe cannot be replaced while the service runs.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ResultCode: Integer;
begin
  Result := '';
  Exec(ExpandConstant('{sys}\net.exe'), 'stop Seerr', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

function Join(const Lines: TArrayOfString): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Lines) - 1 do
    Result := Result + Lines[I] + #13#10;
end;

// SuppressibleMsgBox, never MsgBox: the updater runs Setup silently in
// session 0, where nobody could ever dismiss a message box.
procedure CurStepChanged(CurStep: TSetupStep);
var
  Parameters: string;
  ResultCode: Integer;
  Output: TExecOutput;
begin
  if CurStep <> ssPostInstall then Exit;

  WizardForm.StatusLabel.Caption := 'Starting Seerr...';
  Parameters := '-NoProfile -NonInteractive -ExecutionPolicy Bypass' +
    ' -File "' + ExpandConstant('{app}\Register-Seerr.ps1') + '"' +
    ' -DataDir "' + GetDataDir('') + '" -Port ' + GetPort('');
  if WizardIsTaskSelected('autoupdate') then
    Parameters := Parameters + ' -AutoUpdate';

  if not ExecAndCaptureOutput(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
      Parameters, '', SW_HIDE, ewWaitUntilTerminated, ResultCode, Output) then
    SuppressibleMsgBox('Could not run PowerShell to set up the Seerr service:' + #13#10 +
      SysErrorMessage(ResultCode), mbError, MB_OK, IDOK)
  else if ResultCode = 3 then
    SuppressibleMsgBox('Seerr is installed and its service is running, but it has not ' +
      'answered yet. The first start can take a few minutes while Windows scans the new ' +
      'files.' + #13#10 + #13#10 + 'If it does not come up, look at the logs in:' + #13#10 +
      GetDataDir('') + '\logs', mbInformation, MB_OK, IDOK)
  else if ResultCode <> 0 then
    SuppressibleMsgBox('Seerr was copied, but setting up its service failed:' + #13#10 + #13#10 +
      Join(Output.StdErr) + Join(Output.StdOut), mbError, MB_OK, IDOK);
end;
