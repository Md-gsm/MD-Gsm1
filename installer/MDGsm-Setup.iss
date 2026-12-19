#ifndef PublishDir
  #define PublishDir AddBackslash(SourcePath) + "..\artifacts\windows-publish\desktop"
#endif
#ifndef ApiPublishDir
  #define ApiPublishDir AddBackslash(SourcePath) + "..\artifacts\windows-publish\api"
#endif
#ifndef OutputDir
  #define OutputDir AddBackslash(SourcePath) + "..\artifacts\installer"
#endif
#ifndef PostgreSqlArchivePath
  #define PostgreSqlArchivePath AddBackslash(SourcePath) + "..\artifacts\dependencies\postgresql-18.7-2-windows-x64-binaries.zip"
#endif
#ifndef VCRedistPath
  #define VCRedistPath AddBackslash(SourcePath) + "..\artifacts\dependencies\vc_redist.x64.exe"
#endif
#ifndef MigratorExePath
  #define MigratorExePath AddBackslash(SourcePath) + "..\artifacts\windows-publish\migrator\MDGsm.DbMigrator.exe"
#endif
#ifndef TestDatabaseFailure
  #define TestDatabaseFailure 0
#endif

#define AppName "MD-Gsm"
#define AppVersion "0.3.1"
#define AppPublisher "MD-Gsm"
#define AppExeName "MDGsm.Desktop.exe"

