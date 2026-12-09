param([switch]$TestPure)

$ErrorActionPreference = 'Stop'

$script:repoRoot = Split-Path -Parent $PSScriptRoot
$script:imageTag = 'public.ecr.aws/supabase/postgres:17.6.1.156'
$script:imageId = 'sha256:ca7871b587ca2c401ac0f325df6249c9aa0d25647ded34631158efc51176767f'
$script:imageDigest = 'public.ecr.aws/supabase/postgres@sha256:ca7871b587ca2c401ac0f325df6249c9aa0d25647ded34631158efc51176767f'
$script:runLabel = 'com.urban-sport.ephemeral-test'
$script:containerName = $null
$script:networkName = $null
$script:volumeName = $null
$script:runId = $null
$script:stageDirectory = $null
$script:reportDirectory = $null
$script:dockerPath = $null
$script:createdContainerId = $null
$script:createdNetworkId = $null
$script:containerRemoved = $false
$script:startedUtc = [DateTime]::UtcNow.ToString('o')
$script:steps = @()
$script:cleanup = @()
$script:failure = $null
$script:authFunctionSourceCommit = '3b77d62d71ad810697273a518a48bb0b539be4e6'
$script:authFunctionRelativePath = 'migrations/20220531120530_add_auth_jwt_function.up.sql'
$script:authBootstrapSha256 = 'C41C71AA318AD2C08AB65EA0DF76802F85E0BF5E629153CD5FEBE8F2294229FF'
$script:expectedAuthFunctionSource = "SELECT COALESCE(NULLIF(current_setting('request.jwt.claim', true), ''), NULLIF(current_setting('request.jwt.claims', true), ''))::jsonb"
$script:pendingOrderMigrationRelativePath = 'supabase/migrations/20261025233415_production_create_pending_order.sql'
$script:pendingOrderMigrationExpectedSha256 = 'D957377DFB9DDAB97427AF30A4A517926DB7553286557762AB4C13E8E5DC2EB2'
$script:pendingOrderFunctionExpectedMd5 = 'faf6dd69647211a24e4551d074abab9b'
$script:pendingOrderMigrationSha256Before = $null
$script:pendingOrderMigrationSha256Staged = $null
$script:pendingOrderMigrationSha256After = $null
$script:pendingOrderFunctionMd5Local = $null
$script:pendingOrderFunctionMd5Installed = $null
$script:pendingOrderFunctionBodyMatches = $false

function Test-NoPublishedPorts {
  param($HostPortBindings, $NetworkPorts)
  foreach ($portMap in @($HostPortBindings, $NetworkPorts)) {
    if ($null -eq $portMap) { continue }
    foreach ($property in $portMap.PSObject.Properties) {
      if ($null -eq $property.Value) { continue }
      if ($property.Value -isnot [array] -or $property.Value.Count -gt 0) { return $false }
    }
  }
  return $true
}

function Get-ObjectPropertyNames($Value) {
  if ($null -eq $Value) { return @() }
  @($Value | Get-Member -MemberType NoteProperty | Select-Object -ExpandProperty Name)
}

function ConvertTo-CanonicalFixturePath([string]$Path) {
  if ([string]::IsNullOrWhiteSpace($Path)) { return $null }

  $drive = $null
  $remainder = $null
  if ($Path -match '^(?<drive>[A-Za-z]):[\\/](?<remainder>.+)$') {
    $drive = $Matches.drive
    $remainder = $Matches.remainder
  } elseif ($Path -match '^/run/desktop/mnt/host/(?<drive>[A-Za-z])/(?<remainder>.+)$') {
    $drive = $Matches.drive
    $remainder = $Matches.remainder
  } else {
    return $null
  }

  $segments = @($remainder -split '[\\/]+' | Where-Object { $_ -ne '' })
  if ($segments.Count -eq 0 -or @($segments | Where-Object { $_ -in @('.', '..') }).Count -gt 0) {
    return $null
  }

  $normalizedRemainder = ($segments | ForEach-Object { $_.ToLowerInvariant() }) -join '\'
  return "${drive}:\$normalizedRemainder".ToLowerInvariant()
}

function Test-SameFixturePath([string]$Observed, [string]$Expected) {
  $observedCanonical = ConvertTo-CanonicalFixturePath $Observed
  $expectedCanonical = ConvertTo-CanonicalFixturePath $Expected
  return $null -ne $observedCanonical -and $null -ne $expectedCanonical -and
    [string]::Equals($observedCanonical, $expectedCanonical, [StringComparison]::OrdinalIgnoreCase)
}

function Test-OwnedContainerRecord {
  param($Record, [string]$Name, [string]$Id, [string]$RunId, [string]$ImageId, [string]$Network, [string]$Volume, [string]$FixtureSource, [switch]$AllowPublishedPorts, [switch]$AllowUnexpectedNetwork, [switch]$AllowUnconnectedNetwork)
  if ($null -eq $Record) { return $false }
  $mounts = @($Record.Mounts)
  $dataMounts = @($mounts | Where-Object {
    $_.Type -eq 'volume' -and $_.Name -eq $Volume -and $_.Destination -eq '/var/lib/postgresql/data'
  })
  $fixtureMounts = @($mounts | Where-Object {
    $_.Type -eq 'bind' -and $_.Destination -eq '/fixtures' -and $_.RW -eq $false -and
    (Test-SameFixturePath $_.Source $FixtureSource)
  })
  $networkNames = @(Get-ObjectPropertyNames $Record.Networks)
  $networkOk = $AllowUnexpectedNetwork -or
    ($networkNames.Count -eq 1 -and $networkNames[0] -eq $Network) -or
    ($AllowUnconnectedNetwork -and $networkNames.Count -eq 0)
  $portsOk = $AllowPublishedPorts -or (Test-NoPublishedPorts -HostPortBindings $Record.HostPortBindings -NetworkPorts $Record.NetworkPorts)
  return $Record.Name -eq "/$Name" -and $Record.Id -eq $Id -and
    $Record.RunLabel -eq $RunId -and $Record.ImageId -eq $ImageId -and
    $mounts.Count -eq 2 -and $dataMounts.Count -eq 1 -and $dataMounts[0].RW -eq $true -and
    $fixtureMounts.Count -eq 1 -and $fixtureMounts[0].RW -eq $false -and
    $networkOk -and
    $portsOk
}

function Test-OwnedNetworkRecord {
  param($Record, [string]$Name, [string]$Id, [string]$RunId)
  if ($null -eq $Record) { return $false }
  $members = @(Get-ObjectPropertyNames $Record.Containers)
  return $Record.Name -eq $Name -and $Record.Id -eq $Id -and
    $Record.Driver -eq 'bridge' -and $Record.Internal -eq $true -and
    $Record.RunLabel -eq $RunId -and $members.Count -eq 0
}

function Test-OfficialAuthJwt($Catalog) {
  if (-not $Catalog.exists) { return $false }
  $normalize = { param([string]$Text) (($Text -replace '\s+', '').ToLowerInvariant()) }
  return $Catalog.owner -eq 'supabase_auth_admin' -and
    $Catalog.language -eq 'sql' -and $Catalog.return_type -eq 'jsonb' -and
    $Catalog.volatility -eq 's' -and -not $Catalog.security_definer -and
    $Catalog.anon_execute -and $Catalog.authenticated_execute -and $Catalog.service_role_execute -and
    (& $normalize $Catalog.source) -eq (& $normalize $script:expectedAuthFunctionSource)
}

