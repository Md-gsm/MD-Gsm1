using System.Text.Json;
using Xunit;

namespace MDGsm.Domain.Tests;

public sealed class PersonsPreviewInstallerTests
{
    [Fact]
    public void Persons_preview_is_reachable_from_catalog_and_hover_menu()
    {
        var root = FindSolutionRoot();
        var catalogPath = Path.Combine(root, "src", "Host", "Desktop", "Assets", "menu-catalog-fa.json");
        using var catalog = JsonDocument.Parse(File.ReadAllText(catalogPath));
        var allItems = catalog.RootElement.GetProperty("mainMenus")
            .EnumerateArray()
            .SelectMany(menu => menu.GetProperty("groups").EnumerateArray())
            .SelectMany(group => group.GetProperty("items").EnumerateArray())
            .ToArray();
        Assert.Contains(allItems, item =>
            item.GetProperty("id").GetString() == "BASE-P-06" &&
            item.GetProperty("title").GetString() == "ثبت و فهرست اشخاص");

        var codeBehind = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "MainWindow.xaml.cs"));
        var xaml = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "MainWindow.xaml"));
        Assert.Contains("ShowPersonsWorkspace();", codeBehind);
        Assert.Contains("x:Name=\"PersonsPreviewView\"", xaml);
        Assert.Contains("MouseEnter=\"NavMenuButton_MouseEnter\"", xaml);
        Assert.Contains("MouseLeave=\"HeaderRoot_MouseLeave\"", xaml);
        Assert.DoesNotContain("Click=\"NavMenuButton_Click\"", xaml);
        Assert.Contains("ReceptionGrid", xaml);
        Assert.DoesNotContain("x:Name=\"DestinationView\"", xaml);
    }


    [Fact]
    public void Dashboard_matches_reference_sections_and_uses_hover_only_cascading_menus()
    {
        var root = FindSolutionRoot();
        var xaml = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "MainWindow.xaml"));
        var codeBehind = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "MainWindow.xaml.cs"));
        var catalogPath = Path.Combine(root, "src", "Host", "Desktop", "Assets", "menu-catalog-fa.json");
        using var catalog = JsonDocument.Parse(File.ReadAllText(catalogPath));

        Assert.Contains("x:Name=\"HeaderRoot\" Grid.Row=\"0\" MouseLeave=\"HeaderRoot_MouseLeave\"", xaml);
        Assert.Contains("x:Name=\"NavigationHost\" Grid.Row=\"0\"", xaml);
        Assert.Contains("x:Name=\"RootMenuPopup\" Placement=\"Custom\"", xaml);
        Assert.Contains("MouseEnter=\"NavMenuButton_MouseEnter\"", xaml);
        Assert.DoesNotContain("Click=\"NavMenuButton_Click\"", xaml);
        Assert.DoesNotContain("MegaMenuPanel", xaml);
        Assert.Contains("Placement = PlacementMode.Custom", codeBehind);
        Assert.Contains("PlaceRootMenuPopup", codeBehind);
        Assert.Contains("Placement = PlacementMode.Left", codeBehind);
        Assert.Contains("GroupMenuItem_MouseEnter", codeBehind);
        Assert.Contains("GetActionGlyph(action)", codeBehind);
        Assert.Contains("switch (group.DisplayMode.Trim().ToLowerInvariant())", codeBehind);
        Assert.Contains("if (_activeMenuAnchor?.IsMouseOver == true", codeBehind);
        Assert.DoesNotContain("if (!HeaderRoot.IsMouseOver)", codeBehind);

        var menuCount = catalog.RootElement.GetProperty("mainMenus").GetArrayLength();
        Assert.Equal(11, menuCount);
        Assert.Contains("کل پذیرش‌های ثبت‌شده", xaml);
        Assert.Contains("ReceptionGrid", xaml);
        Assert.Contains("WindowState=\"Maximized\"", xaml);
        Assert.Contains("Loaded=\"MainWindow_Loaded\"", xaml);
        Assert.Contains("SizeChanged=\"DashboardView_SizeChanged\"", xaml);
        Assert.Contains("MinHeight=\"600\"", xaml);
        Assert.DoesNotContain("Width=\"1075\"", xaml);
        Assert.Contains("<StackPanel x:Name=\"DashboardContentPanel\" HorizontalAlignment=\"Stretch\" Margin=\"0\">", xaml); // Dashboard uses a responsive, scrollable content panel; outer page padding is intentionally not hard-coded.
        Assert.Contains("DashboardView_SizeChanged", codeBehind);
        Assert.Contains("var horizontalInset = viewportWidth * 0.10;", codeBehind);
        Assert.Contains("var verticalInset = viewportHeight * 0.10;", codeBehind);
        Assert.Contains("DashboardContentPanel.Margin = new Thickness(horizontalInset, verticalInset, horizontalInset, verticalInset);", codeBehind);
        Assert.Contains("x:Name=\"TabDeliveryToday\" Tag=\"deliveryToday\"", xaml);
        Assert.Contains("Background=\"#EFF6FF\" Foreground=\"#1D4ED8\" FontWeight=\"SemiBold\"", xaml);
        Assert.Contains("x:Name=\"TabIntakeToday\" Tag=\"intakeToday\"", xaml);
        Assert.Contains("private string _activeReceptionFilter = \"deliveryToday\";", codeBehind);
        Assert.Contains("<Border Background=\"{Binding MarkerBrush}\" ToolTip=\"{Binding MarkerLabel}\"", xaml);
        Assert.Contains("<Setter Property=\"ToolTip\" Value=\"{Binding MarkerLabel}\"/>", xaml);
        Assert.Contains("UrgentMarkerBrush = CreateFrozenBrush(\"#E00000\")", codeBehind);
        Assert.Contains("PartnerMarkerBrush = CreateFrozenBrush(\"#8B5CF6\")", codeBehind);
        Assert.Contains("LaterDeliveryMarkerBrush = CreateFrozenBrush(\"#10B981\")", codeBehind);
        Assert.Contains("TodayDeliveryMarkerBrush = CreateFrozenBrush(\"#F97316\")", codeBehind);
        Assert.Contains("DueDate.Contains(\"امروز\", StringComparison.Ordinal) && x.Status != \"تحویل داده شده\"", codeBehind);
        var rowStyleStart = xaml.IndexOf("<Style TargetType=\"DataGridRow\">", StringComparison.Ordinal);
        var rowStyleEnd = xaml.IndexOf("</Style>", rowStyleStart, StringComparison.Ordinal);
        Assert.True(rowStyleStart >= 0 && rowStyleEnd > rowStyleStart);
        var rowStyle = xaml[rowStyleStart..rowStyleEnd];
        Assert.DoesNotContain("DataTrigger Binding=\"{Binding Status}\"", rowStyle);
        Assert.Contains("FontSize=\"11\"", xaml); // readable top-menu labels
        Assert.Contains("<Setter Property=\"FontSize\" Value=\"13\"/>", xaml); // readable table labels
        Assert.True(xaml.IndexOf("x:Name=\"TabDeliveryToday\"", StringComparison.Ordinal) < xaml.IndexOf("x:Name=\"TabIntakeToday\"", StringComparison.Ordinal));
        Assert.True(xaml.IndexOf("x:Name=\"TabIntakeToday\"", StringComparison.Ordinal) < xaml.IndexOf("x:Name=\"TabTech\"", StringComparison.Ordinal));
        Assert.Contains("TabDeliveryTodayCount.Text", codeBehind);
        Assert.Contains("TabIntakeTodayCount.Text", codeBehind);
        Assert.Contains("IsReceivedToday", codeBehind);
        Assert.Contains("<ItemsPanelTemplate><UniformGrid Columns=\"10\"/></ItemsPanelTemplate>", xaml);
        Assert.Contains("مشتری", xaml);
        Assert.Contains("ورودی و تعمیرات ۴ هفته اخیر", xaml);
        Assert.Contains("وضعیت و بار کاری تکنسین‌ها", xaml);
        Assert.Contains("گزارشات آماری مصرف قطعات و انواعی از تعمیرات", xaml);
        Assert.Contains("آمار انواع تعمیرات (۱۰ مورد پرتکرار)", xaml);
        Assert.Contains("نمودار ستونی عمودی", xaml);
        Assert.Contains("Height=\"{Binding BarHeight}\"", xaml);
        Assert.Contains("Background=\"{Binding BarBrush}\"", xaml);
        Assert.Contains("CustomerPhone", xaml);
        Assert.DoesNotContain("Click=\"CheckApiButton_Click\"", xaml);
        Assert.DoesNotContain("x:Name=\"DestinationView\"", xaml);
        Assert.Contains("انتخاب منو صفحه یا تب جدیدی باز نمی‌کند", codeBehind);
        Assert.DoesNotContain("مشتری نمونه الف", codeBehind);
        Assert.DoesNotContain("مهندس رضایی", xaml);
        Assert.DoesNotContain("مهندس حسینی", xaml);
        Assert.DoesNotContain("مهندس کاظمی", xaml);
        Assert.DoesNotContain("داده‌های ساختگی", xaml);
        Assert.DoesNotContain("۲۹۱ مورد", xaml);
        Assert.DoesNotContain("۴,۲۵۰,۰۰۰", xaml);
        Assert.Contains("سرویس پذیرش هنوز داده‌ای بارگذاری نکرده است", xaml);
        Assert.Contains("دوره مالی: اطلاعات دریافت نشده", xaml);
        Assert.Contains("فروشگاه: اطلاعات دریافت نشده", xaml);
        Assert.Contains("if (!_receptionDataLoaded)", codeBehind);
        Assert.Contains("داده‌ای از سرویس پذیرش دریافت نشده است", codeBehind);
        Assert.Contains("Text=\"—\"", xaml);
        Assert.Contains("داده عملیاتی دریافت نشده", xaml);
        Assert.DoesNotContain("+۱۵٪ نسبت به روز قبل", xaml);
        Assert.DoesNotContain("آبان ۱۴۰۵", xaml);
        Assert.DoesNotContain("نمونه)", xaml);
    }

    [Fact]
    public void Persons_workspace_uses_authenticated_server_API_and_has_no_synthetic_person_store()
    {
        var root = FindSolutionRoot();
        var codeBehind = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "MainWindow.xaml.cs"));
        var workspace = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "PersonsWorkspace.cs"));
        var apiClient = File.ReadAllText(Path.Combine(root, "src", "Host", "Client", "PersonsApiClient.cs"));
        var xaml = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "MainWindow.xaml"));
        var api = File.ReadAllText(Path.Combine(root, "src", "Host", "Api", "Program.cs"));

        Assert.Contains("InitializePersonsWorkspace(session);", codeBehind);
        Assert.Contains("session.Connection.PersonsApiClient", workspace);
        Assert.Contains("PersonsApiClient", workspace);
        Assert.DoesNotContain("PersonsLoginButton_Click", workspace);
        Assert.DoesNotContain("PersonsChangePasswordButton_Click", workspace);
        Assert.Contains("Close();", workspace);
        Assert.Contains("QuickRegisterNaturalAsync", workspace);
        Assert.Contains("QuickRegisterLegalAsync", workspace);
        Assert.Contains("Idempotency-Key", apiClient);
        Assert.Contains("Persons:WriteApiEnabled", api);
        Assert.DoesNotContain("PersonsLoginPanel", xaml);
        Assert.DoesNotContain("PersonsPasswordChangePanel", xaml);
        var loginXaml = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "LoginWindow.xaml"));
        var loginCode = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "LoginWindow.xaml.cs"));
        var appCode = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "App.xaml.cs"));
        Assert.Contains("UsernameBox", loginXaml);
        Assert.Contains("PasswordBox", loginXaml);
        Assert.Contains("GetCurrentProductOwnerAuthorityAsync", loginCode);
        Assert.Contains("ChangeOwnPasswordAsync", loginCode);
        Assert.Contains("new LoginWindow()", appCode);
        Assert.Contains("new MainWindow(session)", appCode);
        Assert.DoesNotContain("new MainWindow()", appCode);
        Assert.Contains("x:Name=\"NaturalGivenNameBox\"", xaml);
        Assert.Contains("x:Name=\"LegalNameBox\"", xaml);
        Assert.Contains("x:Name=\"PersonsCandidatesPanel\"", xaml);
        Assert.Contains("x:Name=\"PersonsRetryPanel\"", xaml);
        Assert.DoesNotContain("PersonPreviewRow", codeBehind);
        Assert.DoesNotContain("DEMO-000", codeBehind);
        Assert.DoesNotContain("_allPreviewPersons", codeBehind);
        Assert.DoesNotContain("SavePreviewPersonButton_Click", codeBehind);
    }

    [Fact]
    public void Login_window_transfers_live_connection_to_session_before_closing()
    {
        var root = FindSolutionRoot();
        var loginCode = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "LoginWindow.xaml.cs"));
        var closingStart = loginCode.IndexOf("protected override async void OnClosing", StringComparison.Ordinal);
        Assert.True(closingStart >= 0, "The Login window must own its pending-session close behavior.");

        var closingMethod = loginCode[closingStart..];
        var transferStart = closingMethod.IndexOf("if (Session is not null)", StringComparison.Ordinal);
        var unauthenticatedCloseStart = closingMethod.IndexOf("e.Cancel = true;", StringComparison.Ordinal);
        Assert.True(transferStart >= 0, "A successful login must transfer the connection to the app-wide session.");
        Assert.True(unauthenticatedCloseStart > transferStart);

        var transferBranch = closingMethod[transferStart..unauthenticatedCloseStart];
        Assert.Contains("_closeCompleted = true;", transferBranch);
        Assert.Contains("base.OnClosing(e);", transferBranch);
        Assert.DoesNotContain("ClearPendingTokenAsync", transferBranch);
        Assert.DoesNotContain("_connection?.Dispose()", transferBranch);

        Assert.Contains("if (_authenticationOperationInProgress)", closingMethod);
        Assert.Contains("_closeRequested = true;", closingMethod);
        Assert.Contains("await CompleteUnauthenticatedCloseAsync();", closingMethod);

        var cleanupStart = loginCode.IndexOf(
            "private async Task CompleteUnauthenticatedCloseAsync()", StringComparison.Ordinal);
        var cleanupEnd = loginCode.IndexOf(
            "private async Task ClearPendingTokenAsync()", cleanupStart, StringComparison.Ordinal);
        Assert.True(cleanupStart >= 0, "Unauthenticated close must use one shared cleanup method.");
        Assert.True(cleanupEnd > cleanupStart);
        var cleanupMethod = loginCode[cleanupStart..cleanupEnd];
        var revoke = cleanupMethod.IndexOf("await ClearPendingTokenAsync();", StringComparison.Ordinal);
        var dispose = cleanupMethod.IndexOf("_connection?.Dispose();", StringComparison.Ordinal);
        Assert.Contains("_closeStarted = true;", cleanupMethod);
        Assert.True(revoke >= 0, "The pending token must be revoked before closing the connection.");
        Assert.True(dispose > revoke, "The shared HTTP connection must be disposed after token revocation.");
    }

    [Fact]
    public void Windows_installer_uses_program_files_and_installs_api_as_a_local_service()
    {
        var root = FindSolutionRoot();
        var buildScript = File.ReadAllText(Path.Combine(root, "scripts", "Build-Windows-Installer.ps1"));
        var iss = File.ReadAllText(Path.Combine(root, "installer", "MDGsm-Setup.iss"));
        var serviceScript = File.ReadAllText(Path.Combine(root, "installer", "Install-MDGsmApiService.ps1"));
        var o46ProfileScript = File.ReadAllText(Path.Combine(root, "installer", "Invoke-MDGsmO46SecurityProfile.ps1"));
        var apiProject = File.ReadAllText(Path.Combine(root, "src", "Host", "Api", "MDGsm.Api.csproj"));
        var apiProgram = File.ReadAllText(Path.Combine(root, "src", "Host", "Api", "Program.cs"));

        Assert.Contains("--runtime win-x64 --self-contained true", buildScript);
        Assert.Contains("dotnet publish $apiProject", buildScript);
        Assert.Contains("ISCC.exe", buildScript);
        Assert.Contains("DefaultDirName={autopf}\\MD-Gsm", iss);
        Assert.Contains("DisableDirPage=yes", iss);
        Assert.Contains("PrivilegesRequired=admin", iss);
        Assert.Contains("ArchitecturesAllowed=x64compatible", iss);
        Assert.Contains("ArchitecturesInstallIn64BitMode=x64compatible", iss);
        Assert.DoesNotContain("#pragma codepage", iss); // Inno Setup 6.3+ reads UTF-8 scripts directly; this is not a valid ISPP pragma.
        Assert.Contains("RunOnceId: \"MDGsmApiServiceCleanup\"", iss);
        Assert.Contains("DestDir: \"{app}\\Api\"", iss);
        Assert.Contains("MDGsm.Desktop.exe", iss);
        Assert.Contains("Install-MDGsmApiService.ps1", iss);
        Assert.Contains("Uninstall-MDGsmApiService.ps1", iss);
        Assert.Contains("Invoke-MDGsmO46SecurityProfile.ps1", iss);
        Assert.Contains("NT AUTHORITY\\LocalService", serviceScript);
        Assert.Contains("sidtype", serviceScript);
        Assert.Contains("--provision-persons-workflow-key", serviceScript);
        Assert.DoesNotContain("Get-Acl", serviceScript);
        Assert.DoesNotContain("Set-SetupLifecycleApiWriterAcl", serviceScript);
        Assert.Contains("An existing MDGsmApi service is missing its immutable Central Setup lifecycle file; refusing to reinitialize the Owner bootstrap.", serviceScript);
        Assert.Contains("if ($PSVersionTable.PSEdition -eq 'Desktop')", serviceScript);
        Assert.Contains("Join-Path $PSHOME 'Modules'", serviceScript);
        Assert.Contains("$env:PSModulePath = $windowsPowerShellModuleRoot", serviceScript);
        Assert.DoesNotContain("Documents\\WindowsPowerShell\\Modules", serviceScript);
        Assert.Contains("Invoke-O46JournalDirectoryPhase $installationIdText", serviceScript);
        Assert.Contains("Invoke-MDGsmO46SecurityProfile.ps1", serviceScript);
        Assert.DoesNotContain("Get-Acl -LiteralPath $networkConfigPath", o46ProfileScript);
        Assert.Contains("icacls.exe", o46ProfileScript);
        Assert.Contains("$networkRoot '/verify'", o46ProfileScript);
        Assert.Contains("The API config temp file is created in that same", o46ProfileScript);
        Assert.Contains("function Set-O46JsonConfigurationAtomically", o46ProfileScript);
        Assert.Contains("FileAttributes]::ReparsePoint", o46ProfileScript);
        Assert.Contains("if ($null -eq $Validator)", o46ProfileScript);
        Assert.Contains("ConvertFrom-Json -InputObject $JsonContent", o46ProfileScript);
        Assert.Contains("[System.IO.File]::Replace($temporaryPath, $destination, $backupPath, $true)", o46ProfileScript);
        Assert.Contains("[System.IO.File]::Replace($backupPath, $destination, $recoveryPath, $true)", o46ProfileScript);
        Assert.Contains("Set-O46JsonConfigurationAtomically -DestinationPath $desktopSettingsPath", o46ProfileScript);
        Assert.Contains("Set-O46JsonConfigurationAtomically -DestinationPath $networkConfigPath", o46ProfileScript);
        Assert.DoesNotContain("[System.IO.File]::Replace($temporarySettingsPath, $desktopSettingsPath, $null", o46ProfileScript);
        Assert.DoesNotContain("[System.IO.File]::Replace($finalConfigTempPath, $networkConfigPath, $null", o46ProfileScript);
        Assert.Contains("--select-o46-security-profile", o46ProfileScript);
        Assert.Contains("Register-ScheduledTask -TaskName $taskName", o46ProfileScript);
        Assert.Contains("New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest", o46ProfileScript);
        Assert.Contains("security-profile.choice.o46", o46ProfileScript);
        Assert.DoesNotContain("Test-Path -LiteralPath $choicePath", o46ProfileScript);
        Assert.DoesNotContain("Test-Path -LiteralPath $profilePath", o46ProfileScript);
        Assert.Contains("The LocalSystem selector still preserves any existing immutable profile", o46ProfileScript);
        Assert.Contains("$candidate = 'SOFTWARE_KSP_ROLLBACKABLE'", o46ProfileScript);
        Assert.DoesNotContain("Get-Tpm", o46ProfileScript);
        Assert.DoesNotContain("Win32_Tpm", o46ProfileScript);
        Assert.Contains("SOFTWARE_KSP_ROLLBACKABLE", o46ProfileScript);
        Assert.Contains("HARDWARE_PCP_TPM", o46ProfileScript);
        Assert.Contains("EnablePipe", o46ProfileScript);
        Assert.Contains("ShowWizard", o46ProfileScript);
        Assert.DoesNotContain("Test-Path -LiteralPath $keyFile", serviceScript);
        Assert.Contains("[ValidateSet('Prepare', 'Database', 'Install', 'Restore')]", serviceScript);
        Assert.Contains("Invoke-DatabasePhase", serviceScript);
        Assert.Contains("PostgreSqlArchivePath", serviceScript);
        Assert.Contains("ProvisioningSqlDirectory", serviceScript);
        Assert.Contains("Database phase did not prove", serviceScript);
        Assert.Contains("RunApiServicePhase('Database')", iss);
        Assert.Contains("postgresql-18.7-2-windows-x64-binaries.zip", iss);
        Assert.Contains("0000-create-database.sql", iss);
        Assert.Contains("0003-grant-connect.sql", iss);
        Assert.Contains("Test-KeyProvisionedMarker", serviceScript);
        Assert.Contains("Set-KeyProvisionedMarker", serviceScript);
        Assert.Contains("Restore-ServiceState", serviceScript);
        Assert.Contains("if ($PSVersionTable.PSEdition -eq 'Desktop')", serviceScript);
        Assert.Contains("Join-Path $PSHOME 'Modules'", serviceScript);
        Assert.Contains("$env:PSModulePath = $windowsPowerShellModuleRoot", serviceScript);
        Assert.DoesNotContain("Documents\\WindowsPowerShell\\Modules", serviceScript);
        Assert.Contains("refusing to remove or take over that service", serviceScript);
        Assert.Contains("refusing to reconfigure an unexpected service", serviceScript);
        Assert.Contains("Rollback restored the pre-install Running state and loopback API health", serviceScript);
        var keyProvider = File.ReadAllText(Path.Combine(root, "src", "Modules", "Persons", "Infrastructure", "WindowsDpapiTemporaryWorkflowEncryptionKeyProvider.cs"));
        Assert.Contains("ValidateKeyStorageForCurrentService", keyProvider);
        Assert.Contains("ValidateProtectedKeyStorage", keyProvider);
        Assert.Contains("GetOwner(typeof(SecurityIdentifier))", keyProvider);
        Assert.Contains("SetOwner(ownerSid)", keyProvider);
        Assert.Contains("SeRestorePrivilege", keyProvider);
        Assert.Contains("WellKnownSidType.LocalServiceSid", keyProvider);
        Assert.Contains("identity.Groups.Contains(serviceSid)", keyProvider);
        Assert.Contains("GetAccessRules(", keyProvider);
        Assert.Contains("ProvisionNewKeyForService", apiProgram);
        var keyStartupValidator = File.ReadAllText(Path.Combine(root, "src", "Modules", "Persons", "Infrastructure", "TemporaryWorkflowKeyStartupValidator.cs"));
        Assert.Contains("ValidateKeyStorageForCurrentService", keyStartupValidator);
        Assert.Contains("[SupportedOSPlatform(\"windows\")]", keyStartupValidator);
        Assert.Contains("CloseApplications=yes", iss);
        Assert.Contains("function PrepareToInstall", iss);
        Assert.Contains("ServiceStatePath := ExpandConstant('{tmp}", iss);
        Assert.Contains("ServiceSetupScriptPath := ExpandConstant('{tmp}", iss);
        Assert.Contains("Exec(PowerShellPath, Parameters, ExpandConstant('{tmp}')", iss);
        Assert.DoesNotContain("Exec(PowerShellPath, Parameters, ExpandConstant('{app}')", iss);
        Assert.Contains("RunApiServicePhase('Install')", iss);
        Assert.Contains("Phase \"Restore\"", iss);
        Assert.Contains("$env:ProgramFiles", serviceScript);
        Assert.Contains("MD-Gsm-Data\\Keys\\Persons\\MDGsmApi", serviceScript);
        Assert.Contains("ProgramData", serviceScript); // Database and network state remain in ProgramData.
        Assert.Contains("UseWindowsService", apiProgram);
        Assert.Contains("AddEventLog", apiProgram);
        Assert.Contains("settings.SourceName = \"MDGsm.Api\"", apiProgram);
        Assert.Contains("[System.Diagnostics.EventLog]::CreateEventSource($eventSource, 'Application')", serviceScript);
        Assert.Contains("StackTrace={StackTrace}", apiProgram);
        Assert.Contains("Microsoft.Extensions.Hosting.WindowsServices", apiProject);
        Assert.DoesNotContain("Preview-only", iss);
        Assert.False(buildScript.Contains("python.exe", StringComparison.OrdinalIgnoreCase));
        Assert.False(buildScript.Contains("python scripts", StringComparison.OrdinalIgnoreCase));
    }

    [Fact]
    public void Windows_service_installer_repair_and_uninstall_preserve_separate_programfiles_key()
    {
        var root = FindSolutionRoot();
        var installScript = File.ReadAllText(Path.Combine(root, "installer", "Install-MDGsmApiService.ps1"));
        var uninstallScript = File.ReadAllText(Path.Combine(root, "installer", "Uninstall-MDGsmApiService.ps1"));
        var integrationScript = File.ReadAllText(Path.Combine(root, "scripts", "Test-WindowsServiceInstaller.ps1"));
        var provider = File.ReadAllText(Path.Combine(root, "src", "Modules", "Persons", "Infrastructure", "WindowsDpapiTemporaryWorkflowEncryptionKeyProvider.cs"));

        Assert.Contains("FileMode.CreateNew", provider);
        Assert.Contains("--provision-persons-workflow-key", installScript);
        Assert.Contains("ProvisionNewKeyForService", provider);
        Assert.Contains("An existing installation did not attest its protected key during Prepare", installScript);
        Assert.Contains("one-time provisioning skipped", installScript);
        Assert.DoesNotContain("Test-Path -LiteralPath $keyFile", installScript);
        Assert.Contains("The DPAPI blob remains in the separate Program Files MD-Gsm-Data key root and is never read by Setup", installScript);
        Assert.Contains("WellKnownSidType.LocalSystemSid", provider);
        Assert.DoesNotContain("Remove-Item -LiteralPath $keyDirectory", uninstallScript);
        Assert.DoesNotContain("WorkflowEncryption", uninstallScript);
        Assert.Contains("did not reach Stopped state", uninstallScript);
        Assert.Contains("workflow-key.dpapi", integrationScript);
        Assert.Contains("unins000.exe", integrationScript);
        Assert.Contains("Level = @(1, 2, 3)", integrationScript);
        Assert.Contains("Event property data:", integrationScript);
        Assert.Contains("$event.ToXml()", integrationScript);
        Assert.Contains("/api/v1/system/info", integrationScript);
        Assert.Contains("ReadAllBytes($keyFile)", integrationScript);
        Assert.Contains("ReadAllBytes($keyFile)", integrationScript);
        Assert.Contains("post-uninstall-reinstall", integrationScript);
        Assert.Contains("Invoke-SystemUninstaller", integrationScript);
        Assert.DoesNotContain("Get-FileHash -LiteralPath $keyFile", integrationScript);
        Assert.DoesNotContain("Get-Acl -LiteralPath $keyFile", integrationScript);
        Assert.DoesNotContain("Test-Path -LiteralPath $keyFile", integrationScript);
        Assert.DoesNotContain("Test-Path -LiteralPath $keyDirectory", integrationScript);
        Assert.Contains("rollback-restored-running", integrationScript);
        Assert.Contains("rollback-restored-stopped", integrationScript);
        Assert.Contains("one-time provisioning skipped", integrationScript);
        Assert.Contains("Assert-KeyProvisionedMarker", integrationScript);
        Assert.Contains("NT SERVICE", integrationScript);
    }


    [Fact]
    public void O46_wizard_initial_recovery_probe_handles_Windows_pipe_access_denial_without_unhandled_exception()
    {
        var root = FindSolutionRoot();
        var wizard = File.ReadAllText(Path.Combine(root, "src", "Host", "Desktop", "O46OwnerBootstrapWizardWindow.cs"));
        var methodStart = wizard.IndexOf("private async void Wizard_Loaded", StringComparison.Ordinal);
        var methodEnd = wizard.IndexOf("private async void Submit_Click", methodStart, StringComparison.Ordinal);

        Assert.True(methodStart >= 0);
        Assert.True(methodEnd > methodStart);
        var startupProbe = wizard[methodStart..methodEnd];
        Assert.Contains("catch (UnauthorizedAccessException)", startupProbe);
        Assert.Contains("catch (System.Security.SecurityException)", startupProbe);
        Assert.Contains("وضعیت بازیابی مالک", startupProbe);
        Assert.Contains("هیچ تغییری اعمال نشد", startupProbe);
    }

    [Fact]
    public void Central_database_provisioner_delegates_lifecycle_creation_to_the_O46_LocalSystem_owner()
    {
        var root = FindSolutionRoot();
        var provisioner = File.ReadAllText(Path.Combine(root, "installer", "Provision-MDGsmCentralDatabase.ps1"));

        Assert.DoesNotContain("function Write-SetupLifecycleState", provisioner);
        Assert.DoesNotContain("function Initialize-SetupLifecycleState", provisioner);
        Assert.DoesNotContain("Set-RestrictedDirectoryAcl $setupStateDirectory", provisioner);
        Assert.DoesNotContain("[System.IO.File]::Replace($temporaryPath, $setupStatePath", provisioner);
        Assert.Contains("ownerSid.Value -cne 'S-1-5-18'", provisioner);
        Assert.Contains("$requiredSids.Count -ne 3", provisioner);
        Assert.Contains("$ExpectedApiServiceSid", provisioner);
        Assert.Contains("[System.Security.AccessControl.FileSystemRights]::FullControl", provisioner);
        var integration = File.ReadAllText(Path.Combine(root, "scripts", "Test-WindowsServiceInstaller.ps1"));
        Assert.Contains("--initialize-central-setup-state", integration);
        Assert.Contains("$scExe create 'MDGsmApi'", integration);
        Assert.Contains("function Invoke-TestO46SystemCli", integration);
        Assert.Contains("New-ScheduledTaskPrincipal -UserId 'SYSTEM'", integration);
        Assert.Contains("Invoke-TestO46SystemCli -ApiPath $publishedApiExe", integration);
        Assert.Contains("temporary MDGsmApi lifecycle fixture service could not be removed", integration);
        Assert.Contains("test lifecycle fixture changed beyond its original empty NotStarted state", integration);
    }

    private static string FindSolutionRoot()
    {
        var directory = new DirectoryInfo(AppContext.BaseDirectory);
        while (directory is not null && !File.Exists(Path.Combine(directory.FullName, "MDGsm.sln")))
            directory = directory.Parent;

        return directory?.FullName ?? throw new DirectoryNotFoundException("Could not locate MDGsm.sln from test output directory.");
    }
}
