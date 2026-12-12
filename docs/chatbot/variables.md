# Variables del chatbot

## Supabase Edge Secrets

| Variable | Tipo | Origen | Estado |
| --- | --- | --- | --- |
| `GEMINI_API_KEY` | Secreta | Google AI Studio / cuenta Gemini autorizada | Pendiente |
| `GEMINI_MODEL` | Configuración | Identificador exacto comprobado en la cuenta | Pendiente |
| `TURNSTILE_SECRET_KEY` | Secreta | Cloudflare Turnstile | Reutilizar si existe; pendiente |
| `CHAT_SESSION_SIGNING_KEY` | Secreta | Generar fuera del repositorio con al menos 32 bytes aleatorios | Pendiente |
| `CHATBOT_PROXY_TOKEN` | Secreta | Generar fuera del repositorio y compartir solo con Vercel | Pendiente |
| `CHAT_ALLOWED_ORIGINS` | Configuración | Orígenes HTTPS/publicidad aprobados y localhost para pruebas | Configurable |
| `CHAT_PROXY_ALLOWED_ORIGINS` | Configuración de servidor Vercel | Lista exacta, separada por comas, de orígenes HTTPS autorizados para el proxy; no admite patrones | Configurable |
| `CHAT_SESSION_LIMIT_PER_MINUTE` | Configuración | Valor operativo inicial `5` | Opcional |
| `CHAT_IP_LIMIT_PER_MINUTE` | Configuración | Valor operativo inicial `10` | Opcional |
| `CHAT_GLOBAL_LIMIT_PER_DAY` | Configuración | Valor operativo inicial `100` | Opcional |
| `CHAT_MAX_CONCURRENT` | Configuración | Valor operativo inicial `2` | Opcional |
| `SUPABASE_URL` | Secreta/configurada por Supabase | Valor automático del runtime Edge | Administrado por Supabase |
| `SUPABASE_SERVICE_ROLE_KEY` | Secreta | Valor automático protegido del runtime Edge | Administrado por Supabase |

No incluir los valores en Git, logs, bundles frontend ni mensajes de chat.

## Preview

Configura estas variables en Vercel únicamente para el entorno Preview:

| Variable | Tipo | Uso |
| --- | --- | --- |
| `CHATBOT_FUNCTION_URL` | Configuración | URL HTTPS de la Edge Function de staging |
| `CHATBOT_PROXY_TOKEN` | Secreta server-side | Debe coincidir con `CHATBOT_PROXY_TOKEN` de la Edge Function; usa un valor largo, aleatorio y exclusivo de staging |
| `VITE_TURNSTILE_SITE_KEY` | Pública | Site key de prueba del widget Turnstile |
| `CHAT_PROXY_ALLOWED_ORIGINS` | Configuración server-side | Origen HTTPS exacto del Preview; sin comodines ni sufijos parciales |

No pongas `CHATBOT_PROXY_TOKEN` en variables con prefijo `VITE_`, código frontend, logs ni el navegador. El Preview debe usar credenciales y servicios de staging.

## Production

| Variable | Tipo | Uso |
| --- | --- | --- |
| `CHATBOT_FUNCTION_URL` | Configuración | URL HTTPS de la Edge Function de staging/production |
| `CHATBOT_PROXY_TOKEN` | Secreta | Debe coincidir exactamente con el secreto de la Edge Function |
| `VITE_TURNSTILE_SITE_KEY` | Pública | Site key del widget visible/invisible; no es secreto |
| `CHAT_PROXY_ALLOWED_ORIGINS` | Configuración server-side | Lista exacta de orígenes HTTPS aprobados para el proxy |

Las demás variables Gemini y Supabase pertenecen a la Edge Function, no al frontend ni a Vercel.

No agregar `GEMINI_API_KEY`, `CHAT_SESSION_SIGNING_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, contraseñas o tokens con prefijo `VITE_`.

## Modelo

No configurarlo hasta comprobar con la cuenta autorizada:

- que el modelo exacto existe;
- que admite la API REST usada;
- que soporta function calling;
- qué cuota gratuita aplicable tiene;
- cuáles son los límites reales por minuto y por día.

La documentación anterior con `models/gemini-3.1-flash-lite` es evidencia del flujo n8n exportado, no una confirmación actual de disponibilidad.
