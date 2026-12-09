param()
$ErrorActionPreference = 'Stop'

$retry = 'retry-21'
$work = 'C:\Users\proba\AppData\Local\Temp\urban-sport-store-cancel-work-20261123-retry-21'
$container = 'urban-sport-store-cancel-pg-20261123-retry-21'
$evidence = 'C:\Users\proba\AppData\Local\Temp\urban-sport-store-cancel-work-20261123-retry-21-evidence'
$pgdata = Join-Path $work 'pgdata'
$fixtures = Join-Path $work 'fixtures'
$image = 'postgres@sha256:ef257d85f76e48da1c64832459b59fcaba1a4dac97bf5d7450c77753542eee94'
$repo = 'C:\Users\proba\OneDrive\Desktop\Urban Sport Store'
$migration = Join-Path $repo 'supabase-review\pending-order-cancellation-manually-versioned-20261121210907\20261121210907_pending_order_cancellation.sql'
$suite = Join-Path $repo 'supabase\tests\pending_order_cancellation.test.sql'
$docker = (Get-Command docker -ErrorAction Stop).Source
$created = $false
$attached = $null
$failure = $null
$steps = @()

function ConvertTo-WindowsArgument {
  param([string]$Value)
  if ($Value.Length -eq 0) { return '""' }
  if ($Value -notmatch '[\s"]') { return $Value }
  $escaped = $Value -replace '(\\*)"', '$1$1\\"'
  $escaped = $escaped -replace '(\\*)$', '$1$1'
  return '"' + $escaped + '"'
}

function Invoke-Captured {
  param([string]$Name, [string[]]$Arguments)
  $stdout = Join-Path $evidence "$Name.stdout.txt"
  $stderr = Join-Path $evidence "$Name.stderr.txt"
  $exit = Join-Path $evidence "$Name.exit-code.txt"
  $startInfo = New-Object System.Diagnostics.ProcessStartInfo
  $startInfo.FileName = $docker
  $startInfo.Arguments = (@($Arguments | ForEach-Object { ConvertTo-WindowsArgument ([string]$_) }) -join ' ')
  $startInfo.RedirectStandardOutput = $true
  $startInfo.RedirectStandardError = $true
  $startInfo.UseShellExecute = $false
  $startInfo.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
  $process = [System.Diagnostics.Process]::Start($startInfo)
  $capturedStdout = $process.StandardOutput.ReadToEnd()
  $capturedStderr = $process.StandardError.ReadToEnd()
  $process.WaitForExit()
  Set-Content -LiteralPath $stdout -Value $capturedStdout -Encoding utf8
  Set-Content -LiteralPath $stderr -Value $capturedStderr -Encoding utf8
  $code = $process.ExitCode
  Set-Content -LiteralPath $exit -Value $code -Encoding ascii
  $script:steps += [pscustomobject]@{Name=$Name;ExitCode=$code;Stdout=[IO.Path]::GetFileName($stdout);Stderr=[IO.Path]::GetFileName($stderr)}
  [pscustomobject]@{ ExitCode=$code; Stdout=$stdout; Stderr=$stderr }
}

function Invoke-PsqlFile {
  param([string]$Name,[string]$Path)
  $r = Invoke-Captured $Name @('exec','-i',$container,'psql','-X','-q','-v','ON_ERROR_STOP=1','-U','postgres','-d','postgres','-f',$Path)
  if ($r.ExitCode -ne 0) { throw "psql step '$Name' failed with exit $($r.ExitCode)" }
}

