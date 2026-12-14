using System.Collections.ObjectModel;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using MDGsm.Client;
using MDGsm.Host.Client;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Persons.Contracts;

namespace MDGsm.Desktop;

public partial class MainWindow
{
    private HttpClient _apiHttpClient = null!;
    private IdentityAccessApiClient _identityAccessClient = null!;
    private PersonsApiClient _personsApiClient = null!;
    private readonly Guid _clientInstanceId = Guid.CreateVersion7();
    private string? _apiConfigurationError;
    private string? _accessToken;
    private string? _signedInUsername;
    private string? _lastResolvedPartyId;
    private bool _mustChangePassword;
    private PendingQuickRegistration? _pendingQuickRegistration;

    public ObservableCollection<PartyQuickRegistrationCandidateContract> PersonsCandidates { get; } = [];
    public ObservableCollection<PersonsSearchItem> PersonsSearchResults { get; } = [];
    public ObservableCollection<PartyContactContract> PersonsContactRows { get; } = [];
    public ObservableCollection<PersonsHistoryDisplayItem> PersonsHistoryItems { get; } = [];

    private PartyResponse? _loadedParty;
    private bool _includeInactivePartyRows;
    private PersonsHistoryCursor? _personsHistoryCursor;

    private static readonly JsonSerializerOptions PersonsJsonOptions = new(JsonSerializerDefaults.Web);

    private void InitializePersonsWorkspace()
    {
        _apiHttpClient = new HttpClient();
        var baseUrl = string.Empty;
        var timeoutSeconds = 5;
        var settingsPath = Path.Combine(AppContext.BaseDirectory, "appsettings.json");
        try
        {
            if (File.Exists(settingsPath))
            {
                using var document = JsonDocument.Parse(File.ReadAllText(settingsPath));
                if (document.RootElement.TryGetProperty("Api", out var api) && api.ValueKind == JsonValueKind.Object)
                {
                    if (api.TryGetProperty("BaseUrl", out var urlElement) &&
                        urlElement.ValueKind == JsonValueKind.String &&
                        !string.IsNullOrWhiteSpace(urlElement.GetString()))
                        baseUrl = urlElement.GetString()!;
                    if (api.TryGetProperty("TimeoutSeconds", out var timeoutElement) &&
                        timeoutElement.TryGetInt32(out var configuredTimeout))
                        timeoutSeconds = configuredTimeout;
                }
            }

            if (string.IsNullOrWhiteSpace(baseUrl))
                _apiConfigurationError = "نشانی سرور تنظیم نشده است. برای اتصال امن، نصب Client را با فایل اتصال معتبر صادرشده از سرور اجرا کنید.";
            else if (!Uri.TryCreate(baseUrl, UriKind.Absolute, out var uri) ||
                (!string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase) &&
                 !(string.Equals(uri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase) && uri.IsLoopback)) ||
                !string.IsNullOrEmpty(uri.UserInfo) ||
                !string.IsNullOrEmpty(uri.Query) ||
                !string.IsNullOrEmpty(uri.Fragment))
                _apiConfigurationError = "نشانی API نامعتبر است. برای سیستم‌های راه‌دور HTTPS لازم است؛ HTTP فقط برای اتصال Loopback توسعه و با تنظیم صریح مجاز است.";
            else if (timeoutSeconds is < 1 or > 60)
                _apiConfigurationError = "TimeoutSeconds در appsettings.json باید بین ۱ تا ۶۰ باشد.";
            else
            {
                _apiHttpClient.BaseAddress = new Uri(uri.AbsoluteUri.EndsWith("/", StringComparison.Ordinal)
                    ? uri.AbsoluteUri
                    : uri.AbsoluteUri + "/", UriKind.Absolute);
                _apiHttpClient.Timeout = TimeSpan.FromSeconds(timeoutSeconds);
            }
        }
        catch (JsonException)
        {
            _apiConfigurationError = "فایل appsettings.json قابل خواندن نیست؛ تنظیمات اتصال API را اصلاح کنید.";
        }
        catch (IOException)
        {
            _apiConfigurationError = "فایل تنظیمات API خوانده نشد.";
        }

