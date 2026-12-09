[CmdletBinding()]
param(
    [switch]$Initialize
)

$ErrorActionPreference = 'Stop'

$ContainerName = 'wompi-payment-permissions-pg'
$ExpectedContainerId = '790e3c31633e6fc4088d4a293ac2951bd77dc89640a03cb0a6030ebb320adbeb'
$ExpectedImageId = 'sha256:ef257d85f76e48da1c64832459b59fcaba1a4dac97bf5d7450c77753542eee94'
$ExpectedPgData = 'C:\Users\proba\OneDrive\Desktop\wompi-payment-permissions-isolated\pgdata'
$ContainerDatabase = 'postgres'
$SetupFile = Join-Path $PSScriptRoot 'setup-synthetic-fixtures.sql'
$RevokeFile = Join-Path $PSScriptRoot 'revoke-client-payment-read.sql'
$RestoreFile = Join-Path $PSScriptRoot 'restore-observed-client-payment-read.sql'
$TestsFile = Join-Path $PSScriptRoot 'payment-read-permissions-tests.sql'

function Assert-NativeSuccess([string]$Label) {
    if ($LASTEXITCODE -ne 0) {
        throw "$Label failed with exit code $LASTEXITCODE"
    }
}

function Invoke-PsqlText([string]$Label, [string]$Sql) {
    Write-Host "`n--- $Label ---"
    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = @($Sql | & docker exec -i $ExpectedContainerId psql -X -v ON_ERROR_STOP=1 -U postgres -d $ContainerDatabase 2>&1)
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    foreach ($line in $output) {
        Write-Host $line
    }
    if ($exitCode -ne 0) {
        throw "$Label failed with psql exit code $exitCode"
    }
}

function Invoke-PsqlFile([string]$Label, [string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Required SQL file is missing: $Path"
    }
    Invoke-PsqlText $Label ([System.IO.File]::ReadAllText($Path))
}

function Get-PsqlOutput([string]$Sql) {
    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = @($Sql | & docker exec -i $ExpectedContainerId psql -X -v ON_ERROR_STOP=1 -U postgres -d $ContainerDatabase -A -t 2>&1)
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    if ($exitCode -ne 0) {
        throw "Read-only psql capture failed with exit code $exitCode"
    }
    return (($output | ForEach-Object { "$_" }) -join "`n").Trim()
}

function Get-DataSnapshot {
    $sql = @'
BEGIN READ ONLY;
SELECT 'orders|' || count(*) || '|' ||
       md5(coalesce(string_agg(to_jsonb(t)::text, E'\n' ORDER BY id), ''))
FROM public.orders t
UNION ALL
SELECT 'payments|' || count(*) || '|' ||
       md5(coalesce(string_agg(to_jsonb(t)::text, E'\n' ORDER BY id), ''))
FROM public.payments t
UNION ALL
SELECT 'payment_attempts|' || count(*) || '|' ||
       md5(coalesce(string_agg(to_jsonb(t)::text, E'\n' ORDER BY id), ''))
FROM public.payment_attempts t
ORDER BY 1;
ROLLBACK;
'@
    return Get-PsqlOutput $sql
}

function Get-RpcAclSnapshot {
    $sql = @'
BEGIN READ ONLY;
WITH signatures(signature) AS (VALUES
  ('public.claim_payment_session(uuid,uuid,uuid)'),
  ('public.complete_payment_session(uuid,uuid,text,text,text,timestamptz)'),
  ('public.complete_payment_session_with_provider_session(uuid,uuid,text,text,text,timestamptz,text,text,timestamptz)'),
  ('public.lookup_payment_link_session(text,uuid,uuid)'),
  ('public.process_verified_wompi_event(text,text,text,text,text,text,numeric,text,timestamptz,text)'),
  ('public.process_verified_wompi_event_after_requote(text,text,text,text,text,text,numeric,text,timestamptz,text)'),
  ('public.process_verified_wompi_event_by_provider_session(text,text,text,text,text,text,numeric,text,timestamptz,text,uuid,uuid)'),
  ('public.confirm_pending_order_requote(uuid,uuid,uuid,text,jsonb,jsonb,numeric,timestamptz)'),
  ('public.create_pending_order(uuid,uuid,jsonb)')
)
SELECT signatures.signature || '|' || coalesce(p.proacl::text, 'NULL')
FROM signatures
LEFT JOIN pg_proc p ON p.oid = to_regprocedure(signatures.signature)
ORDER BY signatures.signature;
ROLLBACK;
'@
    return Get-PsqlOutput $sql
}

