# Plan de pruebas aisladas Wompi y permisos

**Estado:** plan y resultados esperados; NO APROBADO / NO EJECUTADO. No contiene conexión, credenciales ni datos reales. Las pruebas deben usar una base PostgreSQL desechable y fixtures sintéticos.

## Fase 0: preparar un destino seguro

1. Crear/seleccionar un proyecto de prueba desechable, sin datos ni secretos de Production.
2. No usar la conexión de producción ni scripts de concurrencia existentes que puedan insertar/borrar datos.
3. Antes de cargar esquema, resolver la cadena de migrations: el ledger observado tiene versiones ausentes mientras existen objetos relacionados, y la secuencia local tiene dependencias/conflictos. No ejecutar automáticamente `supabase/migrations/` hasta definir una cadena canónica.
4. Registrar el commit y checksum del fixture aprobado; conservar el log de setup. No ejecutar `migration repair`, no alterar ledger de producción.

## Matriz de pruebas de esquema y permisos

| ID | Escenario aislado | Actor/rol | Resultado esperado |
|---|---|---|---|
| S1 | Verificar presencia, argumentos, tipos de retorno, dueño, `SECURITY DEFINER`, `search_path` y ACL de cada RPC de la matriz. | Catálogo de prueba | Las firmas coinciden con los handlers elegidos; no hay overloads ambiguos; las funciones internas no son ejecutables por `PUBLIC`, `anon` o `authenticated`. |
| S2 | Intentar leer `payments` y `payment_attempts` sin sesión. | `anon` | Denegación por privilegio. No se devuelven columnas ni filas. |
| S3 | Intentar leer pagos/intentos propios y ajenos, incluyendo columnas internas. | `authenticated`, JWT de usuario sintético | No hay `SELECT` directo de tablas ni por columna. Ninguna lectura puede obtener `session_claim_token`, `session_claim_expires_at`, `provider_session_id`, `provider_session_type` o `provider_session_expires_at`. |
| S4 | Leer el pedido propio y su estado por el camino autorizado existente. | `authenticated`, usuario sintético dueño | `orders.status` y `orders.payment_status` están disponibles según el contrato; pedido de otro usuario es 404/0 filas por RLS/API. |
| S5 | Invocar RPC de pago directamente como cliente. | `anon` y `authenticated` | Denegación de `EXECUTE`. |
| S6 | Invocar RPC aprobada desde backend. | `service_role` | Solo `EXECUTE` permitido para la función correspondiente; sin `INSERT/UPDATE/DELETE` directo no aprobado en pagos/intentos. El rol de servicio no se usa en el cliente. |
| S7 | Persistir una cotización válida del usuario autenticado. | API de prueba → RPC de servidor | Una fila con snapshots inmutables, COP, usuario, tarifa, importe y expiración coherentes; una sola persistencia por solicitud. Sin grant amplio de tabla. |
| S8 | Cotización inválida, tarifa no vigente, producto inactivo, snapshots inconsistentes o usuario inactivo. | API de prueba | Rechazo explícito; sin fila parcial ni side effect. La cobertura ausente no produce precio ficticio. |
| S9 | Administrar tarifas sin permiso y con permiso. | Admin sintético / rol no autorizado | No autorizado no altera tarifa ni auditoría; autorizado solo mediante RPC controlada, con actor y auditoría coherentes. |

## Matriz de cancelación, concurrencia e historia

Fixtures: usuario A, usuario B, producto con stock, una cotización sintética, pedido pendiente con pago/intento y reservas. IDs nuevos, sin datos de clientes. Registrar snapshots antes de cada caso.

