# Gaps funcionales y de permisos

Los siguientes puntos proceden de la reconciliacion reportada para produccion y de la evidencia de catalogo descrita en [evidence-schema-production.md](evidence-schema-production.md). Son hallazgos; este documento no autoriza cambios.

| Gap | Evidencia/impacto | Direccion de remediacion |
|---|---|---|
| Falta `cancel_pending_order(uuid)` | Las rutas backend de cancelacion llaman a la RPC; en el catalogo reconciliado no existe. El chequeo del handler no reemplaza una transicion atomica en base de datos. | Crear una RPC server-only, transaccional e idempotente, con locks coherentes sobre pedido, pago/intentos y reservas. Definir respuesta ante Payment Link activo/desconocido y pago tardio. |
| Falta `admin_upsert_coordinadora_shipping_rate(uuid, uuid, jsonb)` | El editor/handler local de tarifas invoca la funcion, pero no existe en el catalogo reconciliado. | Implementar una RPC acotada que autorice actor, valide tarifa y audite; ejecucion solo desde backend. No conceder DML general. |
| `create_pending_order_tariff` no ejecutable por `service_role` | Funcion interna invocada por wrapper; el permiso directo faltante podria o no afectar la llamada segun propietario y modo de seguridad del wrapper. | Inspeccionar la cadena de llamadas. Mantener interna y no ejecutable por roles cliente; dar solo el privilegio minimo que el wrapper realmente necesite y probar el flujo completo. |
| `anon` puede leer `orders` | `SELECT` efectivo confirmado; riesgo de exponer pedidos si RLS/policies no restringen apropiadamente. El permiso efectivo debe eliminarse o limitarse en el punto correcto. | Revisar grants a `anon`, `PUBLIC`, columnas y herencia; comprobar acceso efectivo y mantener solo la lectura publica deliberada, si existe, mediante proyeccion segura. |
| Lectura directa de tablas de pagos por `authenticated` | El snapshot de permisos previo muestra `SELECT` de tabla con RLS por pedido propio. RLS limita filas, no columnas internas de intento. | Confirmar consumo actual; preferir estado desde `orders`/API y retirar lectura directa si no hace falta. No exponer tokens ni datos de sesion del proveedor. |
| Ledger y estado del esquema no coinciden plenamente | Versiones sin archivo/registro y objetos presentes o ausentes. No es seguro reproducir historicos para resolverlo. | Hacer forward-only con migraciones nuevas y revisadas en staging; no reescribir ledger historico ni reaplicar A1-A3. |

## Reglas para disenar las RPC

- Rechazar `PUBLIC`, `anon` y `authenticated` para RPC privilegiadas; otorgar `EXECUTE` solo al rol backend requerido.
- Fijar `search_path` seguro y calificar objetos; verificar `SECURITY INVOKER/DEFINER`, propietario y chequeo del actor dentro de la funcion.
- La cancelacion no libera reservas con pago aprobado, intento pendiente o estado externo desconocido. Una aprobacion tardia debe ir a revision, sin consumir inventario liberado.
- La administracion de tarifas debe validar actor activo, campos/rangos/vigencia y auditoria en la misma transaccion.
- La falta de `EXECUTE` en `create_pending_order_tariff` no se corrige con un `GRANT` amplio sin demostrar que el wrapper lo necesita.

Los contratos y las matrices SQL/E2E estan en [plan-validation-staging.md](plan-validation-staging.md). No se ha creado ni aplicado ninguna migracion como parte de este archivo.