function Get-AclAndMembershipSnapshot {
    $sql = @'
BEGIN READ ONLY;
SELECT 'T:' || c.relname || ':' || coalesce(c.relacl::text, 'NULL')
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN ('payments', 'payment_attempts')
UNION ALL
SELECT 'C:' || c.relname || '.' || a.attname || ':' || coalesce(a.attacl::text, 'NULL')
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
WHERE n.nspname = 'public'
  AND c.relname IN ('payments', 'payment_attempts')
UNION ALL
SELECT 'M:' || parent.rolname || '>' || member.rolname || ':' || m.admin_option::text
FROM pg_auth_members m
JOIN pg_roles parent ON parent.oid = m.roleid
JOIN pg_roles member ON member.oid = m.member
WHERE member.rolname IN ('anon', 'authenticated')
ORDER BY 1;
ROLLBACK;
'@
    return Get-PsqlOutput $sql
}

function Assert-Snapshots([string]$ExpectedData, [string]$ExpectedRpc, [string]$Label) {
    if ((Get-DataSnapshot) -cne $ExpectedData) {
        throw "$Label changed synthetic fixture rows"
    }
    if ((Get-RpcAclSnapshot) -cne $ExpectedRpc) {
        throw "$Label changed RPC ACLs"
    }
    Write-Host "PASS: $Label preserved fixture rows and RPC ACLs."
}

function Invoke-RestrictedTests([string]$Label) {
    $prefix = @'
SET wompi.review.owner_uid = '10000000-0000-0000-0000-000000000001';
SET wompi.review.owner_order_id = '00000000-0000-0000-0000-000000000001';
SET wompi.review.other_uid = '10000000-0000-0000-0000-000000000002';
SET wompi.review.other_order_id = '00000000-0000-0000-0000-000000000002';
'@
    if (-not (Test-Path -LiteralPath $TestsFile -PathType Leaf)) {
        throw "Required test SQL is missing: $TestsFile"
    }
    Invoke-PsqlText $Label ($prefix + [System.IO.File]::ReadAllText($TestsFile))
}

function Assert-ContainerTarget {
    $dockerCommand = Get-Command docker -ErrorAction Stop

    $contextName = (& $dockerCommand.Source context show).Trim()
    Assert-NativeSuccess 'docker context show'
    $contextJson = @(& $dockerCommand.Source context inspect $contextName)
    Assert-NativeSuccess 'docker context inspect'
    $contextInfo = ($contextJson -join "`n") | ConvertFrom-Json
    $endpoint = $contextInfo[0].Endpoints.docker.Host
    if ([string]::IsNullOrWhiteSpace($endpoint) -or $endpoint -notmatch '^npipe://') {
        throw "Refusing non-local Docker endpoint: $endpoint"
    }

    $os = (& $dockerCommand.Source info --format '{{.OperatingSystem}}').Trim()
    Assert-NativeSuccess 'docker info'
    if ($os -ne 'Docker Desktop') {
        throw "Refusing unexpected Docker engine: $os"
    }

    $actualId = (& $dockerCommand.Source inspect --format '{{.Id}}' $ContainerName).Trim()
    Assert-NativeSuccess 'inspect authorized container'
    if ($actualId -cne $ExpectedContainerId) {
        throw "Container ID mismatch for $ContainerName; refusing to run SQL"
    }

    $state = (& $dockerCommand.Source inspect --format '{{.State.Status}}' $ContainerName).Trim()
    Assert-NativeSuccess 'inspect container state'
    if ($state -ne 'running') {
        throw "Authorized container must already be running; script will not start it (state=$state)"
    }

    $network = (& $dockerCommand.Source inspect --format '{{.HostConfig.NetworkMode}}' $ContainerName).Trim()
    Assert-NativeSuccess 'inspect container network'
    if ($network -ne 'none') {
        throw "Refusing container with network mode '$network'"
    }

    $ports = (& $dockerCommand.Source inspect --format '{{json .NetworkSettings.Ports}}' $ContainerName).Trim()
    Assert-NativeSuccess 'inspect published ports'
    if ($ports -ne '{}') {
        throw "Refusing container with published ports: $ports"
    }

    $imageId = (& $dockerCommand.Source inspect --format '{{.Image}}' $ContainerName).Trim()
    Assert-NativeSuccess 'inspect container image'
    if ($imageId -cne $ExpectedImageId) {
        throw "Container image ID mismatch; refusing to run SQL"
    }

    $mount = (& $dockerCommand.Source inspect --format '{{range .Mounts}}{{.Type}}|{{.Source}}|{{.Destination}}{{end}}' $ContainerName).Trim()
    Assert-NativeSuccess 'inspect container mount'
    $expectedMount = "bind|$ExpectedPgData|/var/lib/postgresql/data"
    if ($mount -ine $expectedMount) {
        throw "Unexpected container storage mount; refusing to run SQL"
    }

    if (-not (Test-Path -LiteralPath $ExpectedPgData -PathType Container)) {
        throw "Expected synthetic PGDATA bind directory is missing"
    }

    Write-Host "PASS: local Docker endpoint and exact authorized container verified."
    Write-Host "Container=$ContainerName ID=$actualId image=$imageId network=none ports={} mount=authorized-bind"
}

