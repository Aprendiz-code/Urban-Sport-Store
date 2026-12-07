import { spawn, spawnSync } from 'node:child_process';
import { createInterface } from 'node:readline';
import { createConnection } from 'node:net';
import { lookup } from 'node:dns/promises';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { basename, resolve } from 'node:path';

const EXPECTED_PROJECT_ID = 'urban_sport_store_staging_local';
const LOCAL_DB_PORT = 55600;
const DB_CONTAINER = `supabase_db_${EXPECTED_PROJECT_ID}`;
const RPC_TIMEOUT_MS = 15_000;
const STATEMENT_TIMEOUT_MS = 12_000;
const LOCK_TIMEOUT_MS = 8_000;
const IDLE_TRANSACTION_TIMEOUT_MS = 25_000;
const CONNECTION_TIMEOUT_MS = 5_000;
const LOCK_OBSERVE_TIMEOUT_MS = 5_000;
const SCENARIO_TIMEOUT_MS = 45_000;
const FIXTURE_STOCK = 10;
const INITIAL_SUBTOTAL = 1_000;
const INITIAL_SHIPPING = 1;
const INITIAL_TOTAL = INITIAL_SUBTOTAL + INITIAL_SHIPPING;
const REPRICED_SHIPPING = 9_010;
const REPRICED_TOTAL = INITIAL_SUBTOTAL + REPRICED_SHIPPING;
const ORDER_EXPIRY_MS = 24 * 60 * 60 * 1_000;
const RESERVATION_EXPIRY_MS = 20 * 60 * 1_000;
const AUTHORIZED_CLEANUP_ORDER_ID = 'f35098cd-02cc-464f-95ca-16cb0d9fdd18';

class StartBarrier {
  constructor(parties) {
    this.parties = parties;
    this.arrivals = 0;
    this.promise = new Promise((resolvePromise) => {
      this.resolve = resolvePromise;
    });
  }

  async arrive() {
    this.arrivals += 1;
    if (this.arrivals === this.parties) this.resolve();
    return this.promise;
  }

  open() {
    this.arrivals = this.parties;
    this.resolve();
  }
}

class ConfirmationBarrier {
  constructor() {
    this.isOpen = false;
    this.promise = new Promise((resolvePromise) => {
      this.resolve = resolvePromise;
    });
  }

  wait() {
    return this.isOpen ? Promise.resolve() : this.promise;
  }

  open() {
    if (this.isOpen) return;
    this.isOpen = true;
    this.resolve();
  }
}

function assert(condition, message) {
  if (!condition) throw new Error(message);
}

function sqlLiteral(value) {
  return `'${String(value).replaceAll("'", "''")}'`;
}

function sqlUuid(value) {
  return value ? `${sqlLiteral(value)}::uuid` : 'NULL::uuid';
}

function sqlUuidList(values) {
  const ids = values.filter(Boolean);
  return ids.length ? ids.map(sqlUuid).join(', ') : 'NULL::uuid';
}

function sqlJson(value) {
  return `${sqlLiteral(JSON.stringify(value))}::jsonb`;
}

function delay(milliseconds) {
  return new Promise((resolvePromise) => setTimeout(resolvePromise, milliseconds));
}

function withTimeout(promise, milliseconds, label) {
  let timer;
  return Promise.race([
    promise,
    new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error(`${label} timed out after ${milliseconds}ms.`)), milliseconds);
      timer.unref?.();
    }),
  ]).finally(() => clearTimeout(timer));
}

function runLocalCommand(command, args) {
  const result = spawnSync(command, args, {
    cwd: process.cwd(),
    encoding: 'utf8',
    timeout: CONNECTION_TIMEOUT_MS,
    windowsHide: true,
  });
  if (result.error || result.status !== 0) {
    throw new Error(`${command} local preflight failed; no database operation was started.`);
  }
  return result.stdout;
}

