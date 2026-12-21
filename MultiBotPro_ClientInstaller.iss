#ifndef StageRoot
  #define StageRoot "S"
#endif

[Setup]
AppName=Synaptix Prime
AppVersion=1.0
DefaultDirName={autopf}\Synaptix Prime
DisableProgramGroupPage=yes
OutputBaseFilename=Synaptix_Prime_Setup
OutputDir=Output
SetupIconFile=romeo.ico
Compression=lzma
SolidCompression=yes
PrivilegesRequired=lowest
WizardStyle=modern

[Files]
Source: "{#StageRoot}\E\*"; Excludes: "*.db-wal,*.db-shm"; DestDir: "{tmp}\Payload\Experts\SynaptixPrime"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageRoot}\L\*"; DestDir: "{tmp}\Payload\Libraries"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageRoot}\P\*"; DestDir: "{tmp}\Payload\Presets"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist
Source: "{#StageRoot}\T\*"; DestDir: "{tmp}\Payload\Profiles\Templates"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist

[Code]
var
  TerminalsPage: TInputOptionWizardPage;
  FoundHashes: TArrayOfString;
  SelectAllIdx: Integer;
  ErrorCode: Integer;

function InitializeSetup: Boolean;
var
  PowerShellPath: string;
  ResultCode: Integer;
begin
  PowerShellPath := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  if not FileExists(PowerShellPath) then
  begin
    MsgBox('Cannot verify that MetaTrader is closed because Windows PowerShell was not found. Close all MetaTrader 5 terminals and run setup again.', mbError, MB_OK);
    Result := False;
    exit;
  end;

  if not Exec(PowerShellPath,
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "if (Get-Process -Name terminal64 -ErrorAction SilentlyContinue) { exit 19 } else { exit 0 }"',
    '', SW_HIDE, ewWaitUntilTerminated, ResultCode) then
  begin
    MsgBox('Setup could not check whether MetaTrader is running. Close all MetaTrader 5 terminals and run setup again.', mbError, MB_OK);
    Result := False;
    exit;
  end;

  if ResultCode <> 0 then
  begin
    MsgBox('Close all MetaTrader 5 terminals before installing Synaptix Prime. A running terminal can keep ShadowMaster.exe or accel.dll in use and prevent setup from replacing it.', mbError, MB_OK);
    Result := False;
    exit;
  end;

  Result := True;
end;

procedure CheckListBoxClickCheck(Sender: TObject);
var
  i: Integer;
  IsChecked: Boolean;
begin
  if TerminalsPage.CheckListBox.ItemIndex = SelectAllIdx then
  begin
    IsChecked := TerminalsPage.CheckListBox.Checked[SelectAllIdx];
    for i := 1 to TerminalsPage.CheckListBox.Items.Count - 1 do
      TerminalsPage.CheckListBox.Checked[i] := IsChecked;
  end;
end;

procedure InitializeWizard;
var
  AppDataPath: string;
  FindRec: TFindRec;
  TerminalName: string;
