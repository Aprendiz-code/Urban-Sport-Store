# Pending-order cancellation contract

Local review draft only. This contract does not apply or authorize a migration.
The SQL draft stays outside `supabase/migrations`: the Supabase CLI is absent,
so no migration version has been generated.

## Trust boundary

The HTTP backend authenticates the bearer token, requires an active profile,
loads the order, and compares `orders.user_id` with the authenticated user ID.
Only after those checks may it call `public.cancel_pending_order` with its
`service_role` client. The RPC accepts only `p_order_id`; a `p_user_id`
argument would not prove identity when the caller is `service_role`.

The database function therefore trusts the backend to enforce end-user
ownership. It independently restricts execution to `service_role`, but it
cannot distinguish the end user. A compromised or incorrectly implemented
backend could cancel any pending order.

## State and idempotency

Only `pending_payment` orders are cancellable. The RPC takes the existing
per-order advisory transaction lock and then locks the order row. A repeated
request returns a deterministic conflict (`55000`, mapped to HTTP 409), rather
than idempotent success. This preserves the existing endpoint behavior and
makes a stale or concurrent request visible to the caller.

## Reservations

The function changes only `active` reservations to `released`, while holding
the order lock. Repeated calls cannot release them again. It does not adjust
physical product stock. The response includes the number of reservations
released by the successful call.

## Payment Links, attempts, and late approval

Cancellation does not revoke a Payment Link; no verified revoke operation is
implemented in the local integration. A new session claim is rejected after
the order is cancelled. If provider creation was already in flight, the
existing completion flow records its provider session identifier and returns
`outcome_unknown` rather than exposing a ready checkout URL.

The cancellation leaves `payments`, `payment_attempts`, and the order's
`payment_status` unchanged because the provider has not confirmed a terminal
state. An approved event arriving after cancellation is reconciled as
`review_required`: the attempt and payment become approved, the order moves to
`payment_review`, and released reservations are not consumed. This does not
prevent a buyer from completing an already-issued external link; such a payment
needs manual review.

## Traceability limitation

The RPC result and the order/reservation state record the outcome. It does not
insert an `audit_logs` row: the service-role call has no verified end-user
actor, and the local migration history contains incompatible `actor_id`
nullability definitions. The function must not attribute the action to the
order owner or assume that a null actor is permitted.

Ownership is not testable inside this service-role-only RPC by design. The
backend handler's unit tests cover rejection of a foreign-owned order; SQL
tests cover the RPC's role boundary and database state transitions.

The rollbackable SQL regression checks both serial outcomes for session
creation/cancellation and approval/cancellation, and verifies the lock
protocol. It does not simulate two simultaneously blocked database sessions.
A true two-session interleaving has not been run; this workspace has no
Supabase CLI/local test runner, and the draft must not be applied yet.
