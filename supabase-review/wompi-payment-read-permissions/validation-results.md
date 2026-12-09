# Evidencia final de validación aislada de permisos

**Fecha:** 2026-11-19  
**Dictamen:** validación final PASS para el escenario PostgreSQL aislado. No aprueba cambios en producción ni pagos reales.

## Entorno y cierre

- Imagen `postgres:17.6-alpine`; digest `sha256:ef257d85f76e48da1c64832459b59fcaba1a4dac97bf5d7450c77753542eee94`.
- Contenedor `wompi-payment-permissions-pg`; ID `790e3c31633e6fc4088d4a293ac2951bd77dc89640a03cb0a6030ebb320adbeb`.
- Docker Desktop local (`npipe://`), `network=none`, sin puertos publicados.
- Bind mount: `C:\Users\proba\OneDrive\Desktop\wompi-payment-permissions-isolated\pgdata` → `/var/lib/postgresql/data`. No se creó volumen anónimo.
- El contenedor terminó detenido y conservado; no se eliminó imagen, directorio ni datos.

## Ejecución anterior

La validación manual anterior pasó permisos, restauración, grants por columna/PUBLIC, herencia, RLS sintético y hashes de filas. No cubría el nuevo ejecutor.

## Ejecución actual del validador final

Se verificaron antes del arranque el contexto local, ID, imagen y digest, `network=none`, puertos vacíos y bind mount exacto. Pasaron las ocho comprobaciones del recurso y el análisis sintáctico PowerShell. El contenedor estaba detenido.

| Escenario | Resultado esperado | Resultado actual | Estado |
|---|---|---|---|
| Estado inicial/fixtures existentes | Atributos, columnas, RLS y fixtures válidos; sin setup ni reinicialización | `Assert-FixtureReady` pasó; se usaron las filas existentes | PASS |
| Normalización inicial | Restaurar solo grants de tabla conocidos, sin cambiar filas ni ACL de RPC | Comprobaciones de baseline/RLS y snapshots de filas/RPC pasaron | PASS |
| Revocación | Retirar SELECT cliente por tabla/columna y conservar servidor | `COMMIT`; suite restringida pasó | PASS |
| Denegación a clientes | `anon`/`authenticated` sin lectura, incluidos `session_claim_token` y `provider_session_*` | Pruebas bajo `SET ROLE` y `current_user` correcto | PASS |
| Acceso de servidor/RPC | Conservar SELECT `service_role`, sus EXECUTE y no añadir DML | Nueve RPC stub y privilegios esperados comprobados; snapshots ACL no cambiaron | PASS |
| `orders`/RLS | Mantener lectura propia y negar acceso cruzado | Ambos usuarios sintéticos leyeron su pedido; pedido ajeno denegado | PASS |
| Recuperación | Restaurar grants conocidos de `authenticated` | Lectura interna sintética volvió bajo RLS propio; snapshots de filas/RPC iguales | PASS |
| Reaplicación | Volver a restricción | Revocación y suite completa pasaron | PASS |
| Grants explícitos por columna y `PUBLIC` | Revocar permisos residuales | Se crearon grants sintéticos; revocación y suite pasaron | PASS |
| Herencia/rollback | Fallar por el motivo esperado y revertir la transacción | `psql` devolvió código **3** con `Residual effective SELECT for role authenticated on payments`; ACL/membresías antes/después iguales | PASS — fallo esperado |
| Preservación de filas | Sin cambios durante grants, recuperación y pruebas | Conteos y hashes idénticos: orders `2 / 6519ea62a34723d7baffc2b082ede4fb`; payments `2 / b8586aed7540faab0c86fb3b74af843d`; attempts `2 / 011286619791c6f4a0b6e74bec7684e9` | PASS |

**Códigos:** `docker start=0`; `pg_isready=PASS`; `run-validation.ps1=0`; fallo de herencia esperado `psql=3`; `docker stop=0`. El estado final fue `exited`, sin red ni puertos.