function Get-TapSummary {
  param([string]$Text, [int]$ExitCode)
  $lines = @($Text -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
  $plans = @($lines | Where-Object { $_ -match '^1\.\.19$' })
  $okNumbers = @($lines | ForEach-Object {
    if ($_ -match '^ok\s+(\d+)(?:\s+-|$)') { [int]$Matches[1] }
  } | Where-Object { $null -ne $_ })
  $notOk = @($lines | Where-Object { $_ -match '^not ok(?:\s|$)' })
  $sqlErrors = @($lines | Where-Object { $_ -match '(?i)(^|\s)(ERROR|FATAL):|psql:.*error' })
  $ordered = $okNumbers.Count -eq 19
  if ($ordered) {
    for ($index = 0; $index -lt 19; $index++) {
      if ($okNumbers[$index] -ne ($index + 1)) { $ordered = $false; break }
    }
  }
  [pscustomobject]@{
    PlanCount = $plans.Count
    OkCount = $okNumbers.Count
    NotOkCount = $notOk.Count
    SqlErrorCount = $sqlErrors.Count
    ExitCode = $ExitCode
    Passed = ($plans.Count -eq 1 -and $ordered -and $notOk.Count -eq 0 -and $sqlErrors.Count -eq 0 -and $ExitCode -eq 0)
  }
}

function Invoke-PureTests {
  $clean = [pscustomobject]@{
    Name = '/wompi_dbtest_unit'
    Id = 'container-id'
    RunLabel = 'run-123'
    ImageId = $script:imageId
    HostPortBindings = $null
    NetworkPorts = [pscustomobject]@{ '5432/tcp' = $null }
    Networks = [pscustomobject]@{ 'wompi_dbtest_net_unit' = @{} }
    Mounts = @(
      [pscustomobject]@{ Type = 'volume'; Name = 'wompi_dbtest_data_unit'; Destination = '/var/lib/postgresql/data'; RW = $true; Source = '' },
      [pscustomobject]@{ Type = 'bind'; Name = ''; Destination = '/fixtures'; RW = $false; Source = 'C:\fixtures' }
    )
  }
  if (-not (Test-OwnedContainerRecord $clean 'wompi_dbtest_unit' 'container-id' 'run-123' $script:imageId 'wompi_dbtest_net_unit' 'wompi_dbtest_data_unit' 'C:\fixtures')) { throw 'Pure resource test failed: exact container must pass.' }
  Write-Output 'PURE PASS | exact run identity/image/mounts/network with unpublished port'

  $sanitizedWindowsFixture = 'C:\Users\SANITIZED_USER\AppData\Local\Temp\wompi-dbtest-fixtures-5e2e971ef4d74ba6a1bd1a90722ad2cb'
  $capturedDockerFixture = '/run/desktop/mnt/host/c/Users/SANITIZED_USER/AppData/Local/Temp/wompi-dbtest-fixtures-5e2e971ef4d74ba6a1bd1a90722ad2cb'
  $capturedMountRecord = $clean | Select-Object *
  $capturedMountRecord.Mounts = @($clean.Mounts | ForEach-Object {
    if ($_.Destination -eq '/fixtures') {
      $_ | Select-Object * -ExcludeProperty Source | Add-Member -NotePropertyName Source -NotePropertyValue $capturedDockerFixture -PassThru
    } else { $_ }
  })
  if (-not (Test-OwnedContainerRecord $capturedMountRecord 'wompi_dbtest_unit' 'container-id' 'run-123' $script:imageId 'wompi_dbtest_net_unit' 'wompi_dbtest_data_unit' $sanitizedWindowsFixture)) {
    throw 'Pure resource test failed: sanitized captured Docker Desktop fixture mount was rejected.'
  }
  Write-Output 'PURE PASS | sanitized captured Docker Desktop mount matches the exact Windows fixture directory'

  $pathCases = @(
    @{ Name='different directory'; Observed='/run/desktop/mnt/host/c/Users/SANITIZED_USER/AppData/Local/Temp/other-fixtures'; Expected=$sanitizedWindowsFixture; Accept=$false },
    @{ Name='different drive'; Observed='/run/desktop/mnt/host/d/Users/SANITIZED_USER/AppData/Local/Temp/wompi-dbtest-fixtures-5e2e971ef4d74ba6a1bd1a90722ad2cb'; Expected=$sanitizedWindowsFixture; Accept=$false },
    @{ Name='neighboring prefix'; Observed="$capturedDockerFixture-neighbor"; Expected=$sanitizedWindowsFixture; Accept=$false },
    @{ Name='parent traversal'; Observed=($capturedDockerFixture -replace '/Temp/', '/../Temp/'); Expected=$sanitizedWindowsFixture; Accept=$false },
    @{ Name='unknown format'; Observed='/tmp/fixtures/wompi-dbtest-fixtures-5e2e971ef4d74ba6a1bd1a90722ad2cb'; Expected=$sanitizedWindowsFixture; Accept=$false }
  )
  foreach ($case in $pathCases) {
    $accepted = Test-SameFixturePath $case.Observed $case.Expected
    if ($accepted -ne $case.Accept) { throw "Pure fixture path test failed: $($case.Name)." }
    Write-Output "PURE PASS | fixture path rejects $($case.Name)"
  }

  $createdSnapshot = $clean | Select-Object *
  $createdSnapshot.Networks = [pscustomobject]@{}
  if (Test-OwnedContainerRecord $createdSnapshot 'wompi_dbtest_unit' 'container-id' 'run-123' $script:imageId 'wompi_dbtest_net_unit' 'wompi_dbtest_data_unit' 'C:\fixtures') { throw 'Pure resource test failed: running guard accepted a missing network.' }
  if (-not (Test-OwnedContainerRecord $createdSnapshot 'wompi_dbtest_unit' 'container-id' 'run-123' $script:imageId 'wompi_dbtest_net_unit' 'wompi_dbtest_data_unit' 'C:\fixtures' -AllowUnconnectedNetwork)) { throw 'Pure resource test failed: created state without endpoint was rejected.' }
  Write-Output 'PURE PASS | unconnected created state is temporary-only; running guard remains strict'
  $writableFixtures = $clean | Select-Object *
  $writableFixtures.Mounts = @($clean.Mounts | ForEach-Object { if ($_.Destination -eq '/fixtures') { $_ | Select-Object * -ExcludeProperty RW | Add-Member -NotePropertyName RW -NotePropertyValue $true -PassThru } else { $_ } })
  if (Test-OwnedContainerRecord $writableFixtures 'wompi_dbtest_unit' 'container-id' 'run-123' $script:imageId 'wompi_dbtest_net_unit' 'wompi_dbtest_data_unit' 'C:\fixtures') { throw 'Pure resource test failed: writable fixtures mount accepted.' }
  Write-Output 'PURE PASS | writable fixtures mount is rejected'
  $published = $clean | Select-Object *
  $published.HostPortBindings = [pscustomobject]@{ '5432/tcp' = @([pscustomobject]@{ HostIp = '0.0.0.0'; HostPort = '55720' }) }
  if (Test-NoPublishedPorts $published.HostPortBindings $published.NetworkPorts) { throw 'Pure resource test failed: published port accepted.' }
  if (-not (Test-OwnedContainerRecord $published 'wompi_dbtest_unit' 'container-id' 'run-123' $script:imageId 'wompi_dbtest_net_unit' 'wompi_dbtest_data_unit' 'C:\fixtures' -AllowPublishedPorts)) { throw 'Pure cleanup test failed: exact owned container with a failed port guard must remain identifiable for cleanup.' }
  Write-Output 'PURE PASS | owned container remains identifiable for controlled cleanup after isolation failure'
  Write-Output 'PURE PASS | any HostConfig or NetworkSettings publication is rejected'
  $wrongVolume = $clean | Select-Object *
  $wrongVolume.Mounts = @($clean.Mounts | Where-Object { $_.Destination -ne '/var/lib/postgresql/data' })
  if (Test-OwnedContainerRecord $wrongVolume 'wompi_dbtest_unit' 'container-id' 'run-123' $script:imageId 'wompi_dbtest_net_unit' 'wompi_dbtest_data_unit' 'C:\fixtures') { throw 'Pure resource test failed: wrong volume accepted.' }
  Write-Output 'PURE PASS | unexpected data volume is rejected'
  $network = [pscustomobject]@{
    Name='wompi_dbtest_net_unit'; Id='network-id'; Driver='bridge'; Internal=$true
    RunLabel='run-123'; Containers=[pscustomobject]@{}
  }
  if (-not (Test-OwnedNetworkRecord $network 'wompi_dbtest_net_unit' 'network-id' 'run-123')) { throw 'Pure network test failed: exact internal empty network rejected.' }
  Write-Output 'PURE PASS | exact internal bridge network identity/label/empty membership'
  if (Test-OwnedNetworkRecord ($network | Select-Object * -ExcludeProperty Internal) 'wompi_dbtest_net_unit' 'network-id' 'run-123') { throw 'Pure network test failed: wrong network configuration accepted.' }

  $tap = @('1..19') + @(1..19 | ForEach-Object { "ok $_ - synthetic assertion" })
  if (-not (Get-TapSummary ($tap -join "`r`n") 0).Passed) { throw 'Pure TAP test failed: valid CRLF 19-test output rejected.' }
  Write-Output 'PURE PASS | TAP plan 1..19 with ordered 19 ok lines'
  $badTap = @('1..19') + @('ok 1 - pass', 'not ok 2 - fail')
  if ((Get-TapSummary ($badTap -join "`n") 0).Passed) { throw 'Pure TAP test failed: not ok accepted.' }
  if ((Get-TapSummary ((@('1..19') + @(1..19 | ForEach-Object { "ok $_ - assertion" }) + @('ERROR: synthetic SQL error')) -join "`n") 0).Passed) { throw 'Pure TAP test failed: SQL error accepted.' }
  Write-Output 'PURE PASS | not ok/missing assertions and SQL errors rejected'
    $officialJwt = [pscustomobject]@{
      exists=$true; owner='supabase_auth_admin'; language='sql'; return_type='jsonb'; volatility='s'
      security_definer=$false; anon_execute=$true; authenticated_execute=$true; service_role_execute=$true
      source=$script:expectedAuthFunctionSource
    }
    if (-not (Test-OfficialAuthJwt $officialJwt)) { throw 'Pure auth.jwt test failed: pinned official definition rejected.' }
    if (Test-OfficialAuthJwt ($officialJwt | Select-Object * -ExcludeProperty owner | Add-Member -NotePropertyName owner -NotePropertyValue postgres -PassThru)) { throw 'Pure auth.jwt test failed: unexpected owner accepted.' }
    if (Test-OfficialAuthJwt ($officialJwt | Select-Object * -ExcludeProperty source | Add-Member -NotePropertyName source -NotePropertyValue 'SELECT true' -PassThru)) { throw 'Pure auth.jwt test failed: different function body accepted.' }
    Write-Output 'PURE PASS | auth.jwt pinned body/owner/permissions guard'
    Write-Output 'PURE SUMMARY | 16 checks passed; Docker not queried'
}

if ($TestPure) {
  Invoke-PureTests
  exit 0
}

$script:dockerPath = (Get-Command docker -ErrorAction Stop).Source
$projectRoot = Join-Path $script:repoRoot 'supabase-wompi-validation-v2'
$migrationRoot = Join-Path $projectRoot 'supabase/migrations'
$testRoot = Join-Path $projectRoot 'supabase/tests'
$baselineSource = Join-Path $migrationRoot '00000000000000_wompi_validation_pre_a3_a4.sql'
$a3Source = Join-Path $migrationRoot '20261021000200_production_payment_shipping_tables.sql'
$a4Source = Join-Path $migrationRoot '20261021000300_production_requote_rpcs.sql'
$a5Source = Join-Path $migrationRoot '20261021221516_production_wompi_payment_link_sessions.sql'
$a6Source = Join-Path $migrationRoot '20261023000000_restrict_payment_attempt_provider_session_columns.sql'
$pendingOrderSource = Join-Path $script:repoRoot 'supabase/migrations/20261025233415_production_create_pending_order.sql'
$tapSource = Join-Path $testRoot '20261021221516_production_wompi_payment_link_sessions.test.sql'
$pendingOrderTestSource = Join-Path $script:repoRoot 'supabase/tests/20261025233415_production_create_pending_order.test.sql'
$pendingOrderConcurrencyHarness = Join-Path $script:repoRoot 'scripts/create-pending-order-concurrency.test.mjs'
$authSource = Join-Path $PSScriptRoot 'wompi-auth-jwt-bootstrap.sql'
$migrationSources = @($baselineSource, $a3Source, $a4Source, $a5Source, $a6Source, $pendingOrderSource)
$pendingOrderMigrationPath = Join-Path $script:repoRoot $script:pendingOrderMigrationRelativePath
if (-not (Test-Path -LiteralPath $pendingOrderMigrationPath -PathType Leaf)) {
  throw "Approved pending-order migration is missing: $($script:pendingOrderMigrationRelativePath)"
}
$script:pendingOrderMigrationSha256Before = (Get-FileHash -LiteralPath $pendingOrderMigrationPath -Algorithm SHA256).Hash
if ($script:pendingOrderMigrationSha256Before -ne $script:pendingOrderMigrationExpectedSha256) {
  throw "Pending-order migration SHA-256 mismatch before test run: expected $($script:pendingOrderMigrationExpectedSha256), got $($script:pendingOrderMigrationSha256Before). No Docker resources or SQL were started."
}
$pendingOrderMigrationText = [System.IO.File]::ReadAllText($pendingOrderMigrationPath)
$pendingOrderBodyPattern = '(?s)CREATE FUNCTION public\.create_pending_order\s*\(.*?\)\s*RETURNS.*?AS \$function\$(.*?)\$function\$;'
$pendingOrderBodyMatch = [regex]::Match($pendingOrderMigrationText, $pendingOrderBodyPattern)
if (-not $pendingOrderBodyMatch.Success) {
  throw 'Could not extract create_pending_order body from the approved migration; no Docker resources or SQL were started.'
}
$pendingOrderBodyBytes = [System.Text.Encoding]::UTF8.GetBytes($pendingOrderBodyMatch.Groups[1].Value)
$script:pendingOrderFunctionMd5Local = [Convert]::ToHexString(
  [System.Security.Cryptography.MD5]::HashData($pendingOrderBodyBytes)
).ToLowerInvariant()
if ($script:pendingOrderFunctionMd5Local -ne $script:pendingOrderFunctionExpectedMd5) {
  throw "Pending-order function body MD5 mismatch before test run: expected $($script:pendingOrderFunctionExpectedMd5), got $($script:pendingOrderFunctionMd5Local). No Docker resources or SQL were started."
}
$script:runId = [Guid]::NewGuid().ToString('N')
$script:containerName = "wompi_dbtest_$($script:runId)"
$script:networkName = "wompi_dbtest_net_$($script:runId)"
$script:volumeName = "wompi_dbtest_data_$($script:runId)"
$script:stageDirectory = Join-Path $env:TEMP "wompi-dbtest-fixtures-$($script:runId)"
$script:reportDirectory = Join-Path $script:repoRoot "output/wompi-dbtest-$($script:runId)"
$script:reportPath = Join-Path $script:reportDirectory 'results.json'
$script:containerId = $null
$script:networkId = $null
$script:fixtureHash = $null
$script:stepResults = @()
$script:tapSummary = $null
$script:concurrencyOutput = @()
$script:initialDependencies = $null
$script:authJwtCatalog = $null
$script:overallResult = 'NOT RUN'
$script:failure = $null

function Invoke-DockerText {
  param([string[]]$Arguments)
  $output = & $script:dockerPath @Arguments 2>&1
  $code = $LASTEXITCODE
  if ($code -ne 0) { throw "Docker command failed (exit $code): docker $($Arguments[0..([Math]::Min(2, $Arguments.Count - 1))] -join ' ')" }
  return (@($output) -join "`n").Trim()
}

function Assert-ResourceAbsent {
  param([ValidateSet('container','network','volume')][string]$Kind, [string]$Name)
  $output = & $script:dockerPath $Kind inspect $Name 2>&1
  $code = $LASTEXITCODE
  if ($code -eq 0) { throw "Refusing pre-existing Docker resource: $Kind $Name" }
  $message = @($output) -join "`n"
  if ($message -notmatch '(?i)no such (container|network|volume|object)|not found') {
    throw "Could not confirm $Kind '$Name' is absent; preflight stopped."
  }
}

function Invoke-DbQuery {
  param([string]$Sql, [string]$StepName, [string]$User = 'postgres')
  $dockerArgs = @('exec', $script:containerName, 'psql', '-X', '-q', '-A', '-t', '-v', 'ON_ERROR_STOP=1', '-U', $User, '-d', 'postgres', '-c', $Sql)
  $output = & $script:dockerPath @dockerArgs 2>&1
  $code = $LASTEXITCODE
  $text = @($output) -join "`n"
  $logPath = Join-Path $script:reportDirectory "$StepName.log"
  Set-Content -LiteralPath $logPath -Value $text -Encoding utf8
  $script:stepResults += [pscustomobject]@{ Name = $StepName; ExitCode = $code; Log = [IO.Path]::GetFileName($logPath) }
  if ($code -ne 0) { throw "psql step '$StepName' failed with exit $code." }
  return $text.Trim()
}

function Invoke-PsqlFile {
  param([string]$StepName, [string]$ContainerPath, [string]$User = 'postgres')
  $dockerArgs = @('exec', $script:containerName, 'psql', '-X', '-q', '-A', '-t', '-v', 'ON_ERROR_STOP=1', '-U', $User, '-d', 'postgres', '-f', $ContainerPath)
  $output = & $script:dockerPath @dockerArgs 2>&1
  $code = $LASTEXITCODE
  $text = @($output) -join "`n"
  $logPath = Join-Path $script:reportDirectory "$StepName.log"
  Set-Content -LiteralPath $logPath -Value $text -Encoding utf8
  $script:stepResults += [pscustomobject]@{ Name = $StepName; ExitCode = $code; Log = [IO.Path]::GetFileName($logPath) }
  if ($code -ne 0) { throw "psql step '$StepName' failed with exit $code." }
  return $text
}

function Get-ContainerSnapshot {
  $template = '{{.Id}}|{{.Name}}|{{.State.Status}}|{{.Image}}|{{index .Config.Labels "com.urban-sport.ephemeral-test"}}|{{json .HostConfig.PortBindings}}|{{json .NetworkSettings.Ports}}|{{json .NetworkSettings.Networks}}|{{json .Mounts}}'
  $line = Invoke-DockerText @('container', 'inspect', '--format', $template, $script:containerName)
  $fields = $line -split '\|', 9
  if ($fields.Count -ne 9) { throw 'Filtered container inspect format mismatch.' }
  [pscustomobject]@{
    Id = $fields[0]; Name = $fields[1]; State = $fields[2]; ImageId = $fields[3]; RunLabel = $fields[4]
    HostPortBindings = $fields[5] | ConvertFrom-Json; NetworkPorts = $fields[6] | ConvertFrom-Json
    Networks = $fields[7] | ConvertFrom-Json; Mounts = $fields[8] | ConvertFrom-Json
  }
}

function Test-RunContainer {
  param($Snapshot)
  Test-OwnedContainerRecord $Snapshot $script:containerName $script:containerId $script:runId $script:imageId $script:networkName $script:volumeName $script:stageDirectory
}

function Invoke-CatalogChecks {
  $query = @'
SELECT jsonb_build_object(
  'missing_roles', ARRAY(
    SELECT wanted.name FROM unnest(ARRAY['anon','authenticated','service_role','authenticator','supabase_admin','supabase_auth_admin']) AS wanted(name)
    WHERE NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles AS actual WHERE actual.rolname = wanted.name)
  ),
  'service_role_bypassrls', COALESCE((SELECT rolbypassrls FROM pg_catalog.pg_roles WHERE rolname = 'service_role'), false),
  'auth_schema', pg_catalog.to_regnamespace('auth') IS NOT NULL,
  'auth_users', pg_catalog.to_regclass('auth.users') IS NOT NULL,
  'auth_uid', pg_catalog.to_regprocedure('auth.uid()') IS NOT NULL,
  'missing_auth_user_columns', ARRAY(
    SELECT wanted.name FROM unnest(ARRAY['id','aud','role','email','encrypted_password','email_confirmed_at','raw_app_meta_data','raw_user_meta_data','created_at','updated_at']) AS wanted(name)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns AS actual WHERE actual.table_schema = 'auth' AND actual.table_name = 'users' AND actual.column_name = wanted.name)
  ),
  'gen_random_uuid', pg_catalog.to_regprocedure('pg_catalog.gen_random_uuid()') IS NOT NULL,
  'pgcrypto_available', EXISTS (SELECT 1 FROM pg_catalog.pg_available_extensions WHERE name = 'pgcrypto'),
  'pgcrypto_installed', EXISTS (SELECT 1 FROM pg_catalog.pg_extension WHERE extname = 'pgcrypto'),
  'pgtap_available', EXISTS (SELECT 1 FROM pg_catalog.pg_available_extensions WHERE name = 'pgtap'),
  'pgtap_installed', EXISTS (SELECT 1 FROM pg_catalog.pg_extension WHERE extname = 'pgtap'),
  'auth_admin_can_use', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin') AND pg_catalog.to_regnamespace('auth') IS NOT NULL THEN pg_catalog.has_schema_privilege('supabase_auth_admin', 'auth', 'USAGE') ELSE false END,
  'auth_admin_can_create', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin') AND pg_catalog.to_regnamespace('auth') IS NOT NULL THEN pg_catalog.has_schema_privilege('supabase_auth_admin', 'auth', 'CREATE') ELSE false END
)::text;
'@
  $result = Invoke-DbQuery -Sql $query -StepName 'catalog-dependencies'
  $data = $result | ConvertFrom-Json
  $script:initialDependencies = $data
  $missing = @($data.missing_roles) + @($data.missing_auth_user_columns)
  if (-not $data.service_role_bypassrls) { $missing += 'service_role:BYPASSRLS' }
  if (-not $data.auth_schema) { $missing += 'schema:auth' }
  if (-not $data.auth_users) { $missing += 'table:auth.users' }
  if (-not $data.auth_uid) { $missing += 'function:auth.uid()' }
  if (-not $data.gen_random_uuid) { $missing += 'function:pg_catalog.gen_random_uuid()' }
  if (-not $data.auth_admin_can_use) { $missing += 'supabase_auth_admin:USAGE ON SCHEMA auth' }
  if (-not $data.auth_admin_can_create) { $missing += 'supabase_auth_admin:CREATE ON SCHEMA auth' }
  if ($missing.Count -gt 0) { throw "Required Supabase PostgreSQL dependencies missing: $($missing -join ', ')." }
}

