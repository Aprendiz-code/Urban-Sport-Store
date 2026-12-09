# Comparacion de ledger de migraciones

## Alcance de la comprobacion

- Proyecto consultado: `geapxdyyfmygqrqfnier` (Urban Sport Store, production).
- Fecha: 2026-11-19.
- Supabase CLI: `3.2.0`.
- Consulta remota: `supabase db query "SELECT version, name FROM supabase_migrations.schema_migrations ORDER BY version" --remote=geapxdyyfmygqrqfnier --read-only`.
- Resultado: 27 filas. La tabla y las columnas `version` y `name` fueron consultables; no fue necesario inspeccionar su estructura.
- No se selecciono ni se consulto `statements`. No se consultaron filas de negocio, no se ejecuto SQL de escritura y no se cambio configuracion, vinculos, staging ni el ledger.
- El CLI identifico el destino como `Urban Sport Store (geapxdyyfmygqrqfnier) · production`.

## Correspondencia por version registrada

Raiz local: `C:\Users\proba\OneDrive\Desktop\Urban Sport Store`.

Para todos los archivos de `supabase\migrations`, la ruta del commit `a0fa0a45a947da311056d11cf38553a62a7f9cbb` existe y el objeto Git en esa ruta coincide con los bytes actuales normalizados por Git. Esto acredita una copia local en un commit identificable; no acredita que ese contenido sea el que se aplico a la base.

