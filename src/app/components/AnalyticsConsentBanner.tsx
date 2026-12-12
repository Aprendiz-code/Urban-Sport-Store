import { useEffect, useState } from 'react';
import {
  readAnalyticsConsent,
  saveAnalyticsConsent,
  syncSavedAnalyticsConsent,
  type AnalyticsConsent,
} from '../../lib/analytics';

const NO_CONSENT: AnalyticsConsent = { analytics: false, marketing: false };

export default function AnalyticsConsentBanner() {
  const [consent, setConsent] = useState<AnalyticsConsent | null>(() => readAnalyticsConsent());
  const [draft, setDraft] = useState<AnalyticsConsent>(() => readAnalyticsConsent() ?? NO_CONSENT);
  const [ready, setReady] = useState(false);
  const [configuring, setConfiguring] = useState(false);

  useEffect(() => {
    const saved = syncSavedAnalyticsConsent();
    setConsent(saved);
    setDraft(saved ?? NO_CONSENT);
    setReady(true);

    const openPreferences = () => {
      setDraft(readAnalyticsConsent() ?? NO_CONSENT);
      setConfiguring(true);
    };
    window.addEventListener('urban-sport-open-analytics-preferences', openPreferences);
    return () => window.removeEventListener('urban-sport-open-analytics-preferences', openPreferences);
  }, []);

  const commit = (next: AnalyticsConsent) => {
    saveAnalyticsConsent(next);
    setConsent(next);
    setDraft(next);
    setConfiguring(false);
  };

  if (!ready || (consent !== null && !configuring)) return null;

  return (
    <aside className="fixed inset-x-0 bottom-0 z-[90] border-t border-slate-300 bg-white p-4 text-slate-900 shadow-[0_-12px_36px_rgba(15,23,42,0.2)] sm:inset-x-auto sm:bottom-4 sm:left-4 sm:max-w-xl sm:rounded-lg sm:border">
      <div className="mx-auto max-h-[min(60dvh,34rem)] max-w-3xl overflow-y-auto sm:max-h-[70dvh]">
        <p className="text-sm font-bold">Preferencias de privacidad</p>
        <p className="mt-1 text-xs leading-5 text-slate-600">
          El almacenamiento técnico permite usar el carrito y guardar tus preferencias. Analítica (Google Analytics 4) y Marketing (Meta Pixel) son opcionales, se mantienen desactivadas hasta que las autorices y puedes aceptarlas, rechazarlas o elegirlas por separado. Rechazarlas no afecta la compra.
          Guardamos tu elección en este navegador y registramos un identificador aleatorio, las categorías elegidas y la versión del aviso para dejar constancia. Puedes cambiarla desde el pie de página. Al retirar una categoría detenemos sus eventos futuros y eliminamos las cookies propias de medición que el navegador permita; Google o Meta pueden conservar las que gestionan en sus dominios.
          Consulta la <a href="/politica-de-privacidad" className="underline">Política de privacidad</a> y la <a href="/politica-de-cookies" className="underline">Política de cookies</a>.
        </p>

        {configuring && (
          <fieldset className="mt-3 space-y-3 rounded-md border border-slate-200 p-3">
            <legend className="px-1 text-xs font-semibold text-slate-700">Configurar por categoría</legend>
            <label className="flex min-h-11 items-start gap-3 text-sm">
              <input
                type="checkbox"
                checked={draft.analytics}
                onChange={(event) => setDraft((current) => ({ ...current, analytics: event.target.checked }))}
                className="mt-1 h-4 w-4 accent-slate-900"
              />
              <span><strong>Analítica</strong><span className="block text-xs text-slate-600">Google Analytics 4: medición agregada de visitas y comercio.</span></span>
            </label>
            <label className="flex min-h-11 items-start gap-3 text-sm">
              <input
                type="checkbox"
                checked={draft.marketing}
                onChange={(event) => setDraft((current) => ({ ...current, marketing: event.target.checked }))}
                className="mt-1 h-4 w-4 accent-slate-900"
              />
              <span><strong>Marketing</strong><span className="block text-xs text-slate-600">Meta Pixel: medición de campañas y acciones comerciales.</span></span>
            </label>
          </fieldset>
        )}

        <div className="mt-3 flex flex-wrap gap-2">
          {configuring ? (
            <>
              <button type="button" onClick={() => commit(draft)} className="min-h-11 flex-1 rounded-md border border-slate-900 px-4 text-sm font-semibold">Guardar elección</button>
              <button type="button" onClick={() => commit(NO_CONSENT)} className="min-h-11 flex-1 rounded-md border border-slate-900 px-4 text-sm font-semibold">Rechazar todo</button>
              <button type="button" onClick={() => commit({ analytics: true, marketing: true })} className="min-h-11 flex-1 rounded-md border border-slate-900 px-4 text-sm font-semibold">Aceptar todo</button>
              {consent && <button type="button" onClick={() => setConfiguring(false)} className="min-h-11 rounded-md px-3 text-sm text-slate-700 underline">Cancelar</button>}
            </>
          ) : (
            <>
              <button type="button" onClick={() => commit({ analytics: true, marketing: true })} className="min-h-11 flex-1 rounded-md border border-slate-900 px-4 text-sm font-semibold">Aceptar todo</button>
              <button type="button" onClick={() => commit(NO_CONSENT)} className="min-h-11 flex-1 rounded-md border border-slate-900 px-4 text-sm font-semibold">Rechazar todo</button>
              <button type="button" onClick={() => setConfiguring(true)} className="min-h-11 flex-1 rounded-md border border-slate-900 px-4 text-sm font-semibold">Configurar</button>
            </>
          )}
        </div>
      </div>
    </aside>
  );
}