function Assert-FixtureReady {
    $sql = @'
BEGIN READ ONLY;
DO $$
BEGIN
  IF current_database() <> 'postgres' THEN RAISE EXCEPTION 'unexpected database'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon' AND NOT rolsuper AND NOT rolbypassrls AND NOT rolcanlogin)
     OR NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated' AND NOT rolsuper AND NOT rolbypassrls AND NOT rolcanlogin)
     OR NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role' AND NOT rolsuper AND rolbypassrls AND NOT rolcanlogin) THEN
    RAISE EXCEPTION 'fixture role attributes do not match';
  END IF;
  IF to_regclass('public.orders') IS NULL OR to_regclass('public.payments') IS NULL
     OR to_regclass('public.payment_attempts') IS NULL OR to_regnamespace('auth') IS NULL THEN
    RAISE EXCEPTION 'fixture schema is incomplete';
  END IF;
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.orders'::regclass)
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.payments'::regclass)
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.payment_attempts'::regclass) THEN
    RAISE EXCEPTION 'fixture RLS is not enabled';
  END IF;
  IF (SELECT count(*) FROM public.orders) <> 2
     OR (SELECT count(*) FROM public.payments) <> 2
     OR (SELECT count(*) FROM public.payment_attempts) <> 2 THEN
    RAISE EXCEPTION 'fixture row counts do not match';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='wompi_review_parent') THEN
    RAISE EXCEPTION 'leftover inherited-role fixture; inspect manually before continuing';
  END IF;
END
$$;
ROLLBACK;
'@
    Invoke-PsqlText 'Verify fixture and roles' $sql
}

function Assert-NoUnexpectedClientAcl {
    $sql = @'
BEGIN READ ONLY;
DO $$
BEGIN
  IF has_table_privilege('anon','public.payments','SELECT')
     OR has_any_column_privilege('anon','public.payments','SELECT')
     OR has_table_privilege('anon','public.payment_attempts','SELECT')
     OR has_any_column_privilege('anon','public.payment_attempts','SELECT') THEN
    RAISE EXCEPTION 'unexpected effective anon read access';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_class c
    JOIN pg_namespace n ON n.oid=c.relnamespace
    JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped AND a.attacl IS NOT NULL
    CROSS JOIN LATERAL aclexplode(a.attacl) acl
    WHERE n.nspname='public' AND c.relname IN ('payments','payment_attempts')
      AND acl.privilege_type='SELECT'
      AND (acl.grantee=0 OR acl.grantee IN (SELECT oid FROM pg_roles WHERE rolname IN ('anon','authenticated')))
  ) THEN RAISE EXCEPTION 'unexpected explicit client/PUBLIC column grant'; END IF;

  IF EXISTS (
    WITH RECURSIVE memberships(member_oid, role_oid) AS (
      SELECT m.member, m.roleid FROM pg_auth_members m
      UNION
      SELECT memberships.member_oid, m.roleid
      FROM memberships JOIN pg_auth_members m ON m.member=memberships.role_oid
    )
    SELECT 1 FROM memberships
    WHERE member_oid IN (SELECT oid FROM pg_roles WHERE rolname IN ('anon','authenticated'))
  ) THEN RAISE EXCEPTION 'unexpected inherited client role membership'; END IF;
