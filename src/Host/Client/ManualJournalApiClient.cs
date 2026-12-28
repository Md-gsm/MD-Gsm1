using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using MDGsm.Accounting.Contracts;
using MDGsm.Client;

namespace MDGsm.Host.Client;

/// <summary>Bearer-authenticated client for the Accounting-owned Manual Journal API.</summary>
public sealed class ManualJournalApiClient(HttpClient httpClient)
{
    private static readonly JsonSerializerOptions JsonOptions=new(JsonSerializerDefaults.Web)
    {
        PropertyNameCaseInsensitive=true
    };

    public async Task<IReadOnlyList<ManualJournalListItem>> ListAsync(
        string accessToken,Guid? fiscalPeriodId=null,string? status=null,int limit=100,
        DateTimeOffset? beforeCreatedAtUtc=null,CancellationToken cancellationToken=default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        if(limit is <1 or >200)throw new ArgumentOutOfRangeException(nameof(limit));
        var query=new List<string>{$"limit={limit}"};
        if(fiscalPeriodId is Guid period)query.Add("fiscalPeriodId="+Uri.EscapeDataString(period.ToString("D")));
        if(!string.IsNullOrWhiteSpace(status))query.Add("status="+Uri.EscapeDataString(status));
        if(beforeCreatedAtUtc is DateTimeOffset before)
            query.Add("beforeCreatedAtUtc="+Uri.EscapeDataString(before.ToUniversalTime().ToString("O",System.Globalization.CultureInfo.InvariantCulture)));
        using var request=CreateRequest(HttpMethod.Get,"api/v1/accounting/manual-journals?"+string.Join("&",query),accessToken);
        using var response=await httpClient.SendAsync(request,cancellationToken).ConfigureAwait(false);
        if(!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response,cancellationToken).ConfigureAwait(false);
        try
        {
            var rows=await response.Content.ReadFromJsonAsync<List<ManualJournalListItem>>(JsonOptions,cancellationToken)
                .ConfigureAwait(false);
            if(rows is null||rows.Any(row=>row.JournalId==Guid.Empty||row.FiscalPeriodId==Guid.Empty||
               row.Version<=0||row.Status is not ("DRAFT" or "FINALIZED")))
                throw new InvalidDataException("Accounting returned an invalid Manual Journal list.");
            return rows;
        }
        catch(JsonException){throw new InvalidDataException("Accounting returned an invalid Manual Journal list payload.");}
    }

    public async Task<IReadOnlyList<ManualJournalAccountOption>> ListAuthorizedAccountsAsync(
        string accessToken,DateOnly effectiveDate,CancellationToken cancellationToken=default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        var route="api/v1/accounting/manual-journal-accounts?effectiveDate="+
            Uri.EscapeDataString(effectiveDate.ToString("yyyy-MM-dd",System.Globalization.CultureInfo.InvariantCulture));
        using var request=CreateRequest(HttpMethod.Get,route,accessToken);
        using var response=await httpClient.SendAsync(request,cancellationToken).ConfigureAwait(false);
        if(!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response,cancellationToken).ConfigureAwait(false);
        try
        {
            var rows=await response.Content.ReadFromJsonAsync<List<ManualJournalAccountOption>>(JsonOptions,cancellationToken)
                .ConfigureAwait(false);
            if(rows is null||rows.Any(row=>row.AccountId==Guid.Empty||row.AccountDefinitionVersion<=0||
               row.AuthorizationVersion<=0||row.AccountCode=="110809"||
               string.IsNullOrWhiteSpace(row.TitleFa)||string.IsNullOrWhiteSpace(row.Nature)||
               string.IsNullOrWhiteSpace(row.NormalBalance)))
                throw new InvalidDataException("Accounting returned an invalid Manual Journal account authorization list.");
            return rows;
        }
        catch(JsonException){throw new InvalidDataException("Accounting returned an invalid Manual Journal account list payload.");}
    }

