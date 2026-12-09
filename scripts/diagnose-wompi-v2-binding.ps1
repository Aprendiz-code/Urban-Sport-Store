param([switch]$TestPolling)

$ErrorActionPreference = 'Stop'

$project = 'urban_sport_wompi_validation_v2'
$container = "supabase_db_$project"
$networkName = 'urban_sport_wompi_validation_v2_loopback'
$networkOption = 'com.docker.network.bridge.host_binding_ipv4'
$repoRoot = Split-Path -Parent $PSScriptRoot
$workdir = Join-Path $repoRoot 'supabase-wompi-validation-v2'
$reportDirectory = Join-Path $repoRoot 'output'
$stamp = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
$reportPath = Join-Path $reportDirectory "wompi-v2-binding-$stamp.json"
$eventsPath = Join-Path $reportDirectory "wompi-v2-events-$stamp.log"
$eventsErrorPath = Join-Path $env:TEMP "wompi-v2-events-$stamp.err"
$cliShimPath = (Get-Command supabase -ErrorAction Stop).Source
$cliShimMetadata = [IO.Path]::ChangeExtension($cliShimPath, '.shim')
$cliPath = $cliShimPath
if (Test-Path -LiteralPath $cliShimMetadata) {
  $shimTarget = [regex]::Match((Get-Content -LiteralPath $cliShimMetadata -Raw), '(?m)^path\s*=\s*"([^"]+)"').Groups[1].Value
  if ($shimTarget) { $cliPath = $shimTarget }
}
$dockerPath = (Get-Command docker -ErrorAction Stop).Source
$cliStdoutPath = Join-Path $env:TEMP "wompi-v2-cli-$stamp.out"
$cliStderrPath = Join-Path $env:TEMP "wompi-v2-cli-$stamp.err"
$eventProcess = $null
$cliProcess = $null
$eventPid = $null
$cliPid = $null
$startAttempted = $false
$cliTerminatedByScript = $false
$stopIssuedUtc = $null
$stopExitCode = $null
$result = 'NO VERIFICADO'
$reason = 'No se observó un binding activo dentro del límite.'
$baseline = $null
$activeEvidence = $null
$exitEvidence = $null
$safeLogs = @()
$safeCliStdout = @()
$safeCliStderr = @()
$cliExitCode = $null
$attemptStartUtc = $null
$inspectTemplate = '{{.Id}}|{{.Name}}|{{.State.Status}}|{{.State.StartedAt}}|{{.State.FinishedAt}}|{{.State.ExitCode}}|{{.State.OOMKilled}}|{{json .State.Error}}|{{.RestartCount}}|{{.Config.Image}}|{{.Image}}|{{json .HostConfig.PortBindings}}|{{json .NetworkSettings.Ports}}|{{json .NetworkSettings.Networks}}|{{index .Config.Labels "com.supabase.cli.project"}}'

function Get-Snapshot {
  $line = docker inspect --format $inspectTemplate $container 2>$null
  if ($LASTEXITCODE -ne 0) { return $null }
  $fields = ([string]$line) -split '\|', 15
  if ($fields.Count -ne 15) { throw 'Docker inspect returned an unexpected filtered format.' }
  [pscustomobject]@{
    Id = $fields[0]
    Name = $fields[1]
    Status = $fields[2]
    StartedAt = $fields[3]
    FinishedAt = $fields[4]
    ExitCode = [int]$fields[5]
    OOMKilled = [bool]::Parse($fields[6])
    StateError = $fields[7] | ConvertFrom-Json
    RestartCount = [int]$fields[8]
    Image = $fields[9]
    ImageId = $fields[10]
    HostConfigPortBindings = $fields[11] | ConvertFrom-Json
    NetworkSettingsPorts = $fields[12] | ConvertFrom-Json
    Networks = $fields[13] | ConvertFrom-Json
    ProjectLabel = $fields[14]
  }
}

function Get-Bindings($portMap) {
  if ($null -eq $portMap) { return @() }
  @($portMap.'5432/tcp' | Where-Object { $null -ne $_ })
}

