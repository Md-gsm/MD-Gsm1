using System.Net.Http;
using System.Windows;
using MDGsm.Client;
using MDGsm.Host.Client;
using MDGsm.IdentityAccess.Contracts;

namespace MDGsm.Desktop;

public partial class OwnerRecoveryKeySetupWindow : Window
{
    private readonly IdentityAccessApiClient _client;
    private readonly string _accessToken;
    private readonly string _recoveryKey;
    private bool _saving;

    public OwnerRecoveryKeySetupWindow(
        IdentityAccessApiClient client,
        string accessToken)
    {
        ArgumentNullException.ThrowIfNull(client);
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);

        _client = client;
        _accessToken = accessToken;
        _recoveryKey = OwnerOfflineRecoveryProtocol.GenerateOwnerRecoveryKey();

        InitializeComponent();
        RecoveryKeyBox.Text = _recoveryKey;
        Loaded += (_, _) => ConfirmSuffixBox.Focus();
    }

    private void CopyKeyButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            Clipboard.SetText(_recoveryKey);
            MessageText.Text = "کلید کپی شد. آن را خارج از رایانه فروشگاه و در محل امن نگهداری کنید.";
        }
        catch (System.Runtime.InteropServices.ExternalException)
        {
            MessageText.Text = "کپی خودکار انجام نشد؛ کلید را به‌صورت دستی ذخیره کنید.";
        }
        catch (InvalidOperationException)
        {
            MessageText.Text = "کپی خودکار انجام نشد؛ کلید را به‌صورت دستی ذخیره کنید.";
        }
    }

    private async void SaveButton_Click(object sender, RoutedEventArgs e)
    {
        if (_saving)
            return;

        var suffix = _recoveryKey[^6..];
        if (!string.Equals(
                ConfirmSuffixBox.Text.Trim(),
                suffix,
                StringComparison.OrdinalIgnoreCase))
        {
            MessageText.Text = "شش نویسه پایانی کلید با مقدار تأییدشده یکسان نیست.";
            return;
        }

        _saving = true;
        SaveButton.IsEnabled = false;
        CopyKeyButton.IsEnabled = false;
        MessageText.Text = "در حال ثبت امن کلید بازیابی در پایگاه داده...";
        try
        {
            await _client.EnrollOwnerOfflineRecoveryKeyAsync(_accessToken, _recoveryKey);
            RecoveryKeyBox.Clear();
            ConfirmSuffixBox.Clear();
            DialogResult = true;
        }
        catch (ApiClientException exception)
        {
            MessageText.Text = exception.StatusCode == System.Net.HttpStatusCode.Conflict
                ? "ثبت کلید انجام نشد؛ وضعیت کلید بازیابی مالک باید بررسی شود."
                : "ثبت کلید در سرور کامل نشد. اتصال را بررسی کنید و دوباره تلاش کنید.";
            SaveButton.IsEnabled = true;
            CopyKeyButton.IsEnabled = true;
        }
        catch (HttpRequestException)
        {
            MessageText.Text = "ارتباط با سرور برقرار نشد. کلید را نگه دارید و پس از بررسی اتصال دوباره تلاش کنید.";
            SaveButton.IsEnabled = true;
            CopyKeyButton.IsEnabled = true;
        }
        catch (TaskCanceledException)
        {
            MessageText.Text = "پاسخ سرور دریافت نشد. همان کلید را نگه دارید و پس از بررسی وضعیت دوباره تلاش کنید.";
            SaveButton.IsEnabled = true;
            CopyKeyButton.IsEnabled = true;
        }
        finally
        {
            _saving = false;
        }
    }

    private void CancelButton_Click(object sender, RoutedEventArgs e)
    {
        DialogResult = false;
    }

    protected override void OnClosed(EventArgs e)
    {
        RecoveryKeyBox.Clear();
        ConfirmSuffixBox.Clear();
        base.OnClosed(e);
    }
}
