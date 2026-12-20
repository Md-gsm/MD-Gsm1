using System.IO;
using System.Net.Http;
using System.Windows;
using System.Windows.Controls;
using MDGsm.Client;
using MDGsm.IdentityAccess.Contracts;

namespace MDGsm.Desktop;

public partial class OwnerAccessManagementWindow : Window
{
    private readonly AuthenticatedIdentityAccessSession _session;

    internal OwnerAccessManagementWindow(AuthenticatedIdentityAccessSession session)
    {
        ArgumentNullException.ThrowIfNull(session);
        if (!session.IsProductOwner || !session.IsUsable)
            throw new UnauthorizedAccessException("Only a live immutable Product Owner session may open account administration.");

        _session = session;
        InitializeComponent();
        Loaded += OwnerAccessManagementWindow_Loaded;
        ScopeComboBox.SelectedValue = "global";
        EffectComboBox.SelectedValue = "allow";
    }

    private async void OwnerAccessManagementWindow_Loaded(object sender, RoutedEventArgs e) =>
        await RefreshAsync();

    private async void RefreshButton_Click(object sender, RoutedEventArgs e) =>
        await RefreshAsync();

    private async Task RefreshAsync()
    {
        if (!EnsureOwnerSession())
            return;

        try
        {
            StatusText.Text = "در حال دریافت حساب‌ها و کاتالوگ دسترسی از سرور...";
            var client = _session.Connection.IdentityAccessClient;
            var token = _session.AccessToken;
            var accountsTask = client.GetOwnerAccountsAsync(token);
            var rolesTask = client.GetOwnerAssignableRolesAsync(token);
            var permissionsTask = client.GetOwnerManageablePermissionsAsync(token);
            await Task.WhenAll(accountsTask, rolesTask, permissionsTask);

            var previousId = (AccountsGrid.SelectedItem as OwnerManagedAccount)?.AccountId;
            var accounts = accountsTask.Result;
            AccountsGrid.ItemsSource = accounts;
            RoleComboBox.ItemsSource = rolesTask.Result;
            NewRoleComboBox.ItemsSource = rolesTask.Result;
            PermissionComboBox.ItemsSource = permissionsTask.Result;

            if (previousId is { } id)
                AccountsGrid.SelectedItem = accounts.FirstOrDefault(account => account.AccountId == id);
            if (AccountsGrid.SelectedItem is null && accounts.Count > 0)
                AccountsGrid.SelectedIndex = 0;

            if (AccountsGrid.SelectedItem is OwnerManagedAccount selected)
                await LoadGrantsAsync(selected);
            else
            {
                SelectedAccountText.Text = "هنوز حساب کارمندی ایجاد نشده است.";
                GrantsGrid.ItemsSource = Array.Empty<OwnerAccountPermissionGrant>();
            }

            StatusText.Text = $"دریافت اطلاعات کامل شد؛ {accounts.Count} حساب کاربری قابل مدیریت.";
        }
        catch (Exception exception) when (IsExpectedTransportOrApiFailure(exception))
        {
            ShowFailure(exception);
        }
    }

