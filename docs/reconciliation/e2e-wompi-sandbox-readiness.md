# Preflight E2E Wompi Sandbox

## Webhook

La ruta Vercel es `POST /api/webhooks/wompi`, implementada por `api/webhooks/wompi.ts`. El handler obtiene el modo de `WOMPI_ENVIRONMENT`; en Preview debe ser `sandbox` y el secreto de firma debe venir de `WOMPI_SANDBOX_EVENTS_SECRET` (prefijo `test_events_`) o del fallback de Sandbox `WOMPI_EVENTS_SECRET`. La firma SHA-256 se calcula con el orden dinámico de `signature.properties`, `timestamp` y el secreto, y se compara en tiempo constante. Un checksum invalido devuelve `401` antes de llamar Wompi o Supabase. El test local `api/test/wompi-webhook.test.ts` confirma ese resultado; no sustituye un webhook real.

Wompi no permite configurar la URL de eventos por el API público documentado; se configura en el Dashboard de Comercios y debe seleccionarse Sandbox. La URL para el deployment Preview actual es:

```text
https://urban-sport-store-wompi-staging-qnmolzk6u.vercel.app/api/webhooks/wompi
```

La deployment actual está protegida con Vercel Authentication. El webhook de Wompi no envía headers arbitrarios de Vercel, por lo que un secreto temporal de Protection Bypass debe agregarse a la URL desde el Dashboard por el responsable. No incluir el valor del bypass en logs, código, commits o este documento. Tras desplegar una nueva URL, hay que actualizar el destino del webhook antes de probar.

## Fixtures

`supabase-staging/supabase/tests/e2e_wompi_fixtures_setup.sql` crea únicamente filas sintéticas `e2e_`: categoría, producto activo con los seis metadatos de envío, tarifa local Coordinadora y contenido `homepage`. Se detiene si encuentra IDs/slug SKU reservados o una fila homepage existente; no sustituye datos de tienda.

`supabase-staging/supabase/tests/e2e_wompi_fixtures_cleanup.sql` elimina el contenido homepage y, si no hay referencias, borra tarifa/auditoría, producto y categoría. Si un pedido o cotización ya los referencia, los desactiva y conserva el historial relacional. Las órdenes, pagos, intentos y eventos son históricos y las migraciones los hacen inmutables/no borrables; no se deshabilitarán triggers ni se borrarán para forzar un conteo cero. Una prueba que cree pedidos deja un registro histórico sintético `e2e_` que debe documentarse.

## Paridad de `shipping_quotes.rate_id`

La consulta read-only a producción y staging confirmó que la única diferencia de `shipping_quotes` era la nulabilidad de `rate_id`: producción permite NULL y staging lo declaraba NOT NULL. La FK `shipping_quotes_rate_id_fkey` (RESTRICT), checks e índices coinciden. La migración forward-only `20261207231759_shipping_quotes_rate_id_nullable_parity.sql` quitó solo NOT NULL en staging y fue registrada; el test `shipping_quotes_rate_id_nullable.test.sql` insertó un quote `issued` con `rate_id NULL` y revirtió todo con ROLLBACK. No hubo cambio de filas productivas ni alteración de FK/checks/índices.

La fila de fixture tarifario existe, pero el handler actual `lib/api-helpers/shipping/quotes.ts` persiste `rate_id: null` porque calcula con `shipping-tariff-service.ts`. El test SQL demuestra que la base ya acepta ese contrato. No se ha hecho una petición autenticada de cotización al Preview, por lo que la validación del flujo HTTP sigue pendiente.

Además, el API `/api/home` usa `.single()` y devuelve 500 cuando falta la fila `homepage`; el fixture la proporciona. Staging parte con cero categorías/productos/tarifas y un solo perfil CUSTOMER activo; el E2E requiere un usuario de prueba autenticado y permitido por `WOMPI_PAYMENT_SESSIONS_ALLOWED_USER_ID`.

## Matriz de evidencia

| Caso | Evidencia esperada |
|---|---|
| Firma invalida | HTTP 401 y cero llamadas a proveedor/RPC; cubierto localmente, falta la petición al Preview protegido. |
| Pago aprobado | Transacción Sandbox y evento firmado correlacionan link, referencia, importe COP, intento y pedido; el pedido queda pagado. |
| Webhook duplicado | Segunda entrega devuelve 200 con resultado `duplicate`; no repite consumo de inventario. |
| Importe/moneda discordantes | HTTP 422/4xx, sin cambio de pedido/pago/inventario. |
| Payment Link activo | Cancelación lo desactiva y verifica estado; resultado solo se acepta tras confirmar transacciones terminales. |
| Payment Link desconocido | La cancelación falla cerrada; no libera reserva. |
| Evento tardío | Se registra `review_required`/`payment_review`; no consume inventario liberado. |
| Cleanup | Se desactivan/borran solo filas fixture sin referencias; historial de pedido/pago no se elimina. |

No ejecutar E2E con cobro real, llaves Production ni webhook Production. La prueba externa queda pendiente de confirmación de la URL Sandbox registrada en Wompi, una sesión autenticada de usuario de prueba y acceso protegido al Preview. `rate_id` ya está reconciliado en staging.