function Get-CycleDecision {
  param(
    $Baseline,
    $Snapshot,
    [bool]$CliExited = $false,
    [bool]$CycleSeen = $false,
    [bool]$TimedOut = $false
  )

  if ($null -ne $Snapshot) {
    if ($Snapshot.Name -ne "/$container" -or $Snapshot.ProjectLabel -ne $project) {
      return 'identity-mismatch'
    }
    $newCycle = $null -eq $Baseline -or
      $Snapshot.Id -ne $Baseline.Id -or
      $Snapshot.StartedAt -ne $Baseline.StartedAt
    if ($newCycle -and $Snapshot.Status -eq 'running') { return 'new-running' }
    if ($newCycle -and $Snapshot.Status -in @('exited', 'dead')) { return 'new-exited' }
    if ($newCycle) { return 'new-pending' }
  }

  if ($CliExited -and -not $CycleSeen) { return 'cli-exited-no-cycle' }
  if ($TimedOut) { return 'timeout' }
  'wait'
}

function New-SyntheticSnapshot {
  param([string]$Id, [string]$StartedAt, [string]$Status, [string]$Name = "/$container", [string]$Label = $project)
  [pscustomobject]@{ Id = $Id; StartedAt = $StartedAt; Status = $Status; Name = $Name; ProjectLabel = $Label }
}

function Invoke-SyntheticPollingTests {
  $old = New-SyntheticSnapshot -Id 'old-id' -StartedAt '2026-10-22T12:00:00Z' -Status 'exited'
  $tests = @(
    @{ Name = 'exited antiguo sin cambios'; Actual = (Get-CycleDecision -Baseline $old -Snapshot $old); Expected = 'wait' },
    @{ Name = 'mismo ID con StartedAt nuevo y running'; Actual = (Get-CycleDecision -Baseline $old -Snapshot (New-SyntheticSnapshot 'old-id' '2026-10-22T13:00:00Z' 'running')); Expected = 'new-running' },
    @{ Name = 'ID nuevo válido y running'; Actual = (Get-CycleDecision -Baseline $old -Snapshot (New-SyntheticSnapshot 'new-id' '2026-10-22T13:00:00Z' 'running')); Expected = 'new-running' },
    @{ Name = 'ciclo nuevo en estado transitorio created'; Actual = (Get-CycleDecision -Baseline $old -Snapshot (New-SyntheticSnapshot 'new-id' '2026-10-22T13:00:00Z' 'created')); Expected = 'new-pending' },
    @{ Name = 'desaparición temporal'; Actual = (Get-CycleDecision -Baseline $old -Snapshot $null); Expected = 'wait' },
    @{ Name = 'desaparición después de observar ciclo mientras CLI sigue activa'; Actual = (Get-CycleDecision -Baseline $old -Snapshot $null -CycleSeen $true); Expected = 'wait' },
    @{ Name = 'sin contenedor inicial y sin snapshot temporal'; Actual = (Get-CycleDecision -Baseline $null -Snapshot $null); Expected = 'wait' },
    @{ Name = 'sin contenedor inicial y aparece ciclo nuevo válido'; Actual = (Get-CycleDecision -Baseline $null -Snapshot (New-SyntheticSnapshot 'first-id' '2026-10-22T13:00:00Z' 'running')); Expected = 'new-running' },
    @{ Name = 'ciclo nuevo que termina'; Actual = (Get-CycleDecision -Baseline $old -Snapshot (New-SyntheticSnapshot 'new-id' '2026-10-22T13:00:00Z' 'exited')); Expected = 'new-exited' },
    @{ Name = 'CLI falla sin nuevo arranque'; Actual = (Get-CycleDecision -Baseline $old -Snapshot $old -CliExited $true); Expected = 'cli-exited-no-cycle' },
    @{ Name = 'timeout'; Actual = (Get-CycleDecision -Baseline $old -Snapshot $old -TimedOut $true); Expected = 'timeout' }
  )
  foreach ($test in $tests) {
    if ($test.Actual -ne $test.Expected) { throw "Synthetic polling test failed: $($test.Name), got $($test.Actual)." }
    Write-Output "SYNTHETIC PASS | $($test.Name) | $($test.Actual)"
  }
  $afterGap = Get-CycleDecision -Baseline $old -Snapshot (New-SyntheticSnapshot 'new-id' '2026-10-22T13:00:00Z' 'running')
  if ($afterGap -ne 'new-running') { throw 'Synthetic polling test failed: temporary disappearance recovery.' }
  Write-Output "SYNTHETIC PASS | desaparición temporal seguida de ciclo nuevo | $afterGap"
  Write-Output "SYNTHETIC SUMMARY | $($tests.Count + 1)/$($tests.Count + 1) passed"
}

