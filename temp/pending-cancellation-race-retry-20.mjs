import { execFileSync, spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';

const container = process.argv.includes('--container') ? process.argv[process.argv.indexOf('--container') + 1] : null;
if (!container) throw new Error('Missing --container');

function run(sql, label) {
  try {
    return execFileSync('docker', ['exec','-i',container,'psql','-X','-q','-A','-t','-v','ON_ERROR_STOP=1','-U','postgres','-d','postgres'], { input: sql, encoding:'utf8', windowsHide:true, timeout:15000 }).trim();
  } catch (error) {
    throw new Error(`${label}: ${error.stderr?.toString().trim() || error.message}`);
  }
}

function start(sql, label) {
  const child = spawn('docker', ['exec','-i',container,'psql','-X','-q','-A','-t','-v','ON_ERROR_STOP=1','-U','postgres','-d','postgres'], { windowsHide:true });
  let stdout='', stderr='';
  child.stdout.on('data', chunk => stdout += chunk.toString());
  child.stderr.on('data', chunk => stderr += chunk.toString());
  child.stdin.end(sql);
  const done = new Promise((resolve,reject) => {
    child.once('error', reject);
    child.once('close', code => resolve({code,stdout,stderr,label}));
  });
  return {child,done};
}

const q = v => `'${String(v).replaceAll("'", "''")}'`;
const category = randomUUID();
const product = randomUUID();
const user = randomUUID();
const claim = randomUUID();
const address = JSON.stringify({recipientName:'Race Buyer',addressLine1:'Synthetic 1',city:'Bogota',state:'Cundinamarca',postalCode:'110111',country:'CO'});
const orders = {cancelClaim:randomUUID(),approvalFirst:randomUUID(),cancelFirst:randomUUID(),blocking:randomUUID()};

run(`SET search_path=public,extensions,pg_catalog;
INSERT INTO auth.users(id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
VALUES (${q(user)},'authenticated','authenticated','race-${user}@example.invalid','',clock_timestamp(),'{}','{}',clock_timestamp(),clock_timestamp());
INSERT INTO public.profiles(id,role,is_active) VALUES (${q(user)},'CUSTOMER',true);
INSERT INTO public.categories(id,name,slug,is_active) VALUES (${q(category)},'Race category','race-${category}',true);
INSERT INTO public.products(id,category_id,name,slug,sku,brand,price,stock,is_active,shipping_weight_grams,shipping_length_cm,shipping_width_cm,shipping_height_cm,shipping_declared_value_cop,shipping_units_per_guide)
VALUES (${q(product)},${q(category)},'Race product','race-${product}','RACE-${product.slice(0,8)}','Synthetic',1000,20,true,1000,10,10,10,1000,1);
INSERT INTO public.orders(id,order_number,user_id,email,customer_name,status,payment_status,expires_at,currency,subtotal,discount_amount,shipping_amount,total,payment_provider,shipping_address,idempotency_key,request_hash)
SELECT o.id,'RACE-'||o.id::text,${q(user)},'race@example.invalid','Race Buyer','pending_payment','pending',clock_timestamp()+interval '1 hour','COP',1000,0,0,1000,'local',${q(address)}::jsonb,gen_random_uuid(),repeat('a',64)
FROM (VALUES (${q(orders.cancelClaim)}::uuid),(${q(orders.approvalFirst)}::uuid),(${q(orders.cancelFirst)}::uuid),(${q(orders.blocking)}::uuid)) o(id);
INSERT INTO public.inventory_reservations(order_id,product_id,quantity,status,expires_at)
SELECT id,${q(product)},1,'active',clock_timestamp()+interval '1 hour' FROM public.orders WHERE id IN (${q(orders.cancelClaim)}::uuid,${q(orders.approvalFirst)}::uuid,${q(orders.cancelFirst)}::uuid,${q(orders.blocking)}::uuid);
INSERT INTO public.payments(id,order_id,payment_provider,status,amount,currency)
SELECT gen_random_uuid(),id,'local','pending',1000,'COP' FROM public.orders WHERE id IN (${q(orders.cancelClaim)}::uuid,${q(orders.approvalFirst)}::uuid,${q(orders.cancelFirst)}::uuid,${q(orders.blocking)}::uuid);
INSERT INTO public.payment_attempts(order_id,payment_id,reference,attempt_number,status,expected_amount,currency)
SELECT o.id,p.id,'race-'||replace(o.id::text,'-',''),1,'pending',1000,'COP'
FROM public.orders o JOIN public.payments p ON p.order_id=o.id
WHERE o.id IN (${q(orders.approvalFirst)}::uuid,${q(orders.cancelFirst)}::uuid);`, 'race setup');

// 1: cancellation first, then session claim
run(`SET request.jwt.claims='{"role":"service_role"}'; SELECT public.cancel_pending_order(${q(orders.cancelClaim)}::uuid);`, 'cancel-before-claim cancel');
const claimAttempt = run(`SET request.jwt.claims='{"role":"service_role"}'; SELECT public.claim_payment_session(${q(orders.cancelClaim)}::uuid,${q(user)}::uuid,${q(claim)}::uuid);`, 'cancel-before-claim claim');
console.log(`CANCEL_BEFORE_CLAIM status=${claimAttempt.includes('conflict') ? 'PASS' : 'FAIL'}`);

// 2: approval first, then cancellation
const approvalFirstRef = 'race-' + orders.approvalFirst.replaceAll('-','');
run(`SET request.jwt.claims='{"role":"service_role"}'; SELECT public.process_verified_wompi_event(${q('a'.repeat(64))},NULL,${q(approvalFirstRef)},${q('race-first-tx-' + randomUUID())},'transaction.updated','approved',1000,'COP',clock_timestamp(),NULL);`, 'approval-before-cancel approval');
const cancelAfterApproval = run(`SET request.jwt.claims='{"role":"service_role"}'; SELECT public.cancel_pending_order(${q(orders.approvalFirst)}::uuid);`, 'approval-before-cancel cancel');
console.log(`APPROVAL_BEFORE_CANCEL status=${cancelAfterApproval.includes('conflict') ? 'PASS' : 'FAIL'}`);

// 3: cancellation first, then late approval
run(`SET request.jwt.claims='{"role":"service_role"}'; SELECT public.cancel_pending_order(${q(orders.cancelFirst)}::uuid);`, 'cancel-before-approval cancel');
const lateRef = 'race-' + orders.cancelFirst.replaceAll('-','');
const lateApproval = run(`SET request.jwt.claims='{"role":"service_role"}'; SELECT public.process_verified_wompi_event(${q('b'.repeat(64))},NULL,${q(lateRef)},${q('race-late-tx-' + randomUUID())},'transaction.updated','approved',1000,'COP',clock_timestamp(),NULL);`, 'cancel-before-approval event');
console.log(`CANCEL_BEFORE_APPROVAL status=${lateApproval.includes('review_required') ? 'PASS' : 'FAIL'}`);

// 4: real blocking confirmation
const holder = start(`SET application_name='retry20_lock_holder'; BEGIN; SELECT pg_advisory_xact_lock(pg_catalog.hashtextextended(${q(orders.blocking)},120120)); SELECT pg_sleep(3); COMMIT;`, 'blocking holder');
await new Promise(resolve => setTimeout(resolve,300));
const blocked = start(`SET application_name='retry20_cancel_blocked'; SET request.jwt.claims='{"role":"service_role"}'; SELECT pg_catalog.pg_sleep(0.01); SELECT public.cancel_pending_order(${q(orders.blocking)}::uuid);`, 'blocking cancel');
let evidence = [];
for (let i=0;i<40;i++) {
  const result = run(`SELECT coalesce(array_to_string(pg_catalog.pg_blocking_pids(pid),','),'') FROM pg_catalog.pg_stat_activity WHERE application_name='retry20_cancel_blocked';`, 'pg_blocking_pids poll');
  const trimmed = result.trim();
  if (trimmed && trimmed !== '') { evidence.push(trimmed); break; }
  await new Promise(resolve => setTimeout(resolve,75));
}
const blockedResult = await blocked.done;
const holderResult = await holder.done;
console.log(`PG_BLOCKING_PIDS evidence=${evidence.length ? evidence.join('|') : 'NONE'}`);
console.log(`BLOCKING_CONFIRMATION status=${evidence.length && blockedResult.code===0 ? 'PASS' : 'FAIL'}`);

const final = run(`SELECT jsonb_build_object(
'orders', (SELECT jsonb_agg(jsonb_build_object('id',id,'status',status,'payment_status',payment_status)) FROM public.orders WHERE id IN (${q(orders.cancelClaim)}::uuid,${q(orders.approvalFirst)}::uuid,${q(orders.cancelFirst)}::uuid,${q(orders.blocking)}::uuid))),
'reservations',(SELECT jsonb_agg(jsonb_build_object('order_id',order_id,'status',status,'quantity',quantity)) FROM public.inventory_reservations WHERE order_id IN (${q(orders.cancelClaim)}::uuid,${q(orders.approvalFirst)}::uuid,${q(orders.cancelFirst)}::uuid,${q(orders.blocking)}::uuid))),
'stock',(SELECT jsonb_agg(jsonb_build_object('id',id,'stock',stock)) FROM public.products WHERE id=${q(product)}::uuid),
'payments',(SELECT jsonb_agg(jsonb_build_object('order_id',order_id,'status',status,'payment_provider',payment_provider)) FROM public.payments WHERE order_id IN (${q(orders.cancelClaim)}::uuid,${q(orders.approvalFirst)}::uuid,${q(orders.cancelFirst)}::uuid,${q(orders.blocking)}::uuid))),
'events',(SELECT count(*) FROM public.payment_events));`, 'final state');
console.log(`FINAL_STATE ${final}`);
