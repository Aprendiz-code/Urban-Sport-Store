# Gap de datos: metadatos de envio

La reconciliacion de produccion encontro **58 productos** sin metadatos completos de envio. Antes de imponer `NOT NULL` o validar el checkout contra campos obligatorios, es necesario hacer un backfill revisado.

## Secuencia segura

1. En staging, identificar las columnas requeridas y clasificar los 58 productos por atributo faltante. No asumir que una columna nula significa un valor por defecto valido.
2. Obtener valores de una fuente de negocio aprobada (ficha de producto, datos de empaque/tarifa verificados o decision explicita del responsable). No inventar dimensiones, peso, unidades ni perfiles de envio.
3. Preparar un backfill idempotente, limitado por IDs/criterios comprobados, con conteos antes/despues y guardas para no sobrescribir valores existentes sin decision.
4. Probarlo en staging con fixtures y verificar que cada producto activo tenga metadatos coherentes y que productos sin informacion fiable sigan bloqueados para cotizacion/checkout.
5. Presentar un reporte de excepciones para los casos sin fuente confiable. Resolverlos manualmente antes de habilitar una restriccion obligatoria.
6. Solo despues de cero incumplimientos, crear una migracion nueva que agregue o valide `NOT NULL`/constraints, con revision de lock/impacto y plan de rollback operativo.

## Criterios de aceptacion

- Los 58 casos tienen resultado individual y fuente de valor trazable.
- Ningun registro existente fue reemplazado silenciosamente ni recibio datos ficticios.
- Un query de control devuelve cero productos activos con campos de envio incompletos antes de imponer la constraint.
- El cotizador rechaza producto sin datos fiables, sin tarifa vigente o sin cobertura; no fabrica un precio.
- La migracion de constraint se prueba en staging y solo se agenda para produccion con autorizacion independiente.

No se leyeron ni modificaron filas de produccion en esta tarea. La cifra de 58 es el resultado de reconciliacion reportado y debe volver a medirse en staging antes del backfill real.