try {
  if (Test-Path -LiteralPath $work) { throw "Refusing existing exact work folder: $work" }
  if (Test-Path -LiteralPath $evidence) { throw "Refusing existing exact evidence folder: $evidence" }
  New-Item -ItemType Directory -Path $evidence -Force | Out-Null

  $pre = Invoke-Captured '001-container-name-preflight' @('ps','-a','--filter',"name=^/$container$",'--format','{{.Names}}')
  if ($pre.ExitCode -ne 0 -or (Get-Content -LiteralPath $pre.Stdout -Raw).Trim()) { throw "Exact container preflight failed or found existing container: $container" }

  New-Item -ItemType Directory -Path $pgdata -Force | Out-Null
  New-Item -ItemType Directory -Path $fixtures -Force | Out-Null

  $migrationHash = (Get-FileHash -LiteralPath $migration -Algorithm SHA256).Hash
  $suiteHash = (Get-FileHash -LiteralPath $suite -Algorithm SHA256).Hash
  if ($migrationHash -ne '194F2C728D6E4EDC8C4ECC76BDF8428B18FB0BD825BCC4FE6C8861DB8B796932') { throw "Migration hash mismatch: $migrationHash" }
  if ($suiteHash -ne '6193547F4B2F36E3105865DE6FDB25164A775466B6F9EB0C583700FFC72776BD') { throw "Suite hash mismatch: $suiteHash" }

  Copy-Item -LiteralPath $migration -Destination (Join-Path $fixtures 'candidate-pending-order-cancellation.sql')
  Copy-Item -LiteralPath $suite -Destination (Join-Path $fixtures 'pending-order-cancellation-suite.sql')
  Copy-Item -LiteralPath (Join-Path $repo 'supabase-wompi-validation-v2\supabase\migrations\00000000000000_wompi_validation_pre_a3_a4.sql') -Destination (Join-Path $fixtures 'baseline.sql')
  Copy-Item -LiteralPath (Join-Path $repo 'supabase\migrations\20261021000200_production_payment_shipping_tables.sql') -Destination (Join-Path $fixtures '20261021000200.sql')
  Copy-Item -LiteralPath (Join-Path $repo 'supabase\migrations\20261021000300_production_requote_rpcs.sql') -Destination (Join-Path $fixtures '20261021000300.sql')
  Copy-Item -LiteralPath (Join-Path $repo 'supabase\migrations\20261021221516_production_wompi_payment_link_sessions.sql') -Destination (Join-Path $fixtures '20261021221516.sql')

  $bootstrap = @'
CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
DO $$ BEGIN
  CREATE ROLE anon NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE ROLE authenticated NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE ROLE service_role NOLOGIN BYPASSRLS;
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE ROLE authenticator NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE ROLE supabase_admin NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE ROLE supabase_auth_admin NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE TABLE IF NOT EXISTS auth.users (
  id uuid PRIMARY KEY,
  aud text,
  role text,
  email text,
  encrypted_password text,
  email_confirmed_at timestamptz,
  raw_app_meta_data jsonb DEFAULT '{}'::jsonb,
  raw_user_meta_data jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz DEFAULT clock_timestamp(),
  updated_at timestamptz DEFAULT clock_timestamp()
);
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$ SELECT COALESCE(NULLIF(current_setting('request.jwt.claim', true), ''), NULLIF(current_setting('request.jwt.claims', true), ''))::jsonb $$;
GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role, supabase_auth_admin;
GRANT EXECUTE ON FUNCTION auth.uid(), auth.jwt() TO anon, authenticated, service_role;
ALTER TABLE auth.users ENABLE ROW LEVEL SECURITY;
'@
  Set-Content -LiteralPath (Join-Path $fixtures '00-bootstrap.sql') -Value $bootstrap -Encoding utf8

  $imageInspect = Invoke-Captured '002-pinned-image-inspect' @('image','inspect','--format','{{.Id}}',$image)
  if ($imageInspect.ExitCode -ne 0) { throw 'Pinned image is unavailable locally.' }

  $password = [Convert]::ToBase64String([Guid]::NewGuid().ToByteArray())
  $passwordFile = Join-Path $work 'ephemeral-password.txt'
  [System.IO.File]::WriteAllBytes($passwordFile, [System.Text.Encoding]::ASCII.GetBytes($password + "`n"))

  $init = 'set -eu; mkdir -p "$PGDATA" /var/run/postgresql; chown -R postgres:postgres "$PGDATA"; chown postgres:postgres /var/run/postgresql; chmod 3777 /var/run/postgresql; pw=/run/postgresql/ephemeral-init.pw; (umask 077; cat > "$pw"); chown postgres:postgres "$pw"; chmod 600 "$pw"; printf "RETRY21_INIT_START\n"; cleanup(){ rm -f "$pw"; }; trap cleanup EXIT INT TERM; gosu postgres initdb --username=postgres --auth-local=scram-sha-256 --auth-host=scram-sha-256 --pwfile="$pw" -D "$PGDATA"; rc=$?; rm -f "$pw"; trap - EXIT INT TERM; [ "$rc" -eq 0 ] || exit "$rc"; printf "RETRY21_INIT_COMPLETE\n"; exec gosu postgres postgres -D "$PGDATA" -c listen_addresses= -c password_encryption=scram-sha-256'
  $createArgs = @('create','--interactive','--name',$container,'--label','com.urban-sport.cancel-retry=retry-21','--network','none','--env','PGDATA=/var/lib/postgresql/data','--mount',"type=bind,source=$pgdata,target=/var/lib/postgresql/data",'--mount',"type=bind,source=$fixtures,target=/fixtures,readonly",'--entrypoint','/bin/sh',$image,'-c',$init)
  $create = Invoke-Captured '003-create-isolated-postgres' $createArgs
  if ($create.ExitCode -ne 0) { throw 'docker create failed.' }
  $created = $true

  $attachedOut = Join-Path $evidence 'docker-start-attach.stdout.txt'
  $attachedErr = Join-Path $evidence 'docker-start-attach.stderr.txt'
  $attachedStartInfo = New-Object System.Diagnostics.ProcessStartInfo
  $attachedStartInfo.FileName = $docker
  $attachedStartInfo.Arguments = (@('start','--attach','--interactive',$container) | ForEach-Object { ConvertTo-WindowsArgument ([string]$_) }) -join ' '
  $attachedStartInfo.RedirectStandardInput = $true
  $attachedStartInfo.RedirectStandardOutput = $true
  $attachedStartInfo.RedirectStandardError = $true
  $attachedStartInfo.UseShellExecute = $false
  $attached = [System.Diagnostics.Process]::Start($attachedStartInfo)
  $passwordBytes = [System.IO.File]::ReadAllBytes($passwordFile)
  $attached.StandardInput.BaseStream.Write($passwordBytes,0,$passwordBytes.Length)
  $attached.StandardInput.Close()
  $deadline = [DateTime]::UtcNow.AddSeconds(90)
  do {
    $logs = Invoke-Captured '004-readiness-log' @('logs','--timestamps','--tail','200',$container)
    $logText = Get-Content -LiteralPath $logs.Stdout -Raw
    $stateCapture = Invoke-Captured '005-readiness-state' @('container','inspect','--format','{{.State.Status}}',$container)
    $state = (Get-Content -LiteralPath $stateCapture.Stdout -Raw).Trim()
    if ($state -notin @('created','starting','running')) { throw "PostgreSQL container stopped before readiness (status=$state)" }
    if ($attached.HasExited) { throw "Attached docker start process exited before readiness (exit=$($attached.ExitCode))" }
    if ($state -eq 'running' -and $logText -match 'database system is ready to accept connections') { break }
    Start-Sleep -Milliseconds 300
  } while ([DateTime]::UtcNow -lt $deadline)
  if ([DateTime]::UtcNow -ge $deadline) { throw 'PostgreSQL readiness timeout after 90 seconds.' }

  Invoke-PsqlFile '006-A-bootstrap' '/fixtures/00-bootstrap.sql'
  Invoke-PsqlFile '007-baseline' '/fixtures/baseline.sql'
  Invoke-PsqlFile '008-A2-A3-migration' '/fixtures/20261021000200.sql'
  Invoke-PsqlFile '009-A4-migration' '/fixtures/20261021000300.sql'
  Invoke-PsqlFile '010-A5-migration' '/fixtures/20261021221516.sql'
  Invoke-PsqlFile '011-cancellation-migration' '/fixtures/candidate-pending-order-cancellation.sql'
  Invoke-PsqlFile '012-pending-cancellation-suite' '/fixtures/pending-order-cancellation-suite.sql'

  $catalog = Invoke-Captured '013-catalog-snapshot' @('exec',$container,'psql','-X','-q','-A','-t','-v','ON_ERROR_STOP=1','-U','postgres','-d','postgres','-c',"SELECT jsonb_build_object('roles', (SELECT jsonb_object_agg(rolname,rolbypassrls) FROM pg_roles WHERE rolname IN ('anon','authenticated','service_role','authenticator','supabase_admin','supabase_auth_admin')),'ledger_tables',(SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename LIKE '%ledger%'),'pending_orders',(SELECT count(*) FROM public.orders WHERE status='pending_payment'),'reservations',(SELECT jsonb_agg(jsonb_build_object('status',status,'quantity',quantity)) FROM public.inventory_reservations),'stock',(SELECT jsonb_agg(jsonb_build_object('id',id,'stock',stock)) FROM public.products),'payments',(SELECT jsonb_agg(jsonb_build_object('status',status,'provider',payment_provider)) FROM public.payments),'events',(SELECT count(*) FROM public.payment_events));")
  if ($catalog.ExitCode -ne 0) { throw 'Catalog snapshot failed.' }

  $harness = Join-Path $repo 'temp\pending-cancellation-race-retry-21.mjs'
  $node = (Get-Command node -ErrorAction Stop).Source
  $harnessOutput = & $node $harness --container $container 2>&1
  $harnessCode = $LASTEXITCODE
  Set-Content -LiteralPath (Join-Path $evidence '014-race-harness.log') -Value (@($harnessOutput | ForEach-Object {[string]$_}) -join "`n") -Encoding utf8
  $script:steps += [pscustomobject]@{Name='014-race-harness';ExitCode=$harnessCode;Stdout='014-race-harness.log';Stderr='captured-in-log'}
  if ($harnessCode -ne 0) { throw "Race harness failed with exit $harnessCode." }

  $attachedAlive = -not $attached.HasExited
  if (-not $attachedAlive) { throw 'Attached docker start process exited before completion.' }
  $runnerStatus = [ordered]@{Status='passed';Retry=$retry;Work=$work;Container=$container;Evidence=$evidence;AttachedProcessAlive=$true;AttachedProcessExitCode=$null;MigrationSha256=$migrationHash;SuiteSha256=$suiteHash}
  $runnerStatus | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $evidence 'final-runner-status.json') -Encoding utf8
} catch {
  $caught = $_
  $failure = [ordered]@{Type=$caught.Exception.GetType().FullName;Message=$caught.Exception.Message;ExceptionStackTrace=$caught.Exception.StackTrace;ScriptStackTrace=$caught.ScriptStackTrace;Invocation=[ordered]@{ScriptName=$caught.InvocationInfo.ScriptName;Line=$caught.InvocationInfo.Line;LineNumber=$caught.InvocationInfo.ScriptLineNumber;ColumnNumber=$caught.InvocationInfo.OffsetInLine}}
  try { $failure | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $evidence 'failure-record.json') -Encoding utf8 } catch { }
  Write-Output 'ORIGINAL_EXCEPTION_BEGIN'
  Write-Output ($failure | ConvertTo-Json -Depth 10)
  Write-Output 'ORIGINAL_EXCEPTION_END'
  if ($created) {
    Invoke-Captured '015-failure-container-logs-tail200' @('logs','--timestamps','--tail','200',$container) | Out-Null
    Invoke-Captured '016-failure-container-inspect' @('inspect',$container) | Out-Null
  }
} finally {
  $runnerStatus = [ordered]@{Status=if($failure){'failed'}else{'passed'};Retry=$retry;Work=$work;Container=$container;Evidence=$evidence;AttachedProcessAlive=if($attached){-not $attached.HasExited}else{$false};AttachedProcessExitCode=if($attached -and $attached.HasExited){$attached.ExitCode}else{$null};Steps=$script:steps}
  try { $runnerStatus | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $evidence 'final-runner-status.json') -Encoding utf8 } catch { }
  if ($created) { Invoke-Captured '017-cleanup-exact-container' @('container','rm','--force',$container) | Out-Null }
  if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($failure) { exit 1 }
exit 0
