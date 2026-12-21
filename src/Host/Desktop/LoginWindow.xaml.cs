using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text.Json;
using System.Windows;
using MDGsm.Client;
using MDGsm.IdentityAccess.Contracts;

namespace MDGsm.Desktop;

public partial class LoginWindow : Window
{
    private DesktopApiConnection? _connection;
    private string? _pendingAccessToken;
    private string? _signedInUsername;
    private DateTimeOffset _pendingExpiresAtUtc;
    private bool _authenticationOperationInProgress;
    private bool _closeRequested;
    private bool _closeStarted;
    private bool _closeCompleted;

    internal AuthenticatedIdentityAccessSession? Session { get; private set; }

    public LoginWindow() : this(null)
    {
    }

    internal LoginWindow(DesktopApiConnection? readyConnection)
    {
        InitializeComponent();
        if (readyConnection is not null)
        {
            _connection = readyConnection;
            return;
        }

        try
        {
            _connection = DesktopApiConnection.CreateFromApplicationSettings();
        }
        catch (Exception exception) when (
            exception is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            LoginButton.IsEnabled = false;
            ChangePasswordButton.IsEnabled = false;
            MessageText.Text = exception.Message;
        }
    }

    internal void ReplaceConnection(DesktopApiConnection readyConnection)
    {
        ArgumentNullException.ThrowIfNull(readyConnection);
        if (_authenticationOperationInProgress || Session is not null)
            throw new InvalidOperationException("The Login connection cannot be replaced after authentication has started.");

        var previousConnection = _connection;
        _connection = readyConnection;
        if (!ReferenceEquals(previousConnection, readyConnection))
            previousConnection?.Dispose();

        LoginButton.IsEnabled = true;
        ChangePasswordButton.IsEnabled = true;
        MessageText.Text = string.Empty;
    }

    internal AuthenticatedIdentityAccessSession? TakeSession()
    {
        var session = Session;
        Session = null;
        return session;
    }

    private async void LoginButton_Click(object sender, RoutedEventArgs e)
    {
        if (_authenticationOperationInProgress || _closeRequested)
            return;

        if (_connection is null)
        {
            MessageText.Text = "اتصال API آماده نیست؛ تنظیمات معتبر سرور لازم است.";
            return;
        }

        var username = UsernameBox.Text.Trim();
        var password = PasswordBox.Password;
        if (username.Length == 0 || password.Length == 0)
        {
            MessageText.Text = "نام کاربری و گذرواژه را وارد کنید.";
            return;
        }

        LoginButton.IsEnabled = false;
        _authenticationOperationInProgress = true;
        MessageText.Text = "در حال اعتبارسنجی حساب و نشست...";
        try
        {
            await BeginLoginAsync(username, password);
        }
        catch (ApiClientException exception)
        {
            await ClearPendingTokenAsync();
            MessageText.Text = DescribeApiError(exception);
            PasswordBox.Clear();
            LoginPanel.Visibility = Visibility.Visible;
            PasswordChangePanel.Visibility = Visibility.Collapsed;
        }
        catch (HttpRequestException exception)
        {
            TraceTransportFailure("login", exception);
            await ClearPendingTokenAsync();
            MessageText.Text = "ارتباط امن با API برقرار نشد؛ وضعیت سرور و شبکه را بررسی کنید.";
            PasswordBox.Clear();
            LoginPanel.Visibility = Visibility.Visible;
            PasswordChangePanel.Visibility = Visibility.Collapsed;
        }
        catch (TaskCanceledException)
        {
            await ClearPendingTokenAsync();
            MessageText.Text = "مهلت ارتباط با API تمام شد؛ ورود انجام نشد.";
            PasswordBox.Clear();
            LoginPanel.Visibility = Visibility.Visible;
            PasswordChangePanel.Visibility = Visibility.Collapsed;
        }
        catch (InvalidDataException)
        {
            await ClearPendingTokenAsync();
            MessageText.Text = "پاسخ هویت یا وضعیت دسترسی از سرور معتبر نبود؛ داشبورد باز نمی‌شود.";
            PasswordBox.Clear();
            LoginPanel.Visibility = Visibility.Visible;
            PasswordChangePanel.Visibility = Visibility.Collapsed;
        }
        finally
        {
            _authenticationOperationInProgress = false;
            if (_closeRequested)
                await CompleteUnauthenticatedCloseAsync();
            else
                LoginButton.IsEnabled = true;
        }
    }

