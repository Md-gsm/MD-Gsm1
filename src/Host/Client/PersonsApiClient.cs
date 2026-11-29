using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using MDGsm.Persons.Contracts;
using MDGsm.Client;

namespace MDGsm.Host.Client;

/// <summary>Bearer-authenticated client for the published Persons quick-registration endpoints.</summary>
public sealed class PersonsApiClient(HttpClient httpClient)
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        PropertyNameCaseInsensitive = true
    };

    /// <summary>Reads a Party through the masked, non-sensitive detail representation.</summary>
    public async Task<PartyResponse> GetPartyAsync(
        string accessToken,
        string partyId,
        CancellationToken cancellationToken = default,
        bool includeInactive = false)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        if (!Guid.TryParse(partyId, out var parsedPartyId) || parsedPartyId == Guid.Empty)
            throw new ArgumentException("A valid PartyId is required.", nameof(partyId));

        var route = $"api/v2/persons/{parsedPartyId:D}" + (includeInactive ? "?includeInactive=true" : string.Empty);
        using var request = new HttpRequestMessage(HttpMethod.Get, route);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);

        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        try
        {
            var party = await response.Content.ReadFromJsonAsync<PartyResponse>(
                JsonOptions, cancellationToken).ConfigureAwait(false);
            if (party is null || !Guid.TryParse(party.PartyId, out var responsePartyId) ||
                responsePartyId != parsedPartyId ||
                party.PartyType is not ("NaturalPerson" or "LegalEntity") ||
                string.IsNullOrWhiteSpace(party.DisplayName) || party.RowVersion < 1 || party.Roles is null || party.Contacts is null ||
                party.Contacts.Any(contact => contact is null || string.IsNullOrWhiteSpace(contact.Kind) ||
                    string.IsNullOrWhiteSpace(contact.Value) ||
                    !Guid.TryParse(contact.ContactPointId, out var contactId) || contactId == Guid.Empty || contact.RowVersion < 1) ||
                party.Contacts.Select(contact => contact.ContactPointId).Distinct(StringComparer.Ordinal).Count() != party.Contacts.Count ||
                (party.PrimaryAddress is { } address &&
                    (!Guid.TryParse(address.AddressId, out var addressId) || addressId == Guid.Empty || address.RowVersion < 1)))
                throw new InvalidDataException("Persons returned an incomplete Party detail response.");

            // This UI client intentionally never requests sensitive fields. Refuse a response
            // that claims sensitive data was included rather than risking accidental disclosure.
            if (party.SensitiveFieldsIncluded)
                throw new InvalidDataException("Persons returned a sensitive Party detail response to a non-sensitive request.");
            return party;
        }
        catch (JsonException)
        {
            throw new InvalidDataException("Persons returned an invalid Party detail response.");
        }
    }

    public Task<PartyQuickRegistrationResponse> QuickRegisterNaturalAsync(
        string accessToken,
        Guid operationId,
        QuickRegisterNaturalPartyRequest request,
        CancellationToken cancellationToken = default) =>
        SendQuickRegistrationAsync(
            "api/v2/persons", accessToken, operationId, request, cancellationToken);

    public Task<PartyQuickRegistrationResponse> QuickRegisterLegalAsync(
        string accessToken,
        Guid operationId,
        QuickRegisterLegalPartyRequest request,
        CancellationToken cancellationToken = default) =>
        SendQuickRegistrationAsync(
            "api/v2/persons/legal", accessToken, operationId, request, cancellationToken);

    /// <summary>Searches the protected Party directory. The server applies authorization and durable quotas.</summary>
    public async Task<PersonsSearchResponse> SearchAsync(
        string accessToken,
        string term,
        int limit = 10,
        CancellationToken cancellationToken = default,
        bool includeInactive = false)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        ArgumentException.ThrowIfNullOrWhiteSpace(term);
        term = term.Trim();
        if (term.Length > 160)
            throw new ArgumentOutOfRangeException(nameof(term), "Search term cannot exceed 160 characters.");
        if (limit is < 1 or > 10)
            throw new ArgumentOutOfRangeException(nameof(limit), "Search limit must be between 1 and 10.");

        var route = $"api/v2/persons/search?term={Uri.EscapeDataString(term)}&limit={limit}" + (includeInactive ? "&includeInactive=true" : string.Empty);
        using var request = new HttpRequestMessage(HttpMethod.Get, route);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        try
        {
            var result = await response.Content.ReadFromJsonAsync<PersonsSearchResponse>(
                JsonOptions, cancellationToken).ConfigureAwait(false);
            if (result?.Items is null || result.Items.Count > limit ||
                result.Items.Any(item =>
                    !Guid.TryParse(item.PartyId, out var id) || id == Guid.Empty ||
                    item.PartyType is not ("NaturalPerson" or "LegalEntity") ||
                    string.IsNullOrWhiteSpace(item.DisplayName)))
                throw new InvalidDataException("Persons returned an invalid search response.");
            return result;
        }
        catch (JsonException)
        {
            throw new InvalidDataException("Persons returned an invalid search response.");
        }
    }

    /// <summary>Reads an immutable, permission-protected Party lifecycle history page.</summary>
    public async Task<PersonsHistoryPage> GetHistoryAsync(
        string accessToken,
        string partyId,
        int limit = 50,
        PersonsHistoryCursor? before = null,
        CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        var parsedPartyId = ParseId(partyId, nameof(partyId));
        if (limit is < 1 or > 100)
            throw new ArgumentOutOfRangeException(nameof(limit), "History limit must be between 1 and 100.");

        var route = $"api/v2/persons/{parsedPartyId:D}/history?limit={limit}";
        if (before is not null)
        {
            if (before.HistoryId == Guid.Empty || before.OccurredAtUtc == default)
                throw new ArgumentException("A complete history cursor is required.", nameof(before));
            route += $"&beforeOccurredAtUtc={Uri.EscapeDataString(before.OccurredAtUtc.ToString("O", System.Globalization.CultureInfo.InvariantCulture))}" +
                     $"&beforeHistoryId={before.HistoryId:D}";
        }

        using var request = new HttpRequestMessage(HttpMethod.Get, route);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        try
        {
            var page = await response.Content.ReadFromJsonAsync<PersonsHistoryPage>(
                JsonOptions, cancellationToken).ConfigureAwait(false);
            if (page?.Items is null || page.Items.Count > limit ||
                page.Items.Any(item => item.HistoryId == Guid.Empty || item.PartyId != parsedPartyId ||
                    item.EntityId == Guid.Empty || item.RowVersion < 1 ||
                    string.IsNullOrWhiteSpace(item.ChangeType) || string.IsNullOrWhiteSpace(item.Reason)))
                throw new InvalidDataException("Persons returned an invalid lifecycle history page.");
            return page;
        }
        catch (JsonException)
        {
            throw new InvalidDataException("Persons returned an invalid lifecycle history page.");
        }
    }

    public Task SetPartyActiveAsync(
        string accessToken, string partyId, bool isActive, long expectedRowVersion, string reason,
        CancellationToken cancellationToken = default) =>
        SendLifecyclePatchAsync($"api/v2/persons/{ParseId(partyId, nameof(partyId)):D}/lifecycle",
            accessToken, new SetActiveRequest(isActive, expectedRowVersion, reason), cancellationToken);

    public Task SetContactPointActiveAsync(
        string accessToken, string contactPointId, bool isActive, long expectedRowVersion, string reason,
        CancellationToken cancellationToken = default) =>
        SendLifecyclePatchAsync($"api/v2/persons/contact-points/{ParseId(contactPointId, nameof(contactPointId)):D}/lifecycle",
            accessToken, new SetActiveRequest(isActive, expectedRowVersion, reason), cancellationToken);

    public Task UpdateContactPointAsync(
        string accessToken, string contactPointId, string value, long expectedRowVersion, string reason,
        CancellationToken cancellationToken = default) =>
        SendLifecyclePatchAsync($"api/v2/persons/contact-points/{ParseId(contactPointId, nameof(contactPointId)):D}",
            accessToken, new UpdateContactPointRequest(value, expectedRowVersion, reason), cancellationToken);

    public Task SetAddressActiveAsync(
        string accessToken, string addressId, bool isActive, long expectedRowVersion, string reason,
        CancellationToken cancellationToken = default) =>
        SendLifecyclePatchAsync($"api/v2/persons/addresses/{ParseId(addressId, nameof(addressId)):D}/lifecycle",
            accessToken, new SetActiveRequest(isActive, expectedRowVersion, reason), cancellationToken);

    public Task UpdateAddressAsync(
        string accessToken, string addressId, string countryCode, string province, string city,
        string postalCode, string addressLine, long expectedRowVersion, string reason,
        CancellationToken cancellationToken = default) =>
        SendLifecyclePatchAsync($"api/v2/persons/addresses/{ParseId(addressId, nameof(addressId)):D}",
            accessToken, new UpdateAddressRequest(countryCode, province, city, postalCode, addressLine,
                expectedRowVersion, reason), cancellationToken);

    private async Task SendLifecyclePatchAsync<TRequest>(
        string route, string accessToken, TRequest body, CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        ArgumentNullException.ThrowIfNull(body);
        using var request = new HttpRequestMessage(HttpMethod.Patch, route)
        {
            Content = JsonContent.Create(body, options: JsonOptions)
        };
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);
    }

    private static Guid ParseId(string value, string parameterName)
    {
        if (!Guid.TryParse(value, out var id) || id == Guid.Empty)
            throw new ArgumentException("A valid non-empty identifier is required.", parameterName);
        return id;
    }

    private async Task<PartyQuickRegistrationResponse> SendQuickRegistrationAsync<TRequest>(
        string route,
        string accessToken,
        Guid operationId,
        TRequest requestBody,
        CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        ArgumentNullException.ThrowIfNull(requestBody);
        if (operationId == Guid.Empty)
            throw new ArgumentException("A non-empty operation identifier is required.", nameof(operationId));

        using var request = new HttpRequestMessage(HttpMethod.Post, route)
        {
            Content = JsonContent.Create(requestBody, options: JsonOptions)
        };
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
        request.Headers.TryAddWithoutValidation("Idempotency-Key", operationId.ToString("D"));

        using var response = await httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response, cancellationToken).ConfigureAwait(false);

        try
        {
            var result = await response.Content.ReadFromJsonAsync<PartyQuickRegistrationResponse>(
                JsonOptions, cancellationToken).ConfigureAwait(false);
            if (result is null || string.IsNullOrWhiteSpace(result.Outcome) || result.Candidates is null)
                throw new InvalidDataException("Persons returned an incomplete quick-registration response.");
            return result;
        }
        catch (JsonException)
        {
            throw new InvalidDataException("Persons returned an invalid quick-registration response.");
        }
    }
}


