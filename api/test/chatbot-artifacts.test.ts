import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const root = new URL('../../', import.meta.url);

function read(relativePath: string) {
  return readFileSync(new URL(relativePath, root), 'utf8');
}

describe('serverless chatbot artifacts', () => {
  it('replaces n8n/ngrok in runtime code and environment examples', () => {
    const chat = read('api/chat.ts');
    const env = read('api/.env.example');
    expect(chat).not.toContain('URBAN_CHAT');
    expect(chat).not.toContain('ngrok');
    expect(chat).not.toContain('n8n');
    expect(env).not.toContain('URBAN_CHAT');
    expect(env).not.toContain('ngrok');
    expect(chat).toContain('CHATBOT_FUNCTION_URL');
  });

  it('adds only the staging migration for chat sessions and limits', () => {
    const migration = read('supabase-staging/supabase/migrations/20261211000000_staging_chatbot_serverless.sql');
    expect(migration).toContain('CREATE TABLE IF NOT EXISTS public.chat_sessions');
    expect(migration).toContain('CREATE TABLE IF NOT EXISTS public.chat_messages');
    expect(migration).toContain("CHECK (role IN ('user', 'assistant'))");
    expect(migration).toContain('p_session_limit integer');
    expect(migration).toContain('p_ip_limit integer');
    expect(migration).toContain('p_global_limit integer');

    const productionChatMigrations = read('supabase/migrations/README.md');
    expect(productionChatMigrations).toContain('Do not use');
  });

  it('implements Gemini, Turnstile, signed sessions and a catalog tool in the Edge function', () => {
    const edge = read('supabase/functions/urban-chatbot/index.ts');
    expect(edge).toContain('GEMINI_API_KEY');
    expect(edge).toContain('GEMINI_MODEL');
    expect(edge).toContain('Consultar_Catalogo');
    expect(edge).toContain('verifyTurnstile');
    expect(edge).toContain('chat_verify_session');
    expect(edge).toContain('chat_consume_request_limits');
  });

  it('preserves the existing frontend contract and privacy controls', () => {
    const assistant = read('src/app/components/ShoppingAssistant.tsx');
    expect(assistant).toContain("fetch('/api/chat'");
    expect(assistant).toContain('sessionToken');
    expect(assistant).toContain('turnstileToken');
    expect(assistant).toContain('No envíes datos personales');
    expect(assistant).not.toContain('URBAN_CHAT');
  });
});
