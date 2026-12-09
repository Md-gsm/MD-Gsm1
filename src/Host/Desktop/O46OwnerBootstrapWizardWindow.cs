using System.IO;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace MDGsm.Desktop;

/// <summary>
/// First-run Product Owner wizard. It sends credentials only through the
/// authenticated local O-46 Named Pipe; no HTTP, command-line or file handoff.
/// </summary>
internal sealed class O46OwnerBootstrapWizardWindow : Window
{
    private readonly TextBox _username = new() { MinWidth = 320, Height = 34, Text = "" };
    private readonly PasswordBox _password = new() { MinWidth = 320, Height = 34 };
    private readonly TextBox _displayName = new() { MinWidth = 320, Height = 34 };
    private readonly TextBox _email = new() { MinWidth = 320, Height = 34 };
    private readonly TextBlock _status = new()
    {
        Text = "اطلاعات مالک اولیه را وارد کنید. این عملیات فقط یک‌بار و روی میزبان اصلی انجام می‌شود.",
        TextWrapping = TextWrapping.Wrap,
        Foreground = new SolidColorBrush(Color.FromRgb(71, 85, 105))
    };
    private readonly Button _submit = new() { Content = "ثبت امن مالک اولیه", MinWidth = 160, Height = 40 };
    private readonly O46OwnerBootstrapPipeClient _client = new();
    private Guid? _pendingChallengeId;
    private byte[]? _pendingChallenge;
    private bool _completed;

    public O46OwnerBootstrapWizardWindow()
    {
        Title = "راه‌اندازی اولیه مالک — MD-Gsm";
        Width = 560;
        Height = 590;
        MinWidth = 520;
        MinHeight = 540;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FlowDirection = FlowDirection.RightToLeft;
        Background = Brushes.White;
        ResizeMode = ResizeMode.NoResize;

        var panel = new StackPanel { Margin = new Thickness(34), VerticalAlignment = VerticalAlignment.Center };
        panel.Children.Add(new TextBlock
        {
            Text = "ایجاد مالک اصلی نرم‌افزار",
            FontSize = 25,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(Color.FromRgb(15, 23, 42)),
            Margin = new Thickness(0, 0, 0, 12)
        });
        panel.Children.Add(new TextBlock
        {
            Text = "حساب مالک به همین نصب متصل و غیرقابل‌انتقال است. رمز نهایی شما مستقیماً از طریق کانال محلی احراز‌شده به سرویس ارسال می‌شود.",
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 22),
            Foreground = new SolidColorBrush(Color.FromRgb(71, 85, 105))
        });

        AddField(panel, "نام کاربری", _username);
        AddField(panel, "رمز عبور نهایی", _password);
        AddField(panel, "نام نمایشی مالک", _displayName);
        AddField(panel, "ایمیل دریافت پیام‌های بازیابی", _email);

        _status.Margin = new Thickness(0, 16, 0, 18);
        panel.Children.Add(_status);
        _submit.HorizontalAlignment = HorizontalAlignment.Left;
        _submit.Padding = new Thickness(18, 4, 18, 4);
        _submit.Background = new SolidColorBrush(Color.FromRgb(29, 78, 216));
        _submit.Foreground = Brushes.White;
        _submit.BorderThickness = new Thickness(0);
        _submit.Click += Submit_Click;
        panel.Children.Add(_submit);
        Content = panel;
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

    private async void Submit_Click(object sender, RoutedEventArgs e)
    {
        if (_completed || _submit.IsEnabled == false)
            return;

        _submit.IsEnabled = false;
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
            var displayName = _displayName.Text.Trim();
            var email = _email.Text.Trim();

            if (string.IsNullOrWhiteSpace(username) || string.IsNullOrWhiteSpace(password) ||
                string.IsNullOrWhiteSpace(displayName) || string.IsNullOrWhiteSpace(email))
            {
                _status.Text = "تمام فیلدها الزامی هستند.";
                return;
            }

            _status.Text = "در حال اتصال به سرویس محلی امن…";
            var issue = await _client.IssueAsync(
                username, password, displayName, email, CancellationToken.None);
            if (issue.Status == "claimed")
            {
                if (issue.AccountId is null || issue.AccountId == Guid.Empty ||
                    issue.ReceiptId is null || issue.ReceiptId == Guid.Empty ||
                    issue.Challenge is not null || issue.ChallengeId is not null)
                {
                    _status.Text = "پاسخ بازیابی مالک با شواهد کامل تطبیق داده نشد؛ عملیات متوقف شد.";
                    return;
                }

                _completed = true;
                ClearPendingChallenge();
                _username.IsEnabled = false;
                _displayName.IsEnabled = false;
                _email.IsEnabled = false;
                _password.Clear();
                _submit.Content = "مالک قبلاً ثبت شده است";
                _submit.IsEnabled = false;
                _status.Text = "ثبت مالک قبلی با Receipt و Binding تغییرناپذیر تأیید شد. راه‌اندازی مجدد مالک انجام نمی‌شود.";
                await Task.Delay(1200);
                Application.Current.Shutdown();
                return;
            }

            if (issue.Status != "challenge-issued" ||
                issue.ChallengeId is null || issue.Challenge is null ||
                issue.ExpiresAtUtc is null || issue.ExpiresAtUtc <= DateTime.UtcNow)
            {
                _status.Text = DescribeFailure(issue.Status);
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
            _displayName.IsEnabled = false;
            _email.IsEnabled = false;
            _password.Clear();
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
            _password.Clear();
            if (!_completed)
                _submit.IsEnabled = true;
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

        ClearPendingChallenge();
        _completed = true;
        _password.Clear();
        _username.IsEnabled = false;
        _displayName.IsEnabled = false;
        _email.IsEnabled = false;
        _status.Text = "مالک اولیه با موفقیت ثبت و به این نصب متصل شد. برای جلوگیری از اجرای مجدد Wizard، سرویس نصب باید مرحلهٔ راه‌اندازی اولیه را ببندد. برنامه اکنون بسته می‌شود.";
        _submit.Content = "ثبت شد";
        _submit.IsEnabled = false;
        await Task.Delay(1800);
        Application.Current.Shutdown();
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
        "invalid-request" or "invalid-protocol" => "درخواست راه‌اندازی معتبر نیست.",
        "suspended-after-service-restart" => "عملیات قبلی به‌دلیل راه‌اندازی مجدد فرایند سرویس معلق است؛ ادامهٔ خودکار، صدور چالش جایگزین یا ساخت مالک جدید مجاز نیست.",
        "outcome-unknown" => "نتیجه تراکنش نامشخص است؛ ابتدا باید همان عملیات از Journal و پایگاه داده تطبیق داده شود.",
        "unavailable" => "پیش‌نیاز پایگاه داده یا سرویس امن آماده نیست.",
        "challenge-issued" => "چالش دریافت شد.",
        _ => "راه‌اندازی مالک انجام نشد. وضعیت: " + status
    };
}
