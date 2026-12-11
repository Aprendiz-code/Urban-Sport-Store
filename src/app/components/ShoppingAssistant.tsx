import { useEffect, useRef, useState, type FormEvent, type ReactNode } from 'react';
import { MessageCircle, Send, X, ExternalLink, PackageSearch, RotateCcw, Minimize2 } from 'lucide-react';
import { buildWhatsAppUrl, STORE_CONFIG } from '../store-config';

const WHATSAPP_URL = buildWhatsAppUrl(STORE_CONFIG.contact.whatsapp, 'la página actual');
const INACTIVITY_LIMIT_MS = 7 * 60 * 1000;
const INITIAL_ASSISTANT_MESSAGE = '¡Hola! 👋 Bienvenido a Urban Sport Store. Soy parte del equipo de ventas y estoy aquí para ayudarte a encontrar tus tenis favoritos. ¿Qué estás buscando hoy?';

type AssistantSource = 'gemini' | 'catalog' | 'fallback';
type ChatProduct = {
  id: string;
  name: string;
  brand: string;
  price: number;
  image: string | null;
  slug: string | null;
  category: string | null;
  sizes: string[];
  colors?: string[];
  description?: string;
  specifications?: Array<{ name: string; value: string }>;
  stock: number | null;
  url: string;
};
type ChatMessage = {
  role: 'user' | 'assistant';
  text: string;
  source?: AssistantSource;
  products?: ChatProduct[];
};

function formatCop(value: number) {
  return new Intl.NumberFormat('es-CO', {
    style: 'currency',
    currency: 'COP',
    maximumFractionDigits: 0,
  }).format(value);
}

function safeMarkdown(text: string): ReactNode[] {
  const clean = text.replace(/<[^>]*>/g, '');
  const pattern = /(!\[([^\]\n]{1,160})\]\((https?:\/\/[^\s)]+)\))|(\[([^\]\n]{1,160})\]\((https?:\/\/[^\s)]+)\))|(\*\*([^*\n]{1,160})\*\*)|(\bhttps?:\/\/[^\s]+)/g;
  const nodes: ReactNode[] = [];
  let cursor = 0;
  for (const match of clean.matchAll(pattern)) {
    const index = match.index ?? 0;
    if (index > cursor) nodes.push(clean.slice(cursor, index));
    if (match[1]) {
      nodes.push(<img key={index} src={match[3]} alt={match[2] || 'Producto'} className="my-2 max-h-64 w-full rounded-md object-contain" loading="lazy" referrerPolicy="no-referrer" />);
    } else if (match[4]) {
      nodes.push(<a key={index} href={match[6]} target="_blank" rel="noopener noreferrer" className="font-bold underline underline-offset-2">{match[5]}</a>);
    } else if (match[7]) {
      nodes.push(<strong key={index}>{match[8]}</strong>);
    } else if (match[9]) {
      nodes.push(<a key={index} href={match[9]} target="_blank" rel="noopener noreferrer" className="break-all font-bold underline underline-offset-2">{match[9]}</a>);
    }
    cursor = index + match[0].length;
  }
  if (cursor < clean.length) nodes.push(clean.slice(cursor));
  return nodes;
}

