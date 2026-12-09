# Manifiesto final de preparacion — correccion de permisos Wompi

**Decision: A — preparado para solicitar aprobacion de aplicacion.**  
**No aprobado ni ejecutado en produccion.** Esta comprobacion fue exclusivamente de lectura.

## Destino y evidencia vigente

- Proyecto: `geapxdyyfmygqrqfnier` (`Urban Sport Store`, production).
- Consulta hecha con Supabase CLI `3.2.0`, destino explicito y `--read-only`.
- El ledger vigente contiene las mismas 27 versiones y nombres del manifiesto del 2026-11-19. No aparece una version para esta correccion.
- No se consultaron `statements`, filas de negocio, tokens o payloads; no se invoco ninguna RPC.
- Los 27 archivos locales de migracion seleccionados abajo existen y sus SHA-256 actuales coinciden con el manifiesto local del 2026-11-19.

## Estado actual comparado con el paquete

- `authenticated` tiene `SELECT` directo de tabla en `public.payments` y `public.payment_attempts`; por ese grant puede leer todas sus columnas. Es el grant observado que la correccion propone revocar.
- `anon` no tiene `SELECT` efectivo de tabla ni columna en ninguna de las dos tablas.
- No hay grant directo a `PUBLIC` ni grants de columna para `PUBLIC`, `anon`, `authenticated` o `service_role`. No se encontraron membresias heredadas para `anon` o `authenticated`.
- `service_role` conserva `SELECT` de tabla en ambas tablas; no aparecen otros privilegios efectivos de tabla o columna para esos tres roles.
- RLS esta habilitado y no forzado en ambas tablas. Las politicas vigentes son `requote_payments_select_own` y `requote_attempts_select_own`, para `authenticated`, con filtro de propiedad del pedido.
- Las nueve RPC enumeradas en la seccion siguiente tienen `EXECUTE` efectivo unicamente para `service_role`; no para `anon` ni `authenticated`.

El estado de `authenticated` y `service_role` concuerda con los grants descritos como observados en el paquete de recuperacion; no se encontro una discrepancia que impida aplicar la correccion. El paquete anterior no contenia un snapshot temporal completo de membresias, politicas y ACL de RPC, asi que esos resultados quedan registrados como estado vigente, no como una comparacion historica concluyente. La correccion no cambia RLS, politicas, grants de servidor ni funciones.

## Cambio propuesto y artefactos

- Cambio limitado: revocar `SELECT` de tabla y columna a `PUBLIC`, `anon` y `authenticated` en `public.payments` y `public.payment_attempts`.
- Se conserva `service_role SELECT` en ambas tablas. No se proponen cambios a permisos de escritura, RLS, politicas, RPC ni datos.
- El unico cambio de ledger propuesto es una nueva entrada para esta correccion.
- Nombre propuesto: `revoke_client_payment_read`.
- Version propuesta: timestamp que genere `supabase migration new` al preparar el workdir aislado; **no** reutilizar `20261119213412`. No se fija ahora un numero que podria quedar obsoleto o duplicado antes de solicitar aplicacion.
- Ruta resultante propuesta: `supabase/migrations/<timestamp>_revoke_client_payment_read.sql`.
- SQL exacto: `revoke-client-payment-read.sql`, copiado byte por byte.
- SHA-256 de correccion: `0698970A6CCE74B9759B22A4F77373F60F1B11FE0C65F42782DE8854356859F5`.
- SHA-256 de recuperacion conocida: `91BF4A3A398D5CAE7F4A12F16F0511FDAEBD5A96E55300083B7CC1628D2ED6FC`.
- Ambos hashes coinciden entre los archivos fuente y el paquete revisado en esta fase. No se cambiaron los SQL ni se repitieron sus pruebas aisladas.

## Lista exacta del futuro workdir selectivo

El workdir debe estar aislado y fuera de `supabase/migrations` del repositorio. La carpeta `supabase/migrations` contendra unicamente los siguientes 28 SQL: los 27 archivos ya registrados y la unica correccion nueva.

Configuracion necesaria:

- `supabase/config.toml` — copia de la configuracion local; no incluir `.env`, secrets, archivos de link ni credenciales. Todas las operaciones remotas futuras deben pasar el destino explicito.

Migraciones registradas, solo para resolver el historial de CLI; no deben quedar pendientes ni reejecutarse:

1. `supabase/migrations/0001_initial_urbansport_store.sql`
2. `supabase/migrations/20260723000200_phase2_admin_base.sql`
3. `supabase/migrations/20260723171916_20260723_phase1_public_catalog.sql`
4. `supabase/migrations/20260724000000_phase4_align_schema.sql`
5. `supabase/migrations/20260725_add_is_active_to_products.sql`
6. `supabase/migrations/20260725000000_add_is_active_to_products.sql`
7. `supabase/migrations/20260725000100_minimal_schema_fix.sql`
8. `supabase/migrations/20260727000000_set_admin_raw_app_meta.sql`
9. `supabase/migrations/20260727123000_add_products_storage_policies.sql`
10. `supabase/migrations/20260728002000_grant_service_role_insert_products_audit_logs.sql`
11. `supabase/migrations/20260729000000_grant_service_role_product_permissions.sql`
12. `supabase/migrations/20261002160428_secure_current_runtime_access.sql`
13. `supabase/migrations/20261002170000_security_profiles_audit.sql`
14. `supabase/migrations/20261002170100_ecommerce_core.sql`
15. `supabase/migrations/20261002170200_ecommerce_rls.sql`
16. `supabase/migrations/20261002170300_profiles_role_bootstrap_hardening.sql`
17. `supabase/migrations/20261002170400_unify_profile_authorization.sql`
18. `supabase/migrations/20261004042242_add_products_brand_images.sql`
19. `supabase/migrations/20261004142523_add_product_columns_only.sql`
20. `supabase/migrations/20261005135455_add_product_sizes_specifications.sql`
21. `supabase/migrations/20261005152233_remove_recursive_profiles_admin_policy.sql`
22. `supabase/migrations/20261016015418_add_product_catalog_section.sql`
23. `supabase/migrations/20261021000300_production_requote_rpcs.sql`
24. `supabase/migrations/20261021221516_production_wompi_payment_link_sessions.sql`
25. `supabase/migrations/20261022203249_make_product_shipping_metadata_optional.sql`
26. `supabase/migrations/20261024000000_production_wompi_webhook_provider_session_reconciliation.sql`
27. `supabase/migrations/20261025233415_production_create_pending_order.sql`

