[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [switch] $OperatorConfirmsDesignatedCentralHost,

    [Parameter(Mandatory = $true)]
    [ValidatePattern('^\d{10,20}$')]
    [string] $ExpectedSystemIdentifier,

    [Parameter(Mandatory = $true)]
    [ValidateLength(20, 128)]
    [string] $TypedHostConfirmation
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security -ErrorAction Stop

$stateDirectory = Join-Path $env:ProgramData 'MD-Gsm\Provisioning\PostgreSQL'
$statePath = Join-Path $stateDirectory 'cluster-state.json'
$adminSecretPath = Join-Path $stateDirectory 'cluster-admin.dpapi'
$pgRoot = Join-Path $env:ProgramFiles 'MD-Gsm-PostgreSQL\18'
$pgDataDirectory = Join-Path $env:ProgramData 'MD-Gsm\PostgreSQL\18\data'
$pgServiceName = 'MDGsmPostgreSQL18'
$psqlPath = Join-Path $pgRoot 'bin\psql.exe'
$pgControlDataPath = Join-Path $pgRoot 'bin\pg_controldata.exe'
$adminPassword = $null
$sqlPath = $null

function Assert-LocalAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'O-46 authorization provisioning requires an elevated local administrator.'
    }
    return $identity.User.Value
}

function Unprotect-ClusterCredential([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw 'The protected PostgreSQL local provisioning credential is missing.'
    }
    $cipher = [System.IO.File]::ReadAllBytes($Path)
    $plain = $null
    try {
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $cipher, $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
        return [System.Text.Encoding]::UTF8.GetString($plain)
    }
    finally {
        [System.Array]::Clear($cipher, 0, $cipher.Length)
        if ($null -ne $plain) { [System.Array]::Clear($plain, 0, $plain.Length) }
    }
}

function Invoke-Psql([string] $Database, [string] $Sql) {
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $psqlPath
    $startInfo.Arguments = '-X -w -h 127.0.0.1 -p ' + [string]$state.Port +
        ' -U postgres -d "' + $Database.Replace('"', '\"') +
        '" -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -t -A -q -f "' + $sqlPath + '"'
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.EnvironmentVariables['PGPASSWORD'] = $adminPassword

    [System.IO.File]::WriteAllText($sqlPath, $Sql, [System.Text.UTF8Encoding]::new($false))
    $process = New-Object System.Diagnostics.Process
    try {
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'The local PostgreSQL provisioning client could not be started.'
        }

        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()

        if ($process.ExitCode -ne 0) {
            $sqlStateMatch = [regex]::Match(
                $stderr,
                '(?i)(?:SQL\s*STATE|SQLSTATE)\s*[:=]\s*([0-9A-Z]{5})')
            $sqlState = if ($sqlStateMatch.Success) {
                $sqlStateMatch.Groups[1].Value.ToUpperInvariant()
            } else {
                'UNAVAILABLE'
            }

            $errorCategory = 'UNCLASSIFIED_PSQL_ERROR'
            switch -Regex ($sqlState) {
                '^42501$' {
                    $errorCategory = 'INSUFFICIENT_PRIVILEGE'
                    break
                }
                '^42' {
                    $errorCategory = 'SQL_DEFINITION_OR_CATALOG_ERROR'
                    break
                }
                '^28' {
                    $errorCategory = 'AUTHENTICATION_ERROR'
                    break
                }
                '^08' {
                    $errorCategory = 'CONNECTION_ERROR'
                    break
                }
                '^23' {
                    $errorCategory = 'CONSTRAINT_ERROR'
                    break
                }
                '^XX' {
                    $errorCategory = 'DATABASE_INTERNAL_ERROR'
                    break
                }
            }

            $stderrLineCount = @(
                $stderr -split '\r?\n' |
                    Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
            ).Count
            $stderrBytes = [System.Text.Encoding]::UTF8.GetBytes($stderr)
            $sha256 = [System.Security.Cryptography.SHA256]::Create()
            $stderrHash = $null
            try {
                $stderrHash = $sha256.ComputeHash($stderrBytes)
                $stderrDigest = [System.BitConverter]::ToString($stderrHash).Replace('-', '').ToLowerInvariant()
            }
            finally {
                if ($null -ne $stderrHash) {
                    [System.Array]::Clear($stderrHash, 0, $stderrHash.Length)
                }
                [System.Array]::Clear($stderrBytes, 0, $stderrBytes.Length)
                $sha256.Dispose()
            }

            throw ('The local PostgreSQL O-46 authorization command failed; psql exit code=' +
                [string]$process.ExitCode + '; SQLSTATE=' + $sqlState +
                '; category=' + $errorCategory + '; stderr_lines=' + [string]$stderrLineCount +
                '; stderr_sha256=' + $stderrDigest + '. Raw database diagnostics were discarded.')
        }

        return $stdout.Trim()
    }
    finally {
        $startInfo.EnvironmentVariables.Remove('PGPASSWORD')
        $process.Dispose()
    }
}

