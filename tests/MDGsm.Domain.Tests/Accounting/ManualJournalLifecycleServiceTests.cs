using System.Data.Common;
using System.Text.Json;
using MDGsm.Accounting.Application;
using MDGsm.Accounting.Contracts;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class ManualJournalLifecycleServiceTests
{
    private static readonly ManualJournalActor Actor =
        new(Guid.CreateVersion7(),Guid.CreateVersion7(),1);

    [Fact]
    public async Task Create_uses_stable_idempotency_and_hash_for_the_exact_command()
    {
        var store=new RecordingStore();
        var service=new ManualJournalLifecycleService(store);
        var command=new ManualJournalCreateCommand(
            Guid.CreateVersion7(),Guid.CreateVersion7(),Guid.CreateVersion7(),Guid.CreateVersion7(),
            new DateOnly(2026,3,21),"MANUAL_JOURNAL",null,"MJ-TEST-001","ثبت آزمایشی","دلیل ثبت آزمایشی");

        var result=await service.CreateAsync(null!,null!,Actor,command,CancellationToken.None);

        Assert.Equal("CREATED",result.Outcome);
        Assert.NotNull(store.CreateRequest);
        Assert.Matches("^[0-9a-f]{64}$",store.CreateRequest!.IdempotencyKey);
        Assert.Matches("^[0-9a-f]{64}$",store.CreateRequest.RequestSha256);
        Assert.Equal(command.CommandId,store.CreateRequest.CommandId);
        Assert.Equal(command.JournalId,store.CreateRequest.JournalId);
        Assert.Equal(command.OrganizationId,store.CreateRequest.OrganizationId);
        Assert.Equal(command.FiscalPeriodId,store.CreateRequest.FiscalPeriodId);
    }

    [Fact]
    public async Task Draft_update_hashes_normalized_line_values_and_preserves_JSON_dimensions()
    {
        var store=new RecordingStore();
        var service=new ManualJournalLifecycleService(store);
        using var dimensions=JsonDocument.Parse("{\"source\":\"manual-proof\",\"sequence\":2}");
        var command=new ManualJournalDraftUpdateCommand(
            Guid.CreateVersion7(),Guid.CreateVersion7(),1,new DateOnly(2026,3,21),
            " MJ-TEST-002 ","شرح سند","دلیل ویرایش",
            [
                new ManualJournalLineInput("110801",1250,0,dimensions.RootElement.Clone()),
                new ManualJournalLineInput("210101",0,1250,null)
            ]);

        var result=await service.UpdateDraftAsync(null!,null!,Actor,command,CancellationToken.None);

        Assert.Equal("UPDATED",result.Outcome);
        var request=Assert.IsType<ManualJournalDraftUpdatePersistenceRequest>(store.DraftUpdateRequest);
        Assert.Matches("^[0-9a-f]{64}$",request.IdempotencyKey);
        Assert.Matches("^[0-9a-f]{64}$",request.RequestSha256);
        Assert.Equal("MJ-TEST-002",request.DocumentReference);
        Assert.Equal(2,request.Lines.Count);
        Assert.Equal(1250,request.Lines[0].DebitIrr);
        Assert.Equal(1250,request.Lines[1].CreditIrr);
        Assert.Equal("{\"source\":\"manual-proof\",\"sequence\":2}",request.Lines[0].DimensionsJson);
        Assert.Null(request.Lines[1].DimensionsJson);
    }

    [Theory]
    [InlineData("110809",100,0)]
    [InlineData("110801",-1,0)]
    [InlineData("110801",10,10)]
    [InlineData("110801",0,0)]
    public async Task Draft_update_rejects_prohibited_or_invalid_accounting_lines(
        string accountCode,long debit,long credit)
    {
        var store=new RecordingStore();
        var service=new ManualJournalLifecycleService(store);
        var command=new ManualJournalDraftUpdateCommand(
            Guid.CreateVersion7(),Guid.CreateVersion7(),1,new DateOnly(2026,3,21),
            "MJ-TEST-INVALID",null,"دلیل نامعتبر",
            [new ManualJournalLineInput(accountCode,debit,credit)]);

        await Assert.ThrowsAsync<ArgumentException>(() =>
            service.UpdateDraftAsync(null!,null!,Actor,command,CancellationToken.None));
        Assert.Null(store.DraftUpdateRequest);
    }

    [Fact]
    public async Task Draft_update_rejects_dimensions_that_are_not_a_JSON_object()
    {
        using var dimensions=JsonDocument.Parse("[1,2]");
        var store=new RecordingStore();
        var service=new ManualJournalLifecycleService(store);
        var command=new ManualJournalDraftUpdateCommand(
            Guid.CreateVersion7(),Guid.CreateVersion7(),1,new DateOnly(2026,3,21),
            "MJ-TEST-DIMENSIONS",null,"ابعاد نامعتبر",
            [new ManualJournalLineInput("110801",100,0,dimensions.RootElement.Clone())]);

        await Assert.ThrowsAsync<ArgumentException>(() =>
            service.UpdateDraftAsync(null!,null!,Actor,command,CancellationToken.None));
        Assert.Null(store.DraftUpdateRequest);
    }

    [Fact]
    public async Task Finalize_requires_a_positive_aggregate_version_and_stable_command_id()
    {
        var service=new ManualJournalLifecycleService(new RecordingStore());
        var invalidVersion=new ManualJournalFinalizeCommand(
            Guid.CreateVersion7(),Guid.CreateVersion7(),0,"نهایی‌سازی آزمایشی");
        var missingCommand=new ManualJournalFinalizeCommand(
            Guid.Empty,Guid.CreateVersion7(),1,"نهایی‌سازی آزمایشی");

        await Assert.ThrowsAsync<ArgumentOutOfRangeException>(() =>
            service.FinalizeAsync(null!,null!,Actor,invalidVersion,CancellationToken.None));
        await Assert.ThrowsAsync<ArgumentException>(() =>
            service.FinalizeAsync(null!,null!,Actor,missingCommand,CancellationToken.None));
    }

    [Fact]
    public async Task Read_and_list_require_non_empty_identity_and_bounded_filters()
    {
        var service=new ManualJournalLifecycleService(new RecordingStore());
        await Assert.ThrowsAsync<ArgumentException>(() =>
            service.ReadAsync(null!,null!,Actor,Guid.Empty,CancellationToken.None));
        await Assert.ThrowsAsync<ArgumentException>(() =>
            service.ListAsync(null!,null!,Actor,null,"PENDING",100,null,CancellationToken.None));
        await Assert.ThrowsAsync<ArgumentOutOfRangeException>(() =>
            service.ListAsync(null!,null!,Actor,null,null,201,null,CancellationToken.None));
    }

    private sealed class RecordingStore : IManualJournalPersistenceStore
    {
        public ManualJournalCreatePersistenceRequest? CreateRequest { get; private set; }
        public ManualJournalDraftUpdatePersistenceRequest? DraftUpdateRequest { get; private set; }

        public Task<ManualJournalCommandResponse> CreateAsync(
            DbConnection connection,DbTransaction transaction,ManualJournalActor actor,
            ManualJournalCreatePersistenceRequest request,CancellationToken cancellationToken)
        {
            CreateRequest=request;
            return Task.FromResult(new ManualJournalCommandResponse("CREATED",request.JournalId,1,Guid.CreateVersion7()));
        }

        public Task<ManualJournalCommandResponse> UpdateDraftAsync(
            DbConnection connection,DbTransaction transaction,ManualJournalActor actor,
            ManualJournalDraftUpdatePersistenceRequest request,CancellationToken cancellationToken)
        {
            DraftUpdateRequest=request;
            return Task.FromResult(new ManualJournalCommandResponse("UPDATED",request.JournalId,
                request.ExpectedVersion+1,Guid.CreateVersion7()));
        }

        public Task<ManualJournalCommandResponse> FinalizeAsync(
            DbConnection connection,DbTransaction transaction,ManualJournalActor actor,
            ManualJournalFinalizePersistenceRequest request,CancellationToken cancellationToken) =>
            Task.FromResult(new ManualJournalCommandResponse("FINALIZED",request.JournalId,
                request.ExpectedVersion+1,Guid.CreateVersion7()));

        public Task<ManualJournalReadResponse?> ReadAsync(
            DbConnection connection,DbTransaction transaction,ManualJournalActor actor,
            Guid journalId,CancellationToken cancellationToken) =>
            Task.FromResult<ManualJournalReadResponse?>(null);

        public Task<IReadOnlyList<ManualJournalListItem>> ListAsync(
            DbConnection connection,DbTransaction transaction,ManualJournalActor actor,
            Guid? fiscalPeriodId,string? status,int limit,DateTimeOffset? beforeCreatedAtUtc,
            CancellationToken cancellationToken) =>
            Task.FromResult<IReadOnlyList<ManualJournalListItem>>(Array.Empty<ManualJournalListItem>());

        public Task<ManualAccountAuthorizationResponse> RecordAccountAuthorizationAsync(
            DbConnection connection,DbTransaction transaction,ManualJournalActor actor,
            ManualAccountAuthorizationPersistenceRequest request,CancellationToken cancellationToken) =>
            Task.FromResult(new ManualAccountAuthorizationResponse("RECORDED",request.AccountCode,
                request.AccountDefinitionVersion,1,Guid.CreateVersion7()));

        public Task<IReadOnlyList<ManualJournalAccountOption>> ListAuthorizedAccountsAsync(
            DbConnection connection,DbTransaction transaction,ManualJournalActor actor,
            DateOnly effectiveDate,CancellationToken cancellationToken) =>
            Task.FromResult<IReadOnlyList<ManualJournalAccountOption>>(Array.Empty<ManualJournalAccountOption>());
    }
}
