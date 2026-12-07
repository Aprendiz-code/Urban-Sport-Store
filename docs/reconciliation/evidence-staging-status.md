# Estado de staging

**Consulta:** 2026-12-07, solo lectura, con `supabase.cmd` y `--remote=iimhnkwbbpqidlzvrnaa`; workdir `supabase-staging`. No se ejecuto `supabase link` ni se cambio el vinculo local.

## Ledger remoto

El ledger remoto devuelve **26 versiones registradas**:

```text
0001
20260723000200
20260723171916
20260724000000
20260725
20260725000000
20260725000100
20260727000000
20260727123000
20260728002000
20260729000000
20261002160428
20261002170000
20261002170100
20261002170200
20261002170300
20261002170400
20261004042242
20261004142523
20261005135455
20261005152233
20261021000300
20261021221516
20261024000000
20261201000001
20261207000000
```

## Comparacion con el workdir

El workdir `supabase-staging/supabase/migrations/` contiene 17 archivos. `20261207000000` es la unica version de esa lista que aparece tambien en el ledger; las otras 16 son locales y no estan registradas en ese resultado remoto:

```text
20261009000000  20261010000000  20261011000000
20261012000000  20261013000000  20261013193319
20261013201643  20261013215711  20261014000000
20261015000100  20261015000200  20261015000400
20261015000500  20261018000000  20261021020000
20261021030000
```

Este desfase no autoriza a aplicar ni reparar versiones. El comando informo el proyecto `urban-sport-staging` y el ref esperado, junto con la etiqueta de entorno `production`; esa etiqueta corresponde al entorno/branch que reporto la CLI y no cambia la identidad del proyecto consultado.

## Tablas publicas presentes

Una consulta read-only a `information_schema.tables` devolvio 21 tablas:

```text
addresses                 audit_logs
cart_items                carts
categories                home_content
inventory_reservations    newsletter_subscribers
order_items               orders
payment_attempts          payment_events
payments                  product_images
product_variants          products
profiles                  shipping_quotes
shipping_rate_audit       shipping_rates
store_settings
```

La consulta solo devuelve nombres, no datos de filas. La presencia de tablas no verifica que las funciones, permisos, RLS, datos sinteticos o integracion Wompi esten correctos; esos puntos requieren las pruebas de [plan-validation-staging.md](plan-validation-staging.md). Esta captura no acredita por si sola que DB, Auth, Storage y Vercel Preview esten aislados entre si.