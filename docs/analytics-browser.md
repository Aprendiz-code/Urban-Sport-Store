# Medición de comercio en navegador

## Consentimiento

GA4 (categoría **Analítica**) y Meta Pixel (categoría **Marketing**) son opt-in independientes. Ambas empiezan desactivadas; la interfaz ofrece aceptar todo, rechazar todo o configurar cada categoría, y permite reabrir las preferencias desde el pie de página. Este consentimiento es independiente del newsletter.

Sin consentimiento no se descarga la etiqueta correspondiente ni se envían solicitudes al proveedor. Al retirar una categoría se bloquean sus eventos futuros y se envía la instrucción de revocación disponible. Una etiqueta ya descargada no se puede retirar de memoria desde la aplicación y las cookies de terceros existentes no se borran desde aquí; su expiración depende del proveedor y del navegador.

El consentimiento se guarda en `localStorage` como dos booleanos. Tras una confirmación de pago del backend, también se guarda localmente un marcador de pedido para impedir que el mismo pago se mida tras recargas o retornos repetidos. Ese marcador no se envía a proveedores cuando falta consentimiento. Si el navegador no permite persistirlo, se omite la conversión para evitar duplicados. No se reproducen eventos ocurridos antes de aceptar. Revisar el texto, retención y base aplicable con el responsable y asesoría legal antes del despliegue; la implementación no certifica cumplimiento legal.

## Disparadores y payloads

| GA4 | Meta Pixel | Disparador de éxito |
| --- | --- | --- |
| `view_item` | `ViewContent` | Se renderiza una ficha con producto válido. |
| `add_to_cart` | `AddToCart` | La variante pasa las validaciones de stock/talla y se agrega al carrito. |
| `begin_checkout` | `InitiateCheckout` | Se monta el checkout con al menos un artículo; abrir el drawer del carrito no cuenta. |
| `purchase` | `Purchase` | El endpoint de retorno confirma `paid` y reconciliación `applied`; no se infiere desde el clic, el regreso a la tienda ni un estado pendiente/fallido. |

Ejemplos ilustrativos, con datos ficticios y sin información personal:

```json
{
  "event": "view_item",
  "currency": "COP",
  "value": 190000,
  "items": [{
    "item_id": "SKU-410-GRY-US7",
    "item_name": "Fresh Foam 410",
    "item_brand": "New Balance",
    "item_category": "Tenis Mujer",
    "item_variant": "US 7 / Gris",
    "price": 190000,
    "quantity": 1
  }]
}
```

```json
{
  "event": "purchase",
  "transaction_id": "ORD-20261210-123",
  "currency": "COP",
  "value": 190000,
  "shipping": 12000,
  "discount": 10000,
  "items": [{
    "item_id": "SKU-410-GRY-US7",
    "item_name": "Fresh Foam 410",
    "item_variant": "US 7 / Gris",
    "price": 200000,
    "quantity": 1
  }]
}
```

`value` es el subtotal de mercancía menos descuentos, en COP y como número, sin formato ni envío. El envío se informa aparte como `shipping`; descuentos como `discount`. Si el backend incorpora impuestos, enviarlos aparte como `tax` y no inferirlos desde el total. Hoy el modelo de pedido no expone un importe de impuestos. Los productos usan SKU de variante cuando existe, nombre/categoría/marca de catálogo y la variante seleccionada; Meta recibe un `eventID` estable derivado del ID interno del pedido, y GA4 recibe `transaction_id` con el número del pedido. Los eventos no incluyen nombres, correos, teléfonos, direcciones ni tokens.

GA4 recibe `page_location` solo como origen y ruta, sin query string ni fragmento. El retorno Wompi captura `order_id` e `id` en memoria y elimina query string y fragmento de la barra de direcciones antes de montar los proveedores; el backend sigue verificando esos parámetros capturados. La aplicación no agrega datos personales o tokens a las URLs de proveedor.

La medición de compra es de navegador: si el backend confirma el pago después de que la persona cierre la página o no vuelve con una sesión autenticada, esta integración puede no registrar la conversión. No representa todos los pedidos y no incluye Meta CAPI.

## Configuración y pruebas locales

Configurar solo en el entorno local los IDs públicos `VITE_GA4_ID` (`G-...`) y `VITE_META_PIXEL_ID` (solo dígitos). Si faltan o no tienen formato válido, la tienda sigue operativa sin inicializar proveedores. En pruebas, usar IDs ficticios y mocks/interceptores; no probar conversiones en propiedades reales.

Verificación manual en DevTools → Network:

1. Abrir la tienda en contexto limpio y filtrar por `googletagmanager.com`, `google-analytics.com` y `connect.facebook.net`.
2. Sin decisión y después de **Rechazar todo**, comprobar que no hay solicitudes a esos dominios.
3. Aceptar solo **Analítica**: deben aparecer solicitudes de GA4 y ninguna de Meta. Repetir en otro contexto aceptando solo **Marketing**: debe ocurrir lo inverso.
4. Retirar cada categoría desde el pie de página y confirmar que no se envían eventos posteriores; las etiquetas ya cargadas/cookies existentes pueden permanecer como se indica arriba.
5. Para eventos, habilitar temporalmente GA4 DebugView con un entorno de prueba y validar los nombres/payloads. En Meta Events Manager usar una fuente/píxel de prueba y su herramienta de eventos de prueba; no usar conversiones de producción.
6. Validar `purchase` con mocks de respuesta del endpoint: `pending`, `failed` y `review_required` no emiten compra; `paid` + `applied` emite una sola vez. Recargar y repetir el retorno no debe duplicarla.

Suites locales: `npm.cmd test`, `npm.cmd run shipping:test`, `npm.cmd run typecheck`, `npm.cmd run build`, y desde `api/`: `npm.cmd test` y `npm.cmd run typecheck`.

## Pendientes antes de desplegar

- Meta CAPI y su deduplicación servidor/navegador quedan fuera de esta fase.
- Confirmar con operaciones qué cuenta debe editar tarifas Coordinadora: desde `e47fa2a`, las pantallas «Ajustes» y «Tarifas de envío» son visibles solo para `OWNER`; esta última usa `GET/POST/PATCH /api/shipping/rates` (alias `GET/POST/PATCH /api/shipping?resource=rates`) y requiere `settings.manage`. La pantalla «Ajustes» es actualmente un placeholder sin endpoint conectado. `users.manage` también es exclusivo de `OWNER`, pero no hay una pantalla ni endpoint de gestión de usuarios implementado.
- Verificar el acceso con la cuenta operativa autenticándose y comprobando que aparecen esas secciones y que `GET /api/shipping/rates` responde `200`; comprobar únicamente el código HTTP en Network, sin abrir ni exportar el cuerpo. Un `403` deja el punto pendiente de decisión operativa; no ampliar permisos desde esta fase.
- Preparar y revisar la migración `consent_at` antes de desplegar el nuevo endpoint de newsletter. Esta fase no aplica esa migración ni despliega el endpoint.