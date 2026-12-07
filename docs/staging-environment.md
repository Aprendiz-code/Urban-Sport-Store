# Entorno de staging

## Aislamiento

Staging usa `supabase-staging/` como workdir de Supabase CLI, separado del directorio activo `supabase/` que conserva el historial legacy de Production. La CLI encuentra su configuración en `supabase-staging/supabase/config.toml`; las migraciones y el seed viven en `supabase-staging/supabase/migrations/` y `supabase-staging/supabase/seed.sql`. La configuración local tiene puertos distintos para que pueda convivir con el stack local existente. Esto no crea ni enlaza un proyecto cloud.

Vercel Preview debe configurarse manualmente para usar exclusivamente un proyecto Supabase cloud dedicado a staging. Production no se modifica. El repositorio no puede confirmar las variables ni el destino cloud; el propietario debe comprobarlos en los paneles antes de permitir operaciones de escritura en Preview.

Para operar el stack local staging, especifica `--workdir supabase-staging`; no asumas que la CLI descubre `supabase-staging/config.toml`. El preflight `supabase:staging:preflight` realiza únicamente verificaciones estáticas locales: ubicación de archivos, nombre y cantidad de migraciones, valores TOML esperados, puertos configurados, tablas destino permitidas y marcadores de fixtures esperados. No parsea ni ejecuta SQL, no valida RLS/grants, no demuestra que todo el seed sea sintético, no confirma aislamiento cloud y no contacta proveedores. El preflight `supabase:preflight` existente sigue correspondiendo al historial de Production y no se modifica.

## Alcance del baseline

El baseline crea únicamente:

- `profiles`, enlazada a `auth.users`, con los roles `CUSTOMER`, `OWNER`, `ADMIN`, `CATALOG_MANAGER`, `LOGISTICS` y `ACCOUNTANT`, y `is_active`.
- `audit_logs`, conservando temporalmente `entity_id` y `entity_id_uuid`.
- `categories`, `products`, `home_content` y `newsletter_subscribers`.
- El bucket público `products`, solo para imágenes JPG, PNG o WebP de catálogo.

No crea pedidos, pagos, direcciones, cupones, movimientos de inventario, variantes ni tablas comerciales. El trigger de Auth crea siempre perfiles `CUSTOMER` activos; nunca asigna privilegios desde email o metadata. La promoción manual posterior corresponde exclusivamente al dueño, con UUID de Auth verificado y auditoría.

El baseline no ofrece un endpoint de promoción. Cualquier cambio futuro a un rol privilegiado debe ser owner-only, usar el UUID de Auth verificado por un canal independiente y registrar actor, estado anterior y nuevo estado en `audit_logs` dentro de un procedimiento controlado. No se concede permiso de actualización de `role` o `is_active` a clientes ni a las rutas generales del API.

RLS queda activo. El visitante puede leer categorías/productos activos y contenido de portada; perfiles se limitan al propio usuario y columnas personales; newsletter y auditoría no tienen acceso directo público. Las operaciones privilegiadas pasan por el backend con el secreto server-side. No hay policies para escritura Storage directa desde el navegador.

El seed actual está escrito con fixtures de catálogo sintéticos y usa upserts para catálogo, portada y newsletter. El preflight solo verifica algunos marcadores y tablas permitidas; eso no constituye una validación completa de sus datos ni una garantía de seguridad. No crea usuarios de Auth ni sube objetos al bucket. No copies usuarios, productos, imágenes, correos, direcciones, teléfonos, backups ni secretos de Production.

## API de productos

`DELETE /api/admin/products/:productId` archiva con `products.is_active = false`, conserva fila e imágenes y audita `archive_product`. Responde HTTP 200 con `archived: true` e `audit_status: "recorded"` o `"pending"`. Si falla la auditoría, el producto permanece archivado y la UI informa “Producto archivado; auditoría pendiente”; no se reintenta automáticamente. Un reintento HTTP explícito vuelve a intentar insertar la auditoría y, al no haber idempotencia, puede producir registros duplicados. La actualización del producto y la inserción de auditoría son operaciones separadas, no atómicas. No consulta `order_items` ni `product_images`, no elimina archivos de Storage y no requiere tablas comerciales.

## Pasos manuales antes de Preview

1. El propietario decide plan y región, y crea en Supabase un proyecto cloud dedicado a staging. Confirmar por separado que DB, Auth y Storage pertenecen a ese proyecto y que no contienen datos de Production.
2. Revisar el baseline SQL y los fixtures. Aplicarlo únicamente después de aprobación específica y de confirmar el destino de staging; el archivo local no se aplica automáticamente.
3. Configurar Auth con redirects limitados al dominio Preview elegido y los callbacks locales requeridos. Usar cuentas ficticias y un flujo de correo de prueba que no contacte clientes.
4. Revisar las policies efectivas de tablas y el bucket. Publicar solo imágenes sintéticas/de catálogo; mantener carga y borrado a través del backend autorizado.
5. Configurar en Vercel las variables de Preview con el proyecto y las claves de staging. Mantener Production sin cambios y proteger los deployments Preview.
6. Comparar privadamente el destino frontend/backend de Preview con el proyecto Supabase de staging. No imprimir URLs, identificadores o valores de variables en reportes/logs.
7. Solo después de confirmar aislamiento y revisar RLS/grants con roles de prueba, aprobar pruebas locales/staging con datos sintéticos.

## Criterios de aceptación

- Preview y Production usan proyectos Supabase distintos; el frontend y backend de Preview apuntan al proyecto de staging.
- DB, Auth y Storage están aislados y no contienen datos reales.
- La ruta de migraciones de staging es distinta de `supabase/migrations/` y el preflight local identifica solo el baseline dedicado.
- Signup crea únicamente `CUSTOMER` activo y las operaciones administrativas requieren rol/perfil activo en servidor.
- RLS/grants permiten solo las lecturas públicas previstas y no habilitan escrituras directas sensibles.
- El bucket se llama `products`, es público y contiene exclusivamente imágenes de catálogo ficticias/no sensibles.
- DELETE de producto archiva y no consulta tablas comerciales ni elimina imágenes.
- No hay secretos server-side en variables `VITE_*`, bundles o logs.

## Reversión y límites

Si una validación falla, detener el uso de Preview y corregir únicamente staging. No revertir Preview a la configuración compartida con Production. No ejecutar reset ni borrar el proyecto automáticamente; recrear un staging vacío requiere aprobación explícita. Una imagen subida a un bucket público pudo ser accesible, así que solo deben cargarse fixtures no sensibles.

Este entorno no integra pagos ni Wompi. La existencia de configuración local no confirma que se haya creado el proyecto cloud, configurado Vercel, aplicado el SQL o verificado el aislamiento remoto.