| ID | Caso | Resultado esperado |
|---|---|---|
| C1 | Cancelar pedido inexistente o perteneciente a B con la identidad de A. | Sin cambio de pedido, pago, intento, evento, reserva o snapshot; respuesta sin revelar la existencia de un pedido ajeno. |
| C2 | Cancelar pedido que no está en `pending_payment`. | Conflicto; sin cambios ni liberación de inventario. |
| C3 | Cancelar sin sesión de proveedor ni pago activo. | Una transición atómica a cancelado; `payment_status` coherente; reservas activas liberadas; filas históricas permanecen. |
| C4 | Intento en `creating`, `outcome_unknown`, `pending` o Payment Link aún utilizable. | Conflicto `payment_state_unknown`/`payment_link_active`; no cancelar ni liberar reservas. El vencimiento local por sí solo no basta para autorizar liberación. |
| C5 | Dos cancelaciones simultáneas. | Una sola transición; resultado idempotente o conflicto documentado para la otra; no doble liberación ni pérdida de historial. |
| C6 | Cancelación compite con aprobación oficial. | Los locks serializan ambas rutas. Si aprobación gana, cancelación no deshace el pago. Si la cancelación válida gana y llega aprobación tardía, el evento queda `review_required` y pedido `payment_review`; no consume stock liberado automáticamente. |
| C7 | Aprobación tardía tras liberar una reserva vencida/no válida. | Pago se conserva como aprobado, pedido entra a revisión; no se vende stock inexistente ni se crea una reserva retroactiva silenciosa. |
| C8 | Repetir el mismo evento y repetir una clave idempotente de pedido. | Un único evento aplicado, un único pedido por clave y un solo consumo de inventario. Un fingerprint duplicado no repite transiciones. |
| C9 | Dos claims de pago concurrentes para el mismo pedido. | Como máximo un intento activo/enlace válido; el índice único parcial y locks actúan como defensa adicional. |
| C10 | Preservación histórica antes/después de cancelación y evento tardío. | Mismos IDs y conteos de pedido, pagos, intentos, eventos, cotizaciones y snapshots. Solo cambian los estados/timestamps expresamente definidos. Sin `DELETE`, `TRUNCATE` ni recreación de tablas. |

Cada prueba debe comprobar estado final en la misma transacción aislada o con fixtures etiquetados, y hacer limpieza únicamente de esos fixtures dentro del proyecto desechable. Los scripts locales existentes que contienen `DELETE` no se ejecutaron y no se deben reutilizar sin inspeccionar sus destinos/configuración.

## Separación de la E2E Wompi Sandbox

Las pruebas anteriores son de base de datos y contrato; no usan APIs externas ni crean transacciones. La E2E con Wompi Sandbox es una fase distinta, con aprobación independiente y un proyecto/hosting aislado. Solo cuando el esquema y los permisos estén aceptados se probarían:

- Payment Link Sandbox y correlación oficial entre link, transacción, intento y pedido.
- Aprobado, rechazado, pendiente, cancelado/expirado, timeout y resultado desconocido.
- Webhook firmado, firma inválida, evento duplicado, reintento y fuera de orden.
- Importe/moneda/correlación incorrectos, aprobación tardía y reserva vencida.
- Retorno del navegador que no confirma por sí mismo el pago.

No se usa credencial Production, webhook Production, tarjeta real, cobro ni switch Production. Los resultados de tests con mocks o SQL aislado no se describen como evidencia real de Sandbox.

## Criterios de salida del plan

- Todas las pruebas S1–S9 y C1–C10 pasan en la base desechable.
- El consumidor legítimo de cada permiso está inventariado; ningún cliente lee tablas de pago ni tokens.
- El cotizador sigue siendo el diseño elegido o existe autorización expresa para retirarlo.
- Cancelación no puede liberar inventario ante pago/link activo o estado remoto desconocido.
- Los objetos y el ledger del entorno aislado se explican con una cadena de setup reproducible y aprobada.
- Ninguna prueba altera producción ni marca migraciones como aplicadas.

**Este documento no autoriza ejecutar estas pruebas.** Requiere autorización posterior para crear/usar la base desechable y para cualquier E2E Sandbox.
