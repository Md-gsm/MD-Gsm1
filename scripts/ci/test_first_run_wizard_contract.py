from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
E2E_SCRIPT = (ROOT / "scripts/ci/Invoke-O46OwnerWizardE2E.ps1").read_text(encoding="utf-8")
COMPLETION_E2E = (ROOT / "scripts/ci/Invoke-O46SetupCompletionE2E.ps1").read_text(encoding="utf-8")
WIZARD = (ROOT / "src/Host/Desktop/O46OwnerBootstrapWizardWindow.cs").read_text(encoding="utf-8")
PIPE_CLIENT = (ROOT / "src/Host/Desktop/O46OwnerBootstrapPipeClient.cs").read_text(encoding="utf-8")
DISPATCHER = (ROOT / "src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46OwnerBootstrapPipeDispatcher.cs").read_text(encoding="utf-8")
COORDINATOR = (ROOT / "src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46OwnerBootstrapCoordinator.cs").read_text(encoding="utf-8")


class FirstRunWizardContractTests(unittest.TestCase):
    def test_wizard_renders_exactly_four_customer_inputs_in_one_form(self):
        field_calls = re.findall(r'AddField\(panel,\s*"([^"]+)"', WIZARD)
        self.assertEqual(field_calls, ["نام کاربری مالک", "رمز عبور مالک", "نام فروشگاه", "سال مالی شمسی"])
        self.assertEqual(WIZARD.count("new StackPanel"), 1)
        self.assertEqual(WIZARD.count("_submit.Click += Submit_Click;"), 1)
        self.assertEqual(WIZARD.count("Content = new ScrollViewer"), 1)
        self.assertIn('AutomationProperties.SetAutomationId(_shopName, "Setup.ShopName")', WIZARD)
        self.assertIn('AutomationProperties.SetAutomationId(_fiscalYear, "Setup.JalaliFiscalYear")', WIZARD)
        self.assertNotIn("_displayName", WIZARD)
        self.assertNotIn("_email", WIZARD)
        self.assertNotIn("O46.DisplayName", WIZARD)
        self.assertNotIn("O46.Email", WIZARD)
        self.assertNotIn("TabControl", WIZARD)
        self.assertNotIn("NavigationService", WIZARD)

    def test_identityaccess_owns_display_name_and_installation_scoped_recovery_alias_defaults(self):
        self.assertIn('public const string DisplayName = "مدیر";', COORDINATOR)
        self.assertIn('owner+{installationId:N}@{RecoveryDomain}', COORDINATOR)
        self.assertIn('private const string RecoveryDomain = "recovery.mdgsm.invalid";', COORDINATOR)
        self.assertIn("O46OwnerBootstrapProfileDefaults.CreateRecoveryEmail(_installationId)", COORDINATOR)
        self.assertIn("O46OwnerBootstrapProfileDefaults.DisplayName", COORDINATOR)
        self.assertIn("EmailAddressPolicy.IsSingleMailboxAddress(address)", COORDINATOR)

    def test_jalali_year_defaults_and_accepts_all_supported_digit_sets(self):
        self.assertIn("new PersianCalendar().GetYear(DateTime.Now)", WIZARD)
        self.assertIn("_fiscalYear.Text = ToPersianDigits(localJalaliYear.ToString(CultureInfo.InvariantCulture));", WIZARD)
        self.assertIn("character is >= '۰' and <= '۹'", WIZARD)
        self.assertIn("character is >= '٠' and <= '٩'", WIZARD)
        self.assertIn("character is >= '0' and <= '9'", WIZARD)
        self.assertIn("new PersianCalendar().GetDaysInMonth(year, 12)", WIZARD)

    def test_four_inputs_are_validated_and_staged_before_the_owner_pipe_request(self):
        submit = WIZARD[WIZARD.index("private async void Submit_Click"):WIZARD.index("private async void Recover_Click")]
        self.assertIn("string.IsNullOrWhiteSpace(shopName)", submit)
        self.assertIn("string.IsNullOrWhiteSpace(username)", submit)
        self.assertIn("string.IsNullOrWhiteSpace(password)", submit)
        self.assertIn("TryParseJalaliYear(_fiscalYear.Text, out var fiscalYear)", submit)
        self.assertLess(submit.index("TryParseJalaliYear"), submit.index("_client.PrepareInitialSetupInputsAsync("))
        self.assertLess(submit.index("_client.PrepareInitialSetupInputsAsync("), submit.index("_client.IssueAsync("))
        self.assertIn("_validatedShopName = shopName;", submit)
        self.assertIn("_validatedJalaliFiscalYear = fiscalYear;", submit)
        self.assertIn('prepared.Status != "prepared"', submit)
        self.assertIn("username, password, CancellationToken.None", submit)

    def test_local_owner_pipe_accepts_only_username_and_password(self):
        self.assertIn('operation = "issue"', PIPE_CLIENT)
        self.assertNotIn("displayName", PIPE_CLIENT)
        self.assertNotIn("email", PIPE_CLIENT)
        self.assertIn('"protocolVersion", "operation", "username", "password"', DISPATCHER)
        self.assertNotIn('"displayName", "email"', DISPATCHER)
        self.assertIn("new O46InitialProductOwnerInput(", DISPATCHER)

    def test_persisted_shop_and_fiscal_year_inputs_are_restored_and_fail_closed_when_corrupt(self):
        self.assertIn("FirstRunInputSnapshotReader.Read()", WIZARD)
        self.assertIn("savedInputs.IsPresent", WIZARD)
        self.assertIn("savedInputs.IsValid", WIZARD)
        self.assertIn("_inputSnapshotInvalid", WIZARD)
        loaded = WIZARD[WIZARD.index("private async void Wizard_Loaded"):WIZARD.index("private async void Submit_Click")]
        self.assertIn("_submit.IsEnabled = !_inputSnapshotInvalid;", loaded)
        self.assertIn("_recover.IsEnabled = !_inputSnapshotInvalid;", loaded)

    def test_live_windows_owner_e2e_proves_automatic_profile_defaults_in_postgres(self):
        self.assertIn("AutomationId 'Setup.ShopName'", E2E_SCRIPT)
        self.assertIn("AutomationId 'Setup.JalaliFiscalYear'", E2E_SCRIPT)
        self.assertNotIn("AutomationId 'O46.DisplayName'", E2E_SCRIPT)
        self.assertNotIn("AutomationId 'O46.Email'", E2E_SCRIPT)
        self.assertIn("$expectedDisplayName = 'مدیر'", E2E_SCRIPT)
        self.assertIn("@recovery.mdgsm.invalid", E2E_SCRIPT)
        self.assertIn("AND display_name='$expectedDisplayName'", E2E_SCRIPT)
        self.assertIn("AND email='$expectedRecoveryEmail'", E2E_SCRIPT)

    def test_completed_lifecycle_survives_desktop_crash_and_restarts_directly_to_login(self):
        self.assertIn("Stop-Process -Id $wizard.Id -Force", COMPLETION_E2E)
        self.assertIn("$login = Wait-Window $loginTitle 90 -RejectWizard", COMPLETION_E2E)
        self.assertIn("$completedStateHash -cne $afterCrashStateHash", COMPLETION_E2E)
        self.assertIn("pre-crash window=", COMPLETION_E2E)
        self.assertIn("Assert-LoginAfterRestart", COMPLETION_E2E)

    def test_owner_bound_is_not_reported_as_setup_completed(self):
        self.assertIn("private bool _ownerBound;", WIZARD)
        self.assertIn("Setup کامل نیست.", WIZARD)
        self.assertIn("تا ثبت رسیدهای واقعی Organization و Accounting در پایگاه داده، Setup کامل نیست.", WIZARD)
        self.assertNotIn("private bool _completed;", WIZARD)


if __name__ == "__main__":
    unittest.main()
