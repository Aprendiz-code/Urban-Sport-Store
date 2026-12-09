# Paquete de revisión: permisos de lectura de pagos

**Estado: preparado para revisión; no aprobado ni ejecutado en producción.**

Este paquete conserva la corrección que pasó la validación PostgreSQL aislada. No es una migración lista para ejecutar: no tiene una versión fijada, no incluye un workdir de aplicación y no autoriza escrituras.

## Alcance y archivos

Proyecto objetivo previsto: `geapxdyyfmygqrqfnier` (producción). La consulta de esta revisión se limitó a `version` y `statements` para `20260723171916` y `20260725`, usando Supabase CLI `3.2.0`, destino explícito y `--read-only`. No se consultaron filas de negocio ni otras versiones.

| Archivo del paquete | Procedencia | SHA-256 |
|---|---|---|
| `revoke-client-payment-read.sql` | Copia byte por byte de `../revoke-client-payment-read.sql`; aprobado solo para el ensayo aislado | `0698970A6CCE74B9759B22A4F77373F60F1B11FE0C65F42782DE8854356859F5` |
| `restore-observed-client-payment-read.sql` | Copia byte por byte de `../restore-observed-client-payment-read.sql`; recuperación documentada, no ejecutada aquí | `91BF4A3A398D5CAE7F4A12F16F0511FDAEBD5A96E55300083B7CC1628D2ED6FC` |

La fuente de la corrección y su hash coinciden con la evidencia de [validación local](../validation-results.md). Los SQL de este paquete no sustituyen esa evidencia; no se repitieron sus pruebas porque los archivos de SQL probados no cambiaron.

## Discrepancias históricas resueltas

El comparador mantuvo intactos los literales, identificadores citados y cuerpos SQL. Comparó los tokens de cada sentencia en orden; solo ignoró espacios y comentarios fuera de esos tokens.

| Versión | Statements del ledger | Comparación con copias locales | Delimitación/transacción |
|---|---:|---|---|
| `20260723171916` | 1 elemento que contiene 16 sentencias SQL | Las cuatro copias locales coinciden sentencia por sentencia en tokens, incluidos literales. No se halló diferencia funcional en los tokens comparados. | El ledger y todas las copias contienen `BEGIN`/`COMMIT`. Los archivos activos usan LF; los backups CRLF. Las copias activas tienen un `;` vacío extra tras `COMMIT`; las copias backup no. Esas diferencias de formato/delimitación no identifican qué archivo se aplicó. |
| `20260725` | 3 | Las cuatro copias locales coinciden con los tres statements, por orden, en tokens, incluidos literales. No se halló diferencia funcional en los tokens comparados. | Tres límites de sentencia coincidentes; no hay delimitadores explícitos de transacción en esas copias ni en los tres elementos del ledger. Las copias locales usan CRLF; diferencias de hash corresponden a comentarios/formato. |

Hashes observados:

- `20260723171916`: migración activa `A4875C19AA6385341F3DE74F769846F80F2451B0F7266221FC9C37F096F8739A`; backup `586B7DD1BCC6567EC501B5508C746DEC8FA10670E51AA440DD0D9C7ADFB232FA`; copia activa de `vercel-preview-check` `FFA5160163B90D489F52A68AD2434AC1700710F3DE362D2EB5D72F983B346843`; backup de `vercel-preview-check` igual al hash backup anterior.
- `20260725`: migración activa `0DD0787B4A311A228ECFD2678798AB729D8934679705DDCC6689146AD9E98F70`; backup `242D0A63F3B57D1B92C75F360A9F4ADB2C63C7E59E4E1A27D9327B012F353CF6`; las dos copias de `vercel-preview-check` repiten respectivamente esos hashes.

