using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using MDGsm.Accounting.Contracts;
using MDGsm.Client;

namespace MDGsm.Host.Client;

/// <summary>Bearer-authenticated client for the Accounting fiscal-period projection.</summary>
public sealed class FiscalPeriodApiClient(HttpClient httpClient)
{
    private static readonly JsonSerializerOptions JsonOptions=new(JsonSerializerDefaults.Web)
    {
        PropertyNameCaseInsensitive=true
    };

    public async Task<IReadOnlyList<FiscalPeriodDto>> GetPeriodsAsync(
        string accessToken,CancellationToken cancellationToken=default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(accessToken);
        using var request=new HttpRequestMessage(HttpMethod.Get,"api/v1/accounting/fiscal-periods");
        request.Headers.Authorization=new AuthenticationHeaderValue("Bearer",accessToken);
        using var response=await httpClient.SendAsync(request,cancellationToken).ConfigureAwait(false);
        if(!response.IsSuccessStatusCode)
            throw await IdentityAccessApiClient.CreateExceptionAsync(response,cancellationToken).ConfigureAwait(false);
        try
        {
            var rows=await response.Content.ReadFromJsonAsync<List<FiscalPeriodDto>>(JsonOptions,cancellationToken)
                .ConfigureAwait(false);
            if(rows is null||rows.Any(period=>period.PeriodId==Guid.Empty||period.OrganizationId==Guid.Empty||
               period.StartsOn>period.EndsOn||period.Version<=0||period.Status is not ("Open" or "Closed")))
                throw new InvalidDataException("Accounting returned an invalid FiscalPeriod catalog.");
            return rows;
        }
        catch(JsonException){throw new InvalidDataException("Accounting returned an invalid FiscalPeriod catalog payload.");}
    }
}
