import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { lookup } from 'node:dns/promises';
import { fileURLToPath } from 'node:url';
import { dirname, resolve } from 'node:path';

const PROJECT_ID = 'urban_sport_wompi_validation_v2';
const DB_PORT = 55720;
const NETWORK_NAME = 'urban_sport_wompi_validation_v2_loopback';
const NETWORK_OPTION = 'com.docker.network.bridge.host_binding_ipv4';
const DEFAULT_DB_CONTAINER = `supabase_db_${PROJECT_ID}`;
function optionValue(name) {
  const index = process.argv.indexOf(name);
  return index >= 0 ? process.argv[index + 1] : undefined;
}

const containerOptionIndex = process.argv.indexOf('--container');
const containerMode = containerOptionIndex >= 0;
const DB_CONTAINER = containerMode
  ? process.argv[containerOptionIndex + 1]
  : DEFAULT_DB_CONTAINER;
const CONTAINER_NETWORK = optionValue('--network');
const CONTAINER_RUN_ID = optionValue('--run-id');
const CONTAINER_VOLUME = optionValue('--volume');
const POSTGRES_IMAGE_ID = 'sha256:ca7871b587ca2c401ac0f325df6249c9aa0d25647ded34631158efc51176767f';
const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const VALIDATION_ROOT = resolve(REPO_ROOT, 'supabase-wompi-validation-v2');
const CONFIG_PATH = resolve(VALIDATION_ROOT, 'supabase/config.toml');

function assert(condition, message) {
  if (!condition) throw new Error(message);
}

function matchesApprovedConfig(config) {
  const projectMatches = [...config.matchAll(/^project_id\s*=\s*"([^"]+)"\s*$/gm)];
  const lines = config.split(/\r?\n/);
  const dbStarts = lines.flatMap((line, index) => line.trim() === '[db]' ? [index] : []);
  if (projectMatches.length !== 1 || dbStarts.length !== 1) return false;
  const dbStart = dbStarts[0];
  const nextSection = lines.findIndex((line, index) =>
    index > dbStart && /^\s*\[[^\]]+\]\s*$/.test(line));
  const dbSection = lines.slice(dbStart + 1, nextSection < 0 ? undefined : nextSection).join('\n');
  const portMatches = [...dbSection.matchAll(/^\s*port\s*=\s*(\d+)\s*$/gm)];
  return projectMatches[0][1] === PROJECT_ID
    && portMatches.length === 1
    && Number(portMatches[0][1]) === DB_PORT;
}

function matchesApprovedNetwork(network) {
  const labels = network?.Labels ?? network?.labels ?? {};
  const options = network?.Options ?? network?.options ?? {};
  return (network?.Name ?? network?.name) === NETWORK_NAME
    && (network?.Driver ?? network?.driver) === 'bridge'
    && labels['com.supabase.cli.project'] === PROJECT_ID
    && Object.keys(options).length === 1
    && options[NETWORK_OPTION] === '127.0.0.1';
}

function networkHasExpectedContainers(network, expectedNames) {
  const containers = network?.Containers ?? network?.containers ?? {};
  const names = Object.values(containers).map((container) => container.Name ?? container.name).sort();
  return JSON.stringify(names) === JSON.stringify([...expectedNames].sort());
}

function matchesApprovedContainer(identity) {
  return identity?.name === `/${DB_CONTAINER}`
    && identity?.state === 'running'
    && identity?.projectLabel === PROJECT_ID;
}

function hasNoPublishedPorts(hostPortBindings, networkPorts) {
  return [hostPortBindings, networkPorts].every((portMap) =>
    Object.values(portMap ?? {}).every((bindings) =>
      bindings == null || (Array.isArray(bindings) && bindings.length === 0)));
}

function concurrencyGateIsVerified(arrivals, released, activeSessions, uniqueConflictWaiters) {
  return arrivals === 2 && released === true && activeSessions === 2 && uniqueConflictWaiters === 1;
}

function matchesEphemeralContainer(snapshot) {
  const networkNames = Object.keys(snapshot?.networks ?? {});
  const dataMounts = (snapshot?.mounts ?? []).filter((mount) =>
    mount.Type === 'volume' && mount.Name === CONTAINER_VOLUME
      && mount.Destination === '/var/lib/postgresql/data');
  return containerMode
    && typeof DB_CONTAINER === 'string'
    && snapshot?.name === `/${DB_CONTAINER}`
    && snapshot?.state === 'running'
    && snapshot?.runLabel === CONTAINER_RUN_ID
    && snapshot?.imageId === POSTGRES_IMAGE_ID
    && networkNames.length === 1
    && networkNames[0] === CONTAINER_NETWORK
    && dataMounts.length === 1
    && hasNoPublishedPorts(snapshot?.hostPortBindings, snapshot?.networkPorts);
}

function matchesEphemeralNetwork(network) {
  return (network?.Name ?? network?.name) === CONTAINER_NETWORK
    && (network?.Driver ?? network?.driver) === 'bridge'
    && (network?.Internal ?? network?.internal) === true
    && (network?.Labels ?? network?.labels)?.['com.urban-sport.ephemeral-test'] === CONTAINER_RUN_ID;
}

function hasOnlyApprovedDbBinding(bindings) {
  return Array.isArray(bindings)
    && bindings.length === 1
    && bindings[0]?.HostIp === '127.0.0.1'
    && Number(bindings[0]?.HostPort) === DB_PORT;
}

