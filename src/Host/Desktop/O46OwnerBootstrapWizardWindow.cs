using System.IO;
using System.Globalization;
using System.Net.Http;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Automation;
using MDGsm.Client;
using MDGsm.Host.Client;
using MDGsm.IdentityAccess.Contracts;

namespace MDGsm.Desktop;

/// <summary>
/// First-run Product Owner wizard. Owner creation uses the authenticated local
/// O-46 Named Pipe. The offline recovery key is generated, displayed and enrolled
/// here before setup can continue; normal Login never prompts for or enrolls it.
/// </summary>
internal sealed class O46OwnerBootstrapWizardWindow : Window
{

    private readonly TextBox _username = new() { MinWidth = 320, Height = 34, Text = "" };
    private readonly PasswordBox _password = new() { MinWidth = 320, Height = 34 };
    private readonly TextBox _phone = new() { MinWidth = 320, Height = 34, Text = string.Empty };
    private readonly TextBox _displayName = new() { MinWidth = 320, Height = 34, Text = "مدیر" };
    private readonly TextBox _shopName = new() { MinWidth = 320, Height = 34 };
    private readonly TextBox _fiscalYear = new() { MinWidth = 320, Height = 34 };
    private readonly TextBlock _protectionStatus = new()
    {
        TextWrapping = TextWrapping.Wrap,
        Foreground = new SolidColorBrush(Color.FromRgb(30, 64, 175))
    };
    private readonly TextBlock _progressStatus = new()
    {
        TextWrapping = TextWrapping.Wrap,
        Foreground = new SolidColorBrush(Color.FromRgb(71, 85, 105))
    };
    private readonly TextBlock _status = new()
    {
        Text = "اطلاعات مالک اولیه را وارد کنید. این عملیات فقط یک‌بار و روی میزبان اصلی انجام می‌شود.",
        TextWrapping = TextWrapping.Wrap,
        Foreground = new SolidColorBrush(Color.FromRgb(71, 85, 105))
    };
    private readonly Button _submit = new() { Content = "ثبت امن مالک اولیه", MinWidth = 160, Height = 40 };
    private readonly Button _recover = new() { Content = "تکمیل بازیابی ثبت مالک", MinWidth = 190, Height = 40 };
    private readonly O46OwnerBootstrapPipeClient _client = new();
    private readonly InitialSetupLocalContinuationPipeClient _continuationClient = new();
    private Guid? _pendingChallengeId;
    private byte[]? _pendingChallenge;
    private bool _ownerBound;
    private bool _ownerRecoveryKeyEnrolled;
    private bool _setupCompletionSignaled;

    public event EventHandler? SetupCompleted;
    private bool _inputSnapshotInvalid;
    private string? _validatedShopName;
    private int? _validatedJalaliFiscalYear;

    public O46OwnerBootstrapWizardWindow()
    {
        if (O46OwnerBootstrapStartup.ClassifyStartup() != O46StartupRoute.Wizard)
            throw new InvalidOperationException(
                "The first-run Wizard can only be created for a valid, incomplete installer-bound setup lifecycle.");

        AutomationProperties.SetAutomationId(_username, "O46.Username");
        AutomationProperties.SetAutomationId(_password, "O46.Password");
        AutomationProperties.SetAutomationId(_phone, "O46.Phone");
        AutomationProperties.SetAutomationId(_displayName, "O46.DisplayName");
        AutomationProperties.SetAutomationId(_shopName, "Setup.ShopName");
        AutomationProperties.SetAutomationId(_fiscalYear, "Setup.JalaliFiscalYear");
        AutomationProperties.SetAutomationId(_submit, "O46.Submit");
        AutomationProperties.SetAutomationId(_recover, "O46.Recover");
        AutomationProperties.SetAutomationId(_status, "O46.Status");

        Title = "راه‌اندازی اولیه سرور — MD-Gsm";
        Width = 620;
        Height = 720;
        MinWidth = 540;
        MinHeight = 620;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FlowDirection = FlowDirection.RightToLeft;
        Background = Brushes.White;
        ResizeMode = ResizeMode.NoResize;

        // Restore the server-owned durable snapshot after a process restart.
        // Only when no snapshot exists do we capture the local Jalali default.
        var savedInputs = FirstRunInputSnapshotReader.Read();
        if (!savedInputs.IsValid)
        {
            _inputSnapshotInvalid = true;
            _status.Text = "اطلاعات پایدار نام فروشگاه و سال مالی قابل اعتبارسنجی نیست؛ هیچ ورودی جدیدی جایگزین آن نمی‌شود. ابتدا وضعیت بازیابی را بررسی کنید.";
            _submit.IsEnabled = false;
        }
        else if (savedInputs.IsPresent)
        {
            _shopName.Text = savedInputs.ShopDisplayName ?? string.Empty;
            if (savedInputs.JalaliFiscalYear is int savedYear)
                _fiscalYear.Text = ToPersianDigits(savedYear.ToString(CultureInfo.InvariantCulture));
            _validatedShopName = savedInputs.ShopDisplayName;
            _validatedJalaliFiscalYear = savedInputs.JalaliFiscalYear;
        }
        else
        {
            var localJalaliYear = new PersianCalendar().GetYear(DateTime.Now);
            _fiscalYear.Text = ToPersianDigits(localJalaliYear.ToString(CultureInfo.InvariantCulture));
        }

        var panel = new StackPanel { Margin = new Thickness(34), VerticalAlignment = VerticalAlignment.Top };
        panel.Children.Add(new TextBlock
        {
            Text = "راه‌اندازی اولیه فروشگاه",
            FontSize = 25,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(Color.FromRgb(15, 23, 42)),
            Margin = new Thickness(0, 0, 0, 12)
        });
        panel.Children.Add(new TextBlock
        {
            Text = "هر شش ورودی راه‌اندازی در همین یک فرم نمایش داده می‌شوند. نام نمایشی مالک با مقدار پیش‌فرض «مدیر» پر شده و شماره همراه مالک وارد می‌شود؛ هر دو قابل ویرایش هستند.",
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 22),
            Foreground = new SolidColorBrush(Color.FromRgb(71, 85, 105))
        });