$state = $null
try {
    $currentAdminSid = Assert-LocalAdministrator
    if (-not $OperatorConfirmsDesignatedCentralHost) {
        throw 'This operation requires -OperatorConfirmsDesignatedCentralHost and an explicit typed confirmation.'
    }
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw 'The immutable central PostgreSQL installer state is missing.'
    }
    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.Status -ne 'ready' -or
        $state.DatabaseName -ne 'mdgsm' -or
        $state.RuntimeLogin -ne 'mdgsm_api_runtime' -or
        [int]$state.PostgreSqlMajor -ne 18 -or
        [string]$state.PostgreSqlFullVersion -ne '18.7' -or
        [string]$state.ServiceStartName -ne 'NT AUTHORITY\LocalService' -or
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$' -or
        [string]$state.PostgreSqlSystemIdentifier -cne $ExpectedSystemIdentifier) {
        throw 'The local installer state, requested cluster identity, or managed PostgreSQL version does not match the authorized target.'
    }
    if ([string]$state.ProvisioningAdminSid -cne $currentAdminSid) {
        throw 'Only the original provisioning administrator may use the protected cluster credential for this local DBA operation.'
    }
    if (-not (Test-Path -LiteralPath $adminSecretPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $psqlPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $pgControlDataPath -PathType Leaf)) {
        throw 'The protected provisioning credential or managed PostgreSQL client binaries are missing.'
    }

    $postgresService = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction Stop
    $expectedPgCtl = [System.IO.Path]::GetFullPath((Join-Path $pgRoot 'bin\pg_ctl.exe'))
    if ($postgresService.State -ne 'Running' -or
        -not [string]::Equals(([string]$postgresService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
        [string]$postgresService.PathName -notmatch [regex]::Escape($expectedPgCtl) -or
        [string]$postgresService.PathName -notmatch [regex]::Escape([System.IO.Path]::GetFullPath($pgDataDirectory))) {
        throw 'The managed PostgreSQL service is not running from the exact product binaries/data directory under LocalService.'
    }

    $controlOutput = & $pgControlDataPath $pgDataDirectory 2>$null
    $controlExitCode = $LASTEXITCODE
    $systemMatch = [regex]::Match((@($controlOutput) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
    if ($controlExitCode -ne 0 -or -not $systemMatch.Success -or $systemMatch.Groups[1].Value -cne $ExpectedSystemIdentifier) {
        throw 'The on-disk PostgreSQL system identifier does not match the explicitly confirmed target.'
    }

    $adminBundle = (Unprotect-ClusterCredential $adminSecretPath) | ConvertFrom-Json
    $adminPassword = [string]$adminBundle.SuperuserPassword
    if ([string]::IsNullOrWhiteSpace($adminPassword)) {
        throw 'The protected PostgreSQL maintenance credential is invalid.'
    }

    $sqlDirectory = Join-Path $stateDirectory 'O46'
    if (-not (Test-Path -LiteralPath $sqlDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $sqlDirectory -Force | Out-Null
    }
    $sqlPath = Join-Path $sqlDirectory ('o46-local-dba-' + [Guid]::NewGuid().ToString('N') + '.sql')

    $targetIdentitySql = @'
SELECT session_user || '|' || current_user || '|' || current_database() || '|' ||
       split_part(current_setting('server_version'), ' ', 1) || '|' ||
       pg_catalog.host(pg_catalog.inet_server_addr()) || '|' ||
       (SELECT system_identifier::text FROM pg_catalog.pg_control_system())
'@
    $targetIdentity = Invoke-Psql 'mdgsm' $targetIdentitySql
    $expectedTarget = 'postgres|postgres|mdgsm|18.7|127.0.0.1|' + $ExpectedSystemIdentifier
    if ($targetIdentity -cne $expectedTarget) {
        throw 'The live PostgreSQL session/database/version/address/system-identifier tuple did not match the confirmed central target.'
    }

    $stateQuery = @'
SELECT CASE
    WHEN NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
     AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
     AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
     AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_bootstrap_executor')
     AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='identity_bootstrap'
           OR p.proname IN ('issue_initial_owner_challenge_v1','claim_initial_product_owner_v1'))
     AND EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='mdgsm_api_runtime' AND r.rolcanlogin AND NOT r.rolsuper
          AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication
          AND NOT r.rolbypassrls AND r.rolinherit)
     AND EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='mdgsm_runtime' AND NOT r.rolcanlogin AND NOT r.rolsuper
          AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication
          AND NOT r.rolbypassrls AND NOT r.rolinherit)
     AND (
        SELECT count(*) FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_api_runtime'
     )=1
     AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_runtime')
     AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE granted.rolname='mdgsm_runtime' AND member.rolname<>'mdgsm_api_runtime')
     AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_api_runtime')
     AND EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE member.rolname='mdgsm_api_runtime' AND granted.rolname='mdgsm_runtime'
          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)
    THEN 'UNINITIALIZED'
    WHEN
        (SELECT count(*) FROM pg_catalog.pg_roles WHERE rolname IN
            ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner'))=2
        AND EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r
            WHERE r.rolname='mdgsm_api_runtime' AND r.rolcanlogin AND NOT r.rolsuper
              AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication
              AND NOT r.rolbypassrls AND r.rolinherit)
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r
            WHERE r.rolname='mdgsm_runtime' AND NOT r.rolcanlogin AND NOT r.rolsuper
              AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication
              AND NOT r.rolbypassrls AND NOT r.rolinherit)
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname='mdgsm_bootstrap_executor'
              AND NOT r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb
              AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname='mdgsm_identity_bootstrap_fn_owner'
              AND NOT r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb
              AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)
        AND (
            SELECT count(*) FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            WHERE member.rolname='mdgsm_api_runtime'
        )=2
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
            WHERE member.rolname='mdgsm_api_runtime' AND granted.rolname='mdgsm_runtime'
              AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
            WHERE member.rolname='mdgsm_api_runtime' AND granted.rolname='mdgsm_bootstrap_executor'
              AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option)
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            WHERE member.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner','mdgsm_runtime'))
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
            WHERE granted.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
              AND member.rolname<>'mdgsm_api_runtime')
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
            WHERE granted.rolname='mdgsm_api_runtime')
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            WHERE granted.rolname='mdgsm_runtime'
              AND member.rolname<>'mdgsm_api_runtime')
        AND (
            SELECT pg_catalog.pg_get_userbyid(n.nspowner)
            FROM pg_catalog.pg_namespace n WHERE n.nspname='identity_bootstrap'
        )='mdgsm_identity_bootstrap_fn_owner'
        AND pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor',
            (SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),'USAGE')
        AND NOT pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor',
            (SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),'CREATE')
        AND NOT pg_catalog.has_schema_privilege('mdgsm_api_runtime',
            (SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),'USAGE')
        AND NOT pg_catalog.has_schema_privilege('mdgsm_runtime',
            (SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),'USAGE')
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r
            WHERE r.rolname='migration_runner'
              AND pg_catalog.has_schema_privilege(r.oid,
                (SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),'USAGE'))
        AND NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_namespace n
            CROSS JOIN LATERAL pg_catalog.aclexplode(
                COALESCE(n.nspacl,pg_catalog.acldefault('n',n.nspowner))
            ) a
            WHERE n.nspname='identity_bootstrap'
              AND (
                a.grantee=0
                OR (a.grantee<>n.nspowner
                    AND a.grantee<>(SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'))
                OR (a.grantee=(SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                    AND (a.privilege_type<>'USAGE' OR a.is_grantable))
                OR (a.grantee=n.nspowner
                    AND (a.privilege_type NOT IN ('USAGE','CREATE') OR a.is_grantable))
              )
        )
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_class c
            JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
            WHERE n.nspname='identity_bootstrap' AND c.relkind IN ('r','p','v','m','f')
              AND (
                pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'SELECT')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'INSERT')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'UPDATE')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'DELETE')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'TRUNCATE')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'REFERENCES')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'TRIGGER')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'MAINTAIN')
                OR pg_catalog.has_any_column_privilege('mdgsm_bootstrap_executor',c.oid,'SELECT')
                OR pg_catalog.has_any_column_privilege('mdgsm_bootstrap_executor',c.oid,'INSERT')
                OR pg_catalog.has_any_column_privilege('mdgsm_bootstrap_executor',c.oid,'UPDATE')
                OR pg_catalog.has_any_column_privilege('mdgsm_bootstrap_executor',c.oid,'REFERENCES')
              )
        )
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_class c
            JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
            WHERE n.nspname='identity_bootstrap' AND c.relkind='S'
              AND (
                pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor',c.oid,'USAGE')
                OR pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor',c.oid,'SELECT')
                OR pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor',c.oid,'UPDATE')
              )
        )
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_default_acl d
            WHERE d.defaclrole IN (
                SELECT oid FROM pg_catalog.pg_roles
                WHERE rolname IN ('mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor')
            )
            AND (
                d.defaclnamespace=0
                OR d.defaclnamespace=(SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
            )
        )
        AND (
            SELECT CASE WHEN count(*)=0 THEN true
                WHEN count(*)=2
                 AND count(*) FILTER (WHERE p.proname='issue_initial_owner_challenge_v1'
                    AND pg_catalog.pg_get_function_identity_arguments(p.oid)='uuid, uuid, uuid, uuid, text, text, bytea, bytea')=1
                 AND count(*) FILTER (WHERE p.proname='claim_initial_product_owner_v1'
                    AND pg_catalog.pg_get_function_identity_arguments(p.oid)='uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea')=1
                 AND bool_and(pg_catalog.pg_get_userbyid(p.proowner)='mdgsm_identity_bootstrap_fn_owner')
                 AND bool_and(p.provolatile='v' AND p.prosecdef)
                 AND bool_and('search_path=pg_catalog, pg_temp'=ANY(COALESCE(p.proconfig,ARRAY[]::text[])))
                 AND bool_and(NOT pg_catalog.has_function_privilege('mdgsm_api_runtime',p.oid,'EXECUTE'))
                 AND bool_and(pg_catalog.has_function_privilege('mdgsm_bootstrap_executor',p.oid,'EXECUTE'))
                 AND NOT EXISTS (
                    SELECT 1 FROM pg_catalog.pg_proc x
                    JOIN pg_catalog.pg_namespace xn ON xn.oid=x.pronamespace
                    CROSS JOIN LATERAL pg_catalog.aclexplode(COALESCE(x.proacl,pg_catalog.acldefault('f',x.proowner))) a
                    WHERE xn.nspname='identity_bootstrap' AND a.grantee=0 AND a.privilege_type='EXECUTE')
                THEN true ELSE false END
            FROM pg_catalog.pg_proc p
            JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap'
        )
    THEN 'EXACT'
    ELSE 'BLOCKED'