| Version | Nombre en ledger | Archivo local correspondiente | Estado local | SHA-256 |
|---|---|---|---|---|
| `0001` | `initial_urbansport_store` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\0001_initial_urbansport_store.sql` | tracked, limpio | `850C60A86F983FF6F9B3AAA7C5043CFA3FB706DC3ED747AA334B3DDAD9238D65` |
| `20260723000200` | `phase2_admin_base` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20260723000200_phase2_admin_base.sql` | tracked, limpio | `C8F739CA74BB5BC0B1BB27EA11B06DCDAF8A56C82DC5BBCD1BC2CE78211943BA` |
| `20260723171916` | `20260723_phase1_public_catalog` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20260723171916_20260723_phase1_public_catalog.sql` | tracked, limpio | `A4875C19AA6385341F3DE74F769846F80F2451B0F7266221FC9C37F096F8739A` |
| `20260724000000` | `phase4_align_schema` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20260724000000_phase4_align_schema.sql` | tracked, limpio | `11C5062B9BAB385F59604A18FEC1D95AA4F0EADCA345B30281C91217A3C632E5` |
| `20260725` | `add_is_active_to_products` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20260725_add_is_active_to_products.sql` | tracked, limpio | `0DD0787B4A311A228ECFD2678798AB729D8934679705DDCC6689146AD9E98F70` |
| `20260725000000` | `add_is_active_to_products` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20260725000000_add_is_active_to_products.sql` | tracked, limpio | `242D0A63F3B57D1B92C75F360A9F4ADB2C63C7E59E4E1A27D9327B012F353CF6` |
| `20260725000100` | `minimal_schema_fix` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20260725000100_minimal_schema_fix.sql` | tracked, limpio | `E54A199DA3F649295923A400EBF7B73329A00892BF8A305ACBA7A782A7DDA4D4` |
| `20260727000000` | `set_admin_raw_app_meta` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20260727000000_set_admin_raw_app_meta.sql` | tracked, limpio | `85784A1793E65679BDBEAF7887EECAFD2037F8802E2ABAC0F48CDF5695B42BA8` |
| `20260727123000` | `add_products_storage_policies` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20260727123000_add_products_storage_policies.sql` | tracked, limpio | `B92E600AD4877DF89E1E18EAF6E8DFB5178D19438BA25F19DB8E3A7E95E38869` |
| `20260728002000` | `grant_service_role_insert_products_audit_logs` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20260728002000_grant_service_role_insert_products_audit_logs.sql` | tracked, limpio | `0DE92224C5B60B2D02438741E1B42832447DF5BD0A9C1C7136FEE9E4A7FD39F9` |
| `20260729000000` | `grant_service_role_product_permissions` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20260729000000_grant_service_role_product_permissions.sql` | tracked, limpio | `F65B0665E52B09182E7954C16F3D0AC8ED33D10886AFEDBEB648376E81797310` |
| `20261002160428` | `secure_current_runtime_access` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261002160428_secure_current_runtime_access.sql` | tracked, limpio | `86C501A0726C054B78DE3A3DB54D5FA3FBDBF182805FB6A8EA0BB8033EA34D3B` |
| `20261002170000` | `security_profiles_audit` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261002170000_security_profiles_audit.sql` | tracked, limpio | `E98FA88F09FF42777EA2C9B5252F67B7C5262C7D6C5E152819CECB2B301ECE63` |
| `20261002170100` | `ecommerce_core` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261002170100_ecommerce_core.sql` | tracked, limpio | `F5F2BE3068D4FED843439B14262A1E9D30FD533C3EE84615F887B121E99A9DBB` |
| `20261002170200` | `ecommerce_rls` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261002170200_ecommerce_rls.sql` | tracked, limpio | `3910494F366443242540601F91B1DB4AE46D2A62B2DE0BC48561EC2942D77FD2` |
| `20261002170300` | `profiles_role_bootstrap_hardening` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261002170300_profiles_role_bootstrap_hardening.sql` | tracked, limpio | `AE1C182F81ED47DBF5F15495F019BF86A7902F7F3522EF19F1AE1906D30A1C2D` |
| `20261002170400` | `unify_profile_authorization` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261002170400_unify_profile_authorization.sql` | tracked, limpio | `9136D9134DA1E469F889F047055BEBB4078F46138ACC48418F28DE95DDCA96B2` |
| `20261004042242` | `add_products_brand_images` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261004042242_add_products_brand_images.sql` | tracked, limpio | `B9ABA8A3DCBB823C3B4D4308FA5B42773CE8233AB894EE801498F37D92930F22` |
| `20261004142523` | `add_product_columns_only` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261004142523_add_product_columns_only.sql` | tracked, limpio | `EAF20EC87F99CF426A21586D282F86A5AB5CAF69DCFE3E2764F83E3463126987` |
| `20261005135455` | `add_product_sizes_specifications` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261005135455_add_product_sizes_specifications.sql` | tracked, limpio | `421D373026F092D98FC76EDD5A42D9582091C7FAF0DD7F6064E9651BFCE35212` |
| `20261005152233` | `remove_recursive_profiles_admin_policy` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261005152233_remove_recursive_profiles_admin_policy.sql` | tracked, limpio | `9E2E09152D24D741A74D2190B1278E649F91C64F51EDFC90A13575BD24C0F6BB` |
| `20261016015418` | `add_product_catalog_section` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261016015418_add_product_catalog_section.sql` | untracked (`??`) | `E7016129DA294824D2B3AE09FE18732F7FCA5293004E3384BCEDE02EACD20D7D` |
| `20261021000300` | `production_requote_rpcs` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261021000300_production_requote_rpcs.sql` | untracked (`??`) | `64D06F4EFB5D78CC8B8BDA704EE7AE10F4C6A07ED1466924A8D0F03B448A420F` |
| `20261021221516` | `production_wompi_payment_link_sessions` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261021221516_production_wompi_payment_link_sessions.sql` | untracked (`??`) | `03FB891D2562CE720F56377BF71F53C39578D13EB9C223D2EB392EBAA1E39492` |
| `20261022203249` | `make_product_shipping_metadata_optional` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261022203249_make_product_shipping_metadata_optional.sql` | untracked (`??`) | `F31589CBAFD0D55E4B22CB38AE5376CF7CC6569930CD7F008594269E2AC3C265` |
| `20261024000000` | `production_wompi_webhook_provider_session_reconciliation` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261024000000_production_wompi_webhook_provider_session_reconciliation.sql` | tracked, limpio | `42499F5B8BAD508B704FEFCB99231557CC64A0EE1D39BAB9CCF5A478986BBAE0` |
| `20261025233415` | `production_create_pending_order` | `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261025233415_production_create_pending_order.sql` | untracked (`??`) | `D957377DFB9DDAB97427AF30A4A517926DB7553286557762AB4C13E8E5DC2EB2` |

