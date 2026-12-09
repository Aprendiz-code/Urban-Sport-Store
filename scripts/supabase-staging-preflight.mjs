import { readdir, readFile } from 'node:fs/promises';
import { spawnSync } from 'node:child_process';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const projectRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const stagingWorkdir = resolve(projectRoot, 'supabase-staging');
const stagingSupabaseDirectory = resolve(stagingWorkdir, 'supabase');
const stagingMigrationsDirectory = resolve(stagingSupabaseDirectory, 'migrations');
const productionMigrationsDirectory = resolve(projectRoot, 'supabase', 'migrations');
const expectedMigrations = [
  '20261009000000_staging_catalog_baseline.sql',
  '20261010000000_staging_pending_orders.sql',
  '20261011000000_staging_wompi_sandbox_payments.sql',
  '20261012000000_staging_wompi_payment_sessions.sql',
  '20261013000000_staging_wompi_payment_link_sessions.sql',
  '20261013193319_staging_coordinadora_shipping_quotes.sql',
  '20261013201643_staging_drop_obsolete_shipping_amount_check.sql',
  '20261013215711_staging_wompi_inventory_consumption.sql',
  '20261014000000_staging_wompi_payment_link_events.sql',
  '20261015000100_staging_wompi_inventory_consumption_final.sql',
  '20261015000200_staging_paid_order_inventory_reconciliation.sql',
  '20261015000400_staging_wompi_reference_observability.sql',
  '20261015000500_staging_wompi_reference_correlation.sql',
  '20261018000000_staging_pending_order_requote.sql',
];
const requiredPendingOrderTables = [
  'orders',
  'order_items',
  'inventory_reservations',
  'payments',
];
const allowedServiceRoleLines = new Map([
  ['if coalesce(auth.jwt() ->> __jwt_role_key__, __jwt_empty__) <> __jwt_service_role__ then', 2],
  ['from public, anon, authenticated, service_role;', 1],
  ['to service_role;', 1],
  ['grant execute on function public.create_pending_order(uuid, uuid, jsonb) to service_role;', 1],
  ['grant execute on function public.cancel_pending_order(uuid) to service_role;', 1],
]);
const blockers = [];

function blankSqlText(text) {
  return text.replace(/[^\r\n]/g, ' ');
}

function sanitizeSql(sql, { serviceRoleLiterals = false } = {}) {
  let sanitized = '';
  let index = 0;

  while (index < sql.length) {
    if (sql.startsWith('--', index)) {
      const end = sql.indexOf('\n', index);
      const stop = end < 0 ? sql.length : end;
      sanitized += blankSqlText(sql.slice(index, stop));
      index = stop;
      continue;
    }

    if (sql.startsWith('/*', index)) {
      let depth = 1;
      let end = index + 2;
      while (end < sql.length && depth > 0) {
        if (sql.startsWith('/*', end)) {
          depth += 1;
          end += 2;
        } else if (sql.startsWith('*/', end)) {
          depth -= 1;
          end += 2;
        } else {
          end += 1;
        }
      }
      sanitized += blankSqlText(sql.slice(index, end));
      index = end;
      continue;
    }

    if (sql[index] === "'") {
      let end = index + 1;
      const escapeString = /[eE]$/.test(sql.slice(0, index))
        && (index < 2 || !/[A-Za-z0-9_$]/.test(sql[index - 2]));
      while (end < sql.length) {
        if (escapeString && sql[end] === '\\' && end + 1 < sql.length) {
          end += 2;
        } else if (sql[end] === "'" && sql[end + 1] === "'") {
          end += 2;
        } else if (sql[end] === "'") {
          end += 1;
          break;
        } else {
          end += 1;
        }
      }

      const literal = sql.slice(index, end);
      const serviceRoleMarker = serviceRoleLiterals
        ? new Map([
          ["'role'", '__JWT_ROLE_KEY__'],
          ["''", '__JWT_EMPTY__'],
          ["'service_role'", '__JWT_SERVICE_ROLE__'],
        ]).get(literal)
        : undefined;
      sanitized += serviceRoleMarker ?? blankSqlText(literal);
      index = end;
      continue;
    }

    const dollarDelimiter = sql.slice(index).match(/^\$([A-Za-z_][A-Za-z0-9_]*)?\$/)?.[0];
    if (dollarDelimiter) {
      const contentStart = index + dollarDelimiter.length;
      const contentEnd = sql.indexOf(dollarDelimiter, contentStart);
      if (contentEnd < 0) {
        sanitized += blankSqlText(sql.slice(index));
        break;
      }

      sanitized += blankSqlText(dollarDelimiter)
        + sanitizeSql(sql.slice(contentStart, contentEnd), { serviceRoleLiterals })
        + blankSqlText(dollarDelimiter);
      index = contentEnd + dollarDelimiter.length;
      continue;
    }

    sanitized += sql[index];
    index += 1;
  }

  return sanitized;
}