END
'@
    $o46State = Invoke-Psql 'mdgsm' $stateQuery

    if ($o46State -eq 'UNINITIALIZED') {
        $expectedConfirmation = "APPLY O46 AUTHORIZATION ON " + $env:COMPUTERNAME
        if ($TypedHostConfirmation -cne $expectedConfirmation) {
            throw 'The typed target-host confirmation did not match; no O-46 database change was attempted.'
        }

        $applySql = @'
BEGIN;
DO $o46$
DECLARE
    v_api_memberships integer;
BEGIN
    IF current_database()<>'mdgsm'
       OR session_user<>'postgres'
       OR current_user<>'postgres'
       OR split_part(current_setting('server_version'),' ',1)<>'18.7'
    THEN RAISE EXCEPTION 'O-46 provisioning target identity mismatch'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='mdgsm_api_runtime' AND r.rolcanlogin
          AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls AND r.rolinherit
    ) THEN RAISE EXCEPTION 'API LOGIN attributes are not exact'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='mdgsm_runtime' AND NOT r.rolcanlogin AND NOT r.rolsuper
          AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication
          AND NOT r.rolbypassrls AND NOT r.rolinherit
    ) THEN RAISE EXCEPTION 'Runtime group attributes are not exact'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_runtime')
    THEN RAISE EXCEPTION 'mdgsm_runtime has an unexpected parent membership'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE granted.rolname='mdgsm_runtime' AND member.rolname<>'mdgsm_api_runtime')
    THEN RAISE EXCEPTION 'mdgsm_runtime has a member other than mdgsm_api_runtime'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_api_runtime')
    THEN RAISE EXCEPTION 'Another role was granted mdgsm_api_runtime'; END IF;

    SELECT count(*) INTO v_api_memberships
    FROM pg_catalog.pg_auth_members m
    JOIN pg_catalog.pg_roles member ON member.oid=m.member
    WHERE member.rolname='mdgsm_api_runtime';
    IF v_api_memberships<>1 OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE member.rolname='mdgsm_api_runtime' AND granted.rolname='mdgsm_runtime'
          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option
    ) THEN RAISE EXCEPTION 'The existing API-to-runtime membership is not the single exact base edge'; END IF;

    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname IN
        ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner'))
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
       OR EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p
            JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap'
               OR p.proname IN ('issue_initial_owner_challenge_v1','claim_initial_product_owner_v1'))
    THEN RAISE EXCEPTION 'O-46 state changed after preflight or is partially present'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_runtime'
    ) THEN RAISE EXCEPTION 'mdgsm_runtime has an unexpected parent-role membership'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE granted.rolname='mdgsm_runtime' AND member.rolname<>'mdgsm_api_runtime'
    ) THEN RAISE EXCEPTION 'mdgsm_runtime has members other than mdgsm_api_runtime'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_api_runtime'
    ) THEN RAISE EXCEPTION 'Another role was granted mdgsm_api_runtime'; END IF;

    EXECUTE 'CREATE ROLE mdgsm_identity_bootstrap_fn_owner NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS';
    EXECUTE 'CREATE ROLE mdgsm_bootstrap_executor NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS';
    EXECUTE 'CREATE SCHEMA identity_bootstrap AUTHORIZATION mdgsm_identity_bootstrap_fn_owner';
    EXECUTE 'GRANT USAGE ON SCHEMA identity_bootstrap TO mdgsm_bootstrap_executor';
    EXECUTE 'GRANT mdgsm_bootstrap_executor TO mdgsm_api_runtime WITH ADMIN FALSE, INHERIT FALSE, SET TRUE';
