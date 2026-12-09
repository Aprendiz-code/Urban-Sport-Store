param([switch]$CheckGuardsOnly)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$validationRoot = Join-Path $repoRoot 'supabase-wompi-validation-v2'
$migrationTarget = Join-Path $validationRoot 'supabase/migrations'
$testTarget = Join-Path $validationRoot 'supabase/tests'
$baselineFile = '00000000000000_wompi_validation_pre_a3_a4.sql'
$baselineSource = Join-Path $repoRoot "supabase-wompi-validation/supabase/migrations/$baselineFile"

function Test-ApprovedValidationConfig {
  param(
    [Parameter(Mandatory)][string]$Contents,
    [string]$ExpectedProjectId = 'urban_sport_wompi_validation_v2',
    [int]$ExpectedDbPort = 55720
  )

  $projectMatches = [regex]::Matches($Contents, '(?m)^project_id\s*=\s*"([^"]+)"\s*$')
  $dbMatches = [regex]::Matches($Contents, '(?ms)^\[db\]\s*\r?\n(?<body>.*?)(?=^\[|\z)')
  if ($projectMatches.Count -ne 1 -or $dbMatches.Count -ne 1) { return $false }
  if ($projectMatches[0].Groups[1].Value -cne $ExpectedProjectId) { return $false }
  $portMatches = [regex]::Matches($dbMatches[0].Groups['body'].Value, '(?m)^\s*port\s*=\s*(\d+)\s*$')
  return $portMatches.Count -eq 1 -and $portMatches[0].Groups[1].Value -ceq [string]$ExpectedDbPort
}

if (-not (Test-Path -LiteralPath (Join-Path $validationRoot 'supabase/config.toml'))) {
  throw 'Dedicated Wompi validation config is missing.'
}
$config = Get-Content -LiteralPath (Join-Path $validationRoot 'supabase/config.toml') -Raw
if (-not (Test-ApprovedValidationConfig -Contents $config)) {
  throw 'Validation config does not match the approved project id and PostgreSQL port.'
}

if ($CheckGuardsOnly) {
  $wrongProject = $config.Replace('urban_sport_wompi_validation_v2', 'urban_sport_wompi_validation_other')
  $wrongPort = [regex]::Replace($config, '(?m)^(\s*port\s*=\s*)55720\s*$', '${1}55721', 1)
  $duplicateProject = $config + "`r`nproject_id = `"urban_sport_wompi_validation_v2`"`r`n"
  $duplicatePort = [regex]::Replace($config, '(?m)^(\s*port\s*=\s*55720\s*)$', '$1' + "`r`nport = 55721", 1)
  if ((-not (Test-ApprovedValidationConfig -Contents $config)) -or
    (Test-ApprovedValidationConfig -Contents $wrongProject) -or
    (Test-ApprovedValidationConfig -Contents $wrongPort) -or
    (Test-ApprovedValidationConfig -Contents $duplicateProject) -or
    (Test-ApprovedValidationConfig -Contents $duplicatePort)) {
    throw 'Validation config guard positive/negative checks failed.'
  }
  Write-Output 'V2 config guard checks passed: expected id/port accepted; wrong id/port rejected.'
  exit 0
}
if (-not (Test-Path -LiteralPath $baselineSource)) {
  throw 'Synthetic pre-A3/A4 baseline source is missing.'
}

$migrationFiles = @(
  $baselineFile,
  '20261021000200_production_payment_shipping_tables.sql',
  '20261021000300_production_requote_rpcs.sql',
  '20261021221516_production_wompi_payment_link_sessions.sql'
)
$testFiles = @('20261021221516_production_wompi_payment_link_sessions.test.sql')

foreach ($file in $migrationFiles) {
  $source = if ($file -eq $baselineFile) {
    $baselineSource
  } else {
    Join-Path $repoRoot "supabase/migrations/$file"
  }
  $target = Join-Path $migrationTarget $file
  if (-not (Test-Path -LiteralPath $source)) { throw "Required source migration is missing: $file" }
  if (Test-Path -LiteralPath $target) { throw "Refusing to overwrite validation migration: $file" }
}

foreach ($file in $testFiles) {
  $source = Join-Path $repoRoot "supabase/tests/$file"
  $target = Join-Path $testTarget $file
  if (-not (Test-Path -LiteralPath $source)) { throw "Required source test is missing: $file" }
  if (Test-Path -LiteralPath $target) { throw "Refusing to overwrite validation test: $file" }
}

New-Item -ItemType Directory -Force -Path $migrationTarget, $testTarget | Out-Null
foreach ($file in $migrationFiles) {
  $source = if ($file -eq $baselineFile) {
    $baselineSource
  } else {
    Join-Path $repoRoot "supabase/migrations/$file"
  }
  Copy-Item -LiteralPath $source -Destination $migrationTarget
}
foreach ($file in $testFiles) {
  Copy-Item -LiteralPath (Join-Path $repoRoot "supabase/tests/$file") -Destination $testTarget
}

Write-Output 'Prepared isolated Wompi validation workdir files only. No database or Docker operations were performed.'