function parseStatusVariable(text, name) {
  const match = text.match(new RegExp(`^${name}=(.*)$`, 'm'));
  return match?.[1]?.trim().replace(/^['"]|['"]$/g, '') ?? null;
}

function isLoopback(host) {
  return host === '127.0.0.1'
    || host === 'localhost'
    || host === '::1'
    || host === '[::1]';
}

function isWildcard(host) {
  return host === '0.0.0.0' || host === '::';
}

async function assertLoopbackTcp(host, port) {
  await new Promise((resolvePromise, rejectPromise) => {
    const socket = createConnection({ host, port });
    const timer = setTimeout(() => {
      socket.destroy();
      rejectPromise(new Error(`Local database endpoint ${host}:${port} did not respond.`));
    }, CONNECTION_TIMEOUT_MS);
    timer.unref?.();
    socket.once('connect', () => {
      clearTimeout(timer);
      socket.destroy();
      resolvePromise();
    });
    socket.once('error', (error) => {
      clearTimeout(timer);
      rejectPromise(new Error(`Local database endpoint ${host}:${port} is unavailable (${error.code ?? 'connection error'}).`));
    });
  });
}

async function validateLocalTarget() {
  assert(basename(process.cwd()) === 'supabase-staging', 'Run this harness from the supabase-staging directory.');
  const config = readFileSync(resolve(process.cwd(), 'supabase/config.toml'), 'utf8');
  const projectId = config.match(/^project_id\s*=\s*"([^"]+)"/m)?.[1];
  assert(projectId === EXPECTED_PROJECT_ID, 'The local Supabase project id does not match the disposable staging project.');

  let inDbSection = false;
  let configuredPort = null;
  for (const line of config.split(/\r?\n/)) {
    if (/^\s*\[db\]\s*$/.test(line)) {
      inDbSection = true;
      continue;
    }
    if (/^\s*\[/.test(line)) inDbSection = false;
    if (!inDbSection) continue;
    const port = line.match(/^\s*port\s*=\s*(\d+)/)?.[1];
    if (port) configuredPort = Number(port);
  }
  assert(configuredPort === LOCAL_DB_PORT, `The local database must use port ${LOCAL_DB_PORT}.`);

  const status = runLocalCommand('supabase', ['status', '--workdir', '.', '--output', 'env']);
  const dbUrlText = parseStatusVariable(status, 'DB_URL');
  assert(dbUrlText, 'Supabase local status did not provide DB_URL.');
  const dbUrl = new URL(dbUrlText);
  assert(dbUrl.protocol === 'postgresql:' || dbUrl.protocol === 'postgres:', 'Refusing a non-PostgreSQL database URL.');
  assert(isLoopback(dbUrl.hostname), 'Refusing a database URL whose host is not loopback.');
  assert(Number(dbUrl.port) === LOCAL_DB_PORT, `Refusing a database URL outside local port ${LOCAL_DB_PORT}.`);
  assert(dbUrl.pathname === '/postgres', 'Refusing an unexpected local database name.');
  assert(decodeURIComponent(dbUrl.username) === 'postgres', 'Refusing an unexpected local database user.');
  await assertLoopbackTcp(dbUrl.hostname, LOCAL_DB_PORT);

  const statusLine = runLocalCommand('docker', [
    'inspect',
    '--format',
    '{{.State.Running}}|{{json .NetworkSettings.Ports}}',
    DB_CONTAINER,
  ]).trim();
  const separator = statusLine.indexOf('|');
  assert(separator > 0 && statusLine.slice(0, separator) === 'true', 'The expected disposable local database container is not running.');
  const bindings = JSON.parse(statusLine.slice(separator + 1))['5432/tcp'] ?? [];
  const wildcardPortPublished = bindings.some(
    (binding) => Number(binding.HostPort) === LOCAL_DB_PORT && isWildcard(binding.HostIp),
  );
  let dbUrlResolvesOnlyToIpv4Loopback = false;
  if (wildcardPortPublished) {
    const addresses = await lookup(dbUrl.hostname, { all: true, verbatim: true });
    dbUrlResolvesOnlyToIpv4Loopback = addresses.length > 0
      && addresses.every((entry) => entry.address === '127.0.0.1' && entry.family === 4);
  }
  assert(
    bindings.some((binding) => Number(binding.HostPort) === LOCAL_DB_PORT && (
      isLoopback(binding.HostIp)
      || (isWildcard(binding.HostIp) && dbUrlResolvesOnlyToIpv4Loopback)
    )),
    `The local database container must bind to loopback port ${LOCAL_DB_PORT}, or use a wildcard binding only when DB_URL resolves exclusively to 127.0.0.1.`,
  );

  return { database: 'postgres', username: 'postgres' };
}

class PsqlSession {
  constructor(name, database) {
    this.name = name;
    this.applicationName = `concurrency-harness-${name}`;
    this.database = database;
    this.child = null;
    this.lines = null;
    this.pending = null;
    this.sequence = 0;
    this.stderr = '';
    this.inTransaction = false;
    this.closed = true;
  }

  get isAlive() {
    return Boolean(this.child && !this.closed && this.child.exitCode === null);
  }

  async start() {
    const args = [
      'exec', '-i',
      '-e', `PGAPPNAME=${this.applicationName}`,
      '-e', `PGOPTIONS=-c statement_timeout=${STATEMENT_TIMEOUT_MS} -c lock_timeout=${LOCK_TIMEOUT_MS} -c idle_in_transaction_session_timeout=${IDLE_TRANSACTION_TIMEOUT_MS}`,
      DB_CONTAINER, 'psql', '-X', '-q', '-A', '-t', '-v', 'ON_ERROR_STOP=1',
      '-U', this.database.username, '-d', this.database.database,
    ];
    this.child = spawn('docker', args, { cwd: process.cwd(), windowsHide: true });
    this.closed = false;
    this.inTransaction = false;
    this.stderr = '';
    this.lines = createInterface({ input: this.child.stdout });
    this.lines.on('line', (line) => {
      if (!this.pending) return;
      if (line.trim() === this.pending.marker) {
        const request = this.pending;
        this.pending = null;
        clearTimeout(request.timer);
        request.resolve(request.output.join('\n').trim());
      } else {
        this.pending.output.push(line);
      }
    });
    this.child.stderr.on('data', (chunk) => {
      this.stderr = `${this.stderr}${chunk.toString()}`.slice(-4_000);
    });
    this.child.once('error', (error) => {
      this.rejectPending(new Error(`${this.name} local psql process failed: ${error.message}`));
    });
    this.child.once('close', (code) => {
      this.closed = true;
      this.rejectPending(new Error(
        `${this.name} psql connection closed (${code ?? 'unknown exit code'}).${this.stderr ? ` ${this.stderr.trim()}` : ''}`,
      ));
    });

    const identity = await this.query(
      `SELECT json_build_object('database', current_database(), 'user', current_user)::text;`,
      `${this.name} local database handshake`,
    );
    const row = JSON.parse(identity);
    assert(row.database === 'postgres' && row.user === this.database.username, `${this.name} connected to an unexpected database identity.`);
    await this.query(
      `SELECT pg_catalog.set_config('request.jwt.claims', ${sqlLiteral('{"role":"service_role"}')}, false);`,
      `${this.name} set synthetic service role`,
    );
    return this;
  }

  rejectPending(error) {
    if (!this.pending) return;
    const request = this.pending;
    this.pending = null;
    clearTimeout(request.timer);
    request.reject(error);
  }

  query(sql, label = `${this.name} SQL`) {
    assert(this.isAlive, `${this.name} local database session is not alive.`);
    assert(!this.pending, `${this.name} already has an in-flight statement.`);
    const marker = `__LOCAL_HARNESS_${this.name}_${++this.sequence}_${randomUUID().replaceAll('-', '')}__`;
    return new Promise((resolvePromise, rejectPromise) => {
      const timer = setTimeout(() => {
        const error = new Error(`${label} exceeded ${RPC_TIMEOUT_MS}ms; possible lock timeout or hung session.`);
        this.rejectPending(error);
        this.child?.kill();
      }, RPC_TIMEOUT_MS);
      timer.unref?.();
      this.pending = { marker, output: [], resolve: resolvePromise, reject: rejectPromise, timer };
      this.child.stdin.write(`${sql.trim()}\n\\echo ${marker}\n`);
    });
  }

  async begin() {
    await this.query('BEGIN;', `${this.name} BEGIN`);
    this.inTransaction = true;
  }

  async commit() {
    if (!this.inTransaction) return;
    await this.query('COMMIT;', `${this.name} COMMIT`);
    this.inTransaction = false;
  }

  async rollback() {
    if (!this.inTransaction || !this.isAlive) return;
    await this.query('ROLLBACK;', `${this.name} ROLLBACK`);
    this.inTransaction = false;
  }

  async transaction(work) {
    await this.begin();
    try {
      const value = await work();
      await this.commit();
      return value;
    } catch (error) {
      if (this.isAlive) await this.rollback();
      throw error;
    }
  }

  async ensureAlive() {
    if (this.isAlive) return;
    const previousChild = this.child;
    if (previousChild && previousChild.exitCode === null && !this.closed) {
      previousChild.kill();
      await withTimeout(new Promise((resolvePromise) => previousChild.once('close', resolvePromise)), CONNECTION_TIMEOUT_MS, `${this.name} process shutdown`);
    }
    await this.start();
  }

  async close() {
    if (!this.child || this.closed) return;
    try {
      if (this.inTransaction && this.isAlive) await this.rollback();
      if (!this.isAlive) return;
      const child = this.child;
      child.stdin.write('\\q\n');
      child.stdin.end();
      await withTimeout(new Promise((resolvePromise) => child.once('close', resolvePromise)), CONNECTION_TIMEOUT_MS, `${this.name} shutdown`);
    } catch (error) {
      this.child?.kill();
      throw error;
    }
  }
}

function parseJson(output, label) {
  try {
    return JSON.parse(output.split(/\r?\n/).filter(Boolean).at(-1));
  } catch {
    throw new Error(`${label} returned an invalid JSON result.`);
  }
}

function recordRpc(context, session, rpc, result) {
  context.rpcs[session.name].push({ rpc, result });
  return result;
}

async function callReprice(context, session, quoteId) {
  const fixture = context.fixture;
  const args = [
    `${sqlLiteral(fixture.orderId)}::uuid`,
    `${sqlLiteral(fixture.userId)}::uuid`,
    `${sqlLiteral(quoteId)}::uuid`,
    sqlLiteral('11001000'),
    sqlJson(fixture.address),
    sqlJson(fixture.items),
    `${REPRICED_TOTAL}::numeric`,
    `${sqlLiteral(fixture.expectedUpdatedAt)}::timestamptz`,
  ].join(', ');
  const output = await session.query(
    `SELECT public.confirm_pending_order_requote(${args})::text;`,
    `${session.name} confirm_pending_order_requote`,
  );
  return recordRpc(context, session, 'confirm_pending_order_requote', parseJson(output, 'confirm_pending_order_requote'));
}

async function callClaim(context, session) {
  const fixture = context.fixture;
  const claimToken = randomUUID();
  const output = await session.query(
    `SELECT public.claim_payment_session(${sqlLiteral(fixture.orderId)}::uuid, ${sqlLiteral(fixture.userId)}::uuid, ${sqlLiteral(claimToken)}::uuid)::text;`,
    `${session.name} claim_payment_session`,
  );
  const result = parseJson(output, 'claim_payment_session');
  if (result.status === 'claimed') result.claim_token = result.claim_token ?? claimToken;
  return recordRpc(context, session, 'claim_payment_session', result);
}

async function callComplete(context, session, attemptId, claimToken, paymentSession) {
  const expiresAt = paymentSession?.expiresAt ?? new Date(Date.now() + 10 * 60_000).toISOString();
  const transactionId = paymentSession?.transactionId ?? `local-${randomUUID()}`;
  const checkoutUrl = paymentSession?.checkoutUrl ?? `https://local.invalid/session/${randomUUID()}`;
  const args = [
    `${sqlLiteral(attemptId)}::uuid`,
    `${sqlLiteral(claimToken)}::uuid`,
    sqlLiteral('ready'),
    sqlLiteral(transactionId),
    sqlLiteral(checkoutUrl),
    `${sqlLiteral(expiresAt)}::timestamptz`,
  ].join(', ');
  const output = await session.query(
    `SELECT public.complete_payment_session(${args})::text;`,
    `${session.name} complete_payment_session`,
  );
  return recordRpc(context, session, 'complete_payment_session', parseJson(output, 'complete_payment_session'));
}

async function invokeLocalCreatePaymentSessionMock(context, session, claim) {
  assert(claim?.status === 'claimed', 'The local createPaymentSession mock requires a successful claim.');
  context.mockInvocations.push({ session: session.name, attemptId: claim.attempt_id });
  const amountRow = parseJson(await session.query(`
    SELECT json_build_object(
      'order_total', order_row.total,
      'payment_amount', payment.amount,
      'expected_amount', attempt.expected_amount
    )::text
    FROM public.orders AS order_row
    JOIN public.payments AS payment ON payment.order_id = order_row.id
    JOIN public.payment_attempts AS attempt ON attempt.order_id = order_row.id
    WHERE order_row.id = ${sqlLiteral(context.fixture.orderId)}::uuid
      AND attempt.id = ${sqlLiteral(claim.attempt_id)}::uuid;
  `, 'verify coherent amounts before local session mock'), 'amount check');
  const coherent = Number(amountRow.order_total) === Number(amountRow.payment_amount)
    && Number(amountRow.payment_amount) === Number(amountRow.expected_amount)
    && Number(amountRow.expected_amount) === Number(claim.expected_amount);
  context.amountChecks.push({
    order_total: Number(amountRow.order_total),
    payment_amount: Number(amountRow.payment_amount),
    expected_amount: Number(amountRow.expected_amount),
    coherent,
  });
  assert(coherent, 'orders.total, payments.amount, and expected_amount differ before session creation.');

  return {
    transactionId: `local-${randomUUID()}`,
    checkoutUrl: `https://local.invalid/session/${randomUUID()}`,
    expiresAt: new Date(Date.now() + 10 * 60_000).toISOString(),
  };
}

async function readSnapshot(session, fixture) {
  const quoteIds = [fixture.oldQuoteId, ...fixture.newQuoteIds].map((id) => `${sqlLiteral(id)}::uuid`).join(', ');
  const output = await session.query(`
    SELECT json_build_object(
      'order', (
        SELECT to_jsonb(order_row) FROM public.orders AS order_row
        WHERE order_row.id = ${sqlLiteral(fixture.orderId)}::uuid
      ),
      'payment', (
        SELECT to_jsonb(payment) FROM public.payments AS payment
        WHERE payment.order_id = ${sqlLiteral(fixture.orderId)}::uuid
      ),
      'attempts', COALESCE((
        SELECT json_agg(to_jsonb(attempt) ORDER BY attempt.attempt_number, attempt.id)
        FROM public.payment_attempts AS attempt
        WHERE attempt.order_id = ${sqlLiteral(fixture.orderId)}::uuid
      ), '[]'::json),
      'quotes', COALESCE((
        SELECT json_agg(to_jsonb(quote) ORDER BY quote.id)
        FROM public.shipping_quotes AS quote WHERE quote.id IN (${quoteIds})
      ), '[]'::json),
      'reservations', COALESCE((
        SELECT json_agg(to_jsonb(reservation) ORDER BY reservation.product_id, reservation.id)
        FROM public.inventory_reservations AS reservation
        WHERE reservation.order_id = ${sqlLiteral(fixture.orderId)}::uuid
      ), '[]'::json),
      'order_items', COALESCE((
        SELECT json_agg(to_jsonb(item) ORDER BY item.product_id, item.id)
        FROM public.order_items AS item WHERE item.order_id = ${sqlLiteral(fixture.orderId)}::uuid
      ), '[]'::json),
      'product', (
        SELECT to_jsonb(product) FROM public.products AS product
        WHERE product.id = ${sqlLiteral(fixture.productId)}::uuid
      ),
      'rate', (
        SELECT to_jsonb(rate) FROM public.shipping_rates AS rate
        WHERE rate.id = ${sqlLiteral(fixture.rateId)}::uuid
      ),
      'payment_events', COALESCE((
        SELECT json_agg(to_jsonb(event) ORDER BY event.id)
        FROM public.payment_events AS event WHERE event.order_id = ${sqlLiteral(fixture.orderId)}::uuid
      ), '[]'::json),
      'audit_logs', COALESCE((
        SELECT json_agg(to_jsonb(log) ORDER BY log.id)
        FROM public.audit_logs AS log
        WHERE log.entity = 'orders' AND (
          log.entity_id = ${sqlLiteral(fixture.orderId)}
          OR log.entity_id_uuid = ${sqlLiteral(fixture.orderId)}::uuid
        )
      ), '[]'::json),
      'stock', (SELECT stock FROM public.products WHERE id = ${sqlLiteral(fixture.productId)}::uuid),
      'active_intent_count', (
        SELECT count(*) FROM public.payment_attempts
        WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid AND status IN ('created', 'pending')
      ),
      'claimed_session_count', (
        SELECT count(*) FROM public.payment_attempts
        WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid
          AND session_state IN ('creating', 'ready', 'outcome_unknown')
      ),
      'reservation_count', (
        SELECT count(*) FROM public.inventory_reservations
        WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid
          AND product_id = ${sqlLiteral(fixture.productId)}::uuid
      ),
      'new_quotes_consumed', (
        SELECT count(*) FROM public.shipping_quotes
        WHERE id IN (${fixture.newQuoteIds.map((id) => `${sqlLiteral(id)}::uuid`).join(', ')})
          AND status = 'consumed' AND consumed_order_id = ${sqlLiteral(fixture.orderId)}::uuid
      ),
      'audit_count', (
        SELECT count(*) FROM public.audit_logs
        WHERE entity = 'orders' AND (entity_id = ${sqlLiteral(fixture.orderId)} OR entity_id_uuid = ${sqlLiteral(fixture.orderId)}::uuid)
      )
    )::text;
  `, 'read scenario snapshot');
  return parseJson(output, 'scenario snapshot');
}

function snapshotsEqual(left, right) {
  return JSON.stringify(left) === JSON.stringify(right);
}

function assertConflictPreserved(before, after, label) {
  assert(snapshotsEqual(before, after), `${label} changed state despite returning a conflict.`);
}

function assertCommonInvariants(snapshot) {
  assert(snapshot.active_intent_count <= 1, 'More than one active payment intent exists for the order.');
  assert(snapshot.claimed_session_count <= 1, 'More than one claimed payment session exists for the order.');
  assert(snapshot.reservation_count === 1, 'Inventory reservations are duplicated for (order_id, product_id).');
  assert(snapshot.new_quotes_consumed <= 1, 'More than one new quote was consumed for the order.');
  assert(Number(snapshot.stock) === FIXTURE_STOCK, 'Stock changed; a partial inventory decrement may have occurred.');
}

function assertRepriceSuccess(snapshot, fixture) {
  assert(Number(snapshot.order.total) === REPRICED_TOTAL, 'Successful reprice did not update orders.total.');
  assert(Number(snapshot.payment.amount) === REPRICED_TOTAL, 'Successful reprice did not update payments.amount.');
  assert(snapshot.order.expires_at === fixture.initialExpiresAt, 'Successful reprice changed the order expires_at.');
  assert(snapshot.new_quotes_consumed === 1, 'Successful reprice did not leave exactly one new quote consumed and linked.');
  assert(snapshot.reservations.length === 1 && snapshot.reservations[0].status === 'active', 'Successful reprice did not leave one active reservation.');
  const reservationRemainingMs = Date.parse(snapshot.reservations[0].expires_at) - Date.now();
  assert(
    reservationRemainingMs >= RESERVATION_EXPIRY_MS - 60_000
      && reservationRemainingMs <= RESERVATION_EXPIRY_MS + 60_000,
    'Successful reprice did not renew the active reservation for 20 minutes.',
  );
  const orderRemainingMs = Date.parse(snapshot.order.expires_at) - Date.now();
  assert(
    orderRemainingMs >= ORDER_EXPIRY_MS - 60_000
      && orderRemainingMs <= ORDER_EXPIRY_MS + 60_000,
    'The preserved order expiry is not approximately 24 hours after fixture creation.',
  );
}

function assertAmountChecks(context) {
  assert(context.mockInvocations.length === context.amountChecks.length, 'The local session mock amount checks are incomplete.');
  for (const check of context.amountChecks) {
    assert(check.coherent, 'A local payment session was created with incoherent amounts.');
  }
}

function createFixture() {
  const fixture = {
    userId: randomUUID(),
    categoryId: randomUUID(),
    productId: randomUUID(),
    orderId: randomUUID(),
    rateId: randomUUID(),
    oldQuoteId: randomUUID(),
    newQuoteIds: [randomUUID(), randomUUID()],
    paymentId: randomUUID(),
    attemptId: randomUUID(),
    initialClaimToken: randomUUID(),
    idempotencyKey: randomUUID(),
    address: {
      recipientName: 'Synthetic Recipient',
      addressLine1: 'Synthetic Street 1',
      city: 'Bogota',
      state: 'Cundinamarca',
      postalCode: '110111',
      country: 'CO',
      phone: '+570000000000',
    },
    items: [],
    expectedUpdatedAt: null,
    initialExpiresAt: null,
    fixtureMayExist: false,
    fixtureCreated: false,
    cleaned: false,
  };
  fixture.items = [{ productId: fixture.productId, quantity: 1 }];
  return fixture;
}

function dateOnly(date) {
  return date.toISOString().slice(0, 10);
}

function makeRateSnapshot(todayText) {
  const today = new Date(`${todayText}T00:00:00.000Z`);
  return {
    originCode: '11001000',
    originCity: 'Bogota',
    originDepartment: 'Cundinamarca',
    destinationCode: '11001000',
    destinationCity: 'Bogota',
    destinationDepartment: 'Cundinamarca',
    routeCategory: 'Local',
    minBillableWeightGrams: 1_000,
    maxBillableWeightGrams: 2_000,
    baseRateCop: 9_000,
    handlingType: 'percentage',
    handlingValue: 1,
    handlingBasis: 'declared_value',
    handlingRounding: 'exact',
    estimatedDeliveryBusinessDays: 1,
    validFrom: dateOnly(new Date(today.getTime() - 86_400_000)),
    validUntil: dateOnly(new Date(today.getTime() + 30 * 86_400_000)),
  };
}

function makeQuoteInsertSql(fixture, quoteId, amount, rateSnapshot, productsSnapshot) {
  const quoteSnapshot = {
    id: quoteId,
    provider: 'local-synthetic',
    currency: 'COP',
    amountCop: amount,
    coverage: { covered: true, originCode: '11001000', destinationCode: '11001000' },
    estimatedDeliveryBusinessDays: 1,
    billableWeightGrams: 1_600,
    packageCount: 1,
    subtotalCop: INITIAL_SUBTOTAL,
    rateId: fixture.rateId,
    rate: rateSnapshot,
    address: fixture.address,
    items: fixture.items,
    products: productsSnapshot,
  };
  return `
    INSERT INTO public.shipping_quotes (
      id, user_id, carrier, currency, amount_cop, covered,
      estimated_delivery_business_days, billable_weight_grams, package_count,
      origin_code, destination_code, address_snapshot, items_snapshot,
      products_snapshot, subtotal_cop, rate_id, rate_snapshot, quote_snapshot,
      expires_at, status
    ) VALUES (
      ${sqlLiteral(quoteId)}::uuid, ${sqlLiteral(fixture.userId)}::uuid,
      'coordinadora', 'COP', ${amount}, true, 1, 1600, 1,
      '11001000', '11001000', ${sqlJson(fixture.address)}, ${sqlJson(fixture.items)},
      ${sqlJson(productsSnapshot)}, ${INITIAL_SUBTOTAL}, ${sqlLiteral(fixture.rateId)}::uuid,
      ${sqlJson(rateSnapshot)}, ${sqlJson(quoteSnapshot)},
      pg_catalog.clock_timestamp() + interval '45 minutes', 'issued'
    );
  `;
}

async function createFixtureInDatabase(session, fixture, options) {
  const dateRow = parseJson(await session.query(`
    SELECT json_build_object(
      'today', (pg_catalog.clock_timestamp() AT TIME ZONE 'America/Bogota')::date
    )::text;
  `, 'read local pricing date'), 'pricing date');
  const rateSnapshot = makeRateSnapshot(dateRow.today);
  const productsSnapshot = [{
    productId: fixture.productId,
    sku: `LOCAL-${fixture.productId}`,
    quantity: 1,
    realWeightGrams: 1_000,
    lengthCm: 20,
    widthCm: 20,
    heightCm: 10,
    declaredValueCop: INITIAL_SUBTOTAL,
    unitsPerGuide: 1,
  }];
  const reservationExpiry = options.reservationExpired
    ? `pg_catalog.clock_timestamp() - interval '1 minute'`
    : `pg_catalog.clock_timestamp() + interval '20 minutes'`;
  const attemptStatus = options.attemptCreating ? 'created' : 'error';
  const sessionState = options.attemptCreating ? 'creating' : 'failed';
  const sessionToken = options.attemptCreating ? `${sqlLiteral(fixture.initialClaimToken)}::uuid` : 'NULL';
  const claimExpiresAt = options.attemptCreating ? `pg_catalog.clock_timestamp() + interval '2 minutes'` : 'NULL';
  const sessionError = options.attemptCreating ? 'NULL' : sqlLiteral('provider_rejected');
  const oldQuote = makeQuoteInsertSql(fixture, fixture.oldQuoteId, INITIAL_SHIPPING, rateSnapshot, productsSnapshot);
  const newQuotes = fixture.newQuoteIds.map((id) => makeQuoteInsertSql(
    fixture, id, REPRICED_SHIPPING, rateSnapshot, productsSnapshot,
  )).join('\n');

  fixture.fixtureMayExist = true;
  await session.transaction(async () => {
    await session.query(`
      INSERT INTO auth.users (
        id, aud, role, email, encrypted_password, email_confirmed_at,
        raw_app_meta_data, raw_user_meta_data, created_at, updated_at
      ) VALUES (
        ${sqlLiteral(fixture.userId)}::uuid, 'authenticated', 'authenticated',
        ${sqlLiteral(`local-harness-${fixture.userId}@example.invalid`)}, '',
        pg_catalog.clock_timestamp(),
        '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
        pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
      );
      INSERT INTO public.categories (id, name, slug, is_active, sort_order)
      VALUES (
        ${sqlLiteral(fixture.categoryId)}::uuid, 'Synthetic local harness category',
        ${sqlLiteral(`local-harness-${fixture.categoryId}`)}, true, 0
      );
      INSERT INTO public.products (
        id, category_id, slug, name, brand, price, sku, stock, is_active,
        shipping_weight_grams, shipping_length_cm, shipping_width_cm,
        shipping_height_cm, shipping_declared_value_cop, shipping_units_per_guide
      ) VALUES (
        ${sqlLiteral(fixture.productId)}::uuid, ${sqlLiteral(fixture.categoryId)}::uuid,
        ${sqlLiteral(`local-harness-${fixture.productId}`)}, 'Synthetic local harness product', 'Local harness',
        ${INITIAL_SUBTOTAL}, ${sqlLiteral(`LOCAL-${fixture.productId}`)}, ${FIXTURE_STOCK}, true,
        1000, 20, 20, 10, ${INITIAL_SUBTOTAL}, 1
      );
      INSERT INTO public.shipping_rates (
        id, carrier, origin_code, origin_city, origin_department,
        destination_code, destination_city, destination_department, route_category,
        min_billable_weight_grams, max_billable_weight_grams, base_rate_cop,
        handling_type, handling_value, handling_basis, handling_rounding,
        tax_status, estimated_delivery_business_days, valid_from, valid_until,
        is_active
      ) VALUES (
        ${sqlLiteral(fixture.rateId)}::uuid, 'coordinadora', '11001000', 'Bogota', 'Cundinamarca',
        '11001000', 'Bogota', 'Cundinamarca', 'Local', 1000, 2000, 9000,
        'percentage', 1, 'declared_value', 'exact', 'unspecified', 1,
        ${sqlLiteral(rateSnapshot.validFrom)}::date, ${sqlLiteral(rateSnapshot.validUntil)}::date,
        true
      );
      ${oldQuote}
      INSERT INTO public.orders (
        id, order_number, user_id, email, customer_name, phone, status, expires_at,
        currency, subtotal, discount_amount, shipping_amount, total, payment_provider,
        shipping_address, idempotency_key, request_hash, shipping_provider,
        shipping_quote_id, shipping_quote_snapshot
      ) VALUES (
        ${sqlLiteral(fixture.orderId)}::uuid, ${sqlLiteral(`LOCAL-${fixture.orderId}`)},
        ${sqlLiteral(fixture.userId)}::uuid, ${sqlLiteral(`local-harness-${fixture.userId}@example.invalid`)},
        'Synthetic Recipient', '+570000000000', 'pending_payment',
        pg_catalog.clock_timestamp() + interval '24 hours',
        'COP', ${INITIAL_SUBTOTAL}, 0, ${INITIAL_SHIPPING}, ${INITIAL_TOTAL}, 'local',
        ${sqlJson(fixture.address)}, ${sqlLiteral(fixture.idempotencyKey)}::uuid,
        pg_catalog.repeat('a', 64), 'coordinadora',
        ${sqlLiteral(fixture.oldQuoteId)}::uuid, '{"provider":"local-synthetic"}'::jsonb
      );
      UPDATE public.shipping_quotes
      SET status = 'consumed', consumed_order_id = ${sqlLiteral(fixture.orderId)}::uuid,
          consumed_at = pg_catalog.clock_timestamp()
      WHERE id = ${sqlLiteral(fixture.oldQuoteId)}::uuid;
      INSERT INTO public.order_items (
        order_id, product_id, product_name, sku, quantity, unit_price, total_price
      ) VALUES (
        ${sqlLiteral(fixture.orderId)}::uuid, ${sqlLiteral(fixture.productId)}::uuid,
        'Synthetic local harness product', ${sqlLiteral(`LOCAL-${fixture.productId}`)},
        1, ${INITIAL_SUBTOTAL}, ${INITIAL_SUBTOTAL}
      );
      INSERT INTO public.payments (id, order_id, payment_provider, status, amount, currency)
      VALUES (
        ${sqlLiteral(fixture.paymentId)}::uuid, ${sqlLiteral(fixture.orderId)}::uuid,
        'local', 'pending', ${INITIAL_TOTAL}, 'COP'
      );
      INSERT INTO public.payment_attempts (
        id, order_id, payment_id, reference, attempt_number, status,
        transaction_id, expected_amount, currency, session_state,
        session_claim_token, session_claim_expires_at, session_error_code
      ) VALUES (
        ${sqlLiteral(fixture.attemptId)}::uuid, ${sqlLiteral(fixture.orderId)}::uuid,
        ${sqlLiteral(fixture.paymentId)}::uuid, ${sqlLiteral(`local-${fixture.attemptId}`)},
        1, ${sqlLiteral(attemptStatus)}, NULL, ${INITIAL_TOTAL}, 'COP', ${sqlLiteral(sessionState)},
        ${sessionToken}, ${claimExpiresAt}, ${sessionError}
      );
      INSERT INTO public.inventory_reservations (order_id, product_id, quantity, status, expires_at)
      VALUES (
        ${sqlLiteral(fixture.orderId)}::uuid, ${sqlLiteral(fixture.productId)}::uuid,
        1, 'active', ${reservationExpiry}
      );
      ${newQuotes}
    `, 'insert synthetic scenario fixture');
  });
  fixture.fixtureCreated = true;

  const initialState = parseJson(await session.query(`
    SELECT json_build_object(
      'updated_at', updated_at, 'created_at', created_at, 'expires_at', expires_at
    )::text
    FROM public.orders WHERE id = ${sqlLiteral(fixture.orderId)}::uuid;
  `, 'read synthetic order timestamps'), 'initial order timestamps');
  fixture.expectedUpdatedAt = initialState.updated_at;
  fixture.initialExpiresAt = initialState.expires_at;
  const initialOrderWindowMs = Date.parse(fixture.initialExpiresAt) - Date.parse(initialState.created_at);
  assert(
    Math.abs(initialOrderWindowMs - ORDER_EXPIRY_MS) <= 2_000,
    'Synthetic order fixture was not created with a 24-hour expiry.',
  );
}

async function waitForLockWait(observer, peerApplicationName, timeoutMs = LOCK_OBSERVE_TIMEOUT_MS) {
  const deadline = Date.now() + timeoutMs;
  const probeResults = [];
  let lastSessions = [];
  let iterations = 0;
  while (Date.now() < deadline) {
    iterations += 1;
    const result = parseJson(await observer.query(`
      SELECT json_build_object(
        'lock_observed', EXISTS (
          SELECT 1 FROM pg_catalog.pg_stat_activity
          WHERE application_name = 'concurrency-harness-S2'
            AND wait_event_type = 'Lock'
        ),
        'sessions', COALESCE((
          SELECT json_agg(json_build_object(
            'pid', activity.pid,
            'application_name', activity.application_name,
            'state', activity.state,
            'wait_event_type', activity.wait_event_type,
            'wait_event', activity.wait_event,
            'query_start', activity.query_start,
            'state_change', activity.state_change,
            'query_preview', left(activity.query, 120)
          ) ORDER BY activity.application_name)
          FROM pg_catalog.pg_stat_activity AS activity
          WHERE activity.application_name IN (
            'concurrency-harness-S1', 'concurrency-harness-S2'
          )
        ), '[]'::json)
      )::text;
    `, 'observe peer lock wait'), 'lock observation probe');
    probeResults.push({ iteration: iterations, lockObserved: result.lock_observed });
    lastSessions = result.sessions.map((row) => ({
      ...row,
      query_preview: row.query_preview?.replace(/'(?:''|[^'])*'/g, "'[REDACTED]'"),
    }));
    if (result.lock_observed) return true;
    await delay(50);
  }
  throw new Error(`Lock wait was not observed before the deadline: ${JSON.stringify({
    iterations,
    lastSessions,
    probeResults,
  }, null, 2)}`);
}

async function runConfirmedConcurrentPair(
  context,
  firstRpc,
  secondRpc,
  { lockObserveTimeoutMs = LOCK_OBSERVE_TIMEOUT_MS, peerStartGraceMs = 100 } = {},
) {
  const startBarrier = new StartBarrier(2);
  const confirmationBarrier = new ConfirmationBarrier();
  let firstCompletedResolve;
  let firstCompletedReject;
  let secondStartedResolve;
  const firstCompleted = new Promise((resolvePromise, rejectPromise) => {
    firstCompletedResolve = resolvePromise;
    firstCompletedReject = rejectPromise;
  });
  let secondStartedReject;
  const secondStarted = new Promise((resolvePromise, rejectPromise) => {
    secondStartedResolve = resolvePromise;
    secondStartedReject = rejectPromise;
  });

  const firstTask = (async () => {
    try {
      await context.S1.begin();
      await startBarrier.arrive();
      const result = await firstRpc(context.S1);
      const snapshot = await readSnapshot(context.S1, context.fixture);
      firstCompletedResolve({ result, snapshot });
      await confirmationBarrier.wait();
      await context.S1.commit();
      return { session: context.S1, result, snapshot };
    } catch (error) {
      firstCompletedReject(error);
      throw error;
    }
  })();

  const secondTask = (async () => {
    try {
      await context.S2.begin();
      await startBarrier.arrive();
      await firstCompleted;
      secondStartedResolve();
      const result = await secondRpc(context.S2);
      const snapshot = await readSnapshot(context.S2, context.fixture);
      await context.S2.commit();
      return { session: context.S2, result, snapshot };
    } catch (error) {
      secondStartedReject(error);
      throw error;
    }
  })();

  try {
    const firstResult = await withTimeout(firstCompleted, SCENARIO_TIMEOUT_MS, 'first concurrent RPC');
    await withTimeout(secondStarted, SCENARIO_TIMEOUT_MS, 'second concurrent RPC start');
    await delay(peerStartGraceMs);
    const lockObserved = await waitForLockWait(
      context.S1,
      context.S2.applicationName,
      lockObserveTimeoutMs,
    );
    assert(lockObserved, 'The peer session did not enter a database lock wait; concurrency was not confirmed.');
    confirmationBarrier.open();
    const [first, second] = await withTimeout(
      Promise.all([firstTask, secondTask]),
      SCENARIO_TIMEOUT_MS,
      'concurrent RPC pair',
    );
    assertCommonInvariants(second.snapshot);
    return { first, second, firstResult, lockObserved };
  } catch (error) {
    startBarrier.open();
    confirmationBarrier.open();
    await Promise.allSettled([firstTask, secondTask]);
    throw error;
  }
}

async function takeSnapshot(session, fixture) {
  return readSnapshot(session, fixture);
}

async function runScenarioOne(context) {
  const before = await takeSnapshot(context.S1, context.fixture);
  const reprice = await context.S1.transaction(
    () => callReprice(context, context.S1, context.fixture.newQuoteIds[0]),
  );
  assert(reprice.status === 'updated', 'Reprice-first RPC did not succeed.');
  const claim = await context.S2.transaction(() => callClaim(context, context.S2));
  assert(claim.status === 'claimed', 'Claim after successful reprice did not succeed.');
  const mock = await invokeLocalCreatePaymentSessionMock(context, context.S2, claim);
  const complete = await context.S2.transaction(
    () => callComplete(context, context.S2, claim.attempt_id, claim.claim_token, mock),
  );
  assert(complete.status === 'ready', 'The locally simulated payment session did not complete.');
  const final = await takeSnapshot(context.S1, context.fixture);
  assertRepriceSuccess(final, context.fixture);
  assertCommonInvariants(final);
  assertAmountChecks(context);
  assert(context.mockInvocations.length === 1, 'Reprice followed by approved claim must invoke the local session mock exactly once.');
  return { before, final, conflictPreserved: null, lockObserved: false };
}

async function runScenarioTwo(context) {
  const claim = await context.S1.transaction(() => callClaim(context, context.S1));
  assert(claim.status === 'claimed', 'Claim-first RPC did not succeed.');
  const beforeConflict = await takeSnapshot(context.S1, context.fixture);
  const reprice = await context.S2.transaction(async () => {
    const before = await takeSnapshot(context.S2, context.fixture);
    const result = await callReprice(context, context.S2, context.fixture.newQuoteIds[0]);
    const after = await takeSnapshot(context.S2, context.fixture);
    assertConflictPreserved(before, after, 'Claim-first reprice');
    return result;
  });
  assert(reprice.status === 'conflict' && reprice.reason === 'attempt_not_terminal', 'Claim-first reprice did not conflict on the creating attempt.');
  const final = await takeSnapshot(context.S1, context.fixture);
  assertConflictPreserved(beforeConflict, final, 'Claim-first scenario');
  assertCommonInvariants(final);
  assert(context.mockInvocations.length === 0, 'A conflicting reprice must not invoke createPaymentSession.');
  return { before: beforeConflict, final, conflictPreserved: true, lockObserved: false };
}

async function runScenarioThree(context) {
  const before = await takeSnapshot(context.S1, context.fixture);
  const pair = await runConfirmedConcurrentPair(
    context,
    (session) => callReprice(context, session, context.fixture.newQuoteIds[0]),
    (session) => callReprice(context, session, context.fixture.newQuoteIds[1]),
    { lockObserveTimeoutMs: LOCK_TIMEOUT_MS - 1_000 },
  );
  const firstSuccess = pair.first.result.status === 'updated'
    ? pair.first
    : pair.second.result.status === 'updated' ? pair.second : null;
  const conflict = pair.first.result.status === 'conflict' ? pair.first
    : pair.second.result.status === 'conflict' ? pair.second : null;
  assert(firstSuccess && conflict, 'Two simultaneous reprices must yield one success and one conflict.');
  assertConflictPreserved(firstSuccess.snapshot, conflict.snapshot, 'Losing concurrent reprice');
  const final = await takeSnapshot(context.S1, context.fixture);
  assertRepriceSuccess(final, context.fixture);
  assertCommonInvariants(final);
  assert(context.mockInvocations.length === 0, 'Concurrent reprices must not invoke createPaymentSession.');
  return {
    before,
    final,
    conflictPreserved: true,
    lockObserved: pair.lockObserved,
    containment: {
      winner: firstSuccess.result.status,
      loser: conflict.result.status,
      losingSnapshotMatchedWinner: snapshotsEqual(firstSuccess.snapshot, conflict.snapshot),
    },
  };
}

async function runScenarioFour(context) {
  const before = await takeSnapshot(context.S1, context.fixture);
  const pair = await runConfirmedConcurrentPair(
    context,
    (session) => callReprice(context, session, context.fixture.newQuoteIds[0]),
    (session) => callClaim(context, session),
  );
  assert(pair.first.result.status === 'updated', 'Reprice did not renew an expired reservation.');
  assert(pair.second.result.status === 'claimed', 'Claim after the concurrent reprice did not see the renewed reservation.');
  const mock = await invokeLocalCreatePaymentSessionMock(context, context.S2, pair.second.result);
  const complete = await context.S2.transaction(
    () => callComplete(context, context.S2, pair.second.result.attempt_id, pair.second.result.claim_token, mock),
  );
  assert(complete.status === 'ready', 'Concurrent claim did not complete its local payment session.');
  const final = await takeSnapshot(context.S1, context.fixture);
  assertRepriceSuccess(final, context.fixture);
  assertCommonInvariants(final);
  assertAmountChecks(context);
  assert(context.mockInvocations.length === 1, 'Successful reprice followed by approved concurrent claim must invoke the mock once.');
  return { before, final, conflictPreserved: null, lockObserved: pair.lockObserved };
}

async function runScenarioFive(context) {
  const before = await takeSnapshot(context.S1, context.fixture);
  const claim = await context.S1.transaction(async () => {
    const result = await callClaim(context, context.S1);
    const after = await takeSnapshot(context.S1, context.fixture);
    assertConflictPreserved(before, after, 'Expired-reservation claim');
    return result;
  });
  assert(claim.status === 'conflict' && claim.reason === 'reservation_unavailable', 'Claim with an expired reservation did not conflict.');
  const reprice = await context.S2.transaction(() => callReprice(context, context.S2, context.fixture.newQuoteIds[0]));
  assert(reprice.status === 'updated', 'Reprice after the expired-reservation claim did not succeed.');
  const final = await takeSnapshot(context.S1, context.fixture);
  assertRepriceSuccess(final, context.fixture);
  assertCommonInvariants(final);
  assert(context.mockInvocations.length === 0, 'The expired-reservation conflict must not invoke createPaymentSession.');
  return { before, final, conflictPreserved: true, lockObserved: false };
}

async function runScenarioSix(context) {
  const complete = await context.S1.transaction(
    () => callComplete(context, context.S1, context.fixture.attemptId, context.fixture.initialClaimToken),
  );
  assert(complete.status === 'ready', 'complete_payment_session did not finish the seeded creating attempt.');
  const beforeConflict = await takeSnapshot(context.S1, context.fixture);
  const reprice = await context.S2.transaction(async () => {
    const before = await takeSnapshot(context.S2, context.fixture);
    const result = await callReprice(context, context.S2, context.fixture.newQuoteIds[0]);
    const after = await takeSnapshot(context.S2, context.fixture);
    assertConflictPreserved(before, after, 'Complete-first reprice');
    return result;
  });
  assert(reprice.status === 'conflict' && reprice.reason === 'attempt_not_terminal', 'Reprice did not conflict after complete_payment_session.');
  const final = await takeSnapshot(context.S1, context.fixture);
  assertConflictPreserved(beforeConflict, final, 'Complete-first scenario');
  assertCommonInvariants(final);
  assert(context.mockInvocations.length === 0, 'The complete-first conflict must not invoke createPaymentSession.');
  return { before: beforeConflict, final, conflictPreserved: true, lockObserved: false };
}

async function runScenarioSeven(context) {
  const before = await takeSnapshot(context.S1, context.fixture);
  const pair = await runConfirmedConcurrentPair(
    context,
    async (session) => {
      const beforeReprice = await takeSnapshot(session, context.fixture);
      const result = await callReprice(context, session, context.fixture.newQuoteIds[0]);
      const afterReprice = await takeSnapshot(session, context.fixture);
      assertConflictPreserved(beforeReprice, afterReprice, 'Reprice detecting a creating attempt');
      return result;
    },
    (session) => callComplete(context, session, context.fixture.attemptId, context.fixture.initialClaimToken),
  );
  assert(pair.first.result.status === 'conflict' && pair.first.result.reason === 'attempt_not_terminal', 'Reprice did not detect the in-flight creating attempt.');
  assert(pair.second.result.status === 'ready', 'Concurrent complete_payment_session did not succeed.');
  const final = await takeSnapshot(context.S1, context.fixture);
  assertCommonInvariants(final);
  assert(context.mockInvocations.length === 0, 'A conflict with an in-flight attempt must not invoke createPaymentSession.');
  return { before, final, conflictPreserved: true, lockObserved: pair.lockObserved };
}

async function deleteFixtureByIds(session, fixture) {
  const quoteIds = sqlUuidList([fixture.oldQuoteId, ...fixture.newQuoteIds]);
  await session.transaction(async () => {
    await session.query(`
      DELETE FROM public.payment_events WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid;
      DELETE FROM public.payment_attempts WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid;
      DELETE FROM public.payments WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid;
      DELETE FROM public.inventory_reservations WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid;
      DELETE FROM public.order_items WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid;
      UPDATE public.orders
      SET status = 'cancelled', shipping_quote_id = NULL,
          shipping_quote_snapshot = NULL, shipping_provider = NULL
      WHERE id = ${sqlLiteral(fixture.orderId)}::uuid
        AND user_id = ${sqlLiteral(fixture.userId)}::uuid
        AND (status IS DISTINCT FROM 'cancelled'
          OR shipping_quote_id IS NOT NULL
          OR shipping_quote_snapshot IS NOT NULL
          OR shipping_provider IS NOT NULL);
      UPDATE public.shipping_quotes
      SET status = 'expired', consumed_order_id = NULL, consumed_at = NULL
      WHERE id IN (${quoteIds});
      DELETE FROM public.shipping_quotes WHERE id IN (${quoteIds});
      DELETE FROM public.audit_logs
      WHERE entity = 'orders'
        AND (entity_id = ${sqlLiteral(fixture.orderId)}
          OR entity_id_uuid = ${sqlLiteral(fixture.orderId)}::uuid);
      DELETE FROM public.shipping_rate_audit WHERE rate_id = ${sqlUuid(fixture.rateId)};
      DELETE FROM public.shipping_rates WHERE id = ${sqlUuid(fixture.rateId)};
      DELETE FROM public.products WHERE id = ${sqlUuid(fixture.productId)};
      DELETE FROM public.categories WHERE id = ${sqlUuid(fixture.categoryId)};
    `, 'delete synthetic fixture by generated IDs');
  });

  const remaining = parseJson(await session.query(`
    SELECT json_build_object(
      'users', (SELECT count(*) FROM auth.users WHERE id = ${sqlLiteral(fixture.userId)}::uuid),
      'profiles', (SELECT count(*) FROM public.profiles WHERE id = ${sqlLiteral(fixture.userId)}::uuid),
      'categories', (SELECT count(*) FROM public.categories WHERE id = ${sqlUuid(fixture.categoryId)}),
      'products', (SELECT count(*) FROM public.products WHERE id = ${sqlUuid(fixture.productId)}),
      'rates', (SELECT count(*) FROM public.shipping_rates WHERE id = ${sqlUuid(fixture.rateId)}),
      'quotes', (SELECT count(*) FROM public.shipping_quotes WHERE id IN (${quoteIds})),
      'order_rows', (SELECT count(*) FROM public.orders WHERE id = ${sqlLiteral(fixture.orderId)}::uuid),
      'orders', (
        SELECT count(*) FROM public.orders
        WHERE id = ${sqlLiteral(fixture.orderId)}::uuid
          AND status = 'cancelled'
          AND shipping_quote_id IS NULL
          AND shipping_quote_snapshot IS NULL
          AND shipping_provider IS NULL
      ),
      'active_orders', (
        SELECT count(*) FROM public.orders
        WHERE id = ${sqlLiteral(fixture.orderId)}::uuid AND status = 'pending_payment'
      ),
      'order_items', (SELECT count(*) FROM public.order_items WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid),
      'reservations', (SELECT count(*) FROM public.inventory_reservations WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid),
      'active_reservations', (
        SELECT count(*) FROM public.inventory_reservations
        WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid AND status = 'active'
      ),
      'payments', (SELECT count(*) FROM public.payments WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid),
      'attempts', (SELECT count(*) FROM public.payment_attempts WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid),
      'payment_events', (SELECT count(*) FROM public.payment_events WHERE order_id = ${sqlLiteral(fixture.orderId)}::uuid),
      'linked_quotes', (
        SELECT count(*) FROM public.shipping_quotes
        WHERE consumed_order_id = ${sqlLiteral(fixture.orderId)}::uuid
      ),
      'rate_audits', (SELECT count(*) FROM public.shipping_rate_audit WHERE rate_id = ${sqlUuid(fixture.rateId)}),
      'audit_logs', (
        SELECT count(*) FROM public.audit_logs
        WHERE entity = 'orders'
          AND (entity_id = ${sqlLiteral(fixture.orderId)}
            OR entity_id_uuid = ${sqlLiteral(fixture.orderId)}::uuid)
      )
    )::text;
  `, 'verify scenario fixture cleanup'), 'fixture cleanup counts');
  const expectedRetainedCount = fixture.fixtureCreated ? 1 : 0;
  assert(Number(remaining.users) === expectedRetainedCount, 'The referenced synthetic auth.users row was not preserved.');
  assert(Number(remaining.profiles) <= expectedRetainedCount, 'Unexpected synthetic profile residue after cleanup.');
  assert(Number(remaining.order_rows) === expectedRetainedCount, 'The synthetic order history row was not preserved exactly once.');
  assert(Number(remaining.orders) === expectedRetainedCount, 'The immutable synthetic order history row is missing or invalid.');
  const zeroCounts = Object.entries(remaining)
    .filter(([key]) => !['users', 'profiles', 'orders', 'order_rows'].includes(key));
  assert(zeroCounts.every(([, count]) => Number(count) === 0), 'Synthetic fixture cleanup left active dependent rows behind.');
  fixture.cleaned = true;
  return {
    verified: true,
    retainedImmutableOrderId: fixture.fixtureCreated ? fixture.orderId : null,
    retainedOrderStatus: fixture.fixtureCreated ? 'cancelled' : null,
    retainedProfileAndAuthUser: fixture.fixtureCreated,
    residualCounts: remaining,
  };
}

async function cleanupFixture(context, fixture) {
  if (fixture.cleaned || !fixture.fixtureMayExist) {
    fixture.cleaned = true;
    return {
      verified: true,
      retainedImmutableOrderId: null,
      retainedOrderStatus: null,
      retainedProfileAndAuthUser: false,
      residualCounts: {},
    };
  }
  await context.S1.ensureAlive();
  await context.S2.ensureAlive();
  await context.S1.rollback();
  await context.S2.rollback();
  return deleteFixtureByIds(context.S1, fixture);
}

async function discoverAuthorizedCleanupFixture(session, orderId) {
  const output = await session.query(`
    WITH target AS (
      SELECT * FROM public.orders WHERE id = ${sqlLiteral(orderId)}::uuid
    ), related_quotes AS (
      SELECT quote.*
      FROM public.shipping_quotes AS quote
      CROSS JOIN target
      WHERE quote.id = target.shipping_quote_id
         OR quote.consumed_order_id = target.id
         OR (quote.user_id = target.user_id AND quote.quote_snapshot->>'provider' = 'local-synthetic')
    ), fixture_products AS (
      SELECT item.product_id
      FROM public.order_items AS item
      CROSS JOIN target
      WHERE item.order_id = target.id
      UNION
      SELECT NULLIF(product.value->>'productId', '')::uuid
      FROM related_quotes AS quote
      CROSS JOIN LATERAL jsonb_array_elements(COALESCE(quote.products_snapshot::jsonb, '[]'::jsonb)) AS product(value)
    )
    SELECT json_build_object(
      'order_count', (SELECT count(*) FROM public.orders WHERE id = ${sqlLiteral(orderId)}::uuid),
      'order', (SELECT json_build_object(
        'id', target.id,
        'user_id', target.user_id,
        'status', target.status,
        'order_number', target.order_number,
        'customer_name', target.customer_name,
        'shipping_quote_id', target.shipping_quote_id
      ) FROM target),
      'identity_is_synthetic', EXISTS (
        SELECT 1 FROM target
        WHERE target.order_number = 'LOCAL-' || target.id::text
          AND target.customer_name = 'Synthetic Recipient'
          AND target.status IN ('pending_payment', 'cancelled')
          AND target.email = 'local-harness-' || target.user_id::text || '@example.invalid'
      ),
      'user_exists', EXISTS (
        SELECT 1 FROM target
        JOIN auth.users AS auth_user ON auth_user.id = target.user_id
        WHERE auth_user.email = 'local-harness-' || target.user_id::text || '@example.invalid'
      ),
      'quote_ids', COALESCE((SELECT json_agg(quote.id::text ORDER BY quote.id) FROM related_quotes AS quote), '[]'::json),
      'quotes_are_synthetic_and_scoped', COALESCE((
        SELECT bool_and(
          quote.user_id = target.user_id
          AND quote.quote_snapshot->>'provider' = 'local-synthetic'
          AND (quote.consumed_order_id IS NULL OR quote.consumed_order_id = target.id)
        )
        FROM related_quotes AS quote CROSS JOIN target
      ), true),
      'product_ids', COALESCE((SELECT json_agg(DISTINCT fixture_products.product_id::text)
        FROM fixture_products WHERE fixture_products.product_id IS NOT NULL), '[]'::json),
      'category_ids', COALESCE((SELECT json_agg(DISTINCT product.category_id::text)
        FROM public.products AS product
        WHERE product.id IN (SELECT fixture_products.product_id FROM fixture_products)), '[]'::json),
      'rate_ids', COALESCE((SELECT json_agg(DISTINCT quote.rate_id::text)
        FROM related_quotes AS quote WHERE quote.rate_id IS NOT NULL), '[]'::json)
    )::text;
  `, 'discover explicitly authorized synthetic order');
  const row = parseJson(output, 'authorized order discovery');
  assert(Number(row.order_count) === 1 && row.order, `Authorized order ${orderId} must exist exactly once; no rows were changed.`);
  assert(row.identity_is_synthetic && row.user_exists, 'Order/user identity is not the expected local harness fixture; no rows were changed.');
  assert(['pending_payment', 'cancelled'].includes(row.order.status), 'Order state is outside the authorized cleanup states; no rows were changed.');
  assert(row.quotes_are_synthetic_and_scoped, 'A linked quote is not exclusively attributable to this synthetic order; no rows were changed.');

  const productIds = row.product_ids;
  const categoryIds = row.category_ids;
  const rateIds = row.rate_ids;
  const quoteIds = row.quote_ids;
  assert(productIds.length <= 1 && categoryIds.length <= 1 && rateIds.length <= 1 && quoteIds.length <= 3,
    'Fixture dependencies are ambiguous; refusing cleanup without a broader scope.');
  for (const id of [...productIds, ...categoryIds, ...rateIds, ...quoteIds]) {
    assert(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id),
      'A discovered dependency ID is invalid; no rows were changed.');
  }

  const idList = sqlUuidList;
  const safety = parseJson(await session.query(`
    WITH related_quotes AS (
      SELECT quote.id FROM public.shipping_quotes AS quote
      WHERE quote.id IN (${idList(quoteIds)})
    )
    SELECT json_build_object(
      'product', (SELECT json_build_object(
        'synthetic', product.slug = 'local-harness-' || product.id::text
          AND product.sku = 'LOCAL-' || product.id::text
          AND product.name = 'Synthetic local harness product',
        'other_order_items', (SELECT count(*) FROM public.order_items AS item
          WHERE item.product_id = product.id AND item.order_id <> ${sqlLiteral(orderId)}::uuid),
        'other_quote_references', (SELECT count(*) FROM public.shipping_quotes AS quote
          WHERE quote.id NOT IN (SELECT id FROM related_quotes)
            AND EXISTS (SELECT 1 FROM jsonb_array_elements(COALESCE(quote.products_snapshot::jsonb, '[]'::jsonb)) AS item(value)
              WHERE item.value->>'productId' = product.id::text))
      ) FROM public.products AS product WHERE product.id = ${sqlUuid(productIds[0])}),
      'category', (SELECT json_build_object(
        'synthetic', category.name = 'Synthetic local harness category'
          AND category.slug LIKE 'local-harness-%',
        'other_products', (SELECT count(*) FROM public.products AS product
            WHERE product.category_id = category.id AND product.id <> ${sqlUuid(productIds[0])})
          ) FROM public.categories AS category WHERE category.id = ${sqlUuid(categoryIds[0])}),
      'rate', (SELECT json_build_object(
        'synthetic', rate.carrier = 'coordinadora'
          AND rate.origin_code = '11001000' AND rate.destination_code = '11001000'
          AND rate.route_category = 'Local' AND rate.base_rate_cop = 9000
          AND rate.handling_type = 'percentage' AND rate.handling_basis = 'declared_value',
        'other_quotes', (SELECT count(*) FROM public.shipping_quotes AS quote
          WHERE quote.rate_id = rate.id AND quote.id NOT IN (SELECT id FROM related_quotes))
      ) FROM public.shipping_rates AS rate WHERE rate.id = ${sqlUuid(rateIds[0])}),
      'other_quote_consumers', (SELECT count(*) FROM public.shipping_quotes AS quote
        WHERE quote.id IN (${idList(quoteIds)})
          AND quote.consumed_order_id IS NOT NULL
          AND quote.consumed_order_id <> ${sqlLiteral(orderId)}::uuid)
    )::text;
  `, 'verify fixture-only ownership before cleanup'), 'fixture ownership checks');
  assert(!safety.product || (safety.product.synthetic
    && Number(safety.product.other_order_items) === 0
    && Number(safety.product.other_quote_references) === 0),
  'Product is not exclusively owned by this fixture; no rows were changed.');
  assert(!safety.category || (safety.category.synthetic
    && Number(safety.category.other_products) === 0),
  'Category is not exclusively owned by this fixture; no rows were changed.');
  assert(!safety.rate || (safety.rate.synthetic
    && Number(safety.rate.other_quotes) === 0
    && Number(safety.other_quote_consumers) === 0),
  'Shipping rate or quote is shared; no rows were changed.');

  return {
    orderId,
    userId: row.order.user_id,
    productId: productIds[0],
    categoryId: categoryIds[0],
    rateId: rateIds[0],
    oldQuoteId: quoteIds[0] ?? null,
    newQuoteIds: quoteIds.slice(1),
    fixtureMayExist: true,
    fixtureCreated: true,
    cleaned: false,
  };
}