END
$o46$;
COMMIT;
'@
        if ($PSCmdlet.ShouldProcess(
            ("PostgreSQL 18.7 system identifier " + $ExpectedSystemIdentifier + " on " + $env:COMPUTERNAME),
            'Create the two NOLOGIN O-46 roles, identity_bootstrap schema, exact schema USAGE, and the single SET-only API membership')) {
            $applied = Invoke-Psql 'mdgsm' $applySql
            $verifiedState = Invoke-Psql 'mdgsm' $stateQuery
            if ($verifiedState -ne 'EXACT') {
                throw 'The post-change O-46 authorization state did not match the exact expected contract; do not retry or repair automatically.'
            }
            Write-Output 'O46_STATE=EXACT'
            Write-Output ('POSTGRESQL_SYSTEM_IDENTIFIER=' + $ExpectedSystemIdentifier)
            Write-Output 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION'
            Write-Output 'MIGRATIONS_0010_0017=NOT_APPLIED'
            Write-Output 'ROUTINES=NOT_CREATED'
            Write-Output 'PRODUCT_RUNTIME=NOT_ACTIVATED'
        }
        else {
            Write-Output 'O46_STATE=UNINITIALIZED'
            Write-Output 'O46_CHANGE=NOT_APPLIED'
        }
    }
    elseif ($o46State -eq 'EXACT') {
        Write-Output 'O46_STATE=EXACT'
        Write-Output ('POSTGRESQL_SYSTEM_IDENTIFIER=' + $ExpectedSystemIdentifier)
        Write-Output 'O46_CHANGE=NO_OP_ALREADY_EXACT'
    }
    else {
        throw 'The O-46 database state is partial or drifted. No role, schema, membership or ACL repair is attempted.'
    }

    Write-Output 'NOTE=This local DBA operation does not apply Migration 0010 or 0017 and does not create Issue/Claim routines, bind Product Owner, enable Wizard, G1, Runtime, API routes or Go-Live.'
}
catch {
    # These messages are deliberately limited to an exception type and the
    # script's own redacted message. PostgreSQL stderr, credentials and SQL are
    # never copied to the transcript.
    Write-Output ('O46_ERROR_TYPE=' + $_.Exception.GetType().Name)
    Write-Output ('O46_ERROR_MESSAGE=' + $_.Exception.Message)
    throw
}
finally {
    $adminPassword = $null
    if (-not [string]::IsNullOrWhiteSpace($sqlPath) -and (Test-Path -LiteralPath $sqlPath)) {
        Remove-Item -LiteralPath $sqlPath -Force -ErrorAction SilentlyContinue
    }
}
 { 'INSUFFICIENT_PRIVILEGE'; break }
                '^42' { 'SQL_DEFINITION_OR_CATALOG_ERROR'; break }
                '^28' { 'AUTHENTICATION_ERROR'; break }
                '^08' { 'CONNECTION_ERROR'; break }
                '^23' { 'CONSTRAINT_ERROR'; break }
                '^XX' { 'DATABASE_INTERNAL_ERROR'; break }
                default { 'UNCLASSIFIED_PSQL_ERROR' }
            }
            $stderrLineCount = @($stderr -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
            $stderrBytes = [System.Text.Encoding]::UTF8.GetBytes($stderr)
            $sha256 = [System.Security.Cryptography.SHA256]::Create()
            try {
                $stderrHash = $sha256.ComputeHash($stderrBytes)
                $stderrDigest = [System.BitConverter]::ToString($stderrHash).Replace('-', '').ToLowerInvariant()
            }
            finally {
                if ($null -ne $stderrHash) { [System.Array]::Clear($stderrHash, 0, $stderrHash.Length) }
                [System.Array]::Clear($stderrBytes, 0, $stderrBytes.Length)
                $sha256.Dispose()
            }
            throw ('The local PostgreSQL O-46 authorization command failed; psql exit code=' +
                [string]$process.ExitCode + '; SQLSTATE=' + $sqlState +
                '; category=' + $errorCategory + '; stderr_lines=' + [string]$stderrLineCount +
                '; stderr_sha256=' + $stderrDigest + '. Raw database diagnostics were discarded.')
        }
        return $stdout.Trim()
    }
    finally {
        $startInfo.EnvironmentVariables.Remove('PGPASSWORD')
        $process.Dispose()
    }
}