[Setup]
AppId={{D64C41D7-3B82-4B64-94F9-5FA4FCD9E130}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
AppComments=Controlled Windows installation candidate. API service uses LocalService and a service-specific SID. Application migrations are applied by the restricted Setup migration identity before the API service starts.
DefaultDirName={autopf}\MD-Gsm
DisableDirPage=yes
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=MD-Gsm-Setup-v0.3.1
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayName={#AppName}
Uninstallable=yes
CloseApplications=yes
RestartApplications=no
SetupLogging=yes
UsePreviousAppDir=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Additional shortcuts:"; Flags: unchecked

[Files]
Source: "{#PublishDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#ApiPublishDir}\*"; DestDir: "{app}\Api"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#SourcePath}\Install-MDGsmApiService.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourcePath}\Invoke-MDGsmO46SecurityProfile.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourcePath}\Provision-MDGsmCentralDatabase.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourcePath}\Provision-MDGsmAuditSecurityMachineCertificate.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourcePath}\Initialize-MDGsmO46JournalDirectory.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#PostgreSqlArchivePath}"; DestDir: "{tmp}"; Flags: dontcopy nocompression
Source: "{#VCRedistPath}"; DestDir: "{tmp}"; Flags: dontcopy nocompression
Source: "{#SourcePath}\Provision-MDGsmCentralDatabase.ps1"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\Provision-MDGsmAuditSecurityDeliveryIdentities.ps1"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\..\database\provisioning\0000-create-database.sql"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\..\database\provisioning\0001-create-runtime-group.sql"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\..\database\provisioning\0002-create-api-login.sql"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\..\database\provisioning\0003-grant-connect.sql"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\..\database\provisioning\0003-auditsecurity-delivery-identities.sql"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\..\database\operations\identityaccess-runtime-role-grants.sql"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\..\database\operations\organization-first-run-runtime-role-grants.sql"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\..\database\operations\accounting-first-run-runtime-role-grants.sql"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\Apply-MDGsmApplicationMigrations.ps1"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#MigratorExePath}"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#SourcePath}\Export-MDGsmCentralPostgreSqlReadOnlyAttestation.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourcePath}\Configure-MDGsmNetwork.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourcePath}\Initialize-MDGsmCertificateProvider.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourcePath}\Install-MDGsmApiService.ps1"; Flags: dontcopy
Source: "{#SourcePath}\Uninstall-MDGsmApiService.ps1"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\MD-Gsm"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\MD-Gsm"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Code]
var
  ServiceStatePath: String;
  ServiceSetupScriptPath: String;
  ServiceSetupLogPath: String;
  ServiceSetupOutputLogPath: String;
  PostgreSqlArchiveTempPath: String;
  VCRedistTempPath: String;
  PostgreSqlProvisionerTempPath: String;
  DatabaseMigratorTempPath: String;
  ApplicationMigrationScriptTempPath: String;
  ProvisioningSqlTempDirectory: String;

function IsWizardLaunchSmokeTest(): Boolean;
begin
  // CI-only opt-in for proving ExecAsOriginalUser launches the real WPF Wizard
  // while the installer itself remains silent. Normal customer installs still
  // launch only through the ordinary interactive Setup path.
  Result := ExpandConstant('{param:O46WizardLaunchSmoke|0}') = '1';
end;

function InitializeSetup(): Boolean;
begin
  ServiceStatePath := ExpandConstant('{tmp}\MD-Gsm-MDGsmApi-ServiceState.json');
  ServiceSetupScriptPath := ExpandConstant('{tmp}\Install-MDGsmApiService.ps1');
  // Keep the non-secret service setup evidence outside Inno Setup's
  // disposable extraction directory so post-install CI checks can read it.
  ServiceSetupLogPath := GetEnv('TEMP');
  if ServiceSetupLogPath = '' then
    ServiceSetupLogPath := ExpandConstant('{tmp}');
  ServiceSetupLogPath := AddBackslash(ServiceSetupLogPath) + 'MD-Gsm-ApiServiceSetup.log';
  ServiceSetupOutputLogPath := ExpandConstant('{tmp}\MD-Gsm-ApiServiceSetup-console.log');
  PostgreSqlArchiveTempPath := ExpandConstant('{tmp}\postgresql-18.7-2-windows-x64-binaries.zip');
  VCRedistTempPath := ExpandConstant('{tmp}\vc_redist.x64.exe');
  PostgreSqlProvisionerTempPath := ExpandConstant('{tmp}\Provision-MDGsmCentralDatabase.ps1');
  DatabaseMigratorTempPath := ExpandConstant('{tmp}\MDGsm.DbMigrator.exe');
  ApplicationMigrationScriptTempPath := ExpandConstant('{tmp}\Apply-MDGsmApplicationMigrations.ps1');
  ProvisioningSqlTempDirectory := ExpandConstant('{tmp}');
  ExtractTemporaryFile('Install-MDGsmApiService.ps1');
  ExtractTemporaryFile('Provision-MDGsmCentralDatabase.ps1');
  ExtractTemporaryFile('Provision-MDGsmAuditSecurityDeliveryIdentities.ps1');
  ExtractTemporaryFile('postgresql-18.7-2-windows-x64-binaries.zip');
  ExtractTemporaryFile('vc_redist.x64.exe');
  ExtractTemporaryFile('0000-create-database.sql');
  ExtractTemporaryFile('0001-create-runtime-group.sql');
  ExtractTemporaryFile('0002-create-api-login.sql');
  ExtractTemporaryFile('0003-grant-connect.sql');
  ExtractTemporaryFile('0003-auditsecurity-delivery-identities.sql');
  ExtractTemporaryFile('identityaccess-runtime-role-grants.sql');
  ExtractTemporaryFile('organization-first-run-runtime-role-grants.sql');
  ExtractTemporaryFile('accounting-first-run-runtime-role-grants.sql');
  ExtractTemporaryFile('MDGsm.DbMigrator.exe');
  ExtractTemporaryFile('Apply-MDGsmApplicationMigrations.ps1');
  Result := True;
end;

procedure RunApiServicePhase(const Phase: String);
var
  ResultCode: Integer;
  PowerShellPath: String;
  CommandInterpreter: String;
  Parameters: String;
  SetupDiagnosticText: AnsiString;
  ConsoleDiagnosticText: AnsiString;
begin
  PowerShellPath := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  CommandInterpreter := ExpandConstant('{cmd}');
  SaveStringToFile(ServiceSetupOutputLogPath, 'Starting PowerShell service setup phase: ' + Phase + #13#10, False);
  Parameters := '/D /S /C ""' + PowerShellPath + '" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
    ServiceSetupScriptPath + '" -InstallDirectory "' + ExpandConstant('{app}') +
    '" -ServiceStatePath "' + ServiceStatePath + '" -SetupLogPath "' + ServiceSetupLogPath +
    '" -PostgreSqlArchivePath "' + PostgreSqlArchiveTempPath +
    '" -ProvisionerPath "' + PostgreSqlProvisionerTempPath +
    '" -ProvisioningSqlDirectory "' + ProvisioningSqlTempDirectory +
    '" -OperationsSqlDirectory "' + ProvisioningSqlTempDirectory +
    '" -DatabaseMigratorPath "' + DatabaseMigratorTempPath +
    '" -ApplicationMigrationScriptPath "' + ApplicationMigrationScriptTempPath +
    '" -VCRedistPath "' + VCRedistTempPath +
    '" -Phase "' + Phase + '" > "' + ServiceSetupOutputLogPath + '" 2>&1"';
  if not Exec(CommandInterpreter, Parameters, ExpandConstant('{tmp}'), SW_HIDE, ewWaitUntilTerminated, ResultCode) then
    RaiseException('Could not start the MD-Gsm API service setup phase: ' + Phase);
  if ResultCode <> 0 then
  begin
    SetupDiagnosticText := '';
    ConsoleDiagnosticText := '';
    if LoadStringFromFile(ServiceSetupLogPath, SetupDiagnosticText) then
      SetupDiagnosticText := Copy(String(SetupDiagnosticText), 1, 8000);
    if LoadStringFromFile(ServiceSetupOutputLogPath, ConsoleDiagnosticText) then
      ConsoleDiagnosticText := Copy(String(ConsoleDiagnosticText), 1, 8000);
    RaiseException('MD-Gsm setup phase failed: ' + Phase + ' (exit ' + IntToStr(ResultCode) + ').' + #13#10 +
      '=== PowerShell stdout/stderr ===' + #13#10 + String(ConsoleDiagnosticText) + #13#10 +
      '=== Service setup log ===' + #13#10 + String(SetupDiagnosticText));
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  OriginalPhaseError: String;
  RestorePhaseError: String;
begin
  // Runs before Inno Setup checks/terminates processes using files to be replaced.
  // Stop MDGsmApi deliberately here, not through implicit Restart Manager behavior.
  try
    RunApiServicePhase('Prepare');
  except
    OriginalPhaseError := GetExceptionMessage;
    try
      RunApiServicePhase('Restore');
    except
      RestorePhaseError := GetExceptionMessage;
      RaiseException(OriginalPhaseError + #13#10 +
        'Setup could not restore the pre-install API service state: ' + RestorePhaseError);
    end;
    RaiseException(OriginalPhaseError);
  end;
#if TestDatabaseFailure
  // Test-build only: force the real Database phase to reject its final
  // provisioning SQL input after the existing cluster has been verified.
  // This must happen before Inno Setup begins copying [Files] to Program Files.
  if not DeleteFile(ExpandConstant('{tmp}\0003-grant-connect.sql')) then
    RaiseException('Test setup could not inject the missing final PostgreSQL grant template.');
#endif
  // Provision PostgreSQL and the protected API LOGIN before any Desktop/API
  // files are copied to Program Files. A database failure therefore cannot
  // leave a preview shell that looks like a successful product installation.
  try
    RunApiServicePhase('Database');
  except
    OriginalPhaseError := GetExceptionMessage;
    // Prepare may have stopped a previously running service. Restore its
    // exact pre-Setup registration and running/stopped state before aborting.
    try
      RunApiServicePhase('Restore');
    except
      RestorePhaseError := GetExceptionMessage;
      RaiseException(OriginalPhaseError + #13#10 +
        'Setup could not restore the pre-install API service state: ' + RestorePhaseError);
    end;
    RaiseException(OriginalPhaseError);
  end;
  Result := '';
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  NetworkConfigText: AnsiString;
  NetworkConfigPath: String;
  WizardReadinessPath: String;
  WizardReadinessText: AnsiString;
  DesktopExePath: String;
  LaunchResultCode: Integer;
begin
  if CurStep = ssPostInstall then
  begin
    RunApiServicePhase('Install');
    if not WizardSilent then
    begin
      NetworkConfigPath := ExpandConstant('{commonappdata}\MD-Gsm\Network\api-network.json');
      if LoadStringFromFile(NetworkConfigPath, NetworkConfigText) and
         (Pos('"RemoteAccessEnabled": true', NetworkConfigText) > 0) then
      begin
        MsgBox(
          'زیرساخت سرور مرکزی، PostgreSQL، Migrationهای برنامه، مجوزهای محدود Runtime، API، HTTPS و پوشهٔ محافظت‌شدهٔ Journal نصب و بررسی شد.' + #13#10 + #13#10 +
          'شناسهٔ نصب پایدار نگهداری می‌شود و آماده‌سازی Journal در همین نصب‌کننده انجام شده است.' + #13#10 +
          'ویزارد راه‌اندازی مالک به‌صورت خودکار پس از پایان نصب باز می‌شود. فعال شدن ویزارد وابسته به اجرای فیزیکی آزمون PCP/TPM نیست؛ وضعیت پروفایل قفل در خود ویزارد نمایش داده می‌شود. آزمون سخت‌افزاری بعداً ادامه پیدا می‌کند و سطح حفاظت نرم‌افزاری به‌عنوان TPM ثبت نمی‌شود.' + #13#10 + #13#10 +
          'برای اتصال رایانه‌های دیگر، فایل اتصال زیر را از طریق فلش مورد اعتماد یا مسیر امن به آن رایانه منتقل کنید و در نصب‌کنندهٔ Client انتخاب کنید:' + #13#10 +
          'C:\Users\Public\Documents\MD-Gsm-Client-Connection.mdgsm.json' + #13#10 + #13#10 +
          'هیچ رمز دیتابیس یا کلید خصوصی در این فایل وجود ندارد.',
          mbInformation, MB_OK);
      end
      else
      begin
        MsgBox(
          'زیرساخت سرور مرکزی، PostgreSQL، API و HTTPS محلی نصب شد و پوشهٔ محافظت‌شدهٔ Journal در همین Setup آماده و بررسی شد.' + #13#10 + #13#10 +
          'برای جلوگیری از دسترسی ناخواسته، اتصال رایانه‌های دیگر فعال نشد. اگر شبکهٔ فعلی، شبکهٔ داخلی و مورد اعتماد شماست، آن را در تنظیمات Windows روی Private قرار دهید و سپس نصب‌کننده را با گزینهٔ Repair دوباره اجرا کنید.' + #13#10 + #13#10 +
          'ویزارد راه‌اندازی مالک پس از پایان نصب به‌صورت خودکار باز می‌شود. اگر پروفایل Software KSP انتخاب شده باشد، کلیدهای محلی و محدود به سرویس فعال‌اند اما ضدبازگشت سخت‌افزاری ادعا نمی‌شود؛ آزمون PCP/TPM بعداً انجام خواهد شد. دسترسی شبکه‌ای تا تکمیل سازمان و دوره مالی بسته می‌ماند.' + #13#10 + #13#10 +
          'پایگاه داده PostgreSQL همچنان فقط روی همین رایانه قابل دسترسی است.',
          mbInformation, MB_OK);
      end;
    end;
  end
  else if CurStep = ssDone then
  begin
    if IsWizardLaunchSmokeTest() then
      Log('O46 wizard launch smoke switch was detected by Setup.')
    else
      Log('O46 wizard launch smoke switch was not detected.');
    if WizardSilent then
      Log('O46 Setup is running in silent mode.')
    else
      Log('O46 Setup is running in interactive mode.');

    if (not WizardSilent) or IsWizardLaunchSmokeTest() then
    begin
      WizardReadinessPath := ExpandConstant('{commonappdata}\MD-Gsm\Provisioning\Setup\wizard-launch.ready');
      DesktopExePath := ExpandConstant('{app}\MDGsm.Desktop.exe');
      WizardReadinessText := '';
      if not FileExists(DesktopExePath) then
        Log('O46 Wizard launch skipped: Desktop executable is missing.')
      else if not LoadStringFromFile(WizardReadinessPath, WizardReadinessText) then
        Log('O46 Wizard launch skipped: post-provisioning readiness receipt could not be read.')
      else if (Pos('O46_WIZARD_READY_V1', String(WizardReadinessText)) = 0) or
              (Pos('EnablePipe=true', String(WizardReadinessText)) = 0) or
              (Pos('ShowWizard=true', String(WizardReadinessText)) = 0) or
              (Pos('DesktopWizard=true', String(WizardReadinessText)) = 0) then
        Log('O46 Wizard launch skipped: readiness receipt does not prove exact Pipe/API/Desktop flags.')
      else
      begin
        Log('O46 Wizard launch: validated post-provisioning receipt; calling ExecAsOriginalUser for the installed Desktop executable.');
        LaunchResultCode := 0;
        if ExecAsOriginalUser(
          DesktopExePath, '', ExpandConstant('{app}'), SW_SHOWNORMAL, ewNoWait, LaunchResultCode) then
          Log('O46 Wizard launch: ExecAsOriginalUser accepted the process launch; result code=' + IntToStr(LaunchResultCode) + '.')
        else
          Log('WARNING: ExecAsOriginalUser rejected the local first-run Wizard launch; error=' +
            IntToStr(LaunchResultCode) + ' (' + SysErrorMessage(LaunchResultCode) + ').');
      end;
    end;
  end;
end;

procedure DeinitializeSetup();
var
  ResultCode: Integer;
  PowerShellPath: String;
  Parameters: String;
begin
  // If Setup exits or raises after Prepare, restore the original service state.
  // A successful Install phase removes this state record, making this a no-op.
  if (ServiceStatePath <> '') and FileExists(ServiceStatePath) then
  begin
    PowerShellPath := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
    Parameters := '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
      ServiceSetupScriptPath + '" -InstallDirectory "' + ExpandConstant('{app}') +
      '" -ServiceStatePath "' + ServiceStatePath + '" -Phase "Restore"';
    if Exec(PowerShellPath, Parameters, ExpandConstant('{tmp}'), SW_HIDE, ewWaitUntilTerminated, ResultCode) then
    begin
      if ResultCode <> 0 then
        Log('WARNING: API service state restore phase failed with exit code ' + IntToStr(ResultCode));
    end
    else
      Log('WARNING: Could not start API service state restore phase after Setup termination.');
  end;
end;

[UninstallRun]
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ""{app}\Uninstall-MDGsmApiService.ps1"" -ServiceName ""MDGsmApi"""; RunOnceId: "MDGsmApiServiceCleanup"; Flags: runhidden waituntilterminated
