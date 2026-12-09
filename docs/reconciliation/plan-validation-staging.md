# Plan de validacion en staging

**Estado:** plan requerido antes de considerar una operacion en produccion. Las consultas de inventario actuales fueron read-only; las pruebas siguientes no se han ejecutado como parte de esta tarea.

## Precondiciones

- Confirmar aislamiento de DB, Auth, Storage y Vercel Preview respecto a produccion; usar solo usuarios y datos sinteticos.
- Resolver la divergencia del ledger de staging: 26 versiones remotas y 17 locales, con una version coincidente. No ejecutar `db push` ni aplicar automaticamente las 16 locales no registradas.
- Elegir y revisar una cadena de setup reproducible. Registrar commit y checksum. No usar scripts que escriban o borren fixtures sin verificar primero el destino.
- Mantener Wompi en Sandbox, secretos server-side separados y switch de sesiones apagado salvo una ventana de prueba aprobada.

## Tests SQL requeridos

1. **Ledger y esquema:** comparar funciones, columnas, constraints, indices, triggers, policies y grants esperados; confirmar explicitamente los cuatro gaps de produccion y el estado de objetos `20261124171150` sin basarse solo en existencia del nombre.
2. **Permisos efectivos:** probar `has_table_privilege`, `has_any_column_privilege` y `has_function_privilege` para `anon`, `authenticated` y `service_role`. `anon` no debe leer `orders`; clientes no deben leer `payments`/`payment_attempts` ni llamar RPC privilegiadas. Backend solo recibe permisos minimos.
3. **RPC interna y wrapper:** demostrar que el wrapper autorizado funciona con su contexto real y que una llamada directa no autorizada a `create_pending_order_tariff` se rechaza; no debilitar permisos para hacer pasar el test.
4. **Cancelacion:** pedido pendiente propio cancela una sola vez; pedido ajeno/no existente y estados incompatibles no cambian datos; pago aprobado, intento activo, Payment Link utilizable o resultado desconocido impiden liberar reserva. Dos llamadas concurrentes producen una transicion y una sola liberacion.
5. **Tarifa:** admin activo puede crear/actualizar tarifa valida con auditoria; rol no autorizado, actor inactivo, payload invalido y vigencia conflictiva no cambian ni tarifa ni auditoria.
6. **Backfill:** medir exactamente los productos incompletos, aplicar fixture/control idempotente y comprobar no sobrescritura, conteos y query de cero incumplimientos. Probar por separado la constraint propuesta y su fallo ante cualquier fila invalida.
7. **Pagos e idempotencia:** pedido duplicado con misma clave produce resultado consistente; clave con payload/variante distinto se rechaza; webhook duplicado no repite pago/stock; aprobacion tardia queda en revision y no consume stock liberado.

## Pruebas E2E requeridas

- Checkout con usuario sintetico: cotizacion valida, pedido pendiente, reserva y redireccion al Payment Link de Sandbox. Ninguna clave privada, token o dato de tarjeta llega al navegador.
- Estados Wompi `APPROVED`, `DECLINED`, `PENDING`, cancelado/expirado, timeout y desconocido; verificar importe COP, moneda, pedido, intento y `payment_link_id` con consulta oficial server-side.
- Webhook firmado valido, checksum invalido, payload manipulado, duplicado, repetido y fuera de orden; solo el evento verificado actualiza el estado y la operacion es idempotente.
- Retorno de navegador manipulado o sin transaccion no marca pago. El backend consulta la transaccion oficial antes de conciliar.
- Cancelacion concurrente con aprobacion, enlace aun utilizable y pago tardio. Confirmar estado de revision y preservacion de pedidos, intentos, pagos, eventos y snapshots.
- Confirmar APIs admin de tarifa autorizadas/no autorizadas y que no existe DML directo desde cliente.

Las pruebas SQL deben correr en base desechable/restaurable; la E2E debe usar exclusivamente Wompi Sandbox y Preview aislado. Mocks no cuentan como evidencia E2E de proveedor.

## Criterios de aceptacion

- Ledger y cadena local tienen una explicacion/versionado reproducible; ninguna migracion historica se reaplica para compensar drift.
- Ningun rol anonimo puede leer pedidos; no hay acceso cliente a tokens o campos internos de pago; RPC privilegiadas solo son ejecutables por backend.
- Cancelacion y conciliacion son atomicas/idempotentes bajo concurrencia y no liberan inventario ante estado remoto incierto.
- Las RPC de tarifas validan actor y dejan auditoria consistente.
- Los 58 productos quedan clasificados; datos completos provienen de fuente aprobada y no existen activos incompletos antes de imponer `NOT NULL`.
- Flujos de checkout, webhook, retorno, reintento y errores pasan en Sandbox con evidencia de request/resultado sanitizada, sin valores de secretos.
- No hay cambios en produccion, no se usan credenciales/cobros reales y el switch de produccion permanece apagado.

Un fallo bloquea la promocion: corregir y repetir staging. Aun con todos los criterios cumplidos, la implementacion en produccion requiere autorizacion separada.