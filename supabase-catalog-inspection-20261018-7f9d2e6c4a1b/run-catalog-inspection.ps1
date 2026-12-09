& {
    $scriptRoot = $PSScriptRoot
    $workspaceRoot = Split-Path -Parent $scriptRoot
    $sqlPath = Join-Path $scriptRoot 'catalog-inspection.sql'
    $expectedSqlSha256 = 'a25ec018ad366c83d8deb967a8f66e43a50a74cc2febb67cd0eef725b261bb8a'

    try {
        $sql = Get-Content -LiteralPath $sqlPath -Raw -ErrorAction Stop
        $actualSqlSha256 = (Get-FileHash -LiteralPath $sqlPath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    }
    catch {
        throw 'No se pudo leer o verificar catalog-inspection.sql. Se detiene sin consultar Supabase.'
    }

    if ($actualSqlSha256 -cne $expectedSqlSha256) {
        throw 'El SHA-256 de catalog-inspection.sql no coincide. Se detiene sin consultar Supabase.'
    }

    $projectRefPath = Join-Path $workspaceRoot 'supabase/.temp/project-ref'
    try {
        $projectRef = (Get-Content -LiteralPath $projectRefPath -Raw -ErrorAction Stop).Trim()
    }
    catch {
        throw 'No se pudo leer supabase/.temp/project-ref. Se detiene sin cambiar el vínculo ni consultar Supabase.'
    }

    if ($projectRef -cne 'geapxdyyfmygqrqfnier') {
        throw 'El project-ref no coincide. Se detiene sin cambiar el vínculo ni consultar Supabase.'
    }

    $evidenceDir = Join-Path $scriptRoot ('evidence-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $evidenceDir -ErrorAction Stop | Out-Null
    $stdoutPath = Join-Path $evidenceDir 'stdout.txt'
    $stderrPath = Join-Path $evidenceDir 'stderr.txt'

    Push-Location -LiteralPath $workspaceRoot
    try {
        supabase db query --linked $sql 1> $stdoutPath 2> $stderrPath
        $cliExitCode = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }

    Write-Output "CLI exit code: $cliExitCode"
    Write-Output "stdout: $stdoutPath"
    Write-Output "stderr: $stderrPath"
}