    private async Task BeginLoginAsync(string username, string password)
    {
        MessageText.Text = "در حال اعتبارسنجی گذرواژه و ایجاد نشست امن...";
        var login = await _connection!.IdentityAccessClient.LoginAsync(
            username, password, _connection.ClientInstanceId);
        _pendingAccessToken = login.AccessToken;
        _pendingExpiresAtUtc = login.ExpiresAtUtc;
        _signedInUsername = username;

        // If the user requested close while Login was in flight, leave the new
        // token pending so the single close path can revoke it before disposal.
        if (_closeRequested)
            return;

        if (login.MustChangePassword)
        {
            LoginPanel.Visibility = Visibility.Collapsed;
            PasswordChangePanel.Visibility = Visibility.Visible;
            CurrentPasswordBox.Password = password;
            NewPasswordBox.Clear();
            ConfirmPasswordBox.Clear();
            MessageText.Text = "تغییر گذرواژه برای ادامه اجباری است.";
            return;
        }

        await CompleteAuthenticatedLoginAsync();
    }

    private async void ChangePasswordButton_Click(object sender, RoutedEventArgs e)
    {
        if (_authenticationOperationInProgress || _closeRequested)
            return;

        if (_connection is null || string.IsNullOrWhiteSpace(_pendingAccessToken))
        {
            MessageText.Text = "نشست تغییر گذرواژه معتبر نیست؛ دوباره وارد شوید.";
            return;
        }

        var currentPassword = CurrentPasswordBox.Password;
        var newPassword = NewPasswordBox.Password;
        var confirmation = ConfirmPasswordBox.Password;
        if (newPassword.Length is < 12 or > 128 ||
            !string.Equals(newPassword, confirmation, StringComparison.Ordinal) ||
            string.Equals(currentPassword, newPassword, StringComparison.Ordinal))
        {
            MessageText.Text = "گذرواژه جدید باید ۱۲ تا ۱۲۸ نویسه باشد، با تکرار آن یکسان و با گذرواژه فعلی متفاوت باشد.";
            return;
        }

        ChangePasswordButton.IsEnabled = false;
        _authenticationOperationInProgress = true;
        MessageText.Text = "در حال تغییر گذرواژه و ورود مجدد...";
        var passwordChanged = false;
        try
        {
            await _connection.IdentityAccessClient.ChangeOwnPasswordAsync(
                _pendingAccessToken, currentPassword, newPassword);
            passwordChanged = true;
            _pendingAccessToken = null;

            // Password change may already have committed; do not start a second
            // Login when the user has asked to close the window.
            if (_closeRequested)
                return;

            var login = await _connection.IdentityAccessClient.LoginAsync(
                _signedInUsername!, newPassword, _connection.ClientInstanceId);
            _pendingAccessToken = login.AccessToken;
            _pendingExpiresAtUtc = login.ExpiresAtUtc;
            if (_closeRequested)
                return;
            if (login.MustChangePassword)
                throw new InvalidDataException("IdentityAccess still requires a password change.");

            await CompleteAuthenticatedLoginAsync();
        }
        catch (ApiClientException exception)
        {
            await ClearPendingTokenAsync();
            LoginPanel.Visibility = Visibility.Visible;
            PasswordChangePanel.Visibility = Visibility.Collapsed;
            PasswordBox.Clear();
            MessageText.Text = passwordChanged
                ? "گذرواژه تغییر کرده است، اما ورود مجدد کامل نشد. با گذرواژه جدید دوباره وارد شوید."
                : DescribeApiError(exception);
        }
        catch (HttpRequestException exception)
        {
            TraceTransportFailure("password-change", exception);
            await ClearPendingTokenAsync();
            LoginPanel.Visibility = Visibility.Visible;
            PasswordChangePanel.Visibility = Visibility.Collapsed;
            PasswordBox.Clear();
            MessageText.Text = passwordChanged
                ? "گذرواژه تغییر کرده است، اما ارتباط برای ورود مجدد قطع شد. دوباره با گذرواژه جدید وارد شوید."
                : "ارتباط با API قطع شد؛ نتیجه تغییر گذرواژه قابل تأیید نیست.";
        }
        catch (TaskCanceledException)
        {
            await ClearPendingTokenAsync();
            LoginPanel.Visibility = Visibility.Visible;
            PasswordChangePanel.Visibility = Visibility.Collapsed;
            PasswordBox.Clear();
            MessageText.Text = passwordChanged
                ? "گذرواژه تغییر کرده است، اما ورود مجدد کامل نشد؛ با گذرواژه جدید دوباره وارد شوید."
                : "مهلت ارتباط با API تمام شد؛ وضعیت تغییر گذرواژه قابل تأیید نیست.";
        }
        catch (InvalidDataException)
        {
            await ClearPendingTokenAsync();
            LoginPanel.Visibility = Visibility.Visible;
            PasswordChangePanel.Visibility = Visibility.Collapsed;
            PasswordBox.Clear();
            MessageText.Text = passwordChanged
                ? "گذرواژه تغییر کرده است، اما وضعیت نشست جدید معتبر نبود. با گذرواژه جدید دوباره وارد شوید."
                : "پاسخ هویت از سرور معتبر نبود؛ داشبورد باز نمی‌شود.";
        }
        finally
        {
            _authenticationOperationInProgress = false;
            if (_closeRequested)
                await CompleteUnauthenticatedCloseAsync();
            else
                ChangePasswordButton.IsEnabled = true;
        }
    }