function Get-AuthJwtCatalog {
  $query = @'
SELECT COALESCE((
  SELECT jsonb_build_object(
    'exists', true,
    'owner', pg_catalog.pg_get_userbyid(proc.proowner),
    'language', language.lanname,
    'return_type', pg_catalog.pg_get_function_result(proc.oid),
    'volatility', proc.provolatile,
    'security_definer', proc.prosecdef,
    'source', proc.prosrc,
   'anon_execute', pg_catalog.has_function_privilege('anon', proc.oid, 'EXECUTE'),
   'authenticated_execute', pg_catalog.has_function_privilege('authenticated', proc.oid, 'EXECUTE'),
   'service_role_execute', pg_catalog.has_function_privilege('service_role', proc.oid, 'EXECUTE')
  )
  FROM pg_catalog.pg_proc AS proc
  JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = proc.pronamespace
  JOIN pg_catalog.pg_language AS language ON language.oid = proc.prolang
  WHERE proc.oid = pg_catalog.to_regprocedure('auth.jwt()')
), '{"exists":false}'::jsonb)::text;
'@
  (Invoke-DbQuery -Sql $query -StepName 'auth-jwt-catalog') | ConvertFrom-Json
}

function Wait-ForPostgres {
  $deadline = [DateTime]::UtcNow.AddSeconds(90)
  do {
    $output = & $script:dockerPath exec $script:containerName pg_isready -U postgres -h 127.0.0.1 -p 5432 2>$null
    if ($LASTEXITCODE -eq 0) { return }
    Start-Sleep -Milliseconds 300
  } while ([DateTime]::UtcNow -lt $deadline)
  throw 'PostgreSQL readiness timeout after 90 seconds.'
}