async function cleanupAuthorizedOrder(orderId) {
  assert(orderId === AUTHORIZED_CLEANUP_ORDER_ID, 'Only the explicitly authorized cleanup-order ID is accepted.');
  const database = await validateLocalTarget();
  const sessions = {
    S1: new PsqlSession('S1', database),
    S2: new PsqlSession('S2', database),
  };
  try {
    await Promise.all([sessions.S1.start(), sessions.S2.start()]);
    const fixture = await discoverAuthorizedCleanupFixture(sessions.S1, orderId);
    const cleanup = await cleanupFixture(sessions, fixture);
    const verification = await verifyAllFixturesCleaned(sessions.S1, [fixture]);
    console.log(JSON.stringify({
      status: 'PASS',
      mode: `cleanup-order=${orderId}`,
      target: { orderId, existsExactlyOnce: true, retained: true, status: 'cancelled', immutableHistory: true },
      scope: {
        discoveredQuoteCount: [fixture.oldQuoteId, ...fixture.newQuoteIds].filter(Boolean).length,
        discoveredProductCount: fixture.productId ? 1 : 0,
        discoveredCategoryCount: fixture.categoryId ? 1 : 0,
        discoveredRateCount: fixture.rateId ? 1 : 0,
        noOtherOrderOrUserWasTargeted: true,
      },
      cleanup: cleanup.residualCounts,
      readOnlyVerification: verification,
    }, null, 2));
  } finally {
    const closeResults = await Promise.allSettled([sessions.S1.close(), sessions.S2.close()]);
    const closeError = closeResults.find((result) => result.status === 'rejected');
    if (closeError) throw closeError.reason;
  }
}

