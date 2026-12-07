<!-- CANDIDATO RUTA A - REQUIERE REVISIÓN Y APROBACIÓN ANTES DE APLICAR -->

# Ruta A: plan candidato de ejecucion

No se han ejecutado migraciones, consultas, backfills ni despliegues. Las seis fases siguientes son un plan, no autorizacion de ejecucion. La Fase 1 de contencion fail-closed queda desactivada por decision de producto; solo se reconsidera si checkout esta activo y hay riesgo inmediato.

## Secuencia y dependencias

1. `20261021000000_production_pending_payment_enum.sql` (A1): enum; no tiene rollback directo.
2. `20261021000100_production_pending_order_columns.sql` (A2): expansion nullable, sin backfill.
3. Diagnosticos READ ONLY y backfill aprobado despues de A2 y antes de A3.
4. `20261021000200_production_payment_shipping_tables.sql` (A3): solo tras backfill 100% completo, validado y aprobado por el dueno de datos.
5. `20261021000300_production_requote_rpcs.sql` (A4): depende de todas las tablas/columnas A3.

## Fase 1: contencion opcional (Ruta B)

**Precondicion:** checkout confirmado activo y riesgo urgente; autorizacion explicita para respuestas fail-closed y cambios backend.

**Pasos:** pausar las llamadas de requote/claim/complete; devolver `unsupported_schema`; preservar eventos en una cola durable y reintentable; actualizar backend para que no interprete el resultado como exito.

**Exito:** no hay reclamos falsos ni eventos descartados. **Aborto:** el backend no puede distinguir/desactivar el flujo o no existe retencion de eventos. **Rollback:** desplegar en conjunto RPC/backend previos y reactivar checkout solo cuando schema y contratos sean compatibles.

**Estado actual:** no activar Fase 1.

## Fase 2: A1 y A2

**Precondiciones:** ledger/esquema reconciliados, backup restaurable probado, nombres de tipo/columnas confirmados, deploy compatible.

**Pasos:** aplicar A1 en su transaccion; verificar enum; aplicar A2 con columnas nullable; verificar columnas/checks; aun no habilitar llamadas.

**Exito:** schema expandido sin afectar el codigo actual. **Aborto:** drift, tipo diferente, migracion inesperada o lock/tiempo excesivo. **Rollback:** dejar valores enum sin uso; retirar columnas solo si ninguna version las usa y no hay datos, con autorizacion.

## Fase 3: backfill y aprobacion previa a A3

**Precondiciones:** A1/A2 verificadas; fuentes de idempotency/hash y catalogo de logistica aprobadas; no convertir historicos a `pending_payment`.

**Pasos:** diagnosticos READ ONLY; backfill aprobado de expiries, UUID/hash y metadata de productos por lotes; resolver nulos/duplicados/variantes; revisar conteos, muestras y reporte firmado. Preparar el archivo de rates para carga posterior, sin cargarlos aun porque `shipping_rates` no existe hasta A3.

**Exito:** 100% de filas requeridas completadas, sin excepciones, validacion dual y aprobacion nominal del dueno de datos. **Aborto:** cualquier dato inferido, discrepancy o conteo distinto de cero. **Rollback:** pausar lotes, conservar log/snapshot y corregir hacia adelante; restauracion requiere aprobacion separada.

## Fase 4: A3 tablas y constraints

**Precondiciones:** backfill 100% completo, validado y aprobado; reporte firmado; no quedan nulos/duplicados/variantes sin resolucion.

**Pasos:** cerrar not-null/unique/FKs de A2; crear las tablas, indices, RLS y policies de A3; rates quedan inactivos.

**Exito:** constraints validos, sin referencias huerfanas y privilegios minimos. **Aborto:** cualquier constraint no validable, drift o policy/grant inesperado. **Rollback:** retirar tablas nuevas solo si vacias y sin dependencias; si contienen datos, conservar y corregir hacia adelante.

## Fase 5: A4 RPC/ACL y carga inactiva de rates

**Precondiciones:** A3 verificada; base event RPC de diez argumentos revisada; audit_logs.entity_id uuid; definiciones previas exportadas; backend compatible; archivo de rates aprobado.

**Pasos:** instalar las cinco funciones con SECURITY DEFINER, search_path vacio, guard service_role, locks ordenados y ACL explicitas; despues cargar rates `is_active=false` y validar rutas, bandas, vigencia y calculos.

**Exito:** firmas/ACL exactas, cero EXECUTE PUBLIC, rates revisados por logistica y finanzas pero aun inactivos. **Aborto:** incompatibilidad de firma, permiso, referencia o rate. **Rollback:** restaurar RPC/ACL exportadas; conservar rates inactivos y corregir hacia adelante.

## Fase 6: activacion gradual y monitoreo

**Precondiciones:** fases 2-5 aceptadas, aprobacion nominal de logistica y finanzas para activar rates, backend/UX listo, responsables de pagos/logistica disponibles.

**Pasos:** activar rates aprobados y feature flag/cohorte pequena; observar conflictos, claims, importes, reservas, webhooks, locks y latencia; ampliar gradualmente.

**Exito:** una sesion y una quote por pedido como maximo, importes coherentes, cero estados parciales/deadlocks, eventos no perdidos y stock consistente. **Aborto:** discrepancia, retry storm, eventos no conciliados, lock timeout o regresion de checkout. **Rollback:** apagar feature flag, mantener datos historicos, volver a version compatible y reconciliar eventos pendientes.

## Pruebas y aprobaciones

Staging debe cubrir reprice, confirmacion de total, idempotencia, quote vencida/consumida, datos de producto cambiados, inventario, carreras claim/reprice/complete, eventos duplicados/tardios, importes/moneda, ACL/RLS, rollback y contencion real. No usar servicios externos en pruebas de logica.

Produccion despues de cada fase: solo lecturas de ledger, columnas, enums, constraints, indices, RLS/policies, firmas, owner, search_path y ACL; conteos agregados de backfill. Cualquier prueba que escriba o invoque RPC requiere aprobacion aparte.

Aprobacion requerida antes de cada fase: proyecto/ventana/artefacto exactos; backfill y semantica historica; saneamiento de variants/items; rates y firma nominal de logistica/finanzas; RPC/ACL; activacion checkout; pruebas de escritura; y plan/criterio de rollback.
