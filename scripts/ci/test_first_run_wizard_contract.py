from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
E2E_SCRIPT = (ROOT / "scripts/ci/Invoke-O46OwnerWizardE2E.ps1").read_text(encoding="utf-8")
COMPLETION_E2E = (ROOT / "scripts/ci/Invoke-O46SetupCompletionE2E.ps1").read_text(encoding="utf-8")
RECOVERY_KEY_SETUP = (ROOT / "src/Host/Desktop/OwnerRecoveryKeySetupWindow.xaml").read_text(encoding="utf-8")
RECOVERY_KEY_SETUP_CODE = (ROOT / "src/Host/Desktop/OwnerRecoveryKeySetupWindow.xaml.cs").read_text(encoding="utf-8")
LOGIN_WINDOW = (ROOT / "src/Host/Desktop/LoginWindow.xaml.cs").read_text(encoding="utf-8")
WIZARD = (ROOT / "src/Host/Desktop/O46OwnerBootstrapWizardWindow.cs").read_text(encoding="utf-8")
PIPE_CLIENT = (ROOT / "src/Host/Desktop/O46OwnerBootstrapPipeClient.cs").read_text(encoding="utf-8")
DISPATCHER = (ROOT / "src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46OwnerBootstrapPipeDispatcher.cs").read_text(encoding="utf-8")
DISPATCHER_TESTS = (ROOT / "tests/MDGsm.Domain.Tests/IdentityAccess/O46OwnerBootstrapPipeDispatcherTests.cs").read_text(encoding="utf-8")
COORDINATOR = (ROOT / "src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/Bootstrap/O46OwnerBootstrapCoordinator.cs").read_text(encoding="utf-8")
API_PROGRAM = (ROOT / "src/Host/Api/Program.cs").read_text(encoding="utf-8")
IDENTITY_PORTS = (ROOT / "src/Modules/IdentityAccess/Application/IdentityAccessPorts.cs").read_text(encoding="utf-8")
PERSISTENCE_REGISTRATION = (ROOT / "src/BuildingBlocks/MDGsm.Infrastructure/Persistence/PersistenceRegistration.cs").read_text(encoding="utf-8")
POSTGRES_STORES = (ROOT / "src/BuildingBlocks/MDGsm.Infrastructure/IdentityAccess/PostgresIdentityAccessStores.cs").read_text(encoding="utf-8")
HTTP_E2E = (ROOT / "tests/MDGsm.Domain.Tests/IdentityAccess/IdentityAccessHttpEndToEndTests.cs").read_text(encoding="utf-8")


