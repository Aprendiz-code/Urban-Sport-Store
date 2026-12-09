# Gate E2E: Fase 1

- El gate ejecuta 6/13 casos aprobados: 5 de `checkout-shipping-quote` y 1 de `storefront-product-gallery`.
- Los 7 casos admin existentes quedan pendientes para Fase 2: 1 de navegación, 5 de API y 1 flujo admin.
- El inventario aprobado contiene 13 casos en 5 archivos. Los filtros de Playwright excluyen explícitamente los casos admin del gate.
- No hay pruebas omitidas silenciosamente: cada exclusión se declara con el filtro CI o `testIgnore`.
- `e2e/tests/admin-product-category.spec.ts` contiene 3 casos sin seguimiento. Está excluido explícitamente con `testIgnore`; no forma parte del inventario aprobado, no se modifica ni se elimina.
- El servidor E2E inicia sólo Vite en `127.0.0.1:5173`, con URL/API y credenciales Supabase sintéticas para ese proceso. No se inicia API, Supabase, Storage ni Wompi, ni se usan proyectos o credenciales remotos.
- Las solicitudes API reconocidas se simulan; sólo se continúa con recursos del Vite local y se abortan solicitudes externas no reconocidas.