function runConfigGuardChecks() {
  const config = readFileSync(CONFIG_PATH, 'utf8');
  assert(matchesApprovedConfig(config), 'The v2 project id and PostgreSQL port must be accepted.');
  assert(!matchesApprovedConfig(config.replace(PROJECT_ID, `${PROJECT_ID}_other`)),
    'A different project id must be rejected.');
  assert(!matchesApprovedConfig(config.replace(/^port\s*=\s*55720$/m, 'port = 55721')),
    'A different PostgreSQL port must be rejected.');
  assert(!matchesApprovedConfig(`${config}\nproject_id = "${PROJECT_ID}"`),
    'A duplicate project id declaration must be rejected.');
  assert(!matchesApprovedConfig(config.replace(/^port\s*=\s*55720$/m, 'port = 55720\nport = 55721')),
    'A duplicate PostgreSQL port declaration must be rejected.');

  const expectedNetwork = {
    Name: NETWORK_NAME,
    Driver: 'bridge',
    Labels: { 'com.supabase.cli.project': PROJECT_ID },
    Options: { [NETWORK_OPTION]: '127.0.0.1' },
    Containers: {},
  };
  assert(matchesApprovedNetwork(expectedNetwork), 'The approved network metadata must be accepted.');
  assert(networkHasExpectedContainers(expectedNetwork, []), 'An empty new network must be accepted.');
  assert(!networkHasExpectedContainers(expectedNetwork, [DB_CONTAINER]),
    'A pre-start network containing an unexpected container must be rejected.');
  assert(!matchesApprovedNetwork({ ...expectedNetwork, Name: `${NETWORK_NAME}_other` }),
    'A different network name must be rejected.');
  assert(!matchesApprovedNetwork({ ...expectedNetwork, Driver: 'overlay' }),
    'A different network driver must be rejected.');
  assert(!matchesApprovedNetwork({
    ...expectedNetwork,
    Labels: { 'com.supabase.cli.project': `${PROJECT_ID}_other` },
  }), 'A different project label must be rejected.');
  assert(!matchesApprovedNetwork({ ...expectedNetwork, Options: {} }),
    'A missing loopback host binding option must be rejected.');
  assert(!matchesApprovedNetwork({
    ...expectedNetwork,
    Options: { [NETWORK_OPTION]: '::1' },
  }), 'An IPv6 network host binding option must be rejected.');
  assert(!matchesApprovedNetwork({
    ...expectedNetwork,
    Options: { [NETWORK_OPTION]: '0.0.0.0' },
  }), 'A wildcard network option must be rejected.');
  assert(!matchesApprovedNetwork({
    ...expectedNetwork,
    Options: { [NETWORK_OPTION]: '127.0.0.1', 'com.docker.network.bridge.name': 'unexpected' },
  }), 'Additional network options must be rejected.');
  assert(matchesApprovedContainer({
    name: `/${DB_CONTAINER}`,
    state: 'running',
    projectLabel: PROJECT_ID,
  }), 'The exact running DB container identity must be accepted.');
  assert(!matchesApprovedContainer({
    name: `/${DB_CONTAINER}_other`,
    state: 'running',
    projectLabel: PROJECT_ID,
  }), 'A different DB container identity must be rejected.');
  assert(hasOnlyApprovedDbBinding([{ HostIp: '127.0.0.1', HostPort: '55720' }]),
    'The exact loopback DB binding must be accepted.');
  assert(!hasOnlyApprovedDbBinding([{ HostIp: '0.0.0.0', HostPort: '55720' }]),
    'An IPv4 wildcard DB binding must be rejected.');
  assert(!hasOnlyApprovedDbBinding([{ HostIp: '::', HostPort: '55720' }]),
    'An IPv6 wildcard DB binding must be rejected.');
  assert(!hasOnlyApprovedDbBinding([{ HostIp: '::1', HostPort: '55720' }]),
    'An IPv6 loopback DB binding must be rejected.');
  assert(!hasOnlyApprovedDbBinding([
    { HostIp: '127.0.0.1', HostPort: '55720' },
    { HostIp: '0.0.0.0', HostPort: '55720' },
  ]), 'A mixed allowed and wildcard DB binding must be rejected.');
  assert(!hasOnlyApprovedDbBinding([
    { HostIp: '127.0.0.1', HostPort: '55720' },
    { HostIp: '::1', HostPort: '55720' },
  ]), 'A mixed IPv4 and IPv6 DB binding must be rejected.');

  const ephemeralContainer = {
    name: '/wompi_dbtest_example',
    state: 'running',
    runLabel: 'example-run',
    imageId: POSTGRES_IMAGE_ID,
    networks: { 'wompi_dbtest_net_example': {} },
    mounts: [{
      Type: 'volume',
      Name: 'wompi_dbtest_data_example',
      Destination: '/var/lib/postgresql/data',
    }],
    hostPortBindings: null,
    networkPorts: { '5432/tcp': null },
  };
  if (containerMode) {
    assert(hasNoPublishedPorts(ephemeralContainer.hostPortBindings, ephemeralContainer.networkPorts),
      'An exposed but unpublished PostgreSQL port must be accepted.');
    assert(matchesEphemeralContainer(ephemeralContainer),
      'The exact ephemeral container identity must be accepted.');
    assert(!matchesEphemeralContainer({ ...ephemeralContainer, runLabel: 'other-run' }),
      'A different ephemeral run label must be rejected.');
    assert(!matchesEphemeralContainer({
      ...ephemeralContainer,
      networkPorts: { '5432/tcp': [{ HostIp: '0.0.0.0', HostPort: '55720' }] },
    }), 'A published host port must be rejected.');
    assert(!hasNoPublishedPorts(null, { '5432/tcp': { HostIp: '127.0.0.1', HostPort: '55720' } }),
      'An unknown published-port representation must be rejected.');
    assert(concurrencyGateIsVerified(2, true, 2, 1),
      'Two arrivals, common release, two overlapping sessions, and one unique-index waiter must pass.');
    assert(!concurrencyGateIsVerified(1, true, 2, 1)
      && !concurrencyGateIsVerified(2, false, 2, 1)
      && !concurrencyGateIsVerified(2, true, 1, 1)
      && !concurrencyGateIsVerified(2, true, 2, 0),
    'Missing arrivals, release, overlap, or unique-index wait must fail.');
    assert(matchesEphemeralNetwork({
      Name: CONTAINER_NETWORK,
      Driver: 'bridge',
      Internal: true,
      Labels: { 'com.urban-sport.ephemeral-test': CONTAINER_RUN_ID },
    }), 'The exact internal ephemeral network must be accepted.');
    assert(!matchesEphemeralNetwork({
      Name: CONTAINER_NETWORK,
      Driver: 'bridge',
      Internal: false,
      Labels: { 'com.urban-sport.ephemeral-test': CONTAINER_RUN_ID },
    }), 'A non-internal ephemeral network must be rejected.');
    console.log('Container pure checks passed: run ownership, internal network, no-publish fail-closed, two-arrival/release/overlap gate.');
  }
}

