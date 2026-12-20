#!/usr/bin/env python3
"""Source-level regression tests for the WPF dashboard layout contract.

These tests run only in development/CI; Python is not a runtime dependency of MD-Gsm.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
XAML = (ROOT / "src/Host/Desktop/MainWindow.xaml").read_text(encoding="utf-8")
CS = (ROOT / "src/Host/Desktop/MainWindow.xaml.cs").read_text(encoding="utf-8")


class DashboardUiContractTests(unittest.TestCase):
    def test_dashboard_uses_responsive_ten_percent_insets(self):
        self.assertIn('x:Name="DashboardContentPanel"', XAML)
        self.assertIn('DashboardContentPanel.Margin = new Thickness(horizontalInset, verticalInset, horizontalInset, verticalInset);', CS)
        self.assertIn('var horizontalInset = viewportWidth * 0.10;', CS)
        self.assertIn('var verticalInset = viewportHeight * 0.10;', CS)

    def test_reception_grid_has_no_internal_vertical_scrollbar(self):
        grid_start = XAML.index('<DataGrid x:Name="ReceptionGrid"')
        grid_open_end = XAML.index('>', grid_start)
        grid_open = XAML[grid_start:grid_open_end + 1]
        self.assertIn('VerticalScrollBarVisibility="Disabled"', grid_open)
        self.assertNotIn('MaxHeight="420"', grid_open)
        self.assertIn('HorizontalScrollBarVisibility="Disabled"', grid_open)
        self.assertIn('RowHeight="49"', grid_open)
        self.assertIn('Margin="10,0,10,0"', grid_open)
        self.assertIn('UpdateReceptionGridHeight(result.Count);', CS)
        self.assertIn('ReceptionGrid.Height = columnHeaderHeight + Math.Max(0, visibleRowCount) * receptionRowHeight;', CS)

    def test_marker_is_a_dedicated_visible_rtl_edge_column(self):
        grid_start = XAML.index('<DataGrid x:Name="ReceptionGrid"')
        columns_start = XAML.index('<DataGrid.Columns>', grid_start)
        marker_start = XAML.index('<DataGridTemplateColumn Header="" Width="3.3"', columns_start)
        first_real_column = XAML.index('<DataGridTemplateColumn Header="کد پذیرش"', columns_start)
        self.assertLess(marker_start, first_real_column)
        self.assertIn('Background="{Binding MarkerBrush}"', XAML[marker_start:first_real_column])
        self.assertIn('FlowDirection="RightToLeft"', XAML[grid_start:columns_start])
        self.assertIn('HorizontalScrollBarVisibility="Disabled"', XAML[grid_start:columns_start])

    def test_delivery_color_policy_is_explicit_and_ordered(self):
        self.assertIn('CreateFrozenBrush("#E00000")', CS)  # vivid strong red, urgent
        self.assertIn('CreateFrozenBrush("#8B5CF6")', CS)  # purple, partner
        self.assertIn('CreateFrozenBrush("#10B981")', CS)  # green, tomorrow/after
        self.assertIn('CreateFrozenBrush("#F97316")', CS)  # orange, today
        marker_start = CS.index('public SolidColorBrush MarkerBrush => IsDelivered')
        marker_end = CS.index('public bool IsDelivered', marker_start)
        marker = CS[marker_start:marker_end]
        self.assertLess(marker.index('? DefaultMarkerBrush'), marker.index('? UrgentMarkerBrush'))
        self.assertLess(marker.index('? UrgentMarkerBrush'), marker.index('? PartnerMarkerBrush'))
        self.assertLess(marker.index('? PartnerMarkerBrush'), marker.index('? TodayDeliveryMarkerBrush'))
        self.assertLess(marker.index('? TodayDeliveryMarkerBrush'), marker.index('? LaterDeliveryMarkerBrush'))

    def test_today_tab_remains_the_default_filter(self):
        self.assertIn('private string _activeReceptionFilter = "deliveryToday";', CS)
        self.assertRegex(XAML, r'<Button x:Name="TabDeliveryToday"[^>]*Background="#EFF6FF"')

    def test_ui_font_sizes_are_scaled_beyond_previous_small_baseline(self):
        self.assertIn('FontSize="13.2"', XAML)  # 12 * 1.1, common label baseline
        self.assertIn('FontSize="14.3"', XAML)  # 13 * 1.1, table/text baseline
        self.assertIn('FontSize="12.1"', XAML)  # 11 * 1.1, menu baseline

    def test_product_brand_and_live_date_are_on_right_of_quick_actions(self):
        self.assertIn('x:Name="BrandActionsLayout" FlowDirection="LeftToRight"', XAML)
        self.assertRegex(XAML, r'x:Name="ProductBrandBlock" Grid.Column="2"')
        self.assertIn('x:Name="ProductBrandBlock" Grid.Column="2" Orientation="Horizontal"\n                    HorizontalAlignment="Right" VerticalAlignment="Center" FlowDirection="LeftToRight"', XAML)
        self.assertRegex(XAML, r'x:Name="QuickActionsBlock" Grid.Column="0"')
        self.assertIn('HorizontalAlignment="Left" VerticalAlignment="Center" FlowDirection="RightToLeft"', XAML[XAML.index('x:Name="QuickActionsBlock"'):XAML.index('</StackPanel>', XAML.index('x:Name="QuickActionsBlock"'))])
        self.assertIn('Text="MD-Gsm"', XAML)
        self.assertNotIn("نرم‌افزار جامع مدیریت و حسابداری تعمیرگاه موبایل", XAML)
        self.assertIn('x:Name="LiveDateTimeText"', XAML)
        self.assertIn('نسخه پیش‌نمایش ۰٫۲٫۱۰', XAML)
        for action_id in ('QCK-01', 'QCK-02', 'QCK-03'):
            self.assertIn(f'Tag="{action_id}"', XAML)
        self.assertIn('Title="MD-Gsm"', XAML)
        csproj = (ROOT / "src/Host/Desktop/MDGsm.Desktop.csproj").read_text(encoding="utf-8")
        installer = (ROOT / "installer/MDGsm-Persons-Preview.iss").read_text(encoding="utf-8")
        build_script = (ROOT / "scripts/Build-Windows-Installer.ps1").read_text(encoding="utf-8")
        self.assertIn('<Version>0.2.10</Version>', csproj)
        self.assertIn('#pragma codepage 65001', installer)
        self.assertIn('#define AppName "MD-Gsm"', installer)
        central_installer = (ROOT / "installer/MDGsm-Setup.iss").read_text(encoding="utf-8")
        client_installer = (ROOT / "installer/MDGsm-Client.iss").read_text(encoding="utf-8")
        self.assertIn('#define AppName "MD-Gsm"', central_installer)
        self.assertIn('#define AppName "MD-Gsm"', client_installer)
        for setup_source in (installer, central_installer, client_installer):
            self.assertNotIn("نرم‌افزار جامع مدیریت و حسابداری تعمیرگاه موبایل", setup_source)
            self.assertIn('Name: "{group}\\MD-Gsm"', setup_source)
            self.assertIn('Name: "{autodesktop}\\MD-Gsm"', setup_source)
        self.assertIn('UninstallDisplayName={#AppName}', central_installer)
        self.assertIn('DefaultGroupName={#AppName}', central_installer)
        self.assertIn('DefaultGroupName={#AppName}', client_installer)
        self.assertIn('OutputBaseFilename=MD-Gsm-Persons-Preview-Setup-v0.2.10', installer)
        self.assertIn('MD-Gsm-Setup-v0.3.1.exe', build_script)


    def test_dashboard_background_is_exact_requested_slate(self):
        self.assertIn('Grid Grid.Row="1" Background="#F1F5F9"', XAML)
        self.assertIn('FlowDirection="RightToLeft" Background="#F1F5F9"', XAML)

    def test_table_headers_cells_and_rows_share_alignment_contract(self):
        self.assertIn('x:Key="AlignedDataGridTextStyle"', XAML)
        self.assertIn('<Setter Property="TextAlignment" Value="Right"/>', XAML)
        self.assertIn('<Setter Property="HorizontalContentAlignment" Value="Stretch"/>', XAML)
        self.assertIn('<Setter Property="VerticalContentAlignment" Value="Center"/>', XAML)
        self.assertIn('ElementStyle="{StaticResource AlignedDataGridTextStyle}"', XAML)

    def test_completed_v2_setup_never_reenters_wizard_and_routes_to_login(self):
        startup = (ROOT / "src/Host/Desktop/O46OwnerBootstrapStartup.cs").read_text(encoding="utf-8")
        app = (ROOT / "src/Host/Desktop/App.xaml.cs").read_text(encoding="utf-8")
        wizard = (ROOT / "src/Host/Desktop/O46OwnerBootstrapWizardWindow.cs").read_text(encoding="utf-8")

        self.assertIn("var progress = ReadSetupProgress();", startup)
        self.assertIn("InitialSetupStartupRouter.Classify(", startup)
        self.assertIn("InitialSetupStartupRoute.Login => O46StartupRoute.Login", startup)
        self.assertIn("InitialSetupStartupRoute.Wizard => O46StartupRoute.Wizard", startup)
        self.assertIn("_ => O46StartupRoute.Blocked", startup)
        self.assertIn('TryGetBootstrap(settings.RootElement, out var bootstrap)', startup)
        self.assertIn('string.Equals(installationId, expectedInstallationId, StringComparison.Ordinal)', startup)
        self.assertIn("schemaVersionNumber is not (1 or 2)", startup)
        self.assertIn('IsCommittedReceipt(receipts, "Completed"', startup)
        self.assertIn("schemaVersionNumber == 2 && completedReceipt && CompletedReferencesMatch(receipts)", startup)
        self.assertIn('statusText == "Completed"', startup)
        self.assertIn("startupRoute == O46StartupRoute.Blocked", app)
        self.assertIn("SetupCompleted += async", app)
        self.assertIn("await ContinueSetupAsync();", wizard)
        self.assertIn("ShowLoginFlowAsync(wizard)", app)
        self.assertIn("new LoginWindow()", app)
        self.assertIn("new MainWindow(session)", app)
        self.assertNotIn("new MainWindow()", app)


    def test_completed_setup_allows_only_the_bounded_wizard_to_login_handoff(self):
        e2e = (ROOT / "scripts/ci/Invoke-O46SetupCompletionE2E.ps1").read_text(encoding="utf-8")
        wait_window = e2e[e2e.index("function Wait-Window"):e2e.index("function Find-ControlOptional")]
        self.assertIn("[switch] $AllowWizardTransition", wait_window)
        self.assertIn("if ($RejectWizard -and -not $AllowWizardTransition)", wait_window)
        self.assertIn("The existing WPF Wizard did not hand off to Login within the secure-readiness deadline", wait_window)
        self.assertIn("$login = Wait-Window $loginTitle 90 -AllowWizardTransition", e2e)
        # Ordinary startup/restart is not a transition from an already-open Wizard:
        # it must still reject any first-run Wizard immediately.
        self.assertIn("Wait-Window $loginTitle 90 -RejectWizard", e2e)

    def test_successful_login_handoff_keeps_the_shared_session_alive(self):
        login = (ROOT / "src/Host/Desktop/LoginWindow.xaml.cs").read_text(encoding="utf-8")
        closing_start = login.index("protected override async void OnClosing")
        closing = login[closing_start:]

        session_branch_start = closing.index("if (Session is not null)")
        pending_close_start = closing.index("e.Cancel = true;")
        session_branch = closing[session_branch_start:pending_close_start]
        pending_close = closing[pending_close_start:]

        self.assertLess(session_branch_start, pending_close_start)
        self.assertIn("_closeCompleted = true;", session_branch)
        self.assertIn("base.OnClosing(e);", session_branch)
        self.assertIn("return;", session_branch)
        self.assertNotIn("ClearPendingTokenAsync", session_branch)
        self.assertNotIn("_connection?.Dispose()", session_branch)

        reentrant_guard_start = closing.index("if (_closeStarted)")
        reentrant_guard_end = closing.index("return;", reentrant_guard_start) + len("return;")
        reentrant_guard = closing[reentrant_guard_start:reentrant_guard_end]
        helper_start = login.index("private async Task CompleteUnauthenticatedCloseAsync()")
        helper_end = login.index("private async Task ClearPendingTokenAsync()", helper_start)
        close_helper = login[helper_start:helper_end]
        close_started = close_helper.index("_closeStarted = true;")
        cleanup_start = close_helper.index("await ClearPendingTokenAsync();")
        dispose = close_helper.index("_connection?.Dispose();")
        self.assertIn("e.Cancel = true;", reentrant_guard)
        self.assertIn("return;", reentrant_guard)
        self.assertLess(close_started, cleanup_start)
        self.assertLess(cleanup_start, dispose)
        self.assertIn("await CompleteUnauthenticatedCloseAsync();", pending_close)
        self.assertIn("finally", close_helper)

    def test_login_close_is_deferred_until_inflight_authentication_finishes(self):
        login = (ROOT / "src/Host/Desktop/LoginWindow.xaml.cs").read_text(encoding="utf-8")
        closing_start = login.index("protected override async void OnClosing")
        closing = login[closing_start:]

        self.assertIn("if (_authenticationOperationInProgress)", closing)
        self.assertIn("_closeRequested = true;", closing)
        self.assertIn("await CompleteUnauthenticatedCloseAsync();", closing)
        self.assertIn("if (_closeRequested)", login)
        self.assertIn("_authenticationOperationInProgress = false;", login)
        self.assertIn("await ClearPendingTokenAsync();", login)
        authority_start = login.index("private async Task CompleteAuthenticatedLoginAsync")
        session_start = login.index("Session = new AuthenticatedIdentityAccessSession(", authority_start)
        close_check = login.index("if (_closeRequested)", authority_start)
        self.assertLess(close_check, session_start)
        self.assertIn("if (_closeRequested)\n                return;", login)

    def test_dashboard_refreshes_transport_lease_from_identityaccess(self):
        main = (ROOT / "src/Host/Desktop/MainWindow.xaml.cs").read_text(encoding="utf-8")
        session = (ROOT / "src/Host/Desktop/AuthenticatedIdentityAccessSession.cs").read_text(encoding="utf-8")
        client = (ROOT / "src/Host/Client/IdentityAccessApiClient.cs").read_text(encoding="utf-8")
        middleware = (ROOT / "src/Host/Api/Security/SessionAuthenticationMiddleware.cs").read_text(encoding="utf-8")
        headers = (ROOT / "src/Modules/IdentityAccess/Contracts/IdentityAccessDtos.cs").read_text(encoding="utf-8")

        self.assertIn("_clockTimer.Tick += async", main)
        self.assertIn("await _authenticatedSession.RefreshLeaseAsync()", main)
        self.assertIn("IdentityAccessClient.HeartbeatAsync(token)", session)
        self.assertIn("IdentityAccessHttpHeaders.SessionLeaseExpiresAtUtc", client)
        self.assertIn("IdentityAccessHttpHeaders.SessionLeaseExpiresAtUtc", middleware)
        self.assertIn("X-MDGsm-Session-Lease-Expires-At", headers)
        self.assertNotIn("TimeSpan.FromSeconds(180)", main)
        self.assertNotIn("TimeSpan.FromMinutes(3)", session)

    def test_dashboard_close_revokes_the_app_session_only_once(self):
        main = (ROOT / "src/Host/Desktop/MainWindow.xaml.cs").read_text(encoding="utf-8")
        closing_start = main.index("protected override async void OnClosing")
        closing = main[closing_start:]

        reentrant_guard_start = closing.index("if (_authenticatedSessionCloseStarted)")
        reentrant_guard_end = closing.index("_authenticatedSessionCloseStarted = true;", reentrant_guard_start)
        reentrant_guard = closing[reentrant_guard_start:reentrant_guard_end]
        started = closing.index("_authenticatedSessionCloseStarted = true;")
        revoke = closing.index("await ClosePersonsWorkspaceAsync();")
        completed = closing.index("_personsLogoutCompletedBeforeClose = true;")
        close = closing.index("Close();", completed)

        self.assertIn("e.Cancel = true;", reentrant_guard)
        self.assertIn("return;", reentrant_guard)
        self.assertLess(started, revoke)
        self.assertLess(revoke, completed)
        self.assertLess(completed, close)

    def test_persons_workspace_is_authenticated_and_uses_the_server_api(self):
        workspace = (ROOT / "src/Host/Desktop/PersonsWorkspace.cs").read_text(encoding="utf-8")
        api_client = (ROOT / "src/Host/Client/PersonsApiClient.cs").read_text(encoding="utf-8")

        self.assertNotIn('PersonsLoginPanel', XAML)
        self.assertNotIn('PersonsPasswordChangePanel', XAML)
        self.assertIn('x:Name="PersonsWorkspacePanel"', XAML)
        login_xaml = (ROOT / "src/Host/Desktop/LoginWindow.xaml").read_text(encoding="utf-8")
        login_cs = (ROOT / "src/Host/Desktop/LoginWindow.xaml.cs").read_text(encoding="utf-8")
        app_cs = (ROOT / "src/Host/Desktop/App.xaml.cs").read_text(encoding="utf-8")
        self.assertIn('x:Name="UsernameBox"', login_xaml)
        self.assertIn('x:Name="PasswordBox"', login_xaml)
        self.assertIn("GetCurrentProductOwnerAuthorityAsync", login_cs)
        self.assertIn("ChangeOwnPasswordAsync", login_cs)
        self.assertIn("new LoginWindow()", app_cs)
        self.assertIn("new MainWindow(session)", app_cs)
        self.assertNotIn("new MainWindow()", app_cs)
        self.assertIn('x:Name="NaturalGivenNameBox"', XAML)
        self.assertIn('x:Name="LegalNameBox"', XAML)
        self.assertIn('x:Name="PersonsCandidatesPanel"', XAML)
        self.assertIn('x:Name="PersonsRetryPanel"', XAML)
        self.assertIn('x:Name="ViewPartyDetailsButton"', XAML)
        self.assertIn("GetPartyAsync", workspace)
        self.assertIn("ViewPartyDetailsButton_Click", workspace)
        self.assertIn("GetPartyAsync", api_client)
        self.assertIn('Binding="{Binding PartyIsActive}"', XAML)
        self.assertIn('Binding="{Binding IsMerged}"', XAML)
        self.assertIn('Binding="{Binding HasActiveMobile}"', XAML)
        self.assertIn("ShowPersonsWorkspace();", CS)
        self.assertIn("PersonsApiClient", workspace)
        self.assertIn("InitializePersonsWorkspace(AuthenticatedIdentityAccessSession session)", workspace)
        self.assertNotIn("PersonsLoginButton_Click", workspace)
        self.assertNotIn("PersonsChangePasswordButton_Click", workspace)
        self.assertIn("QuickRegisterNaturalAsync", workspace)
        self.assertIn("QuickRegisterLegalAsync", workspace)
        self.assertIn('Idempotency-Key', api_client)
        self.assertNotIn("PersonsPreviewGrid", XAML)
        self.assertNotIn("PersonPreviewRow", CS)
        self.assertNotIn("DEMO-000", CS)

    def test_persons_detail_edit_lifecycle_and_history_controls_are_wired_safely(self):
        workspace = (ROOT / "src/Host/Desktop/PersonsWorkspace.cs").read_text(encoding="utf-8")
        for control in (
            "PersonsDetailsManagementPanel", "PersonsContactsGrid", "PersonsContactNewValueBox",
            "PersonsContactReasonBox", "UpdateSelectedContactButton", "DeactivateSelectedContactButton",
            "PersonsAddressManagementPanel", "PersonsAddressProvinceBox", "PersonsAddressCityBox",
            "PersonsAddressPostalCodeBox", "PersonsAddressLineBox", "UpdatePartyAddressButton",
            "DeactivatePartyAddressButton", "PersonsHistoryGrid", "LoadPersonsHistoryButton",
            "LoadOlderPersonsHistoryButton",
        ):
            self.assertIn(f'x:Name="{control}"', XAML)

        for handler in (
            "UpdateSelectedContactButton_Click", "DeactivateSelectedContactButton_Click",
            "UpdatePartyAddressButton_Click", "DeactivatePartyAddressButton_Click",
            "LoadPersonsHistoryButton_Click", "LoadOlderPersonsHistoryButton_Click",
        ):
            self.assertIn(handler, XAML)
            self.assertIn(handler, workspace)

        self.assertIn("UpdateContactPointAsync", workspace)
        self.assertIn("SetContactPointActiveAsync", workspace)
        self.assertIn("UpdateAddressAsync", workspace)
        self.assertIn("SetAddressActiveAsync", workspace)
        self.assertIn("GetHistoryAsync", workspace)
        self.assertIn("TryGetChangeReason", workspace)
        self.assertIn("ExpectedRowVersion", (ROOT / "src/Host/Client/PersonsApiClient.cs").read_text(encoding="utf-8"))
        self.assertIn("persons.sensitive.read", workspace)
        self.assertIn("item.Reason", workspace)
        self.assertNotIn("BeforeSnapshot", workspace)
        self.assertNotIn("AfterSnapshot", workspace)
        self.assertIn("MessageBoxButton.YesNo", workspace)
        self.assertIn("RowVersion", XAML)

    def test_delivery_marker_is_ten_percent_thicker_than_three_px_baseline(self):
        self.assertIn('<DataGridTemplateColumn Header="" Width="3.3" MinWidth="3.3" MaxWidth="3.3"', XAML)

    def test_top_navigation_frame_is_taller_and_has_more_vertical_padding(self):
        self.assertIn('<RowDefinition Height="42"/>', XAML)
        style_start = XAML.index('<Style x:Key="TopMenuButtonStyle"')
        style_end = XAML.index('</Style>', style_start)
        style = XAML[style_start:style_end]
        self.assertIn('<Setter Property="Padding" Value="8,6"/>', style)

    def test_header_brand_is_right_quick_actions_are_left_and_marker_is_thicker(self):
        brand = XAML[XAML.index('x:Name="ProductBrandBlock"'):XAML.index('</StackPanel>', XAML.index('x:Name="ProductBrandBlock"'))]
        actions = XAML[XAML.index('x:Name="QuickActionsBlock"'):XAML.index('</StackPanel>', XAML.index('x:Name="QuickActionsBlock"'))]
        self.assertIn('Grid.Column="2"', brand)
        self.assertIn('HorizontalAlignment="Right"', brand)
        self.assertIn('Grid.Column="0"', actions)
        self.assertIn('HorizontalAlignment="Left"', actions)
        self.assertIn('Width="3.3" MinWidth="3.3" MaxWidth="3.3"', XAML)
        self.assertIn('CreateFrozenBrush("#E00000")', CS)

    def test_partner_acceptances_use_purple_code_and_subtle_purple_row(self):
        self.assertIn('<DataGridTemplateColumn Header="مشتری" Width="1.3*">', XAML)
        self.assertIn('<DataTrigger Binding="{Binding CustomerType}" Value="همکار">', XAML)
        self.assertIn('<Setter Property="Foreground" Value="#8B5CF6"/>', XAML)
        self.assertIn('<Setter Property="Background" Value="#FAF7FF"/>', XAML)
        self.assertIn('<Setter Property="BorderBrush" Value="#EDE9FE"/>', XAML)

    def test_reception_count_and_preview_disclaimer_footer_is_removed(self):
        self.assertNotIn('ReceptionRowCountText', XAML)
        self.assertNotIn('این فهرست صرفاً پیش‌نمایش رابط است', XAML)
        self.assertNotIn('نمایش ۵ مورد از ۱۲ دستگاه', XAML)
        self.assertNotIn('ReceptionRowCountText.Text', CS)

    def test_only_top_level_menu_font_is_enlarged_and_logo_stacks_above_brand_name(self):
        style_start = XAML.index('<Style x:Key="TopMenuButtonStyle"')
        style_end = XAML.index('</Style>', style_start)
        self.assertIn('<Setter Property="FontSize" Value="12.5"/>', XAML[style_start:style_end])
        cascade_start = XAML.index('<Style x:Key="CascadeMenuButtonStyle"')
        cascade_end = XAML.index('</Style>', cascade_start)
        self.assertIn('<Setter Property="FontSize" Value="12"/>', XAML[cascade_start:cascade_end])
        brand_start = XAML.index('x:Name="ProductBrandBlock"')
        brand_end = XAML.index('<!-- Main quick actions', brand_start)
        brand = XAML[brand_start:brand_end]
        self.assertIn('Width="48" Height="42"', brand)
        self.assertIn('Text="MD"', brand)
        self.assertIn('Text="MD-Gsm"', brand)
        self.assertLess(brand.index('Text="MD"'), brand.index('Text="MD-Gsm"'))


    def test_dashboard_requires_server_dashboard_permission_and_session_permission_snapshot(self):
        app = (ROOT / "src/Host/Desktop/App.xaml.cs").read_text(encoding="utf-8")
        login = (ROOT / "src/Host/Desktop/LoginWindow.xaml.cs").read_text(encoding="utf-8")
        session = (ROOT / "src/Host/Desktop/AuthenticatedIdentityAccessSession.cs").read_text(encoding="utf-8")
        self.assertIn('if (!session.HasPermission("dashboard.read"))', app)
        self.assertIn("GetCurrentPermissionContextAsync", login)
        self.assertIn("permissionContext.AccountId != accountId", session)
        self.assertIn("permissionContext.SessionId != sessionId", session)
        self.assertIn("PermissionKeys = permissionContext.PermissionKeys.ToFrozenSet", session)

    def test_dashboard_menu_catalog_is_filtered_by_explicit_permission_mapping(self):
        main = (ROOT / "src/Host/Desktop/MainWindow.xaml.cs").read_text(encoding="utf-8")
        mapping = (ROOT / "src/Host/Desktop/MenuPermissionMap.cs").read_text(encoding="utf-8")
        self.assertIn("FilterCatalogByPermissions(catalog, session.PermissionKeys)", main)
        self.assertIn("MenuPermissionMap.IsVisible(item.Id, permissions)", main)
        self.assertIn("return null;", mapping)
        self.assertIn('return "sales.refund.approve";', mapping)
        self.assertIn('return "identity.credentials.reset";', mapping)
        self.assertIn('return "cash.reconcile";', mapping)
        self.assertIn('return "inventory.adjust.approve";', mapping)

    def test_owner_access_management_is_hidden_for_non_owner_and_uses_server_routes(self):
        main = (ROOT / "src/Host/Desktop/MainWindow.xaml.cs").read_text(encoding="utf-8")
        owner_ui = (ROOT / "src/Host/Desktop/OwnerAccessManagementWindow.xaml.cs").read_text(encoding="utf-8")
        api = (ROOT / "src/Host/Api/IdentityAccessOwnerAdministrationEndpoints.cs").read_text(encoding="utf-8")
        self.assertIn("OwnerAccessButton.Visibility = session.IsProductOwner", main)
        self.assertIn("if (!session.IsProductOwner || !session.IsUsable)", owner_ui)
        self.assertIn("CreateOwnerAccountAsync", owner_ui)
        self.assertIn("SetOwnerAccountPermissionGrantAsync", owner_ui)
        self.assertIn("SetOwnerAccountEnabledAsync", owner_ui)
        self.assertIn("ResetOwnerManagedAccountPasswordAsync", owner_ui)
        self.assertIn("identity.owner_create_account", api)
        self.assertIn("identity.owner_set_account_permission_grant", api)
        self.assertIn("identity.owner_set_account_enabled", api)
        self.assertIn("identity.owner_reset_account_password", api)

    def test_permission_context_route_is_session_protected_and_database_backed(self):
        api = (ROOT / "src/Host/Api/Program.cs").read_text(encoding="utf-8")
        middleware = (ROOT / "src/Host/Api/Security/SessionAuthenticationMiddleware.cs").read_text(encoding="utf-8")
        migration = (ROOT / "database/migrations/0033_identityaccess_account_permission_grants.sql").read_text(encoding="utf-8")
        self.assertIn('/api/v1/identity/access-context/permissions', api)
        self.assertIn("identity.list_live_account_permissions", api)
        self.assertIn("StartsWithSegments(AccessContextPath", middleware)
        self.assertIn("CREATE OR REPLACE FUNCTION identity.list_live_account_permissions", migration)
        self.assertIn("organization.bootstrap.assign_initial_owner_resources", migration)

if __name__ == "__main__":
    unittest.main()
