# Matriz local de consumidores, permisos y ledger Wompi

**Estado:** evidencia y propuesta local; NO APROBADA / NO EJECUTAR. Basada en búsquedas y lecturas locales y en el snapshot read-only de catálogos de producción del 2026-11-18. No se consultó de nuevo producción ni se leyeron filas de negocio.

## Consumidores locales

| Zona | Uso observado | Acceso actual/propuesto |
|---|---|---|
| Cliente/checkout | Lee `orders` mediante las APIs; muestra `payment_status` de `orders`. `src/lib/order-service.ts` solicita `/shipping/quotes`. | Mantener la lectura de pedidos/autorización propia. No necesita lectura directa de `payments` ni `payment_attempts`. |
| Administración | `api/admin/dashboard.ts` selecciona `payment_status` de `orders`; no se encontró consulta directa de las tablas de pagos en componentes/API administrativa. | Mantener los campos de pedido necesarios. No dar acceso a intentos/tokens para el dashboard. |
| Backend de pedidos/pagos | Llama a RPC server-side como `claim_payment_session`, `lookup_payment_link_session`, `complete_payment_session_with_provider_session` y las RPC de conciliación. | Conservar `EXECUTE` solo para `service_role`. Las RPC existentes son `SECURITY DEFINER` y propiedad de `postgres`; el `SELECT` directo de la aplicación a las tablas no se observó. |
| Cotizaciones/tarifas | `api/shipping/quotes.ts` inserta directamente en `shipping_quotes`; `api/shipping/rates.ts` llama `admin_upsert_coordinadora_shipping_rate`. | La cotización requiere un camino de escritura server-only. Preferir una RPC acotada; no grant `ALL` ni `INSERT/UPDATE/DELETE` amplio. La RPC de tarifas no está en producción. |
| Scripts/tests | `scripts/wompi-session-concurrency.test.mjs` inserta y luego borra fixtures de pagos/intentos; `scripts/create-pending-order-concurrency.test.mjs` tiene limpieza con `DELETE`. Tests SQL también manipulan tablas. | No ejecutar contra producción ni con credenciales/config de producción. Solo fixtures sintéticos en una base desechable; los tests no son consumidores del runtime. |

La búsqueda no encontró `.from('payments')` ni `.from('payment_attempts')` en runtime de `src`, `api`, `lib` o `server`. La referencia al dashboard de pagos es una columna de `orders`. Los RPCs sí operan las tablas internamente. La ausencia de una referencia local no demuestra que no existan herramientas operativas externas.

## Privilegios observados en el snapshot de producción

`payments`: ACL de tabla `authenticated=r` y `service_role=r`; no `anon`. RLS habilitado, no forzado. Política `SELECT` de `authenticated` restringe filas a pedidos propios.  
`payment_attempts`: ACL de tabla `authenticated=r` y `service_role=r`; no `anon`. RLS habilitado, no forzado. Política `SELECT` restringe filas a pedidos propios. `service_role` tiene `BYPASSRLS`.

| Rol | `payments` columnas legibles | `payment_attempts` columnas legibles | RLS/resultado |
|---|---|---|---|
| `anon` | Ninguna: sin `SELECT` efectivo. | Ninguna: sin `SELECT` efectivo. | Sin política de lectura observada. |
| `authenticated` | `id`, `order_id`, `payment_provider`, `status`, `amount`, `currency`, `created_at`. | `id`, `order_id`, `payment_id`, `reference`, `attempt_number`, `status`, `transaction_id`, `expected_amount`, `currency`, `session_state`, `session_claim_token`, `session_claim_expires_at`, `checkout_url`, `checkout_expires_at`, `session_created_at`, `session_error_code`, `created_at`, `updated_at`, `provider_session_id`, `provider_session_type`, `provider_session_expires_at`. | `SELECT` a nivel de tabla habilita todas esas columnas; RLS limita filas a pedidos propios. |
| `service_role` | Las siete columnas listadas. | Todas las columnas listadas para `authenticated`. | `SELECT` efectivo; no se observó `INSERT/UPDATE/DELETE` efectivo en estas dos tablas. Tiene `BYPASSRLS`. |

