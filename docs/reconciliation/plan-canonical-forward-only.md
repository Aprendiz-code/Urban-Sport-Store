# Plan canonico forward-only

**Estado:** propuesta local pendiente de validacion en staging y autorizaciones independientes. No es SQL ejecutable ni autorizacion para produccion.

## Principios

- No reaplicar A1-A3: duplicarian objetos o efectos ya presentes.
- No reproducir archivos historicos ausentes, editar versiones antiguas ni reparar el ledger por similitud de esquema.
- Resolver cada diferencia con migraciones nuevas, aditivas y forward-only, con nombres/versiones nuevos generados por el flujo aprobado.
- Ejecutar primero en staging aislado. Produccion permanece intacta hasta una autorizacion expresa posterior.

## Paquetes de migracion nuevos

1. **Datos de envio antes de constraints.** Preparar un backfill idempotente para los 58 productos incompletos, usando valores aprobados. Separar el backfill de una migracion posterior de `NOT NULL`/constraints; no agregar restricciones hasta que las consultas de control den cero casos y las excepciones esten resueltas.
2. **Cierre de permisos de pedidos y pagos.** Revocar el `SELECT` efectivo de `anon` en `orders` (incluyendo grants directos, `PUBLIC`, por columna y heredados) y verificar lectura autorizada por el backend/usuario. Confirmar si el cliente necesita acceso a `payments` o `payment_attempts`; preferir API/estado en `orders`, y retirar `SELECT` directo de cliente si no hay consumidor legitimo. Preservar el acceso de servidor estrictamente necesario.
3. **RPC de cancelacion pendiente.** Crear `cancel_pending_order(uuid)` como funcion backend-only, con transaccion atomica, locks, verificacion de estado/pago/intentos, liberacion controlada de reservas y preservacion del historial. Cualquier pago aprobado/tardio o resultado remoto desconocido pasa a conflicto/revision y nunca libera inventario a ciegas.
4. **RPC administrativa de tarifa.** Crear `admin_upsert_coordinadora_shipping_rate(uuid, uuid, jsonb)` para el consumidor backend actual. Validar actor activo, permisos, datos, vigencia e idempotencia; escribir auditoria en la misma transaccion y no dar DML amplio a clientes.
5. **Permiso de funcion interna.** Resolver `create_pending_order_tariff` despues de inspeccionar modo de seguridad, propietario y cadena wrapper. No otorgar `EXECUTE` a `service_role` por defecto; si hace falta para la invocacion real, limitarlo a ese rol y cerrar `PUBLIC`/roles cliente. Probar el wrapper y el acceso directo por separado.
6. **Snapshot de variantes faltante.** La version `20261124171150` aparece en el ledger reportado, pero sus columnas y funcion no aparecen en el esquema observado. Confirmar si la app aun requiere snapshots de tamano/color. Si se requieren, disenar una migracion nueva que repare solo los objetos ausentes despues de comparar tipos, constraints, comportamiento idempotente y RPC existente; no volver a ejecutar el SQL recuperado. Si no se requieren, documentar la decision de producto y la forma de conservar la divergencia historica sin ocultarla.

El esquema de pagos y las RPC Wompi principales ya existen; este plan no crea tablas de pagos ni repite la cadena `20261021000200`/`20261021000300`.

## Orden y gates

1. Congelar el diff del ledger/esquema usando evidencia read-only aprobada; mantener backup restaurable y responsable/ventana documentados.
2. Resolver requisitos de datos de envio y probar backfill en staging.
3. Implementar cada paquete de permisos/RPC en migracion nueva aislada; ejecutar tests SQL de roles, seguridad, concurrencia, idempotencia y regresion.
4. Validar E2E de checkout, cancelacion, cotizacion y Wompi Sandbox segun [plan-validation-staging.md](plan-validation-staging.md).
5. Guardar resultado, SQL aprobado y checksum en el expediente; no llevar cambios a produccion sin autorizacion explicita, backup verificado y plan de ejecucion/recuperacion aprobado.

Si una prueba falla, detener la secuencia y corregir staging; no continuar con paquetes dependientes. Ningun comando de despliegue remoto forma parte de este plan.