# Evidencia del ledger de produccion

**Fecha de consolidacion:** 2026-12-07
**Estado:** registro documental de la reconciliacion analitica reportada; no es una consulta nueva a produccion.

## Resultado

- El ledger de produccion contiene **31 versiones**.
- La reconciliacion encontro **4 migraciones locales sin registrar**: `20261019000000`, `20261021000000`, `20261021000100` y `20261021000200`. La presencia de objetos relacionados en la base no demuestra que esas migraciones se hayan aplicado con el mismo SQL.
- Se identificaron **2 versiones remotas sin archivo local**, recuperadas de Git: `20261121151806` y `20261124171150`. El contenido y la procedencia Git se archivan en [evidence-migrations-recovered.md](evidence-migrations-recovered.md). La recuperacion no demuestra que los bytes del blob sean los ejecutados en el servidor.
- El snapshot de produccion registro objetos de pagos y RPC Wompi ya presentes.
- La version `20261124171150` figura en el ledger remoto, pero los objetos de snapshot que su SQL describe no aparecen en el esquema observado.
- A1-A3 no son reaplicables: sus efectos ya estan presentes o duplicarian objetos. No se debe ejecutar esos archivos para alinear el ledger.

## Lectura y limites

La informacion de 31 versiones, las cuatro versiones locales ausentes y la comparacion de objetos es la conclusion de la reconciliacion entregada para esta tarea. No se ha repetido una consulta a produccion en esta consolidacion. La lista anterior identifica las cuatro versiones conforme al inventario previo; cualquier operador debe cotejarla de nuevo contra el ledger aprobado antes de una futura operacion.

El ledger registra versiones, no hashes del SQL. Una version registrada no prueba equivalencia byte a byte, y una tabla o funcion existente no demuestra que todos los efectos de una migracion se hayan aplicado. Las dos versiones recuperadas son evidencia de Git, no una copia certificada de la ejecucion remota.

## Decision operativa

- Mantener produccion sin cambios y no ejecutar `db push`, `migration repair`, reset, pull, baseline o SQL de migracion.
- No editar ni eliminar migraciones historicas para que el ledger parezca alineado.
- Crear migraciones correctivas nuevas, forward-only, solo despues de validar esquema, datos, ledger, backup restaurable y staging, y tras autorizacion explicita separada para produccion.
- Ver [plan-canonical-forward-only.md](plan-canonical-forward-only.md) y [plan-validation-staging.md](plan-validation-staging.md).