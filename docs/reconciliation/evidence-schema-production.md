# Evidencia de esquema y permisos de produccion

**Fecha de consolidacion:** 2026-12-07. Esta ficha resume la reconciliacion entregada y los snapshots de catalogo locales existentes; no es un volcado nuevo de produccion. No incluye filas de negocio ni secretos.

## Tablas observadas

El esquema reconciliado ya contiene el nucleo de pedidos, envios y pagos: `orders`, `order_items`, `products`, `product_variants`, `payments`, `payment_attempts`, `payment_events`, `inventory_reservations`, `shipping_quotes`, `shipping_rates` y `shipping_rate_audit`. El contexto de reconciliacion confirma que el esquema de pagos ya existe; por tanto, no es un objetivo de recreacion.

La evidencia historica de catalogo confirma tambien restricciones operativas en `orders`: `idempotency_key`, `request_hash` y `expires_at` son `NOT NULL`. La matriz Wompi registra constraints, indices y RLS para `payments` y `payment_attempts`; el cuerpo completo de cada objeto no debe inferirse solo por su presencia.

## Funciones y RPC

RPC presentes segun la inspeccion de firmas y la reconciliacion: `create_pending_order`, `claim_payment_session`, `complete_payment_session`, `complete_payment_session_with_provider_session`, `lookup_payment_link_session`, `process_verified_wompi_event`, `process_verified_wompi_event_after_requote`, `process_verified_wompi_event_by_provider_session` y `confirm_pending_order_requote`.

Gaps de catalogo confirmados:

- `cancel_pending_order(uuid)`: ausente.
- `admin_upsert_coordinadora_shipping_rate(uuid, uuid, jsonb)`: ausente.
- `create_pending_order_tariff`: no tiene `EXECUTE` efectivo para `service_role`; la reconciliacion la describe como rutina interna invocada por un wrapper.
- Los objetos de `20261124171150` (`order_items.size`, `order_items.color_name`, `orders.variant_snapshot_hash` y `create_pending_order_with_variant_snapshots`) no aparecen, aunque la version figura en el ledger remoto reportado.

La inspeccion previa verifico firmas, propietarios, `SECURITY DEFINER`, `search_path` y ACL de RPC seleccionadas; no inspecciono todos los cuerpos. No se afirma equivalencia del comportamiento desplegado con los SQL locales.

## Permisos y RLS observados

- `anon` tiene `SELECT` efectivo sobre `orders`. Es un gap de seguridad independiente de RLS: el acceso efectivo debe revocarse/restringirse y volver a probarse por rol.
- La matriz del snapshot de pagos registro `SELECT` de tabla para `authenticated` sobre `payments` y `payment_attempts`, limitado por RLS a pedidos propios. Como es permiso de tabla, la politica de filas no oculta columnas internas; el snapshot incluia campos de sesion/proveedor en `payment_attempts`.
- `service_role` tenia `SELECT` en ambas tablas de pagos y las RPC principales de pago estaban restringidas a ejecucion server-side en la evidencia revisada.
- La RPC interna `create_pending_order_tariff` no es invocable directamente por `service_role`; no conceder permisos por reflejo hasta comprobar `SECURITY INVOKER/DEFINER`, propiedad y cadena de llamadas del wrapper.

La matriz historica detalla columnas y ACL de pagos en [wompi-schema-permissions-matrix.md](../wompi-schema-permissions-matrix.md). Ese snapshot y la reconciliacion reciente son fuentes distintas; confirmar cualquier diferencia antes de una decision de despliegue.

## Limites

Los datos anteriores son metadatos de esquema/permisos, no lectura de pedidos, compradores, tokens, credenciales ni datos de pago. La ausencia de una RPC o columna es la observacion del catalogo reconciliado, no una instruccion para ejecutar el SQL recuperado. Revisar [gaps-functional.md](gaps-functional.md) y [plan-canonical-forward-only.md](plan-canonical-forward-only.md).