## Clasificacion

- **A - Registrada con archivo local identificado:** 27 versiones; todas tienen correspondencia nominal version/nombre con un archivo bajo `supabase\migrations`.
- **B - Registrada sin archivo local:** ninguna en el directorio de migraciones activo.
- **C - Copias de la misma version con hashes distintos:** `0001`, `20260723171916` y `20260725`; detalle abajo.
- **D - Archivo local sin version registrada:** cuatro archivos en `supabase\migrations`; detalle abajo.
- La correspondencia nominal y la procedencia Git no demuestran por si solas equivalencia con el SQL aplicado. La comparacion adicional autorizada de `statements` se limita a tres versiones y se detalla abajo.

## Copias divergentes y duplicados

Hashes SHA-256 por copia:

- Version `0001` (6 copias, 3 hashes):
  - `supabase\migrations\0001_initial_urbansport_store.sql` y `vercel-preview-check\supabase\migrations\0001_initial_urbansport_store.sql`: `850C60A86F983FF6F9B3AAA7C5043CFA3FB706DC3ED747AA334B3DDAD9238D65`.
  - `supabase\migrations-backup-20260727\0001_init.sql` y `vercel-preview-check\supabase\migrations-backup-20260727\0001_init.sql`: `BEB982D23CF7BECC8C6C1C243E78D9B57B49743A1CABE752A8F506CF3ECB0ADE`.
  - `supabase-local-validation\supabase\migrations\0001_init.sql` y `vercel-preview-check\supabase-local-validation\supabase\migrations\0001_init.sql`: `9C287874F560535756069B97A4DF9441D61CBEEAE3E989790D22FE89F98761C0`.
- Version `20260723171916` (4 copias, 3 hashes):
  - `supabase\migrations\20260723171916_20260723_phase1_public_catalog.sql`: `A4875C19AA6385341F3DE74F769846F80F2451B0F7266221FC9C37F096F8739A`.
  - `supabase\migrations-backup-20260727\20260723171916_20260723_phase1_public_catalog.sql` y `vercel-preview-check\supabase\migrations-backup-20260727\20260723171916_20260723_phase1_public_catalog.sql`: `586B7DD1BCC6567EC501B5508C746DEC8FA10670E51AA440DD0D9C7ADFB232FA`.
  - `vercel-preview-check\supabase\migrations\20260723171916_20260723_phase1_public_catalog.sql`: `FFA5160163B90D489F52A68AD2434AC1700710F3DE362D2EB5D72F983B346843`.
- Version `20260725` (4 copias, 2 hashes):
  - `supabase\migrations\20260725_add_is_active_to_products.sql` y `vercel-preview-check\supabase\migrations\20260725_add_is_active_to_products.sql`: `0DD0787B4A311A228ECFD2678798AB729D8934679705DDCC6689146AD9E98F70`.
  - `supabase\migrations-backup-20260727\20260725_add_is_active_to_products.sql` y `vercel-preview-check\supabase\migrations-backup-20260727\20260725_add_is_active_to_products.sql`: `242D0A63F3B57D1B92C75F360A9F4ADB2C63C7E59E4E1A27D9327B012F353CF6`.