$state = $null
try {
    $currentAdminSid = Assert-LocalAdministrator
    if (-not $OperatorConfirmsDesignatedCentralHost) {
        throw 'This operation requires -OperatorConfirmsDesignatedCentralHost and an explicit typed confirmation.'
    }
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw 'The immutable central PostgreSQL installer state is missing.'
    }
    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.Status -ne 'ready' -or
        $state.DatabaseName -ne 'mdgsm' -or
        $state.RuntimeLogin -ne 'mdgsm_api_runtime' -or
        [int]$state.PostgreSqlMajor -ne 18 -or
        [string]$state.PostgreSqlFullVersion -ne '18.7' -or
        [string]$state.ServiceStartName -ne 'NT AUTHORITY\LocalService' -or
        [string]$state.PostgreSqlSystemIdentifier -notmatch '^\d{10,20}$' -or
        [string]$state.PostgreSqlSystemIdentifier -cne $ExpectedSystemIdentifier) {
        throw 'The local installer state, requested cluster identity, or managed PostgreSQL version does not match the authorized target.'
    }
    if ([string]$state.ProvisioningAdminSid -cne $currentAdminSid) {
        throw 'Only the original provisioning administrator may use the protected cluster credential for this local DBA operation.'
    }
    if (-not (Test-Path -LiteralPath $adminSecretPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $psqlPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $pgControlDataPath -PathType Leaf)) {
        throw 'The protected provisioning credential or managed PostgreSQL client binaries are missing.'
    }

    $postgresService = Get-CimInstance -ClassName Win32_Service -Filter "Name='$pgServiceName'" -ErrorAction Stop
    $expectedPgCtl = [System.IO.Path]::GetFullPath((Join-Path $pgRoot 'bin\pg_ctl.exe'))
    if ($postgresService.State -ne 'Running' -or
        -not [string]::Equals(([string]$postgresService.StartName).Trim(), 'NT AUTHORITY\LocalService', [StringComparison]::OrdinalIgnoreCase) -or
        [string]$postgresService.PathName -notmatch [regex]::Escape($expectedPgCtl) -or
        [string]$postgresService.PathName -notmatch [regex]::Escape([System.IO.Path]::GetFullPath($pgDataDirectory))) {
        throw 'The managed PostgreSQL service is not running from the exact product binaries/data directory under LocalService.'
    }

    $controlOutput = & $pgControlDataPath $pgDataDirectory 2>$null
    $controlExitCode = $LASTEXITCODE
    $systemMatch = [regex]::Match((@($controlOutput) -join [Environment]::NewLine), '(?m)^\s*Database system identifier:\s*(\d{10,20})\s*$')
    if ($controlExitCode -ne 0 -or -not $systemMatch.Success -or $systemMatch.Groups[1].Value -cne $ExpectedSystemIdentifier) {
        throw 'The on-disk PostgreSQL system identifier does not match the explicitly confirmed target.'
    }

    $adminBundle = (Unprotect-ClusterCredential $adminSecretPath) | ConvertFrom-Json
    $adminPassword = [string]$adminBundle.SuperuserPassword
    if ([string]::IsNullOrWhiteSpace($adminPassword)) {
        throw 'The protected PostgreSQL maintenance credential is invalid.'
    }

    $sqlDirectory = Join-Path $stateDirectory 'O46'
    if (-not (Test-Path -LiteralPath $sqlDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $sqlDirectory -Force | Out-Null
    }
    $sqlPath = Join-Path $sqlDirectory ('o46-local-dba-' + [Guid]::NewGuid().ToString('N') + '.sql')

    $targetIdentitySql = @'
SELECT session_user || '|' || current_user || '|' || current_database() || '|' ||
       split_part(current_setting('server_version'), ' ', 1) || '|' ||
       pg_catalog.host(pg_catalog.inet_server_addr()) || '|' ||
       (SELECT system_identifier::text FROM pg_catalog.pg_control_system())
'@
    $targetIdentity = Invoke-Psql 'mdgsm' $targetIdentitySql
    $expectedTarget = 'postgres|postgres|mdgsm|18.7|127.0.0.1|' + $ExpectedSystemIdentifier
    if ($targetIdentity -cne $expectedTarget) {
        throw 'The live PostgreSQL session/database/version/address/system-identifier tuple did not match the confirmed central target.'
    }

    $stateQuery = @'
SELECT CASE
    WHEN NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
     AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='mdgsm_identity_bootstrap_fn_owner')
     AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
     AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_bootstrap_executor')
     AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='identity_bootstrap'
           OR p.proname IN ('issue_initial_owner_challenge_v1','claim_initial_product_owner_v1'))
     AND EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='mdgsm_api_runtime' AND r.rolcanlogin AND NOT r.rolsuper
          AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication
          AND NOT r.rolbypassrls AND r.rolinherit)
     AND EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='mdgsm_runtime' AND NOT r.rolcanlogin AND NOT r.rolsuper
          AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication
          AND NOT r.rolbypassrls AND NOT r.rolinherit)
     AND (
        SELECT count(*) FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_api_runtime'
     )=1
     AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_runtime')
     AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE granted.rolname='mdgsm_runtime' AND member.rolname<>'mdgsm_api_runtime')
     AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_api_runtime')
     AND EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE member.rolname='mdgsm_api_runtime' AND granted.rolname='mdgsm_runtime'
          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)
    THEN 'UNINITIALIZED'
    WHEN
        (SELECT count(*) FROM pg_catalog.pg_roles WHERE rolname IN
            ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner'))=2
        AND EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r
            WHERE r.rolname='mdgsm_api_runtime' AND r.rolcanlogin AND NOT r.rolsuper
              AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication
              AND NOT r.rolbypassrls AND r.rolinherit)
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r
            WHERE r.rolname='mdgsm_runtime' AND NOT r.rolcanlogin AND NOT r.rolsuper
              AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication
              AND NOT r.rolbypassrls AND NOT r.rolinherit)
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname='mdgsm_bootstrap_executor'
              AND NOT r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb
              AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname='mdgsm_identity_bootstrap_fn_owner'
              AND NOT r.rolcanlogin AND NOT r.rolsuper AND NOT r.rolcreatedb
              AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit)
        AND (
            SELECT count(*) FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            WHERE member.rolname='mdgsm_api_runtime'
        )=2
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
            WHERE member.rolname='mdgsm_api_runtime' AND granted.rolname='mdgsm_runtime'
              AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option)
        AND EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
            WHERE member.rolname='mdgsm_api_runtime' AND granted.rolname='mdgsm_bootstrap_executor'
              AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option)
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            WHERE member.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner','mdgsm_runtime'))
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
            WHERE granted.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner')
              AND member.rolname<>'mdgsm_api_runtime')
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
            WHERE granted.rolname='mdgsm_api_runtime')
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members m
            JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
            JOIN pg_catalog.pg_roles member ON member.oid=m.member
            WHERE granted.rolname='mdgsm_runtime'
              AND member.rolname<>'mdgsm_api_runtime')
        AND (
            SELECT pg_catalog.pg_get_userbyid(n.nspowner)
            FROM pg_catalog.pg_namespace n WHERE n.nspname='identity_bootstrap'
        )='mdgsm_identity_bootstrap_fn_owner'
        AND pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor',
            (SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),'USAGE')
        AND NOT pg_catalog.has_schema_privilege('mdgsm_bootstrap_executor',
            (SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),'CREATE')
        AND NOT pg_catalog.has_schema_privilege('mdgsm_api_runtime',
            (SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),'USAGE')
        AND NOT pg_catalog.has_schema_privilege('mdgsm_runtime',
            (SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),'USAGE')
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_roles r
            WHERE r.rolname='migration_runner'
              AND pg_catalog.has_schema_privilege(r.oid,
                (SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap'),'USAGE'))
        AND NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_namespace n
            CROSS JOIN LATERAL pg_catalog.aclexplode(
                COALESCE(n.nspacl,pg_catalog.acldefault('n',n.nspowner))
            ) a
            WHERE n.nspname='identity_bootstrap'
              AND (
                a.grantee=0
                OR (a.grantee<>n.nspowner
                    AND a.grantee<>(SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor'))
                OR (a.grantee=(SELECT oid FROM pg_catalog.pg_roles WHERE rolname='mdgsm_bootstrap_executor')
                    AND (a.privilege_type<>'USAGE' OR a.is_grantable))
                OR (a.grantee=n.nspowner
                    AND (a.privilege_type NOT IN ('USAGE','CREATE') OR a.is_grantable))
              )
        )
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_class c
            JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
            WHERE n.nspname='identity_bootstrap' AND c.relkind IN ('r','p','v','m','f')
              AND (
                pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'SELECT')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'INSERT')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'UPDATE')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'DELETE')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'TRUNCATE')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'REFERENCES')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'TRIGGER')
                OR pg_catalog.has_table_privilege('mdgsm_bootstrap_executor',c.oid,'MAINTAIN')
                OR pg_catalog.has_any_column_privilege('mdgsm_bootstrap_executor',c.oid,'SELECT')
                OR pg_catalog.has_any_column_privilege('mdgsm_bootstrap_executor',c.oid,'INSERT')
                OR pg_catalog.has_any_column_privilege('mdgsm_bootstrap_executor',c.oid,'UPDATE')
                OR pg_catalog.has_any_column_privilege('mdgsm_bootstrap_executor',c.oid,'REFERENCES')
              )
        )
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_class c
            JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
            WHERE n.nspname='identity_bootstrap' AND c.relkind='S'
              AND (
                pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor',c.oid,'USAGE')
                OR pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor',c.oid,'SELECT')
                OR pg_catalog.has_sequence_privilege('mdgsm_bootstrap_executor',c.oid,'UPDATE')
              )
        )
        AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_default_acl d
            WHERE d.defaclrole IN (
                SELECT oid FROM pg_catalog.pg_roles
                WHERE rolname IN ('mdgsm_identity_bootstrap_fn_owner','mdgsm_bootstrap_executor')
            )
            AND (
                d.defaclnamespace=0
                OR d.defaclnamespace=(SELECT oid FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
            )
        )
        AND (
            SELECT CASE WHEN count(*)=0 THEN true
                WHEN count(*)=2
                 AND count(*) FILTER (WHERE p.proname='issue_initial_owner_challenge_v1'
                    AND pg_catalog.pg_get_function_identity_arguments(p.oid)='uuid, uuid, uuid, uuid, text, text, bytea, bytea')=1
                 AND count(*) FILTER (WHERE p.proname='claim_initial_product_owner_v1'
                    AND pg_catalog.pg_get_function_identity_arguments(p.oid)='uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea')=1
                 AND bool_and(pg_catalog.pg_get_userbyid(p.proowner)='mdgsm_identity_bootstrap_fn_owner')
                 AND bool_and(p.provolatile='v' AND p.prosecdef)
                 AND bool_and('search_path=pg_catalog, pg_temp'=ANY(COALESCE(p.proconfig,ARRAY[]::text[])))
                 AND bool_and(NOT pg_catalog.has_function_privilege('mdgsm_api_runtime',p.oid,'EXECUTE'))
                 AND bool_and(pg_catalog.has_function_privilege('mdgsm_bootstrap_executor',p.oid,'EXECUTE'))
                 AND NOT EXISTS (
                    SELECT 1 FROM pg_catalog.pg_proc x
                    JOIN pg_catalog.pg_namespace xn ON xn.oid=x.pronamespace
                    CROSS JOIN LATERAL pg_catalog.aclexplode(COALESCE(x.proacl,pg_catalog.acldefault('f',x.proowner))) a
                    WHERE xn.nspname='identity_bootstrap' AND a.grantee=0 AND a.privilege_type='EXECUTE')
                THEN true ELSE false END
            FROM pg_catalog.pg_proc p
            JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap'
        )
    THEN 'EXACT'
    ELSE 'BLOCKED'