**Límites de la conclusión:** las copias locales revisadas son UTF-8 válido sin BOM; la representación `statements` del ledger no conserva ni demuestra la codificación original ni los saltos de línea del archivo que pudo aplicarse. La coincidencia textual/tokenizada no acredita procedencia del SQL realmente aplicado y no se declara equivalencia semántica. Las otras 25 versiones no se reconsultaron: `0001` conserva su comparación anterior en el manifiesto; las otras 24 mantienen su estado previo de equivalencia no verificada. No se amplió la revisión.

## Qué requiere la CLI y cómo versionar

El proyecto usa migraciones imperativas (`schema_paths = []`). La ayuda local de CLI `3.2.0` consultada dice:

- `supabase migration new --help`: “Create an empty migration script”; destino “Local only”; acepta un nombre de migración.
- `supabase migration up --help`: “Apply pending migrations to a database”; admite `--remote=<ref|branch|url>` y `--workdir`. No documenta un selector de una versión individual. `--include-all` incluye las migraciones locales ausentes del historial, por lo que no se debe usar.
- `supabase db query --help`: `--read-only` ejecuta la consulta en una transacción de solo lectura.

En el ensayo aislado, la CLI generó una versión con timestamp mediante `migration new`. **No reutilizar `20261119213412` ni fijar ahora otra versión.** Si se aprueba una fase de preparación posterior, generar el nombre/versión con la CLI local del workdir aislado; guardar juntos el archivo generado, su ruta, su versión, su SHA-256, el commit fuente y el hash de este SQL. No copiarlo a `supabase/migrations` durante esta revisión.

El ensayo demostró que la CLI requiere en el workdir archivos correspondientes a las versiones ya presentes en el ledger; si faltan, puede devolver `MigrationMissingLocalError`. Por tanto, un futuro allowlist tendría que contener las 27 migraciones registradas en el manifiesto del 2026-11-19, solo como soporte de resolución del historial, más la nueva corrección. La presencia de esas copias **no** demuestra que su contenido sea el que se aplicó ni las autoriza a ejecutarse.

Las versiones del snapshot que servirían para esa allowlist —sujeto a una lectura actualizada antes de cualquier aplicación— son: `0001`, `20260723000200`, `20260723171916`, `20260724000000`, `20260725`, `20260725000000`, `20260725000100`, `20260727000000`, `20260727123000`, `20260728002000`, `20260729000000`, `20261002160428`, `20261002170000`, `20261002170100`, `20261002170200`, `20261002170300`, `20261002170400`, `20261004042242`, `20261004142523`, `20261005135455`, `20261005152233`, `20261016015418`, `20261021000300`, `20261021221516`, `20261022203249`, `20261024000000`, `20261025233415`.

El ensayo con allowlist mostró una única migración pendiente cuando solo estaba presente la corrección nueva. `migration up` aplica migraciones pendientes del workdir, no una versión arbitraria: antes de cualquier aplicación se requiere verificar que el conjunto pendiente sea exactamente una versión nueva aprobada.

## Migraciones históricas que deben quedar excluidas

No añadir al workdir allowlist ni ejecutar estas versiones locales no registradas que constaban en el manifiesto:

- `20261019000000_production_pending_order_requote.sql`
- `20261021000000_production_pending_payment_enum.sql`
- `20261021000100_production_pending_order_columns.sql`
- `20261021000200_production_payment_shipping_tables.sql`

En particular, `20261021000200` es la migración histórica incompatible identificada. Excluir también cualquier otra migración local no confirmada en el ledger vigente. No usar `--include-all`, no reescribir migraciones, no marcarlas como aplicadas y no manipular directamente el ledger.

## Precondiciones para una futura solicitud de aplicación

Todas requieren autorización independiente; ninguna se ejecutó al preparar este paquete.