END
$$;
ROLLBACK;
'@
    Invoke-PsqlText 'Check no unknown client ACLs before baseline normalization' $sql
}

function Assert-ObservedBaseline {
    $sql = @'
BEGIN READ ONLY;
DO $$
BEGIN
  IF NOT has_table_privilege('authenticated','public.payments','SELECT')
     OR NOT has_table_privilege('authenticated','public.payment_attempts','SELECT')
     OR NOT has_table_privilege('service_role','public.payments','SELECT')
     OR NOT has_table_privilege('service_role','public.payment_attempts','SELECT')
     OR has_table_privilege('anon','public.payments','SELECT')
     OR has_table_privilege('anon','public.payment_attempts','SELECT') THEN
    RAISE EXCEPTION 'baseline grants differ from the observed state';
  END IF;
END
$$;
ROLLBACK;
BEGIN READ ONLY;
SET LOCAL ROLE authenticated;
DO $$
DECLARE n integer;
BEGIN
  IF current_user <> 'authenticated' THEN RAISE EXCEPTION 'authenticated role switch failed'; END IF;
  PERFORM set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
  SELECT count(*) INTO n FROM public.payment_attempts
    WHERE session_claim_token='synthetic-only-token-a'
      AND provider_session_id='synthetic-provider-session-a';
  IF n <> 1 THEN RAISE EXCEPTION 'baseline owner read is not working'; END IF;
  PERFORM set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',true);
  SELECT count(*) INTO n FROM public.orders
    WHERE id='00000000-0000-0000-0000-000000000001';
  IF n <> 0 THEN RAISE EXCEPTION 'baseline RLS exposes another owner order'; END IF;
END
$$;
ROLLBACK;
'@
    Invoke-PsqlText 'Check restored baseline permissions and RLS' $sql
}

Assert-ContainerTarget

if ($Initialize) {
    Invoke-PsqlFile 'Initialize synthetic fixture (refuses existing objects)' $SetupFile
}

Assert-FixtureReady
$dataBaseline = Get-DataSnapshot
$rpcBaseline = Get-RpcAclSnapshot

Assert-NoUnexpectedClientAcl
Invoke-PsqlFile 'Normalize only the known authenticated table grants' $RestoreFile
Assert-ObservedBaseline
Assert-Snapshots $dataBaseline $rpcBaseline 'baseline normalization'

Invoke-PsqlFile 'Apply client-read restriction' $RevokeFile
Invoke-RestrictedTests 'Test restricted permissions'
Assert-Snapshots $dataBaseline $rpcBaseline 'initial restriction'

Invoke-PsqlFile 'Restore observed authenticated table grants' $RestoreFile
Assert-ObservedBaseline
Assert-Snapshots $dataBaseline $rpcBaseline 'permission restoration'

Invoke-PsqlFile 'Reapply client-read restriction' $RevokeFile
Invoke-RestrictedTests 'Retest restricted permissions'
Assert-Snapshots $dataBaseline $rpcBaseline 'reapplied restriction'

$columnGrantSetup = @'
BEGIN;
GRANT SELECT (payment_provider) ON public.payments TO anon;
GRANT SELECT (session_claim_token, provider_session_id) ON public.payment_attempts TO authenticated;
GRANT SELECT (provider_session_type) ON public.payment_attempts TO PUBLIC;
COMMIT;
BEGIN READ ONLY;
DO $$
BEGIN
  IF has_table_privilege('anon','public.payments','SELECT')
     OR NOT has_any_column_privilege('anon','public.payments','SELECT')
     OR has_table_privilege('authenticated','public.payment_attempts','SELECT')
     OR NOT has_any_column_privilege('authenticated','public.payment_attempts','SELECT')
     OR NOT has_any_column_privilege('anon','public.payment_attempts','SELECT') THEN
    RAISE EXCEPTION 'explicit column/PUBLIC grant fixture was not established';
  END IF;