### Incidencias y correcciones

1. Primer intento del ejecutor: PowerShell trató los `NOTICE` de stderr como errores bajo `$ErrorActionPreference='Stop'`. Se ajustó el manejo local de salida nativa para comprobar el código real de `psql`; no se debilitó ninguna aserción.
2. Segundo intento: código del ejecutor 0, pero avisos de transacciones anidadas en el test de catálogo. Se corrigieron los límites `BEGIN READ ONLY`/`ROLLBACK` y se repitió el ciclo completo.
3. La ejecución final completó sin esos avisos. No se modificaron los borradores de aplicación ni recuperación.

El setup sintético se preparó, pero **no se ejecutó** en esta fase: el contenedor ya tenía fixtures y se usó `run-validation.ps1` sin `-Initialize`. Las funciones Wompi eran **stubs sin lógica de negocio**; solo se comprobaron permisos `EXECUTE`.

## SHA-256 de los archivos

Estos hashes identifican los archivos presentes al terminar la ejecución final. El ejecutor y los tres SQL de prueba/revocación/recuperación participaron en la validación final; el setup es un artefacto preparado, no ejecutado.

| Archivo | SHA-256 |
|---|---|
| `revoke-client-payment-read.sql` | `0698970A6CCE74B9759B22A4F77373F60F1B11FE0C65F42782DE8854356859F5` |
| `restore-observed-client-payment-read.sql` | `91BF4A3A398D5CAE7F4A12F16F0511FDAEBD5A96E55300083B7CC1628D2ED6FC` |
| `payment-read-permissions-tests.sql` | `E46C4B9FB244E35354842CA6BC86FB93802125C6862F8FA4763D08CC295E895A` |
| `run-validation.ps1` | `ABB4DD8FA4DCDB45A17BBC6553F92EB8232357C5E9E70F97D7E62AF1EDD31568` |
| `setup-synthetic-fixtures.sql` (no ejecutado) | `6760BF84F9A27B37A4EA967194D30E1C6F3605AF1C77EC6E8DF26B7159FEAA57` |

## CLI local y selección de migración

Ejecutable consultado: `C:\Users\proba\.copilot\session-state\cd9978d5-7aee-477f-8e59-d27053d04790\supabase-cli-temp\unpacked\supabase.exe`. Versión: `3.2.0`. No se autenticó ni se conectó a un proyecto.

Ayudas consultadas:

- `supabase migration --help`: enumera `up` como “Apply pending migrations to a database”.
- `supabase migration up --help`: la descripción es “Apply pending migrations to a database”; la bandera `--include-all` dice “Include all migrations not found in the migration history table.” La ayuda no muestra argumento ni bandera para escoger una única versión.
- `supabase db push --help`: “Push new migrations to a database”; `--dry-run` imprime qué migraciones se aplicarían, pero no aplica. Tampoco muestra selector de una migración individual.

**Selección exclusiva no demostrada.** No ejecuté `migration up`, `db push`, `migration repair` ni `--dry-run`.

## No ejecutado y limitaciones

- `setup-synthetic-fixtures.sql` no se ejecutó; no se recrearon roles, tablas, filas ni contenedor.
- No se probó la lógica de negocio de RPC, Wompi, consumidores externos, PostgREST ni Supabase Auth real. El RLS y `auth.uid()` eran sintéticos.
- Producción `geapxdyyfmygqrqfnier` no fue consultada ni modificada. No se alteró el ledger ni se creó una migración.

## Siguiente paso recomendado

Mantener los SQL fuera de migraciones auto-descubiertas. Antes de incorporarlos al historial, se necesita una decisión autorizada sobre la divergencia del ledger y un mecanismo comprobado que aplique y registre solo esta versión. La ayuda de CLI consultada no demuestra selección individual; no usar `db push` mientras pueda procesar otras versiones pendientes. Esto no autoriza aplicación en producción.