if (stagingMigrationsDirectory === productionMigrationsDirectory) {
  blockers.push('La ruta de staging no puede ser la ruta activa de Production.');
}

let migrationFiles = [];
try {
  migrationFiles = (await readdir(stagingMigrationsDirectory))
    .filter((fileName) => fileName.toLowerCase().endsWith('.sql'))
    .sort();
} catch {
  blockers.push('Falta el directorio local de migraciones de staging.');
}

if (
  migrationFiles.length !== expectedMigrations.length
  || migrationFiles.some((fileName, index) => fileName !== expectedMigrations[index])
) {
  blockers.push(
    `La ruta local supabase-staging/supabase/migrations debe contener, en orden, únicamente ${expectedMigrations.join(' y ')}.`
  );
}

try {
  const pendingOrdersMigrationSource = await readFile(
    resolve(stagingMigrationsDirectory, expectedMigrations[1]),
    'utf8'
  );
  const pendingOrdersMigration = sanitizeSql(pendingOrdersMigrationSource);
  const migrationForServiceRole = sanitizeSql(pendingOrdersMigrationSource, {
    serviceRoleLiterals: true,
  });

  for (const tableName of requiredPendingOrderTables) {
    if (!new RegExp(`\\bCREATE\\s+TABLE\\s+public\\.${tableName}\\b`, 'i').test(pendingOrdersMigration)) {
      blockers.push(`La migración de pedidos debe crear public.${tableName}.`);
    }
    if (!new RegExp(`\\bALTER\\s+TABLE\\s+public\\.${tableName}\\s+ENABLE\\s+ROW\\s+LEVEL\\s+SECURITY\\s*;`, 'i').test(pendingOrdersMigration)) {
      blockers.push(`La migración de pedidos debe habilitar RLS para public.${tableName}.`);
    }
  }

  for (const functionName of ['create_pending_order', 'cancel_pending_order']) {
    if (!new RegExp(`\\bCREATE\\s+OR\\s+REPLACE\\s+FUNCTION\\s+public\\.${functionName}\\s*\\(`, 'i').test(pendingOrdersMigration)) {
      blockers.push(`La migración de pedidos debe definir public.${functionName}.`);
    }
  }

  const forbiddenReferences = [
    ['WOMPI', /WOMPI/i],
    ['sandbox.wompi', /sandbox\.wompi/i],
    ['webhook', /webhook/i],
    ['payment_events', /payment_events/i],
    ['provider_reference', /provider_reference/i],
  ];
  for (const [label, pattern] of forbiddenReferences) {
    for (const [index, line] of pendingOrdersMigration.split(/\r?\n/).entries()) {
      if (pattern.test(line)) {
        blockers.push(`Referencia prohibida ${label} en la línea ${index + 1}.`);
      }
    }
  }

  const observedServiceRoleLines = new Map();
  for (const [index, line] of migrationForServiceRole.split(/\r?\n/).entries()) {
    if (!/service_role|__jwt_service_role__/i.test(line)) continue;
    const normalizedLine = line
      .replace(/^[ \t]+|[ \t]+$/g, '')
      .replace(/[ \t]+/g, ' ')
      .toLowerCase();
    const observedCount = observedServiceRoleLines.get(normalizedLine) ?? 0;
    observedServiceRoleLines.set(normalizedLine, observedCount + 1);
    if (!allowedServiceRoleLines.has(normalizedLine)
      || observedCount >= (allowedServiceRoleLines.get(normalizedLine) ?? 0)) {
      blockers.push(`Uso de service_role no autorizado en la línea ${index + 1}.`);
    }
  }
  for (const [allowedLine, expectedCount] of allowedServiceRoleLines) {
    if ((observedServiceRoleLines.get(allowedLine) ?? 0) !== expectedCount) {
      blockers.push('Falta o cambió una línea requerida de la lista cerrada de service_role.');
    }
  }
} catch {
  blockers.push('Falta la migración local de pedidos pendientes o no se pudo leer.');
}