Unica migracion nueva:

- `supabase/migrations/<timestamp>_revoke_client_payment_read.sql`

Excluir expresamente estas migraciones locales no registradas:

- `20261019000000_production_pending_order_requote.sql`
- `20261021000000_production_pending_payment_enum.sql`
- `20261021000100_production_pending_order_columns.sql`
- `20261021000200_production_payment_shipping_tables.sql`

Excluir tambien cualquier otro archivo local que no corresponda exactamente a una version vigente del ledger. No usar `--include-all`, no reescribir ni marcar migraciones historicas como aplicadas.

## Comandos propuestos — no ejecutados

Los siguientes comandos describen la preparacion y una futura aplicacion; el marcador `<WORKDIR>` debe reemplazarse por una ruta aislada aprobada. No incluir credenciales en comandos ni archivos.

```powershell
supabase migration new revoke_client_payment_read --workdir <WORKDIR>
supabase migration list --remote=geapxdyyfmygqrqfnier --workdir <WORKDIR>
supabase db query "SELECT version, name FROM supabase_migrations.schema_migrations ORDER BY version" --remote=geapxdyyfmygqrqfnier --read-only
supabase migration up --remote=geapxdyyfmygqrqfnier --workdir <WORKDIR>
```

Despues de generar la migracion, sustituir su contenido vacio por una copia byte por byte del SQL validado, fijar el SHA-256 en el manifiesto operativo y congelar el workdir. `migration up` no selecciona una migracion individual: solo se podria proponer si `migration list` confirma que la unica version pendiente es la nueva correccion. No ejecutar el comando de aplicacion sin autorizacion expresa posterior.

## Comprobaciones y condiciones de aborto

Antes de una aplicacion aprobada:

1. Reconsultar el ledger completo y confirmar destino, 27 versiones esperadas, sin version de correccion preexistente y sin cambios concurrentes.
2. Confirmar con `migration list` que los 27 archivos del allowlist estan emparejados y que la unica pendiente es la nueva correccion. Abortar ante archivo remoto ausente localmente, nombre/version divergente, duplicado o cualquier pendiente adicional.
3. Confirmar nuevamente el grant directo actual de `authenticated` que se revocara, ausencia de `SELECT` residual para `anon`/`PUBLIC` o por membresia heredada, y conservacion de `service_role SELECT`.
4. Confirmar hash exacto del SQL, nombre/version generados y destino explicito. No proceder si cambia cualquiera.
5. Mantener sin cambios RLS/politicas y los `EXECUTE` de `service_role` en `claim_payment_session`, `complete_payment_session`, `complete_payment_session_with_provider_session`, `confirm_pending_order_requote`, `create_pending_order`, `lookup_payment_link_session`, `process_verified_wompi_event`, `process_verified_wompi_event_after_requote` y `process_verified_wompi_event_by_provider_session`.

Despues de una aplicacion que haya sido autorizada, verificar separadamente y en modo solo lectura:

- La nueva version aparece exactamente una vez con el nombre aprobado y no se agregaron versiones historicas.
- `anon` y `authenticated` no tienen `SELECT` efectivo de tabla ni de columna en ambas tablas, incluso por `PUBLIC` o herencia.
- `service_role` conserva `SELECT`; RLS, politicas y permisos `EXECUTE` de RPC siguen iguales.
- No hay grants, membresias ni cambios de ledger inesperados.

Ante discrepancia, error, timeout o salida ambigua: detenerse; no declarar exito ni reintentar. Consultar por separado ledger y postcondiciones de permisos. Si el SQL se aplico pero no se registro la version, no ejecutar `migration repair`, no insertar ledger manualmente y no reintentar automaticamente. Un reintento solo podria considerarse con comprobacion concluyente del estado, mismo hash, idempotencia confirmada y aprobacion expresa independiente. Estado mixto o no concluyente implica detenerse.

## Recuperacion y riesgos no cubiertos

El archivo de recuperacion solo restaura los grants de tabla `SELECT` observados para `authenticated` en ambas tablas. Eso vuelve a exponer todas las columnas de cada fila propia permitida por RLS, incluidos `session_claim_token` y campos `provider_session_*`. No ejecutarlo sin una decision y autorizacion independientes.

No se verifico si existen consumidores externos que dependan de lectura cliente de estas tablas. La consulta de metadatos no demuestra que no existan. Este riesgo debe evaluarse antes de aprobar la aplicacion.

La autorizacion de aplicacion sigue pendiente. Wompi Production y los cobros reales siguen bloqueados; este manifiesto no los habilita.

## Siguiente autorizacion

Autorizar unicamente la preparacion de un workdir selectivo local, aislado y no vinculado a produccion, para generar la version con la CLI, congelar el hash y volver a solicitar aprobacion de aplicacion. Esta autorizacion no incluiria ejecutar la migracion ni modificar produccion.
