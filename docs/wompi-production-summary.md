# Wompi Production - Resumen operativo

## Estado actual

- Alcance: preparacion para pagos reales, sin deploy ni cambios en Production/Wompi.
- E2E Sandbox completada y documentada en `docs/wompi-sandbox-e2e-summary.md`.
- Rama: `feature/pending-order-cancellation`.
- Merge shipping integracion: `fe7b9e1`.
- El alias `urban-sport-store-wompi-staging.vercel.app` apunta a un deployment Preview.
- URL Sandbox documentada: `https://urban-sport-store-wompi-staging.vercel.app/api/webhooks/wompi`.
- No se modificaron pedidos, pagos, intentos, eventos, reservas ni secretos reales.

## Bloqueos y decisiones pendientes

### 1. Prueba local corregida

La suite local Wompi se corrigio y ahora pasa 140/140.

- Archivo: `api/test/orders-payment-session.test.ts`.
- Prueba: `creates a sandbox link for the authenticated owner and returns only checkout details`.
- Resultado: la implementación envia `reference` con la referencia interna del intento, como parte de la correlacion.
- Correccion: el test ahora acepta ese campo contractual y sigue verificando que no se expongan `sku` ni otros datos internos del cliente.
- Estado: test-only corregido; no afecta datos ni staging existentes.

### 2. Decision pendiente: modelo de acceso Production

La configuracion actual exige `WOMPI_PAYMENT_SESSIONS_ALLOWED_USER_ID` en Production.

Decision pendiente antes de habilitar pagos reales:

- Opcion piloto: mantener la allowlist y asignar UUIDs/usuarios aprobados mientras se valida el flujo real.
- Opcion lanzamiento general: hacer opcional la allowlist en Production para permitir pagos de clientes activos sin restringir por UUID.
- Criterios recomendados: volumen inicial, soporte antifraude, gobierno de cuentas, riesgo operativo y capacidad de cancelacion/reembolso.

Esta decision no debe tomarse ni aplicarse sin aprobacion expresa.

### 3. Credenciales y webhook reales

Faltan en este workspace, por seguridad:

- credenciales Production `pub_prod_` y `prv_prod_`;
- secreto `prod_events_`;
- URL publica Production exacta;
- origen allowlist Production exacto;
- registro real del webhook Production en Wompi;
- confirmacion externa de la cuenta y ambiente Wompi usados.

## Cambios necesarios en codigo

### Sin cambios funcionales demostrados como obligatorios

La implementacion ya contiene:

- creacion de Payment Link con referencia interna, monto fijo COP y uso unico;
- consulta oficial `GET /v1/transactions/{id}` en el retorno autenticado;
- validacion de ID, Payment Link, importe y moneda;
- webhook firmado con checksum, timestamp y secreto por ambiente;
- reconciliacion idempotente;
- cancelacion que desactiva el link y verifica transacciones terminales;
- observabilidad por etapas de cancelacion y pagination parser.

### Cambio preparatorio recomendado

- Mantener la prueba corregida de `reference` en `api/test/orders-payment-session.test.ts` como cobertura contractual.
- Definir el modelo Production de `WOMPI_PAYMENT_SESSIONS_ALLOWED_USER_ID` antes de activar pagos generales.

### No se requiere

- `prod_integrity_` para el flujo actual de Payment Links alojado.
- firma de integridad en la solicitud de Payment Link.
- cambios en las tablas, RPC ni historial de pagos para el lanzamiento inicial.

## Variables de entorno requeridas

### Staging/Preview - existentes

- `WOMPI_ENVIRONMENT=sandbox`
- `WOMPI_API_BASE_URL=https://sandbox.wompi.co/v1`
- `WOMPI_PUBLIC_KEY`
- `WOMPI_PRIVATE_KEY`
- `WOMPI_SANDBOX_EVENTS_SECRET`
- `WOMPI_SANDBOX_RETURN_URL`
- `WOMPI_SANDBOX_RETURN_ORIGINS`
- `WOMPI_PAYMENT_SESSIONS_ENABLED=true` solo cuando se autorice una prueba Sandbox
- `WOMPI_PAYMENT_SESSIONS_ALLOWED_USER_ID` para limitar Sandbox si se requiere

### Production - crear solo con aprobacion

