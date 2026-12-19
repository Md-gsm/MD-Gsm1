using System.IO;
using System.Net.Http;
using System.Text.Json;
using MDGsm.Host.Client;

namespace MDGsm.Desktop;

/// <summary>
/// Owns the one HTTP transport used by the app-wide IdentityAccess session and its modules.
/// Endpoint validation is performed before any credential is sent.
/// </summary>
internal sealed class DesktopApiConnection : IDisposable
{
    private HttpClient? _httpClient;

    private DesktopApiConnection(HttpClient httpClient)
    {
        _httpClient = httpClient;
        IdentityAccessClient = new IdentityAccessApiClient(httpClient);
        PersonsApiClient = new PersonsApiClient(httpClient);
    }

    internal HttpClient HttpClient =>
        _httpClient ?? throw new ObjectDisposedException(nameof(DesktopApiConnection));

    internal IdentityAccessApiClient IdentityAccessClient { get; }

    internal PersonsApiClient PersonsApiClient { get; }

    internal Guid ClientInstanceId { get; } = Guid.CreateVersion7();

    internal static DesktopApiConnection CreateFromApplicationSettings()
    {
        var settingsPath = Path.Combine(AppContext.BaseDirectory, "appsettings.json");
        if (!File.Exists(settingsPath))
            throw new InvalidDataException("فایل appsettings.json برای اتصال امن API پیدا نشد.");

        using var document = JsonDocument.Parse(File.ReadAllText(settingsPath));
        var root = document.RootElement;
        if (!root.TryGetProperty("Api", out var api) || api.ValueKind != JsonValueKind.Object)
            throw new InvalidDataException("بخش Api در فایل appsettings.json موجود یا معتبر نیست.");

        var baseUrl = api.TryGetProperty("BaseUrl", out var urlElement) &&
                      urlElement.ValueKind == JsonValueKind.String
            ? urlElement.GetString()
            : null;
        if (string.IsNullOrWhiteSpace(baseUrl))
            throw new InvalidDataException("نشانی سرور تنظیم نشده است. فایل اتصال معتبر صادرشده برای Client را نصب کنید.");

        var timeoutSeconds = 5;
        if (api.TryGetProperty("TimeoutSeconds", out var timeoutElement))
        {
            if (!timeoutElement.TryGetInt32(out timeoutSeconds))
                throw new InvalidDataException("TimeoutSeconds در تنظیمات API باید عدد صحیح باشد.");
        }

        if (timeoutSeconds is < 1 or > 60)
            throw new InvalidDataException("TimeoutSeconds در appsettings.json باید بین ۱ تا ۶۰ باشد.");

        if (!Uri.TryCreate(baseUrl, UriKind.Absolute, out var uri) ||
            (!string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase) &&
             !(string.Equals(uri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase) && uri.IsLoopback)) ||
            !string.IsNullOrEmpty(uri.UserInfo) ||
            !string.IsNullOrEmpty(uri.Query) ||
            !string.IsNullOrEmpty(uri.Fragment))
        {
            throw new InvalidDataException(
                "نشانی API نامعتبر است. برای سیستم‌های راه‌دور HTTPS لازم است؛ HTTP فقط برای اتصال Loopback مجاز است.");
        }

        var normalizedBaseAddress = new Uri(
            uri.AbsoluteUri.EndsWith("/", StringComparison.Ordinal) ? uri.AbsoluteUri : uri.AbsoluteUri + "/",
            UriKind.Absolute);
        // Desktop bearer credentials must go only to the configured API endpoint.
        // Do not route local/LAN API traffic through an ambient workstation proxy,
        // and never forward an authenticated request to an HTTP redirect target.
        var handler = new HttpClientHandler
        {
            UseProxy = false,
            AllowAutoRedirect = false
        };
        var httpClient = new HttpClient(handler, disposeHandler: true)
        {
            BaseAddress = normalizedBaseAddress,
            Timeout = TimeSpan.FromSeconds(timeoutSeconds)
        };

        return new DesktopApiConnection(httpClient);
    }

    public void Dispose()
    {
        Interlocked.Exchange(ref _httpClient, null)?.Dispose();
    }
}