    public async Task<ManualJournalReadResponse> ReadAsync(
        string accessToken,Guid journalId,CancellationToken cancellationToken=default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        if(journalId==Guid.Empty)throw new ArgumentException("Journal ID is required.",nameof(journalId));
        using var request=CreateRequest(HttpMethod.Get,$"api/v1/accounting/manual-journals/{journalId:D}",accessToken);
        using var response=await httpClient.SendAsync(request,cancellationToken).ConfigureAwait(false);
        if(!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response,cancellationToken).ConfigureAwait(false);
        try
        {
            var result=await response.Content.ReadFromJsonAsync<ManualJournalReadResponse>(JsonOptions,cancellationToken)
                .ConfigureAwait(false);
            if(result is null||result.Document.ValueKind!=JsonValueKind.Object||
               !result.Document.TryGetProperty("journal",out var journal)||
               journal.ValueKind!=JsonValueKind.Object||
               !journal.TryGetProperty("journalId",out var id)||
               !id.TryGetGuid(out var returnedId)||returnedId!=journalId)
                throw new InvalidDataException("Accounting returned an invalid Manual Journal document.");
            return result;
        }
        catch(JsonException){throw new InvalidDataException("Accounting returned an invalid Manual Journal document.");}
    }

    public Task<ManualJournalCommandResponse> CreateAsync(
        string accessToken,ManualJournalCreateRequest command,CancellationToken cancellationToken=default) =>
        SendCommandAsync(HttpMethod.Post,"api/v1/accounting/manual-journals",accessToken,command,cancellationToken);

    public Task<ManualJournalCommandResponse> UpdateDraftAsync(
        string accessToken,Guid journalId,ManualJournalDraftUpdateRequest command,CancellationToken cancellationToken=default) =>
        SendCommandAsync(HttpMethod.Put,$"api/v1/accounting/manual-journals/{journalId:D}/draft",accessToken,command,cancellationToken);

    public Task<ManualJournalCommandResponse> FinalizeAsync(
        string accessToken,Guid journalId,ManualJournalFinalizeRequest command,CancellationToken cancellationToken=default) =>
        SendCommandAsync(HttpMethod.Post,$"api/v1/accounting/manual-journals/{journalId:D}/finalize",accessToken,command,cancellationToken);

    public Task<ManualAccountAuthorizationResponse> RecordAccountAuthorizationAsync(
        string accessToken,ManualAccountAuthorizationRequest command,CancellationToken cancellationToken=default) =>
        SendCommandAsync<ManualAccountAuthorizationRequest,ManualAccountAuthorizationResponse>(
            HttpMethod.Post,"api/v1/accounting/manual-account-authorizations",accessToken,command,cancellationToken);

    private async Task<ManualJournalCommandResponse> SendCommandAsync<T>(
        HttpMethod method,string path,string accessToken,T body,CancellationToken cancellationToken) =>
        await SendCommandAsync<T,ManualJournalCommandResponse>(method,path,accessToken,body,cancellationToken)
            .ConfigureAwait(false);

    private async Task<TResponse> SendCommandAsync<TRequest,TResponse>(
        HttpMethod method,string path,string accessToken,TRequest body,CancellationToken cancellationToken)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        ArgumentNullException.ThrowIfNull(body);
        using var request=CreateRequest(method,path,accessToken);
        request.Content=JsonContent.Create(body,options:JsonOptions);
        using var response=await httpClient.SendAsync(request,cancellationToken).ConfigureAwait(false);
        if(!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response,cancellationToken).ConfigureAwait(false);
        try
        {
            var result=await response.Content.ReadFromJsonAsync<TResponse>(JsonOptions,cancellationToken).ConfigureAwait(false);
            if(result is null)throw new InvalidDataException("Accounting returned an empty Manual Journal command result.");
            return result;
        }
        catch(JsonException){throw new InvalidDataException("Accounting returned an invalid Manual Journal command result.");}
    }

    private static HttpRequestMessage CreateRequest(HttpMethod method,string path,string accessToken)
    {
        var request=new HttpRequestMessage(method,path);
        request.Headers.Authorization=new AuthenticationHeaderValue("Bearer",accessToken);
        return request;
    }
}