begin
  TerminalsPage := CreateInputOptionPage(wpSelectDir,
    'Select MetaTrader 5 Terminals',
    'Where would you like to install Synaptix Prime?',
    'Select the terminal folders you want to install the fully bundled bot to.',
    False, False);

  SelectAllIdx := TerminalsPage.Add('Install to ALL Terminals');
  TerminalsPage.CheckListBox.Checked[SelectAllIdx] := False;
  TerminalsPage.CheckListBox.OnClickCheck := @CheckListBoxClickCheck;

  AppDataPath := ExpandConstant('{userappdata}\MetaQuotes\Terminal\');

  if FindFirst(AppDataPath + '*', FindRec) then
  begin
    try
      repeat
        if (FindRec.Attributes and FILE_ATTRIBUTE_DIRECTORY) <> 0 then
        begin
          if (FindRec.Name <> '.') and (FindRec.Name <> '..') and (FindRec.Name <> 'Common') and (Length(FindRec.Name) = 32) then
          begin
            TerminalName := AppDataPath + FindRec.Name;

            SetArrayLength(FoundHashes, GetArrayLength(FoundHashes) + 1);
            FoundHashes[GetArrayLength(FoundHashes) - 1] := FindRec.Name;
            TerminalsPage.Add(TerminalName);
          end;
        end;
      until not FindNext(FindRec);
    finally
      FindClose(FindRec);
    end;
  end;
end;

procedure CopyDir(const SourcePath, DestPath: String);
var
  FindRec: TFindRec;
  SourceFilePath, DestFilePath: String;
  CopyAttempt: Integer;
  CopyError: LongInt;
  Copied: Boolean;
begin
  if not DirExists(SourcePath) then exit;
  if not DirExists(DestPath) then ForceDirectories(DestPath);

  if FindFirst(SourcePath + '\*', FindRec) then
  begin
    try
      repeat
        if (FindRec.Name <> '.') and (FindRec.Name <> '..') then
        begin
          SourceFilePath := SourcePath + '\' + FindRec.Name;
          DestFilePath := DestPath + '\' + FindRec.Name;
          if (FindRec.Attributes and FILE_ATTRIBUTE_DIRECTORY) <> 0 then
            CopyDir(SourceFilePath, DestFilePath)
          else
            if not (FileExists(DestFilePath) and
              ((CompareText(ExtractFileExt(DestFilePath), '.db') = 0) or
               (CompareText(ExtractFileExt(DestFilePath), '.set') = 0) or
               (CompareText(ExtractFileExt(DestFilePath), '.json') = 0))) then
            begin
              Copied := False;
              CopyError := 0;
              for CopyAttempt := 1 to 8 do
              begin
                if CopyFile(SourceFilePath, DestFilePath, False) then
                begin
                  Copied := True;
                  break;
                end;
                CopyError := DLLGetLastError();
                Sleep(500);
              end;
              if not Copied then
                RaiseException('Could not install file: ' + DestFilePath + #13#10 +
                  'Windows error: ' + IntToStr(CopyError) + #13#10 +
                  'Close MetaTrader 5 and retry. If this file is ShadowMaster.exe, verify ShadowMaster is no longer running.');
            end;
        end;
      until not FindNext(FindRec);
    finally
      FindClose(FindRec);
    end;
  end;
end;

procedure DeployPayloadToTerminal(const DestBase: string; const PayloadSrc: string);
var
  PowerShellPath: string;
  StopScriptPath: string;
  StopScript: string;
  ShadowMasterPath: string;
  InitDbExe: string;
  InitDbArg: string;

begin
  PowerShellPath := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  StopScriptPath := ExpandConstant('{tmp}\Stop-MultiBotProShadowMaster.ps1');
  ShadowMasterPath := DestBase + '\MQL5\Experts\SynaptixPrime\PythonApp\ShadowMaster.exe';
  StopScript := '$target = $args[0]' + #13#10 +
    '$q = [StringComparison]::OrdinalIgnoreCase' + #13#10 +
    '$p = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object { $_.Name -eq ''ShadowMaster.exe'' -and $_.ExecutablePath -and [String]::Equals($_.ExecutablePath, $target, $q) })' + #13#10 +
    'foreach ($item in $p) { Stop-Process -Id $item.ProcessId -Force -ErrorAction Stop }' + #13#10 +
    'Start-Sleep -Milliseconds 500' + #13#10 +
    '$left = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object { $_.Name -eq ''ShadowMaster.exe'' -and $_.ExecutablePath -and [String]::Equals($_.ExecutablePath, $target, $q) })' + #13#10 +
    'if ($left.Count -gt 0) { exit 21 }' + #13#10 +
    'exit 0';
  if not SaveStringToFile(StopScriptPath, StopScript, False) then
    RaiseException('Could not prepare the ShadowMaster shutdown helper.');
  if FileExists(ShadowMasterPath) then
  begin
    if not Exec(PowerShellPath,
      '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ' + AddQuotes(StopScriptPath) + ' ' + AddQuotes(ShadowMasterPath),
      '', SW_HIDE, ewWaitUntilTerminated, ErrorCode) or (ErrorCode <> 0) then
      RaiseException('Could not stop the existing ShadowMaster process at ' + ShadowMasterPath + '. Close that terminal and run setup again.');
  end;

  CopyDir(PayloadSrc + '\Experts', DestBase + '\MQL5\Experts');
  CopyDir(PayloadSrc + '\Libraries', DestBase + '\MQL5\Libraries');
  CopyDir(PayloadSrc + '\Presets', DestBase + '\MQL5\Presets');
  CopyDir(PayloadSrc + '\Profiles', DestBase + '\MQL5\Profiles');

  InitDbExe := DestBase + '\MQL5\Experts\SynaptixPrime\PythonApp\init_database.exe';
  InitDbArg := '"' + DestBase + '\MQL5\Files"';
  if not Exec(InitDbExe, InitDbArg, '', SW_HIDE, ewWaitUntilTerminated, ErrorCode) or (ErrorCode <> 0) then
    RaiseException('Database initialization failed for ' + DestBase);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  i: Integer;
  DestBase: string;
  PayloadSrc: string;
  InstallAll: Boolean;
begin
  if CurStep = ssPostInstall then
  begin
    PayloadSrc := ExpandConstant('{tmp}\Payload');
    InstallAll := TerminalsPage.CheckListBox.Checked[SelectAllIdx];

    for i := 1 to TerminalsPage.CheckListBox.Items.Count - 1 do
    begin
      if InstallAll or TerminalsPage.CheckListBox.Checked[i] then
      begin
        DestBase := ExpandConstant('{userappdata}\MetaQuotes\Terminal\') + FoundHashes[i - 1];
        Log('Deploying bundled payload to: ' + DestBase);
        DeployPayloadToTerminal(DestBase, PayloadSrc);
      end;
    end;
  end;
end;