function Invoke-StepPsqlFile {
  param([string]$Name, [string]$ContainerPath, [string]$User = 'postgres')
  $text = Invoke-PsqlFile -StepName $Name -ContainerPath $ContainerPath -User $User
  Write-Output "SQL_STEP_PASS=$Name"
  return $text
}

function Assert-TapOutput([string]$Text, [int]$ExitCode) {
  $script:tapSummary = Get-TapSummary -Text $Text -ExitCode $ExitCode
  if (-not $script:tapSummary.Passed) {
    throw "TAP validation failed: plan=$($script:tapSummary.PlanCount), ok=$($script:tapSummary.OkCount), not_ok=$($script:tapSummary.NotOkCount), SQL_errors=$($script:tapSummary.SqlErrorCount), exit=$ExitCode."
  }
}

function Get-SafeRandomSecret {
  $bytes = New-Object byte[] 48
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
  [Convert]::ToBase64String($bytes)
}

function Get-JsonOrNull([string]$Value) {
  if ([string]::IsNullOrWhiteSpace($Value) -or $Value -eq 'null') { return $null }
  $Value | ConvertFrom-Json
}

function Remove-OwnedResources {
  $containerRemoved = $false
  try {
    $snapshot = $null
    $inspect = & $script:dockerPath container inspect --format '{{.Id}}|{{.Name}}|{{.State.Status}}|{{index .Config.Labels "com.urban-sport.ephemeral-test"}}|{{.Image}}|{{json .HostConfig.PortBindings}}|{{json .NetworkSettings.Ports}}|{{json .NetworkSettings.Networks}}|{{json .Mounts}}' $script:containerName 2>$null
    if ($LASTEXITCODE -eq 0) {
      $fields = ([string]$inspect) -split '\|', 9
      if ($fields.Count -ne 9) { throw 'Cleanup refused: filtered container identity format mismatch.' }
      $snapshot = [pscustomobject]@{
        Id=$fields[0]; Name=$fields[1]; State=$fields[2]; RunLabel=$fields[3]; ImageId=$fields[4]
        HostPortBindings=(Get-JsonOrNull $fields[5]); NetworkPorts=(Get-JsonOrNull $fields[6])
        Networks=(Get-JsonOrNull $fields[7]); Mounts=(Get-JsonOrNull $fields[8])
      }
      if (-not (Test-OwnedContainerRecord $snapshot $script:containerName $script:containerId $script:runId $script:imageId $script:networkName $script:volumeName $script:stageDirectory -AllowPublishedPorts -AllowUnexpectedNetwork)) {
        throw 'Cleanup refused: container identity, ID, label, image, network, ports, or mounts differ.'
      }
      if ($snapshot.State -eq 'running') {
        Invoke-DockerText @('container', 'stop', '--time', '10', $script:containerName) | Out-Null
        $inspectAfterStop = & $script:dockerPath container inspect --format '{{.Id}}|{{.Name}}|{{.State.Status}}|{{index .Config.Labels "com.urban-sport.ephemeral-test"}}|{{.Image}}|{{json .HostConfig.PortBindings}}|{{json .NetworkSettings.Ports}}|{{json .NetworkSettings.Networks}}|{{json .Mounts}}' $script:containerName 2>$null
        if ($LASTEXITCODE -ne 0) { throw 'Cleanup refused: post-stop inspect failed.' }
        $afterFields = ([string]$inspectAfterStop) -split '\|', 9
        if ($afterFields.Count -ne 9) { throw 'Cleanup refused: post-stop inspect format mismatch.' }
        $afterStop = [pscustomobject]@{
          Id=$afterFields[0]; Name=$afterFields[1]; State=$afterFields[2]; RunLabel=$afterFields[3]; ImageId=$afterFields[4]
          HostPortBindings=(Get-JsonOrNull $afterFields[5]); NetworkPorts=(Get-JsonOrNull $afterFields[6])
          Networks=(Get-JsonOrNull $afterFields[7]); Mounts=(Get-JsonOrNull $afterFields[8])
        }
        if ($afterStop.State -in @('running','restarting') -or -not (Test-OwnedContainerRecord $afterStop $script:containerName $script:containerId $script:runId $script:imageId $script:networkName $script:volumeName $script:stageDirectory -AllowPublishedPorts -AllowUnexpectedNetwork)) {
          throw 'Cleanup refused: post-stop container state or ownership changed.'
        }
      }
      Invoke-DockerText @('container', 'rm', $script:containerName) | Out-Null
      $containerRemoved = $true
      $script:cleanup += 'container removed without -v'
    } elseif ($LASTEXITCODE -eq 1) {
      $containerRemoved = $true
      $script:cleanup += 'container absent'
    } else { throw 'Cleanup refused: container inspect failed.' }
  } catch { $script:cleanup += "container cleanup error: $($_.Exception.Message)" }

  if ($containerRemoved) {
    try {
      $volume = & $script:dockerPath volume inspect --format '{{.Name}}|{{.Driver}}|{{index .Labels "com.urban-sport.ephemeral-test"}}' $script:volumeName 2>$null
      if ($LASTEXITCODE -eq 0) {
        $parts = ([string]$volume).Split('|')
        if ($parts.Count -ne 3 -or $parts[0] -ne $script:volumeName -or $parts[1] -ne 'local' -or $parts[2] -ne $script:runId) {
          throw 'Cleanup refused: volume identity or run label differs.'
        }
        $users = @(& $script:dockerPath ps -aq --filter "volume=$script:volumeName")
        if ($LASTEXITCODE -ne 0 -or $users.Count -gt 0) { throw 'Cleanup refused: volume is still mounted.' }
        Invoke-DockerText @('volume', 'rm', $script:volumeName) | Out-Null
        $script:cleanup += 'owned volume removed'
      } elseif ($LASTEXITCODE -eq 1) { $script:cleanup += 'volume absent' }
      else { throw 'Cleanup refused: volume inspect failed.' }
    } catch { $script:cleanup += "volume cleanup error: $($_.Exception.Message)" }

    try {
      $network = & $script:dockerPath network inspect --format '{{.Id}}|{{.Name}}|{{.Driver}}|{{.Internal}}|{{index .Labels "com.urban-sport.ephemeral-test"}}|{{json .Containers}}' $script:networkName 2>$null
      if ($LASTEXITCODE -eq 0) {
        $parts = ([string]$network) -split '\|', 6
        if ($parts.Count -ne 6) { throw 'Cleanup refused: filtered network format mismatch.' }
        $networkRecord = [pscustomobject]@{ Id=$parts[0]; Name=$parts[1]; Driver=$parts[2]; Internal=($parts[3] -eq 'true'); RunLabel=$parts[4]; Containers=(Get-JsonOrNull $parts[5]) }
        if (-not (Test-OwnedNetworkRecord $networkRecord $script:networkName $script:networkId $script:runId)) { throw 'Cleanup refused: network identity, options, label, or membership differs.' }
        Invoke-DockerText @('network', 'rm', $script:networkName) | Out-Null
        $script:cleanup += 'owned network removed'
      } elseif ($LASTEXITCODE -eq 1) { $script:cleanup += 'network absent' }
      else { throw 'Cleanup refused: network inspect failed.' }
    } catch { $script:cleanup += "network cleanup error: $($_.Exception.Message)" }
  } else {
    $script:cleanup += 'container retained because ownership could not be confirmed'
  }
  $script:containerRemoved = $containerRemoved
}

