# Chatbot serverless de Urban Sport Store

## Estado

La migración conserva el componente visual actual y reemplaza el proxy n8n/ngrok por una arquitectura serverless. El despliegue y la aplicación de migraciones quedan pendientes de autorización.

## Arquitectura

```mermaid
flowchart LR
  UI[ShoppingAssistant React] -->|POST /api/chat| Vercel[Vercel API proxy]
  Vercel -->|proxy secreto| Edge[Supabase Edge Function urban-chatbot]
  Edge -->|catalogo activo| Supabase[(Supabase Postgres)]
  Edge -->|generateContent| Gemini[Google Gemini]
  Edge -->|siteverify| Turnstile[Cloudflare Turnstile]
  Edge --> Session[(chat_sessions / chat_messages)]
  Edge --> Limits[(contadores atomicos)]
```

El frontend conserva el contrato:

```json
{"action":"sendMessage","sessionId":"uuid","chatInput":"mensaje","turnstileToken":"token"}
```

Respuesta:

```json
{"ok":true,"output":"respuesta","sessionToken":"token firmado","products":[]}
```

El endpoint público sigue siendo `/api/chat`. La Edge Function también aplica las reglas de seguridad y no debe considerarse CORS como autenticación.

## Modelo Gemini

`GEMINI_MODEL` debe contener el identificador técnico exacto mostrado por la cuenta autorizada. La exportación n8n anterior mencionó `models/gemini-3.1-flash-lite`, pero no se verificó que siga disponible en la cuenta ni en la API actual. No se fija un modelo alternativo ni se hace fallback a servicios de pago.

La integración usa REST `generateContent` con function calling. Llama una vez como máximo a `Consultar_Catalogo` y realiza como máximo dos ejecuciones del modelo por interacción. No se habilitan Google Search, code execution ni otras herramientas.

## Catálogo

La herramienta consulta únicamente `products.is_active=true`, stock general positivo y variantes activas con stock positivo. Filtra marca, referencia, presupuesto, talla US y categoría. Normaliza mayúsculas, minúsculas y acentos. Ordena por precio y devuelve máximo cinco productos. Los enlaces usan el dominio real de la tienda y no se envían precios, stock ni enlaces inventados.

## Memoria y sesiones

- Sesión pública UUID.
- Token HMAC firmado por el servidor.
- El UUID sin token no autoriza acceso al historial.
- Expiración de 24 horas.
- Últimos diez mensajes por sesión.
- Limpieza de sesiones expiradas en las RPC existentes.
- Sin nombres, correos, teléfonos, direcciones ni datos financieros innecesarios.

## Seguridad

- Turnstile obligatorio en `/api/chat` y en la Edge Function.
- CORS restrictivo además de firma, Turnstile y límites.
- Mensaje máximo 1200 caracteres y solicitud 32 KiB.
- Sanitización de control characters, correos, teléfonos, posibles tarjetas y direcciones obvias.
- No se aceptan cambios de inventario, pedidos, usuarios ni pagos.
- Service role solo en backend.
- Los límites persistentes de sesión, IP y global se implementan en Postgres con RPCs.
- Concurrencia máxima configurable y fail-closed ante RPC o catálogo no disponible.

La migración no aplica RLS ni revokes a `anon/authenticated` para los clientes. Las tablas son accesibles solo por el rol autorizado del backend.

## Límites iniciales

- 5 solicitudes/minuto por sesión.
- 10 solicitudes/minuto por IP.
- 100 solicitudes/globales por día.
- Máximo 2 ejecuciones concurrentes.
- Máximo 1200 caracteres por mensaje.
- Máximo 10 mensajes retenidos.
- Historial máximo 24 horas.

Los contadores se almacenan en tablas persistentes y se pueden ajustar mediante variables de entorno. La cuota real de Gemini y Supabase debe verificarse en las cuentas antes de producción.

## Variables

Consulta [variables.md](./variables.md). Los secretos permanecen en Vercel/Supabase y no llevan prefijo `VITE_` ni se incluyen en archivos versionados.

## Pruebas locales

```powershell
npm.cmd test
npm.cmd run typecheck
npm.cmd run build
Push-Location api
npm.cmd test
npm.cmd run typecheck
Pop-Location
```

Las pruebas actuales usan mocks para Gemini y Turnstile. No se consume una cuota real.

## Despliegue preparado, no ejecutado

1. Crear o seleccionar un proyecto Supabase separado para staging.
2. Revisar la migración `20261211000000_staging_chatbot_serverless.sql` y aplicarla solo después de aprobación específica.
3. Configurar los secretos de Edge: Gemini, Turnstile, firma de sesión y proxy.
4. Desplegar `urban-chatbot` a Preview/staging, no a Production.
5. Configurar el backend Vercel Preview y realizar las pruebas documentadas.
6. Repetir aprobación de Vercel, Supabase y Gemini para Production.

No se ejecutaron despliegues ni migraciones durante la implementación local.

## Rollback

Mantener el endpoint `/api/chat` y devolver `503` al retirar `CHATBOT_FUNCTION_URL`, `CHATBOT_PROXY_TOKEN` o los secretos de Edge. Esto conserva el UI y WhatsApp sin volver a n8n/ngrok. Las tablas nuevas son aditivas; no eliminarlas durante rollback. Suspender sesiones creando una configuración inválida también corta nuevas conversaciones.