La migración local candidata [20261021000200](../supabase/migrations/20261021000200_production_payment_shipping_tables.sql) concede `SELECT` de tabla a `authenticated`. La migración local de sesiones agrega `provider_session_id`, `provider_session_type` y `provider_session_expires_at`; el grant de tabla también cubre columnas añadidas después. La variante `validation-v2` concede además `session_claim_token` por columna a `anon` y `authenticated`; no se adopta esa variante.

La exposición de columnas internas está confirmada; la explotabilidad de `session_claim_token` para invocar acciones no está demostrada. La recomendación es cerrar el acceso innecesario, no afirmar una vulnerabilidad de toma de control.

## Permisos propuestos

| Objeto/operación | Propuesta mínima | Consumidor que lo necesita |
|---|---|---|
| `payments` / `payment_attempts` para `anon` y `authenticated` | Sin `SELECT` de tabla ni por columna. RLS no sustituye la revocación de privilegio. Mantener los accesos a `orders` que exija el flujo autenticado. | Ningún lector directo del runtime fue encontrado. El cliente recibe estado desde pedidos/API. |
| Tablas de pagos para `service_role` | Conservar `EXECUTE` únicamente en RPC de servidor aprobadas. No ampliar grants de escritura. Revisar si el `SELECT` directo actual es necesario antes de retirarlo; no hay lector runtime encontrado, pero pueden existir operaciones externas no inventariadas. | Backend confiable y RPC `SECURITY DEFINER`; no el navegador. |
| `shipping_quotes` | No conceder DML general. RPC de persistencia server-only y limitada a insertar snapshots válidos, si se conserva el cotizador local. | `api/shipping/quotes.ts`. |
| `shipping_rates` | Lectura backend para calcular tarifas; escritura solo por RPC administrativa con actor/permisos/auditoría verificados. | `api/shipping/rates.ts` y `AdminShippingRates`, mientras no se retiren explícitamente. |
| RPCs Wompi/pedidos | Revocar `EXECUTE` a `PUBLIC`, `anon`, `authenticated`; conceder solo a `service_role`, con `SECURITY DEFINER` controlada y `search_path` fijo. | Handlers backend. |

**Recuperación ante consumidor roto:** no restaurar el grant global. Identificar endpoint/consulta y cambiarlo a `orders`/API existente, una proyección autorizada o grants mínimos a columnas no sensibles bajo RLS. Cualquier grant temporal requiere aprobación, caducidad y prueba de retirada; nunca incluir `session_claim_token` ni `provider_session_*`.

## RPC local y producción

| RPC esperada | Consumidor local | Estado en catálogo observado |
|---|---|---|
| `claim_payment_session(uuid, uuid, uuid)` | Sesión backend | Existe; `jsonb`; `EXECUTE` solo `service_role`. |
| `complete_payment_session(uuid, uuid, text, text, text, timestamptz)` | Fallback/compatibilidad backend | Existe; `jsonb`; solo `service_role`. |
| `complete_payment_session_with_provider_session(uuid, uuid, text, text, text, timestamptz, text, text, timestamptz)` | Sesión Payment Link | Existe; `jsonb`; solo `service_role`. |
| `lookup_payment_link_session(text, uuid, uuid)` | Webhook/retorno | Existe; `jsonb`; solo `service_role`. |
| `process_verified_wompi_event(text, text, text, text, text, text, numeric, text, timestamptz, text)` | Conciliación de eventos | Existe; `text`; solo `service_role`. |
| `process_verified_wompi_event_after_requote(text, text, text, text, text, text, numeric, text, timestamptz, text)` | Webhook | Existe; `text`; solo `service_role`. |
| `process_verified_wompi_event_by_provider_session(text, text, text, text, text, text, numeric, text, timestamptz, text, uuid, uuid)` | Retorno | Existe; `jsonb`; solo `service_role`. |
| `confirm_pending_order_requote(uuid, uuid, uuid, text, jsonb, jsonb, numeric, timestamptz)` | Re-cotización | Existe; `jsonb`; solo `service_role`. |
| `create_pending_order(uuid, uuid, jsonb)` | `POST /api/orders` | Existe; `jsonb`; solo `service_role`. |
| `cancel_pending_order(uuid)` | Dos rutas locales de cancelación | **Ausente** en el catálogo observado. |
| `admin_upsert_coordinadora_shipping_rate(uuid, uuid, jsonb)` | Editor local de tarifas | **Ausente** en el catálogo observado. |