END
'@
    $o46State = Invoke-Psql 'mdgsm' $stateQuery

    if ($o46State -eq 'UNINITIALIZED') {
        $expectedConfirmation = "APPLY O46 AUTHORIZATION ON " + $env:COMPUTERNAME
        if ($TypedHostConfirmation -cne $expectedConfirmation) {
            throw 'The typed target-host confirmation did not match; no O-46 database change was attempted.'
        }

        $applySql = @'
BEGIN;
DO $o46$
DECLARE
    v_api_memberships integer;
BEGIN
    IF current_database()<>'mdgsm'
       OR session_user<>'postgres'
       OR current_user<>'postgres'
       OR split_part(current_setting('server_version'),' ',1)<>'18.7'
    THEN RAISE EXCEPTION 'O-46 provisioning target identity mismatch'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='mdgsm_api_runtime' AND r.rolcanlogin
          AND NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole
          AND NOT r.rolreplication AND NOT r.rolbypassrls AND r.rolinherit
    ) THEN RAISE EXCEPTION 'API LOGIN attributes are not exact'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles r
        WHERE r.rolname='mdgsm_runtime' AND NOT r.rolcanlogin AND NOT r.rolsuper
          AND NOT r.rolcreatedb AND NOT r.rolcreaterole AND NOT r.rolreplication
          AND NOT r.rolbypassrls AND NOT r.rolinherit
    ) THEN RAISE EXCEPTION 'Runtime group attributes are not exact'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_runtime')
    THEN RAISE EXCEPTION 'mdgsm_runtime has an unexpected parent membership'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE granted.rolname='mdgsm_runtime' AND member.rolname<>'mdgsm_api_runtime')
    THEN RAISE EXCEPTION 'mdgsm_runtime has a member other than mdgsm_api_runtime'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_api_runtime')
    THEN RAISE EXCEPTION 'Another role was granted mdgsm_api_runtime'; END IF;

    SELECT count(*) INTO v_api_memberships
    FROM pg_catalog.pg_auth_members m
    JOIN pg_catalog.pg_roles member ON member.oid=m.member
    WHERE member.rolname='mdgsm_api_runtime';
    IF v_api_memberships<>1 OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE member.rolname='mdgsm_api_runtime' AND granted.rolname='mdgsm_runtime'
          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option
    ) THEN RAISE EXCEPTION 'The existing API-to-runtime membership is not the single exact base edge'; END IF;

    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname IN
        ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner'))
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname='identity_bootstrap')
       OR EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc p
            JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
            WHERE n.nspname='identity_bootstrap'
               OR p.proname IN ('issue_initial_owner_challenge_v1','claim_initial_product_owner_v1'))
    THEN RAISE EXCEPTION 'O-46 state changed after preflight or is partially present'; END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE member.rolname='mdgsm_runtime'
    ) THEN RAISE EXCEPTION 'mdgsm_runtime has an unexpected parent-role membership'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        JOIN pg_catalog.pg_roles member ON member.oid=m.member
        WHERE granted.rolname='mdgsm_runtime' AND member.rolname<>'mdgsm_api_runtime'
    ) THEN RAISE EXCEPTION 'mdgsm_runtime has members other than mdgsm_api_runtime'; END IF;
    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members m
        JOIN pg_catalog.pg_roles granted ON granted.oid=m.roleid
        WHERE granted.rolname='mdgsm_api_runtime'
    ) THEN RAISE EXCEPTION 'Another role was granted mdgsm_api_runtime'; END IF;

    EXECUTE 'CREATE ROLE mdgsm_identity_bootstrap_fn_owner NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS';
    EXECUTE 'CREATE ROLE mdgsm_bootstrap_executor NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS';
    EXECUTE 'CREATE SCHEMA identity_bootstrap AUTHORIZATION mdgsm_identity_bootstrap_fn_owner';
    EXECUTE 'GRANT USAGE ON SCHEMA identity_bootstrap TO mdgsm_bootstrap_executor';
    EXECUTE 'GRANT mdgsm_bootstrap_executor TO mdgsm_api_runtime WITH ADMIN FALSE, INHERIT FALSE, SET TRUE';