    private async void AccountsGrid_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (AccountsGrid.SelectedItem is OwnerManagedAccount selected)
            await LoadGrantsAsync(selected);
    }

    private async Task LoadGrantsAsync(OwnerManagedAccount account)
    {
        if (!EnsureOwnerSession())
            return;
        SelectedAccountText.Text = $"{account.DisplayName} — {account.LoginName} — نقش: {account.RoleKeys}";
        ToggleAccountStatusButton.Content = account.IsEnabled
            ? "غیرفعال‌سازی حساب و لغو نشست‌ها"
            : "فعال‌سازی مجدد حساب";
        ToggleAccountStatusButton.Background = account.IsEnabled
            ? new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(180, 83, 9))
            : new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(15, 118, 110));
        RoleComboBox.SelectedValue = account.RoleKeys.Split(',', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();

        try
        {
            var grants = await _session.Connection.IdentityAccessClient.GetOwnerAccountPermissionGrantsAsync(
                _session.AccessToken, account.AccountId);
            GrantsGrid.ItemsSource = grants;
        }
        catch (Exception exception) when (IsExpectedTransportOrApiFailure(exception))
        {
            GrantsGrid.ItemsSource = Array.Empty<OwnerAccountPermissionGrant>();
            ShowFailure(exception);
        }
    }

    private async void CreateAccountButton_Click(object sender, RoutedEventArgs e)
    {
        if (!EnsureOwnerSession())
            return;
        if (string.IsNullOrWhiteSpace(NewUsernameBox.Text)
            || string.IsNullOrWhiteSpace(NewDisplayNameBox.Text)
            || string.IsNullOrWhiteSpace(NewPasswordBox.Password)
            || NewRoleComboBox.SelectedValue is not string roleKey)
        {
            StatusText.Text = "نام کاربری، نام نمایشی، گذرواژه و نقش اولیه را کامل کنید.";
            return;
        }

        try
        {
            var request = new OwnerCreateAccountRequest(
                NewUsernameBox.Text.Trim(),
                NewPasswordBox.Password,
                NewDisplayNameBox.Text.Trim(),
                roleKey,
                CreateReasonBox.Text.Trim());
            var created = await _session.Connection.IdentityAccessClient.CreateOwnerAccountAsync(
                _session.AccessToken, request);
            NewPasswordBox.Clear();
            NewUsernameBox.Clear();
            NewDisplayNameBox.Clear();
            StatusText.Text = $"حساب جدید ایجاد شد: {created.AccountId:D}؛ تغییر گذرواژه در ورود بعدی اجباری است.";
            await RefreshAsync();
            AccountsGrid.SelectedItem = (AccountsGrid.ItemsSource as IEnumerable<OwnerManagedAccount>)?
                .FirstOrDefault(account => account.AccountId == created.AccountId);
        }
        catch (Exception exception) when (IsExpectedTransportOrApiFailure(exception))
        {
            ShowFailure(exception);
        }
    }

    private async void AssignRoleButton_Click(object sender, RoutedEventArgs e)
    {
        if (!EnsureOwnerSession())
            return;
        if (AccountsGrid.SelectedItem is not OwnerManagedAccount account
            || RoleComboBox.SelectedValue is not string roleKey)
        {
            StatusText.Text = "یک حساب و نقش قابل انتساب را انتخاب کنید.";
            return;
        }

        try
        {
            await _session.Connection.IdentityAccessClient.AssignOwnerAccountRoleAsync(
                _session.AccessToken, account.AccountId, roleKey,
                "تغییر نقش از صفحه مدیریت کاربران");
            StatusText.Text = "نقش حساب به‌صورت اتمیک به‌روزرسانی شد.";
            await RefreshAsync();
        }
        catch (Exception exception) when (IsExpectedTransportOrApiFailure(exception))
        {
            ShowFailure(exception);
        }
    }

    private async void SetGrantButton_Click(object sender, RoutedEventArgs e)
    {
        if (!EnsureOwnerSession())
            return;
        if (AccountsGrid.SelectedItem is not OwnerManagedAccount account
            || PermissionComboBox.SelectedValue is not string permissionKey
            || EffectComboBox.SelectedValue is not string effect
            || ScopeComboBox.SelectedValue is not string scopeKind)
        {
            StatusText.Text = "حساب، مجوز، اثر و دامنه را انتخاب کنید.";
            return;
        }

        Guid? scopeId = null;
        if (scopeKind is "branch" or "warehouse")
        {
            if (!Guid.TryParse(ScopeIdBox.Text.Trim(), out var parsed) || parsed == Guid.Empty)
            {
                StatusText.Text = "برای دامنه شعبه یا انبار باید شناسه UUID منبع وارد شود.";
                return;
            }
            scopeId = parsed;
        }

        try
        {
            var grant = await _session.Connection.IdentityAccessClient.SetOwnerAccountPermissionGrantAsync(
                _session.AccessToken,
                new OwnerSetAccountPermissionGrantRequest(
                    account.AccountId,
                    permissionKey,
                    effect,
                    scopeKind,
                    scopeId,
                    GrantReasonBox.Text.Trim()));
            StatusText.Text = $"مجوز اختصاصی ثبت شد: {grant.GrantId:D}";
            await LoadGrantsAsync(account);
        }
        catch (Exception exception) when (IsExpectedTransportOrApiFailure(exception))
        {
            ShowFailure(exception);
        }
    }

    private async void RevokeGrantButton_Click(object sender, RoutedEventArgs e)
    {
        if (!EnsureOwnerSession())
            return;
        if (AccountsGrid.SelectedItem is not OwnerManagedAccount account
            || GrantsGrid.SelectedItem is not OwnerAccountPermissionGrant grant)
        {
            StatusText.Text = "حساب و مجوز فعال مورد نظر را انتخاب کنید.";
            return;
        }

        try
        {
            await _session.Connection.IdentityAccessClient.RevokeOwnerAccountPermissionGrantAsync(
                _session.AccessToken, account.AccountId, grant.AccountPermissionGrantId,
                "لغو مجوز از صفحه مدیریت کاربران");
            StatusText.Text = "مجوز اختصاصی لغو شد و سابقه آن حفظ شد.";
            await LoadGrantsAsync(account);
        }
        catch (Exception exception) when (IsExpectedTransportOrApiFailure(exception))
        {
            ShowFailure(exception);
        }
    }

    private async void RevokeSessionsButton_Click(object sender, RoutedEventArgs e)
    {
        if (!EnsureOwnerSession())
            return;
        if (AccountsGrid.SelectedItem is not OwnerManagedAccount account)
        {
            StatusText.Text = "ابتدا یک حساب را انتخاب کنید.";
            return;
        }

        var confirmation = MessageBox.Show(
            $"تمام نشست‌های فعال «{account.DisplayName}» لغو شود؟",
            "تأیید لغو نشست‌ها",
            MessageBoxButton.YesNo,
            MessageBoxImage.Warning);
        if (confirmation != MessageBoxResult.Yes)
            return;

        try
        {
            var result = await _session.Connection.IdentityAccessClient.RevokeOwnerAccountSessionsAsync(
                _session.AccessToken, account.AccountId, "لغو نشست به درخواست مالک");
            StatusText.Text = $"{result.RevokedSessionCount} نشست کاربری لغو شد.";
        }
        catch (Exception exception) when (IsExpectedTransportOrApiFailure(exception))
        {
            ShowFailure(exception);
        }
    }

    private async void ToggleAccountStatusButton_Click(object sender, RoutedEventArgs e)
    {
        if (!EnsureOwnerSession())
            return;
        if (AccountsGrid.SelectedItem is not OwnerManagedAccount account)
        {
            StatusText.Text = "ابتدا یک حساب را انتخاب کنید.";
            return;
        }

        var desiredState = !account.IsEnabled;
        var confirmation = MessageBox.Show(
            desiredState
                ? $"حساب «{account.DisplayName}» فعال شود؟ نشست‌های قبلی همچنان لغوشده می‌مانند."
                : $"حساب «{account.DisplayName}» غیرفعال و همه نشست‌های آن فوراً لغو شود؟",
            "تأیید وضعیت حساب",
            MessageBoxButton.YesNo,
            MessageBoxImage.Warning);
        if (confirmation != MessageBoxResult.Yes)
            return;

        try
        {
            await _session.Connection.IdentityAccessClient.SetOwnerAccountEnabledAsync(
                _session.AccessToken, account.AccountId, desiredState,
                desiredState ? "فعال‌سازی حساب توسط مالک" : "غیرفعال‌سازی حساب توسط مالک");
            StatusText.Text = desiredState
                ? "حساب فعال شد؛ ورود بعدی با گذرواژه معتبر انجام می‌شود."
                : "حساب غیرفعال و نشست‌های فعال آن لغو شدند.";
            await RefreshAsync();
        }
        catch (Exception exception) when (IsExpectedTransportOrApiFailure(exception))
        {
            ShowFailure(exception);
        }
    }

    private async void ResetAccountPasswordButton_Click(object sender, RoutedEventArgs e)
    {
        if (!EnsureOwnerSession())
            return;
        if (AccountsGrid.SelectedItem is not OwnerManagedAccount account)
        {
            StatusText.Text = "ابتدا یک حساب را انتخاب کنید.";
            return;
        }
        if (string.IsNullOrWhiteSpace(ResetPasswordBox.Password)
            || ResetPasswordBox.Password.Length is < 12 or > 128)
        {
            StatusText.Text = "گذرواژه موقت باید بین ۱۲ تا ۱۲۸ نویسه باشد.";
            return;
        }

        try
        {
            await _session.Connection.IdentityAccessClient.ResetOwnerManagedAccountPasswordAsync(
                _session.AccessToken, account.AccountId, ResetPasswordBox.Password,
                "بازنشانی گذرواژه کارمند به درخواست مالک");
            ResetPasswordBox.Clear();
            StatusText.Text = "گذرواژه موقت ثبت شد؛ نشست‌ها لغو و تغییر گذرواژه در ورود بعدی اجباری شد.";
            await RefreshAsync();
        }
        catch (Exception exception) when (IsExpectedTransportOrApiFailure(exception))
        {
            ResetPasswordBox.Clear();
            ShowFailure(exception);
        }
    }

    private void ScopeComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ScopeIdLabel is null || ScopeIdBox is null || ScopeComboBox.SelectedValue is not string scope)
            return;
        var needsResourceId = scope is "branch" or "warehouse";
        ScopeIdLabel.Visibility = needsResourceId ? Visibility.Visible : Visibility.Collapsed;
        ScopeIdBox.Visibility = needsResourceId ? Visibility.Visible : Visibility.Collapsed;
    }

    private bool EnsureOwnerSession()
    {
        if (_session.IsUsable && _session.IsProductOwner)
            return true;
        StatusText.Text = "نشست مالک معتبر نیست؛ برای ادامه دوباره وارد برنامه شوید.";
        IsEnabled = false;
        Close();
        return false;
    }

    private void ShowFailure(Exception exception)
    {
        StatusText.Text = exception switch
        {
            ApiClientException api when api.StatusCode == System.Net.HttpStatusCode.Forbidden =>
                "سرور این عملیات را رد کرد؛ نشست مالک یا مجوز لازم معتبر نیست.",
            ApiClientException api when api.StatusCode == System.Net.HttpStatusCode.Conflict =>
                "تغییر با وضعیت فعلی حساب تعارض دارد؛ فهرست را به‌روزرسانی کنید.",
            ApiClientException api when api.StatusCode == System.Net.HttpStatusCode.NotFound =>
                "حساب یا مجوز مورد نظر دیگر وجود ندارد.",
            HttpRequestException or TaskCanceledException =>
                "ارتباط امن با API برقرار نیست؛ تغییر ثبت نشده است.",
            _ => "سرور نتوانست عملیات مدیریت دسترسی را کامل کند؛ وضعیت را دوباره از سرور بخوانید."
        };
    }

    private static bool IsExpectedTransportOrApiFailure(Exception exception) =>
        exception is ApiClientException or HttpRequestException or TaskCanceledException
            or InvalidDataException or IOException;
}