- `VERCEL_ENV=production` y modo `WOMPI_ENVIRONMENT=production`
- `WOMPI_API_BASE_URL_PRODUCTION=https://production.wompi.co/v1`
- `WOMPI_PUBLIC_KEY_PRODUCTION` (`pub_prod_`)
- `WOMPI_PRIVATE_KEY_PRODUCTION` (`prv_prod_`)
- `WOMPI_EVENTS_KEY_PRODUCTION` (`prod_events_`)
- `WOMPI_RETURN_URL_PRODUCTION=https://<host-production>/checkout/return`
- `WOMPI_RETURN_ORIGINS_PRODUCTION=https://<host-production>`
- `WOMPI_PAYMENT_SESSIONS_ENABLED=true|false`, activado por etapa
- `WOMPI_PAYMENT_SESSIONS_ALLOWED_USER_ID`, solo si se mantiene el modelo piloto por UUID
- `SUPABASE_URL_PRODUCTION`
- `SUPABASE_ANON_KEY`
- `SUPABASE_SERVICE_ROLE_KEY`, solo server-side

Todas las llaves privadas y secretos deben ser server-side. No versionar archivos `.env`, keys, logs o bodies Wompi completos.

## Puntos de integracion

- Creacion de pedido: `POST /api/orders` valida quote, total, reserva y subtotal.
- Creacion de Payment Link: `handlePaymentSession` usa `/v1/payment_links` y RPC de claim.
- Retorno: `handleWompiPaymentReturn` consulta `/v1/transactions/{id}` y reconcilia por Payment Link.
- Webhook: `api/webhooks/wompi.ts` verifica firma, ambiente, timestamp, evento y correlacion oficial.
- Cancelacion: `handleOrderCancellation` desactiva el link, escanea transacciones y liberacion de reserva.
- Runtime: `lib/api-helpers/runtime-config.ts` separa Sandbox/Production y valida hosts/prefijos.

## Plan de deploy a Production

No ejecutar sin aprobacion expresa.

1. Congelar alcance y confirmar rama/commit a desplegar.
2. Decidir el modelo de allowlist Production y mantener cubierta la referencia contractual.
3. Ejecutar unit/integration tests y typecheck local.
4. Validar variables Production en Vercel sin mostrar secretos.
5. Confirmar URL Production HTTPS y origin allowlist.
6. Crear/confirmar webhook Production en Wompi apuntando a `/api/webhooks/wompi`.
7. Construir desde snapshot allowlist, excluir tests, docs, `.env`, `.claude` y secretos.
8. Desplegar Preview/Production segun el procedimiento aprobado y dejar alias estable sin cambiar hasta verificar Ready.
9. Verificar health, rutas API, webhook sin firma y runtime logs.
10. Reasignar el alias Production solo despues de validacion y aprobacion.
11. Mantener `WOMPI_PAYMENT_SESSIONS_ENABLED=false` hasta que el smoke test este listo.
12. Activar pagos de forma controlada y crear solo una transaccion real minima aprobada.

## Plan de validacion post-deploy

- Deployment Vercel en estado `Ready`.
- Alias Production apunta al deployment aprobado.
- `/api/health` responde 200.
- Configuracion rechaza hosts/llaves equivocadas y no expone secretos.
- POST webhook sin firma devuelve `401/signature_missing`.
- Webhook firmado real crea `applied` o ruta de reintento idempotente.
- Creacion de Pedido/Payment Link conserva importe COP y reserva activa.
- Retorno autenticado no duplica cobro ni transaccion.
- Pago aprobado consume reserva y marca pago/aprobacion correctamente.
- Evento duplicado devuelve `duplicate` sin doble efecto.
- Monto o moneda incorrectos quedan `stale/review_required` segun la RPC.
- Cancelacion solo libera un pedido pendiente con evidencia Wompi terminal.

## E2E minimo Production

Solo con aprobacion expresa y preferiblemente en horas controladas:

1. Usuario real o cliente autorizado con importe minimo decidido.
2. Producto real o compra controlada sin datos de tarjeta reales almacenados.
3. Crear pedido pendiente y reserva.
4. Crear Payment Link y completar una transaccion real minima.
5. Confirmar webhook aplicado y reintento idempotente.
6. Confirmar retorno, pago, intento y reserva.
7. Cancelar una reserva sintética pendiente separada si se requiere el caso.
8. Registrar evidencias sanitizadas sin IDs sensibles innecesarios ni secretos.

No usar fixtures Sandbox ni pedidos existentes como parte de la prueba real.

## Riesgos

- Alta: activar pagos para todos sin decidir la allowlist Production.
- Alta: registrar/usar el webhook Sandbox con un ambiente Production.
- Alta: credenciales privadas o service-role expuestas en frontend/logs.
- Media: alias apuntando a Preview durante el lanzamiento.
- Media: contrato de paginacion Wompi y retry si cambia el proveedor.
- Media: una fila remota o migracion pendiente en Supabase impide continuidad; no ejecutar migration up ni db push.
- Baja/controlada: cambios futuros en el contrato de `reference` de Wompi o en la forma de correlacion.

## Cierre para produccion

Este documento deja el plan listo, pero no autoriza deploy, cambio de variables, modificación de Wompi ni E2E real.
