param()
$ErrorActionPreference = 'Stop'

$retry = 'retry-14'
$work = 'C:\Users\proba\AppData\Local\Temp\urban-sport-store-cancel-work-20261123-retry-14'
$container = 'urban-sport-store-cancel-pg-20261123-retry-14'
$evidence = Join-Path $PSScriptRoot 'run-pending-cancellation-retry-14-evidence'
$pgdata = Join-Path $work 'pgdata'
$fixtures = Join-Path $work 'fixtures'
$image = 'postgres@sha256:ef257d85f76e48da1c64832459b59fcaba1a4dac97bf5d7450c77753542eee94'
$migration = 'C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase-review\pending-order-cancellation-manually-versioned-20261121210907\20261121210907_pending_order_cancellation.sql'
$suite = 'C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\tests\pending_order_cancellation.test.sql'
$docker = (Get-Command docker -ErrorAction Stop).Source
$created = $false
$attached = $null
$failure = $null

function Invoke-Captured {
  param([string]$Name, [string[]]$Arguments)
  $stdout = Join-Path $evidence "$Name.stdout.txt"
  $stderr = Join-Path $evidence "$Name.stderr.txt"
  $exit = Join-Path $evidence "$Name.exit-code.txt"
  $startInfo = New-Object System.Diagnostics.ProcessStartInfo
  $startInfo.FileName = $docker
  foreach ($argument in $Arguments) { [void]$startInfo.ArgumentList.Add($argument) }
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
  [pscustomobject]@{ ExitCode=$code; Stdout=$stdout; Stderr=$stderr }
}