const SCENARIOS = [
  { name: '1. Reprice primero, claim despues.', options: {}, run: runScenarioOne },
  { name: '2. Claim primero, reprice despues.', options: {}, run: runScenarioTwo },
  { name: '3. Dos reprices simultaneos.', options: {}, run: runScenarioThree },
  { name: '4. Reprice con reserva vencida y claim concurrente.', options: { reservationExpired: true }, run: runScenarioFour },
  { name: '5. Claim con reserva vencida primero y reprice despues.', options: { reservationExpired: true }, run: runScenarioFive },
  { name: '6. complete_payment_session primero y reprice despues.', options: { attemptCreating: true }, run: runScenarioSix },
  { name: '7. Reprice detectando intento creating y complete concurrente.', options: { attemptCreating: true }, run: runScenarioSeven },
];

async function verifyAllFixturesCleaned(session, fixtures) {
  for (const fixture of fixtures) {
    if (!fixture.cleaned) throw new Error(`Fixture cleanup was not verified for scenario order ${fixture.orderId}.`);
  }
  if (fixtures.length === 0) return { verified: true, fixtureCount: 0, remainingRows: 0, retainedOrders: [] };

  await session.ensureAlive();
  const list = sqlUuidList;
  const userIds = list(fixtures.map((fixture) => fixture.userId));
  const categoryIds = list(fixtures.map((fixture) => fixture.categoryId));
  const productIds = list(fixtures.map((fixture) => fixture.productId));
  const orderIds = list(fixtures.map((fixture) => fixture.orderId));
  const rateIds = list(fixtures.map((fixture) => fixture.rateId));
  const quoteIds = list(fixtures.flatMap((fixture) => [fixture.oldQuoteId, ...fixture.newQuoteIds]));
  const counts = parseJson(await session.query(`
    SELECT json_build_object(
      'users', (SELECT count(*) FROM auth.users WHERE id IN (${userIds})),
      'profiles', (SELECT count(*) FROM public.profiles WHERE id IN (${userIds})),
      'categories', (SELECT count(*) FROM public.categories WHERE id IN (${categoryIds})),
      'products', (SELECT count(*) FROM public.products WHERE id IN (${productIds})),
      'orders', (
        SELECT count(*) FROM public.orders
        WHERE id IN (${orderIds}) AND status = 'cancelled'
          AND shipping_quote_id IS NULL
          AND shipping_quote_snapshot IS NULL
          AND shipping_provider IS NULL
      ),
      'order_rows', (SELECT count(*) FROM public.orders WHERE id IN (${orderIds})),
      'active_orders', (
        SELECT count(*) FROM public.orders
        WHERE id IN (${orderIds}) AND status = 'pending_payment'
      ),
      'order_items', (SELECT count(*) FROM public.order_items WHERE order_id IN (${orderIds})),
      'reservations', (SELECT count(*) FROM public.inventory_reservations WHERE order_id IN (${orderIds})),
      'active_reservations', (
        SELECT count(*) FROM public.inventory_reservations
        WHERE order_id IN (${orderIds}) AND status = 'active'
      ),
      'payments', (SELECT count(*) FROM public.payments WHERE order_id IN (${orderIds})),
      'attempts', (SELECT count(*) FROM public.payment_attempts WHERE order_id IN (${orderIds})),
      'payment_events', (SELECT count(*) FROM public.payment_events WHERE order_id IN (${orderIds})),
      'linked_quotes', (
        SELECT count(*) FROM public.shipping_quotes
        WHERE consumed_order_id IN (${orderIds}) OR id IN (${quoteIds})
      ),
      'quotes', (SELECT count(*) FROM public.shipping_quotes WHERE id IN (${quoteIds})),
      'rates', (SELECT count(*) FROM public.shipping_rates WHERE id IN (${rateIds})),
      'rate_audits', (SELECT count(*) FROM public.shipping_rate_audit WHERE rate_id IN (${rateIds})),
      'audit_logs', (
        SELECT count(*) FROM public.audit_logs
        WHERE entity = 'orders'
          AND (entity_id IN (${fixtures.map((fixture) => sqlLiteral(fixture.orderId)).join(', ')})
            OR entity_id_uuid IN (${orderIds}))
      )
    )::text;
  `, 'verify final cleanup for every synthetic fixture'), 'final cleanup verification');
  const expectedCount = fixtures.filter((fixture) => fixture.fixtureCreated).length;
  assert(Number(counts.users) === expectedCount, 'Final cleanup found an unexpected synthetic auth.users count.');
  assert(Number(counts.profiles) <= expectedCount, 'Final cleanup found an unexpected synthetic profile count.');
  assert(Number(counts.order_rows) === expectedCount, 'Final cleanup did not preserve exactly one history row per synthetic order.');
  assert(Number(counts.orders) === expectedCount, 'Final cleanup did not preserve exactly the expected cancelled immutable orders.');
  const zeroCounts = Object.entries(counts)
    .filter(([key]) => !['users', 'profiles', 'orders', 'order_rows'].includes(key));
  assert(zeroCounts.every(([, count]) => Number(count) === 0), 'Final cleanup verification found active dependent rows remaining.');
  const retainedOrders = fixtures
    .filter((fixture) => fixture.fixtureCreated)
    .map((fixture) => ({ id: fixture.orderId, status: 'cancelled', immutableHistory: true }));
  return {
    verified: true,
    fixtureCount: fixtures.length,
    retainedOrderCount: retainedOrders.length,
    retainedOrders,
    residualCounts: counts,
  };
}

