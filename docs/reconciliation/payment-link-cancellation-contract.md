# Contrato de cancelacion de Payment Link

Este contrato conecta el endpoint de pedidos con Wompi y `public.cancel_pending_order`. La base de datos no hace llamadas HTTP: solo confia en evidencia reciente enviada por el backend autenticado con `service_role`.

## Verificacion externa obligatoria

Para cada intento con `provider_session_type = 'payment_link'`:

1. El backend usa el ambiente Wompi configurado para la sesion y hace `PATCH /v1/payment_links/{payment_link_id}` con `{"active":false}`.
2. Lee el mismo recurso con `GET /v1/payment_links/{payment_link_id}` y exige coincidencia del ID y `data.active = false`.
3. Consulta `GET /v1/transactions?from_date=YYYY-MM-DD&until_date=YYYY-MM-DD&page=N&page_size=100` desde la fecha de creacion del enlace hasta hoy UTC. Recorre todas las paginas indicadas por `meta.pagination.total_pages`, hasta el limite defensivo de 100 paginas. Una respuesta truncada, sin paginacion valida, timeout, error HTTP o ID/cuenta/importe/moneda discordante significa estado desconocido.
4. Filtra transacciones por `payment_link_id`. Solo se considera seguro cancelar si todas las asociadas son `DECLINED`, `ERROR` o `VOIDED`. `PENDING` bloquea; `APPROVED` bloquea y se trata como pago aprobado. Cualquier otro estado bloquea.
5. Hace un segundo `GET` del link al terminar el recorrido y exige `active = false`. Asi no se acepta un link reactivado durante la consulta.

Los endpoints corresponden al API Wompi Colombia: [links de pago](https://docs.wompi.co/docs/colombia/links-de-pago/) y [referencia OpenAPI](https://api.swaggerhub.com/apis/waybox/wompi/1.2.0/swagger.json). Se usa la llave privada solo en backend. La creacion de links nuevos envia la referencia interna del intento en el campo `reference`; el escaneo por `payment_link_id` tambien cubre sesiones antiguas sin esa referencia. No se usa el navegador, webhook no verificado ni `expires_at` local como prueba de estado final.

## Datos RPC

Firma: `cancel_pending_order(p_order_id uuid, p_user_id uuid, p_provider_verifications jsonb)`.

El backend envía un arreglo con un elemento por cada link guardado:

```json
{
  "provider_session_id": "<id-del-link>",
  "reference": "<referencia-del-intento>",
  "link_active": false,
  "transactions_terminal": true,
  "verified_at": "<timestamp-UTC-reciente>"
}
```

La RPC exige rol JWT `service_role`, usuario dueño, pedido `pending_payment`, lock advisory y locks de filas de pedido/intentos/pagos/reservas. Rechaza evidencia incompleta, repetida, de otro link, activa, no terminal o con más de dos minutos. Un intento en `creating`, `ready` u `outcome_unknown` sin ID de link verificable queda bloqueado. Comprueba pagos aprobados antes de cambiar estados. Solo entonces cambia intentos pendientes a terminal, pagos pendientes a `voided`, marca reservas activas como `released` sin borrarlas y cambia el pedido a `cancelled`.

Retornos: `cancelled` (incluye repeticion idempotente), `not_found_or_not_owned`, `state_conflict`, `payment_approved`, `payment_link_active`, `payment_link_unknown` o `invalid_request`. No se revela si un pedido ajeno existe.

La actualizacion del proveedor y Postgres no forman una transaccion distribuida. Por eso el backend cierra y vuelve a comprobar el link antes de la RPC; todo resultado remoto incompleto conserva reservas y estado del pedido. Si Wompi devuelve una aprobacion posterior, el flujo de conciliacion existente debe poner el pedido en revision, no reabrir ni consumir silenciosamente inventario.