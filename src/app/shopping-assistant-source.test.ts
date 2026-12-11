import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const appSource = readFileSync(new URL('./App.tsx', import.meta.url), 'utf8');
const assistantSource = readFileSync(new URL('./components/ShoppingAssistant.tsx', import.meta.url), 'utf8');
const storeConfigSource = readFileSync(new URL('./store-config.ts', import.meta.url), 'utf8');

describe('shopping assistant UI contract', () => {
  it('mounts the assistant once in App', () => {
    expect(appSource.match(/<ShoppingAssistant \/>/g)).toHaveLength(1);
  });

  it('shows the required labels and quick actions', () => {
    expect(assistantSource).toContain('Abrir chat con un asesor de ventas');
    expect(assistantSource).toContain('Chat con asesor de ventas');
    expect(assistantSource).not.toContain('Escríbenos');
    expect(assistantSource).not.toContain('const QUICK_ACTIONS');
  });

  it('builds the WhatsApp message from configured contact data and current page', () => {
    expect(assistantSource).toContain('Hablar con un asesor por WhatsApp');
    expect(assistantSource).toContain("buildWhatsAppUrl(STORE_CONFIG.contact.whatsapp, 'la página actual')");
    expect(storeConfigSource).toContain('Hola, quiero información sobre ${safeContext}');
    expect(assistantSource).not.toContain('573157760273');
  });

  it('implements Escape and focus handling', () => {
    expect(assistantSource).toContain("event.key === 'Escape'");
    expect(assistantSource).toContain('triggerRef.current?.focus()');
  });

  it('uses the required Urban Sport Store greeting', () => {
    expect(assistantSource).toContain('¡Hola! 👋 Bienvenido a Urban Sport Store');
    expect(assistantSource).toContain('Soy parte del equipo de ventas');
    expect(assistantSource).toContain('¿Qué estás buscando hoy?');
  });

  it('expires conversation history after seven minutes of inactivity', () => {
    expect(assistantSource).toContain('const INACTIVITY_LIMIT_MS = 7 * 60 * 1000');
    expect(assistantSource).toContain('resetInactivityTimer');
    expect(assistantSource).toContain('setMessages([{ role: \'assistant\', text: INITIAL_ASSISTANT_MESSAGE }])');
  });

  it('does not use robotic provider identity in the chat UI', () => {
    expect(assistantSource).not.toContain('Powered by');
    expect(assistantSource).not.toContain('El asistente con IA');
  });

  it('does not expose provider or source labels in conversations', () => {
    expect(assistantSource).not.toContain("groq: 'Groq'");
    expect(assistantSource).not.toContain('Groq",');
    expect(assistantSource).not.toContain('Política verificable');
    expect(assistantSource).not.toContain('Respuesta de respaldo');
  });

  it('moves the conversation viewport only when a new message is added', () => {
    expect(assistantSource).toContain('messagesRef.current');
    expect(assistantSource).toContain('container.scrollTo({ top: container.scrollHeight, behavior: \'smooth\' })');
    expect(assistantSource).toMatch(/\}, \[messages\]\);/);
  });

  it('uses the secure backend endpoint and 1200-character limit', () => {
    expect(assistantSource).toContain("fetch('/api/chat'");
    expect(assistantSource).toContain('maxLength={1200}');
  });

  it('keeps canonical UUID session identifiers and persists a signed server token', () => {
    expect(assistantSource).toContain('const [sessionId, setSessionId] = useState(() => {');
    expect(assistantSource).toContain("localStorage.getItem('urban-chat-session-id')");
    expect(assistantSource).toContain("localStorage.getItem('urban-chat-session-token')");
  });

  it('does not retain n8n or ngrok integration in the frontend', () => {
    expect(assistantSource).not.toContain('n8n');
    expect(assistantSource).not.toContain('ngrok');
    expect(assistantSource).not.toContain('URBAN_CHAT');
  });

  it('does not expose provider secrets in frontend code', () => {
    expect(assistantSource).not.toContain('GROQ_API_KEY');
    expect(assistantSource).not.toContain('gsk_');
  });
});
