using System.Data;
using System.Text;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using MDGsm.Organization.Infrastructure;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationScopeResolverPostgresTests
{
    private static readonly Guid ActiveBranch=Guid.Parse("10000000-0000-7000-8000-000000000001");
    private static readonly Guid InactiveBranch=Guid.Parse("10000000-0000-7000-8000-000000000002");
    private static readonly Guid TestOrganization=Guid.Parse("10000000-0000-7000-8000-000000000003");
    private static readonly Guid TestInstallation=Guid.Parse("10000000-0000-7000-8000-000000000004");
    private const string ResourceName="MDGsm.TestFixtures.Organization.ResourceScope.sql";

    [Fact,Trait("Category","Integration")]
    public async Task Branch_resolution_holds_share_lock_until_caller_transaction_ends()
    {
        await using var env=await TestEnv.OpenAsync();var account=Guid.CreateVersion7();var assignment=await env.AddBranchAssignment(account);
        await using var scope=await env.OpenScope();
        var result=await new PostgresOrganizationScopeResolver().ResolveBranchAsync(AccountReference.From(account),BranchId.From(ActiveBranch),scope.C,scope.T,default);
        Assert.Equal(OrganizationScopeResolutionStatus.Resolved,result.Status);Assert.Equal(assignment,result.AssignmentId);
        await using var other=await env.DS.OpenConnectionAsync();
        await using(var timeout=new NpgsqlCommand("SET lock_timeout='150ms';",other))await timeout.ExecuteNonQueryAsync();
        await using(var update=new NpgsqlCommand("""
          UPDATE organization.account_branch_assignments SET lifecycle_state='REVOKED',revoked_at_utc=clock_timestamp(),
          revoked_by_account_id=@revoked_by,revocation_reason=@revocation_reason,
          row_version=row_version+1 WHERE assignment_id=@id;
          """,other))
        {
            update.Parameters.AddWithValue("id",assignment);
            update.Parameters.AddWithValue("revoked_by",Guid.CreateVersion7());
            update.Parameters.AddWithValue("revocation_reason","lock proof");
            var ex=await Assert.ThrowsAsync<PostgresException>(()=>update.ExecuteNonQueryAsync());
            Assert.Equal(PostgresErrorCodes.LockNotAvailable,ex.SqlState);
        }
        await scope.Commit();
        await using var after=new NpgsqlCommand("""
          UPDATE organization.account_branch_assignments SET lifecycle_state='REVOKED',revoked_at_utc=clock_timestamp(),
          revoked_by_account_id=@revoked_by,revocation_reason=@revocation_reason,
          row_version=row_version+1 WHERE assignment_id=@id;
          """,other);
        after.Parameters.AddWithValue("id",assignment);
        after.Parameters.AddWithValue("revoked_by",Guid.CreateVersion7());
        after.Parameters.AddWithValue("revocation_reason","lock proof complete");
        Assert.Equal(1,await after.ExecuteNonQueryAsync());
    }

    [Fact,Trait("Category","Integration")]
    public async Task Warehouse_scope_uses_direct_assignment_not_branch_membership()
    {
        await using var env=await TestEnv.OpenAsync();var account=Guid.CreateVersion7();
        var wh=await env.AddWarehouse(ActiveBranch,"ACTIVE");var assignment=await env.AddWarehouseAssignment(account,wh);
        await using var scope=await env.OpenScope();var resolver=new PostgresOrganizationScopeResolver();
        var site=await resolver.ResolveBranchAsync(AccountReference.From(account),BranchId.From(ActiveBranch),scope.C,scope.T,default);
        Assert.Equal(OrganizationScopeResolutionStatus.Denied,site.Status);
        var result=await resolver.ResolveWarehouseAsync(AccountReference.From(account),WarehouseId.From(wh),scope.C,scope.T,default);
        Assert.Equal(OrganizationScopeResolutionStatus.Resolved,result.Status);Assert.Equal(wh,result.ResourceId);
        Assert.Equal(assignment,result.AssignmentId);Assert.Equal(ActiveBranch,result.BranchId);
    }

    [Fact,Trait("Category","Integration")]
    public async Task Branch_assignment_does_not_imply_warehouse_access()
    {
        await using var env=await TestEnv.OpenAsync();var account=Guid.CreateVersion7();
        await env.AddBranchAssignment(account);var wh=await env.AddWarehouse(ActiveBranch,"ACTIVE");
        await using var scope=await env.OpenScope();
        var result=await new PostgresOrganizationScopeResolver().ResolveWarehouseAsync(AccountReference.From(account),WarehouseId.From(wh),scope.C,scope.T,default);
        Assert.Equal(OrganizationScopeResolutionStatus.Denied,result.Status);Assert.Null(result.ResourceId);Assert.Null(result.AssignmentId);
    }

    [Fact,Trait("Category","Integration")]
    public async Task Inactive_warehouse_or_current_branch_denies()
    {
        await using var env=await TestEnv.OpenAsync();
        var a1=Guid.CreateVersion7();var w1=await env.AddWarehouse(ActiveBranch,"INACTIVE");await env.AddWarehouseAssignment(a1,w1);
        var a2=Guid.CreateVersion7();var w2=await env.AddWarehouse(InactiveBranch,"ACTIVE");await env.AddWarehouseAssignment(a2,w2);
        await using var scope=await env.OpenScope();var resolver=new PostgresOrganizationScopeResolver();
        var one=await resolver.ResolveWarehouseAsync(AccountReference.From(a1),WarehouseId.From(w1),scope.C,scope.T,default);
        var two=await resolver.ResolveWarehouseAsync(AccountReference.From(a2),WarehouseId.From(w2),scope.C,scope.T,default);
        Assert.Equal(OrganizationScopeResolutionStatus.Denied,one.Status);Assert.Equal(OrganizationScopeResolutionStatus.Denied,two.Status);
    }

    [Fact,Trait("Category","Integration")]
    public async Task Revoked_or_missing_assignment_denies_and_redacts()
    {
        await using var env=await TestEnv.OpenAsync();var actor=Guid.CreateVersion7();await env.AddBranchAssignment(actor,true);
        await using var scope=await env.OpenScope();var resolver=new PostgresOrganizationScopeResolver();
        var revoked=await resolver.ResolveBranchAsync(AccountReference.From(actor),BranchId.From(ActiveBranch),scope.C,scope.T,default);
        var missing=await resolver.ResolveBranchAsync(AccountReference.From(Guid.CreateVersion7()),BranchId.From(ActiveBranch),scope.C,scope.T,default);
        Assert.Equal(OrganizationScopeResolutionStatus.Denied,revoked.Status);Assert.Null(revoked.ResourceId);
        Assert.Equal(OrganizationScopeResolutionStatus.Denied,missing.Status);Assert.Null(missing.AssignmentId);
    }

    [Fact,Trait("Category","Integration")]
    public async Task Mismatched_connection_and_transaction_is_unavailable()
    {
        await using var env=await TestEnv.OpenAsync();await using var first=await env.OpenScope();await using var second=await env.OpenScope();
        var result=await new PostgresOrganizationScopeResolver().ResolveBranchAsync(AccountReference.From(Guid.CreateVersion7()),
            BranchId.From(ActiveBranch),first.C,second.T,default);
        Assert.Equal(OrganizationScopeResolutionStatus.Unavailable,result.Status);Assert.Null(result.ResourceId);
    }

    [Fact,Trait("Category","Integration")]
    public async Task Fixture_forbids_physical_delete()
    {
        await using var env=await TestEnv.OpenAsync();await using var scope=await env.OpenScope();
        await using var cmd=new NpgsqlCommand("DELETE FROM organization.branches WHERE branch_id=@id;",scope.C,scope.T);
        cmd.Parameters.AddWithValue("id",ActiveBranch);
        var ex=await Assert.ThrowsAsync<PostgresException>(()=>cmd.ExecuteNonQueryAsync());Assert.Equal("55000",ex.SqlState);
    }

    private sealed class TestEnv : IAsyncDisposable
    {
        private const long LockId=8819001001L;
        public NpgsqlDataSource DS{get;}
        private TestEnv(NpgsqlDataSource ds)=>DS=ds;
        public static async Task<TestEnv> OpenAsync()
        {
            var cs=Environment.GetEnvironmentVariable("ConnectionStrings__MDGsmDatabase");
            if(string.IsNullOrWhiteSpace(cs))throw new InvalidOperationException("Requires CI disposable PostgreSQL.");
            var ds=NpgsqlDataSource.Create(cs);
            try
            {
                await using var c=await ds.OpenConnectionAsync();
                await using(var marker=new NpgsqlCommand("SELECT coalesce(shobj_description(oid,'pg_database'),'') FROM pg_database WHERE datname=current_database();",c))
                {
                    var comment=(string?)await marker.ExecuteScalarAsync();
                    if(comment?.Contains("MDGSM_DISPOSABLE_TEST_DB",StringComparison.Ordinal)!=true)
                        throw new InvalidOperationException("Refusing fixture DDL: missing MDGSM_DISPOSABLE_TEST_DB marker.");
                }
                await using var t=await c.BeginTransactionAsync();
                await using(var advisory=new NpgsqlCommand("SELECT pg_advisory_xact_lock(@id);",c,t))
                {advisory.Parameters.AddWithValue("id",LockId);await advisory.ExecuteScalarAsync();}
                using var stream=typeof(OrganizationScopeResolverPostgresTests).Assembly.GetManifestResourceStream(ResourceName)
                    ??throw new InvalidOperationException("Embedded fixture missing.");
                using var reader=new StreamReader(stream,Encoding.UTF8);
                await using(var ddl=new NpgsqlCommand(reader.ReadToEnd(),c,t))await ddl.ExecuteNonQueryAsync();
                await using(var version=new NpgsqlCommand("SELECT fixture_version FROM organization.__scope_fixture_version WHERE singleton=true;",c,t))
                    if((int?)await version.ExecuteScalarAsync()!=3)throw new InvalidOperationException("Fixture version mismatch.");
                var actor=Guid.CreateVersion7();
                await using(var organization=new NpgsqlCommand("""
                  INSERT INTO organization.organizations
                    (organization_id,installation_id,status_code,created_by_account_id,updated_by_account_id)
                  VALUES(@organization,@installation,'ACTIVE',@actor,@actor)
                  ON CONFLICT(organization_id) DO NOTHING;
                  """,c,t))
                {
                    organization.Parameters.AddWithValue("organization",TestOrganization);
                    organization.Parameters.AddWithValue("installation",TestInstallation);
                    organization.Parameters.AddWithValue("actor",actor);
                    await organization.ExecuteNonQueryAsync();
                }
                await using(var verifyOrganization=new NpgsqlCommand("""
                  SELECT count(*) FROM organization.organizations
                  WHERE organization_id=@organization AND installation_id=@installation;
                  """,c,t))
                {
                    verifyOrganization.Parameters.AddWithValue("organization",TestOrganization);
                    verifyOrganization.Parameters.AddWithValue("installation",TestInstallation);
                    if((long)(await verifyOrganization.ExecuteScalarAsync()??0L)!=1L)
                        throw new InvalidOperationException("Organization scope fixture root does not match the migration-owned Organization row.");
                }
                await using(var seed=new NpgsqlCommand("""
                  INSERT INTO organization.branches
                    (branch_id,organization_id,branch_code,branch_name,lifecycle_state,created_by_account_id,updated_by_account_id)
                  VALUES(@a,@organization,'R1-MAIN','R1 Main','ACTIVE',@actor,@actor),
                        (@i,@organization,'R1-INACTIVE','Inactive','INACTIVE',@actor,@actor)
                  ON CONFLICT(branch_id) DO NOTHING;
                  """,c,t))
                {
                    seed.Parameters.AddWithValue("a",ActiveBranch);
                    seed.Parameters.AddWithValue("i",InactiveBranch);
                    seed.Parameters.AddWithValue("organization",TestOrganization);
                    seed.Parameters.AddWithValue("actor",actor);
                    await seed.ExecuteNonQueryAsync();
                }
                await using(var verifyBranches=new NpgsqlCommand("""
                  SELECT count(*) FROM organization.branches
                  WHERE organization_id=@organization AND branch_id IN (@active,@inactive);
                  """,c,t))
                {
                    verifyBranches.Parameters.AddWithValue("organization",TestOrganization);
                    verifyBranches.Parameters.AddWithValue("active",ActiveBranch);
                    verifyBranches.Parameters.AddWithValue("inactive",InactiveBranch);
                    if((long)(await verifyBranches.ExecuteScalarAsync()??0L)!=2L)
                        throw new InvalidOperationException("Organization scope fixture branches do not match the migration-owned Organization row.");
                }
                await t.CommitAsync();return new TestEnv(ds);
            }
            catch{await ds.DisposeAsync();throw;}
        }
        public async Task<Scope> OpenScope(){var c=await DS.OpenConnectionAsync();var t=await c.BeginTransactionAsync(IsolationLevel.ReadCommitted);return new Scope(c,t);}
        public async Task<Guid> AddBranchAssignment(Guid account,bool revoke=false)
        {
            var id=Guid.CreateVersion7();await using var c=await DS.OpenConnectionAsync();await using var t=await c.BeginTransactionAsync();
            await using(var cmd=new NpgsqlCommand("""
              INSERT INTO organization.account_branch_assignments
                (assignment_id,account_id,branch_id,lifecycle_state,assigned_by_account_id,assignment_reason,correlation_id)
              VALUES(@id,@account,@branch,'ACTIVE',@actor,'test assignment',@correlation);
              """,c,t))
            {
                cmd.Parameters.AddWithValue("id",id);cmd.Parameters.AddWithValue("account",account);cmd.Parameters.AddWithValue("branch",ActiveBranch);
                cmd.Parameters.AddWithValue("actor",Guid.CreateVersion7());
                cmd.Parameters.AddWithValue("correlation",Guid.CreateVersion7());await cmd.ExecuteNonQueryAsync();
            }
            if(revoke)await using(var cmd=new NpgsqlCommand("""
              UPDATE organization.account_branch_assignments SET lifecycle_state='REVOKED',revoked_at_utc=clock_timestamp(),
              revoked_by_account_id=@revoked_by,revocation_reason=@revocation_reason,
              row_version=row_version+1 WHERE assignment_id=@id;
              """,c,t))
            {
                cmd.Parameters.AddWithValue("id",id);
                cmd.Parameters.AddWithValue("revoked_by",Guid.CreateVersion7());
                cmd.Parameters.AddWithValue("revocation_reason","test revocation");
                await cmd.ExecuteNonQueryAsync();
            }
            await t.CommitAsync();return id;
        }
        public async Task<Guid> AddWarehouse(Guid branch,string status)
        {
            var id=Guid.CreateVersion7();var code="W"+Guid.NewGuid().ToString("N");await using var c=await DS.OpenConnectionAsync();await using var t=await c.BeginTransactionAsync();
            await using var cmd=new NpgsqlCommand("""
              INSERT INTO organization.warehouses(warehouse_id,organization_id,branch_id,warehouse_code,warehouse_name,lifecycle_state,created_by_account_id,updated_by_account_id)
              VALUES(@id,@organization,@branch,@code,@name,@status,@actor,@actor);
              """,c,t)
            {
                Parameters={new NpgsqlParameter("id",id),new NpgsqlParameter("organization",TestOrganization),new NpgsqlParameter("branch",branch),new NpgsqlParameter("code",code),
                    new NpgsqlParameter("name","Test Warehouse "+code),new NpgsqlParameter("status",status),new NpgsqlParameter("actor",Guid.CreateVersion7())}
            };
            await cmd.ExecuteNonQueryAsync();await t.CommitAsync();return id;
        }
        public async Task<Guid> AddWarehouseAssignment(Guid account,Guid warehouse)
        {
            var id=Guid.CreateVersion7();await using var c=await DS.OpenConnectionAsync();await using var t=await c.BeginTransactionAsync();
            await using var cmd=new NpgsqlCommand("""
              INSERT INTO organization.account_warehouse_assignments
                (assignment_id,account_id,warehouse_id,lifecycle_state,assigned_by_account_id,assignment_reason,correlation_id)
              VALUES(@id,@account,@warehouse,'ACTIVE',@actor,'test assignment',@correlation);
              """,c,t)
            {
                Parameters={new NpgsqlParameter("id",id),new NpgsqlParameter("account",account),new NpgsqlParameter("warehouse",warehouse),
                    new NpgsqlParameter("actor",Guid.CreateVersion7()),new NpgsqlParameter("correlation",Guid.CreateVersion7())}
            };
            await cmd.ExecuteNonQueryAsync();await t.CommitAsync();return id;
        }
        public ValueTask DisposeAsync()=>DS.DisposeAsync();
    }
    private sealed class Scope : IAsyncDisposable
    {
        private bool _committed;public NpgsqlConnection C{get;}public NpgsqlTransaction T{get;}
        public Scope(NpgsqlConnection c,NpgsqlTransaction t){C=c;T=t;}
        public async Task Commit(){await T.CommitAsync();_committed=true;}
        public async ValueTask DisposeAsync(){if(!_committed)await T.RollbackAsync();await T.DisposeAsync();await C.DisposeAsync();}
    }
}