function getTomlSection(config, sectionName) {
  const headers = [...config.matchAll(/^\s*\[([^\]]+)\]\s*$/gm)];
  const index = headers.findIndex((header) => header[1] === sectionName);
  if (index < 0) return null;

  const header = headers[index];
  const start = header.index + header[0].length;
  const end = headers[index + 1]?.index ?? config.length;
  return config.slice(start, end);
}

function hasTomlValue(section, key, value) {
  return Boolean(section && new RegExp(`^\\s*${key}\\s*=\\s*${value}\\s*(?:#.*)?$`, 'm').test(section));
}

function getLocalHostAndPort(value) {
  if (typeof value !== 'string') return null;
  try {
    const url = new URL(value);
    if (!['localhost', '127.0.0.1', '::1'].includes(url.hostname)) return null;
    return { host: url.hostname, port: Number(url.port) };
  } catch {
    return null;
  }
}

try {
  const config = await readFile(resolve(stagingSupabaseDirectory, 'config.toml'), 'utf8');
  const firstSectionIndex = config.search(/^\s*\[/m);
  const topLevel = firstSectionIndex < 0 ? config : config.slice(0, firstSectionIndex);
  if (!hasTomlValue(topLevel, 'project_id', '"urban_sport_store_staging_local"')) {
    blockers.push('supabase-staging/supabase/config.toml debe declarar el identificador local dedicado de staging.');
  }

  const migrations = getTomlSection(config, 'db.migrations');
  if (!hasTomlValue(migrations, 'enabled', 'true') || !hasTomlValue(migrations, 'schema_paths', '\\[\\]')) {
    blockers.push('La configuración debe usar las migraciones estándar del workdir staging.');
  }

  const seedConfig = getTomlSection(config, 'db.seed');
  if (!hasTomlValue(seedConfig, 'enabled', 'false')) {
    blockers.push('La configuración staging debe mantener el seed desactivado.');
  }

  const portSections = [
    ['api', 'port', 55602],
    ['db', 'port', 55600],
    ['db', 'shadow_port', 55320],
    ['studio', 'port', 55603],
    ['local_smtp', 'port', 55604],
    ['local_smtp', 'smtp_port', 55605],
    ['local_smtp', 'pop3_port', 55606],
    ['analytics', 'port', 55601],
  ];
  const ports = portSections.map(([sectionName, key, expected]) => {
    const section = getTomlSection(config, sectionName);
    if (!hasTomlValue(section, key, String(expected))) {
      blockers.push(`La configuración staging debe declarar ${sectionName}.${key} = ${expected}.`);
    }
    return expected;
  });
  if (new Set(ports).size !== ports.length) {
    blockers.push('Los puertos de servicios staging deben ser distintos entre sí.');
  }

  const cli = process.platform === 'win32' ? 'supabase.exe' : 'supabase';
  const status = spawnSync(cli, [
    'status', '--workdir', stagingWorkdir, '--output', 'json',
  ], {
    cwd: projectRoot,
    encoding: 'utf8',
    windowsHide: true,
    timeout: 20000,
  });

  if (status.error || status.status !== 0) {
    blockers.push('El stack local de supabase-staging debe estar iniciado para validar el destino local.');
  } else {
    let statusData;
    try {
      statusData = JSON.parse(status.stdout);
    } catch {
      blockers.push('La CLI no devolvió estado JSON verificable del stack local.');
    }

    if (statusData) {
      const api = getLocalHostAndPort(statusData.API_URL ?? statusData.api_url);
      const database = getLocalHostAndPort(statusData.DB_URL ?? statusData.db_url);
      if (!api || !database) {
        blockers.push('La API y DB deben apuntar a loopback local; el preflight no valida enlaces cloud.');
      } else if (api.port !== 55602 || database.port !== 55600) {
        blockers.push('La API y DB no usan los puertos exclusivos de supabase-staging local.');
      }
    }
  }
} catch {
  blockers.push('Falta supabase-staging/supabase/config.toml.');
}

if (blockers.length > 0) {
  console.error('Supabase staging preflight: verificaciones estáticas locales bloqueadas.');
  for (const blocker of blockers) console.error(`- ${blocker}`);
  process.exitCode = 1;
} else {
  console.log('Supabase staging preflight: verificaciones estáticas locales superadas.');
}