try {
  New-Item -ItemType Directory -Path $evidence -Force | Out-Null
  $runnerStatus = [ordered]@{
    Status='running'; Retry=$retry; Work=$work; Container=$container
    StartedAtUtc=[DateTime]::UtcNow.ToString('o'); AttachedProcessAlive=$false
  }
  $runnerStatus | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $evidence 'final-runner-status.json') -Encoding utf8

  if (Test-Path -LiteralPath $work) { throw "Refusing existing exact work folder: $work" }
  $containerPre = Invoke-Captured '001-container-name-preflight' @('ps','-a','--filter','name=^/'+$container+'$','--format','{{.Names}}')
  if ($containerPre.ExitCode -ne 0 -or (Get-Content -LiteralPath $containerPre.Stdout -Raw).Trim()) { throw "Exact container preflight failed or found existing container: $container" }

  New-Item -ItemType Directory -Path $pgdata -Force | Out-Null
  New-Item -ItemType Directory -Path $fixtures -Force | Out-Null

  $migrationHash = (Get-FileHash -LiteralPath $migration -Algorithm SHA256).Hash
  $suiteHash = (Get-FileHash -LiteralPath $suite -Algorithm SHA256).Hash
  if ($migrationHash -ne '194F2C728D6E4EDC8C4ECC76BDF8428B18FB0BD825BCC4FE6C8861DB8B796932') { throw "Migration hash mismatch: $migrationHash" }
  if ($suiteHash -ne '6193547F4B2F36E3105865DE6FDB25164A775466B6F9EB0C583700FFC72776BD') { throw "Suite hash mismatch: $suiteHash" }

  Copy-Item -LiteralPath $migration -Destination (Join-Path $fixtures '20261121210907_pending_order_cancellation.sql')
  Copy-Item -LiteralPath $suite -Destination (Join-Path $fixtures 'pending_order_cancellation.test.sql')

  $imageInspect = Invoke-Captured '002-pinned-image-inspect' @('image','inspect','--format','{{.Id}}|{{join .RepoDigests "|"}}',$image)
  if ($imageInspect.ExitCode -ne 0) { throw 'Pinned image is unavailable locally.' }

  $password = [Convert]::ToBase64String([Guid]::NewGuid().ToByteArray())
  $passwordFile = Join-Path $work 'ephemeral-password.txt'
  [System.IO.File]::WriteAllBytes($passwordFile, [System.Text.Encoding]::ASCII.GetBytes($password + "`n"))

  $init = 'mkdir -p "$PGDATA" /var/run/postgresql && chown -R postgres:postgres "$PGDATA" && chown postgres:postgres /var/run/postgresql && chmod 3777 /var/run/postgresql && printf "RETRY14_INIT_START\\n" && exec su-exec postgres sh -c ''initdb --username=postgres --auth-local=scram-sha-256 --auth-host=scram-sha-256 --pwfile=/dev/stdin -D "$PGDATA" && printf "RETRY14_INIT_COMPLETE\\n" && exec postgres -D "$PGDATA" -c listen_addresses= -c password_encryption=scram-sha-256'''
  $createArgs = @('create','--interactive','--name',$container,'--label','com.urban-sport.cancel-retry=retry-14','--network','none','--env','PGDATA=/var/lib/postgresql/data','--mount',"type=bind,source=$pgdata,target=/var/lib/postgresql/data",'--mount',"type=bind,source=$fixtures,target=/fixtures,readonly",'--entrypoint','/bin/sh',$image,'-c',$init)
  $create = Invoke-Captured '003-create-isolated-postgres' $createArgs
  if ($create.ExitCode -ne 0) { throw 'docker create failed.' }
  $created = $true

  $startInfo = New-Object System.Diagnostics.ProcessStartInfo
  $startInfo.FileName = $docker
  foreach ($arg in @('start','--attach','--interactive',$container)) { [void]$startInfo.ArgumentList.Add($arg) }
  $startInfo.RedirectStandardInput = $true
  $startInfo.RedirectStandardOutput = $true
  $startInfo.RedirectStandardError = $true
  $startInfo.UseShellExecute = $false
  $startInfo.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
  $attached = [System.Diagnostics.Process]::Start($startInfo)
  $passwordBytes = [System.IO.File]::ReadAllBytes($passwordFile)
  $attached.StandardInput.BaseStream.Write($passwordBytes,0,$passwordBytes.Length)
  $attached.StandardInput.Close()
  $stdoutTask = $attached.StandardOutput.ReadToEndAsync()
  $stderrTask = $attached.StandardError.ReadToEndAsync()

  $deadline = [DateTime]::UtcNow.AddSeconds(90)
  do {
    $stateCapture = Invoke-Captured '004-readiness-state' @('container','inspect','--format','{{.State.Status}}',$container)
    $state = (Get-Content -LiteralPath $stateCapture.Stdout -Raw).Trim()
    if ($state -notin @('created','starting','running')) { throw "PostgreSQL container stopped before readiness (status=$state)" }
    if ($attached.HasExited) { throw "Attached docker start process exited before readiness (exit=$($attached.ExitCode))" }
    if ($state -eq 'running') { break }
    Start-Sleep -Milliseconds 300
  } while ([DateTime]::UtcNow -lt $deadline)
  throw 'PostgreSQL readiness timeout after 90 seconds.'
} catch {
  $caught = $_
  $failure = [ordered]@{
    Type=$caught.Exception.GetType().FullName
    Message=$caught.Exception.Message
    ExceptionStackTrace=$caught.Exception.StackTrace
    ScriptStackTrace=$caught.ScriptStackTrace
    Invocation=[ordered]@{
      ScriptName=$caught.InvocationInfo.ScriptName
      Line=$caught.InvocationInfo.Line
      LineNumber=$caught.InvocationInfo.ScriptLineNumber
      ColumnNumber=$caught.InvocationInfo.OffsetInLine
    }
  }
  $failure | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $evidence 'failure-record.json') -Encoding utf8
  Write-Output 'ORIGINAL_EXCEPTION_BEGIN'
  Write-Output ($failure | ConvertTo-Json -Depth 10)
  Write-Output 'ORIGINAL_EXCEPTION_END'

  Invoke-Captured '005-failure-container-logs-tail200' @('logs','--timestamps','--tail','200',$container) | Out-Null
  Invoke-Captured '006-failure-container-inspect' @('inspect',$container) | Out-Null
} finally {
  if ($attached) {
    if (-not $attached.HasExited) { try { $attached.Kill($true) } catch {} }
  }
  if ($created) {
    Invoke-Captured '007-cleanup-exact-container' @('container','rm','--force',$container) | Out-Null
  }
  if (Test-Path -LiteralPath $work) {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
  }
  $runnerStatus.Status = if ($failure) { 'failed' } else { 'passed' }
  $runnerStatus.CompletedAtUtc = [DateTime]::UtcNow.ToString('o')
  $runnerStatus.AttachedProcessAlive = if ($attached) { -not $attached.HasExited } else { $false }
  $runnerStatus.AttachedProcessExitCode = if ($attached) { $attached.ExitCode } else { $null }
  $runnerStatus | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $evidence 'final-runner-status.json') -Encoding utf8
}

if ($failure) { exit 1 }
exit 0