class FirstRunWizardContractTests(unittest.TestCase):
    def test_wizard_renders_exactly_six_owner_and_setup_inputs_in_one_form(self):
        field_calls = re.findall(r'AddField\(panel,\s*"([^"]+)"', WIZARD)
        self.assertEqual(field_calls, [
            "نام کاربری مالک",
            "رمز عبور نهایی",
            "شماره همراه مالک",
            "نام نمایشی مالک",
            "نام فروشگاه",
            "سال مالی شمسی",
        ])
        self.assertEqual(WIZARD.count("new StackPanel"), 1)
        self.assertEqual(WIZARD.count("_submit.Click += Submit_Click;"), 1)
        self.assertEqual(WIZARD.count("Content = new ScrollViewer"), 1)
        for automation_id in (
            'AutomationProperties.SetAutomationId(_phone, "O46.Phone")',
            'AutomationProperties.SetAutomationId(_displayName, "O46.DisplayName")',
            'AutomationProperties.SetAutomationId(_shopName, "Setup.ShopName")',
            'AutomationProperties.SetAutomationId(_fiscalYear, "Setup.JalaliFiscalYear")',
        ):
            self.assertIn(automation_id, WIZARD)
        self.assertNotIn("TabControl", WIZARD)
        self.assertNotIn("NavigationService", WIZARD)

    def test_application_owner_profile_defaults_are_visible_and_editable(self):
        self.assertIn('Text = "مدیر"', WIZARD)
        phone_field = WIZARD[WIZARD.index("private readonly TextBox _phone"):WIZARD.index("private readonly TextBox _displayName")]
        self.assertIn("Text = string.Empty", phone_field)
        self.assertNotIn("yaranepars@gmail.com", WIZARD)
        self.assertIn("_displayName.IsEnabled = false;", WIZARD)
        self.assertIn("_phone.IsEnabled = false;", WIZARD)
        self.assertNotIn("recovery.mdgsm.invalid", WIZARD)
        self.assertNotIn("recovery.mdgsm.invalid", COORDINATOR)
        self.assertIn("NormalizeOwnerPhone(input.PhoneE164)", COORDINATOR)
        self.assertIn("input.DisplayName", COORDINATOR)

    def test_jalali_year_defaults_and_accepts_all_supported_digit_sets(self):
        self.assertIn("new PersianCalendar().GetYear(DateTime.Now)", WIZARD)
        self.assertIn("_fiscalYear.Text = ToPersianDigits(localJalaliYear.ToString(CultureInfo.InvariantCulture));", WIZARD)
        self.assertIn("character is >= '۰' and <= '۹'", WIZARD)
        self.assertIn("character is >= '٠' and <= '٩'", WIZARD)
        self.assertIn("character is >= '0' and <= '9'", WIZARD)
        self.assertIn("new PersianCalendar().GetDaysInMonth(year, 12)", WIZARD)

    def test_six_inputs_are_validated_and_staged_before_the_owner_pipe_request(self):
        submit = WIZARD[WIZARD.index("private async void Submit_Click"):WIZARD.index("private async void Recover_Click")]
        self.assertIn("string.IsNullOrWhiteSpace(shopName)", submit)
        self.assertIn("string.IsNullOrWhiteSpace(username)", submit)
        self.assertIn("string.IsNullOrWhiteSpace(password)", submit)
        self.assertIn("string.IsNullOrWhiteSpace(displayName)", submit)
        self.assertIn("string.IsNullOrWhiteSpace(phoneNumber)", submit)
        self.assertIn("TryParseJalaliYear(_fiscalYear.Text, out var fiscalYear)", submit)
        self.assertLess(submit.index("TryParseJalaliYear"), submit.index("_client.PrepareInitialSetupInputsAsync("))
        self.assertLess(submit.index("_client.PrepareInitialSetupInputsAsync("), submit.index("_client.IssueAsync("))
        self.assertIn("_validatedShopName = shopName;", submit)
        self.assertIn("_validatedJalaliFiscalYear = fiscalYear;", submit)
        self.assertIn('prepared.Status != "prepared"', submit)
        self.assertIn("username, password, displayName, phoneNumber, CancellationToken.None", submit)

    def test_local_owner_pipe_transmits_the_four_identityaccess_fields(self):
        self.assertIn('operation = "issue"', PIPE_CLIENT)
        self.assertIn("displayName", PIPE_CLIENT)
        self.assertIn("phoneNumber", PIPE_CLIENT)
        self.assertIn('"protocolVersion", "operation", "username", "password", "displayName", "phoneNumber"', DISPATCHER)
        self.assertIn('ReadRequiredString(properties, "displayName", 200)', DISPATCHER)
        self.assertIn('ReadRequiredString(properties, "phoneNumber", IranianMobileNumberPolicy.MaximumInputLength)', DISPATCHER)
        self.assertIn("new O46InitialProductOwnerInput(", DISPATCHER)

    def test_persisted_shop_and_fiscal_year_inputs_are_restored_and_fail_closed_when_corrupt(self):
        self.assertIn("FirstRunInputSnapshotReader.Read()", WIZARD)
        self.assertIn("savedInputs.IsPresent", WIZARD)
        self.assertIn("savedInputs.IsValid", WIZARD)
        self.assertIn("_inputSnapshotInvalid", WIZARD)
        loaded = WIZARD[WIZARD.index("private async void Wizard_Loaded"):WIZARD.index("private async void Submit_Click")]
        self.assertIn("_submit.IsEnabled = !_inputSnapshotInvalid;", loaded)
        self.assertIn("_recover.IsEnabled = !_inputSnapshotInvalid;", loaded)

    def test_live_windows_owner_e2e_proves_prefilled_editable_profile_values_in_postgres(self):
        self.assertIn("AutomationId 'Setup.ShopName'", E2E_SCRIPT)
        self.assertIn("AutomationId 'Setup.JalaliFiscalYear'", E2E_SCRIPT)
        self.assertIn("AutomationId 'O46.DisplayName'", E2E_SCRIPT)
        self.assertIn("AutomationId 'O46.Phone'", E2E_SCRIPT)
        self.assertIn("$expectedDisplayName = 'مدیر'", E2E_SCRIPT)
        self.assertIn("$ownerPhoneInput = '09120000000'", E2E_SCRIPT)
        self.assertIn("$expectedOwnerPhone = '+989120000000'", E2E_SCRIPT)
        self.assertIn("$phoneValue.SetValue($ownerPhoneInput)", E2E_SCRIPT)
        self.assertIn(".Current.IsReadOnly", E2E_SCRIPT)
        self.assertIn("$expectedDisplayNameUtf8Hex = [Convert]::ToHexString", E2E_SCRIPT)
        self.assertIn("encode(convert_to(display_name, 'UTF8'), 'hex')='$expectedDisplayNameUtf8Hex'", E2E_SCRIPT)
        self.assertIn("AND phone_e164='$expectedOwnerPhone' AND email IS NULL", E2E_SCRIPT)

    def test_completed_lifecycle_survives_desktop_crash_and_restarts_directly_to_login(self):
        self.assertIn("Stop-Process -Id $wizard.Id -Force", COMPLETION_E2E)
        self.assertIn("$login = Wait-Window $loginTitle 90 -RejectWizard", COMPLETION_E2E)
        self.assertIn("$completedStateHash -cne $afterCrashStateHash", COMPLETION_E2E)
        self.assertIn("pre-crash window=", COMPLETION_E2E)
        self.assertIn("Assert-LoginAfterRestart", COMPLETION_E2E)

    def test_wizard_delivers_offline_recovery_key_and_normal_login_does_not_require_it(self):
        self.assertIn('AutomationProperties.AutomationId="IdentityAccess.OwnerRecoveryKey.Window"', RECOVERY_KEY_SETUP)
        self.assertIn('AutomationProperties.AutomationId="IdentityAccess.OwnerRecoveryKey.Save"', RECOVERY_KEY_SETUP)
        self.assertIn("new OwnerRecoveryKeySetupWindow(", WIZARD)
        self.assertIn("EnsureOwnerRecoveryKeyEnrolledAsync", WIZARD)
        self.assertIn("GetOwnerOfflineRecoveryKeyStatusAsync", WIZARD)
        self.assertIn("EnrollOwnerOfflineRecoveryKeyAsync", RECOVERY_KEY_SETUP_CODE)
        self.assertIn("LogoutAsync(accessToken)", WIZARD)
        self.assertNotIn("OwnerRecoveryKeySetupWindow", LOGIN_WINDOW)
        self.assertNotIn("GetOwnerOfflineRecoveryKeyStatusAsync", LOGIN_WINDOW)
        self.assertNotIn("EnrollOwnerOfflineRecoveryKeyAsync", LOGIN_WINDOW)
        self.assertIn("IdentityAccess.OwnerRecoveryKey.ConfirmSuffix", RECOVERY_KEY_SETUP)
        self.assertIn(r"^MDG-OWNER-KEY-1\.[A-Za-z0-9_-]{43}$", E2E_SCRIPT)
        self.assertIn("Find-O46TopLevelWindowOptional -ProcessId $wizard.Id", E2E_SCRIPT)
        self.assertIn("FROM identity.owner_offline_recovery_keys", E2E_SCRIPT)
        self.assertIn("octet_length(key_digest)=32", E2E_SCRIPT)
        self.assertIn("Assert-OwnerRecoveryKeyInactiveDuringNormalLogin", COMPLETION_E2E)
        self.assertIn("Revoke-OwnerRecoveryKeyForNormalLoginProof", COMPLETION_E2E)
        self.assertIn("ثبت کلید بازیابی و ادامه راه‌اندازی", COMPLETION_E2E)
        self.assertIn("Read-OwnerLoginProof", COMPLETION_E2E)
        self.assertIn("O46.Username", COMPLETION_E2E)
        self.assertIn("O46.Password", COMPLETION_E2E)
        self.assertIn("Find-TopLevelWindowOptional -ProcessId $wizard.Id", COMPLETION_E2E)
        self.assertIn("resumed OwnerBound Wizard verified the existing recovery-key enrollment", COMPLETION_E2E)
        self.assertNotIn("OwnerRecoveryKeySetupWindow", COMPLETION_E2E)
        self.assertNotIn("recoveryKeySetupSubmitted", COMPLETION_E2E)
        self.assertNotIn("Find-TopLevelWindowOptional -ProcessId $candidate.Id -Title 'MD-Gsm · کلید بازیابی مالک'", COMPLETION_E2E)
        self.assertEqual(COMPLETION_E2E.count("function Wait-ApiReadyForOwnerLogin"), 1)
        self.assertEqual(COMPLETION_E2E.count("function Invoke-OwnerLoginAndAssertDashboard"), 1)


    def test_first_run_inputs_are_partitioned_by_their_owning_modules(self):
        issue_start = PIPE_CLIENT.index("public async Task<O46PipeReply> IssueAsync(")
        prepare_start = PIPE_CLIENT.index("public async Task<O46PipeReply> PrepareInitialSetupInputsAsync(")
        status_start = PIPE_CLIENT.index("public async Task<O46PipeReply> GetRecoveryStatusAsync(")
        issue_client = PIPE_CLIENT[issue_start:prepare_start]
        prepare_client = PIPE_CLIENT[prepare_start:status_start]

        self.assertIn("username,", issue_client)
        self.assertIn("password,", issue_client)
        self.assertIn("displayName,", issue_client)
        self.assertIn("phoneNumber", issue_client)
        self.assertNotIn("shopDisplayName", issue_client)
        self.assertNotIn("jalaliFiscalYear", issue_client)

        self.assertIn("shopDisplayName,", prepare_client)
        self.assertIn("jalaliFiscalYear", prepare_client)
        for identityaccess_field in ("username", "password", "displayName", "phoneNumber"):
            self.assertNotIn(identityaccess_field, prepare_client)

        self.assertIn(
            'RequireExactProperties(properties,\n            "protocolVersion", "operation", "shopDisplayName", "jalaliFiscalYear")',
            DISPATCHER,
        )
        self.assertIn(
            '"protocolVersion", "operation", "username", "password", "displayName", "phoneNumber"',
            DISPATCHER,
        )
        self.assertIn("new O46InitialProductOwnerInput(", DISPATCHER)

        platform_snapshot = (ROOT / "src/Host/Api/O46FileInitialSetupLifecycleStore.cs").read_text(encoding="utf-8")
        snapshot_contract = (ROOT / "src/BuildingBlocks/MDGsm.Application/Setup/InitialSetupInputSnapshot.cs").read_text(encoding="utf-8")
        desktop_reader = (ROOT / "src/Host/Desktop/FirstRunInputSnapshotReader.cs").read_text(encoding="utf-8")
        persisted_input_block = platform_snapshot[
            platform_snapshot.index('root["FirstRunInputs"] = new JsonObject'):
            platform_snapshot.index('var bytes = Encoding.UTF8.GetBytes(root.ToJsonString', platform_snapshot.index('root["FirstRunInputs"] = new JsonObject'))
        ]
        for platform_field in (
            '["ContractVersion"]',
            '["InstallationId"]',
            '["SetupOperationId"]',
            '["ShopDisplayName"]',
            '["JalaliFiscalYear"]',
            '["PayloadFingerprint"]',
            '["CapturedAtUtc"]',
        ):
            self.assertIn(platform_field, persisted_input_block)
        for forbidden_platform_field in (
            '["Username"]',
            '["Password"]',
            '["PasswordHash"]',
            '["DisplayName"]',
            '["PhoneNumber"]',
        ):
            self.assertNotIn(forbidden_platform_field, persisted_input_block)
        self.assertIn("string shopDisplayName,", snapshot_contract)
        self.assertIn("int jalaliFiscalYear,", snapshot_contract)
        self.assertNotIn("string password", snapshot_contract.lower())
        self.assertNotIn("password", desktop_reader.lower())
        self.assertNotIn("username", desktop_reader.lower())

    def test_platform_state_never_contains_raw_owner_credentials_and_uses_only_the_seven_snapshot_fields(self):
        self.assertIn("$preRestartState.FirstRunInputs.PSObject.Properties.Name", E2E_SCRIPT)
        self.assertIn("$preRestartStateText.Contains($testPassword", E2E_SCRIPT)
        self.assertIn("$preRestartStateText.Contains($testUsername", E2E_SCRIPT)
        self.assertIn("$preRestartStateText.Contains($ownerPhoneInput", E2E_SCRIPT)
        self.assertIn("password_hash IS NOT NULL AND length(password_hash) > 0", E2E_SCRIPT)
        self.assertIn("password_hash_version > 0", E2E_SCRIPT)
        self.assertIn("PayloadFingerprint", E2E_SCRIPT)
        self.assertIn("ShopDisplayName", E2E_SCRIPT)
        self.assertIn("JalaliFiscalYear", E2E_SCRIPT)

    def test_default_jalali_year_is_not_overwritten_and_remains_stable_while_the_form_is_open(self):
        self.assertIn("$expectedDefaultFiscalYear", E2E_SCRIPT)
        self.assertIn("$fiscalYearValue.Current.Value -cne $expectedDefaultFiscalYear", E2E_SCRIPT)
        self.assertIn("The untouched default Jalali fiscal year changed while the six-field form remained open.", E2E_SCRIPT)
        self.assertNotIn("$fiscalYearValue.SetValue($testFiscalYear)", E2E_SCRIPT)

    def test_owner_receipt_is_recovered_after_a_real_desktop_process_restart_without_second_claim(self):
        self.assertIn("IdentityAccess.OwnerRecoveryKey.Cancel", RECOVERY_KEY_SETUP)
        self.assertIn("Stop-Process -Id $wizard.Id -Force", E2E_SCRIPT)
        self.assertIn("Start-Process -FilePath $wizardExecutablePath", E2E_SCRIPT)
        self.assertIn("$wizardCim = Get-CimInstance Win32_Process", E2E_SCRIPT)
        self.assertIn("$afterRestartStateHash -cne $preRestartStateHash", E2E_SCRIPT)
        self.assertIn("$afterRestartReceiptJson -cne $preRestartReceiptJson", E2E_SCRIPT)
        self.assertIn("$ownerAfterRestartDatabaseProof -cne '1|1|1|1|1|0|0'", E2E_SCRIPT)
        self.assertIn("ثبت کلید بازیابی و ادامه راه‌اندازی", E2E_SCRIPT)
        self.assertIn("pending OwnerBound/key-enrollment-only form state", E2E_SCRIPT)
        self.assertIn("second Owner bootstrap is prohibited", DISPATCHER)
        self.assertIn('O46OwnerBootstrapSetupGateStatus.OwnerAlreadyBound, "denied"', DISPATCHER_TESTS)
        self.assertIn("Assert.Equal(0, application.IssueCalls);", DISPATCHER_TESTS)

    def test_owner_recovery_has_no_email_routes_handlers_sender_or_email_policy(self):
        combined = API_PROGRAM + IDENTITY_PORTS + PERSISTENCE_REGISTRATION + POSTGRES_STORES
        for retired_symbol in (
            "EmailRecoveryEnabled",
            "IRecoveryEmailSender",
            "GoogleGmailRecoveryEmailSender",
            "RequestPasswordRecoveryHandler",
            "CompletePasswordRecoveryHandler",
            "FindEmailAddressAsync",
            "EmailAddressPolicy",
            "RecoveryEmail:Google",
        ):
            self.assertNotIn(retired_symbol, combined)
        self.assertNotIn('channel=="email"', POSTGRES_STORES)
        self.assertIn('"/api/v1/identity/recovery/sms/request"', API_PROGRAM)
        self.assertIn("identity_sms_recovery_deferred", API_PROGRAM)
        self.assertIn('"/api/v1/identity/recovery/request"', HTTP_E2E)
        self.assertIn('"/api/v1/identity/recovery/complete"', HTTP_E2E)
        self.assertIn("HttpStatusCode.NotFound", HTTP_E2E)
        self.assertIn('AutomationProperties.SetAutomationId(_phone, "O46.Phone")', WIZARD)
        self.assertIn("NormalizeOwnerPhone(input.PhoneE164)", COORDINATOR)

    def test_completed_setup_proves_no_finance_or_inventory_opening_document_rows(self):
        self.assertIn("function Assert-NoOpeningFinanceInventoryDocuments", COMPLETION_E2E)
        self.assertIn("pg_catalog.pg_class", COMPLETION_E2E)
        self.assertIn("namespace.nspname IN ('finance', 'inventory', 'stock')", COMPLETION_E2E)
        self.assertIn("namespace.nspname = 'accounting'", COMPLETION_E2E)
        self.assertIn("relation.relname NOT IN (", COMPLETION_E2E)
        for permitted_setup_reference_table in (
            "fiscal_periods",
            "initial_fiscal_period_receipts",
            "coa_decision_evidence",
            "coa_account_registry",
            "coa_account_definitions",
            "coa_account_definition_sources",
            "coa_account_decision_links",
            "coa_account_definition_history",
            "coa_financial_events",
            "coa_event_account_dispositions",
        ):
            self.assertIn("'" + permitted_setup_reference_table + "'", COMPLETION_E2E)
        self.assertIn("no non-allow-listed Accounting rows", COMPLETION_E2E)
        self.assertIn("journal|voucher|transaction|posting|ledger|opening.?balance|balance", COMPLETION_E2E)
        self.assertIn("stock|inventory|valuation|movement|position|quantity|count|invoice|payment|receipt", COMPLETION_E2E)
        self.assertIn("EXECUTE pg_catalog.format(", COMPLETION_E2E)
        self.assertIn("candidate_rows <> 0", COMPLETION_E2E)
        self.assertIn("Assert-PostgreSqlRows\n    Assert-NoOpeningFinanceInventoryDocuments", COMPLETION_E2E)

    def test_wizard_completion_binds_the_platform_organization_receipt_to_exact_postgres_rows(self):
        for required_proof in (
            "$s.Receipts.OrganizationCreated",
            "$organizationReceipt.ResourceReferences",
            "$accountingReferences.OrganizationId",
            "org_receipt.receipt_id = '$organizationReceiptIdSql'",
            "org_receipt.installation_id = '$installationIdSql'",
            "org_receipt.setup_operation_id = '$setupOperationIdSql'",
            "org_receipt.contract_version = 2",
            "org_receipt.organization_id = '$organizationIdSql'",
            "org_receipt.organization_unit_id = '$organizationUnitIdSql'",
            "org_receipt.branch_id = '$branchIdSql'",
            "org_receipt.warehouse_id = '$warehouseIdSql'",
            "org_receipt.owner_account_id = '$ownerAccountIdSql'",
            "org_receipt.account_branch_assignment_id = '$branchAssignmentIdSql'",
            "org_receipt.account_warehouse_assignment_id = '$warehouseAssignmentIdSql'",
            "encode(org_receipt.payload_fingerprint, 'hex') = '$organizationFingerprintSql'",
            "unit.unit_code = 'SHOP'",
            "branch.branch_code = 'MAIN'",
            "warehouse.warehouse_code = 'DEFAULT'",
            "branch_assignment.correlation_id = '$setupOperationIdSql'",
            "warehouse_assignment.correlation_id = '$setupOperationIdSql'",
            "accounting_receipt.organization_id = '$organizationIdSql'",
            "The Platform Organization/Accounting receipts do not carry the same verified Owner and Organization identities.",
            "history.correlation_id = '$setupOperationIdSql'",
            "history.actor_account_id = '$ownerAccountIdSql'",
            "history.resource_kind = 1",
            "history.operation_code = 'organization.first.run.created'",
            "history.resource_id = '$organizationUnitIdSql'",
            "history.operation_code = 'organization.assignment.warehouse.first.run.created'",
            "event.source_event_id = history.event_id",
            "event.correlation_id = '$setupOperationIdSql'",
            "event.audit_stream_id = '$organizationIdSql'",
            "event.event_type_code = CASE history.operation_code",
            "octet_length(event.intent_digest) = 32",
            "organization.audit_outbox_delivery AS delivery",
            "JOIN organization.audit_outbox_events AS event USING (event_id)",
            "$expected = '1|1|1|1|1|1|1|1|6|6|1|1|1|1|1|1|1|1|1|1|1|1|6|6|6|6'",
        ):
            self.assertIn(required_proof, COMPLETION_E2E)

    def test_wizard_completion_binds_the_accounting_receipt_to_the_exact_postgres_period(self):
        for required_proof in (
            "$accountingReceipt = $s.Receipts.InitialFiscalPeriodCreated",
            "$accountingReferences = $accountingReceipt.ResourceReferences",
            "$accountingReceipt.ModuleReceiptId",
            "$accountingReferences.FiscalPeriodId",
            "$accountingReferences.OrganizationId",
            "$accountingFingerprintSql",
            "receipt.created_at_utc <= clock_timestamp()",
            "accounting_receipt.created_at_utc <= clock_timestamp()",
            "MDGSM.ACCOUNTING.INITIAL_FISCAL_PERIOD",
            "accounting_receipt.setup_operation_id = '$accountingReceiptIdSql'",
            "accounting_receipt.installation_id = '$installationIdSql'",
            "accounting_receipt.organization_id = '$organizationIdSql'",
            "accounting_receipt.period_id = '$accountingFiscalPeriodIdSql'",
            "accounting_receipt.payload_fingerprint_version = 1",
            "encode(accounting_receipt.payload_fingerprint, 'hex') = '$accountingFingerprintSql'",
            "isfinite(accounting_receipt.created_at_utc)",
            "period.period_id = '$accountingFiscalPeriodIdSql'",
            "period.starts_on = DATE '$expectedPeriodStart'",
            "period.ends_on = DATE '$expectedPeriodEnd'",
            "The Platform Accounting receipt identity or canonical payload fingerprint is inconsistent.",
        ):
            self.assertIn(required_proof, COMPLETION_E2E)
        self.assertNotIn("$accountingReceipt.CommittedAtUtc", COMPLETION_E2E)

    def test_owner_bound_and_recovery_key_enrollment_are_not_setup_completion(self):
        self.assertIn("private bool _ownerBound;", WIZARD)
        self.assertIn("private bool _ownerRecoveryKeyEnrolled;", WIZARD)
        self.assertIn("if (!_ownerBound || !_ownerRecoveryKeyEnrolled", WIZARD)
        self.assertIn('StringComparer.Ordinal.Equals(reply.Status, "Completed")', WIZARD)
        self.assertNotIn("private bool _completed;", WIZARD)


if __name__ == "__main__":
    unittest.main()