/// <summary>Allow-listed, masked result returned by the protected Persons search endpoint.</summary>
public sealed record PersonsSearchResponse(IReadOnlyList<PersonsSearchItem> Items, string? RequestId);

public sealed record PersonsSearchItem(
    string PartyId, string PartyType, string DisplayName, string? MaskedMobile, bool IsActive = true);

/// <summary>Opaque pagination cursor returned by the immutable lifecycle history reader.</summary>
public sealed record PersonsHistoryCursor(DateTimeOffset OccurredAtUtc, Guid HistoryId);

public sealed record PersonsHistoryPage(
    IReadOnlyList<PersonsHistoryItem> Items, PersonsHistoryCursor? NextCursor);

public sealed record PersonsHistoryItem(
    Guid HistoryId, string EntityType, Guid EntityId, Guid PartyId, long RowVersion,
    string ChangeType, string ActorId, DateTimeOffset OccurredAtUtc, string Reason,
    JsonElement? BeforeSnapshot, JsonElement AfterSnapshot, Guid? OperationId);

internal sealed record SetActiveRequest(bool IsActive, long ExpectedRowVersion, string Reason);
internal sealed record UpdateContactPointRequest(string Value, long ExpectedRowVersion, string Reason);
internal sealed record UpdateAddressRequest(
    string CountryCode, string Province, string City, string PostalCode, string AddressLine,
    long ExpectedRowVersion, string Reason);