1. Confirmar destino explícito `geapxdyyfmygqrqfnier` y obtener una lectura completa y actual del ledger. La evidencia disponible es del 2026-11-19; no prueba que el ledger siga igual.
2. Construir un workdir aislado fuera de `supabase/migrations`, con rutas/nombres exactos para las versiones que el ledger actual sí reconoce y solo un archivo nuevo con el hash aprobado. No incluir ninguna versión pendiente histórica.
3. Ejecutar `migration list` con ese workdir y destino explícito. Detenerse ante versiones remotas sin archivo, discrepancias de nombres, duplicados, cambios concurrentes o cualquier migración pendiente distinta de la única corrección aprobada.
4. Confirmar mediante comprobaciones read-only, en ambas tablas, las precondiciones que afirma el borrador: estado actual de SELECT por rol, acceso `service_role` conservado y ausencia de accesos residuales efectivos por `PUBLIC` o membresía heredada.
5. Confirmar que la migración generada contiene exactamente el SQL de este paquete, registrar su SHA-256 y congelar el workdir. No ejecutar si difieren bytes/hash, proyecto, ledger o permisos.
6. La fase que escriba en producción requiere autorización expresa adicional. Este paquete, el ensayo sintético y la revisión de statements no son esa autorización.

## Verificaciones posteriores y resultado ambiguo

Después de cualquier futura aplicación autorizada, verificar de forma independiente y de solo lectura:

- La versión nueva aparece exactamente una vez con el nombre aprobado; no se añadió ni reparó ninguna versión histórica.
- No hubo cambios inesperados en el ledger.
- `anon` y `authenticated` carecen de SELECT efectivo de tabla y columna sobre `payments` y `payment_attempts`, incluso por `PUBLIC` o herencia.
- `service_role` conserva SELECT requerido en ambas tablas.
- El archivo aplicado sigue vinculado a la versión registrada mediante ruta/hash del artefacto congelado y evidencia de ejecución. No registrar éxito si esa relación o las postcondiciones no pueden comprobarse.

El ensayo aislado probó una aplicación parcial en la que el SQL quedó aplicado pero falló el registro de versión. Esto describe ese procedimiento y ese ensayo; **no** es una garantía universal sobre toda ejecución de la CLI.

Ante error, timeout o salida ambigua: detenerse; no declarar éxito ni reintentar. Obtener lecturas independientes del ledger y de los permisos de ambas tablas. Si la versión existe una vez y todas las postcondiciones pasan, no reintentar. Si no está registrada, solo considerar repetir el mismo archivo y hash si una comprobación concluyente demuestra estado completamente esperado, la migración sigue siendo idempotente y se aprueba expresamente ese reintento. Estado mixto, filas duplicadas, versión/nombre/hash distinto, privilegios residuales o estado no concluyente obligan a detenerse. No ejecutar `migration repair` ni insertar filas manualmente en el ledger.

## Recuperación conocida y advertencias

`restore-observed-client-payment-read.sql` restaura los grants de tabla SELECT observados para `authenticated` en ambas tablas. **Vuelve a exponer todas las columnas de cada fila propia permitida por RLS**, incluyendo `session_claim_token` y campos `provider_session_*`. No restaura acceso a `anon`; no cambia `service_role`, RLS, funciones ni filas. Es una reversión del cambio de permiso, no una corrección de un ledger parcial, y exige una decisión y autorización explícitas aparte.

El SQL principal solo revoca lecturas de cliente y verifica los permisos efectivos. No cambia RLS, datos de negocio, permisos de escritura, funciones ni accesos de servidor. Si una membresía heredada mantiene SELECT, falla y revierte su transacción.

## Evidencia de origen

- Manifiesto de ledger, consulta del 2026-11-19: [ledger-comparison-geapxdyyfmygqrqfnier-2026-11-19.md](../ledger-comparison-geapxdyyfmygqrqfnier-2026-11-19.md).
- Resultado de validación aislada, 2026-11-19: [validation-results.md](../validation-results.md).
- Corrección validada: `../revoke-client-payment-read.sql`.
- Recuperación: `../restore-observed-client-payment-read.sql`.

No se consultó nuevamente el ledger completo, no se reejecutaron las pruebas aisladas, no se preparó un workdir de aplicación, y no se ejecutó ni se conectó este paquete a producción o Wompi.
