import { resolveApiBaseUrl } from './api-config';

export function buildNewsletterSubscriptionPayload(email: string, consentAccepted: boolean) {
  if (consentAccepted !== true) {
    throw new Error('Debes aceptar la Política de Privacidad para continuar.');
  }

  return {
    email: email.trim(),
    source: 'homepage',
    consentAccepted: true,
  };
}

export async function subscribeToNewsletter(email: string, consentAccepted: boolean): Promise<void> {
  const body = buildNewsletterSubscriptionPayload(email, consentAccepted);
  const apiRoot = resolveApiBaseUrl(import.meta.env.VITE_API_URL);

  const response = await fetch(`${apiRoot}/newsletter`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  const payload = await response.json().catch(() => null) as {
    error?: { message?: string };
  } | null;

  if (!response.ok) {
    throw new Error(payload?.error?.message ?? "No se pudo registrar el correo. Intenta nuevamente.");
  }
}