async function executeScenario(definition, sessions, fixtures) {
  const fixture = createFixture();
  fixtures.push(fixture);
  const context = {
    ...sessions,
    fixture,
    rpcs: { S1: [], S2: [] },
    mockInvocations: [],
    amountChecks: [],
  };
  let scenarioResult;
  let scenarioError;
  let cleanupReport;
  try {
    await createFixtureInDatabase(context.S1, fixture, definition.options);
    const initial = await readSnapshot(context.S1, fixture);
    const result = await withTimeout(definition.run(context), SCENARIO_TIMEOUT_MS, definition.name);
    const final = result.final;
    assertCommonInvariants(final);
    assertAmountChecks(context);
    scenarioResult = {
      name: definition.name,
      status: 'PASS',
      rpcs: context.rpcs,
      result,
      metrics: {
        active_intents: final.active_intent_count,
        claimed_sessions: final.claimed_session_count,
        new_quotes_consumed: final.new_quotes_consumed,
        active_reservations: final.reservations.filter((reservation) => reservation.status === 'active').length,
        reservation_rows: final.reservations.length,
        orders_total: final.order?.total ?? null,
        payments_amount: final.payment?.amount ?? null,
        expected_amounts: final.attempts.map((attempt) => attempt.expected_amount),
        stock: final.stock,
      },
      createPaymentSessionMock: {
        invocations: context.mockInvocations,
        amountChecks: context.amountChecks,
      },
      initial,
      final,
    };
  } catch (error) {
    scenarioError = error;
  } finally {
    try {
      cleanupReport = await cleanupFixture(context, fixture);
    } catch (error) {
      scenarioError = scenarioError
        ? new AggregateError([scenarioError, error], `${definition.name} failed and fixture cleanup also failed.`)
        : error;
    }
  }
  if (scenarioError) throw scenarioError;
  scenarioResult.cleanup = cleanupReport;
  return scenarioResult;
}