    private async Task CompleteAuthenticatedLoginAsync()
    {
        if (_connection is null || string.IsNullOrWhiteSpace(_pendingAccessToken))
            throw new InvalidDataException("Authenticated token is missing.");

        MessageText.Text = "گذرواژه تأیید شد؛ در حال بررسی اتصال تغییرناپذیر مالک...";
        var authority = await _connection.IdentityAccessClient.GetCurrentProductOwnerAuthorityAsync(
            _pendingAccessToken);
        MessageText.Text = "مالک تأیید شد؛ در حال دریافت مجوزهای مؤثر حساب...";
        var permissionContext = await _connection.IdentityAccessClient.GetCurrentPermissionContextAsync(
            _pendingAccessToken);
        if (_closeRequested)
            return;

        // A Product Owner must have an independently held offline recovery key
        // before any dashboard is opened. This is intentionally outside the
        // six-field First-Run form and never relies on the shared Windows profile.
        if (authority.IsBoundOwner)
        {
            MessageText.Text = "مجوزهای حساب تأیید شد؛ در حال بررسی ثبت کلید بازیابی آفلاین...";
            var recoveryStatus = await _connection.IdentityAccessClient
                .GetOwnerOfflineRecoveryKeyStatusAsync(_pendingAccessToken);
            MessageText.Text = recoveryStatus.Registered
                ? "کلید بازیابی آفلاین ثبت‌شده تأیید شد؛ در حال تکمیل ورود مالک..."
                : "کلید بازیابی آفلاین ثبت نشده است؛ پنجره ثبت و تأیید کلید باز می‌شود.";
            if (!recoveryStatus.Registered)
            {
                var recoverySetup = new OwnerRecoveryKeySetupWindow(
                    _connection.IdentityAccessClient,
                    _pendingAccessToken)
                {
                    Owner = this
                };

                if (recoverySetup.ShowDialog() != true)
                {
                    await ClearPendingTokenAsync();
                    LoginPanel.Visibility = Visibility.Visible;
                    PasswordChangePanel.Visibility = Visibility.Collapsed;
                    PasswordBox.Clear();
                    MessageText.Text = "برای ادامه ورود مالک، ذخیره و ثبت کلید بازیابی آفلاین الزامی است.";
                    return;
                }
            }
        }

        if (_closeRequested)
            return;

        Session = new AuthenticatedIdentityAccessSession(
            _connection,
            _pendingAccessToken,
            _signedInUsername!,
            _pendingExpiresAtUtc,
            authority,
            permissionContext);

        _pendingAccessToken = null;
        DialogResult = true;
    }

    private void ForgotPasswordButton_Click(object sender, RoutedEventArgs e)
    {
        if (_authenticationOperationInProgress || _closeRequested)
            return;

        if (_connection is null)
        {
            MessageText.Text = "اتصال به سرویس MD-Gsm آماده نیست.";
            return;
        }

        var recoveryWindow = new OwnerOfflinePasswordRecoveryWindow(_connection.IdentityAccessClient)
        {
            Owner = this
        };

        if (recoveryWindow.ShowDialog() == true)
        {
            PasswordBox.Clear();
            PasswordChangePanel.Visibility = Visibility.Collapsed;
            LoginPanel.Visibility = Visibility.Visible;
            MessageText.Text = "رمز مالک تغییر کرد. اکنون با گذرواژه جدید وارد شوید.";
            PasswordBox.Focus();
        }
    }