Las copias de `vercel-preview-check\supabase\migrations\<mismo nombre de archivo que en la tabla anterior>` tienen el mismo hash que el archivo activo para `20260723000200`, `20260724000000`, `20260725000000`, `20260725000100`, `20260727000000`, `20260728002000`, `20260729000000`, `20261002160428`, `20261002170000`, `20261002170100`, `20261002170200`, `20261002170300`, `20261002170400`, `20261004042242`, `20261004142523`, `20261005135455` y `20261005152233`.

Para `20260727123000`, tambien hay copias byte-identicas en `supabase\migrations-backup-20260727\20260727123000_add_products_storage_policies.sql`, `vercel-preview-check\supabase\migrations\20260727123000_add_products_storage_policies.sql` y `vercel-preview-check\supabase\migrations-backup-20260727\20260727123000_add_products_storage_policies.sql`.

Para `20261021000300`, las otras tres copias byte-identicas estan en `output\wompi-dbtest-5e2e971ef4d74ba6a1bd1a90722ad2cb\fixtures-evidence\20261021000300_production_requote_rpcs.sql`, `supabase-wompi-validation\supabase\migrations\20261021000300_production_requote_rpcs.sql` y `supabase-wompi-validation-v2\supabase\migrations\20261021000300_production_requote_rpcs.sql`.

Para `20261021221516`, hay cuatro copias de migracion byte-identicas: el archivo activo, `output\wompi-dbtest-5e2e971ef4d74ba6a1bd1a90722ad2cb\fixtures-evidence\20261021221516_production_wompi_payment_link_sessions.sql`, `supabase-wompi-validation\supabase\migrations\20261021221516_production_wompi_payment_link_sessions.sql` y `supabase-wompi-validation-v2\supabase\migrations\20261021221516_production_wompi_payment_link_sessions.sql`. Las copias de prueba se distinguen abajo.

Los archivos `.test.sql` cuyo nombre comparte el prefijo `20261021221516`, `20261024000000` o `20261025233415` son pruebas, no copias de esas migraciones. No se usaron para decidir equivalencia.

Ademas, dos versiones registradas tienen el mismo nombre de ledger `add_is_active_to_products`, pero versiones distintas (`20260725` y `20260725000000`) y hashes distintos. La coincidencia del nombre no permite inferir que sean equivalentes.

## Comparacion adicional autorizada de statements

Se autorizo y ejecuto una consulta de solo lectura limitada a `version` y `statements` para `0001`, `20260723171916` y `20260725`. No se incluyo el texto de las sentencias en este manifiesto ni en la salida del informe. Los hashes siguientes son SHA-256 de los elementos de `statements` unidos en orden con LF y codificados como UTF-8; no son hashes de un archivo local.

| Version | Statements | SHA-256 del arreglo unido | Resultado de comparacion local |
|---|---:|---|---|
| `0001` | 87 | `5EA77A508E4508EAF92D508D5CA02727F439421572E2C1AFCAFC3EA03CE807EE` | El archivo activo y su copia identica de `vercel-preview-check` contienen los cuerpos de sentencias en el mismo orden; fuera de ellos solo quedaron comentarios, espacios y delimitadores. Las copias backup y local-validation no pasaron esta comparacion. |
| `20260723171916` | 1 | `D17BC91DF7C86FC066C139C2F334AA547CAFE52F6E351964B464C5531DAD76A8` | Ninguna de las cuatro copias locales paso la comparacion exacta y ordenada de cuerpos. Equivalencia no verificada; esto no demuestra por si solo una diferencia semantica. |
| `20260725` | 3 | `8A95820435B7D2DE689169231020E153AA6B70F7D6456100D939C79BAC796A6A` | Ninguna de las cuatro copias locales paso la comparacion exacta y ordenada de cuerpos. Equivalencia no verificada; esto no demuestra por si solo una diferencia semantica. |

Para las otras 24 versiones registradas no se consulto `statements`; su equivalencia con el SQL aplicado sigue sin verificar.

## Archivos locales sin version registrada

