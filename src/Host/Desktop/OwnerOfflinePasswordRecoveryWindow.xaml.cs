using System.Net;
using System.Net.Http;
using System.Net.Http;
using System.Windows;
using MDGsm.Client;
using MDGsm.Host.Client;

namespace MDGsm.Desktop;

public partial class OwnerOfflinePasswordRecoveryWindow : Window
{
    private readonly IdentityAccessApiClient _client;
    private bool _operationInProgress;

    public OwnerOfflinePasswordRecoveryWindow(IdentityAccessApiClient client)
    {
        ArgumentNullException.ThrowIfNull(client);
        _client = client;
        InitializeComponent();
    }

    private async void CreateSupportRequestButton_Click(object sender, RoutedEventArgs e)
    {
        if (_operationInProgress)
            return;

        var username = UsernameBox.Text.Trim();
        if (username.Length == 0)
        {
            MessageText.Text = "نام کاربری مالک را وارد کنید.";
            return;
        }

        _operationInProgress = true;
        CreateSupportRequestButton.IsEnabled = false;
        MessageText.Text = "در حال ساخت درخواست پشتیبانی...";
        try
        {
            var result = await _client.RequestOwnerSupportRecoveryAsync(username);
            SupportRequestBox.Text = result.Request;
            MessageText.Text = "درخواست ساخته شد. آن را برای پشتیبانی ارسال کنید؛ سپس پاسخ دریافتی را در کادر کلید بازیابی وارد کنید.";
        }
        catch (ApiClientException exception)
        {
            MessageText.Text = exception.StatusCode == HttpStatusCode.TooManyRequests
                ? "درخواست‌های زیادی از این رایانه ثبت شده است. کمی بعد دوباره تلاش کنید."
                : "ساخت درخواست ممکن نشد؛ اتصال به سرویس MD-Gsm را بررسی کنید.";
        }
        catch (HttpRequestException)
        {
            MessageText.Text = "ارتباط با سرویس MD-Gsm برقرار نشد.";
        }
        catch (TaskCanceledException)
        {
            MessageText.Text = "مهلت ارتباط با سرویس تمام شد. وضعیت درخواست را بررسی و دوباره تلاش کنید.";
        }
        finally
        {
            _operationInProgress = false;
            CreateSupportRequestButton.IsEnabled = true;
        }
    }

    private void CopySupportRequestButton_Click(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(SupportRequestBox.Text))
        {
            MessageText.Text = "ابتدا درخواست پشتیبانی را بسازید.";
            return;
        }

        try
        {
            Clipboard.SetText(SupportRequestBox.Text);
            MessageText.Text = "درخواست کپی شد.";
        }
        catch (System.Runtime.InteropServices.ExternalException)
        {
            MessageText.Text = "کپی خودکار انجام نشد؛ متن درخواست را به‌صورت دستی انتخاب و کپی کنید.";
        }
        catch (InvalidOperationException)
        {
            MessageText.Text = "کپی خودکار انجام نشد؛ متن درخواست را به‌صورت دستی انتخاب و کپی کنید.";
        }
    }

    private async void CompleteRecoveryButton_Click(object sender, RoutedEventArgs e)
    {
        if (_operationInProgress)
            return;

        var username = UsernameBox.Text.Trim();
        var proof = ProofBox.Text.Trim();
        var newPassword = NewPasswordBox.Password;
        var confirmation = ConfirmPasswordBox.Password;

        if (username.Length == 0 || proof.Length == 0)
        {
            MessageText.Text = "نام کاربری و کلید بازیابی یا پاسخ پشتیبانی را وارد کنید.";
            return;
        }

        if (newPassword.Length is < 12 or > 128 ||
            !string.Equals(newPassword, confirmation, StringComparison.Ordinal))
        {
            MessageText.Text = "گذرواژه جدید باید ۱۲ تا ۱۲۸ نویسه باشد و با تکرار آن یکسان باشد.";
            return;
        }

        _operationInProgress = true;
        CompleteRecoveryButton.IsEnabled = false;
        CreateSupportRequestButton.IsEnabled = false;
        MessageText.Text = "در حال اعتبارسنجی و تغییر رمز مالک...";
        try
        {
            await _client.CompleteOwnerOfflineRecoveryAsync(username, proof, newPassword);
            ProofBox.Clear();
            NewPasswordBox.Clear();
            ConfirmPasswordBox.Clear();
            MessageBox.Show(
                this,
                "گذرواژه مالک با موفقیت تغییر کرد. اکنون با گذرواژه جدید وارد MD-Gsm شوید.",
                "بازیابی رمز مالک",
                MessageBoxButton.OK,
                MessageBoxImage.Information);
            DialogResult = true;
        }
        catch (ApiClientException exception)
        {
            MessageText.Text = exception.StatusCode switch
            {
                HttpStatusCode.BadRequest => "کلید یا پاسخ پشتیبانی معتبر نیست، منقضی شده یا قبلاً مصرف شده است.",
                HttpStatusCode.TooManyRequests => "تعداد تلاش‌ها از حد مجاز عبور کرده است. کمی بعد دوباره تلاش کنید.",
                _ => "بازیابی انجام نشد؛ سرویس MD-Gsm یا وضعیت درخواست باید بررسی شود."
            };
        }
        catch (HttpRequestException)
        {
            MessageText.Text = "ارتباط با سرویس قطع شد؛ نتیجه بازیابی را پیش از تلاش مجدد بررسی کنید.";
        }
        catch (TaskCanceledException)
        {
            MessageText.Text = "پاسخ سرویس دریافت نشد؛ قبل از تلاش دوباره، با گذرواژه جدید ورود را آزمایش کنید.";
        }
        finally
        {
            _operationInProgress = false;
            CompleteRecoveryButton.IsEnabled = true;
            CreateSupportRequestButton.IsEnabled = true;
        }
    }

    private void CancelButton_Click(object sender, RoutedEventArgs e)
    {
        DialogResult = false;
    }

    protected override void OnClosed(EventArgs e)
    {
        ProofBox.Clear();
        NewPasswordBox.Clear();
        ConfirmPasswordBox.Clear();
        base.OnClosed(e);
    }
}
