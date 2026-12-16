using System.Net;
using System.Text;
using System.Text.Json;
using MDGsm.Client;
using MDGsm.Host.Client;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Persons.Contracts;
using Xunit;

namespace MDGsm.Domain.Tests;

public sealed class PersonsHttpClientTests
{
    [Fact]
    public async Task IdentityAccessLogin_ReadsOpaqueTokenAndFirstLoginFlag()
    {
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Post, request.Method);
            Assert.Equal("/api/v1/identity/login", request.RequestUri!.AbsolutePath);
            return Json(HttpStatusCode.OK,
                "{\"accessToken\":\"opaque-token\",\"expiresAtUtc\":\"2026-11-24T18:00:00Z\",\"mustChangePassword\":true}");
        });
        var client = new IdentityAccessApiClient(http);

        var result = await client.LoginAsync("admin", "initial-password", Guid.CreateVersion7());

        Assert.Equal("opaque-token", result.AccessToken);
        Assert.True(result.MustChangePassword);
    }

    [Fact]
    public async Task ChangePassword_SendsBearerAndNeverReturnsPasswordData()
    {
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Post, request.Method);
            Assert.Equal("/api/v1/identity/password/change", request.RequestUri!.AbsolutePath);
            Assert.Equal("Bearer", request.Headers.Authorization?.Scheme);
            Assert.Equal("opaque-token", request.Headers.Authorization?.Parameter);
            return new HttpResponseMessage(HttpStatusCode.NoContent);
        });
        var client = new IdentityAccessApiClient(http);

        await client.ChangeOwnPasswordAsync("opaque-token", "current-password", "new-password-strong");
    }

    [Fact]
    public async Task IdentityAccessHeartbeat_SendsBearerAndReturnsDatabaseLeaseExpiry()
    {
        var expectedExpiry = DateTimeOffset.UtcNow.AddMinutes(3);
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Post, request.Method);
            Assert.Equal("/api/v1/identity/heartbeat", request.RequestUri!.AbsolutePath);
            Assert.Equal("Bearer", request.Headers.Authorization?.Scheme);
            Assert.Equal("opaque-token", request.Headers.Authorization?.Parameter);
            var response = new HttpResponseMessage(HttpStatusCode.NoContent);
            response.Headers.TryAddWithoutValidation(
                IdentityAccessHttpHeaders.SessionLeaseExpiresAtUtc,
                expectedExpiry.ToString("O", System.Globalization.CultureInfo.InvariantCulture));
            return response;
        });
        var client = new IdentityAccessApiClient(http);

        var leaseExpiry = await client.HeartbeatAsync("opaque-token");

        Assert.Equal(expectedExpiry, leaseExpiry);
    }

    [Fact]
    public async Task IdentityAccessHeartbeat_RejectsSuccessWithoutServerLeaseExpiry()
    {
        using var http = CreateClient(_ => new HttpResponseMessage(HttpStatusCode.NoContent));
        var client = new IdentityAccessApiClient(http);

        await Assert.ThrowsAsync<InvalidDataException>(() => client.HeartbeatAsync("opaque-token"));
    }

    [Fact]
    public async Task Logout_SendsBearerToIdentityAccess()
    {
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Post, request.Method);
            Assert.Equal("/api/v1/identity/logout", request.RequestUri!.AbsolutePath);
            Assert.Equal("opaque-token", request.Headers.Authorization?.Parameter);
            return new HttpResponseMessage(HttpStatusCode.NoContent);
        });
        var client = new IdentityAccessApiClient(http);

        await client.LogoutAsync("opaque-token");
    }

    [Fact]
    public async Task QuickRegistration_SendsBearerAndStableIdempotencyHeader()
    {
        var operationId = Guid.CreateVersion7();
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Post, request.Method);
            Assert.Equal("/api/v2/persons", request.RequestUri!.AbsolutePath);
            Assert.Equal("opaque-token", request.Headers.Authorization?.Parameter);
            Assert.True(request.Headers.TryGetValues("Idempotency-Key", out var values));
            Assert.Equal(operationId.ToString("D"), Assert.Single(values!));
            return Json(HttpStatusCode.OK,
                "{\"outcome\":\"SelectionRequired\",\"partyId\":null,\"created\":false,\"candidates\":[{\"partyId\":\"01935f10-7b4c-7abc-8def-012345678901\",\"partyType\":\"NaturalPerson\",\"displayName\":\"علی رضایی\",\"roles\":[\"Customer\"],\"partyIsActive\":true,\"isMerged\":false,\"hasActiveMobile\":true,\"maskedMobile\":\"0912•••1234\"}]}");
        });
        var client = new PersonsApiClient(http);
        var party = new CreateNaturalPartyRequest(
            "علی", "رضایی", ["Customer"], null, "09121231234", null, null, null, null,
            new PartyCommunicationPreferencesContract(true, true, false), "Unknown", null);

        var result = await client.QuickRegisterNaturalAsync(
            "opaque-token", operationId, new QuickRegisterNaturalPartyRequest(party));

        Assert.Equal("SelectionRequired", result.Outcome);
        Assert.False(result.Created);
        Assert.Equal("0912•••1234", Assert.Single(result.Candidates).MaskedMobile);
    }

    [Fact]
    public async Task QuickRegistration_LegalPartyUsesCanonicalLegalEndpoint()
    {
        var operationId = Guid.CreateVersion7();
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Post, request.Method);
            Assert.Equal("/api/v2/persons/legal", request.RequestUri!.AbsolutePath);
            Assert.Equal("opaque-token", request.Headers.Authorization?.Parameter);
            Assert.True(request.Headers.TryGetValues("Idempotency-Key", out var values));
            Assert.Equal(operationId.ToString("D"), Assert.Single(values!));
            return Json(HttpStatusCode.OK,
                """{"outcome":"SelectionRequired","partyId":null,"created":false,"candidates":[]}""");
        });
        var api = new PersonsApiClient(http);
        var party = new CreateLegalPartyRequest(
            "شرکت نمونه", null, null, null, ["Customer"], null, null, null, null, null,
            new PartyCommunicationPreferencesContract(true, true, false), "Unknown", null);

        var result = await api.QuickRegisterLegalAsync(
            "opaque-token", operationId, new QuickRegisterLegalPartyRequest(party, ForceNew: false));

        Assert.Equal("SelectionRequired", result.Outcome);
        Assert.Empty(result.Candidates);
    }

    [Fact]
    public async Task GetCurrentProductOwnerAuthority_SendsBearerAndReturnsBoundOwnerDecision()
    {
        var accountId = Guid.CreateVersion7();
        var sessionId = Guid.CreateVersion7();
        var expected = new ProductOwnerAuthorityDecision(
            ProductOwnerAuthorityStatus.BoundOwner,
            accountId,
            sessionId,
            1L,
            MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current,
            "immutable_installation_owner_binding_v1");
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Get, request.Method);
            Assert.Equal("/api/v1/identity/access-context", request.RequestUri!.AbsolutePath);
            Assert.Equal("Bearer", request.Headers.Authorization?.Scheme);
            Assert.Equal("opaque-token", request.Headers.Authorization?.Parameter);
            return Json(HttpStatusCode.OK,
                JsonSerializer.Serialize(expected, new JsonSerializerOptions(JsonSerializerDefaults.Web)));
        });
        var client = new IdentityAccessApiClient(http);

        var result = await client.GetCurrentProductOwnerAuthorityAsync("opaque-token");

        Assert.Equal(expected, result);
        Assert.True(result.IsBoundOwner);
    }

    [Fact]
    public async Task GetCurrentProductOwnerAuthority_RejectsInconsistentNonOwnerBindingVersion()
    {
        var inconsistent = new ProductOwnerAuthorityDecision(
            ProductOwnerAuthorityStatus.NotOwner,
            Guid.CreateVersion7(),
            Guid.CreateVersion7(),
            1L,
            MDGsm.IdentityAccess.Contracts.ModuleContractVersion.Current,
            "invalid-test-response");
        using var http = CreateClient(_ => Json(HttpStatusCode.OK,
            JsonSerializer.Serialize(inconsistent, new JsonSerializerOptions(JsonSerializerDefaults.Web))));
        var client = new IdentityAccessApiClient(http);

        await Assert.ThrowsAsync<InvalidDataException>(() =>
            client.GetCurrentProductOwnerAuthorityAsync("opaque-token"));
    }

    [Fact]
    public async Task GetCurrentProductOwnerAuthority_PropagatesUnavailableHttpStatus()
    {
        using var http = CreateClient(_ => Json(HttpStatusCode.ServiceUnavailable,
            "{\"error\":\"identity_owner_binding_unavailable\"}"));
        var client = new IdentityAccessApiClient(http);

        var exception = await Assert.ThrowsAsync<ApiClientException>(() =>
            client.GetCurrentProductOwnerAuthorityAsync("opaque-token"));

        Assert.Equal(HttpStatusCode.ServiceUnavailable, exception.StatusCode);
    }

    [Fact]
    public async Task GetParty_SendsBearerAndReadsTheMaskedPartyContract()
    {
        var partyId = Guid.CreateVersion7();
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Get, request.Method);
            Assert.Equal($"/api/v2/persons/{partyId:D}", request.RequestUri!.AbsolutePath);
            Assert.Equal("opaque-token", request.Headers.Authorization?.Parameter);
            Assert.Equal(string.Empty, request.RequestUri.Query);
            return Json(HttpStatusCode.OK,
                $"{{\"partyId\":\"{partyId:D}\",\"partyType\":\"NaturalPerson\",\"displayName\":\"علی رضایی\",\"roles\":[\"Customer\"],\"nationalIdentifier\":\"********01\",\"economicCode\":null,\"responsiblePersonName\":null,\"contacts\":[{{\"kind\":\"Mobile\",\"value\":\"0912•••1234\",\"isPrimary\":true,\"isMessagingAllowed\":false,\"contactPointId\":\"01935f10-7b4c-7abc-8def-012345678901\",\"rowVersion\":1}}],\"primaryAddress\":null,\"communication\":null,\"acquaintanceSource\":null,\"createdAtUtc\":\"2026-11-24T18:00:00Z\",\"sensitiveFieldsIncluded\":false,\"workClassification\":null,\"rowVersion\":1,\"isActive\":true}}");
        });
        var client = new PersonsApiClient(http);

        var result = await client.GetPartyAsync("opaque-token", partyId.ToString("D"));

        Assert.Equal(partyId.ToString("D"), result.PartyId);
        Assert.Equal("********01", result.NationalIdentifier);
        Assert.Equal("0912•••1234", Assert.Single(result.Contacts).Value);
        Assert.False(result.SensitiveFieldsIncluded);
    }

    [Fact]
    public async Task GetParty_RequestsInactiveRowsOnlyWhenExplicitlyRequested()
    {
        var partyId = Guid.CreateVersion7();
        using var http = CreateClient(request =>
        {
            Assert.Equal($"/api/v2/persons/{partyId:D}", request.RequestUri!.AbsolutePath);
            Assert.Equal("?includeInactive=true", request.RequestUri.Query);
            return Json(HttpStatusCode.OK,
                $"{{\"partyId\":\"{partyId:D}\",\"partyType\":\"NaturalPerson\",\"displayName\":\"علی رضایی\",\"roles\":[\"Customer\"],\"contacts\":[{{\"kind\":\"Mobile\",\"value\":\"0912•••1234\",\"isPrimary\":false,\"isMessagingAllowed\":false,\"contactPointId\":\"01935f10-7b4c-7abc-8def-012345678901\",\"rowVersion\":2,\"isActive\":false}}],\"primaryAddress\":null,\"createdAtUtc\":\"2026-11-24T18:00:00Z\",\"sensitiveFieldsIncluded\":false,\"rowVersion\":3,\"isActive\":true}}");
        });
        var client = new PersonsApiClient(http);

        var result = await client.GetPartyAsync("opaque-token", partyId.ToString("D"), includeInactive: true);

        Assert.Equal(3L, result.RowVersion);
        Assert.True(result.IsActive);
        Assert.False(Assert.Single(result.Contacts).IsActive);
    }

    [Fact]
    public async Task GetParty_RejectsContactWithoutUsableConcurrencyMetadata()
    {
        var partyId = Guid.CreateVersion7();
        using var http = CreateClient(_ => Json(HttpStatusCode.OK,
            $"{{\"partyId\":\"{partyId:D}\",\"partyType\":\"NaturalPerson\",\"displayName\":\"علی رضایی\",\"roles\":[\"Customer\"],\"nationalIdentifier\":null,\"economicCode\":null,\"responsiblePersonName\":null,\"contacts\":[{{\"kind\":\"Mobile\",\"value\":\"0912•••1234\",\"isPrimary\":true,\"isMessagingAllowed\":false,\"contactPointId\":\"01935f10-7b4c-7abc-8def-012345678901\",\"rowVersion\":0}}],\"primaryAddress\":null,\"communication\":null,\"acquaintanceSource\":null,\"createdAtUtc\":\"2026-11-24T18:00:00Z\",\"sensitiveFieldsIncluded\":false,\"workClassification\":null,\"rowVersion\":1,\"isActive\":true}}"));
        var client = new PersonsApiClient(http);

        await Assert.ThrowsAsync<InvalidDataException>(() =>
            client.GetPartyAsync("opaque-token", partyId.ToString("D")));
    }

    [Fact]
    public async Task GetParty_RejectsAResponseMarkedAsContainingSensitiveFields()
    {
        var partyId = Guid.CreateVersion7();
        using var http = CreateClient(_ => Json(HttpStatusCode.OK,
            $"{{\"partyId\":\"{partyId:D}\",\"partyType\":\"NaturalPerson\",\"displayName\":\"علی رضایی\",\"roles\":[\"Customer\"],\"nationalIdentifier\":\"1234567890\",\"economicCode\":null,\"responsiblePersonName\":null,\"contacts\":[],\"primaryAddress\":null,\"communication\":null,\"acquaintanceSource\":null,\"createdAtUtc\":\"2026-11-24T18:00:00Z\",\"sensitiveFieldsIncluded\":true,\"workClassification\":null,\"rowVersion\":1,\"isActive\":true}}"));
        var client = new PersonsApiClient(http);

        await Assert.ThrowsAsync<InvalidDataException>(() =>
            client.GetPartyAsync("opaque-token", partyId.ToString("D")));
    }

    [Fact]
    public async Task PersonsClient_ExposesOnlySafeErrorCodeAndRequestId()
    {
        using var http = CreateClient(_ => Json(HttpStatusCode.ServiceUnavailable,
            "{\"error\":\"persons_write_api_disabled\",\"requestId\":\"req-503\"}"));
        var client = new PersonsApiClient(http);
        var party = new CreateLegalPartyRequest(
            "شرکت نمونه", null, null, null, ["Customer"], null, null, null, null, null,
            new PartyCommunicationPreferencesContract(true, true, false), "Unknown", null);

        var exception = await Assert.ThrowsAsync<ApiClientException>(() =>
            client.QuickRegisterLegalAsync("opaque-token", Guid.CreateVersion7(),
                new QuickRegisterLegalPartyRequest(party)));

        Assert.Equal(HttpStatusCode.ServiceUnavailable, exception.StatusCode);
        Assert.Equal("persons_write_api_disabled", exception.ErrorCode);
        Assert.Equal("req-503", exception.RequestId);
        Assert.DoesNotContain("persons_write_api_disabled", exception.Message, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Search_SendsBearerAndAcceptsOnlyMaskedAllowListedCandidates()
    {
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Get, request.Method);
            Assert.Equal("/api/v2/persons/search", request.RequestUri!.AbsolutePath);
            Assert.Contains("term=%D8%B9%D9%84%DB%8C", request.RequestUri.Query, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("limit=5", request.RequestUri.Query, StringComparison.Ordinal);
            Assert.Equal("opaque-token", request.Headers.Authorization?.Parameter);
            return Json(HttpStatusCode.OK,
                """{"items":[{"partyId":"01935f10-7b4c-7abc-8def-012345678901","partyType":"NaturalPerson","displayName":"علی رضایی","maskedMobile":"0912•••1234"}],"requestId":"search-1"}""");
        });
        var client = new PersonsApiClient(http);

        var result = await client.SearchAsync("opaque-token", "علی", 5);

        var item = Assert.Single(result.Items);
        Assert.Equal("علی رضایی", item.DisplayName);
        Assert.Equal("0912•••1234", item.MaskedMobile);
        Assert.Equal("search-1", result.RequestId);
    }

    [Fact]
    public async Task Search_RequestsInactivePartiesOnlyWhenExplicitlyRequested()
    {
        using var http = CreateClient(request =>
        {
            Assert.Contains("includeInactive=true", request.RequestUri!.Query, StringComparison.Ordinal);
            return Json(HttpStatusCode.OK,
                """{"items":[{"partyId":"01935f10-7b4c-7abc-8def-012345678901","partyType":"NaturalPerson","displayName":"علی رضایی","maskedMobile":"0912•••1234","isActive":false}],"requestId":"search-inactive"}""");
        });
        var client = new PersonsApiClient(http);

        var result = await client.SearchAsync("opaque-token", "علی", 5, includeInactive: true);

        Assert.False(Assert.Single(result.Items).IsActive);
    }

    [Fact]
    public async Task Search_RejectsInvalidLimitsBeforeSendingRequest()
    {
        using var http = CreateClient(_ => throw new InvalidOperationException("No request should be sent."));
        var client = new PersonsApiClient(http);

        await Assert.ThrowsAsync<ArgumentOutOfRangeException>(() =>
            client.SearchAsync("opaque-token", "علی", 11));
    }

    [Fact]
    public async Task LifecycleUpdate_SendsBearerExpectedVersionAndAuditReason()
    {
        var contactPointId = Guid.CreateVersion7();
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Patch, request.Method);
            Assert.Equal($"/api/v2/persons/contact-points/{contactPointId:D}", request.RequestUri!.AbsolutePath);
            Assert.Equal("opaque-token", request.Headers.Authorization?.Parameter);
            using var body = JsonDocument.Parse(request.Content!.ReadAsStringAsync().GetAwaiter().GetResult());
            Assert.Equal("09121234567", body.RootElement.GetProperty("value").GetString());
            Assert.Equal(7, body.RootElement.GetProperty("expectedRowVersion").GetInt64());
            Assert.Equal("اصلاح شماره تماس", body.RootElement.GetProperty("reason").GetString());
            return new HttpResponseMessage(HttpStatusCode.NoContent);
        });
        var client = new PersonsApiClient(http);

        await client.UpdateContactPointAsync(
            "opaque-token", contactPointId.ToString("D"), "09121234567", 7, "اصلاح شماره تماس");
    }

    [Fact]
    public async Task History_ReadsImmutableItemsAndUsesOpaqueCursor()
    {
        var partyId = Guid.CreateVersion7();
        var historyId = Guid.CreateVersion7();
        var occurredAt = DateTimeOffset.Parse("2026-11-29T10:00:00Z");
        using var http = CreateClient(request =>
        {
            Assert.Equal(HttpMethod.Get, request.Method);
            Assert.Equal($"/api/v2/persons/{partyId:D}/history", request.RequestUri!.AbsolutePath);
            Assert.Contains("beforeHistoryId=" + historyId.ToString("D"), request.RequestUri.Query, StringComparison.Ordinal);
            Assert.Equal("opaque-token", request.Headers.Authorization?.Parameter);
            return Json(HttpStatusCode.OK,
                $"{{\"items\":[{{\"historyId\":\"{historyId:D}\",\"entityType\":\"ContactPoint\",\"entityId\":\"{Guid.CreateVersion7():D}\",\"partyId\":\"{partyId:D}\",\"rowVersion\":2,\"changeType\":\"updated\",\"actorId\":\"{Guid.CreateVersion7():D}\",\"occurredAtUtc\":\"2026-11-29T10:00:00Z\",\"reason\":\"اصلاح اطلاعات\",\"beforeSnapshot\":null,\"afterSnapshot\":{{}},\"operationId\":null}}],\"nextCursor\":null}}");
        });
        var client = new PersonsApiClient(http);

        var result = await client.GetHistoryAsync(
            "opaque-token", partyId.ToString("D"), 25, new PersonsHistoryCursor(occurredAt, historyId));

        Assert.Equal(historyId, Assert.Single(result.Items).HistoryId);
    }

    private static HttpClient CreateClient(Func<HttpRequestMessage, HttpResponseMessage> responseFactory) =>
        new(new StubHandler(responseFactory)) { BaseAddress = new Uri("https://api.example.test/") };

    private static HttpResponseMessage Json(HttpStatusCode statusCode, string body) =>
        new(statusCode) { Content = new StringContent(body, Encoding.UTF8, "application/json") };

    private sealed class StubHandler(Func<HttpRequestMessage, HttpResponseMessage> responseFactory) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request,
            CancellationToken cancellationToken) =>
            Task.FromResult(responseFactory(request));
    }
}
