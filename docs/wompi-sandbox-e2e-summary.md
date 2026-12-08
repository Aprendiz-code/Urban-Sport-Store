# Wompi Sandbox E2E - Resumen para revision

## Alcance

- Ambiente: staging Supabase `iimhnkwbbpqidlzvrnaa` y Preview de Vercel.
- Alias: `urban-sport-store-wompi-staging.vercel.app`.
- El alias estable apunta a un deployment Preview. Habra que reasignarlo al deployment de produccion cuando corresponda.
- Ultimo deployment verificado: `dpl_BV3Xyfun7ZkUVEDkLiLkTG9qWokV`, status `Ready`.
- No se realizaron cambios ni escrituras en produccion.

## Caso 1: pago principal aprobado

Pedido: `7e016d9e-9c39-4004-b9c5-fcbf5b88fef6`

- Estado final: `paid` / `paid`.
- Importe: COP 108474.
- Intento: `approved`, transaccion Wompi registrada.
- Reserva: `consumed`.
- Payment event: `applied` y un evento posterior `stale` por conciliacion repetida.
- Resultado: pago real Sandbox aprobado y conciliacion exitosa. No se modifico durante el cleanup.

## Caso 2: evento anterior con reserva liberada

Pedido: `3f49437d-064c-4918-9a1a-0472b4bed870`

- Estado final: `payment_review` / pago aprobado.
- Intento: `approved`.
- Payment event: `review_required`.
- Reserva: `released`.
- Resultado: evidencia historica preservada sin correccion manual.

## Caso 3: cancelacion pendiente

Pedido: `1f9f86a4-087e-45fc-803e-fb4c2be59a1b`

- Precondition: `pending_payment`, pago pendiente y reserva `active`.
- Link Sandbox: `test_ATfydz`.
- `deactivate_link`: HTTP 200, sin error ni validacion fallida.
- `verify_link_before_scan`: HTTP 200, sin error ni validacion fallida.
- `list_transactions`: HTTP 200. La respuesta uso `meta.page`, `meta.page_size` y `meta.total_results`; el parser derivado fue valido.
- `verify_link_after_scan`: HTTP 200, sin error ni validacion fallida.
- Resultado final: pedido `cancelled`; pago e intento `voided`; reserva `released`; no hubo transaccion asociada.

## Verificacion de webhook

- URL registrada en Wompi Sandbox: `https://urban-sport-store-wompi-staging.vercel.app/api/webhooks/wompi`.
- POST sin firma probado: HTTP `401` con motivo `signature_missing`.
- Resultado: la firma falta y el webhook rechaza el evento antes de persistir datos. El alias publico y la ruta `/api/webhooks/wompi` quedaron verificados sin exponer secretos.

## Cleanup oficial

Ejecutado desde `supabase-staging/supabase/tests/e2e_wompi_fixtures_cleanup.sql`.

- Home fixture eliminada: 0 filas restantes.
- Categoria sintetica: 1 fila, inactiva.
- Producto sintetico: 1 fila, inactivo.
- Tarifa sintetica: 1 fila, inactiva.
- No se borraron pedidos, pagos, intentos, payment_events ni reservas.

## Conteos finales

- Pedidos: 3.
- Pagos: 3, uno por cada pedido.
- Intentos: 3, uno por pedido.
- Payment events: 3 en total para los casos evaluados.
- Reservas: 3, una por pedido.

Estados finales por tabla:

- Pagado principal: payment `approved`, attempt `approved`, reservation `consumed`, event `applied`/`stale`.
- Revision anterior: payment `approved`, attempt `approved`, reservation `released`, event `review_required`.
- Cancelado: payment `voided`, attempt `voided`, reservation `released`, sin transaccion.

## Commits locales

- `4e59fe4` - telemetria base.
- `6268749` - pagination_shape.
- `f99a9a7` - pagination_keys.
- `a406c8e` - parser por total_results/page_size.

## Pendiente antes de produccion

- Revisar este resumen y los logs de cancelacion.
- Confirmar que el plan de despliegue a produccion no reutilice fixtures ni datos Sandbox.
- Ejecutar solo despues de aprobacion expresa: despliegue, configuracion de entorno productivo y validacion de seguridad separada.
