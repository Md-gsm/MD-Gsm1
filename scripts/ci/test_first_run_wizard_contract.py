from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
E2E_SCRIPT_PATH = ROOT / "scripts/ci/Invoke-O46OwnerWizardE2E.ps1"
E2E_SCRIPT = E2E_SCRIPT_PATH.read_text(encoding="utf-8")
WIZARD_PATH = ROOT / "src/Host/Desktop/O46OwnerBootstrapWizardWindow.cs"
WIZARD = WIZARD_PATH.read_text(encoding="utf-8")


class FirstRunWizardContractTests(unittest.TestCase):
    def test_wizard_renders_the_exact_six_customer_inputs_in_one_form(self):
        field_calls = re.findall(r'AddField\(panel,\s*"([^"]+)"', WIZARD)
        self.assertEqual(
            field_calls,
            [
                "نام کاربری مالک",
                "رمز عبور نهایی",
                "ایمیل دریافت پیام‌های بازیابی",
                "نام نمایشی مالک",
                "نام فروشگاه",
                "سال مالی شمسی",
            ],
        )
        self.assertIn('AutomationProperties.SetAutomationId(_shopName, "Setup.ShopName")', WIZARD)
        self.assertIn('AutomationProperties.SetAutomationId(_fiscalYear, "Setup.JalaliFiscalYear")', WIZARD)

    def test_all_six_inputs_share_one_visible_form_and_one_normal_submit(self):
        self.assertEqual(WIZARD.count("new StackPanel"), 1)
        self.assertEqual(WIZARD.count("_submit.Click += Submit_Click;"), 1)
        self.assertEqual(WIZARD.count("Content = new ScrollViewer"), 1)
        self.assertIn("هر شش ورودی راه‌اندازی در همین یک فرم دریافت می‌شوند", WIZARD)
        self.assertNotIn("TabControl", WIZARD)
        self.assertNotIn("NavigationService", WIZARD)

    def test_display_name_and_jalali_year_defaults_are_initialized_once(self):
        self.assertIn('Text = "مدیر"', WIZARD)
        self.assertIn("new PersianCalendar().GetYear(DateTime.Now)", WIZARD)
        self.assertIn("_fiscalYear.Text = ToPersianDigits(localJalaliYear.ToString(CultureInfo.InvariantCulture));", WIZARD)

    def test_jalali_year_accepts_persian_arabic_indic_and_ascii_digits(self):
        self.assertIn("character is >= '۰' and <= '۹'", WIZARD)
        self.assertIn("character is >= '٠' and <= '٩'", WIZARD)
        self.assertIn("character is >= '0' and <= '9'", WIZARD)
        self.assertIn("new PersianCalendar().GetDaysInMonth(year, 12)", WIZARD)

    def test_all_six_fields_are_validated_before_the_owner_pipe_request(self):
        submit = WIZARD[WIZARD.index("private async void Submit_Click"):WIZARD.index("private async void Recover_Click")]
        self.assertIn("string.IsNullOrWhiteSpace(shopName)", submit)
        self.assertIn("TryParseJalaliYear(_fiscalYear.Text, out var fiscalYear)", submit)
        self.assertLess(submit.index("TryParseJalaliYear"), submit.index("_client.PrepareInitialSetupInputsAsync("))
        self.assertLess(submit.index("_client.PrepareInitialSetupInputsAsync("), submit.index("_client.IssueAsync("))
        self.assertIn("_validatedShopName = shopName;", submit)
        self.assertIn("_validatedJalaliFiscalYear = fiscalYear;", submit)
        self.assertIn('prepared.Status != "prepared"', submit)

    def test_persisted_inputs_are_restored_and_invalid_snapshot_fails_closed(self):
        self.assertIn("FirstRunInputSnapshotReader.Read()", WIZARD)
        self.assertIn("savedInputs.IsPresent", WIZARD)
        self.assertIn("savedInputs.IsValid", WIZARD)
        self.assertIn("_inputSnapshotInvalid", WIZARD)
        loaded = WIZARD[WIZARD.index("private async void Wizard_Loaded"):WIZARD.index("private async void Submit_Click")]
        self.assertIn("_submit.IsEnabled = !_inputSnapshotInvalid;", loaded)
        self.assertIn("_recover.IsEnabled = !_inputSnapshotInvalid;", loaded)

    def test_local_pipe_separates_platform_input_staging_from_owner_credentials(self):
        client = (ROOT / "src/Host/Desktop/O46OwnerBootstrapPipeClient.cs").read_text(encoding="utf-8")
        dispatcher = (ROOT / "src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46OwnerBootstrapPipeDispatcher.cs").read_text(encoding="utf-8")
        self.assertIn('operation = "prepare"', client)
        self.assertIn('"prepare" => await DispatchPrepareAsync', dispatcher)
        self.assertIn("var store = _inputSnapshotStore", dispatcher)
        self.assertIn("store.SaveAsync(", dispatcher)
        self.assertIn('"username", "password", "displayName", "email"', dispatcher)

    def test_owner_pipe_receives_only_identityaccess_owned_values(self):
        self.assertRegex(
            WIZARD,
            r"_client\.IssueAsync\(\s*username,\s*password,\s*displayName,\s*email,\s*CancellationToken\.None\)",
        )
        self.assertNotIn("_shopName", WIZARD[WIZARD.index("_client.IssueAsync("):WIZARD.index("if (issue.Status")])

    def test_owner_bound_is_not_reported_as_setup_completed(self):
        self.assertIn("private bool _ownerBound;", WIZARD)
        self.assertIn("Setup کامل نیست.", WIZARD)
        self.assertIn("تا ثبت رسیدهای واقعی Organization و Accounting در پایگاه داده، Setup کامل نیست.", WIZARD)
        self.assertNotIn("private bool _completed;", WIZARD)



    def test_live_windows_owner_e2e_populates_shop_and_jalali_year(self):
        self.assertIn("AutomationId 'Setup.ShopName'", E2E_SCRIPT)
        self.assertIn("AutomationId 'Setup.JalaliFiscalYear'", E2E_SCRIPT)
        self.assertIn("$shopNameValue.SetValue($testShopName)", E2E_SCRIPT)
        self.assertIn("$fiscalYearValue.SetValue($testFiscalYear)", E2E_SCRIPT)
        self.assertIn("$shopNameValue.Current.Value -cne $testShopName", E2E_SCRIPT)
        self.assertIn("$fiscalYearValue.Current.Value -cne $testFiscalYear", E2E_SCRIPT)

if __name__ == "__main__":
    unittest.main()