async function main() {
  const args = process.argv.slice(2);
  if (args.length > 0) {
    assert(args.length === 1 && args[0].startsWith('--cleanup-order='),
      `Usage: node .\\supabase\\tests\\concurrency-harness.mjs [--cleanup-order=${AUTHORIZED_CLEANUP_ORDER_ID}]`);
    const orderId = args[0].slice('--cleanup-order='.length);
    assert(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(orderId)
      && orderId === AUTHORIZED_CLEANUP_ORDER_ID,
    'Cleanup accepts only the single explicitly authorized order ID; wildcards, lists, and other IDs are rejected.');
    await cleanupAuthorizedOrder(orderId);
    return;
  }
  const database = await validateLocalTarget();
  const sessions = {
    S1: new PsqlSession('S1', database),
    S2: new PsqlSession('S2', database),
  };
  const fixtures = [];
  const results = [];
  const errors = [];
  let finalCleanupReport;
  let started = false;
  try {
    await Promise.all([sessions.S1.start(), sessions.S2.start()]);
    started = true;
    for (const definition of SCENARIOS) {
      results.push(await executeScenario(definition, sessions, fixtures));
    }
  } catch (error) {
    errors.push(error);
  } finally {
    if (started) {
      for (const fixture of [...fixtures].reverse()) {
        try {
          await cleanupFixture({ ...sessions }, fixture);
        } catch (error) {
          errors.push(error);
        }
      }
      try {
        finalCleanupReport = await verifyAllFixturesCleaned(sessions.S1, fixtures);
      } catch (error) {
        errors.push(error);
      }
    }
    const closeResults = await Promise.allSettled([sessions.S1.close(), sessions.S2.close()]);
    for (const result of closeResults) {
      if (result.status === 'rejected') errors.push(result.reason);
    }
  }
  if (errors.length) throw new AggregateError(errors, 'Concurrency harness failed; see individual errors above.');
  console.log(JSON.stringify({
    status: 'PASS',
    target: { projectId: EXPECTED_PROJECT_ID, host: 'loopback', port: LOCAL_DB_PORT },
    concurrencyEvidence: {
      deadlocks: 0,
      lockTimeouts: 0,
      confirmedLockContentions: results.filter((result) => result.result.lockObserved).length,
    },
    scenarios: results.map((scenario) => ({
      name: scenario.name,
      status: scenario.status,
      rpcResults: Object.entries(scenario.rpcs).flatMap(([session, calls]) => calls.map(({ rpc, result }) => ({
        session,
        rpc,
        status: result.status,
        reason: result.reason ?? null,
        expectedAmount: result.expected_amount ?? null,
      }))),
      evidence: {
        successfulClaims: Object.values(scenario.rpcs).flat().filter(({ rpc, result }) =>
          rpc === 'claim_payment_session' && result.status === 'claimed').length,
        conflictPreserved: scenario.result.conflictPreserved,
        lockObserved: scenario.result.lockObserved,
        scenarioThreeContainment: scenario.result.containment ?? null,
      },
      metrics: scenario.metrics,
      createPaymentSessionMock: {
        invocationCount: scenario.createPaymentSessionMock.invocations.length,
        amountChecks: scenario.createPaymentSessionMock.amountChecks,
      },
      cleanup: scenario.cleanup,
    })),
    cleanup: finalCleanupReport,
  }, null, 2));
}

main().catch((error) => {
  console.error(error instanceof AggregateError
    ? `${error.message}\n${error.errors.map((entry) => entry.stack ?? entry.message).join('\n')}`
    : error.stack ?? error.message);
  process.exitCode = 1;
});