if (-not (Test-Path -LiteralPath (Join-Path $projectRoot 'supabase/config.toml'))) { throw 'The v2 validation workdir is missing.' }
$v2Config = Get-Content -LiteralPath (Join-Path $projectRoot 'supabase/config.toml') -Raw
$v2DbSection = [regex]::Match($v2Config, '(?ms)^\[db\]\s*\r?\n(?<body>.*?)(?=^\[|\z)').Groups['body'].Value
if ($v2Config -notmatch '(?m)^project_id\s*=\s*"urban_sport_wompi_validation_v2"\s*$' -or
  $v2DbSection -notmatch '(?m)^port\s*=\s*55720\s*$' -or
  $v2DbSection -notmatch '(?m)^major_version\s*=\s*17\s*$' -or
  $v2Config -match '(?i)(^|\r?\n)\s*(image|postgres_version|db_version)\s*=|POSTGRES_IMAGE|postgres:[0-9]') {
  throw 'Unexpected v2 project, port, PostgreSQL major version, or image override.'
}

foreach ($source in @($migrationSources) + @($tapSource, $pendingOrderTestSource, $pendingOrderConcurrencyHarness, $authSource)) {
  if (-not (Test-Path -LiteralPath $source)) { throw "Required source file missing: $source" }
}

New-Item -ItemType Directory -Force -Path $script:reportDirectory | Out-Null
$stagedNames = @(
  '00000000000000_wompi_validation_pre_a3_a4.sql',
  '20261021000200_production_payment_shipping_tables.sql',
  '20261021000300_production_requote_rpcs.sql',
  '20261021221516_production_wompi_payment_link_sessions.sql',
  '20261023000000_restrict_payment_attempt_provider_session_columns.sql',
  '20261025233415_production_create_pending_order.sql',
  '20261021221516_production_wompi_payment_link_sessions.test.sql',
  '20261025233415_production_create_pending_order.test.sql',
  'wompi-auth-jwt-bootstrap.sql'
)
$stageSources = @($migrationSources) + @($tapSource, $pendingOrderTestSource, $authSource)
$authFileHash = $null
$authFilePath = Join-Path $script:stageDirectory 'wompi-auth-jwt-bootstrap.sql'