END
$o46$;
COMMIT;
'@
        if ($PSCmdlet.ShouldProcess(
            ("PostgreSQL 18.7 system identifier " + $ExpectedSystemIdentifier + " on " + $env:COMPUTERNAME),
            'Create the two NOLOGIN O-46 roles, identity_bootstrap schema, exact schema USAGE, and the single SET-only API membership')) {
            $applied = Invoke-Psql 'mdgsm' $applySql
            $verifiedState = Invoke-Psql 'mdgsm' $stateQuery
            if ($verifiedState -ne 'EXACT') {
                throw 'The post-change O-46 authorization state did not match the exact expected contract; do not retry or repair automatically.'
            }
            Write-Output 'O46_STATE=EXACT'
            Write-Output ('POSTGRESQL_SYSTEM_IDENTIFIER=' + $ExpectedSystemIdentifier)
            Write-Output 'O46_CHANGE=APPLIED_BY_EXPLICIT_LOCAL_DBA_OPERATION'
            Write-Output 'MIGRATIONS_0010_0017=NOT_APPLIED'
            Write-Output 'ROUTINES=NOT_CREATED'
            Write-Output 'PRODUCT_RUNTIME=NOT_ACTIVATED'
        }
        else {
            Write-Output 'O46_STATE=UNINITIALIZED'
            Write-Output 'O46_CHANGE=NOT_APPLIED'
        }
    }
    elseif ($o46State -eq 'EXACT') {
        Write-Output 'O46_STATE=EXACT'
        Write-Output ('POSTGRESQL_SYSTEM_IDENTIFIER=' + $ExpectedSystemIdentifier)
        Write-Output 'O46_CHANGE=NO_OP_ALREADY_EXACT'
    }
    else {
        throw 'The O-46 database state is partial or drifted. No role, schema, membership or ACL repair is attempted.'
    }

    Write-Output 'NOTE=This local DBA operation does not apply Migration 0010 or 0017 and does not create Issue/Claim routines, bind Product Owner, enable Wizard, G1, Runtime, API routes or Go-Live.'
}
catch {
    # These messages are deliberately limited to an exception type and the
    # script's own redacted message. PostgreSQL stderr, credentials and SQL are
    # never copied to the transcript.
    Write-Output ('O46_ERROR_TYPE=' + $_.Exception.GetType().Name)
    Write-Output ('O46_ERROR_MESSAGE=' + $_.Exception.Message)
    throw
}
finally {
    $adminPassword = $null
    if (-not [string]::IsNullOrWhiteSpace($sqlPath) -and (Test-Path -LiteralPath $sqlPath)) {
        Remove-Item -LiteralPath $sqlPath -Force -ErrorAction SilentlyContinue
    }
}
