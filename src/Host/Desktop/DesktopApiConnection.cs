using System.IO;
using System.Net;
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
        ChartOfAccountsApiClient = new ChartOfAccountsApiClient(httpClient);
        ManualJournalApiClient = new ManualJournalApiClient(httpClient);
        FiscalPeriodApiClient = new FiscalPeriodApiClient(httpClient);
    }

    internal HttpClient HttpClient =>
        _httpClient ?? throw new ObjectDisposedException(nameof(DesktopApiConnection));

    internal IdentityAccessApiClient IdentityAccessClient { get; }

    internal PersonsApiClient PersonsApiClient { get; }

    internal ChartOfAccountsApiClient ChartOfAccountsApiClient { get; }

    internal ManualJournalApiClient ManualJournalApiClient { get; }

    internal FiscalPeriodApiClient FiscalPeriodApiClient { get; }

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


    /// <summary>
    /// Waits for several consecutive, identical-endpoint readiness responses before
    /// Login is constructed. First-run completion queues a SYSTEM network reconciliation
    /// task asynchronously; that task may change the API bind address and restart Kestrel.
    /// The returned connection is the exact direct/no-proxy client that passed the probes.
    /// </summary>
    internal static async Task<DesktopApiConnection> CreateStableReadyConnectionAsync(
        TimeSpan timeout,
        int requiredConsecutiveSuccesses = 6,
        CancellationToken cancellationToken = default)
    {
        if (timeout <= TimeSpan.Zero)
            throw new ArgumentOutOfRangeException(nameof(timeout));
        if (requiredConsecutiveSuccesses is < 2 or > 30)
            throw new ArgumentOutOfRangeException(nameof(requiredConsecutiveSuccesses));

        var deadline = DateTimeOffset.UtcNow.Add(timeout);
        string? stableEndpoint = null;
        var consecutiveSuccesses = 0;
        var lastFailureType = "not_checked";

        while (DateTimeOffset.UtcNow < deadline)
        {
            DesktopApiConnection? candidate = null;
            try
            {
                candidate = CreateFromApplicationSettings();
                var endpoint = candidate.HttpClient.BaseAddress?.AbsoluteUri
                    ?? throw new InvalidDataException("The configured API endpoint is missing.");

                using var response = await candidate.HttpClient.GetAsync(
                    "health/ready", cancellationToken).ConfigureAwait(false);
                if (response.StatusCode != HttpStatusCode.OK)
                {
                    stableEndpoint = null;
                    consecutiveSuccesses = 0;
                    lastFailureType = "http_" + ((int)response.StatusCode).ToString(
                        System.Globalization.CultureInfo.InvariantCulture);
                }
                else
                {
                    await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken)
                        .ConfigureAwait(false);
                    using var document = await JsonDocument.ParseAsync(
                        stream, cancellationToken: cancellationToken).ConfigureAwait(false);

                    if (IsReadyApiResponse(document.RootElement))
                    {
                        if (!string.Equals(stableEndpoint, endpoint, StringComparison.Ordinal))
                        {
                            stableEndpoint = endpoint;
                            consecutiveSuccesses = 1;
                        }
                        else
                        {
                            consecutiveSuccesses++;
                        }

                        if (consecutiveSuccesses >= requiredConsecutiveSuccesses)
                        {
                            var readyConnection = candidate;
                            candidate = null;
                            return readyConnection;
                        }
                    }
                    else
                    {
                        stableEndpoint = null;
                        consecutiveSuccesses = 0;
                        lastFailureType = "readiness_contract_mismatch";
                    }
                }
            }
            catch (HttpRequestException exception)
            {
                stableEndpoint = null;
                consecutiveSuccesses = 0;
                lastFailureType = exception.HttpRequestError.ToString();
            }
            catch (TaskCanceledException)
            {
                stableEndpoint = null;
                consecutiveSuccesses = 0;
                lastFailureType = "request_timeout";
            }
            catch (Exception exception) when (
                exception is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
            {
                stableEndpoint = null;
                consecutiveSuccesses = 0;
                lastFailureType = exception.GetType().Name;
            }
            finally
            {
                candidate?.Dispose();
            }

            await Task.Delay(TimeSpan.FromSeconds(1), cancellationToken).ConfigureAwait(false);
        }

        throw new InvalidOperationException(
            "The secure API did not reach stable PostgreSQL 18 and IdentityAccess readiness before Login. LastFailureType=" +
            lastFailureType);
    }

    private static bool IsReadyApiResponse(JsonElement root)
    {
        return root.ValueKind == JsonValueKind.Object
            && root.TryGetProperty("status", out var status)
            && status.ValueKind == JsonValueKind.String
            && string.Equals(status.GetString(), "ready", StringComparison.Ordinal)
            && root.TryGetProperty("dependency", out var dependency)
            && dependency.ValueKind == JsonValueKind.String
            && string.Equals(dependency.GetString(), "postgresql", StringComparison.Ordinal)
            && root.TryGetProperty("identity", out var identity)
            && identity.ValueKind == JsonValueKind.String
            && string.Equals(identity.GetString(), "verified", StringComparison.Ordinal)
            && root.TryGetProperty("identityAccess", out var identityAccess)
            && identityAccess.ValueKind == JsonValueKind.String
            && string.Equals(identityAccess.GetString(), "ready", StringComparison.Ordinal)
            && root.TryGetProperty("serverMajor", out var serverMajor)
            && serverMajor.TryGetInt32(out var major)
            && major == 18;
    }

    public void Dispose()
    {
        Interlocked.Exchange(ref _httpClient, null)?.Dispose();
    }
}
