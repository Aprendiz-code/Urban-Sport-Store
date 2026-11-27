# API de UrbanSport Store

## Runtime actual

`api/` contiene funciones serverless TypeScript para Vercel. Usan los helpers de `lib/api-helpers/` y el cliente de Supabase; no hay un servidor Node persistente, Prisma, seed de usuarios ni documentación Swagger implementados en este paquete.

Rutas administrativas existentes:

- `GET/POST /api/admin/products`
- `PATCH/DELETE /api/admin/products/:productId` (PATCH con `{ "is_active": boolean }` cambia solo la disponibilidad; DELETE archiva con `is_active = false`, conserva fila e imágenes y no depende de tablas de pedidos. Responde `200` con `archived: true` y `audit_status: "recorded"` o `"pending"`.)
- `GET/POST /api/admin/categories`
- `GET/PATCH/DELETE /api/admin/categories/:categoryId` (DELETE desactiva)
- `GET/PATCH /api/admin/home-content`
- `GET /api/admin/audit`
- `GET/POST/PATCH /api/shipping/rates` (solo `OWNER`, permiso `settings.manage`; PATCH incluye `rateId`; altas/cambios quedan auditados por RPC)

Envíos y pedidos:

- `POST /api/shipping/quotes` (requiere sesión; cotiza solo con una tarifa local vigente y metadatos logísticos completos)
- `POST /api/orders` requiere `shippingQuoteId`; el backend calcula el subtotal, valida la cotización y persiste el total con envío antes de conservar la reserva de inventario.

Cada handler valida el access token de Supabase y consulta `public.profiles` desde el servidor. El permiso RBAC se deriva de `profiles.role` y requiere `profiles.is_active = true`; `app_metadata` y `user_metadata` no autorizan operaciones. La asignación de roles desde el panel no existe.

Pedidos y pagos Wompi usan `POST /api/orders`, `POST /api/orders/:id/payment-session`, `POST /api/orders/:id/payment-status` y el webhook HTTPS `POST /api/webhooks/wompi`. La sesión de pago queda deshabilitada salvo que `WOMPI_PAYMENT_SESSIONS_ENABLED=true`.

## Variables de entorno

Las funciones Vercel requieren `SUPABASE_URL`, `SUPABASE_ANON_KEY` y `SUPABASE_SERVICE_ROLE_KEY`. La service-role key es exclusivamente de servidor y nunca debe tener prefijo `VITE_`. Los nombres y placeholders están en `api/.env.example`; no hay credenciales demo.

Variables a crear en Vercel (todos los secretos solo server-side; no crear `.env` versionados):

**Sandbox/Preview**

- `WOMPI_ENVIRONMENT=sandbox`
- `WOMPI_API_BASE_URL=https://sandbox.wompi.co/v1`
- `WOMPI_PUBLIC_KEY` (`pub_test_`)
- `WOMPI_PRIVATE_KEY` (`prv_test_`)
- `WOMPI_SANDBOX_EVENTS_SECRET` (`test_events_`)
- `WOMPI_SANDBOX_RETURN_URL` y `WOMPI_SANDBOX_RETURN_ORIGINS` (host HTTPS exacto de Preview)
- `WOMPI_PAYMENT_SESSIONS_ENABLED=true` solo durante una prueba Sandbox aprobada

**Production**

- `WOMPI_ENVIRONMENT=production`
- `WOMPI_API_BASE_URL_PRODUCTION=https://production.wompi.co/v1`
- `WOMPI_PUBLIC_KEY_PRODUCTION` (`pub_prod_`)
- `WOMPI_PRIVATE_KEY_PRODUCTION` (`prv_prod_`)
- `WOMPI_EVENTS_KEY_PRODUCTION` (`prod_events_`)
- `WOMPI_RETURN_URL_PRODUCTION` y `WOMPI_RETURN_ORIGINS_PRODUCTION` (host público HTTPS exacto)
- `WOMPI_PAYMENT_SESSIONS_ALLOWED_USER_ID` (UUID único autorizado)
- `WOMPI_PAYMENT_SESSIONS_ENABLED` (no crear/activar hasta autorización independiente)

La creación actual sigue el flujo oficial `POST /v1/payment_links` con monto fijo, COP y uso único; Wompi crea la transacción cuando el cliente completa el checkout alojado. `signature:integrity` no se usa en este flujo. Solo un flujo Widget/Web Checkout que lo requiera necesita un secreto `prod_integrity_`/`test_integrity_` para firmar importe y referencia; no está implementado aquí.

El retorno autenticado consulta `GET /v1/transactions/{id}` con llave privada, verifica el Payment Link/importe/moneda y reconcilia idempotentemente. El webhook HTTPS independiente verifica `signature.properties`, `timestamp` y el secreto de eventos del ambiente antes de consultar/reconciliar. No se han configurado variables ni webhooks desde este cambio.

La creación actual sigue el flujo oficial `POST /v1/payment_links` con monto fijo, COP y uso único. Wompi crea la transacción cuando el cliente completa el checkout alojado. La firma de integridad es para los flujos Widget/Web Checkout que la requieren; no se envía al crear un Payment Link. `POST /api/orders/:id/payment-status` no confía en parámetros de estado del navegador: consulta `GET /v1/transactions/{id}` con llave privada, verifica importe/moneda y reconcilia el Payment Link/pedido de forma idempotente. El webhook verifica `signature.properties`, `timestamp`, `prod_events_`/`test_events_` y vuelve a consultar la transacción.

Configura en cada ambiente una URL HTTPS propia para `POST /api/webhooks/wompi`. Las llaves y el secreto de eventos deben ser independientes entre Sandbox y Production. `WOMPI_PAYMENT_SESSIONS_ENABLED` debe permanecer ausente o `false` hasta completar pruebas Sandbox y una autorización separada para activar pagos.

El proyecto remoto está activo. La migración `20261002160428_secure_current_runtime_access` habilita RLS y permisos mínimos para las tablas actuales sin eliminar datos. La CLI local aún necesita autenticación; no ejecutes `supabase db push` hasta reconciliar el historial porque hay una migración remota `remote_schema` sin archivo local y migraciones duplicadas/legacy.

## Scripts

- `npm run lint`
- `npm run typecheck`
- `npm run build`
- `npm test`

Vitest carga `api/test/`. Los E2E del storefront están en `e2e/` y requieren servicios y credenciales dedicados; no los ejecutes contra datos de producción.