try {
  New-Item -ItemType Directory -Path $script:stageDirectory | Out-Null
  for ($index = 0; $index -lt $stageSources.Count; $index++) {
    Copy-Item -LiteralPath $stageSources[$index] -Destination (Join-Path $script:stageDirectory $stagedNames[$index])
  }
  $stagedPendingOrderMigration = Join-Path $script:stageDirectory '20261025233415_production_create_pending_order.sql'
  $script:pendingOrderMigrationSha256Staged = (Get-FileHash -LiteralPath $stagedPendingOrderMigration -Algorithm SHA256).Hash
  if ($script:pendingOrderMigrationSha256Staged -ne $script:pendingOrderMigrationExpectedSha256) {
    throw "Staged pending-order migration SHA-256 mismatch: expected $($script:pendingOrderMigrationExpectedSha256), got $($script:pendingOrderMigrationSha256Staged)."
  }
  $script:fixtureHash = Get-FileHash -LiteralPath $authSource -Algorithm SHA256 | Select-Object -ExpandProperty Hash
  if ($script:fixtureHash -ne $script:authBootstrapSha256) { throw 'Auth bootstrap hash differs from the pinned official SQL.' }
  $authFileHash = $script:fixtureHash

  $engineType = Invoke-DockerText @('info', '--format', '{{.OSType}}')
  if ($engineType -ne 'linux') { throw "Docker Engine OSType must be linux, got '$engineType'." }
  $imageLine = Invoke-DockerText @('image', 'inspect', '--format', '{{.Id}}|{{json .RepoDigests}}', $script:imageTag)
  $imageParts = $imageLine -split '\|', 2
  if ($imageParts.Count -ne 2 -or $imageParts[0] -ne $script:imageId) { throw 'Pinned PostgreSQL tag does not resolve to the verified image ID.' }
  $repoDigests = $imageParts[1] | ConvertFrom-Json
  if ($repoDigests -notcontains $script:imageDigest) { throw 'Pinned PostgreSQL RepoDigest does not match the verified digest.' }

  Assert-ResourceAbsent -Kind container -Name $script:containerName
  Assert-ResourceAbsent -Kind network -Name $script:networkName
  Assert-ResourceAbsent -Kind volume -Name $script:volumeName

  $script:networkId = (Invoke-DockerText @('network','create','--driver','bridge','--internal','--label',"$($script:runLabel)=$($script:runId)",$script:networkName)).Trim()
  $networkInfo = Invoke-DockerText @('network','inspect','--format','{{.Id}}|{{.Name}}|{{.Driver}}|{{.Internal}}|{{index .Labels "com.urban-sport.ephemeral-test"}}|{{json .Containers}}',$script:networkName)
  $networkFields = $networkInfo -split '\|',6
  if ($networkFields.Count -ne 6) { throw 'New internal network returned an unexpected inspect format.' }
  if ($networkFields[0] -ne $script:networkId) { throw 'Created network ID differs from inspect.' }
  $createdNetwork = [pscustomobject]@{ Id=$networkFields[0]; Name=$networkFields[1]; Driver=$networkFields[2]; Internal=($networkFields[3] -eq 'true'); RunLabel=$networkFields[4]; Containers=(Get-JsonOrNull $networkFields[5]) }
  if (-not (Test-OwnedNetworkRecord $createdNetwork $script:networkName $script:networkId $script:runId)) { throw 'New internal network failed its identity/emptiness guard.' }

  Invoke-DockerText @('volume','create','--label',"$($script:runLabel)=$($script:runId)",$script:volumeName) | Out-Null
  $volumeInfo = Invoke-DockerText @('volume','inspect','--format','{{.Name}}|{{.Driver}}|{{index .Labels "com.urban-sport.ephemeral-test"}}',$script:volumeName)
  if ($volumeInfo -ne "$($script:volumeName)|local|$($script:runId)") { throw 'New data volume failed its identity/label guard.' }

  $oldPostgresPassword = $env:POSTGRES_PASSWORD
  $oldJwtSecret = $env:JWT_SECRET
  $oldJwtExpiry = $env:JWT_EXP
  $hadPostgresPassword = Test-Path Env:POSTGRES_PASSWORD
  $hadJwtSecret = Test-Path Env:JWT_SECRET
  $hadJwtExpiry = Test-Path Env:JWT_EXP
  try {
    $env:POSTGRES_PASSWORD = Get-SafeRandomSecret
    $env:JWT_SECRET = Get-SafeRandomSecret
    $env:JWT_EXP = '3600'
    $created = Invoke-DockerText @(
      'create','--pull=never','--name',$script:containerName,'--network',$script:networkName,
      '--label',"$($script:runLabel)=$($script:runId)",
      '--mount',"type=volume,source=$($script:volumeName),target=/var/lib/postgresql/data",
      '--mount',"type=bind,source=$($script:stageDirectory),target=/fixtures,readonly",
      '--env','POSTGRES_PASSWORD','--env','JWT_SECRET','--env','JWT_EXP',
      $script:imageId
    )
    $script:containerId = $created.Trim()
  } finally {
    if ($hadPostgresPassword) { $env:POSTGRES_PASSWORD = $oldPostgresPassword } else { Remove-Item Env:POSTGRES_PASSWORD -ErrorAction SilentlyContinue }
    if ($hadJwtSecret) { $env:JWT_SECRET = $oldJwtSecret } else { Remove-Item Env:JWT_SECRET -ErrorAction SilentlyContinue }
    if ($hadJwtExpiry) { $env:JWT_EXP = $oldJwtExpiry } else { Remove-Item Env:JWT_EXP -ErrorAction SilentlyContinue }
  }

  $snapshot = Get-ContainerSnapshot
  if (-not (Test-OwnedContainerRecord $snapshot $script:containerName $script:containerId $script:runId $script:imageId $script:networkName $script:volumeName $script:stageDirectory -AllowUnconnectedNetwork)) {
    throw 'Created PostgreSQL container failed ID/image/label/mount/network/no-port guards.'
  }
  $script:createdContainerId = $snapshot.Id
  Invoke-DockerText @('start',$script:containerName) | Out-Null
  Wait-ForPostgres
  $runningSnapshot = Get-ContainerSnapshot
  if ($runningSnapshot.State -ne 'running' -or -not (Test-RunContainer $runningSnapshot)) {
    throw 'Running container failed ID/image/label/mount/network or active no-published-ports verification.'
  }

  $script:authJwtCatalog = Get-AuthJwtCatalog
  if ($script:authJwtCatalog.exists) {
    if (-not (Test-OfficialAuthJwt $script:authJwtCatalog)) { throw 'Existing auth.jwt() differs from the pinned official definition/owner/permissions; it was not overwritten.' }
    Invoke-DbQuery -Sql 'ALTER TABLE auth.users ADD COLUMN IF NOT EXISTS email_confirmed_at timestamptz;' -StepName 'auth-email-confirmed-at-bootstrap' -User 'supabase_admin' | Out-Null
    Write-Output 'AUTH_JWT=existing exact official definition; left unchanged'
  } else {
    Invoke-StepPsqlFile -Name 'auth-jwt-bootstrap' -ContainerPath '/fixtures/wompi-auth-jwt-bootstrap.sql' -User 'supabase_admin' | Out-Null
    $script:authJwtCatalog = Get-AuthJwtCatalog
    if (-not (Test-OfficialAuthJwt $script:authJwtCatalog)) { throw 'New auth.jwt() failed definition/owner/permission verification.' }
  }
  $dependencies = Invoke-CatalogChecks

  Invoke-DbQuery -Sql 'CREATE SCHEMA IF NOT EXISTS extensions; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;' -StepName 'ephemeral-pgcrypto-bootstrap' | Out-Null

  Invoke-StepPsqlFile 'baseline' '/fixtures/00000000000000_wompi_validation_pre_a3_a4.sql' | Out-Null
  Invoke-DbQuery -Sql 'ALTER TABLE public.products ADD COLUMN main_image text;' -StepName 'production-products-main-image-compatibility' | Out-Null
  Invoke-StepPsqlFile 'A3-20261021000200' '/fixtures/20261021000200_production_payment_shipping_tables.sql' | Out-Null
  Invoke-StepPsqlFile 'A4-20261021000300' '/fixtures/20261021000300_production_requote_rpcs.sql' | Out-Null
  Invoke-StepPsqlFile 'A5-20261021221516' '/fixtures/20261021221516_production_wompi_payment_link_sessions.sql' | Out-Null
  Invoke-StepPsqlFile 'A6-20261023000000' '/fixtures/20261023000000_restrict_payment_attempt_provider_session_columns.sql' | Out-Null
  Invoke-StepPsqlFile 'create-pending-order-20261025233415' '/fixtures/20261025233415_production_create_pending_order.sql' | Out-Null

  $installedFunctionMd5Query = @'
SELECT md5(proc.prosrc)
FROM pg_catalog.pg_proc AS proc
WHERE proc.oid = pg_catalog.to_regprocedure('public.create_pending_order(uuid,uuid,jsonb)');
'@
  $installedFunctionMd5 = Invoke-DbQuery -Sql $installedFunctionMd5Query -StepName 'create-pending-order-installed-body-md5'
  $script:pendingOrderFunctionMd5Installed = $installedFunctionMd5.Trim()
  $script:pendingOrderFunctionBodyMatches = $script:pendingOrderFunctionMd5Installed -eq $script:pendingOrderFunctionMd5Local
  if (-not $script:pendingOrderFunctionBodyMatches -or $script:pendingOrderFunctionMd5Installed -ne $script:pendingOrderFunctionExpectedMd5) {
    throw "Installed create_pending_order body MD5 mismatch: expected $($script:pendingOrderFunctionExpectedMd5), local=$($script:pendingOrderFunctionMd5Local), installed=$($script:pendingOrderFunctionMd5Installed)."
  }

  $script:pendingOrderMigrationSha256After = (Get-FileHash -LiteralPath $pendingOrderMigrationPath -Algorithm SHA256).Hash
  if ($script:pendingOrderMigrationSha256After -ne $script:pendingOrderMigrationSha256Before -or $script:pendingOrderMigrationSha256After -ne $script:pendingOrderMigrationExpectedSha256) {
    throw "Pending-order migration changed during test run: before=$($script:pendingOrderMigrationSha256Before), after=$($script:pendingOrderMigrationSha256After)."
  }

  $tapArgs = @('exec','-i',$script:containerName,'psql','-X','-q','-A','-t','-v','ON_ERROR_STOP=1','-U','postgres','-d','postgres','-f','/fixtures/20261021221516_production_wompi_payment_link_sessions.test.sql')
  $tapOutput = & $script:dockerPath @tapArgs 2>&1
  $tapCode = $LASTEXITCODE
  $tapText = @($tapOutput) -join "`n"
  $tapLog = Join-Path $script:reportDirectory 'TAP.log'
  Set-Content -LiteralPath $tapLog -Value $tapText -Encoding utf8
  $script:stepResults += [pscustomobject]@{ Name='TAP'; ExitCode=$tapCode; Log='TAP.log' }
  Assert-TapOutput -Text $tapText -ExitCode $tapCode
  Write-Output 'TAP=PASS plan 1..19; 19 ordered ok; zero not ok; zero SQL errors'

  Invoke-StepPsqlFile 'create-pending-order-tests' '/fixtures/20261025233415_production_create_pending_order.test.sql' | Out-Null

  $node = (Get-Command node -ErrorAction Stop).Source
  $harness = Join-Path $script:repoRoot 'scripts/wompi-session-concurrency.test.mjs'
  $harnessArgs = @($harness,'--approved-local-run','--container',$script:containerName,'--network',$script:networkName,'--run-id',$script:runId,'--volume',$script:volumeName)
  $harnessOutput = & $node @harnessArgs 2>&1
  $harnessCode = $LASTEXITCODE
  $script:concurrencyOutput = @($harnessOutput | ForEach-Object { [string]$_ })
  $harnessLog = Join-Path $script:reportDirectory 'concurrency.log'
  Set-Content -LiteralPath $harnessLog -Value ($script:concurrencyOutput -join "`n") -Encoding utf8
  $script:stepResults += [pscustomobject]@{ Name='concurrency'; ExitCode=$harnessCode; Log='concurrency.log' }
  if ($harnessCode -ne 0) { throw "Concurrency harness failed with exit $harnessCode." }

  $pendingOrderOutput = & $node $pendingOrderConcurrencyHarness '--approved-local-run' '--container' $script:containerName '--network' $script:networkName '--run-id' $script:runId '--volume' $script:volumeName 2>&1
  $pendingOrderCode = $LASTEXITCODE
  $pendingOrderText = @($pendingOrderOutput | ForEach-Object { [string]$_ }) -join "`n"
  $pendingOrderLog = Join-Path $script:reportDirectory 'create-pending-order-concurrency.log'
  Set-Content -LiteralPath $pendingOrderLog -Value $pendingOrderText -Encoding utf8
  $script:stepResults += [pscustomobject]@{ Name='create-pending-order-concurrency'; ExitCode=$pendingOrderCode; Log='create-pending-order-concurrency.log' }
  if ($pendingOrderCode -ne 0) { throw "Create-pending-order concurrency harness failed with exit $pendingOrderCode." }

  $script:overallResult = 'PASS'
} catch {
  $caught = $_
  $script:failure = $caught.Exception.Message
  $script:overallException = [ordered]@{
    Type = $caught.Exception.GetType().FullName
    Message = $caught.Exception.Message
    StackTrace = $caught.Exception.StackTrace
    ScriptStackTrace = $caught.ScriptStackTrace
    Invocation = [ordered]@{
      ScriptName = $caught.InvocationInfo.ScriptName
      Line = $caught.InvocationInfo.Line
      LineNumber = $caught.InvocationInfo.ScriptLineNumber
      ColumnNumber = $caught.InvocationInfo.OffsetInLine
    }
  }
  $script:overallResult = 'FAIL'

  if ($script:containerName -and $script:reportDirectory) {
    if (-not (Test-Path -LiteralPath $script:reportDirectory -PathType Container)) {
      New-Item -ItemType Directory -Path $script:reportDirectory -Force | Out-Null
    }
    $logsOutput = & $script:dockerPath logs --timestamps --tail 200 $script:containerName 2>&1
    $logsCode = $LASTEXITCODE
    $logsText = @($logsOutput | ForEach-Object { [string]$_ }) -join "`n"
    Set-Content -LiteralPath (Join-Path $script:reportDirectory 'failure-container-logs.stdout.txt') -Value $logsText -Encoding utf8
    Set-Content -LiteralPath (Join-Path $script:reportDirectory 'failure-container-logs.exit-code.txt') -Value $logsCode -Encoding ascii

    $inspectOutput = & $script:dockerPath inspect $script:containerName 2>&1
    $inspectCode = $LASTEXITCODE
    $inspectText = @($inspectOutput | ForEach-Object { [string]$_ }) -join "`n"
    Set-Content -LiteralPath (Join-Path $script:reportDirectory 'failure-container-inspect.json') -Value $inspectText -Encoding utf8
    Set-Content -LiteralPath (Join-Path $script:reportDirectory 'failure-container-inspect.exit-code.txt') -Value $inspectCode -Encoding ascii

    $script:failureDiagnostics = [ordered]@{
      DockerLogsTail200ExitCode = $logsCode
      DockerInspectExitCode = $inspectCode
      DockerLogsLog = 'failure-container-logs.stdout.txt'
      DockerInspectLog = 'failure-container-inspect.json'
    }
  }

  $failureRecord = [ordered]@{
    Type = $script:overallException.Type
    Message = $script:overallException.Message
    ExceptionStackTrace = $script:overallException.StackTrace
    ScriptStackTrace = $script:overallException.ScriptStackTrace
    Invocation = $script:overallException.Invocation
  }
  $failureRecordText = $failureRecord | ConvertTo-Json -Depth 10
  Set-Content -LiteralPath (Join-Path $script:reportDirectory 'failure-record.json') -Value $failureRecordText -Encoding utf8
  Write-Output 'RUNNER_FAILURE_BEGIN'
  Write-Output $failureRecordText
  Write-Output 'RUNNER_FAILURE_END'
} finally {
  if (Test-Path -LiteralPath $pendingOrderMigrationPath -PathType Leaf) {
    $script:pendingOrderMigrationSha256After = (Get-FileHash -LiteralPath $pendingOrderMigrationPath -Algorithm SHA256).Hash
    if ($script:pendingOrderMigrationSha256Before -and ($script:pendingOrderMigrationSha256After -ne $script:pendingOrderMigrationSha256Before -or $script:pendingOrderMigrationSha256After -ne $script:pendingOrderMigrationExpectedSha256)) {
      $script:overallResult = 'FAIL'
      if (-not $script:failure) {
        $script:failure = "Pending-order migration changed during test run: before=$($script:pendingOrderMigrationSha256Before), after=$($script:pendingOrderMigrationSha256After)."
      }
    }
  }
  $report = [ordered]@{
    Result = $script:overallResult
    RunId = $script:runId
    ImageTag = $script:imageTag
    ImageId = $script:imageId
    RepoDigest = $script:imageDigest
    AuthJwtSource = "https://github.com/supabase/auth/commit/$($script:authFunctionSourceCommit)/$($script:authFunctionRelativePath)"
    AuthJwtBootstrapSha256 = $authFileHash
    PendingOrderMigration = [ordered]@{
      Path = $script:pendingOrderMigrationRelativePath
      ExpectedSha256 = $script:pendingOrderMigrationExpectedSha256
      Sha256Before = $script:pendingOrderMigrationSha256Before
      Sha256Staged = $script:pendingOrderMigrationSha256Staged
      Sha256After = $script:pendingOrderMigrationSha256After
      LocalFunctionBodyMd5 = $script:pendingOrderFunctionMd5Local
      ExpectedFunctionBodyMd5 = $script:pendingOrderFunctionExpectedMd5
      InstalledFunctionBodyMd5 = $script:pendingOrderFunctionMd5Installed
      FunctionBodyMatches = $script:pendingOrderFunctionBodyMatches
    }
    Dependencies = $script:initialDependencies
    ExistingOrCreatedAuthJwtCatalog = $script:authJwtCatalog
    Steps = $script:stepResults
    Exception = $script:overallException
    FailureDiagnostics = $script:failureDiagnostics
    RunnerExitCode = $(if ($script:overallResult -eq 'PASS') { 0 } else { 1 })
    TapSummary = $script:tapSummary
    ConcurrencyOutput = $script:concurrencyOutput
    Failure = $script:failure
    Resources = [ordered]@{ ContainerName=$script:containerName; ContainerId=$script:containerId; NetworkName=$script:networkName; NetworkId=$script:networkId; VolumeName=$script:volumeName }
    StartedUtc = $script:startedUtc
    ResultsSavedBeforeCleanup = $true
    Cleanup = $script:cleanup
  }
  $report | ConvertTo-Json -Depth 14 | Set-Content -LiteralPath $script:reportPath -Encoding utf8
  Remove-OwnedResources
  $report.Cleanup = $script:cleanup
  $report | ConvertTo-Json -Depth 14 | Set-Content -LiteralPath $script:reportPath -Encoding utf8
  if ($script:containerRemoved) {
    Remove-Item -LiteralPath $script:stageDirectory -Recurse -Force -ErrorAction SilentlyContinue
  } else {
    $script:cleanup += 'fixture directory retained because the owned container was not safely removed'
    $report.Cleanup = $script:cleanup
    $report | ConvertTo-Json -Depth 14 | Set-Content -LiteralPath $script:reportPath -Encoding utf8
  }
  Write-Output "RESULT=$($script:overallResult)"
  Write-Output "EVIDENCE=$($script:reportPath)"
  Write-Output "IMAGE_ID=$($script:imageId)"
  Write-Output "AUTH_JWT_BOOTSTRAP_SHA256=$authFileHash"
}

if ($script:overallResult -ne 'PASS') { exit 1 }
exit 0