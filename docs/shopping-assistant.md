# Asistente Urban Sport

## Arquitectura actual

- El frontend monta una sola instancia de `src/app/components/ShoppingAssistant.tsx` desde `src/app/App.tsx`.
- Conserva `/api/chat` como contrato estable con `sendMessage`, `sessionId`, `chatInput` y `output`.
- Vercel actúa como proxy seguro hacia la Supabase Edge Function `urban-chatbot`.
- La Edge Function verifica Turnstile, firma de sesión, límites persistentes y catálogo real.
- Gemini genera la respuesta comercial y solo recibe hasta tres productos reales como contexto derivado de herramientas.
- El sistema no modifica el carrito, checkout, pedidos, usuarios ni inventario.
- Las tallas se presentan como "tallas listadas" y no confirman stock por variante.

La implementación no usa n8n, Render, ngrok, Neon ni servicios locales permanentes.

## Variables del servidor

Consulta [docs/chatbot/variables.md](chatbot/variables.md). Los secretos están en Vercel/Supabase, nunca con prefijo `VITE_`.

Variables nuevas principales:

```env
GEMINI_API_KEY=
GEMINI_MODEL=
CHAT_SESSION_SIGNING_KEY=
CHATBOT_PROXY_TOKEN=
TURNSTILE_SECRET_KEY=
CHATBOT_FUNCTION_URL=
```

El identificador `GEMINI_MODEL` debe confirmarse en la cuenta activa. La exportación n8n mencionó `models/gemini-3.1-flash-lite`, pero no acredita disponibilidad ni cuota actual.

## Prueba local

Sin secretos, el chat debe fallar cerrado. Las pruebas repetidas usan mocks para Gemini y Turnstile.

```powershell
npm.cmd test
npm.cmd run typecheck
Push-Location api
npm.cmd test
npm.cmd run typecheck
Pop-Location
```

No imprimas claves ni ejecutes pruebas reales contra la cuota hasta contar con autorización y verificar el ambiente.

## Validación en Vercel Preview

1. Confirmar que el proyecto Preview usa el proyecto Supabase de staging, no Production.
2. Configurar Gemini, Turnstile y la firma de sesión como secretos de la Edge Function.
3. Configurar `CHATBOT_FUNCTION_URL`, `CHATBOT_PROXY_TOKEN` y `TURNSTILE_SECRET_KEY` solo en Preview/Vercel.
4. Confirmar el modelo exacto y cuota Gemini en la cuenta antes de probar.
5. Usar datos sintéticos y una sola prueba real reducida.
6. Confirmar HTTP 429, timeout y proveedor caído sin revelar secretos ni datos personales.

Vercel Hobby no debe considerarse aprobado para uso comercial sin verificar el plan y las condiciones vigentes. La implementación no activa facturación ni pagos.

## Envíos, pagos y cambios

- Envíos: cobertura, tarifa y plazo se confirman con la cotización vigente.
- Cambios/devoluciones: dentro de 30 días desde entrega, sujeto a las condiciones visibles y revisión por WhatsApp.
- Seguimiento, reclamos y garantías: derivación a WhatsApp, sin afirmar acceso al pedido.
- Pagos: no solicita ni registra tarjetas, contraseñas, documentos o datos bancarios.

## WhatsApp

El panel mantiene el botón configurado con los datos públicos de la tienda. El enlace prepara el mensaje, no envía el historial ni adjunta datos personales.