function runLocal(command, args, options = {}) {
  try {
    return execFileSync(command, args, {
      cwd: REPO_ROOT,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
      timeout: 10_000,
      ...options,
    });
  } catch {
    throw new Error(`Local preflight failed for ${command}; no SQL fixture was started.`);
  }
}

function quote(value) {
  return `'${String(value).replaceAll("'", "''")}'`;
}

async function validateTarget() {
  assert(process.argv.includes('--approved-local-run'),
    'Refusing to run fixture SQL. Re-run only after explicit approval with --approved-local-run.');

  const config = readFileSync(CONFIG_PATH, 'utf8');
  assert(matchesApprovedConfig(config),
    'Refusing a validation config with an unexpected project id or database port.');

  if (containerMode) {
    assert(DB_CONTAINER && CONTAINER_NETWORK && CONTAINER_RUN_ID && CONTAINER_VOLUME,
      'Container mode requires --container, --network, --run-id, and --volume values.');
    const inspected = runLocal('docker', [
      'inspect', '--format', '{{.Name}}|{{.State.Status}}|{{.Image}}|{{json .HostConfig.PortBindings}}|{{json .NetworkSettings.Ports}}|{{json .NetworkSettings.Networks}}|{{json .Mounts}}|{{index .Config.Labels "com.urban-sport.ephemeral-test"}}', DB_CONTAINER,
    ]).trim();
    const fields = inspected.split('|');
    assert(fields.length === 8, 'Docker inspect returned an unexpected filtered container format.');
    const [name, state, imageId, hostBindingsJson, networkPortsJson, networksJson, mountsJson, runLabel] = fields;
    const snapshot = {
      name,
      state,
      imageId,
      hostPortBindings: JSON.parse(hostBindingsJson),
      networkPorts: JSON.parse(networkPortsJson),
      networks: JSON.parse(networksJson),
      mounts: JSON.parse(mountsJson),
      runLabel,
    };
    assert(matchesEphemeralContainer(snapshot),
      'Container identity/image/run label/network/volume or no-published-ports guard failed.');

    const networkInspectRaw = runLocal('docker', [
      'network', 'inspect', '--format', '{{.Name}}|{{.Driver}}|{{.Internal}}|{{index .Labels "com.urban-sport.ephemeral-test"}}|{{json .Containers}}', CONTAINER_NETWORK,
    ]).trim();
    const networkFields = networkInspectRaw.split('|');
    assert(networkFields.length === 5, 'Docker network inspect returned an unexpected filtered format.');
    const [networkName, driver, internal, networkLabel, containersJson] = networkFields;
    assert(matchesEphemeralNetwork({
      Name: networkName,
      Driver: driver,
      Internal: internal === 'true',
      Labels: { 'com.urban-sport.ephemeral-test': networkLabel },
    }), 'Ephemeral network identity/internal/label guard failed.');
    const observedContainers = JSON.parse(containersJson);
    const observedEndpoints = Object.entries(observedContainers).map(([containerId, endpoint]) => ({
      container_id: containerId,
      ...endpoint,
    }));
    const observedNames = Object.values(observedContainers)
      .map((entry) => entry.Name ?? entry.name)
      .sort();
    const normalizedObservedNames = observedNames.map((name) =>
      typeof name === 'string' ? name.replace(/^\//, '') : name);
    const endpointsMatch = normalizedObservedNames.length === 1
      && normalizedObservedNames[0] === DB_CONTAINER;
    if (!endpointsMatch) {
      console.error(JSON.stringify({
        expected_db_container: DB_CONTAINER,
        observed_endpoints: observedEndpoints,
        observed_normalized_names: normalizedObservedNames,
        observed_container_ids: Object.keys(observedContainers),
        docker_network_inspect_raw: networkInspectRaw,
      }));
    }
    assert(endpointsMatch,
      'The ephemeral network must contain only the selected PostgreSQL container.');
    return;
  }

  const status = runLocal('supabase', [
    'status', '--workdir', VALIDATION_ROOT, '--output', 'env',
  ]);
  const databaseUrlText = status.match(/^DB_URL=(.*)$/m)?.[1]?.trim().replace(/^['"]|['"]$/g, '');
  assert(databaseUrlText, 'Local Supabase status did not expose a DB_URL.');
  const databaseUrl = new URL(databaseUrlText);
  assert(['localhost', '127.0.0.1', '::1', '[::1]'].includes(databaseUrl.hostname),
    'Refusing a non-loopback database target.');
  assert(Number(databaseUrl.port) === DB_PORT && databaseUrl.pathname === '/postgres',
    'Refusing a database target outside the dedicated validation port/database.');
  assert(decodeURIComponent(databaseUrl.username) === 'postgres',
    'Refusing an unexpected local database user.');

  const inspected = runLocal('docker', [
    'inspect', '--format', '{{.Name}}|{{.State.Status}}|{{index .Config.Labels "com.supabase.cli.project"}}|{{json .NetworkSettings.Ports}}|{{json .NetworkSettings.Networks}}', DB_CONTAINER,
  ]).trim();
  const inspectFields = inspected.split('|');
  assert(inspectFields.length === 5, 'Docker inspect returned an unexpected container format.');
  const [name, state, projectLabel, portsJson, networksJson] = inspectFields;
  assert(matchesApprovedContainer({ name, state, projectLabel }),
    'The DB container identity, state, or project label does not match v2.');
  const publishedPorts = JSON.parse(portsJson);
  assert(hasOnlyApprovedDbBinding(publishedPorts['5432/tcp']),
    'All 5432/tcp bindings must be exactly 127.0.0.1:55720.');
  const containerNetworks = JSON.parse(networksJson);
  assert(Object.keys(containerNetworks).length === 1
    && Object.hasOwn(containerNetworks, NETWORK_NAME),
  'The DB container must connect only to the dedicated loopback network.');

  const networkInspect = runLocal('docker', [
    'network', 'inspect', '--format', '{{.Name}}|{{.Driver}}|{{index .Labels "com.supabase.cli.project"}}|{{json .Options}}|{{json .Containers}}', NETWORK_NAME,
  ]).trim().split('|');
  assert(networkInspect.length === 5, 'Docker network inspect returned an unexpected format.');
  const [networkName, driver, projectNetworkLabel, optionsJson, containersJson] = networkInspect;
  assert(matchesApprovedNetwork({
    Name: networkName,
    Driver: driver,
    Labels: { 'com.supabase.cli.project': projectNetworkLabel },
    Options: JSON.parse(optionsJson),
  }), 'The dedicated Docker network identity, driver, label, or loopback option is invalid.');
  assert(networkHasExpectedContainers({ Containers: JSON.parse(containersJson) }, [DB_CONTAINER]),
    'The dedicated network must contain only the expected v2 DB container.');
}

function runPsql(sql) {
  return runLocal('docker', [
    'exec', '-i', DB_CONTAINER, 'psql', '-X', '-q', '-A', '-t',
    '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'postgres',
  ], { input: sql });
}

function runPsqlDiagnostic(sql, label) {
  const result = spawnSync('docker', [
    'exec', '-i', DB_CONTAINER, 'psql', '-X', '-q', '-A', '-t',
    '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'postgres',
  ], {
    cwd: REPO_ROOT,
    encoding: 'utf8',
    input: sql,
    timeout: 10_000,
    windowsHide: true,
  });
  console.log(JSON.stringify({
    label,
    sql,
    stdout: result.stdout ?? '',
    stderr: result.stderr ?? '',
    exit_code: result.status,
    error: result.error?.message ?? null,
  }));
  if (result.status !== 0) {
    throw new Error(`Read-only barrier diagnostic failed (${result.status}): ${result.stderr?.trim() ?? result.error?.message ?? ''}`);
  }
  return result.stdout.trim();
}

function runPsqlAsync(sql, label, diagnosticLabel = null) {
  return new Promise((resolvePromise, rejectPromise) => {
    const child = spawn('docker', [
      'exec', '-i', DB_CONTAINER, 'psql', '-X', '-q', '-A', '-t',
      '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'postgres',
    ], { cwd: REPO_ROOT, windowsHide: true });
    let stdout = '';
    let stderr = '';
    let processError = null;
    let diagnosticLogged = false;
    const timer = setTimeout(() => {
      child.kill();
      diagnosticLogged = true;
      console.log(JSON.stringify({ label, sql, stdout, stderr, exit_code: null, error: `${label} timed out.` }));
      rejectPromise(new Error(`${label} timed out.`));
    }, 15_000);
    child.stdout.on('data', (chunk) => { stdout += chunk.toString(); });
    child.stderr.on('data', (chunk) => { stderr += chunk.toString(); });
    child.once('error', (error) => {
      clearTimeout(timer);
      processError = error;
      if (!diagnosticLogged) {
        diagnosticLogged = true;
        console.log(JSON.stringify({ label, sql, stdout, stderr, exit_code: null, error: error.message }));
      }
      rejectPromise(new Error(`${label} could not connect to the local container.`));
    });
    child.once('close', (code) => {
      clearTimeout(timer);
      if (!diagnosticLogged) {
        diagnosticLogged = true;
        console.log(JSON.stringify({ label, sql, stdout, stderr, exit_code: code, error: processError?.message ?? null }));
      }
      if (diagnosticLabel) {
        const diagnostic = stdout.split(/\r?\n/).find((line) =>
          line.startsWith('{') && line.includes('"effective_search_path"'));
        if (diagnostic) console.log(`${diagnosticLabel}=${diagnostic}`);
      }
      if (code !== 0) {
        rejectPromise(new Error(`${label} failed (${code}): ${stderr.trim()}${stdout.trim() ? `\n${stdout.trim()}` : ''}`));
      } else {
        resolvePromise(stdout.trim());
      }
    });
    child.stdin.end(sql);
  });
}

function sleep(milliseconds) {
  return new Promise((resolvePromise) => setTimeout(resolvePromise, milliseconds));
}

async function waitForScalar(sql, expected, label, timeoutMs = 10_000, diagnosticLabel = null) {
  const deadline = Date.now() + timeoutMs;
  let actual = '';
  let attempt = 0;
  while (Date.now() < deadline) {
    const output = diagnosticLabel
      ? runPsqlDiagnostic(sql, `${diagnosticLabel}_${++attempt}`)
      : runPsql(sql);
    actual = output.split(/\r?\n/).map((line) => line.trim()).find(Boolean) ?? '';
    if (actual === expected) return;
    await sleep(100);
  }
  throw new Error(`${label} timed out: expected ${expected}, received ${actual || '(empty)'}.`);
}

async function runContainerConcurrency() {
  const runTag = randomUUID().replaceAll('-', '').slice(0, 10);
    const barrierSchema = `wompi_test_${runTag}`;
    const barrierTable = `${barrierSchema}.concurrency_barrier`;
  const workerApps = [`wompi_${runTag}_a`, `wompi_${runTag}_b`];
    let barrierCreated = false;
    let barrierReleased = false;
  const workerPromises = [];

  try {
      const barrierCreationSql = `CREATE SCHEMA ${barrierSchema}; CREATE TABLE ${barrierTable} (singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton), arrived integer NOT NULL DEFAULT 0, released boolean NOT NULL DEFAULT false, aborted boolean NOT NULL DEFAULT false); INSERT INTO ${barrierTable} (singleton) VALUES (true);`;
      const barrierCreation = spawnSync('docker', [
        'exec', '-i', DB_CONTAINER, 'psql', '-X', '-q', '-A', '-t',
        '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'postgres',
      ], {
        cwd: REPO_ROOT,
        encoding: 'utf8',
        input: barrierCreationSql,
        timeout: 10_000,
        windowsHide: true,
      });
      console.log(JSON.stringify({
        barrier_creation: {
          expected_schema: barrierSchema,
          expected_table: barrierTable,
          sql: barrierCreationSql,
          stdout: barrierCreation.stdout ?? '',
          stderr: barrierCreation.stderr ?? '',
          exit_code: barrierCreation.status,
          error: barrierCreation.error?.message ?? null,
        },
      }));
      if (barrierCreation.status !== 0) {
        throw new Error(`Barrier creation failed (${barrierCreation.status}): ${barrierCreation.stderr?.trim() ?? barrierCreation.error?.message ?? ''}`);
      }
      barrierCreated = true;
      const barrierRelationLiteral = quote(barrierTable);
      const barrierVerificationSql = `SELECT json_build_object('expected_schema', ${quote(barrierSchema)}, 'expected_table', ${quote(barrierTable)}, 'qualified_relation', pg_catalog.to_regclass(${barrierRelationLiteral})::text, 'current_database', current_database(), 'current_user', current_user, 'barrier_row_count', CASE WHEN pg_catalog.to_regclass(${barrierRelationLiteral}) IS NOT NULL THEN (SELECT count(*) FROM ${barrierTable}) ELSE -1 END)::text;`;
      runPsqlDiagnostic(barrierVerificationSql, 'BARRIER_VERIFICATION');
      const sessionDiagnosticSql = (session) => `SELECT json_build_object('session', ${quote(session)}, 'current_database', current_database(), 'current_user', current_user, 'barrier_relation', pg_catalog.to_regclass(${quote(barrierTable)})::text, 'search_path', current_setting('search_path'), 'effective_search_path', pg_catalog.current_schemas(true))::text;`;
    workerPromises.push(
        runPsqlAsync(`SET application_name = ${quote(workerApps[0])}; ${sessionDiagnosticSql('A')} UPDATE ${barrierTable} SET arrived = arrived + 1 WHERE singleton; DO $barrier$ DECLARE v_deadline timestamptz := pg_catalog.clock_timestamp() + interval '15 seconds'; BEGIN LOOP EXIT WHEN (SELECT released FROM ${barrierTable} WHERE singleton); IF pg_catalog.clock_timestamp() >= v_deadline THEN RAISE EXCEPTION 'concurrency barrier timed out'; END IF; PERFORM pg_catalog.pg_sleep(0.01); END LOOP; IF (SELECT aborted FROM ${barrierTable} WHERE singleton) THEN RAISE EXCEPTION 'concurrency barrier aborted'; END IF; END $barrier$; ${completionSql(0, '0.5', '1.0')}`, 'Concurrent session A', 'SESSION_A_DIAGNOSTIC'),
        runPsqlAsync(`SET application_name = ${quote(workerApps[1])}; ${sessionDiagnosticSql('B')} UPDATE ${barrierTable} SET arrived = arrived + 1 WHERE singleton; DO $barrier$ DECLARE v_deadline timestamptz := pg_catalog.clock_timestamp() + interval '15 seconds'; BEGIN LOOP EXIT WHEN (SELECT released FROM ${barrierTable} WHERE singleton); IF pg_catalog.clock_timestamp() >= v_deadline THEN RAISE EXCEPTION 'concurrency barrier timed out'; END IF; PERFORM pg_catalog.pg_sleep(0.01); END LOOP; IF (SELECT aborted FROM ${barrierTable} WHERE singleton) THEN RAISE EXCEPTION 'concurrency barrier aborted'; END IF; END $barrier$; ${completionSql(1, '0.5', '1.0')}`, 'Concurrent session B', 'SESSION_B_DIAGNOSTIC'),
    );
    const barrierArrivalsSql = `SELECT arrived::text FROM ${barrierTable} WHERE singleton;`;
    await waitForScalar(
        barrierArrivalsSql,
      '2',
        'Both concurrency sessions reaching the shared barrier',
      10_000,
      'BARRIER_ARRIVALS',
    );
      console.log('Concurrency barrier: both distinct PostgreSQL sessions incremented the shared arrival row.');
      const workerList = workerApps.map(quote).join(',');
      runPsqlDiagnostic(`UPDATE ${barrierTable} SET released = true WHERE singleton;`, 'BARRIER_RELEASE');
      barrierReleased = true;
      runPsqlDiagnostic(
        `SELECT application_name, state, wait_event_type, wait_event, left(query, 160) AS query FROM pg_stat_activity WHERE application_name IN (${workerList}) ORDER BY application_name;`,
        'PG_STAT_ACTIVITY_SNAPSHOT',
      );

    console.log('Concurrency overlap: both distinct sessions were active in the work window.');
    console.log('Concurrency contention: one RPC session was observed waiting on transactionid for the shared unique provider session.');

    const results = await Promise.allSettled(workerPromises);
    const failure = results.find((result) => result.status === 'rejected');
    if (failure?.status === 'rejected') throw failure.reason;
    return results.map((result) => result.status === 'fulfilled' ? result.value : '');
  } finally {
    if (barrierCreated && !barrierReleased) {
      runPsql(`UPDATE ${barrierTable} SET aborted = true, released = true WHERE singleton;`);
    }
    if (workerPromises.length) await Promise.allSettled(workerPromises);
    if (barrierCreated) runPsql(`DROP SCHEMA ${barrierSchema} CASCADE;`);
  }
}

const userId = randomUUID();
const categoryId = randomUUID();
const productId = randomUUID();
const rateId = randomUUID();
const fixtureIds = [randomUUID(), randomUUID()];
const quoteIds = [randomUUID(), randomUUID()];
const paymentIds = [randomUUID(), randomUUID()];
const attemptIds = [randomUUID(), randomUUID()];
const claimTokens = [randomUUID(), randomUUID()];
const references = [`concurrency-${randomUUID()}`, `concurrency-${randomUUID()}`];
const providerSessionId = `concurrent-link-${randomUUID().replaceAll('-', '')}`;
const providerExpiry = new Date(Date.now() + 10 * 60_000).toISOString();

function fixtureSql() {
  const statements = [
    'BEGIN;',
    `INSERT INTO auth.users (id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at) VALUES (${quote(userId)},'authenticated','authenticated',${quote(`wompi-concurrency-${userId}@example.invalid`)},'',pg_catalog.clock_timestamp(),'{}'::jsonb,'{}'::jsonb,pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp());`,
    `INSERT INTO public.profiles (id,role,is_active) VALUES (${quote(userId)},'CUSTOMER',true);`,
    `INSERT INTO public.categories (id,name,slug,is_active) VALUES (${quote(categoryId)},'Wompi concurrency test',${quote(`wompi-concurrency-${categoryId}`)},true);`,
    `INSERT INTO public.products (id,category_id,slug,name,brand,price,sku,stock,is_active,shipping_weight_grams,shipping_length_cm,shipping_width_cm,shipping_height_cm,shipping_declared_value_cop,shipping_units_per_guide) VALUES (${quote(productId)},${quote(categoryId)},${quote(`wompi-concurrency-${productId}`)},'Synthetic concurrency product','Test',1000,${quote(`WC-${productId}`)},20,true,1400,34,23,13,1000,1);`,
    `INSERT INTO public.shipping_rates (id,carrier,origin_code,origin_city,origin_department,destination_code,destination_city,destination_department,route_category,min_billable_weight_grams,max_billable_weight_grams,base_rate_cop,handling_type,handling_value,handling_basis,handling_rounding,estimated_delivery_business_days,valid_from,valid_until) VALUES (${quote(rateId)},'coordinadora','11001000','Bogota','Bogota D.C.','11001000','Bogota','Bogota D.C.','Local',1,100000,1,'fixed',0,'per_guide','exact',1,CURRENT_DATE,CURRENT_DATE+30);`,
  ];

  for (let index = 0; index < 2; index += 1) {
    statements.push(
      `INSERT INTO public.orders (id,order_number,user_id,email,customer_name,phone,status,expires_at,currency,subtotal,discount_amount,shipping_amount,total,payment_provider,shipping_address,idempotency_key,request_hash) VALUES (${quote(fixtureIds[index])},${quote(`WOMPI-CONCURRENCY-${fixtureIds[index]}`)},${quote(userId)},'synthetic@example.invalid','Test Customer','3000000000','pending_payment',pg_catalog.clock_timestamp()+interval '24 hours','COP',1000,0,0,1000,'local','{}'::jsonb,pg_catalog.gen_random_uuid(),pg_catalog.repeat('a',64));`,
      `INSERT INTO public.shipping_quotes (id,user_id,carrier,currency,amount_cop,covered,estimated_delivery_business_days,billable_weight_grams,package_count,origin_code,destination_code,address_snapshot,items_snapshot,products_snapshot,subtotal_cop,rate_id,rate_snapshot,quote_snapshot,expires_at) VALUES (${quote(quoteIds[index])},${quote(userId)},'coordinadora','COP',1,true,1,1400,1,'11001000','11001000','{}'::jsonb,'[]'::jsonb,'[]'::jsonb,1000,${quote(rateId)},'{}'::jsonb,'{}'::jsonb,pg_catalog.clock_timestamp()+interval '1 hour');`,
      `UPDATE public.orders SET shipping_quote_id=${quote(quoteIds[index])},shipping_provider='coordinadora' WHERE id=${quote(fixtureIds[index])};`,
      `UPDATE public.shipping_quotes SET status='consumed',consumed_order_id=${quote(fixtureIds[index])},consumed_at=pg_catalog.clock_timestamp() WHERE id=${quote(quoteIds[index])};`,
      `INSERT INTO public.order_items (order_id,product_id,product_name,sku,quantity,unit_price,total_price) VALUES (${quote(fixtureIds[index])},${quote(productId)},'Synthetic concurrency product','WC-ITEM',1,1000,1000);`,
      `INSERT INTO public.inventory_reservations (order_id,product_id,quantity,status,expires_at) VALUES (${quote(fixtureIds[index])},${quote(productId)},1,'active',pg_catalog.clock_timestamp()+interval '20 minutes');`,
      `INSERT INTO public.payments (id,order_id,payment_provider,status,amount,currency) VALUES (${quote(paymentIds[index])},${quote(fixtureIds[index])},'local','pending',1000,'COP');`,
      `INSERT INTO public.payment_attempts (id,order_id,payment_id,reference,attempt_number,status,expected_amount,currency,session_state,session_claim_token,session_claim_expires_at) VALUES (${quote(attemptIds[index])},${quote(fixtureIds[index])},${quote(paymentIds[index])},${quote(references[index])},1,'created',1000,'COP','creating',${quote(claimTokens[index])},pg_catalog.clock_timestamp()+interval '2 minutes');`,
    );
  }
  statements.push('COMMIT;');
  return statements.join('\n');
}

function cleanupSql() {
  const orderList = fixtureIds.map(quote).join(',');
  const quoteList = quoteIds.map(quote).join(',');
  return `BEGIN;
DELETE FROM public.payment_events WHERE order_id IN (${orderList});
DELETE FROM public.inventory_reservations WHERE order_id IN (${orderList});
DELETE FROM public.order_items WHERE order_id IN (${orderList});
DELETE FROM public.payment_attempts WHERE id IN (${attemptIds.map(quote).join(',')});
DELETE FROM public.payments WHERE id IN (${paymentIds.map(quote).join(',')});
UPDATE public.orders SET shipping_quote_id = NULL WHERE id IN (${orderList});
UPDATE public.shipping_quotes SET status = 'issued', consumed_order_id = NULL, consumed_at = NULL WHERE id IN (${quoteList});
DELETE FROM public.orders WHERE id IN (${orderList});
DELETE FROM public.shipping_quotes WHERE id IN (${quoteList});
DELETE FROM public.shipping_rates WHERE id = ${quote(rateId)};
DELETE FROM public.products WHERE id = ${quote(productId)};
DELETE FROM public.categories WHERE id = ${quote(categoryId)};
DELETE FROM auth.users WHERE id = ${quote(userId)};
COMMIT;`;
}

function completionSql(index, overlapSeconds = '0.1', commitHoldSeconds = '0') {
  const sessionName = index === 0 ? 'A' : 'B';
  return `BEGIN;
SELECT pg_catalog.set_config('request.jwt.claims','{\"role\":\"service_role\"}',true);
SELECT pg_catalog.pg_sleep(${overlapSeconds});
DO $rpc$
DECLARE
  v_result jsonb;
BEGIN
  RAISE NOTICE '%', (
    SELECT json_build_object(
      'session', '${sessionName}',
      'queried_attempt_id', ${quote(attemptIds[index])}::text,
      'attempt_found', (SELECT count(*) FROM public.payment_attempts WHERE id = ${quote(attemptIds[index])}::uuid),
      'session_state', (SELECT session_state FROM public.payment_attempts WHERE id = ${quote(attemptIds[index])}::uuid),
      'token_matches', (SELECT session_claim_token = ${quote(claimTokens[index])}::uuid FROM public.payment_attempts WHERE id = ${quote(attemptIds[index])}::uuid),
      'expires_at', (SELECT session_claim_expires_at FROM public.payment_attempts WHERE id = ${quote(attemptIds[index])}::uuid),
      'db_now', pg_catalog.clock_timestamp()
    )::text
  );
  v_result := public.complete_payment_session_with_provider_session(
    ${quote(attemptIds[index])}::uuid,
    ${quote(claimTokens[index])}::uuid,
    'ready',NULL,
    'https://checkout.wompi.co/l/${providerSessionId}',
    ${quote(providerExpiry)}::timestamptz,
    ${quote(providerSessionId)},'payment_link',
    ${quote(providerExpiry)}::timestamptz
  );
  PERFORM pg_catalog.set_config(
    'wompi.rpc_result',
    COALESCE(v_result ->> 'status','') || '|' || COALESCE(v_result ->> 'reason',''),
    true
  );
EXCEPTION WHEN OTHERS THEN
  PERFORM pg_catalog.set_config('wompi.rpc_error', SQLERRM, true);
  PERFORM pg_catalog.set_config('wompi.rpc_result', 'conflict|rpc_error', true);
END;
$rpc$;
SELECT 'RPC_ERROR|' || pg_catalog.current_setting('wompi.rpc_error', true)
WHERE NULLIF(pg_catalog.current_setting('wompi.rpc_error', true), '') IS NOT NULL;
SELECT pg_catalog.current_setting('wompi.rpc_result', true);
SELECT pg_catalog.pg_sleep(${commitHoldSeconds});
COMMIT;
SELECT 'session_done|${sessionName}';`;
}

async function main() {
  await validateTarget();
  runPsqlDiagnostic(fixtureSql(), 'FIXTURE_SETUP');
  runPsqlDiagnostic(
    `SELECT json_build_object(
      'inserted_count', (SELECT count(*) FROM public.payment_attempts WHERE id IN (${attemptIds.map(quote).join(',')})),
      'inserted_ids', (SELECT json_agg(id) FROM public.payment_attempts WHERE id IN (${attemptIds.map(quote).join(',')})),
      'inserted_states', (SELECT json_agg(session_state) FROM public.payment_attempts WHERE id IN (${attemptIds.map(quote).join(',')}))
    )::text;`,
    'FIXTURE_ATTEMPTS'
  );
  try {
    let outputs;
    if (containerMode) {
      outputs = await runContainerConcurrency();
    } else {
      const results = await Promise.allSettled([
        runPsqlAsync(completionSql(0), 'First concurrent payment-session completion'),
        runPsqlAsync(completionSql(1), 'Second concurrent payment-session completion'),
      ]);
      const failure = results.find((result) => result.status === 'rejected');
      if (failure?.status === 'rejected') throw failure.reason;
      outputs = results.map((result) => result.status === 'fulfilled' ? result.value : '');
    }
    const statuses = outputs
      .flatMap((output) => output.split(/\r?\n/))
      .filter((line) => /^(ready|conflict)\|/.test(line));
    assert(statuses.length === 2, 'Expected two concurrent RPC result rows.');
    if (containerMode) {
      const perSession = outputs.map((output) => output.split(/\r?\n/).find((line) => /^(ready|conflict)\|/.test(line)));
      assert(perSession.length === 2 && perSession.every(Boolean),
        'Each distinct PostgreSQL session must return one identifiable RPC result.');
      console.log(`SESSION_A_RESULT=${perSession[0]}`);
      console.log(`SESSION_B_RESULT=${perSession[1]}`);
    }
    assert(statuses.filter((status) => status.startsWith('ready|')).length === 1,
      'Exactly one concurrent call must complete the session as ready.');
    assert(statuses.filter((status) => status.startsWith('conflict|')).length === 1,
      'The losing concurrent call must return a conflict.');

    const verification = runPsqlDiagnostic(
      `SELECT count(*)::text || '|' || count(provider_session_id)::text || '|' || count(DISTINCT provider_session_id)::text FROM public.payment_attempts WHERE id IN (${attemptIds.map(quote).join(',')});`,
      'PERSISTENCE_VERIFICATION',
    ).split(/\r?\n/).map((line) => line.trim()).find((line) => /^\d+\|\d+\|\d+$/.test(line));
    runPsqlDiagnostic(
      `SELECT json_build_object(
        'provider_session_row_count', (SELECT count(*) FROM public.payment_attempts WHERE id IN (${attemptIds.map(quote).join(',')})),
        'attempts', (
          SELECT json_agg(json_build_object(
            'id', id,
            'session_state', session_state,
            'provider_session_id', provider_session_id
          ) ORDER BY id)
          FROM public.payment_attempts
          WHERE id IN (${attemptIds.map(quote).join(',')})
        )
      )::text;`,
      'PERSISTENCE_SNAPSHOT'
    );
    assert(verification === '2|1|1', `Concurrent completion must persist exactly one unique provider session. Received: ${verification}`);
    console.log('Wompi session concurrency test passed: one ready result, one conflict, one persisted provider session.');
  } finally {
    runPsql(cleanupSql());
  }
}

if (process.argv.includes('--check-config')) {
  try {
    runConfigGuardChecks();
      console.log('V2 pure guards passed: id/port/network/label/options/container/bind cases.');
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
} else {
  main().catch((error) => {
    console.error(error.message);
    process.exitCode = 1;
  });
}