La inspección previa comprobó firma, propietario, `SECURITY DEFINER`, `search_path` y ACL, no el cuerpo de las funciones. La semántica desplegada de funciones no se da por equivalente al SQL local.

## Versiones locales ausentes del ledger

| Versión local ausente | Función local | Evidencia del catálogo | Clasificación prudente |
|---|---|---|---|
| `20261019000000` — [pending_order_requote](../supabase/migrations/20261019000000_production_pending_order_requote.sql) | Define/redefine `confirm_pending_order_requote`, `claim_payment_session`, `complete_payment_session` y `process_verified_wompi_event_after_requote`. | Las firmas finales aparecen en producción; `20261021000300` está en ledger y vuelve a definir esas RPC en la cadena local. | **Superpuesta/supersedida para esas definiciones locales**, pero equivalencia integral de la versión y sus efectos no demostrada. No marcar aplicada. |
| `20261021000000` — [pending_payment_enum](../supabase/migrations/20261021000000_production_pending_payment_enum.sql) | Agrega estados a `order_status`. | El catálogo muestra `pending_payment`, `paid` y `payment_review`. | **Parcialmente representada**; etiquetas existentes no prueban cómo ni cuándo se agregaron ni equivalencia de la migración. |
| `20261021000100` — [pending_order_columns](../supabase/migrations/20261021000100_production_pending_order_columns.sql) | Agrega columnas de pedido y metadata logística de productos. | Varias columnas y restricciones están presentes; `orders.idempotency_key`, `request_hash` y `expires_at` son `NOT NULL`. | **Parcialmente representada**; hay que comparar todas las columnas/checks/FKs y distinguir cambios posteriores. |
| `20261021000200` — [payment_shipping_tables](../supabase/migrations/20261021000200_production_payment_shipping_tables.sql) | Crea pagos, intentos, eventos, reservas, cotizaciones/tarifas, políticas y permisos. | Esos objetos y varias restricciones/índices están en el catálogo. Los permisos efectivos de cotizaciones y pagos requieren atención; la versión local ejecuta `CREATE TABLE public.payments` aunque la base ya la tiene. | **Parcialmente representada; equivalencia no demostrada.** No volver a ejecutarla ni ocultar el conflicto con `IF NOT EXISTS`. |

Versiones `20261021000300`, `20261021221516`, `20261024000000` y `20261025233415` sí aparecen en el ledger; varias copias locales correspondientes están untracked. El ledger no registra un hash del contenido comparado aquí, así que el nombre/version no acredita igualdad byte a byte con los archivos del worktree.

## Divergencias de fuentes locales

- La cadena principal tiene candidatos untracked; no es una base canónica reproducible confirmada.
- `supabase-staging` contiene implementación de `cancel_pending_order` distinta y varias redefiniciones; sirve solo de contraste, no como copia para producción.
- `supabase-wompi-validation` y `validation-v2` tampoco se aceptan como canónicas sin demostrar completitud y equivalencia. `validation-v2` incluye grants a `session_claim_token`.
- Los tests SQL locales y scripts de concurrencia no se ejecutaron. Algunos crean y borran fixtures, por lo que no se deben apuntar a una base real.