export default function ShoppingAssistant() {
  const [open, setOpen] = useState(false);
  const [message, setMessage] = useState('');
  const [loading, setLoading] = useState(false);
  const [messages, setMessages] = useState<ChatMessage[]>([{ role: 'assistant', text: INITIAL_ASSISTANT_MESSAGE }]);
  const [sessionId, setSessionId] = useState(() => {
    const saved = localStorage.getItem('urban-chat-session-id');
    return saved && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(saved)
      ? saved
      : crypto.randomUUID();
  });
  const [sessionToken, setSessionToken] = useState(() => localStorage.getItem('urban-chat-session-token') ?? '');
  const [turnstileToken, setTurnstileToken] = useState('');
  const inactivityTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const triggerRef = useRef<HTMLButtonElement>(null);
  const panelRef = useRef<HTMLDivElement>(null);
  const messagesRef = useRef<HTMLDivElement>(null);
  const inputRef = useRef<HTMLInputElement>(null);

  const resetInactivityTimer = () => {
    if (inactivityTimerRef.current) clearTimeout(inactivityTimerRef.current);
    inactivityTimerRef.current = setTimeout(() => {
      setMessages([{ role: 'assistant', text: INITIAL_ASSISTANT_MESSAGE }]);
      setMessage('');
      setLoading(false);
      setOpen(false);
      inactivityTimerRef.current = null;
      requestAnimationFrame(() => triggerRef.current?.focus());
    }, INACTIVITY_LIMIT_MS);
  };

  useEffect(() => {
    if (!open) return;
    resetInactivityTimer();
    inputRef.current?.focus();
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') {
        setOpen(false);
        triggerRef.current?.focus();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open]);

  useEffect(() => {
    const frame = requestAnimationFrame(() => {
      const container = messagesRef.current;
      if (container) {
        container.scrollTo({ top: container.scrollHeight, behavior: 'smooth' });
      }
    });
    return () => cancelAnimationFrame(frame);
  }, [messages]);

  useEffect(() => () => {
    if (inactivityTimerRef.current) clearTimeout(inactivityTimerRef.current);
  }, []);

  useEffect(() => {
    const siteKey = import.meta.env.VITE_TURNSTILE_SITE_KEY as string | undefined;
    if (!open || !siteKey) return;
    const existing = document.querySelector<HTMLScriptElement>('script[data-urban-turnstile]');
    const renderWidget = () => {
      const turnstile = (window as unknown as { turnstile?: { render: (container: string, options: Record<string, unknown>) => unknown } }).turnstile;
      if (!turnstile) return;
      turnstile.render('#urban-turnstile', {
        sitekey: siteKey,
        callback: (token: string) => setTurnstileToken(token),
        'expired-callback': () => setTurnstileToken(''),
        size: 'invisible',
      });
    };
    if (existing) {
      renderWidget();
      return;
    }
    const script = document.createElement('script');
    script.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js';
    script.async = true;
    script.dataset.urbanTurnstile = 'true';
    script.onload = renderWidget;
    document.head.appendChild(script);
  }, [open]);

  const close = () => {
    setOpen(false);
    requestAnimationFrame(() => triggerRef.current?.focus());
  };

  const send = async (text: string) => {
    resetInactivityTimer();
    const clean = text.replace(/\u0000/g, '').replace(/\s+/g, ' ').trim().slice(0, 1200);
    if (!clean || loading) return;

    setMessages((current) => [...current, { role: 'user', text: clean }]);
    setMessage('');
    setLoading(true);
    const idempotencyKey = `${Date.now()}-${crypto.randomUUID().replaceAll('-', '').slice(0, 16)}`;

    try {
      const response = await fetch('/api/chat', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'sendMessage',
          sessionId,
          chatInput: clean,
          idempotencyKey,
          ...(sessionToken ? { sessionToken } : {}),
          ...(turnstileToken ? { turnstileToken } : {}),
        }),
      });
      const payload = await response.json() as { ok?: boolean; output?: string; error?: string; sessionToken?: string; products?: ChatProduct[] };

      if (!response.ok || typeof payload.output !== 'string') {
        throw new Error(payload.error || 'El asistente no está disponible.');
      }

      if (typeof payload.sessionToken === 'string') {
        setSessionToken(payload.sessionToken);
        localStorage.setItem('urban-chat-session-id', sessionId);
        localStorage.setItem('urban-chat-session-token', payload.sessionToken);
      }
      setMessages((current) => [...current, {
        role: 'assistant',
        text: (payload.output as string).slice(0, 12000),
        source: 'gemini',
        products: Array.isArray(payload.products) ? payload.products : [],
      }]);
    } catch {
      setMessages((current) => [...current, {
        role: 'assistant',
        text: WHATSAPP_URL
          ? 'En este momento no podemos atender tu consulta por el chat. Puedes comunicarte directamente con uno de nuestros asesores por WhatsApp.'
          : 'En este momento no podemos atender tu consulta por el chat. Intenta nuevamente más tarde.',
        source: 'fallback',
        products: [],
      }]);
    } finally {
      setLoading(false);
    }
  };

  const startNewConversation = () => {
    const nextSessionId = crypto.randomUUID();
    setSessionId(nextSessionId);
    setSessionToken('');
    localStorage.setItem('urban-chat-session-id', nextSessionId);
    localStorage.removeItem('urban-chat-session-token');
    setMessages([{ role: 'assistant', text: INITIAL_ASSISTANT_MESSAGE }]);
    setMessage('');
    setLoading(false);
    resetInactivityTimer();
    requestAnimationFrame(() => inputRef.current?.focus());
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    void send(message);
  };

  return (
    <>
      {!open && (
        <button
          ref={triggerRef}
          type="button"
          onClick={() => {
            setOpen(true);
            resetInactivityTimer();
          }}
          aria-label="Abrir chat con un asesor de ventas"
          aria-expanded="false"
          aria-controls="urban-sport-assistant"
          title="Chat con un asesor de ventas"
          style={{ right: '12px', bottom: 'max(16px, env(safe-area-inset-bottom))' }}
          className="fixed z-[70] flex h-12 w-12 items-center justify-center rounded-full border border-white/70 bg-[#bfdbfe] text-[#0b1220] shadow-[0_8px_24px_rgba(30,58,138,.28)] ring-offset-2 transition-transform duration-200 hover:-translate-y-0.5 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#1e3a8a] sm:bottom-5 sm:right-5"
        >
          <MessageCircle size={22} strokeWidth={2} aria-hidden="true" />
        </button>
      )}

      {open && (
        <div
          id="urban-sport-assistant"
          ref={panelRef}
          role="dialog"
          aria-modal="false"
          aria-labelledby="assistant-title"
          className="fixed bottom-[84px] right-3 z-[70] flex h-[min(620px,calc(100dvh-104px))] w-[calc(100%-24px)] max-w-[384px] flex-col overflow-hidden rounded-lg border border-slate-200 bg-white shadow-[0_18px_55px_rgba(15,23,42,.24)] sm:bottom-[92px] sm:right-5"
        >
          <header className="flex min-h-16 items-center justify-between border-b border-slate-200 bg-[#0b1220] px-4 text-white">
            <div>
              <p className="text-xs font-semibold uppercase tracking-[0.08em] text-blue-200">Urban Sport Store</p>
              <h2 id="assistant-title" className="font-display text-lg leading-tight">Chat con asesor de ventas</h2>
            </div>
            <div className="flex items-center gap-1">
              <button type="button" onClick={startNewConversation} aria-label="Iniciar una nueva conversación" title="Nueva conversación" className="flex h-10 w-10 items-center justify-center rounded-md text-white hover:bg-white/10 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white">
                <RotateCcw size={18} aria-hidden="true" />
              </button>
              <button type="button" onClick={close} aria-label="Minimizar asistente" title="Minimizar" className="flex h-10 w-10 items-center justify-center rounded-md text-white hover:bg-white/10 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white">
                <Minimize2 size={18} aria-hidden="true" />
              </button>
              <button type="button" onClick={close} aria-label="Cerrar asistente" title="Cerrar" className="flex h-10 w-10 items-center justify-center rounded-md text-white hover:bg-white/10 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white">
                <X size={20} aria-hidden="true" />
              </button>
            </div>
          </header>

          <div ref={messagesRef} className="flex-1 overflow-y-auto px-3 py-3" aria-live="polite">
            <div className="space-y-3">
              {messages.map((item, index) => (
                <div key={`${item.role}-${index}`}>
                  <div className={`max-w-[88%] rounded-lg px-3 py-2 text-sm leading-relaxed ${item.role === 'user' ? 'ml-auto bg-[#1e3a8a] text-white' : 'bg-slate-100 text-slate-800'}`}>
                    {item.role === 'assistant' ? safeMarkdown(item.text) : item.text}
                  </div>
                  {item.products && item.products.length > 0 && (
                    <div className="mt-2 space-y-2">
                      {item.products.map((product) => (
                        <a
                          key={product.id}
                          href={product.url}
                          className="flex min-h-[72px] gap-3 rounded-md border border-slate-200 bg-white p-2 text-slate-900 hover:border-blue-300 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#1e3a8a]"
                        >
                          {product.image ? (
                            <img src={product.image} alt="" className="h-14 w-14 shrink-0 rounded-md object-cover" />
                          ) : (
                            <span className="flex h-14 w-14 shrink-0 items-center justify-center rounded-md bg-slate-100 text-slate-400"><PackageSearch size={20} aria-hidden="true" /></span>
                          )}
                          <span className="min-w-0 flex-1">
                            <span className="block truncate text-sm font-bold">{product.name}</span>
                            <span className="block text-sm font-semibold text-[#1e3a8a]">{formatCop(product.price)}</span>
                            {product.sizes.length > 0 && <span className="block text-xs text-slate-500">Tallas listadas: {product.sizes.slice(0, 6).join(', ')}</span>}
                          </span>
                          <ExternalLink size={16} className="mt-1 shrink-0 text-slate-400" aria-hidden="true" />
                        </a>
                      ))}
                    </div>
                  )}
                </div>
              ))}
              {loading && (
                <p role="status" className="rounded-md bg-blue-50 px-3 py-2 text-xs font-semibold text-[#1e3a8a]">
                  Estoy revisando las mejores opciones para tu compra... 👟
                </p>
              )}
            </div>
          </div>

          {WHATSAPP_URL && (
            <div className="border-t border-slate-200 px-3 pt-2">
              <a
                href={WHATSAPP_URL}
                target="_blank"
                rel="noopener noreferrer"
                onClick={(event) => {
                  const pageTitle = document.querySelector<HTMLElement>('#main-content h1, main h1')?.textContent?.trim() || document.title || 'la tienda';
                  const contextualHref = buildWhatsAppUrl(STORE_CONFIG.contact.whatsapp, pageTitle);
                  if (contextualHref) event.currentTarget.href = contextualHref;
                }}
                className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-md border border-[#16a34a] text-sm font-bold text-[#166534] hover:bg-green-50 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#16a34a]"
              >
                <MessageCircle size={17} aria-hidden="true" />
                Hablar con un asesor por WhatsApp
              </a>
            </div>
          )}

          <form onSubmit={submit} className="border-t border-slate-200 bg-white p-3">
            <div id="urban-turnstile" aria-hidden="true" />
            <p className="mb-2 text-[11px] leading-4 text-slate-500">No envíes datos personales, contraseñas ni información bancaria. La conversación automática expira después de 24 horas.</p>
            <div className="flex gap-2">
              <label htmlFor="assistant-message" className="sr-only">Mensaje para el asistente</label>
              <input
                ref={inputRef}
                id="assistant-message"
                value={message}
                onChange={(event) => {
                  setMessage(event.target.value);
                  resetInactivityTimer();
                }}
                maxLength={1200}
                placeholder="Ej. Tenis talla 40 por menos de $300.000"
                className="min-h-11 min-w-0 flex-1 rounded-md border border-slate-300 px-3 text-sm text-slate-900 placeholder:text-slate-400 focus:border-[#1e3a8a] focus:outline-none focus:ring-2 focus:ring-[#bfdbfe]"
              />
              <button
                type="submit"
                disabled={loading || !message.trim()}
                aria-label="Enviar mensaje"
                className="flex h-11 w-11 shrink-0 items-center justify-center rounded-md bg-[#1e3a8a] text-white hover:bg-[#0b1220] disabled:cursor-not-allowed disabled:opacity-50 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#1e3a8a] focus-visible:ring-offset-2"
              >
                <Send size={18} aria-hidden="true" />
              </button>
            </div>
          </form>
        </div>
      )}
    </>
  );
}