        _protectionStatus.Text = O46OwnerBootstrapStartup.GetProtectionStatusText();
        _protectionStatus.Margin = new Thickness(0, 0, 0, 12);
        panel.Children.Add(_protectionStatus);
        _progressStatus.Text = O46OwnerBootstrapStartup.GetSetupProgressText();
        _progressStatus.Margin = new Thickness(0, 0, 0, 18);
        panel.Children.Add(_progressStatus);

        AddField(panel, "نام کاربری مالک", _username);
        AddField(panel, "رمز عبور نهایی", _password);
        AddField(panel, "شماره همراه مالک", _phone);
        AddField(panel, "نام نمایشی مالک", _displayName);
        AddField(panel, "نام فروشگاه", _shopName);
        AddField(panel, "سال مالی شمسی", _fiscalYear);

        _status.Margin = new Thickness(0, 16, 0, 18);
        panel.Children.Add(_status);
        _submit.HorizontalAlignment = HorizontalAlignment.Left;
        _submit.Padding = new Thickness(18, 4, 18, 4);
        _submit.Background = new SolidColorBrush(Color.FromRgb(29, 78, 216));
        _submit.Foreground = Brushes.White;
        _submit.BorderThickness = new Thickness(0);
        _submit.Click += Submit_Click;
        panel.Children.Add(_submit);
        _recover.Margin = new Thickness(0, 10, 0, 0);
        _recover.Padding = new Thickness(18, 4, 18, 4);
        _recover.Click += Recover_Click;
        panel.Children.Add(_recover);
        Loaded += Wizard_Loaded;
        Content = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = panel
        };
        if (O46OwnerBootstrapStartup.IsOwnerBound())
            MarkOwnerBindingPendingRecoveryKey(
                "ثبت مالک قبلی با Receipt و Binding تغییرناپذیر تأیید شد. برای تکمیل مرحله ویزارد، نام کاربری و گذرواژه مالک را وارد کنید تا وضعیت کلید بازیابی بررسی شود.");
    }

    private static bool TryParseJalaliYear(string value, out int year)
    {
        year = 0;
        var normalizedValue = value.Trim();
        if (normalizedValue.Length != 4)
            return false;

        Span<char> digits = stackalloc char[4];
        for (var index = 0; index < normalizedValue.Length; index++)
        {
            var character = normalizedValue[index];
            if (character is >= '0' and <= '9')
                digits[index] = character;
            else if (character is >= '۰' and <= '۹')
                digits[index] = (char)('0' + character - '۰');
            else if (character is >= '٠' and <= '٩')
                digits[index] = (char)('0' + character - '٠');
            else
                return false;
        }

        if (!int.TryParse(digits, NumberStyles.None, CultureInfo.InvariantCulture, out year) || year <= 0)
        {
            year = 0;
            return false;
        }

        try
        {
            _ = new PersianCalendar().GetDaysInMonth(year, 12);
            return true;
        }
        catch (ArgumentOutOfRangeException)
        {
            year = 0;
            return false;
        }
    }

    private static string ToPersianDigits(string value)
    {
        var characters = value.ToCharArray();
        for (var index = 0; index < characters.Length; index++)
        {
            if (characters[index] is >= '0' and <= '9')
                characters[index] = (char)('۰' + characters[index] - '0');
        }

        return new string(characters);
    }

    private static void AddField(Panel panel, string label, Control control)
    {
        panel.Children.Add(new TextBlock
        {
            Text = label,
            FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(0, 0, 0, 5),
            Foreground = new SolidColorBrush(Color.FromRgb(30, 41, 59))
        });
        control.Margin = new Thickness(0, 0, 0, 13);
        panel.Children.Add(control);
    }

    private async void Wizard_Loaded(object sender, RoutedEventArgs e)
    {
        if (_ownerBound)
            return;

        _submit.IsEnabled = false;
        _recover.IsEnabled = false;
        try
        {
            var status = await _client.GetRecoveryStatusAsync(CancellationToken.None);
            if (_ownerBound)
                return;

            if (_inputSnapshotInvalid)
            {
                _status.Text = "اطلاعات پایدار نام فروشگاه و سال مالی قابل اعتبارسنجی نیست؛ هیچ ورودی جدیدی جایگزین آن نمی‌شود و مسیر Owner/Recovery تا بررسی وضعیت Platform مسدود است.";
            }
            else
            {
                _status.Text = status.Status switch
                {
                    "recovery-required" =>
                        "عملیات قبلی در مرحلهٔ Claim مالک متوقف شده است. برای ادامهٔ همان ثبت، دکمهٔ «تکمیل بازیابی ثبت مالک» را انتخاب کنید؛ حساب یا مالک جدیدی ساخته نمی‌شود.",
                    "recovery-not-available" =>
                        "عملیات قبلی هنوز به مرحلهٔ Claim مالک نرسیده است و از مسیر بازیابی قابل ادامه نیست. وضعیت حفظ شده و هیچ تغییری اعمال نشده است.",
                    "suspended-after-service-restart" => DescribeFailure(status.Status),
                    "no-recovery-required" => _status.Text,
                    _ => DescribeFailure(status.Status)
                };
            }
        }
        catch (OperationCanceledException)
        {
            _status.Text = "مهلت دریافت وضعیت بازیابی پایان یافت؛ هیچ تغییری اعمال نشده است.";
        }
        catch (UnauthorizedAccessException)
        {
            _status.Text = "این نشست Windows اجازهٔ دسترسی به وضعیت بازیابی مالک را ندارد؛ هیچ تغییری اعمال نشد.";
        }
        catch (System.Security.SecurityException)
        {
            _status.Text = "سیاست امنیتی Windows اجازهٔ بررسی وضعیت راه‌اندازی را نداد؛ هیچ تغییری اعمال نشد.";
        }
        catch (Exception exception) when (exception is IOException or InvalidDataException or PlatformNotSupportedException)
        {
            _status.Text = "وضعیت بازیابی از سرویس محلی دریافت نشد. هیچ بازیابی خودکاری انجام نشده است؛ فقط پس از آماده‌شدن سرویس ادامه دهید.";
        }
        finally
        {
            if (!_ownerBound)
            {
                _submit.IsEnabled = !_inputSnapshotInvalid;
                _recover.IsEnabled = !_inputSnapshotInvalid;
            }
        }
    }

    private async void Submit_Click(object sender, RoutedEventArgs e)
    {
        if (_inputSnapshotInvalid || _submit.IsEnabled == false)
            return;

        if (_ownerBound && !_ownerRecoveryKeyEnrolled)
        {
            _submit.IsEnabled = false;
            try
            {
                var username = _username.Text.Trim();
                var password = _password.Password;
                if (string.IsNullOrWhiteSpace(username) || string.IsNullOrWhiteSpace(password))
                {
                    _status.Text = "برای ثبت یا تأیید کلید بازیابی در همین مرحله ویزارد، نام کاربری و گذرواژه مالک را وارد کنید.";
                    return;
                }

                if (await EnsureOwnerRecoveryKeyEnrolledAsync(username, password))
                {
                    MarkOwnerBound(
                        "کلید بازیابی آفلاین در همین ویزارد تولید، نمایش و به‌صورت امن ثبت شد. آن را خارج از رایانه فروشگاه نگهداری کنید.",
                        "مالک ثبت شد");
                }
            }
            finally
            {
                if (!_ownerRecoveryKeyEnrolled && !_inputSnapshotInvalid)
                    _submit.IsEnabled = true;
            }
            return;
        }

        if (_ownerBound)
        {
            _submit.IsEnabled = false;
            await ContinueSetupAsync();
            return;
        }

        _submit.IsEnabled = false;
        _recover.IsEnabled = false;
        try
        {
            // Retry an exact in-memory Challenge only while the original API
            // Service process is still alive. A ServiceInstanceId change after
            // service restart suspends the operation under the accepted O-46 rule.
            if (_pendingChallenge is not null && _pendingChallengeId is not null)
            {
                await CompletePendingClaimAsync();
                return;
            }

            var username = _username.Text.Trim();
            var password = _password.Password;
            var phoneNumber = _phone.Text.Trim();
            var displayName = _displayName.Text.Trim();
            var shopName = _shopName.Text.Trim();

            if (string.IsNullOrWhiteSpace(shopName) ||
                (!_ownerBound &&
                    (string.IsNullOrWhiteSpace(username) ||
                     string.IsNullOrWhiteSpace(password) ||
                     string.IsNullOrWhiteSpace(phoneNumber) ||
                     string.IsNullOrWhiteSpace(displayName))))
            {
                _status.Text = _ownerBound
                    ? "نام فروشگاه را وارد کنید."
                    : "هر شش ورودی الزامی هستند؛ شماره همراه و نام نمایشی نیز باید مقدار داشته باشند.";
                return;
            }

            if (!TryParseJalaliYear(_fiscalYear.Text, out var fiscalYear))
            {
                _status.Text = "سال مالی شمسی معتبر نیست. یک سال چهاررقمی معتبر وارد کنید.";
                return;
            }

            // Persist the non-secret Organization/Accounting inputs through the
            // authenticated local pipe before any Owner claim can be attempted.
            // O-46 receives username/password plus the IdentityAccess-owned
            // display name and owner mobile number through the authenticated Pipe.
            _status.Text = "در حال ذخیره پایدار نام فروشگاه و سال مالی…";
            var prepared = await _client.PrepareInitialSetupInputsAsync(
                shopName, fiscalYear, CancellationToken.None);
            if (prepared.Status != "prepared" ||
                prepared.SetupOperationId is null || prepared.SetupOperationId == Guid.Empty)
            {
                _status.Text = DescribeFailure(prepared.Status);
                return;
            }

            _validatedShopName = shopName;
            _validatedJalaliFiscalYear = fiscalYear;
            _status.Text = "در حال اتصال به سرویس محلی امن…";
            var issue = await _client.IssueAsync(
                username, password, displayName, phoneNumber, CancellationToken.None);
            if (issue.Status == "claimed")
            {
                if (issue.AccountId is null || issue.AccountId == Guid.Empty ||
                    issue.ReceiptId is null || issue.ReceiptId == Guid.Empty ||
                    issue.Challenge is not null || issue.ChallengeId is not null)
                {
                    _status.Text = "پاسخ بازیابی مالک با شواهد کامل تطبیق داده نشد؛ عملیات متوقف شد.";
                    return;
                }

                MarkOwnerBindingPendingRecoveryKey(
                    "مالک قبلاً ثبت شده است؛ کلید بازیابی در همین مرحله ویزارد بررسی می‌شود.");
                if (await EnsureOwnerRecoveryKeyEnrolledAsync(username, password))
                {
                    MarkOwnerBound(
                        "مالک قبلی تأیید شد و کلید بازیابی آفلاین در همین ویزارد ثبت است. برای ادامه راه‌اندازی اقدام کنید.",
                        "مالک ثبت شد");
                }
                return;
            }

            if (issue.Status != "challenge-issued" ||
                issue.ChallengeId is null || issue.Challenge is null ||
                issue.ExpiresAtUtc is null || issue.ExpiresAtUtc <= DateTime.UtcNow)
            {
                _status.Text = issue.Status == "recovery-required"
                    ? "عملیات قبلی نیازمند اقدام صریح مالک است. برای بررسی و تکمیل همان عملیات، دکمهٔ «تکمیل بازیابی ثبت مالک» را انتخاب کنید."
                    : DescribeFailure(issue.Status);
                return;
            }

            if (issue.Challenge.Length != 32)
            {
                CryptographicOperations.ZeroMemory(issue.Challenge);
                _status.Text = "پاسخ چالش سرویس معتبر نیست؛ عملیات متوقف شد.";
                return;
            }

            // The raw Challenge stays only in this Wizard process's memory.
            // It is never written to the Journal, disk, command line or logs.
            _pendingChallengeId = issue.ChallengeId.Value;
            _pendingChallenge = issue.Challenge;
            _username.IsEnabled = false;
            _password.IsEnabled = false;
            _phone.IsEnabled = false;
            _displayName.IsEnabled = false;
            _shopName.IsEnabled = false;
            _fiscalYear.IsEnabled = false;
            _submit.Content = "تلاش مجدد برای نهایی‌سازی مالکیت";
            _status.Text = "چالش یک‌بارمصرف دریافت شد؛ در حال نهایی‌سازی مالکیت…";
            await CompletePendingClaimAsync();
        }
        catch (OperationCanceledException)
        {
            _status.Text = _pendingChallenge is null
                ? "مهلت ارتباط با سرویس در مرحلهٔ صدور چالش تمام شد. برای ادامه، همان مشخصات مالک را دوباره وارد کنید."
                : "پاسخ Claim دریافت نشد و نتیجه ممکن است نامعلوم باشد. همان چالش فقط در حافظه نگهداری شده است؛ برای تطبیق دقیق، دوباره تلاش کنید.";
        }
        catch (UnauthorizedAccessException)
        {
            _status.Text = "دسترسی این نشست Windows به کانال راه‌اندازی مجاز نیست.";
        }
        catch (Exception exception) when (exception is IOException or InvalidDataException or PlatformNotSupportedException)
        {
            _status.Text = _pendingChallenge is null
                ? "سرویس راه‌اندازی در دسترس نیست یا کانال امن برقرار نشد. هیچ مسیر جایگزینی فعال نخواهد شد."
                : "ارتباط هنگام Claim قطع شد. چالش قبلی حذف یا جایگزین نشده است؛ دکمه را برای ارسال دقیق همان Claim دوباره بزنید.";
        }
        finally
        {
            if (_ownerRecoveryKeyEnrolled)
                _password.Clear();

            if (!_ownerBound)
            {
                _submit.IsEnabled = true;
                _recover.IsEnabled = true;
            }
            else if (!_ownerRecoveryKeyEnrolled && !_inputSnapshotInvalid)
            {
                _submit.IsEnabled = true;
                _recover.IsEnabled = false;
            }
        }
    }

    private async void Recover_Click(object sender, RoutedEventArgs e)
    {
        if (_ownerBound || !_recover.IsEnabled)
            return;

        _recover.IsEnabled = false;
        _submit.IsEnabled = false;
        try
        {
            _status.Text = "در حال بررسی و بازیابی صریح عملیات قبلی در همین نشست Windows…";
            var recovery = await _client.RecoverAsync(CancellationToken.None);

            if (recovery.Status == "claimed")
            {
                if (recovery.AccountId is null || recovery.AccountId == Guid.Empty ||
                    recovery.ReceiptId is null || recovery.ReceiptId == Guid.Empty ||
                    recovery.Challenge is not null || recovery.ChallengeId is not null)
                {
                    _status.Text = "رسید بازیابی مالک با شواهد کامل تطبیق داده نشد؛ عملیات متوقف شد.";
                    return;
                }

                MarkOwnerBindingPendingRecoveryKey(
                    "مالک قبلی با شواهد دقیق PostgreSQL بازیابی شد. برای تولید یا بررسی کلید بازیابی، نام کاربری و گذرواژه مالک را وارد کنید.");
                _password.Clear();
                return;
            }

            if (recovery.Status == "challenge-issued")
            {
                if (recovery.ChallengeId is null || recovery.Challenge is null ||
                    recovery.ExpiresAtUtc is null || recovery.ExpiresAtUtc <= DateTime.UtcNow ||
                    recovery.Challenge.Length != 32)
                {
                    if (recovery.Challenge is not null)
                        CryptographicOperations.ZeroMemory(recovery.Challenge);
                    _status.Text = "پاسخ چالش جایگزین معتبر نیست؛ عملیات متوقف شد.";
                    return;
                }

                ClearPendingChallenge();
                _pendingChallengeId = recovery.ChallengeId.Value;
                _pendingChallenge = recovery.Challenge;
                _username.IsEnabled = false;
                _password.IsEnabled = false;
                _phone.IsEnabled = false;
                _displayName.IsEnabled = false;
                _shopName.IsEnabled = false;
                _fiscalYear.IsEnabled = false;
                _status.Text = "همان عملیات قبلی به چالش جایگزین معتبر رسیده است؛ در حال نهایی‌سازی همان مالک…";
                await CompletePendingClaimAsync();
                return;
            }

            _status.Text = recovery.Status == "no-recovery-required"
                ? "عملیات معلقی برای بازیابی مالک در Journal تشخیص داده نشد. هیچ تغییری اعمال نشد."
                : DescribeFailure(recovery.Status);
        }
        catch (OperationCanceledException)
        {
            _status.Text = "مهلت ارتباط با سرویس تمام شد. نتیجهٔ بازیابی نامشخص است؛ عملیات جدیدی ایجاد نکنید.";
        }
        catch (UnauthorizedAccessException)
        {
            _status.Text = "این نشست Windows مالکِ آغازکنندهٔ همان عملیات نیست؛ بازیابی مجاز نیست.";
        }
        catch (Exception exception) when (exception is IOException or InvalidDataException or PlatformNotSupportedException)
        {
            _status.Text = "بازیابی امن انجام نشد. وضعیت Journal و پایگاه داده باید بررسی شود؛ تلاش برای ثبت مالک جدید مجاز نیست.";
        }
        finally
        {
            _password.Clear();
            if (!_ownerBound)
            {
                _recover.IsEnabled = true;
                _submit.IsEnabled = true;
            }
            else if (!_ownerRecoveryKeyEnrolled && !_inputSnapshotInvalid)
            {
                _submit.IsEnabled = true;
                _recover.IsEnabled = false;
            }
        }
    }

    private async Task CompletePendingClaimAsync()
    {
        var challenge = _pendingChallenge
            ?? throw new InvalidOperationException("No volatile O-46 Challenge is available for exact retry.");
        var challengeId = _pendingChallengeId
            ?? throw new InvalidOperationException("The volatile O-46 ChallengeId is missing.");

        var claim = await _client.ClaimAsync(
            challengeId, challenge, CancellationToken.None);

        if (claim.Status != "claimed" || claim.AccountId is null ||
            claim.AccountId == Guid.Empty || claim.ReceiptId is null || claim.ReceiptId == Guid.Empty)
        {
            // Keep the exact Challenge in memory for an exact retry while this
            // ServiceInstanceId remains active. A service restart is a hard
            // suspension and must never trigger automatic recovery or re-issue.
            _status.Text = DescribeFailure(claim.Status);
            return;
        }

        MarkOwnerBindingPendingRecoveryKey(
            "مالک اولیه با موفقیت ثبت و به این Installation متصل شد. اکنون کلید بازیابی آفلاین باید در همین ویزارد به مالک تحویل و ثبت شود.");

        var username = _username.Text.Trim();
        var password = _password.Password;
        if (await EnsureOwnerRecoveryKeyEnrolledAsync(username, password))
        {
            MarkOwnerBound(
                "مالک اولیه ثبت شد و کلید بازیابی آفلاین در همین ویزارد تحویل و ثبت شد. برای ایجاد سازمان و دوره مالی، دکمهٔ «ادامه راه‌اندازی» را انتخاب کنید.",
                "مالک ثبت شد");
        }
    }

    private void MarkOwnerBindingPendingRecoveryKey(string message)
    {
        ClearPendingChallenge();
        _ownerBound = true;
        _ownerRecoveryKeyEnrolled = false;
        _username.IsEnabled = true;
        _password.IsEnabled = true;
        _phone.IsEnabled = false;
        _displayName.IsEnabled = false;
        _shopName.IsEnabled = false;
        _fiscalYear.IsEnabled = false;
        _submit.Content = "ثبت کلید بازیابی و ادامه راه‌اندازی";
        _submit.IsEnabled = !_inputSnapshotInvalid;
        _recover.IsEnabled = false;
        _progressStatus.Text = O46OwnerBootstrapStartup.GetSetupProgressText();
        _status.Text = message + Environment.NewLine +
            "کلید فقط در مرحله ویزارد تولید و تحویل می‌شود. برای ادامه، در همین فرم با نام کاربری و گذرواژه مالک هویت را تأیید کنید.";
    }

    private void MarkOwnerBound(string message, string buttonText)
    {
        ClearPendingChallenge();
        _ownerBound = true;
        _ownerRecoveryKeyEnrolled = true;
        _password.Clear();
        _username.IsEnabled = false;
        _password.IsEnabled = false;
        _phone.IsEnabled = false;
        _displayName.IsEnabled = false;
        var inputsPersisted = _validatedShopName is not null && _validatedJalaliFiscalYear.HasValue;
        _shopName.IsEnabled = false;
        _fiscalYear.IsEnabled = false;
        _submit.Content = inputsPersisted ? "ادامه راه‌اندازی" : buttonText;
        _submit.IsEnabled = inputsPersisted && !_inputSnapshotInvalid;
        _recover.IsEnabled = false;
        _progressStatus.Text = O46OwnerBootstrapStartup.GetSetupProgressText();
        var continuationStatus = _inputSnapshotInvalid
            ? "Snapshot پایدار نام فروشگاه و سال مالی نامعتبر است؛ هیچ مقدار جدیدی جایگزین آن نمی‌شود و ادامه فقط از مسیر بازیابی Platform مجاز خواهد بود."
            : inputsPersisted
                ? $"نام فروشگاه «{_validatedShopName}» و سال مالی {ToPersianDigits(_validatedJalaliFiscalYear!.Value.ToString(CultureInfo.InvariantCulture))} در وضعیت پایدار محلی ذخیره شده‌اند؛ اکنون می‌توانید Organization و Accounting را تکمیل کنید."
                : "مالک ثبت شده است اما Snapshot پایدار نام فروشگاه و سال مالی موجود نیست. مسیر O-46 یک‌بارمصرف بسته است؛ هیچ ثبت مالک دوم یا بازنویسی خودکاری انجام نمی‌شود و ادامه فقط از مسیر بازیابی Platform مجاز خواهد بود.";
        _status.Text = message + Environment.NewLine + continuationStatus;
    }

    private async Task<bool> EnsureOwnerRecoveryKeyEnrolledAsync(string username, string password)
    {
        if (string.IsNullOrWhiteSpace(username) || string.IsNullOrWhiteSpace(password))
        {
            _status.Text = "نام کاربری و گذرواژه مالک را وارد کنید تا کلید بازیابی در همین ویزارد ثبت یا تأیید شود.";
            return false;
        }

        DesktopApiConnection? connection = null;
        string? accessToken = null;
        try
        {
            _status.Text = "در حال تأیید مالک و بررسی کلید بازیابی در مرحله ویزارد…";
            connection = await DesktopApiConnection.CreateStableReadyConnectionAsync(
                TimeSpan.FromSeconds(60),
                requiredConsecutiveSuccesses: 6);
            var login = await connection.IdentityAccessClient.LoginAsync(
                username, password, connection.ClientInstanceId);
            accessToken = login.AccessToken;
            if (login.MustChangePassword)
            {
                _status.Text = "تغییر گذرواژه مالک باید پیش از ثبت کلید بازیابی از مسیر امن پشتیبانی تکمیل شود.";
                return false;
            }

            var authority = await connection.IdentityAccessClient.GetCurrentProductOwnerAuthorityAsync(accessToken);
            if (!authority.IsBoundOwner)
                throw new InvalidDataException("The Wizard recovery-key setup session is not the immutable Product Owner.");

            var recoveryStatus = await connection.IdentityAccessClient.GetOwnerOfflineRecoveryKeyStatusAsync(accessToken);
            if (!recoveryStatus.Registered)
            {
                var recoverySetup = new OwnerRecoveryKeySetupWindow(
                    connection.IdentityAccessClient,
                    accessToken)
                {
                    Owner = this
                };
                if (recoverySetup.ShowDialog() != true)
                {
                    _status.Text = "ثبت کلید تکمیل نشد؛ این نسخه کلید معتبر نیست و باید آن را کنار بگذارید. برای تولید و ثبت کلید جدید دوباره اقدام کنید.";
                    return false;
                }
            }

            var confirmedStatus = await connection.IdentityAccessClient.GetOwnerOfflineRecoveryKeyStatusAsync(accessToken);
            if (!confirmedStatus.Registered)
                throw new InvalidDataException("The Owner offline recovery key enrollment did not persist.");

            _ownerRecoveryKeyEnrolled = true;
            return true;
        }
        catch (ApiClientException exception)
        {
            _status.Text = exception.StatusCode == System.Net.HttpStatusCode.Unauthorized
                ? "نام کاربری یا گذرواژه مالک برای تکمیل همین ویزارد معتبر نیست."
                : "ثبت یا بررسی کلید بازیابی در سرویس هویت کامل نشد. اتصال و وضعیت سرویس را بررسی کنید.";
            return false;
        }
        catch (HttpRequestException)
        {
            _status.Text = "ارتباط امن با API برای ثبت کلید بازیابی برقرار نشد؛ وضعیت قبلی حفظ شد.";
            return false;
        }
        catch (TaskCanceledException)
        {
            _status.Text = "مهلت ارتباط برای ثبت کلید بازیابی پایان یافت؛ وضعیت قبلی حفظ شد.";
            return false;
        }
        catch (Exception exception) when (
            exception is IOException or InvalidDataException or InvalidOperationException or UnauthorizedAccessException)
        {
            _status.Text = "ثبت کلید بازیابی در همین ویزارد قابل تأیید نیست؛ راه‌اندازی متوقف شد تا وضعیت امن بررسی شود.";
            return false;
        }
        finally
        {
            if (!string.IsNullOrWhiteSpace(accessToken) && connection is not null)
            {
                try
                {
                    await connection.IdentityAccessClient.LogoutAsync(accessToken);
                }
                catch (Exception)
                {
                    // This short-lived setup session is never transferred to the Dashboard.
                    // Server lease expiry is the fallback when the explicit local revoke cannot be confirmed.
                }
            }
            connection?.Dispose();
        }
    }

    private async Task ContinueSetupAsync()
    {
        if (!_ownerBound || !_ownerRecoveryKeyEnrolled || _inputSnapshotInvalid || _validatedShopName is null || !_validatedJalaliFiscalYear.HasValue || _setupCompletionSignaled)
            return;

        try
        {
            _status.Text = "در حال تأیید نشست محلی و تکمیل واقعی ماژول‌های Organization و Accounting…";
            var reply = await _continuationClient.ContinueAsync(CancellationToken.None);
            _progressStatus.Text = O46OwnerBootstrapStartup.GetSetupProgressText();

            if (StringComparer.Ordinal.Equals(reply.Status, "Completed") &&
                StringComparer.Ordinal.Equals(reply.Stage, "Completed"))
            {
                if (O46OwnerBootstrapStartup.ClassifyStartup() != O46StartupRoute.Login)
                {
                    _status.Text = "سرویس تکمیل را گزارش کرد، اما وضعیت پایدار نهایی برای ورود قابل تأیید نیست. Login باز نمی‌شود و Wizard نیز از ابتدا اجرا نخواهد شد.";
                    return;
                }

                _setupCompletionSignaled = true;
                _submit.IsEnabled = false;
                _status.Text = "راه‌اندازی با رسیدهای پایدار هر سه ماژول تکمیل شد. در حال انتقال به ورود مالک…";
                SetupCompleted?.Invoke(this, EventArgs.Empty);
                return;
            }

            _status.Text = reply.Status switch
            {
                "OrganizationCreated" => "سازمان و منابع اولیه ثبت و تأیید شدند. ادامه ثبت دوره مالی از همان عملیات پایدار انجام می‌شود.",
                "FiscalPeriodCreated" => "دوره مالی اولیه ثبت شد. سرویس در حال نهایی‌سازی رسید تکمیل Platform است.",
                "RecoveryRequired" => "نتیجه یک مرحله نیازمند تطبیق امن است. وضعیت قبلی حفظ شده؛ با همان عملیات و نشست محلی دوباره تلاش کنید.",
                "WaitingForOwner" => "رسید معتبر مالک در پایگاه داده هنوز قابل تأیید نیست؛ هیچ منبع جدیدی ساخته نشد.",
                "Conflict" => "وضعیت پایدار مراحل با شواهد ماژول‌ها تطبیق ندارد؛ عملیات متوقف شد تا بازیابی امن انجام شود.",
                "Denied" => "نشست محلی برای ادامه راه‌اندازی تأیید نشد.",
                _ => "ادامه راه‌اندازی هنوز تکمیل نشده است. وضعیت: " + reply.Status
            };

            if (!string.IsNullOrWhiteSpace(reply.ReasonCode))
                _status.Text += Environment.NewLine + "کد وضعیت: " + reply.ReasonCode;
        }
        catch (Exception)
        {
            _status.Text = "اتصال محلی یا تکمیل ماژول‌ها ناموفق بود. وضعیت پایدار حفظ شده است؛ برای Retry از همین مرحله استفاده کنید.";
        }
        finally
        {
            if (!_setupCompletionSignaled)
                _submit.IsEnabled = _ownerBound && !_inputSnapshotInvalid &&
                    _validatedShopName is not null && _validatedJalaliFiscalYear.HasValue;
        }
    }

    private void ClearPendingChallenge()
    {
        var challenge = Interlocked.Exchange(ref _pendingChallenge, null);
        if (challenge is not null)
            CryptographicOperations.ZeroMemory(challenge);
        _pendingChallengeId = null;
    }

    protected override void OnClosed(EventArgs e)
    {
        // A closing Wizard intentionally drops the one-time Challenge. It is
        // never persisted as a recovery substitute in the Journal or on disk.
        ClearPendingChallenge();
        base.OnClosed(e);
    }

    private static string DescribeFailure(string status) => status switch
    {
        "denied" => "نشست Windows مجاز نیست.",
        "invalid-request" => "شماره همراه یا سایر اطلاعات واردشده معتبر نیست.",
        "invalid-protocol" => "نسخهٔ پروتکل راه‌اندازی معتبر نیست.",
        "recovery-required" => "عملیات قبلی برای بازیابی نیازمند اقدام صریح مالک در همین ویزارد است.",
        "no-recovery-required" => "عملیات معلقی برای بازیابی وجود ندارد.",
        "recovery-not-available" => "عملیات قبلی هنوز به مرحلهٔ Claim مالک نرسیده یا خارج از محدودهٔ بازیابی مصوب است؛ وضعیت حفظ شد و هیچ تغییری اعمال نشد.",
        "suspended-after-service-restart" => "عملیات از فرایند قبلی سرویس باقی مانده است. اگر به مرحلهٔ Claim مالک رسیده بود، دکمهٔ «تکمیل بازیابی ثبت مالک» را انتخاب کنید؛ عملیات پیش از Claim قابل بازیابی خودکار نیست.",
        "outcome-unknown" => "نتیجه تراکنش نامشخص است؛ ابتدا باید همان عملیات از Journal و پایگاه داده تطبیق داده شود.",
        "unavailable" => "پیش‌نیاز پایگاه داده یا سرویس امن آماده نیست.",
        "challenge-issued" => "چالش دریافت شد.",
        _ => "راه‌اندازی مالک انجام نشد. وضعیت: " + status
    };
}