function Get-SafeLines([string]$Path, [string]$StreamName) {
  if (-not (Test-Path -LiteralPath $Path)) { return @() }
  @((Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue) | ForEach-Object {
    $line = [string]$_
    if ($line -match '(?i)password|secret|token|authorization|service.role|api.?key|postgres(?:ql)?://|://[^/@:]+:[^/@]+@') {
      "[$StreamName] [REDACTED]"
    } else {
      "[$StreamName] $line"
    }
  })
}

if ($TestPolling) {
  Invoke-SyntheticPollingTests
  exit 0
}

try {
  if (-not (Test-Path -LiteralPath $workdir)) { throw 'V2 workdir is missing.' }
  $version = (supabase --version).Trim()
  if ($LASTEXITCODE -ne 0 -or $version -ne '2.111.0') { throw "Unexpected Supabase CLI version: $version" }
  $config = Get-Content -LiteralPath (Join-Path $workdir 'supabase/config.toml') -Raw
  $dbSection = [regex]::Match($config, '(?ms)^\[db\]\s*\r?\n(?<body>.*?)(?=^\[|\z)').Groups['body'].Value
  if ($config -notmatch '(?m)^project_id\s*=\s*"urban_sport_wompi_validation_v2"\s*$' -or
    $dbSection -notmatch '(?m)^port\s*=\s*55720\s*$' -or
    $dbSection -notmatch '(?m)^major_version\s*=\s*17\s*$' -or
    $config -match '(?i)(^|\r?\n)\s*(image|postgres_version|db_version)\s*=|POSTGRES_IMAGE|postgres:[0-9]') {
    throw 'V2 project, port, major version, or image override does not match approval.'
  }

  $network = docker network inspect $networkName | ConvertFrom-Json | Select-Object -First 1
  if ($LASTEXITCODE -ne 0 -or $network.Name -ne $networkName -or $network.Driver -ne 'bridge' -or
    $network.Labels.'com.supabase.cli.project' -ne $project -or
    $network.Options.$networkOption -ne '127.0.0.1' -or
    @($network.Containers.PSObject.Properties).Count -ne 0) {
    throw 'Dedicated network identity, loopback option, or empty membership check failed.'
  }

  $before = Get-Snapshot
  $projectContainers = @(docker ps -a --filter "label=com.supabase.cli.project=$project" --format '{{.Names}}')
  if ($LASTEXITCODE -ne 0) { throw 'Could not list v2 project containers.' }
  if ($null -eq $before) {
    if ($projectContainers.Count -ne 0) { throw 'An unexpected labeled v2 container exists while DB is absent.' }
    $baseline = $null
  } else {
    if ($before.Name -ne "/$container" -or $before.ProjectLabel -ne $project -or $before.Status -ne 'exited' -or
      $projectContainers.Count -ne 1 -or $projectContainers[0] -ne $container) {
      throw 'Existing v2 DB container identity/state or project container set is unexpected.'
    }
    $baseline = $before
  }
  $volumes = @(docker volume ls --filter "label=com.supabase.cli.project=$project" --format '{{.Name}}' | Sort-Object)
  $expectedVolumes = @('supabase_db_urban_sport_wompi_validation_v2', 'supabase_edge_runtime_urban_sport_wompi_validation_v2' | Sort-Object)
  if ($LASTEXITCODE -ne 0 -or (Compare-Object $expectedVolumes $volumes).Count -ne 0) {
    throw 'Unexpected v2 project volume set.'
  }
  $listeners = @(Get-NetTCPConnection -State Listen -LocalPort 55720 -ErrorAction SilentlyContinue)
  $published = @(docker ps -a --format '{{.Names}}|{{.Ports}}' | Where-Object { $_ -match ':55720\b' })
  if ($LASTEXITCODE -ne 0 -or $listeners.Count -ne 0 -or $published.Count -ne 0) {
    throw 'Host port 55720 is not free.'
  }

  New-Item -ItemType Directory -Force -Path $reportDirectory | Out-Null
  $attemptStart = [DateTime]::UtcNow
  $attemptStartUtc = $attemptStart.ToString('o')
  $since = $attemptStart.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
  $eventFormat = '{{.Time}}|{{.Action}}|{{.Actor.ID}}|{{.Actor.Attributes.name}}|{{.Actor.Attributes.image}}|{{.Actor.Attributes.exitCode}}|{{.Actor.Attributes.signal}}'
  $eventArguments = @('events', '--filter', "container=$container", '--since', $since, '--format', $eventFormat)
  $eventProcess = Start-Process -FilePath $dockerPath -ArgumentList $eventArguments -NoNewWindow -PassThru -RedirectStandardOutput $eventsPath -RedirectStandardError $eventsErrorPath
  $eventPid = $eventProcess.Id
  Start-Sleep -Milliseconds 400
  if ($eventProcess.HasExited) { throw "Docker events capture exited early with code $($eventProcess.ExitCode)." }

  $startAttempted = $true
  $cliArguments = @('db', 'start', '--workdir', "`"$workdir`"", '--network-id', $networkName)
  $cliProcess = Start-Process -FilePath $cliPath -ArgumentList $cliArguments -NoNewWindow -PassThru -RedirectStandardOutput $cliStdoutPath -RedirectStandardError $cliStderrPath
  $cliPid = $cliProcess.Id
  $deadline = [DateTime]::UtcNow.AddSeconds(90)
  $cycleSeen = $false
  while ([DateTime]::UtcNow -lt $deadline) {
    $cliProcess.Refresh()
    $cliExited = $cliProcess.HasExited
    if ($cliExited -and $null -eq $cliExitCode) { $cliExitCode = $cliProcess.ExitCode }
    $snapshot = Get-Snapshot
    $decision = Get-CycleDecision -Baseline $baseline -Snapshot $snapshot -CliExited $cliExited -CycleSeen $cycleSeen
    if ($decision -eq 'identity-mismatch') {
      $result = 'FAIL'
      $reason = 'El contenedor del nombre v2 no conserva la identidad/etiqueta aprobada.'
      break
    }
    if ($decision -in @('new-running', 'new-pending', 'new-exited')) { $cycleSeen = $true }
    if ($decision -eq 'new-running') {
      $activeEvidence = $snapshot
      $networks = @($snapshot.Networks.PSObject.Properties.Name)
      $networkPass = $networks.Count -eq 1 -and $networks[0] -eq $networkName
      if (-not $networkPass) {
        $result = 'FAIL'
        $reason = 'El contenedor activo no pertenece exclusivamente a la red v2 aprobada.'
        break
      }
      $activeBindings = @(Get-Bindings $snapshot.NetworkSettingsPorts)
      if ($activeBindings.Count -gt 0) {
        $bindingPass = $activeBindings.Count -eq 1 -and
          $activeBindings[0].HostIp -eq '127.0.0.1' -and
          [string]$activeBindings[0].HostPort -eq '55720'
        if ($bindingPass -and $networkPass) {
          $result = 'PASS'
          $reason = 'Único binding activo 127.0.0.1:55720 en la red v2 aprobada.'
        } else {
          $result = 'FAIL'
          $reason = 'Binding activo o pertenencia a red distintos de lo aprobado.'
        }
        break
      }
    } elseif ($decision -eq 'new-exited') {
      $exitEvidence = $snapshot
      $reason = 'El ciclo nuevo terminó antes de observar un binding activo.'
      $rawLogs = @(docker logs --timestamps --tail 60 $container 2>$null)
      $safeLogs = @($rawLogs | ForEach-Object {
        if ($_ -match '(?i)password|secret|token|authorization|service.role|api.?key|postgres(?:ql)?://|://[^/@:]+:[^/@]+@') { '[REDACTED]' } else { $_ }
      })
      break
    } elseif ($decision -eq 'cli-exited-no-cycle') {
      $reason = "La CLI terminó con código $cliExitCode sin observar un ciclo nuevo."
      break
    }
    Start-Sleep -Milliseconds 200
  }
  if ($result -eq 'NO VERIFICADO' -and [DateTime]::UtcNow -ge $deadline -and $reason -eq 'No se observó un binding activo dentro del límite.') {
    $reason = 'Timeout global de 90 segundos sin observar un binding activo.'
  }
} catch {
  $reason = $_.Exception.Message
} finally {
  if ($null -ne $cliProcess -and -not $cliProcess.HasExited) {
    Stop-Process -Id $cliPid -Force -ErrorAction SilentlyContinue
    $cliTerminatedByScript = $true
    $cliProcess.WaitForExit(5000) | Out-Null
  }
  if ($null -ne $cliProcess) {
    $cliProcess.Refresh()
    if ($cliProcess.HasExited) { $cliExitCode = $cliProcess.ExitCode }
  }

  $cleanupDeadline = [DateTime]::UtcNow.AddSeconds(12)
  do {
    $current = Get-Snapshot
    if ($startAttempted -and $null -ne $current -and $current.Name -eq "/$container" -and
      $current.ProjectLabel -eq $project -and $current.Status -eq 'running') {
      $stopIssuedUtc = [DateTime]::UtcNow.ToString('o')
      $stopOut = Join-Path $env:TEMP "wompi-v2-stop-$stamp.out"
      $stopErr = Join-Path $env:TEMP "wompi-v2-stop-$stamp.err"
      $stopProcess = Start-Process -FilePath $dockerPath -ArgumentList @('stop', $container) -NoNewWindow -PassThru -RedirectStandardOutput $stopOut -RedirectStandardError $stopErr
      $stopPid = $stopProcess.Id
      if (-not $stopProcess.WaitForExit(15000)) {
        Stop-Process -Id $stopPid -Force -ErrorAction SilentlyContinue
        $stopExitCode = -1
      } else {
        $stopExitCode = $stopProcess.ExitCode
      }
      Remove-Item -LiteralPath $stopOut, $stopErr -Force -ErrorAction SilentlyContinue
    }
    if ($null -eq $current -or $current.Status -ne 'running') { break }
    Start-Sleep -Milliseconds 250
  } while ([DateTime]::UtcNow -lt $cleanupDeadline)

  if ($null -ne $eventProcess -and -not $eventProcess.HasExited) {
    Stop-Process -Id $eventPid -Force -ErrorAction SilentlyContinue
    $eventProcess.WaitForExit(3000) | Out-Null
  }
  if ($null -ne $eventProcess) { $eventProcess.Refresh() }
  Remove-Item -LiteralPath $eventsErrorPath -Force -ErrorAction SilentlyContinue
  $events = @(Get-Content -LiteralPath $eventsPath -ErrorAction SilentlyContinue)
  $safeCliStdout = @(Get-SafeLines -Path $cliStdoutPath -StreamName 'stdout')
  $safeCliStderr = @(Get-SafeLines -Path $cliStderrPath -StreamName 'stderr')
  Remove-Item -LiteralPath $cliStdoutPath, $cliStderrPath -Force -ErrorAction SilentlyContinue
  $final = Get-Snapshot
  $finalPortFree = @(Get-NetTCPConnection -State Listen -LocalPort 55720 -ErrorAction SilentlyContinue).Count -eq 0
  $finalVolumes = @(docker volume ls --filter "label=com.supabase.cli.project=$project" --format '{{.Name}}' | Sort-Object)
  $report = [ordered]@{
    Result = $result
    Reason = $reason
    ProjectId = $project
    Workdir = 'supabase-wompi-validation-v2'
    Network = $networkName
    BaselineContainer = $baseline
    AttemptStartUtc = $attemptStartUtc
    ContainerWhileRunning = $activeEvidence
    SpontaneousExit = $exitEvidence
    TimestampedLogs = $safeLogs
    Events = $events
    StartAttempted = $startAttempted
    CliPid = $cliPid
    CliExitCode = $cliExitCode
    CliTerminatedByScript = $cliTerminatedByScript
    CliStdoutFiltered = $safeCliStdout
    CliStderrFiltered = $safeCliStderr
    EventPid = $eventPid
    ScriptStopIssuedUtc = $stopIssuedUtc
    ScriptStopExitCode = $stopExitCode
    FinalContainerState = if ($null -ne $final) { $final.Status } else { 'missing' }
    FinalPort55720Free = $finalPortFree
    FinalVolumes = $finalVolumes
  }
  $report | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $reportPath -Encoding utf8
  Write-Output "RESULT=$result"
  Write-Output "REASON=$reason"
  Write-Output "EVIDENCE=$reportPath"
  Write-Output "EVENTS=$eventsPath"
  Write-Output "CLI_EXIT=$cliExitCode STOP_EXIT=$stopExitCode"
}

if ($result -eq 'FAIL') { exit 2 }
if ($result -eq 'NO VERIFICADO') { exit 3 }
exit 0