END
$$;
ROLLBACK;
'@
Invoke-PsqlText 'Create explicit-column and PUBLIC grant scenario' $columnGrantSetup
Assert-Snapshots $dataBaseline $rpcBaseline 'explicit column grants'
Invoke-PsqlFile 'Remove explicit-column and PUBLIC grants' $RevokeFile
Invoke-RestrictedTests 'Test after explicit-column revocation'
Assert-Snapshots $dataBaseline $rpcBaseline 'explicit column revocation'

$inheritedSetup = @'
CREATE ROLE wompi_review_parent NOLOGIN NOSUPERUSER NOBYPASSRLS;
GRANT SELECT ON public.payments, public.payment_attempts TO wompi_review_parent;
GRANT wompi_review_parent TO authenticated;
DO $$
BEGIN
  IF NOT has_table_privilege('authenticated','public.payments','SELECT')
     OR NOT has_table_privilege('authenticated','public.payment_attempts','SELECT') THEN
    RAISE EXCEPTION 'inherited grant fixture was not established';
  END IF;
END
$$;
'@
Invoke-PsqlText 'Create inherited-access rollback scenario' $inheritedSetup
$aclBeforeFailure = Get-AclAndMembershipSnapshot
$revokeSql = [System.IO.File]::ReadAllText($RevokeFile)
$previousErrorActionPreference = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    $failureOutput = @($revokeSql | & docker exec -i $ExpectedContainerId psql -X -v ON_ERROR_STOP=1 -U postgres -d $ContainerDatabase 2>&1)
    $failureCode = $LASTEXITCODE
}
finally {
    $ErrorActionPreference = $previousErrorActionPreference
}
$failureText = ($failureOutput | ForEach-Object { "$_" }) -join "`n"
if ($failureCode -ne 3 -or $failureText -notmatch 'Residual effective SELECT for role authenticated on payments') {
    throw "Inherited-access scenario failed unexpectedly (exit=$failureCode). Output: $failureText"
}
Write-Host 'PASS: inherited access caused the expected assertion failure; psql exited with code 3.'

$aclAfterFailure = Get-AclAndMembershipSnapshot
if ($aclAfterFailure -cne $aclBeforeFailure) {
    throw 'ACL or role membership changed after expected failure; transaction rollback not confirmed'
}

$rollbackCheck = @'
BEGIN READ ONLY;
DO $$
BEGIN
  IF NOT has_table_privilege('authenticated','public.payments','SELECT')
     OR NOT has_table_privilege('authenticated','public.payment_attempts','SELECT') THEN
    RAISE EXCEPTION 'inherited privileges were not preserved after rollback';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_auth_members m
    JOIN pg_roles parent ON parent.oid=m.roleid
    JOIN pg_roles member ON member.oid=m.member
    WHERE parent.rolname='wompi_review_parent' AND member.rolname='authenticated'
  ) THEN RAISE EXCEPTION 'synthetic membership was not preserved after rollback'; END IF;
END
$$;
ROLLBACK;
'@
Invoke-PsqlText 'Confirm inherited permission survived transaction rollback' $rollbackCheck
Assert-Snapshots $dataBaseline $rpcBaseline 'expected inherited rollback'

$removeInheritedFixture = @'
REVOKE wompi_review_parent FROM authenticated;
REVOKE SELECT ON public.payments, public.payment_attempts FROM wompi_review_parent;
DROP ROLE wompi_review_parent;
'@
Invoke-PsqlText 'Remove only the synthetic inherited role' $removeInheritedFixture
Invoke-PsqlFile 'Retry restriction after inherited grant removal' $RevokeFile
Invoke-RestrictedTests 'Final restricted-state tests'
Assert-Snapshots $dataBaseline $rpcBaseline 'final restriction'

Write-Host "`nPASS: all isolated permission scenarios completed."
Write-Host 'The script did not create/start/stop/remove containers, volumes, or databases.'
Write-Host 'The synthetic database remains in its final restricted-permissions state.'