        _identityAccessClient = new IdentityAccessApiClient(_apiHttpClient);
        _personsApiClient = new PersonsApiClient(_apiHttpClient);
    }

    private async Task ClosePersonsWorkspaceAsync()
    {
        var token = _accessToken;
        _accessToken = null;
        if (!string.IsNullOrWhiteSpace(token))
        {
            try { await _identityAccessClient.LogoutAsync(token); }
            catch (Exception ex) when (ex is ApiClientException or HttpRequestException or TaskCanceledException) { }
        }
        _apiHttpClient?.Dispose();
    }

    private void ShowPersonsWorkspace()
    {
        _menuCloseTimer.Stop();
        CloseActiveMenu();
        DashboardView.Visibility = Visibility.Collapsed;
        PersonsPreviewView.Visibility = Visibility.Visible;
        PersonsResultPanel.Visibility = Visibility.Collapsed;
        PersonsCandidatesPanel.Visibility = Visibility.Collapsed;
        ConfirmDistinctPartyButton.Visibility = Visibility.Collapsed;
        PersonsRetryPanel.Visibility = Visibility.Collapsed;
        PersonsMessageText.Text = string.Empty;
        UpdatePersonsAuthenticationView();
        StatusText.Text = "ماژول اشخاص";
        DetailsText.Text = "ارتباط فقط از طریق نشست معتبر IdentityAccess و API نسخه‌دار انجام می‌شود.";
    }

    private void BackToDashboardButton_Click(object sender, RoutedEventArgs e)
    {
        PersonsPreviewView.Visibility = Visibility.Collapsed;
        DashboardView.Visibility = Visibility.Visible;
        StatusText.Text = "داشبورد آماده است.";
        DetailsText.Text = "داده‌های نمایشی داشبورد مستقل از ماژول اشخاص هستند.";
    }

    private void UpdatePersonsAuthenticationView()
    {
        var signedIn = !string.IsNullOrWhiteSpace(_accessToken) && !_mustChangePassword;
        PersonsLoginPanel.Visibility = _accessToken is null && !_mustChangePassword
            ? Visibility.Visible
            : Visibility.Collapsed;
        PersonsPasswordChangePanel.Visibility = _mustChangePassword
            ? Visibility.Visible
            : Visibility.Collapsed;
        PersonsWorkspacePanel.Visibility = signedIn ? Visibility.Visible : Visibility.Collapsed;
        PersonsSessionBadgeText.Text = signedIn
            ? "نشست معتبر"
            : _mustChangePassword ? "تغییر گذرواژه لازم است" : "ورود انجام نشده";
        PersonsSignedInAsText.Text = signedIn
            ? $"کاربر واردشده: {_signedInUsername} · نشست فقط در حافظه این اجرا"
            : string.Empty;

        if (_apiConfigurationError is not null && !signedIn && !_mustChangePassword)
            PersonsLoginMessageText.Text = _apiConfigurationError;
    }

    private async void SearchPersonsButton_Click(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_accessToken) || _mustChangePassword)
        {
            PersonsSearchMessageText.Text = "ابتدا وارد نشست معتبر شوید.";
            return;
        }

        var term = PersonsSearchTermBox.Text.Trim();
        if (term.Length < 2)
        {
            PersonsSearchMessageText.Text = "برای جست‌وجو حداقل دو نویسه وارد کنید.";
            return;
        }

        SearchPersonsButton.IsEnabled = false;
        PersonsSearchResults.Clear();
        PersonsSearchMessageText.Text = "در حال جست‌وجوی امن اشخاص...";
        _lastResolvedPartyId = null;
        ViewPartyDetailsButton.Visibility = Visibility.Collapsed;
        try
        {
            var includeInactive = PersonsIncludeInactiveSearchCheckBox.IsChecked == true;
            var result = await _personsApiClient.SearchAsync(_accessToken, term, 10, includeInactive: includeInactive);
            foreach (var item in result.Items)
                PersonsSearchResults.Add(item);
            PersonsSearchMessageText.Text = result.Items.Count == 0
                ? "موردی پیدا نشد."
                : $"{result.Items.Count} نتیجه پیدا شد. برای مشاهده جزئیات، یک شخص را انتخاب کنید.";
        }
        catch (ApiClientException ex)
        {
            PersonsSearchMessageText.Text = GetPersonsApiErrorMessage(ex);
        }
        catch (HttpRequestException)
        {
            PersonsSearchMessageText.Text = "ارتباط با API برقرار نشد. نشانی سرور و وضعیت سرویس را بررسی کنید.";
        }
        catch (TaskCanceledException)
        {
            PersonsSearchMessageText.Text = "مهلت جست‌وجو تمام شد. دوباره تلاش کنید.";
        }
        catch (InvalidDataException)
        {
            PersonsSearchMessageText.Text = "پاسخ جست‌وجوی API معتبر نبود؛ نتیجه نمایش داده نشد.";
        }
        finally
        {
            SearchPersonsButton.IsEnabled = true;
        }
    }

    private void PersonsSearchResultsGrid_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (PersonsSearchResultsGrid.SelectedItem is not PersonsSearchItem selected ||
            !Guid.TryParse(selected.PartyId, out var partyId) || partyId == Guid.Empty)
        {
            _lastResolvedPartyId = null;
            ViewPartyDetailsButton.Visibility = Visibility.Collapsed;
            return;
        }

        _lastResolvedPartyId = partyId.ToString("D");
        _includeInactivePartyRows = PersonsIncludeInactiveSearchCheckBox.IsChecked == true;
        ToggleInactivePartyRowsButton.Content = _includeInactivePartyRows
            ? "پنهان‌کردن رکوردهای غیرفعال"
            : "نمایش رکوردهای غیرفعال";
        PersonsPartyIdText.Text = $"شناسه شخص انتخاب‌شده: {_lastResolvedPartyId}";
        ViewPartyDetailsButton.Visibility = Visibility.Visible;
        PersonsResultPanel.Visibility = Visibility.Visible;
        PersonsSearchMessageText.Text = "شخص انتخاب شد. جزئیات فقط با مجوز مستقل و به‌صورت پوشانده‌شده دریافت می‌شود.";
    }

    private async void PersonsLoginButton_Click(object sender, RoutedEventArgs e)
    {
        if (_apiConfigurationError is not null)
        {
            PersonsLoginMessageText.Text = _apiConfigurationError;
            return;
        }

        var username = PersonsUsernameBox.Text.Trim();
        var password = PersonsLoginPasswordBox.Password;
        if (username.Length == 0 || password.Length == 0)
        {
            PersonsLoginMessageText.Text = "نام کاربری و گذرواژه را وارد کنید.";
            return;
        }

        PersonsLoginButton.IsEnabled = false;
        PersonsLoginMessageText.Text = "در حال احراز هویت...";
        try
        {
            var login = await _identityAccessClient.LoginAsync(username, password, _clientInstanceId);
            _accessToken = login.AccessToken;
            _signedInUsername = username;
            _mustChangePassword = login.MustChangePassword;
            PersonsLoginPasswordBox.Clear();

            if (_mustChangePassword)
            {
                PersonsCurrentPasswordBox.Clear();
                PersonsNewPasswordBox.Clear();
                PersonsConfirmPasswordBox.Clear();
                PersonsPasswordMessageText.Text = "برای ادامه، گذرواژه اولیه را تغییر دهید.";
            }
            else
            {
                PersonsLoginMessageText.Text = string.Empty;
                PersonsMessageText.Text = "ورود موفق بود. مجوزها در هر درخواست توسط سرور بررسی می‌شوند.";
            }
            UpdatePersonsAuthenticationView();
        }
        catch (ApiClientException ex)
        {
            PersonsLoginMessageText.Text = GetIdentityAccessErrorMessage(ex);
            PersonsLoginPasswordBox.Clear();
        }
        catch (HttpRequestException)
        {
            PersonsLoginMessageText.Text = "ارتباط با API برقرار نشد. نشانی سرور و اتصال شبکه را بررسی کنید.";
            PersonsLoginPasswordBox.Clear();
        }
        catch (TaskCanceledException)
        {
            PersonsLoginMessageText.Text = "مهلت ارتباط با API تمام شد. وضعیت سرور را بررسی و دوباره تلاش کنید.";
            PersonsLoginPasswordBox.Clear();
        }
        catch (InvalidDataException)
        {
            PersonsLoginMessageText.Text = "پاسخ API معتبر نبود؛ ورود انجام نشد.";
            PersonsLoginPasswordBox.Clear();
        }
        finally
        {
            PersonsLoginButton.IsEnabled = true;
        }
    }

    private async void PersonsChangePasswordButton_Click(object sender, RoutedEventArgs e)
    {
        var currentPassword = PersonsCurrentPasswordBox.Password;
        var newPassword = PersonsNewPasswordBox.Password;
        var confirmation = PersonsConfirmPasswordBox.Password;
        if (string.IsNullOrWhiteSpace(_accessToken) || !_mustChangePassword)
        {
            PersonsPasswordMessageText.Text = "نشست تغییر گذرواژه معتبر نیست؛ دوباره وارد شوید.";
            return;
        }
        if (newPassword.Length is < 12 or > 128 || newPassword != confirmation ||
            string.Equals(currentPassword, newPassword, StringComparison.Ordinal))
        {
            PersonsPasswordMessageText.Text = "گذرواژه جدید باید ۱۲ تا ۱۲۸ نویسه باشد، با تکرار آن یکسان و با گذرواژه فعلی متفاوت باشد.";
            return;
        }

        PersonsChangePasswordButton.IsEnabled = false;
        PersonsPasswordMessageText.Text = "در حال تغییر گذرواژه...";
        var passwordChanged = false;
        try
        {
            await _identityAccessClient.ChangeOwnPasswordAsync(_accessToken, currentPassword, newPassword);
            passwordChanged = true;
            _accessToken = null;
            _mustChangePassword = false;

            var login = await _identityAccessClient.LoginAsync(_signedInUsername!, newPassword, _clientInstanceId);
            _accessToken = login.AccessToken;
            _mustChangePassword = login.MustChangePassword;
            PersonsCurrentPasswordBox.Clear();
            PersonsNewPasswordBox.Clear();
            PersonsConfirmPasswordBox.Clear();

            PersonsPasswordMessageText.Text = _mustChangePassword
                ? "سرور هنوز تغییر اجباری گذرواژه را اعلام می‌کند؛ عملیات اشخاص مسدود می‌ماند."
                : string.Empty;
            if (!_mustChangePassword)
                PersonsMessageText.Text = "گذرواژه تغییر کرد و ورود مجدد موفق بود.";
            UpdatePersonsAuthenticationView();
        }
        catch (ApiClientException ex)
        {
            PersonsPasswordMessageText.Text = passwordChanged
                ? "گذرواژه تغییر کرد، اما ورود مجدد برقرار نشد. با گذرواژه جدید دوباره وارد شوید."
                : GetIdentityAccessErrorMessage(ex);
            if (passwordChanged)
            {
                _accessToken = null;
                _mustChangePassword = false;
                UpdatePersonsAuthenticationView();
            }
        }
        catch (HttpRequestException)
        {
            PersonsPasswordMessageText.Text = passwordChanged
                ? "گذرواژه تغییر کرد، اما ارتباط برای ورود مجدد قطع شد. با گذرواژه جدید دوباره وارد شوید."
                : "ارتباط با API قطع شد. نتیجه تغییر گذرواژه قابل تأیید نیست.";
            if (passwordChanged)
            {
                _accessToken = null;
                _mustChangePassword = false;
                UpdatePersonsAuthenticationView();
            }
        }
        catch (TaskCanceledException)
        {
            PersonsPasswordMessageText.Text = passwordChanged
                ? "گذرواژه تغییر کرد، اما ورود مجدد به علت پایان مهلت کامل نشد."
                : "مهلت ارتباط با API تمام شد. وضعیت تغییر گذرواژه را با مدیر سیستم بررسی کنید.";
            if (passwordChanged)
            {
                _accessToken = null;
                _mustChangePassword = false;
                UpdatePersonsAuthenticationView();
            }
        }
        finally
        {
            PersonsChangePasswordButton.IsEnabled = true;
        }
    }

    private async void PersonsLogoutButton_Click(object sender, RoutedEventArgs e)
    {
        var token = _accessToken;
        try
        {
            if (!string.IsNullOrWhiteSpace(token))
                await _identityAccessClient.LogoutAsync(token);
        }
        catch (Exception ex) when (ex is ApiClientException or HttpRequestException or TaskCanceledException)
        {
            PersonsMessageText.Text = "خروج از سمت سرور تأیید نشد؛ توکن محلی پاک شد و نشست دیگر در این برنامه استفاده نمی‌شود.";
        }
        finally
        {
            ClearPersonsSession();
            UpdatePersonsAuthenticationView();
        }
    }

    private void ClearPersonsSession()
    {
        _accessToken = null;
        _signedInUsername = null;
        _mustChangePassword = false;
        _pendingQuickRegistration = null;
        _lastResolvedPartyId = null;
        ViewPartyDetailsButton.Visibility = Visibility.Collapsed;
        PersonsCandidates.Clear();
        PersonsSearchResults.Clear();
        PersonsSearchTermBox.Clear();
        PersonsSearchMessageText.Text = string.Empty;
        PersonsCandidatesPanel.Visibility = Visibility.Collapsed;
        PersonsResultPanel.Visibility = Visibility.Collapsed;
        PersonsRetryPanel.Visibility = Visibility.Collapsed;
        PersonsLoginPasswordBox.Clear();
        PersonsCurrentPasswordBox.Clear();
        PersonsNewPasswordBox.Clear();
        PersonsConfirmPasswordBox.Clear();
    }

    private void RegisterNaturalButton_Click(object sender, RoutedEventArgs e)
    {
        if (!TryBuildAddress(NaturalProvinceBox.Text, NaturalCityBox.Text, NaturalPostalCodeBox.Text,
                NaturalAddressLineBox.Text, out var address, out var addressError))
        {
            PersonsMessageText.Text = addressError!;
            return;
        }

        var roles = BuildRoles(NaturalCustomerRoleCheckBox.IsChecked == true, NaturalColleagueRoleCheckBox.IsChecked == true);
        if (roles.Length == 0)
        {
            PersonsMessageText.Text = "حداقل یک نقش تجاری، یعنی مشتری یا همکار، انتخاب کنید.";
            return;
        }
        var workClassification = SelectedTag(NaturalWorkClassificationBox);
        if (!string.IsNullOrEmpty(workClassification) && !roles.Contains("Colleague", StringComparer.Ordinal))
        {
            PersonsMessageText.Text = "طبقه‌بندی شغلی فقط برای شخصی معتبر است که نقش همکار داشته باشد.";
            return;
        }

        var request = new CreateNaturalPartyRequest(
            NaturalGivenNameBox.Text.Trim(), NaturalFamilyNameBox.Text.Trim(), roles,
            NullIfBlank(NaturalNationalIdBox.Text), NullIfBlank(NaturalPrimaryMobileBox.Text),
            NullIfBlank(NaturalAlternateMobileBox.Text), NullIfBlank(NaturalLandlineBox.Text),
            NullIfBlank(NaturalEmailBox.Text), address,
            new PartyCommunicationPreferencesContract(
                NaturalRepairSmsCheckBox.IsChecked == true,
                NaturalReadySmsCheckBox.IsChecked == true,
                NaturalPromotionsSmsCheckBox.IsChecked == true),
            SelectedTag(NaturalAcquaintanceSourceBox) ?? "Unknown",
            NullIfBlank(NaturalInternalNoteBox.Text),
            string.IsNullOrEmpty(workClassification) ? null : workClassification);

        if (string.IsNullOrWhiteSpace(request.GivenName) || string.IsNullOrWhiteSpace(request.FamilyName))
        {
            PersonsMessageText.Text = "نام و نام خانوادگی لازم است.";
            return;
        }

        var quickRequest = new QuickRegisterNaturalPartyRequest(request, NaturalForceNewCheckBox.IsChecked == true);
        _ = BeginQuickRegistrationAsync(true, quickRequest, JsonSerializer.Serialize(quickRequest, PersonsJsonOptions));
    }

    private void RegisterLegalButton_Click(object sender, RoutedEventArgs e)
    {
        if (!TryBuildAddress(LegalProvinceBox.Text, LegalCityBox.Text, LegalPostalCodeBox.Text,
                LegalAddressLineBox.Text, out var address, out var addressError))
        {
            PersonsMessageText.Text = addressError!;
            return;
        }

        var roles = BuildRoles(LegalCustomerRoleCheckBox.IsChecked == true, LegalColleagueRoleCheckBox.IsChecked == true);
        if (roles.Length == 0)
        {
            PersonsMessageText.Text = "حداقل یک نقش تجاری، یعنی مشتری یا همکار، انتخاب کنید.";
            return;
        }

        var request = new CreateLegalPartyRequest(
            LegalNameBox.Text.Trim(), NullIfBlank(LegalNationalIdBox.Text),
            NullIfBlank(LegalEconomicCodeBox.Text), NullIfBlank(LegalResponsiblePersonBox.Text), roles,
            NullIfBlank(LegalPrimaryMobileBox.Text), NullIfBlank(LegalAlternateMobileBox.Text),
            NullIfBlank(LegalLandlineBox.Text), NullIfBlank(LegalEmailBox.Text), address,
            new PartyCommunicationPreferencesContract(
                LegalRepairSmsCheckBox.IsChecked == true,
                LegalReadySmsCheckBox.IsChecked == true,
                LegalPromotionsSmsCheckBox.IsChecked == true),
            SelectedTag(LegalAcquaintanceSourceBox) ?? "Unknown",
            NullIfBlank(LegalInternalNoteBox.Text));

        if (string.IsNullOrWhiteSpace(request.LegalName))
        {
            PersonsMessageText.Text = "نام شرکت لازم است.";
            return;
        }

        var quickRequest = new QuickRegisterLegalPartyRequest(request, LegalForceNewCheckBox.IsChecked == true);
        _ = BeginQuickRegistrationAsync(false, quickRequest, JsonSerializer.Serialize(quickRequest, PersonsJsonOptions));
    }

    private async Task BeginQuickRegistrationAsync(bool isNatural, object request, string fingerprint)
    {
        if (string.IsNullOrWhiteSpace(_accessToken) || _mustChangePassword)
        {
            PersonsMessageText.Text = "ابتدا وارد نشست معتبر شوید.";
            return;
        }

        if (_pendingQuickRegistration is null)
            _pendingQuickRegistration = new PendingQuickRegistration(isNatural, request, fingerprint, Guid.CreateVersion7());
        else if (_pendingQuickRegistration.IsNatural != isNatural ||
                 !string.Equals(_pendingQuickRegistration.PayloadFingerprint, fingerprint, StringComparison.Ordinal))
        {
            PersonsMessageText.Text = "یک درخواست با نتیجه نامشخص باز است. ابتدا همان درخواست را با شناسه قبلی تکرار کنید تا از ثبت تکراری جلوگیری شود.";
            PersonsRetryPanel.Visibility = Visibility.Visible;
            return;
        }

        await SendPendingQuickRegistrationAsync();
    }

    private async void PersonsRetryButton_Click(object sender, RoutedEventArgs e) =>
        await SendPendingQuickRegistrationAsync();

    private async void ConfirmDistinctPartyButton_Click(object sender, RoutedEventArgs e)
    {
        var pending = _pendingQuickRegistration;
        if (pending is null) return;

        if (pending.IsNatural)
        {
            var request = ((QuickRegisterNaturalPartyRequest)pending.Request) with { ForceNew = true, ConfirmDistinctParty = true };
            NaturalForceNewCheckBox.IsChecked = true;
            _pendingQuickRegistration = pending with
            {
                Request = request,
                PayloadFingerprint = JsonSerializer.Serialize(request, PersonsJsonOptions)
            };
        }
        else
        {
            var request = ((QuickRegisterLegalPartyRequest)pending.Request) with { ForceNew = true, ConfirmDistinctParty = true };
            LegalForceNewCheckBox.IsChecked = true;
            _pendingQuickRegistration = pending with
            {
                Request = request,
                PayloadFingerprint = JsonSerializer.Serialize(request, PersonsJsonOptions)
            };
        }

        await SendPendingQuickRegistrationAsync();
    }

    private async void SelectPersonCandidateButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement element ||
            element.Tag is not PartyQuickRegistrationCandidateContract candidate ||
            _pendingQuickRegistration is null)
            return;

        var pending = _pendingQuickRegistration;
        if (pending is null) return;
        if (!candidate.PartyIsActive || candidate.IsMerged || !candidate.HasActiveMobile)
        {
            PersonsResultText.Text = candidate.IsMerged
                ? "این سابقه ادغام‌شده است و انتخاب آن مجاز نیست؛ مقصد اصلی را از اطلاعات نمایش‌داده‌شده بررسی کنید."
                : "این شخص فعال یا دارای شماره موبایل فعال نیست و قابل انتخاب نیست.";
            return;
        }
        if (pending.IsNatural)
        {
            var request = ((QuickRegisterNaturalPartyRequest)pending.Request) with
            {
                ForceNew = false,
                ConfirmDistinctParty = false
            };
            NaturalForceNewCheckBox.IsChecked = false;
            _pendingQuickRegistration = pending with
            {
                Request = request,
                PayloadFingerprint = JsonSerializer.Serialize(request, PersonsJsonOptions),
                SelectedPartyId = candidate.PartyId
            };
        }
        else
        {
            var request = ((QuickRegisterLegalPartyRequest)pending.Request) with
            {
                ForceNew = false,
                ConfirmDistinctParty = false
            };
            LegalForceNewCheckBox.IsChecked = false;
            _pendingQuickRegistration = pending with
            {
                Request = request,
                PayloadFingerprint = JsonSerializer.Serialize(request, PersonsJsonOptions),
                SelectedPartyId = candidate.PartyId
            };
        }
        await SendPendingQuickRegistrationAsync();
    }

    private async Task SendPendingQuickRegistrationAsync()
    {
        var pending = _pendingQuickRegistration;
        if (pending is null || string.IsNullOrWhiteSpace(_accessToken))
        {
            PersonsMessageText.Text = "درخواست معلق یا نشست معتبر وجود ندارد.";
            return;
        }

        PersonsResultPanel.Visibility = Visibility.Visible;
        PersonsCandidatesPanel.Visibility = Visibility.Collapsed;
        ConfirmDistinctPartyButton.Visibility = Visibility.Collapsed;
        PersonsRetryPanel.Visibility = Visibility.Collapsed;
        PersonsCandidates.Clear();
        PersonsResultText.Text = "در حال ارسال درخواست به سرور...";
        PersonsPartyIdText.Text = string.Empty;
        _lastResolvedPartyId = null;
        ViewPartyDetailsButton.Visibility = Visibility.Collapsed;
        PersonsRetryButton.IsEnabled = false;
        RegisterNaturalButton.IsEnabled = false;
        RegisterLegalButton.IsEnabled = false;

        try
        {
            PartyQuickRegistrationResponse result;
            if (pending.IsNatural)
            {
                var request = ((QuickRegisterNaturalPartyRequest)pending.Request) with
                {
                    SelectedPartyId = pending.SelectedPartyId
                };
                result = await _personsApiClient.QuickRegisterNaturalAsync(_accessToken, pending.OperationId, request);
            }
            else
            {
                var request = ((QuickRegisterLegalPartyRequest)pending.Request) with
                {
                    SelectedPartyId = pending.SelectedPartyId
                };
                result = await _personsApiClient.QuickRegisterLegalAsync(_accessToken, pending.OperationId, request);
            }

            switch (result.Outcome)
            {
                case "SelectionRequired":
                    PersonsResultText.Text = "موارد مشابه پیدا شدند. یکی را انتخاب کنید یا پس از بررسی، ساخت شخص مستقل را صریحاً تأیید کنید.";
                    PersonsCandidatesPanel.Visibility = Visibility.Visible;
                    ConfirmDistinctPartyButton.Visibility = Visibility.Visible;
                    foreach (var candidate in result.Candidates)
                        PersonsCandidates.Add(candidate);
                    break;
                case "Created":
                    PersonsResultText.Text = "شخص جدید توسط سرور ثبت شد.";
                    SetResolvedPartyId(result.PartyId);
                    CompletePendingRegistration();
                    break;
                case "ExistingPartyMatched":
                    PersonsResultText.Text = "شخص موجود شناسایی شد و نقش‌های انتخاب‌شده به همان هویت افزوده شدند.";
                    SetResolvedPartyId(result.PartyId);
                    CompletePendingRegistration();
                    break;
                case "Replayed":
                    PersonsResultText.Text = "نتیجه قبلی همین عملیات از سرور دریافت شد؛ ثبت تکراری انجام نشد.";
                    SetResolvedPartyId(result.PartyId);
                    CompletePendingRegistration();
                    break;
                default:
                    PersonsResultText.Text = "سرور نتیجه ناشناخته برگرداند. شناسه عملیات حفظ شده است.";
                    PersonsRetryPanel.Visibility = Visibility.Visible;
                    break;
            }
        }
        catch (ApiClientException ex)
        {
            PersonsResultText.Text = GetPersonsErrorMessage(ex);
            if (ex.StatusCode == HttpStatusCode.Unauthorized)
            {
                ClearPersonsSession();
                UpdatePersonsAuthenticationView();
            }
            else
            {
                if (ex.StatusCode is HttpStatusCode.Conflict or HttpStatusCode.UnprocessableEntity)
                    _pendingQuickRegistration = null;
                PersonsRetryPanel.Visibility = _pendingQuickRegistration is null ? Visibility.Collapsed : Visibility.Visible;
            }
        }
        catch (HttpRequestException)
        {
            PersonsResultText.Text = "پاسخ سرور دریافت نشد. برای جلوگیری از ایجاد رکورد تکراری، فقط با همان شناسه عملیات تلاش مجدد کنید.";
            PersonsRetryPanel.Visibility = Visibility.Visible;
        }
        catch (TaskCanceledException)
        {
            PersonsResultText.Text = "مهلت پاسخ‌گویی سرور تمام شد. نتیجه قطعی نیست؛ فقط با همان شناسه عملیات تلاش مجدد کنید.";
            PersonsRetryPanel.Visibility = Visibility.Visible;
        }
        catch (InvalidDataException)
        {
            PersonsResultText.Text = "پاسخ سرور معتبر نبود. نتیجه قطعی نیست؛ درخواست را با همان شناسه تکرار کنید.";
            PersonsRetryPanel.Visibility = Visibility.Visible;
        }
        finally
        {
            PersonsRetryButton.IsEnabled = true;
            RegisterNaturalButton.IsEnabled = true;
            RegisterLegalButton.IsEnabled = true;
        }
    }

    private void SetResolvedPartyId(string? value)
    {
        if (!Guid.TryParse(value, out var partyId) || partyId == Guid.Empty)
        {
            _lastResolvedPartyId = null;
            PersonsPartyIdText.Text = "شناسه شخص از پاسخ سرور معتبر نبود.";
            ViewPartyDetailsButton.Visibility = Visibility.Collapsed;
            return;
        }

        _lastResolvedPartyId = partyId.ToString("D");
        PersonsPartyIdText.Text = $"PartyId: {_lastResolvedPartyId}";
        ViewPartyDetailsButton.Visibility = Visibility.Visible;
    }

    private async void ViewPartyDetailsButton_Click(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_accessToken) || string.IsNullOrWhiteSpace(_lastResolvedPartyId))
        {
            PersonsResultText.Text = "نشست معتبر یا PartyId در دسترس نیست.";
            return;
        }

        ViewPartyDetailsButton.IsEnabled = false;
        PersonsResultText.Text = "در حال دریافت جزئیات پوشانده‌شده از سرور...";
        try
        {
            var party = await _personsApiClient.GetPartyAsync(_accessToken, _lastResolvedPartyId, includeInactive: _includeInactivePartyRows);
            var contactLines = party.Contacts.Select(contact => $"{contact.Kind}: {contact.Value}").ToArray();
            var addressLine = party.PrimaryAddress is null
                ? "نشانی: ثبت نشده"
                : $"نشانی: {party.PrimaryAddress.Province}، {party.PrimaryAddress.City}، کدپستی {party.PrimaryAddress.PostalCode}، {party.PrimaryAddress.AddressLine}";
            var sensitiveLine = party.SensitiveFieldsIncluded
                ? "هشدار: پاسخ سرور شامل فیلدهای حساس است."
                : "حالت نمایش: اطلاعات حساس پوشانده یا حذف شده‌اند.";

            PersonsResultText.Text = string.Join(Environment.NewLine, new[]
            {
                $"نام: {party.DisplayName}",
                $"نوع: {(party.PartyType == "NaturalPerson" ? "حقیقی" : "حقوقی")}",
                $"نقش‌ها: {string.Join("، ", party.Roles)}",
                $"شناسه ملی: {party.NationalIdentifier ?? "—"}",
                $"مسئول: {party.ResponsiblePersonName ?? "—"}",
                addressLine,
                contactLines.Length == 0 ? "راه ارتباطی: ثبت نشده" : string.Join(Environment.NewLine, contactLines),
                sensitiveLine
            });
        }
        catch (ApiClientException ex)
        {
            PersonsResultText.Text = ex.StatusCode == HttpStatusCode.Forbidden
                ? "حساب فعلی مجوز persons.read برای مشاهده جزئیات این شخص را ندارد."
                : GetPersonsErrorMessage(ex);
            if (ex.StatusCode == HttpStatusCode.Unauthorized)
            {
                ClearPersonsSession();
                UpdatePersonsAuthenticationView();
            }
        }
        catch (HttpRequestException)
        {
            PersonsResultText.Text = "ارتباط با سرور برای دریافت جزئیات برقرار نشد.";
        }
        catch (TaskCanceledException)
        {
            PersonsResultText.Text = "مهلت دریافت جزئیات از سرور تمام شد.";
        }
        catch (InvalidDataException)
        {
            PersonsResultText.Text = "پاسخ جزئیات اشخاص از سرور معتبر نبود.";
        }
        finally
        {
            ViewPartyDetailsButton.IsEnabled = true;
        }
    }

    private void BindLoadedParty(PartyResponse party)
    {
        _loadedParty = party;
        PersonsPartyStatusText.Text = party.IsActive ? "وضعیت شخص: فعال" : "وضعیت شخص: غیرفعال";
        SetPartyActiveButton.Content = party.IsActive ? "غیرفعال‌سازی شخص" : "فعال‌سازی شخص";
        PersonsPartyReasonBox.Clear();
        PersonsContactRows.Clear();
        foreach (var contact in party.Contacts)
            PersonsContactRows.Add(contact);

        var address = party.PrimaryAddress;
        PersonsAddressSummaryText.Text = address is null
            ? "نشانی فعالی یا غیرفعالی برای این شخص ثبت نشده است."
            : $"نشانی {(address.IsActive ? "فعال" : "غیرفعال")}: {address.Province}، {address.City} · کدپستی {address.PostalCode} (بخش‌های حساس پوشانده شده‌اند)";
        PersonsAddressManagementPanel.Visibility = address is null ? Visibility.Collapsed : Visibility.Visible;
        PersonsAddressCountryBox.Text = "IR";
        PersonsAddressProvinceBox.Clear();
        PersonsAddressCityBox.Clear();
        PersonsAddressPostalCodeBox.Clear();
        PersonsAddressLineBox.Clear();
        PersonsAddressReasonBox.Clear();
        PersonsContactNewValueBox.Clear();
        PersonsContactReasonBox.Clear();
        PersonsDetailsOperationMessageText.Text = string.Empty;
        PersonsDetailsManagementPanel.Visibility = Visibility.Visible;
        PersonsHistoryItems.Clear();
        _personsHistoryCursor = null;
        LoadOlderPersonsHistoryButton.IsEnabled = false;
        PersonsHistoryMessageText.Text = "برای مشاهده تاریخچه تغییرات، دکمه دریافت تاریخچه را انتخاب کنید.";
    }

    private async Task RefreshLoadedPartyAsync()
    {
        if (string.IsNullOrWhiteSpace(_accessToken) || string.IsNullOrWhiteSpace(_lastResolvedPartyId))
            return;

        var party = await _personsApiClient.GetPartyAsync(
            _accessToken, _lastResolvedPartyId, includeInactive: _includeInactivePartyRows);
        BindLoadedParty(party);
    }

    private async void ToggleInactivePartyRowsButton_Click(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_accessToken) || string.IsNullOrWhiteSpace(_lastResolvedPartyId))
            return;
        var requested = !_includeInactivePartyRows;
        ToggleInactivePartyRowsButton.IsEnabled = false;
        try
        {
            var party = await _personsApiClient.GetPartyAsync(
                _accessToken, _lastResolvedPartyId, includeInactive: requested);
            _includeInactivePartyRows = requested;
            ToggleInactivePartyRowsButton.Content = requested
                ? "پنهان‌کردن رکوردهای غیرفعال"
                : "نمایش رکوردهای غیرفعال";
            BindLoadedParty(party);
            PersonsDetailsOperationMessageText.Text = requested
                ? "رکوردهای غیرفعال با مجوز به‌روزرسانی بارگذاری شدند."
                : "فقط رکوردهای فعال نمایش داده می‌شوند.";
        }
        catch (ApiClientException ex)
        {
            PersonsDetailsOperationMessageText.Text = GetPersonsLifecycleErrorMessage(ex);
        }
        catch (HttpRequestException)
        {
            PersonsDetailsOperationMessageText.Text = "ارتباط با API برقرار نشد.";
        }
        catch (TaskCanceledException)
        {
            PersonsDetailsOperationMessageText.Text = "مهلت دریافت اطلاعات تمام شد.";
        }
        finally { ToggleInactivePartyRowsButton.IsEnabled = true; }
    }

    private async void SetPartyActiveButton_Click(object sender, RoutedEventArgs e)
    {
        if (_loadedParty is null || !TryGetChangeReason(PersonsPartyReasonBox.Text, out var reason))
            return;
        var nextState = !_loadedParty.IsActive;
        if (MessageBox.Show(nextState ? "شخص دوباره فعال شود؟" : "شخص غیرفعال شود؟",
                "تأیید تغییر وضعیت شخص", MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes)
            return;
        SetPartyActiveButton.IsEnabled = false;
        try
        {
            await _personsApiClient.SetPartyActiveAsync(_accessToken!, _loadedParty.PartyId,
                nextState, _loadedParty.RowVersion, reason);
            _includeInactivePartyRows = true;
            ToggleInactivePartyRowsButton.Content = "پنهان‌کردن رکوردهای غیرفعال";
            PersonsDetailsOperationMessageText.Text = nextState ? "شخص فعال شد." : "شخص غیرفعال شد.";
            await RefreshLoadedPartyAsync();
            await LoadPersonsHistoryAsync(reset: true);
        }
        catch (ApiClientException ex) { PersonsDetailsOperationMessageText.Text = GetPersonsLifecycleErrorMessage(ex); }
        catch (HttpRequestException) { PersonsDetailsOperationMessageText.Text = "ارتباط با API قطع شد؛ وضعیت را دوباره بارگذاری کنید."; }
        catch (TaskCanceledException) { PersonsDetailsOperationMessageText.Text = "مهلت پاسخ تمام شد؛ نتیجه قطعی نیست. وضعیت را دوباره بررسی کنید."; }
        catch (InvalidDataException) { PersonsDetailsOperationMessageText.Text = "پاسخ API معتبر نبود."; }
        finally { SetPartyActiveButton.IsEnabled = true; }
    }

    private async void ReactivateSelectedContactButton_Click(object sender, RoutedEventArgs e)
    {
        if (_loadedParty is null || !_loadedParty.IsActive ||
            !TryGetSelectedContact(out var contact) || contact.IsActive ||
            !TryGetChangeReason(PersonsContactReasonBox.Text, out var reason))
            return;
        ReactivateSelectedContactButton.IsEnabled = false;
        try
        {
            await _personsApiClient.SetContactPointActiveAsync(_accessToken!, contact.ContactPointId,
                true, contact.RowVersion, reason);
            PersonsDetailsOperationMessageText.Text = "راه ارتباطی دوباره فعال شد.";
            await RefreshLoadedPartyAsync();
            await LoadPersonsHistoryAsync(reset: true);
        }
        catch (ApiClientException ex) { PersonsDetailsOperationMessageText.Text = GetPersonsLifecycleErrorMessage(ex); }
        catch (HttpRequestException) { PersonsDetailsOperationMessageText.Text = "ارتباط با API قطع شد؛ وضعیت را دوباره بارگذاری کنید."; }
        catch (TaskCanceledException) { PersonsDetailsOperationMessageText.Text = "مهلت پاسخ تمام شد؛ نتیجه قطعی نیست."; }
        finally { ReactivateSelectedContactButton.IsEnabled = true; }
    }

    private async void ReactivatePartyAddressButton_Click(object sender, RoutedEventArgs e)
    {
        if (_loadedParty is null || !_loadedParty.IsActive ||
            _loadedParty.PrimaryAddress is not { IsActive: false } address ||
            !TryGetChangeReason(PersonsAddressReasonBox.Text, out var reason))
            return;
        ReactivatePartyAddressButton.IsEnabled = false;
        try
        {
            await _personsApiClient.SetAddressActiveAsync(_accessToken!, address.AddressId,
                true, address.RowVersion, reason);
            PersonsDetailsOperationMessageText.Text = "نشانی دوباره فعال شد.";
            await RefreshLoadedPartyAsync();
            await LoadPersonsHistoryAsync(reset: true);
        }
        catch (ApiClientException ex) { PersonsDetailsOperationMessageText.Text = GetPersonsLifecycleErrorMessage(ex); }
        catch (HttpRequestException) { PersonsDetailsOperationMessageText.Text = "ارتباط با API قطع شد؛ وضعیت را دوباره بارگذاری کنید."; }
        catch (TaskCanceledException) { PersonsDetailsOperationMessageText.Text = "مهلت پاسخ تمام شد؛ نتیجه قطعی نیست."; }
        finally { ReactivatePartyAddressButton.IsEnabled = true; }
    }

    private async void UpdateSelectedContactButton_Click(object sender, RoutedEventArgs e)
    {
        if (!TryGetSelectedContact(out var contact) || !TryGetChangeReason(PersonsContactReasonBox.Text, out var reason))
            return;
        var replacement = PersonsContactNewValueBox.Text.Trim();
        if (replacement.Length == 0 || replacement.Length > 256)
        {
            PersonsDetailsOperationMessageText.Text = "مقدار جدید راه ارتباطی را وارد کنید (حداکثر ۲۵۶ نویسه). مقدار پوشانده‌شده قبلی عمداً در فرم ویرایش قرار نمی‌گیرد.";
            return;
        }

        UpdateSelectedContactButton.IsEnabled = false;
        try
        {
            await _personsApiClient.UpdateContactPointAsync(
                _accessToken!, contact.ContactPointId, replacement, contact.RowVersion, reason);
            PersonsDetailsOperationMessageText.Text = "تغییر راه ارتباطی توسط سرور ثبت شد.";
            await RefreshLoadedPartyAsync();
            await LoadPersonsHistoryAsync(reset: true);
        }
        catch (ApiClientException ex) { PersonsDetailsOperationMessageText.Text = GetPersonsLifecycleErrorMessage(ex); }
        catch (HttpRequestException) { PersonsDetailsOperationMessageText.Text = "ارتباط با API قطع شد؛ نتیجه عملیات را با بارگذاری مجدد جزئیات بررسی کنید."; }
        catch (TaskCanceledException) { PersonsDetailsOperationMessageText.Text = "مهلت پاسخ تمام شد؛ نتیجه عملیات قطعی نیست. ابتدا جزئیات را دوباره بارگذاری کنید."; }
        catch (InvalidDataException) { PersonsDetailsOperationMessageText.Text = "پاسخ جدید اشخاص معتبر نبود؛ داده‌ای در رابط به‌روزرسانی نشد."; }
        finally { UpdateSelectedContactButton.IsEnabled = true; }
    }

    private async void DeactivateSelectedContactButton_Click(object sender, RoutedEventArgs e)
    {
        if (!TryGetSelectedContact(out var contact) || !TryGetChangeReason(PersonsContactReasonBox.Text, out var reason))
            return;
        if (MessageBox.Show("راه ارتباطی انتخاب‌شده غیرفعال شود؟ این تغییر در تاریخچه ثبت خواهد شد.",
                "تأیید غیرفعال‌سازی", MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes)
            return;

        DeactivateSelectedContactButton.IsEnabled = false;
        try
        {
            await _personsApiClient.SetContactPointActiveAsync(
                _accessToken!, contact.ContactPointId, false, contact.RowVersion, reason);
            PersonsDetailsOperationMessageText.Text = "راه ارتباطی غیرفعال شد.";
            await RefreshLoadedPartyAsync();
            await LoadPersonsHistoryAsync(reset: true);
        }
        catch (ApiClientException ex) { PersonsDetailsOperationMessageText.Text = GetPersonsLifecycleErrorMessage(ex); }
        catch (HttpRequestException) { PersonsDetailsOperationMessageText.Text = "ارتباط با API قطع شد؛ وضعیت را با بارگذاری مجدد بررسی کنید."; }
        catch (TaskCanceledException) { PersonsDetailsOperationMessageText.Text = "مهلت پاسخ تمام شد؛ وضعیت عملیات قطعی نیست. جزئیات را دوباره بارگذاری کنید."; }
        catch (InvalidDataException) { PersonsDetailsOperationMessageText.Text = "پاسخ API معتبر نبود."; }
        finally { DeactivateSelectedContactButton.IsEnabled = true; }
    }

    private async void UpdatePartyAddressButton_Click(object sender, RoutedEventArgs e)
    {
        if (_loadedParty?.PrimaryAddress is not { } address ||
            !TryGetChangeReason(PersonsAddressReasonBox.Text, out var reason))
            return;

        var province = PersonsAddressProvinceBox.Text.Trim();
        var city = PersonsAddressCityBox.Text.Trim();
        var postalCode = PersonsAddressPostalCodeBox.Text.Trim();
        var addressLine = PersonsAddressLineBox.Text.Trim();
        if (province.Length is < 1 or > 100 || city.Length is < 1 or > 100 ||
            postalCode.Length is < 1 or > 20 || addressLine.Length is < 1 or > 1000)
        {
            PersonsDetailsOperationMessageText.Text = "برای ویرایش نشانی، استان، شهر، کدپستی و نشانی کامل را با طول مجاز وارد کنید. اطلاعات پوشانده‌شده قبلی عمداً در فرم قرار نمی‌گیرد.";
            return;
        }

        UpdatePartyAddressButton.IsEnabled = false;
        try
        {
            await _personsApiClient.UpdateAddressAsync(
                _accessToken!, address.AddressId, "IR", province, city, postalCode, addressLine,
                address.RowVersion, reason);
            PersonsDetailsOperationMessageText.Text = "نشانی توسط سرور به‌روزرسانی شد.";
            await RefreshLoadedPartyAsync();
            await LoadPersonsHistoryAsync(reset: true);
        }
        catch (ApiClientException ex) { PersonsDetailsOperationMessageText.Text = GetPersonsLifecycleErrorMessage(ex); }
        catch (HttpRequestException) { PersonsDetailsOperationMessageText.Text = "ارتباط با API قطع شد؛ نتیجه عملیات را با بارگذاری مجدد بررسی کنید."; }
        catch (TaskCanceledException) { PersonsDetailsOperationMessageText.Text = "مهلت پاسخ تمام شد؛ نتیجه قطعی نیست. جزئیات را دوباره بارگذاری کنید."; }
        catch (InvalidDataException) { PersonsDetailsOperationMessageText.Text = "پاسخ API معتبر نبود."; }
        finally { UpdatePartyAddressButton.IsEnabled = true; }
    }

    private async void DeactivatePartyAddressButton_Click(object sender, RoutedEventArgs e)
    {
        if (_loadedParty?.PrimaryAddress is not { } address ||
            !TryGetChangeReason(PersonsAddressReasonBox.Text, out var reason))
            return;
        if (MessageBox.Show("نشانی فعال این شخص غیرفعال شود؟ این تغییر در تاریخچه ثبت خواهد شد.",
                "تأیید غیرفعال‌سازی نشانی", MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes)
            return;

        DeactivatePartyAddressButton.IsEnabled = false;
        try
        {
            await _personsApiClient.SetAddressActiveAsync(
                _accessToken!, address.AddressId, false, address.RowVersion, reason);
            PersonsDetailsOperationMessageText.Text = "نشانی غیرفعال شد.";
            await RefreshLoadedPartyAsync();
            await LoadPersonsHistoryAsync(reset: true);
        }
        catch (ApiClientException ex) { PersonsDetailsOperationMessageText.Text = GetPersonsLifecycleErrorMessage(ex); }
        catch (HttpRequestException) { PersonsDetailsOperationMessageText.Text = "ارتباط با API قطع شد؛ وضعیت را با بارگذاری مجدد بررسی کنید."; }
        catch (TaskCanceledException) { PersonsDetailsOperationMessageText.Text = "مهلت پاسخ تمام شد؛ وضعیت عملیات قطعی نیست. جزئیات را دوباره بارگذاری کنید."; }
        catch (InvalidDataException) { PersonsDetailsOperationMessageText.Text = "پاسخ API معتبر نبود."; }
        finally { DeactivatePartyAddressButton.IsEnabled = true; }
    }

    private async void LoadPersonsHistoryButton_Click(object sender, RoutedEventArgs e) =>
        await LoadPersonsHistoryAsync(reset: true);

    private async void LoadOlderPersonsHistoryButton_Click(object sender, RoutedEventArgs e) =>
        await LoadPersonsHistoryAsync(reset: false);

    private async Task LoadPersonsHistoryAsync(bool reset)
    {
        if (string.IsNullOrWhiteSpace(_accessToken) || string.IsNullOrWhiteSpace(_lastResolvedPartyId))
        {
            PersonsHistoryMessageText.Text = "ابتدا یک شخص را انتخاب و جزئیات آن را دریافت کنید.";
            return;
        }

        var cursor = reset ? null : _personsHistoryCursor;
        if (!reset && cursor is null)
        {
            PersonsHistoryMessageText.Text = "صفحه قدیمی‌تری در دسترس نیست.";
            return;
        }

        LoadPersonsHistoryButton.IsEnabled = false;
        LoadOlderPersonsHistoryButton.IsEnabled = false;
        PersonsHistoryMessageText.Text = "در حال دریافت تاریخچه تغییرات...";
        if (reset)
        {
            PersonsHistoryItems.Clear();
            _personsHistoryCursor = null;
        }

        try
        {
            var page = await _personsApiClient.GetHistoryAsync(_accessToken, _lastResolvedPartyId, 50, cursor);
            foreach (var item in page.Items)
            {
                PersonsHistoryItems.Add(new PersonsHistoryDisplayItem(
                    item.OccurredAtUtc.ToLocalTime().ToString("yyyy-MM-dd HH:mm"),
                    item.EntityType, item.ChangeType, item.RowVersion,
                    item.Reason, item.ActorId));
            }
            _personsHistoryCursor = page.NextCursor;
            PersonsHistoryMessageText.Text = page.Items.Count == 0
                ? (reset ? "برای این شخص سابقه‌ای ثبت نشده است." : "سابقه قدیمی‌تری وجود ندارد.")
                : $"{PersonsHistoryItems.Count} رخداد بارگذاری شده است. فقط فراداده و علت تغییر نمایش داده می‌شود؛ Snapshotها در رابط نمایش داده نمی‌شوند.";
            LoadOlderPersonsHistoryButton.IsEnabled = _personsHistoryCursor is not null;
        }
        catch (ApiClientException ex)
        {
            PersonsHistoryMessageText.Text = ex.StatusCode == HttpStatusCode.Forbidden
                ? "حساب فعلی مجوز persons.sensitive.read لازم برای مشاهده تاریخچه را ندارد."
                : GetPersonsLifecycleErrorMessage(ex);
        }
        catch (HttpRequestException) { PersonsHistoryMessageText.Text = "ارتباط با API برای دریافت تاریخچه برقرار نشد."; }
        catch (TaskCanceledException) { PersonsHistoryMessageText.Text = "مهلت دریافت تاریخچه تمام شد."; }
        catch (InvalidDataException) { PersonsHistoryMessageText.Text = "پاسخ تاریخچه معتبر نبود."; }
        finally
        {
            LoadPersonsHistoryButton.IsEnabled = true;
            if (_personsHistoryCursor is null) LoadOlderPersonsHistoryButton.IsEnabled = false;
        }
    }

    private bool TryGetSelectedContact(out PartyContactContract contact)
    {
        contact = null!;
        if (PersonsContactsGrid.SelectedItem is not PartyContactContract selected)
        {
            PersonsDetailsOperationMessageText.Text = "ابتدا یک راه ارتباطی را از فهرست انتخاب کنید.";
            return false;
        }
        contact = selected;
        return true;
    }

    private bool TryGetChangeReason(string value, out string reason)
    {
        reason = value.Trim();
        if (reason.Length is < 3 or > 500)
        {
            PersonsDetailsOperationMessageText.Text = "ثبت دلیل تغییر الزامی است و باید بین ۳ تا ۵۰۰ نویسه باشد.";
            return false;
        }
        return true;
    }

    private static string GetPersonsLifecycleErrorMessage(ApiClientException exception)
    {
        if (exception.StatusCode == HttpStatusCode.Forbidden)
            return "حساب فعلی مجوز لازم برای ویرایش، غیرفعال‌سازی یا مشاهده تاریخچه را ندارد.";
        if (exception.StatusCode == HttpStatusCode.Unauthorized)
            return "نشست معتبر نیست؛ دوباره وارد شوید.";
        if (exception.StatusCode == HttpStatusCode.Conflict)
            return "نسخه داده تغییر کرده یا شخص غیرفعال/ادغام شده است. جزئیات را دوباره بارگذاری و عملیات را با نسخه تازه تکرار کنید.";
        if (exception.StatusCode == HttpStatusCode.NotFound)
            return "رکورد پیدا نشد یا API چرخه‌عمر در پیکربندی سرور فعال نیست.";
        if (exception.StatusCode == HttpStatusCode.ServiceUnavailable)
            return "سرویس اشخاص در حال حاضر آماده نیست.";
        if (exception.StatusCode == HttpStatusCode.BadRequest)
            return "درخواست یا دلیل تغییر با قواعد سرور سازگار نیست.";
        return $"عملیات انجام نشد (HTTP {(int)exception.StatusCode}). شناسه درخواست: {exception.RequestId ?? "در دسترس نیست"}";
    }

    public sealed record PersonsHistoryDisplayItem(
        string OccurredAt, string EntityType, string ChangeType, long RowVersion,
        string Reason, string ActorId);

    private void CompletePendingRegistration()
    {
        _pendingQuickRegistration = null;
        PersonsCandidates.Clear();
        PersonsCandidatesPanel.Visibility = Visibility.Collapsed;
        PersonsRetryPanel.Visibility = Visibility.Collapsed;
        PersonsMessageText.Text = "پاسخ ثبت یا تطبیق از سرور دریافت شد.";
        NaturalForceNewCheckBox.IsChecked = false;
        LegalForceNewCheckBox.IsChecked = false;
        ConfirmDistinctPartyButton.Visibility = Visibility.Collapsed;
    }

    private static string GetPersonsErrorMessage(ApiClientException exception)
    {
        if (exception.StatusCode == HttpStatusCode.ServiceUnavailable &&
            string.Equals(exception.ErrorCode, "persons_write_api_disabled", StringComparison.Ordinal))
            return "ثبت اشخاص در تنظیمات سرور فعال نشده است (HTTP 503). هیچ رکوردی ایجاد نشده؛ فعال‌سازی باید پس از عبور از گیت G1 انجام شود.";
        if (exception.StatusCode == HttpStatusCode.Forbidden)
            return "حساب فعلی مجوزهای persons.read و persons.create لازم برای ثبت سریع را ندارد.";
        if (exception.StatusCode == HttpStatusCode.Unauthorized)
            return "نشست احراز هویت منقضی یا نامعتبر شده است؛ دوباره وارد شوید.";
        if (exception.StatusCode == HttpStatusCode.Conflict)
            return "سرور درخواست را به دلیل تعارض کلید عملیات، شناسه تکراری یا نامعتبر بودن انتخاب رد کرد.";
        if (exception.StatusCode == HttpStatusCode.UnprocessableEntity)
            return "اطلاعات ورودی با قواعد ثبت اشخاص سازگار نیست. موارد را بررسی کنید.";
        return $"ثبت از سمت سرور انجام نشد (HTTP {(int)exception.StatusCode}). شناسه درخواست: {exception.RequestId ?? "در دسترس نیست"}";
    }

    private static string GetPersonsApiErrorMessage(ApiClientException exception) => exception.ErrorCode switch
    {
        "persons_search_api_disabled" => "جست‌وجوی اشخاص هنوز توسط مدیر سرور فعال نشده است.",
        "persons_search_rate_limited" => "تعداد جست‌وجوها به حد مجاز رسیده است؛ کمی بعد دوباره تلاش کنید.",
        "persons_search_actor_locked" => "جست‌وجوی این حساب موقتاً به دلیل رخداد امنیتی متوقف شده است؛ با مدیر سیستم تماس بگیرید.",
        _ when exception.StatusCode == HttpStatusCode.Forbidden => "حساب شما مجوز جست‌وجوی سراسری اشخاص را ندارد.",
        _ when exception.StatusCode == HttpStatusCode.Unauthorized => "نشست شما معتبر نیست؛ دوباره وارد شوید.",
        _ when exception.StatusCode == HttpStatusCode.TooManyRequests => "محدودیت تعداد درخواست جست‌وجو اعمال شده است.",
        _ => $"جست‌وجو انجام نشد (HTTP {(int)exception.StatusCode}). شناسه پیگیری: {exception.RequestId ?? "ثبت‌نشده"}"
    };

    private static string GetIdentityAccessErrorMessage(ApiClientException exception)
    {
        if (exception.StatusCode == HttpStatusCode.ServiceUnavailable) return "IdentityAccess روی سرور آماده یا فعال نیست (HTTP 503).";
        if (exception.StatusCode == HttpStatusCode.Unauthorized) return "نام کاربری یا گذرواژه معتبر نیست.";
        if (exception.StatusCode == HttpStatusCode.TooManyRequests) return "تعداد تلاش‌ها زیاد است؛ کمی بعد دوباره تلاش کنید.";
        if (exception.StatusCode == HttpStatusCode.Conflict) return "ظرفیت نشست‌های هم‌زمان تکمیل شده است.";
        if (exception.StatusCode == HttpStatusCode.Forbidden) return "این نشست تا انجام تغییر گذرواژه اجازه ادامه ندارد.";
        return $"ورود انجام نشد (HTTP {(int)exception.StatusCode}). شناسه درخواست: {exception.RequestId ?? "در دسترس نیست"}";
    }

    private static string[] BuildRoles(bool customer, bool colleague)
    {
        var roles = new List<string>(2);
        if (customer) roles.Add("Customer");
        if (colleague) roles.Add("Colleague");
        return roles.ToArray();
    }

    private static string? SelectedTag(ComboBox comboBox) =>
        (comboBox.SelectedItem as ComboBoxItem)?.Tag?.ToString();

    private static string? NullIfBlank(string? value) =>
        string.IsNullOrWhiteSpace(value) ? null : value.Trim();

    private static bool TryBuildAddress(
        string provinceText, string cityText, string postalCodeText, string addressLineText,
        out PartyAddressContract? address, out string? error)
    {
        address = null;
        error = null;
        var province = NullIfBlank(provinceText);
        var city = NullIfBlank(cityText);
        var postalCode = NullIfBlank(postalCodeText);
        var addressLine = NullIfBlank(addressLineText);
        var fields = new[] { province, city, postalCode, addressLine };
        if (fields.All(string.IsNullOrWhiteSpace))
            return true;
        if (fields.Any(string.IsNullOrWhiteSpace))
        {
            error = "برای ثبت نشانی، استان، شهر، کد پستی و نشانی کامل را با هم وارد کنید؛ یا همه را خالی بگذارید.";
            return false;
        }

        address = new PartyAddressContract("IR", province!, city!, postalCode!, addressLine!);
        return true;
    }

    private sealed record PendingQuickRegistration(
        bool IsNatural, object Request, string PayloadFingerprint, Guid OperationId, string? SelectedPartyId = null);
}
