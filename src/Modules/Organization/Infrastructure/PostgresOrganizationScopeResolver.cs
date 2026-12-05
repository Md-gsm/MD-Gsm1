using System.Data;
using System.Data.Common;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Npgsql;

namespace MDGsm.Organization.Infrastructure;

/// <summary>Disposable-proof read Resolver; not registered in API/Desktop/Worker hosts.</summary>
public sealed class PostgresOrganizationScopeResolver : IOrganizationScopeResolver
{
    private const string BranchSql="""
        SELECT b.branch_id,a.account_id,a.assignment_id,b.row_version,a.row_version
        FROM organization.branches b
        JOIN organization.account_branch_assignments a ON a.branch_id=b.branch_id
        WHERE b.branch_id=@resource AND b.lifecycle_state='ACTIVE'
          AND a.account_id=@account AND a.lifecycle_state='ACTIVE' AND a.revoked_at_utc IS NULL
        ORDER BY a.assignment_id FOR SHARE OF b,a;
        """;
    private const string WarehouseSql="""
        SELECT w.warehouse_id,a.account_id,w.branch_id,a.assignment_id,w.row_version,b.row_version,a.row_version
        FROM organization.warehouses w
        JOIN organization.branches b ON b.branch_id=w.branch_id
        JOIN organization.account_warehouse_assignments a ON a.warehouse_id=w.warehouse_id
        WHERE w.warehouse_id=@resource AND w.lifecycle_state='ACTIVE' AND b.lifecycle_state='ACTIVE'
          AND a.account_id=@account AND a.lifecycle_state='ACTIVE' AND a.revoked_at_utc IS NULL
        ORDER BY a.assignment_id FOR SHARE OF w,b,a;
        """;

    public async ValueTask<OrganizationScopeResolution> ResolveBranchAsync(AccountReference account,BranchId branch,
        DbConnection connection,DbTransaction transaction,CancellationToken ct)
    {
        if(account.IsEmpty||branch.IsEmpty)return OrganizationScopeResolution.Denied(OrganizationScopeKind.Site,"invalid_selector");
        if(!TryTx(connection,transaction,out var c,out var tx))return OrganizationScopeResolution.Unavailable(OrganizationScopeKind.Site,"transaction_unavailable");
        ct.ThrowIfCancellationRequested();
        try
        {
            await using var cmd=new NpgsqlCommand(BranchSql,c,tx);
            cmd.Parameters.AddWithValue("resource",branch.Value);cmd.Parameters.AddWithValue("account",account.Value);
            await using var r=await cmd.ExecuteReaderAsync(ct);
            if(!await r.ReadAsync(ct))return OrganizationScopeResolution.Denied(OrganizationScopeKind.Site,"scope_not_available");
            var id=r.GetGuid(0);var actor=r.GetGuid(1);var assignment=r.GetGuid(2);var version=r.GetInt64(3);var av=r.GetInt64(4);
            if(id!=branch.Value||actor!=account.Value||version<=0||av<=0||await r.ReadAsync(ct))
                return OrganizationScopeResolution.Unavailable(OrganizationScopeKind.Site,"scope_integrity_conflict");
            return OrganizationScopeResolution.ResolvedSite(id,assignment,version,av);
        }
        catch(OperationCanceledException){throw;}
        catch(Exception){return OrganizationScopeResolution.Unavailable(OrganizationScopeKind.Site,"scope_resolution_unavailable");}
    }

    public async ValueTask<OrganizationScopeResolution> ResolveWarehouseAsync(AccountReference account,WarehouseId warehouse,
        DbConnection connection,DbTransaction transaction,CancellationToken ct)
    {
        if(account.IsEmpty||warehouse.IsEmpty)return OrganizationScopeResolution.Denied(OrganizationScopeKind.Warehouse,"invalid_selector");
        if(!TryTx(connection,transaction,out var c,out var tx))return OrganizationScopeResolution.Unavailable(OrganizationScopeKind.Warehouse,"transaction_unavailable");
        ct.ThrowIfCancellationRequested();
        try
        {
            await using var cmd=new NpgsqlCommand(WarehouseSql,c,tx);
            cmd.Parameters.AddWithValue("resource",warehouse.Value);cmd.Parameters.AddWithValue("account",account.Value);
            await using var r=await cmd.ExecuteReaderAsync(ct);
            if(!await r.ReadAsync(ct))return OrganizationScopeResolution.Denied(OrganizationScopeKind.Warehouse,"scope_not_available");
            var id=r.GetGuid(0);var actor=r.GetGuid(1);var branch=r.GetGuid(2);var assignment=r.GetGuid(3);
            var v=r.GetInt64(4);var bv=r.GetInt64(5);var av=r.GetInt64(6);
            if(id!=warehouse.Value||actor!=account.Value||branch==Guid.Empty||v<=0||bv<=0||av<=0||await r.ReadAsync(ct))
                return OrganizationScopeResolution.Unavailable(OrganizationScopeKind.Warehouse,"scope_integrity_conflict");
            return OrganizationScopeResolution.ResolvedWarehouse(id,branch,assignment,v,bv,av);
        }
        catch(OperationCanceledException){throw;}
        catch(Exception){return OrganizationScopeResolution.Unavailable(OrganizationScopeKind.Warehouse,"scope_resolution_unavailable");}
    }

    private static bool TryTx(DbConnection connection,DbTransaction transaction,out NpgsqlConnection c,out NpgsqlTransaction tx)
    {
        c=null!;tx=null!;
        if(connection is not NpgsqlConnection candidate||transaction is not NpgsqlTransaction t
            ||!ReferenceEquals(t.Connection,candidate)||candidate.State!=ConnectionState.Open)return false;
        c=candidate;tx=t;return true;
    }
}