    private async Task CompleteUnauthenticatedCloseAsync()
    {
        if (_closeStarted || Session is not null)
            return;

        _closeStarted = true;
        try
        {
            await ClearPendingTokenAsync();
        }
        finally
        {
            _connection?.Dispose();
            _closeCompleted = true;
            Close();
        }
    }

    private async Task ClearPendingTokenAsync()
    {
        var token = _pendingAccessToken;
        _pendingAccessToken = null;
        if (string.IsNullOrWhiteSpace(token) || _connection is null)
            return;

        try
        {
            await _connection.IdentityAccessClient.LogoutAsync(token);
        }
        catch (Exception)
        {
            // A failed revoke cannot preserve a local token; the lease is the server fallback.
        }
    }


    private void TraceTransportFailure(string operation, HttpRequestException exception)
    {
        var endpoint = _connection?.HttpClient.BaseAddress;
        var inner = exception.InnerException;
        SocketException? socketFailure = null;
        for (var depth = 0; inner is not null && depth < 4; depth++, inner = inner.InnerException)
        {
            if (inner is SocketException socket)
            {
                socketFailure = socket;
                break;
            }
        }

        // Deliberately omit the hostname, URL, credentials, bearer token, request
        // body, server response and exception message. The category and socket
        // status are enough to distinguish proxy, TLS, DNS and transport failures.
        Trace.TraceWarning(
            "IdentityAccess {0} transport failed. HttpRequestError={1}; EndpointScheme={2}; EndpointPort={3}; InnerExceptionType={4}; SocketError={5}; InnerHResult={6}.",
            operation,
            exception.HttpRequestError,
            endpoint?.Scheme ?? "unknown",
            endpoint?.Port ?? 0,
            exception.InnerException?.GetType().Name ?? "none",
            socketFailure?.SocketErrorCode.ToString() ?? "none",
            exception.InnerException?.HResult.ToString("X8") ?? "none");
    }

    private static string DescribeApiError(ApiClientException exception)
    {
        if (exception.StatusCode == HttpStatusCode.ServiceUnavailable)
        {
            return exception.ErrorCode switch
            {
                "identity_access_not_configured" =>
                    "تنظیمات پایگاه داده یا کلید امن سرویس هویت کامل نیست؛ راه‌اندازی سرور باید بررسی شود.",
                "identity_session_dependencies_unavailable" =>
                    "وابستگی‌های داخلی احراز نشست در API ثبت نشده‌اند؛ پیکربندی سرویس هویت باید اصلاح شود.",
                "identity_access_principal_unavailable" =>
                    "نشست ورود تأیید شد، اما هویت معتبر درخواست از آن استخراج نشد.",
                "identity_owner_binding_unavailable" =>
                    "نشست معتبر است، اما سرویس نتوانست اتصال تغییرناپذیر مالک را از پایگاه داده تأیید کند.",
                "identity_access_context_mismatch" =>
                    "شناسه حساب یا نشست در پاسخ سرویس هویت با نشست ورود یکسان نیست؛ ورود متوقف شد.",
                _ => "سرویس هویت یا وضعیت مالک از سرور قابل تأیید نیست؛ ورود متوقف شد."
            };
        }

        return exception.StatusCode switch
        {
            HttpStatusCode.Unauthorized => "نام کاربری یا گذرواژه معتبر نیست.",
            HttpStatusCode.Forbidden => "این حساب اجازه ورود به این بخش را ندارد.",
            _ => "ورود توسط سرور تأیید نشد. وضعیت اتصال و حساب را بررسی کنید."
        };
    }

    protected override async void OnClosing(CancelEventArgs e)
    {
        if (_closeCompleted)
        {
            base.OnClosing(e);
            return;
        }

        // A successful login transfers ownership of the live connection to the
        // app-wide session. Let WPF close the modal window normally; do not revoke
        // or dispose the connection that the Dashboard is about to receive.
        if (Session is not null)
        {
            _closeCompleted = true;
            base.OnClosing(e);
            return;
        }

        // Do not tear down the shared connection while Login, access-context
        // lookup or the first-login password change is still in flight.
        if (_authenticationOperationInProgress)
        {
            _closeRequested = true;
            e.Cancel = true;
            return;
        }

        // Re-entrant close requests must not dispose the shared HttpClient while
        // the first request is still awaiting server-side token revocation.
        if (_closeStarted)
        {
            e.Cancel = true;
            return;
        }

        // Cancellation or window-close before authentication must revoke any
        // pending token and dispose the connection before allowing the window to close.
        e.Cancel = true;
        await CompleteUnauthenticatedCloseAsync();
    }
}
