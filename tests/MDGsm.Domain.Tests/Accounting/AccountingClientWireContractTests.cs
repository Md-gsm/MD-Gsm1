using System.Text.Json;
using System.Text.Json.Nodes;
using Server = MDGsm.Accounting.Contracts;
using Client = MDGsm.Host.Client;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class AccountingClientWireContractTests
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);

    [Fact]
    public void FiscalPeriodWireModelMatchesServerOwnedContract()
    {
        var changedAt = new DateTimeOffset(2026, 12, 28, 12, 30, 0, TimeSpan.Zero);
        var server = new Server.FiscalPeriodDto(
            Guid.Parse("019b9f4e-4d5a-7b11-9a7f-7c7d7a47c101"),
            Guid.Parse("019b9f4e-4d5a-7b11-9a7f-7c7d7a47c102"),
            new DateOnly(2026, 3, 21), new DateOnly(2027, 3, 20),
            "Open", 7, "owner", changedAt, "audit-event-1", "audit-intent-1");
        var client = new Client.FiscalPeriodDto(server.PeriodId, server.OrganizationId,
            server.StartsOn, server.EndsOn, server.Status, server.Version, server.LastChangedBy,
            server.LastChangedAtUtc, server.LastAuditEventId, server.LastAuditIntentId);
        AssertWireEquivalent(server, client);
    }

    [Fact]
    public void ManualJournalWireModelsMatchServerOwnedContracts()
    {
        var commandId = Guid.Parse("019b9f4e-4d5a-7b11-9a7f-7c7d7a47c201");
        var journalId = Guid.Parse("019b9f4e-4d5a-7b11-9a7f-7c7d7a47c202");
        var periodId = Guid.Parse("019b9f4e-4d5a-7b11-9a7f-7c7d7a47c203");
        var orgId = Guid.Parse("019b9f4e-4d5a-7b11-9a7f-7c7d7a47c204");
        var auditId = Guid.Parse("019b9f4e-4d5a-7b11-9a7f-7c7d7a47c205");
        var at = new DateTimeOffset(2026, 12, 28, 12, 30, 0, TimeSpan.Zero);
        using var dimensionsDoc = JsonDocument.Parse("""{"costCenter":"A-01","tags":["opening"]}""");
        using var readDoc = JsonDocument.Parse("""{"journal":{"journalId":"019b9f4e-4d5a-7b11-9a7f-7c7d7a47c202","status":"DRAFT"},"lines":[]}""");
        var dimensions = dimensionsDoc.RootElement.Clone();

        AssertWireEquivalent(new Server.ManualJournalLineInput("110101",125000,0,dimensions),
            new Client.ManualJournalLineInput("110101",125000,0,dimensions));
        AssertWireEquivalent(new Server.ManualJournalCreateRequest(commandId,journalId,orgId,periodId,
            new DateOnly(2026,12,28),"MANUAL_JOURNAL",null,"MJ-2026-001","memo","Create draft"),
            new Client.ManualJournalCreateRequest(commandId,journalId,orgId,periodId,
            new DateOnly(2026,12,28),"MANUAL_JOURNAL",null,"MJ-2026-001","memo","Create draft"));

        var serverLines = new[] {
            new Server.ManualJournalLineInput("110101",125000,0,dimensions),
            new Server.ManualJournalLineInput("410101",0,125000,null)
        };
        var clientLines = new[] {
            new Client.ManualJournalLineInput("110101",125000,0,dimensions),
            new Client.ManualJournalLineInput("410101",0,125000,null)
        };
        AssertWireEquivalent(new Server.ManualJournalDraftUpdateRequest(commandId,3,new DateOnly(2026,12,28),
            "MJ-2026-001","memo","Update draft",serverLines),
            new Client.ManualJournalDraftUpdateRequest(commandId,3,new DateOnly(2026,12,28),
            "MJ-2026-001","memo","Update draft",clientLines));
        AssertWireEquivalent(new Server.ManualJournalFinalizeRequest(commandId,4,"Finalize journal"),
            new Client.ManualJournalFinalizeRequest(commandId,4,"Finalize journal"));
        AssertWireEquivalent(new Server.ManualJournalCommandResponse("FINALIZED",journalId,5,auditId),
            new Client.ManualJournalCommandResponse("FINALIZED",journalId,5,auditId));
        AssertWireEquivalent(new Server.ManualJournalListItem(journalId,periodId,new DateOnly(2026,12,28),
            "MANUAL_JOURNAL","MJ-2026-001","FINALIZED",5,at),
            new Client.ManualJournalListItem(journalId,periodId,new DateOnly(2026,12,28),
            "MANUAL_JOURNAL","MJ-2026-001","FINALIZED",5,at));
        AssertWireEquivalent(new Server.ManualJournalReadResponse(readDoc.RootElement.Clone()),
            new Client.ManualJournalReadResponse(readDoc.RootElement.Clone()));
        var accountId=Guid.Parse("019b9f4e-4d5a-7b11-9a7f-7c7d7a47c206");
        AssertWireEquivalent(new Server.ManualJournalAccountOption(accountId,"110101","صندوق","ASSET","DEBIT",2,1),
            new Client.ManualJournalAccountOption(accountId,"110101","صندوق","ASSET","DEBIT",2,1));
        AssertWireEquivalent(new Server.ManualAccountAuthorizationRequest(commandId,"110101",2,"ALLOW",
            new DateOnly(2026,12,28),null,"COA-DECISION-01",1,"Evidence-backed manual posting authorization"),
            new Client.ManualAccountAuthorizationRequest(commandId,"110101",2,"ALLOW",
            new DateOnly(2026,12,28),null,"COA-DECISION-01",1,"Evidence-backed manual posting authorization"));
        AssertWireEquivalent(new Server.ManualAccountAuthorizationResponse("RECORDED","110101",2,1,auditId),
            new Client.ManualAccountAuthorizationResponse("RECORDED","110101",2,1,auditId));
    }

    private static void AssertWireEquivalent<TServer,TClient>(TServer server,TClient client)
    {
        var left=JsonSerializer.SerializeToNode(server,JsonOptions);
        var right=JsonSerializer.SerializeToNode(client,JsonOptions);
        Assert.True(JsonNode.DeepEquals(left,right),
            $"HTTP wire DTO mismatch between {typeof(TServer).FullName} and {typeof(TClient).FullName}.");
    }
}
