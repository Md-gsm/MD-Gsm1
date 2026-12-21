using System.Net.Http.Headers;
using System.Globalization;
using System.Net.Http.Json;
using System.Text.Json;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Client;

namespace MDGsm.Host.Client;

/// <summary>Versioned IdentityAccess HTTP client. Tokens are held by the caller in memory only.</summary>
public sealed class IdentityAccessApiClient(HttpClient httpClient)
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        PropertyNameCaseInsensitive = true
    };

    public async Task<LoginResponse> LoginAsync(
        string username,
        string password,
        Guid clientInstanceId,
        CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(username);
        ArgumentException.ThrowIfNullOrWhiteSpace(password);
        if (clientInstanceId == Guid.Empty)
            throw new ArgumentException("A client instance identifier is required.", nameof(clientInstanceId));

        using var response = await httpClient.PostAsJsonAsync(
            "api/v1/identity/login",
            new LoginRequest(username.Trim(), password, clientInstanceId),
            JsonOptions,
            cancellationToken).ConfigureAwait(false);

        if (!response.IsSuccessStatusCode)
            throw await CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        try
        {
            var login = await response.Content.ReadFromJsonAsync<LoginResponse>(JsonOptions, cancellationToken)
                .ConfigureAwait(false);
            if (login is null || string.IsNullOrWhiteSpace(login.AccessToken) || login.ExpiresAtUtc == default)
                throw new InvalidDataException("IdentityAccess returned an incomplete login response.");
            return login;
        }
        catch (JsonException)
        {
            throw new InvalidDataException("IdentityAccess returned an invalid login response.");
        }
    }

    public async Task<IdentityAccessPermissionContext> GetCurrentPermissionContextAsync(
        string accessToken,
        CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        using var request = new HttpRequestMessage(HttpMethod.Get, "api/v1/identity/access-context/permissions");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        try
        {
            var context = await response.Content.ReadFromJsonAsync<IdentityAccessPermissionContext>(
                JsonOptions, cancellationToken).ConfigureAwait(false);
            if (context is null
                || context.AccountId == Guid.Empty
                || context.SessionId == Guid.Empty
                || context.CredentialVersion <= 0
                || context.ContractVersion != ModuleContractVersion.Current
                || context.PermissionKeys is null
                || context.PermissionKeys.Any(key =>
                    string.IsNullOrWhiteSpace(key)
                    || key == "organization.bootstrap.assign_initial_owner_resources")
                || context.PermissionKeys.Distinct(StringComparer.Ordinal).Count() != context.PermissionKeys.Count)
                throw new InvalidDataException("IdentityAccess returned an invalid effective permission context.");
            return context;
        }
        catch (JsonException)
        {
            throw new InvalidDataException("IdentityAccess returned an invalid effective permission context.");
        }
    }

    public async Task<DateTimeOffset> HeartbeatAsync(
        string accessToken,
        CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);

        using var request = new HttpRequestMessage(HttpMethod.Post, "api/v1/identity/heartbeat");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        if (!response.Headers.TryGetValues(IdentityAccessHttpHeaders.SessionLeaseExpiresAtUtc, out var values))
            throw new InvalidDataException("IdentityAccess did not return the renewed session lease expiry.");

        var leaseValues = values.ToArray();
        if (leaseValues.Length != 1
            || !DateTimeOffset.TryParse(
                leaseValues[0],
                CultureInfo.InvariantCulture,
                DateTimeStyles.RoundtripKind,
                out var leaseExpiresAtUtc)
            || leaseExpiresAtUtc <= DateTimeOffset.UtcNow)
            throw new InvalidDataException("IdentityAccess returned an invalid session lease expiry.");

        return leaseExpiresAtUtc;
    }

    public async Task<ProductOwnerAuthorityDecision> GetCurrentProductOwnerAuthorityAsync(
        string accessToken,
        CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);

        using var request = new HttpRequestMessage(HttpMethod.Get, "api/v1/identity/access-context");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        try
        {
            var authority = await response.Content.ReadFromJsonAsync<ProductOwnerAuthorityDecision>(
                JsonOptions, cancellationToken).ConfigureAwait(false);
            if (authority is null
                || authority.ContractVersion != ModuleContractVersion.Current
                || authority.PrincipalAccountId is not { } accountId || accountId == Guid.Empty
                || authority.PrincipalSessionId is not { } sessionId || sessionId == Guid.Empty)
                throw new InvalidDataException("IdentityAccess returned an incomplete access-context response.");

            if (authority.Status == ProductOwnerAuthorityStatus.BoundOwner && !authority.IsBoundOwner)
                throw new InvalidDataException("IdentityAccess returned an invalid Product Owner binding decision.");
            if (authority.Status == ProductOwnerAuthorityStatus.NotOwner && authority.BindingVersion is not null)
                throw new InvalidDataException("IdentityAccess returned an inconsistent non-owner decision.");
            if (authority.Status is not (ProductOwnerAuthorityStatus.BoundOwner or ProductOwnerAuthorityStatus.NotOwner))
                throw new InvalidDataException("IdentityAccess returned an unavailable access-context decision.");

            return authority;
        }
        catch (JsonException)
        {
            throw new InvalidDataException("IdentityAccess returned an invalid access-context response.");
        }
    }

    public Task<OwnerOfflineRecoveryKeyStatusResponse> GetOwnerOfflineRecoveryKeyStatusAsync(
        string accessToken, CancellationToken cancellationToken = default) =>
        SendOwnerRequestAsync<OwnerOfflineRecoveryKeyStatusResponse>(
            HttpMethod.Get, "api/v1/identity/owner/recovery-key/status", accessToken, null, cancellationToken);

    public Task EnrollOwnerOfflineRecoveryKeyAsync(
        string accessToken, string recoveryKey, CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(recoveryKey);
        return SendOwnerNoContentRequestAsync(
            HttpMethod.Post,
            "api/v1/identity/owner/recovery-key/enroll",
            accessToken,
            new OwnerOfflineRecoveryKeyEnrollmentRequest(recoveryKey),
            cancellationToken);
    }

    public async Task<OwnerSupportRecoveryRequestResponse> RequestOwnerSupportRecoveryAsync(
        string username, CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(username);
        using var response = await httpClient.PostAsJsonAsync(
            "api/v1/identity/recovery/support/request",
            new OwnerSupportRecoveryRequestInput(username.Trim()),
            JsonOptions,
            cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        try
        {
            var result = await response.Content.ReadFromJsonAsync<OwnerSupportRecoveryRequestResponse>(
                JsonOptions, cancellationToken).ConfigureAwait(false);
            if (result is null ||
                string.IsNullOrWhiteSpace(result.Request) ||
                !result.Request.StartsWith(OwnerOfflineRecoveryProtocol.SupportRequestPrefix, StringComparison.Ordinal) ||
                result.ExpiresAtUtc == default)
                throw new InvalidDataException("IdentityAccess returned an invalid Support Recovery request.");
            return result;
        }
        catch (JsonException)
        {
            throw new InvalidDataException("IdentityAccess returned an invalid Support Recovery request.");
        }
    }

    public async Task CompleteOwnerOfflineRecoveryAsync(
        string username,
        string proof,
        string newPassword,
        CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(username);
        ArgumentException.ThrowIfNullOrWhiteSpace(proof);
        ArgumentException.ThrowIfNullOrWhiteSpace(newPassword);
        using var response = await httpClient.PostAsJsonAsync(
            "api/v1/identity/recovery/offline/complete",
            new CompleteOfflineOwnerRecoveryRequest(username.Trim(), proof.Trim(), newPassword),
            JsonOptions,
            cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);
    }

    public Task<IReadOnlyList<OwnerManagedAccount>> GetOwnerAccountsAsync(
        string accessToken, CancellationToken cancellationToken = default) =>
        SendOwnerRequestAsync<IReadOnlyList<OwnerManagedAccount>>(
            HttpMethod.Get, "api/v1/identity/owner/accounts", accessToken, null, cancellationToken);

    public Task<IReadOnlyList<OwnerAssignableRole>> GetOwnerAssignableRolesAsync(
        string accessToken, CancellationToken cancellationToken = default) =>
        SendOwnerRequestAsync<IReadOnlyList<OwnerAssignableRole>>(
            HttpMethod.Get, "api/v1/identity/owner/roles", accessToken, null, cancellationToken);

    public Task<IReadOnlyList<OwnerManageablePermission>> GetOwnerManageablePermissionsAsync(
        string accessToken, CancellationToken cancellationToken = default) =>
        SendOwnerRequestAsync<IReadOnlyList<OwnerManageablePermission>>(
            HttpMethod.Get, "api/v1/identity/owner/permissions", accessToken, null, cancellationToken);

    public Task<IReadOnlyList<OwnerAccountPermissionGrant>> GetOwnerAccountPermissionGrantsAsync(
        string accessToken, Guid accountId, CancellationToken cancellationToken = default)
    {
        if (accountId == Guid.Empty) throw new ArgumentException("Account ID is required.", nameof(accountId));
        return SendOwnerRequestAsync<IReadOnlyList<OwnerAccountPermissionGrant>>(
            HttpMethod.Get, $"api/v1/identity/owner/accounts/{accountId:D}/permission-grants",
            accessToken, null, cancellationToken);
    }

    public Task<OwnerAccountMutationResponse> CreateOwnerAccountAsync(
        string accessToken, OwnerCreateAccountRequest request, CancellationToken cancellationToken = default) =>
        SendOwnerRequestAsync<OwnerAccountMutationResponse>(
            HttpMethod.Post, "api/v1/identity/owner/accounts", accessToken, request, cancellationToken);

    public Task AssignOwnerAccountRoleAsync(
        string accessToken, Guid accountId, string roleKey, string reason,
        CancellationToken cancellationToken = default)
    {
        if (accountId == Guid.Empty) throw new ArgumentException("Account ID is required.", nameof(accountId));
        return SendOwnerNoContentRequestAsync(
            HttpMethod.Put, $"api/v1/identity/owner/accounts/{accountId:D}/role", accessToken,
            new OwnerAssignAccountRoleRequest(accountId, roleKey, reason), cancellationToken);
    }

    public Task SetOwnerAccountEnabledAsync(
        string accessToken, Guid accountId, bool enabled, string reason,
        CancellationToken cancellationToken = default)
    {
        if (accountId == Guid.Empty) throw new ArgumentException("Account ID is required.", nameof(accountId));
        return SendOwnerNoContentRequestAsync(
            HttpMethod.Post, $"api/v1/identity/owner/accounts/{accountId:D}/status", accessToken,
            new OwnerSetAccountEnabledRequest(accountId, enabled, reason), cancellationToken);
    }

    public Task ResetOwnerManagedAccountPasswordAsync(
        string accessToken, Guid accountId, string temporaryPassword, string reason,
        CancellationToken cancellationToken = default)
    {
        if (accountId == Guid.Empty) throw new ArgumentException("Account ID is required.", nameof(accountId));
        return SendOwnerNoContentRequestAsync(
            HttpMethod.Post, $"api/v1/identity/owner/accounts/{accountId:D}/password/reset", accessToken,
            new OwnerResetAccountPasswordRequest(accountId, temporaryPassword, reason), cancellationToken);
    }

    public Task<OwnerPermissionGrantMutationResponse> SetOwnerAccountPermissionGrantAsync(
        string accessToken, OwnerSetAccountPermissionGrantRequest request,
        CancellationToken cancellationToken = default) =>
        SendOwnerRequestAsync<OwnerPermissionGrantMutationResponse>(
            HttpMethod.Put,
            $"api/v1/identity/owner/accounts/{request.AccountId:D}/permission-grants",
            accessToken, request, cancellationToken);

    public Task RevokeOwnerAccountPermissionGrantAsync(
        string accessToken, Guid accountId, Guid grantId, string reason,
        CancellationToken cancellationToken = default)
    {
        if (accountId == Guid.Empty || grantId == Guid.Empty)
            throw new ArgumentException("Account and grant identifiers are required.");
        return SendOwnerNoContentRequestAsync(
            HttpMethod.Post,
            $"api/v1/identity/owner/accounts/{accountId:D}/permission-grants/{grantId:D}/revoke",
            accessToken, new OwnerRevokeAccountPermissionGrantRequest(accountId, grantId, reason),
            cancellationToken);
    }

    public Task<OwnerSessionRevocationResponse> RevokeOwnerAccountSessionsAsync(
        string accessToken, Guid accountId, string reason, CancellationToken cancellationToken = default)
    {
        if (accountId == Guid.Empty) throw new ArgumentException("Account ID is required.", nameof(accountId));
        return SendOwnerRequestAsync<OwnerSessionRevocationResponse>(
            HttpMethod.Post, $"api/v1/identity/owner/accounts/{accountId:D}/sessions/revoke",
            accessToken, new OwnerRevokeAccountSessionsRequest(accountId, reason), cancellationToken);
    }

    private async Task<TResponse> SendOwnerRequestAsync<TResponse>(
        HttpMethod method,
        string path,
        string accessToken,
        object? body,
        CancellationToken cancellationToken)
        where TResponse : class
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        using var request = new HttpRequestMessage(method, path);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        if (body is not null)
            request.Content = JsonContent.Create(body, options: JsonOptions);

        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        try
        {
            var value = await response.Content.ReadFromJsonAsync<TResponse>(JsonOptions, cancellationToken)
                .ConfigureAwait(false);
            return value ?? throw new InvalidDataException("IdentityAccess returned an empty Owner administration response.");
        }
        catch (JsonException)
        {
            throw new InvalidDataException("IdentityAccess returned an invalid Owner administration response.");
        }
    }

    private async Task SendOwnerNoContentRequestAsync(
        HttpMethod method,
        string path,
        string accessToken,
        object body,
        CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        using var request = new HttpRequestMessage(method, path)
        {
            Content = JsonContent.Create(body, options: JsonOptions)
        };
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);
    }

    public async Task ChangeOwnPasswordAsync(
        string accessToken,
        string currentPassword,
        string newPassword,
        CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        ArgumentException.ThrowIfNullOrWhiteSpace(currentPassword);
        ArgumentException.ThrowIfNullOrWhiteSpace(newPassword);

        using var request = new HttpRequestMessage(HttpMethod.Post, "api/v1/identity/password/change")
        {
            Content = JsonContent.Create(
                new ChangePasswordRequest(currentPassword, newPassword),
                options: JsonOptions)
        };
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);
    }

    public async Task LogoutAsync(string accessToken, CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        using var request = new HttpRequestMessage(HttpMethod.Post, "api/v1/identity/logout");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);
    }

    internal static async Task<ApiClientException> CreateExceptionAsync(
        HttpResponseMessage response,
        CancellationToken cancellationToken)
    {
        string? requestId = null;
        string? errorCode = null;
        try
        {
            await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
            using var document = await JsonDocument.ParseAsync(
                stream, cancellationToken: cancellationToken).ConfigureAwait(false);

            var root = document.RootElement;
            if (root.TryGetProperty("requestId", out var id) && id.ValueKind == JsonValueKind.String)
                requestId = id.GetString();
            else if (root.TryGetProperty("extensions", out var extensions) &&
                     extensions.ValueKind == JsonValueKind.Object &&
                     extensions.TryGetProperty("requestId", out id) &&
                     id.ValueKind == JsonValueKind.String)
                requestId = id.GetString();

            if (root.TryGetProperty("error", out var error) && error.ValueKind == JsonValueKind.String)
                errorCode = error.GetString();
        }
        catch (JsonException) { }
        catch (IOException) { }

        return new ApiClientException(response.StatusCode, requestId, errorCode);
    }
}