Todos estan actualmente untracked (`??`). Sus contenidos coinciden con un objeto Git en el commit identificable `a0fa0a45a947da311056d11cf38553a62a7f9cbb`; esto no implica que formen parte del ledger remoto:

| Archivo | SHA-256 |
|---|---|
| `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261019000000_production_pending_order_requote.sql` | `955FFA3AD9614F4C80697A9788953029246720FD165669B4AFE4003A5F661312` |
| `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261021000000_production_pending_payment_enum.sql` | `39624092D9D2C645A69B90923033981BB3E6BE2850A57A42279FAEA1C5A3858D` |
| `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261021000100_production_pending_order_columns.sql` | `81EAD4E387EA539913402002FFE181E936178F2190C6EFA78A9A9028F709C3E1` |
| `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase\migrations\20261021000200_production_payment_shipping_tables.sql` | `412497413B8B46C523E9A3378DDC1C34F892B28388BDB040CF5F441512723AE9` |

## Correccion de permisos ya validada en aislamiento

Archivo fuente: `C:\Users\proba\OneDrive\Desktop\Urban Sport Store\supabase-review\wompi-payment-read-permissions\revoke-client-payment-read.sql`.

SHA-256: `0698970A6CCE74B9759B22A4F77373F60F1B11FE0C65F42782DE8854356859F5`.

No se creo una nueva version, no se copio al directorio activo de migraciones y no se preparo un workdir de aplicacion a production.

## Aplicacion parcial: deteccion y respuesta

En el ensayo sintetico, el SQL de permisos quedo aplicado aunque la insercion del registro del ledger fallo; la version no aparecio en el ledger. Esto acredita el comportamiento de ese ensayo y procedimiento, no una garantia universal de todas las versiones o rutas de CLI.

Para una aplicacion futura autorizada:

1. Ante error o respuesta ambigua, no declarar exito. Hacer consultas independientes de solo lectura: comprobar si la version exacta aparece una sola vez en el ledger y comprobar los permisos/postcondiciones especificos de ambas tablas.
2. Reintentar el mismo archivo solo si su hash aprobado no cambio, el registro de esa version esta ausente y una inspeccion concluyente confirma que el estado de permisos coincide con las precondiciones o con el resultado completo esperado. El archivo debe seguir siendo idempotente y sus aserciones deben pasar.
3. Detenerse ante estado mixto entre tablas, grants inesperados, fila de ledger duplicada o con datos contradictorios, version inesperada, contenido/hash distinto, cambios concurrentes o cualquier estado que no pueda verificarse sin ambiguedad.
4. Si el ledger contiene la version una vez y las postcondiciones pasan, no reintentar. Si no se puede comprobar ambas cosas, el resultado queda indeterminado y no debe presentarse como exitoso.
5. No insertar manualmente filas del ledger, reparar versiones antiguas ni ejecutar reintentos en production sin autorizacion separada.

## Limitaciones y decision pendiente

- Se verificaron version, nombre, rutas, hashes locales, estado Git y copias locales. Por autorizacion posterior se leyo `statements` solo para tres versiones; no se consultaron sentencias para las otras 24.
- Para `0001` hay correspondencia textual ordenada entre los statements registrados y el archivo activo bajo la comparacion descrita arriba. Para las otras 26 versiones, equivalencia con el SQL aplicado sigue sin verificarse; en `20260723171916` y `20260725` ninguna copia local paso esa comparacion estricta.
- La preparacion estructural de un allowlist es posible porque las 27 versiones del ledger tienen archivo local nominal y cuatro migraciones locales no estan registradas. Sin embargo, no se preparo ningun workdir de produccion. Antes de hacerlo deben resolverse las dos versiones sin copia textual coincidente y decidir si se requiere comprobar las otras 24; la CLI no valida la equivalencia del contenido historico solo por emparejar version.
- El ensayo sintetico no reemplaza esta correspondencia para el historial production ni autoriza aplicacion.
