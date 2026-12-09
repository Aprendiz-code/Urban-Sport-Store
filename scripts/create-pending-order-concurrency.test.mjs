import { execFileSync, spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';

const PROJECT_ID = 'urban_sport_wompi_validation_v2';
const IMAGE_ID = 'sha256:ca7871b587ca2c401ac0f325df6249c9aa0d25647ded34631158efc51176767f';
const RUN_LABEL = 'com.urban-sport.ephemeral-test';

function option(name) {
  const index = process.argv.indexOf(name);
  return index >= 0 ? process.argv[index + 1] : undefined;
}

function assert(condition, message) {
  if (!condition) throw new Error(message);
}

const container = option('--container');
const network = option('--network');
const runId = option('--run-id');
const volume = option('--volume');

function runDocker(args, input) {
  try {
    return execFileSync('docker', args, {
      encoding: 'utf8',
      input,
      stdio: ['pipe', 'pipe', 'pipe'],
      timeout: 15_000,
      windowsHide: true,
    }).trim();
  } catch (error) {
    const detail = error.stderr?.toString().trim() || error.message;
    throw new Error(`Isolated Docker command failed: ${detail}`);
  }
}

function quote(value) {
  return `'${String(value).replaceAll("'", "''")}'`;
}

function verifyIsolation() {
  assert(process.argv.includes('--approved-local-run'), 'Explicit local-test approval flag is required.');
  assert(container && network && runId && volume, 'Container, network, run-id, and volume are required.');

  const containerFormat = `{{.Id}}|{{.Name}}|{{.State.Status}}|{{.Image}}|{{index .Config.Labels "${RUN_LABEL}"}}|{{json .HostConfig.PortBindings}}|{{json .NetworkSettings.Ports}}|{{json .NetworkSettings.Networks}}|{{json .Mounts}}`;
  const fields = runDocker(['inspect', '--format', containerFormat, container]).split('|');
  assert(fields.length === 9, 'Unexpected filtered container metadata.');
  const [id, name, state, image, label, hostPorts, networkPorts, networks, mounts] = fields;
  assert(name === `/${container}` && state === 'running' && image === IMAGE_ID && label === runId,
    'Container name/state/image/run label does not match this ephemeral run.');
  assert(JSON.parse(hostPorts ?? 'null') == null
    || Object.values(JSON.parse(hostPorts)).every((bindings) => bindings == null || bindings.length === 0),
  'Container has published host ports.');
  const portMap = JSON.parse(networkPorts ?? 'null');
  assert(Object.values(portMap ?? {}).every((bindings) => bindings == null || bindings.length === 0),
    'Container network exposes a published port.');
  const connectedNetworks = JSON.parse(networks);
  assert(Object.keys(connectedNetworks).length === 1 && Object.hasOwn(connectedNetworks, network),
    'Container is not connected exclusively to the approved ephemeral network.');
  const dataVolumes = JSON.parse(mounts).filter((mount) =>
    mount.Type === 'volume' && mount.Name === volume && mount.Destination === '/var/lib/postgresql/data');
  assert(dataVolumes.length === 1, 'Expected isolated data volume is not mounted.');

  const networkFormat = `{{.Name}}|{{.Driver}}|{{.Internal}}|{{index .Labels "${RUN_LABEL}"}}|{{json .Containers}}`;
  const networkFields = runDocker(['network', 'inspect', '--format', networkFormat, network]).split('|');
  assert(networkFields.length === 5
    && networkFields[0] === network
    && networkFields[1] === 'bridge'
    && networkFields[2] === 'true'
    && networkFields[3] === runId,
  'Network is not the labeled internal bridge for this run.');
  const networkContainers = Object.values(JSON.parse(networkFields[4])).map((endpoint) => endpoint.Name?.replace(/^\//, ''));
  assert(networkContainers.length === 1 && networkContainers[0] === container.replace(/^\//, ''),
    'Ephemeral network contains an unexpected container.');
  return id;
}

function psqlSync(sql, label) {
  try {
    return runDocker(['exec', '-i', container, 'psql', '-X', '-q', '-A', '-t',
      '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'postgres'], sql);
  } catch (error) {
    throw new Error(`${label}: ${error.message}`);
  }
}

function startPsql(sql, label) {
  const child = spawn('docker', [
    'exec', '-i', container, 'psql', '-X', '-q', '-A', '-t',
    '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'postgres',
  ], { windowsHide: true });
  let stdout = '';
  let stderr = '';
  child.stdout.on('data', (chunk) => { stdout += chunk.toString(); });
  child.stderr.on('data', (chunk) => { stderr += chunk.toString(); });
  child.stdin.end(sql);
  const done = new Promise((resolve, reject) => {
    child.once('error', reject);
    child.once('close', (code) => resolve({ code, stdout, stderr, label }));
  });
  return { child, done, get stdout() { return stdout; }, get stderr() { return stderr; } };
}

async function waitForValue(sql, expected, label, timeoutMs = 10_000) {
  const deadline = Date.now() + timeoutMs;
  let last = '';
  while (Date.now() < deadline) {
    last = psqlSync(sql, label).split(/\r?\n/).map((line) => line.trim()).find(Boolean) ?? '';
    if (last === expected) return;
    await new Promise((resolve) => setTimeout(resolve, 75));
  }
  throw new Error(`${label}: expected ${expected}, got ${last || '(empty)'}.`);
}

function rateSnapshotSql(rateId) {
  return `(SELECT jsonb_build_object(
    'originCode',r.origin_code,'originCity',r.origin_city,'originDepartment',r.origin_department,
    'destinationCode',r.destination_code,'destinationCity',r.destination_city,'destinationDepartment',r.destination_department,
    'routeCategory',r.route_category,'minBillableWeightGrams',r.min_billable_weight_grams,
    'maxBillableWeightGrams',r.max_billable_weight_grams,'baseRateCop',r.base_rate_cop,
    'handlingType',r.handling_type,'handlingValue',r.handling_value,'handlingBasis',r.handling_basis,
    'handlingRounding',r.handling_rounding,'estimatedDeliveryBusinessDays',r.estimated_delivery_business_days,
    'validFrom',r.valid_from,'validUntil',r.valid_until
  ) FROM public.shipping_rates r WHERE r.id=${quote(rateId)}::uuid)`;
}

function createQuoteSql({ quoteId, userId, productId, rateId, address, items, expiresAt }) {
  const rateSnapshot = rateSnapshotSql(rateId);
  return `INSERT INTO public.shipping_quotes (
    id,user_id,carrier,currency,amount_cop,covered,estimated_delivery_business_days,
    billable_weight_grams,package_count,origin_code,destination_code,address_snapshot,
    items_snapshot,products_snapshot,subtotal_cop,rate_id,rate_snapshot,quote_snapshot,expires_at,status
  ) SELECT ${quote(quoteId)}::uuid,${quote(userId)}::uuid,'coordinadora','COP',1000,true,2,
    1000,1,r.origin_code,r.destination_code,${quote(JSON.stringify(address))}::jsonb,
    ${quote(JSON.stringify(items))}::jsonb,
    jsonb_build_array(jsonb_build_object(
      'productId',p.id::text,'sku',p.sku,'quantity',1,
      'realWeightGrams',p.shipping_weight_grams,'lengthCm',p.shipping_length_cm,
      'widthCm',p.shipping_width_cm,'heightCm',p.shipping_height_cm,
      'declaredValueCop',p.shipping_declared_value_cop,'unitsPerGuide',p.shipping_units_per_guide
    )),10000,r.id,${rateSnapshot},jsonb_build_object('fixture',true),
    ${quote(expiresAt)}::timestamptz,'issued'
  FROM public.shipping_rates r CROSS JOIN public.products p
  WHERE r.id=${quote(rateId)}::uuid AND p.id=${quote(productId)}::uuid;`;
}

function requestJson(quoteId, address, items) {
  return JSON.stringify({ shippingQuoteId: quoteId, address, items });
}

function workerSql({ applicationName, barrierSchema, userId, key, request }) {
  return `SET application_name=${quote(applicationName)};
SET request.jwt.claims='{"role":"service_role"}';
UPDATE ${barrierSchema}.barrier SET arrived=arrived+1 WHERE singleton;
DO $wait$ DECLARE deadline timestamptz := clock_timestamp()+interval '15 seconds'; BEGIN
  LOOP
    EXIT WHEN (SELECT released FROM ${barrierSchema}.barrier WHERE singleton);
    IF clock_timestamp() >= deadline THEN RAISE EXCEPTION 'test barrier timeout'; END IF;
    PERFORM pg_sleep(0.01);
  END LOOP;
END $wait$;
SELECT public.create_pending_order(${quote(userId)}::uuid,${quote(key)}::uuid,${quote(JSON.stringify(request))}::jsonb);
`;
}

async function runBarrierPair({ label, userId, barrierSchema, keyA, requestA, keyB, requestB, expectedError }) {
  psqlSync(`CREATE SCHEMA ${barrierSchema}; CREATE TABLE ${barrierSchema}.barrier (singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton), arrived integer NOT NULL DEFAULT 0, released boolean NOT NULL DEFAULT false); INSERT INTO ${barrierSchema}.barrier(singleton) VALUES(true);`, `${label} barrier setup`);
  const a = startPsql(workerSql({ applicationName: `${barrierSchema}_a`, barrierSchema, userId, key: keyA, request: requestA }), `${label} A`);
  const b = startPsql(workerSql({ applicationName: `${barrierSchema}_b`, barrierSchema, userId, key: keyB, request: requestB }), `${label} B`);
  try {
    await waitForValue(`SELECT arrived::text FROM ${barrierSchema}.barrier WHERE singleton`, '2', `${label} arrivals`);
    psqlSync(`UPDATE ${barrierSchema}.barrier SET released=true WHERE singleton;`, `${label} release`);
    const [resultA, resultB] = await Promise.all([a.done, b.done]);
    const results = [resultA, resultB];
    const succeeded = results.filter((result) => result.code === 0);
    const failed = results.filter((result) => result.code !== 0);
    assert(succeeded.length === 1 && failed.length === 1, `${label}: expected exactly one success and one rejection.`);
    assert(failed[0].stderr.includes(expectedError), `${label}: rejected session did not report expected controlled error.`);
    return succeeded[0].stdout;
  } finally {
    psqlSync(`DROP SCHEMA IF EXISTS ${barrierSchema} CASCADE;`, `${label} barrier cleanup`);
    await Promise.allSettled([a.done, b.done]);
  }
}

async function runQuoteExpiryWhileLocked({ quoteId, userId, key, request }) {
  const holderApp = `quote_holder_${runId.slice(0, 8)}`;
  const waiterApp = `quote_waiter_${runId.slice(0, 8)}`;
  const holder = startPsql(`SET application_name=${quote(holderApp)};
BEGIN;
SELECT id FROM public.shipping_quotes WHERE id=${quote(quoteId)}::uuid FOR UPDATE;
SELECT 'LOCK_HELD';
SELECT pg_sleep(8);
COMMIT;`, 'quote-lock holder');
  try {
    await new Promise((resolve, reject) => {
      const timeout = setTimeout(() => reject(new Error('Quote lock holder did not acquire lock.')), 5000);
      const inspect = () => {
        if (holder.stdout.includes('LOCK_HELD')) { clearTimeout(timeout); resolve(); }
      };
      holder.child.stdout.on('data', inspect);
      inspect();
    });
    await waitForValue(
      `SELECT (expires_at > clock_timestamp())::text FROM public.shipping_quotes WHERE id=${quote(quoteId)}::uuid`,
      'true',
      'quote still valid after lock acquisition',
      1500,
    );

    const waiter = startPsql(`SET application_name=${quote(waiterApp)};
BEGIN;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
SELECT public.create_pending_order(${quote(userId)}::uuid,${quote(key)}::uuid,${quote(JSON.stringify(request))}::jsonb);
COMMIT;`, 'quote-lock waiter');
    await waitForValue(
      `SELECT count(*)::text FROM pg_stat_activity WHERE application_name=${quote(waiterApp)} AND wait_event_type='Lock'`,
      '1',
      'waiter blocked on quote row',
      6000,
    );
    const [holderResult, waiterResult] = await Promise.all([holder.done, waiter.done]);
    assert(holderResult.code === 0, 'Quote lock holder failed.');
    assert(waiterResult.code !== 0 && waiterResult.stderr.includes('Shipping quote is expired'),
      'Function did not reject a quote that expired while blocked on its row lock.');
  } finally {
    await holder.done.catch(() => undefined);
  }
}

let orderId;
let quoteIds = [];
let rateId;
let productId;
let categoryId;
let userId;
let barrierSchema;
const address = {
  recipientName: 'Synthetic buyer',
  addressLine1: 'Calle Ficticia 123',
  city: 'Bogota',
  state: 'Cundinamarca',
  postalCode: '110111',
  country: 'CO',
  phone: '3000000000',
};
const items = [];

async function main() {
  assert(process.argv.includes('--approved-local-run'), 'Explicit local-test approval flag required.');
  assert(container && network && runId && volume, 'Ephemeral container identity arguments are required.');
  verifyIsolation();

  userId = randomUUID();
  const categoryIdLocal = randomUUID();
  categoryId = categoryIdLocal;
  productId = randomUUID();
  rateId = randomUUID();
  const authEmail = `order-concurrency-${userId}@example.invalid`;
  items.push({ productId, quantity: 1 });

  const setupSql = `BEGIN;
INSERT INTO auth.users(id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
VALUES (${quote(userId)},'authenticated','authenticated',${quote(authEmail)},'',clock_timestamp(),'{}'::jsonb,'{}'::jsonb,clock_timestamp(),clock_timestamp());
INSERT INTO public.profiles(id,role,is_active) VALUES (${quote(userId)},'CUSTOMER',true);
INSERT INTO public.categories(id,name,slug,is_active) VALUES (${quote(categoryId)},'Synthetic concurrency','test-${categoryId}',true);
INSERT INTO public.products(id,category_id,name,slug,sku,brand,price,stock,is_active,shipping_weight_grams,shipping_length_cm,shipping_width_cm,shipping_height_cm,shipping_declared_value_cop,shipping_units_per_guide)
VALUES (${quote(productId)},${quote(categoryId)},'Synthetic product','test-${productId}','SKU-${productId}','Test',10000,1,true,1000,10,10,10,10000,1);
INSERT INTO public.shipping_rates(id,carrier,origin_code,origin_city,origin_department,destination_code,destination_city,destination_department,route_category,min_billable_weight_grams,max_billable_weight_grams,base_rate_cop,handling_type,handling_value,handling_basis,handling_rounding,estimated_delivery_business_days,valid_from,valid_until,is_active)
VALUES (${quote(rateId)},'coordinadora','11001000','Bogota','Cundinamarca','11001001','Bogota','Cundinamarca','Local',1,100000,1000,'fixed',0,'per_guide','exact',2,current_date-1,current_date+30,true);
COMMIT;`;
  psqlSync(setupSql, 'synthetic fixture setup');

  try {
    const quoteA = randomUUID();
    const quoteB = randomUUID();
    quoteIds.push(quoteA, quoteB);
    const expiry = new Date(Date.now() + 10 * 60_000).toISOString();
    psqlSync(createQuoteSql({ quoteId: quoteA, userId, productId, rateId, address, items, expiresAt: expiry })
      + createQuoteSql({ quoteId: quoteB, userId, productId, rateId, address, items, expiresAt: expiry }), 'last-stock quote setup');

    const keyA = randomUUID();
    const keyB = randomUUID();
    const barrierOne = `wompi_order_${runId.slice(0, 8)}`;
    const result = await runBarrierPair({
      label: 'concurrent last-stock purchases',
      userId,
      barrierSchema: barrierOne,
      keyA,
      requestA: { shippingQuoteId: quoteA, address, items },
      keyB,
      requestB: { shippingQuoteId: quoteB, address, items },
      expectedError: 'Insufficient available inventory',
    });
    const created = result.split(/\r?\n/).find((line) => line.startsWith('{'));
    assert(created, 'Successful last-stock call returned no JSON order.');
    orderId = JSON.parse(created).order.id;
    const stockState = psqlSync(`SELECT
      (SELECT stock FROM public.products WHERE id=${quote(productId)}::uuid)::text || '|' ||
      (SELECT count(*) FROM public.inventory_reservations WHERE product_id=${quote(productId)}::uuid AND status='active')::text || '|' ||
      (SELECT count(*) FROM public.orders WHERE shipping_quote_id IN (${quote(quoteA)}::uuid,${quote(quoteB)}::uuid))::text;`,
    'last-stock verification').split(/\r?\n/).find((line) => /^\d+\|\d+\|\d+$/.test(line));
    assert(stockState === '1|1|1', `Last-stock race produced an unexpected state: ${stockState}`);
    console.log('PASS two concurrent purchases for last stock: one order/reservation succeeded, one was rejected.');

    const sameQuote = randomUUID();
    quoteIds.push(sameQuote);
    psqlSync(`UPDATE public.products SET stock=3 WHERE id=${quote(productId)}::uuid;`
      + createQuoteSql({ quoteId: sameQuote, userId, productId, rateId, address, items, expiresAt: expiry }),
    'same-quote fixture setup');
    const sameKeyA = randomUUID();
    const sameKeyB = randomUUID();
    const barrierTwo = `wompi_quote_${runId.slice(0, 8)}`;
    const sameQuoteResult = await runBarrierPair({
      label: 'concurrent consumption of one quote',
      userId,
      barrierSchema: barrierTwo,
      keyA: sameKeyA,
      requestA: { shippingQuoteId: sameQuote, address, items },
      keyB: sameKeyB,
      requestB: { shippingQuoteId: sameQuote, address, items },
      expectedError: 'Shipping quote is expired, incompatible, or unavailable',
    });
    const sameQuoteCreated = sameQuoteResult.split(/\r?\n/).find((line) => line.startsWith('{'));
    assert(sameQuoteCreated, 'Successful same-quote call returned no JSON order.');
    const sameQuoteState = psqlSync(`SELECT
      (SELECT status FROM public.shipping_quotes WHERE id=${quote(sameQuote)}::uuid) || '|' ||
      (SELECT count(*) FROM public.orders WHERE shipping_quote_id=${quote(sameQuote)}::uuid)::text || '|' ||
      (SELECT count(*) FROM public.payments WHERE order_id IN (SELECT id FROM public.orders WHERE shipping_quote_id=${quote(sameQuote)}::uuid))::text;`,
    'same-quote verification').split(/\r?\n/).find((line) => line.startsWith('consumed|'));
    assert(sameQuoteState === 'consumed|1|1', `Quote consumption race produced an unexpected state: ${sameQuoteState}`);
    console.log('PASS concurrent same-quote consumption: one order/payment consumed the quote once.');

    const expiringQuote = randomUUID();
    quoteIds.push(expiringQuote);
    psqlSync(`UPDATE public.products SET stock=3 WHERE id=${quote(productId)}::uuid;`
      + createQuoteSql({
        quoteId: expiringQuote, userId, productId, rateId, address, items,
        expiresAt: new Date(Date.now() + 4000).toISOString(),
      }), 'expiring quote fixture setup');
    await runQuoteExpiryWhileLocked({
      quoteId: expiringQuote,
      userId,
      key: randomUUID(),
      request: { shippingQuoteId: expiringQuote, address, items },
    });
    const expiredOrderCount = psqlSync(`SELECT count(*)::text FROM public.orders WHERE shipping_quote_id=${quote(expiringQuote)}::uuid;`,
      'expired-quote no-order verification').split(/\r?\n/).find((line) => /^\d+$/.test(line));
    assert(expiredOrderCount === '0', 'Expired-while-locked quote left an order.');
    console.log('PASS quote expired while waiting on row lock: rejected after lock release with no order.');
  } finally {
    const ids = quoteIds.map((id) => `${quote(id)}::uuid`).join(',');
    const cleanup = `BEGIN;
DELETE FROM public.payment_events WHERE order_id IN (SELECT id FROM public.orders WHERE user_id=${quote(userId)}::uuid);
DELETE FROM public.inventory_reservations WHERE order_id IN (SELECT id FROM public.orders WHERE user_id=${quote(userId)}::uuid);
DELETE FROM public.order_items WHERE order_id IN (SELECT id FROM public.orders WHERE user_id=${quote(userId)}::uuid);
DELETE FROM public.payment_attempts WHERE order_id IN (SELECT id FROM public.orders WHERE user_id=${quote(userId)}::uuid);
DELETE FROM public.payments WHERE order_id IN (SELECT id FROM public.orders WHERE user_id=${quote(userId)}::uuid);
UPDATE public.orders SET shipping_quote_id=NULL WHERE user_id=${quote(userId)}::uuid;
UPDATE public.shipping_quotes SET status='issued',consumed_order_id=NULL,consumed_at=NULL WHERE id IN (${ids});
DELETE FROM public.orders WHERE user_id=${quote(userId)}::uuid;
DELETE FROM public.shipping_quotes WHERE id IN (${ids});
DELETE FROM public.shipping_rates WHERE id=${quote(rateId)}::uuid;
DELETE FROM public.products WHERE id=${quote(productId)}::uuid;
DELETE FROM public.categories WHERE id=${quote(categoryId)}::uuid;
DELETE FROM auth.users WHERE id=${quote(userId)}::uuid;
COMMIT;`;
    psqlSync(cleanup, 'synthetic fixture cleanup');
  }
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
