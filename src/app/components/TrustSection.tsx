import { Award, DollarSign, RefreshCw, Truck, ArrowRight } from "lucide-react";
import { STORE_CONFIG, isConfiguredStoreValue } from "../store-config";

type TrustPage = "shipping" | "returns" | "payments";

type TrustSectionProps = {
  onNavigate: (view: TrustPage) => void;
};

export default function TrustSection({ onNavigate }: TrustSectionProps) {
  const { originalProductGuarantee } = STORE_CONFIG;
  const originConfigured = isConfiguredStoreValue(originalProductGuarantee.sourcingDescription);
  const remedyConfigured = isConfiguredStoreValue(originalProductGuarantee.doubtResolution);

  return (
    <section className="home-value" aria-labelledby="home-policies-title">
      <div className="home-shell">
        <div className="home-section-intro">
          <p className="home-section-kicker">Compra con tranquilidad</p>
          <h2 id="home-policies-title" className="home-section-heading" data-outline="RESPALDO" aria-label="Confianza en cada paso">Confianza en cada paso</h2>
        </div>
        <div className="home-value-grid">
          <article id="shipping-policy" className="home-value-card scroll-mt-[13rem] sm:scroll-mt-[8rem]">
            <div className="home-value-card__icon"><Truck size={20} aria-hidden="true" /></div>
            <p className="home-value-card__eyebrow">Cotización previa</p>
            <h3>Envíos y cotizaciones</h3>
            <p>Consulta cobertura, tarifa y plazo estimado en el carrito o checkout. El valor final se confirma antes de pagar.</p>
            <button type="button" className="home-value-card__link" onClick={() => onNavigate("shipping")}>Ver información de envío <ArrowRight size={15} aria-hidden="true" /></button>
          </article>
          <article id="returns-policy" className="home-value-card scroll-mt-[13rem] sm:scroll-mt-[8rem]">
            <div className="home-value-card__icon"><RefreshCw size={20} aria-hidden="true" /></div>
            <p className="home-value-card__eyebrow">Políticas de cambios y devoluciones</p>
            <h3>Cambios y devoluciones</h3>
            <p>Consulta las condiciones, plazos y costos aplicables antes de iniciar una solicitud.</p>
            <button type="button" className="home-value-card__link" onClick={() => onNavigate("returns")}>Conocer la política <ArrowRight size={15} aria-hidden="true" /></button>
          </article>
          <article className="home-value-card home-value-card--payments">
            <div className="home-value-card__icon"><DollarSign size={20} aria-hidden="true" /></div>
            <p className="home-value-card__eyebrow">Pago en línea</p>
            <h3>Método de pago</h3>
            <p>El checkout de pago se gestiona mediante {STORE_CONFIG.paymentProvider}. Las opciones disponibles se confirman allí.</p>
            <button type="button" className="home-value-card__link" onClick={() => onNavigate("payments")}>Ver métodos de pago <ArrowRight size={15} aria-hidden="true" /></button>
          </article>
          <article className="home-value-card">
            <div className="home-value-card__icon"><Award size={20} aria-hidden="true" /></div>
            <p className="home-value-card__eyebrow">Origen y respaldo</p>
            <h3>Originales garantizados</h3>
            {originConfigured ? (
              <p>{originalProductGuarantee.sourcingDescription}</p>
            ) : (
              <p>La información de origen del producto está pendiente de revisión antes de su publicación.</p>
            )}
            {remedyConfigured ? (
              <p>{originalProductGuarantee.doubtResolution}</p>
            ) : (
              <p>Las condiciones para resolver dudas sobre originalidad están pendientes de revisión.</p>
            )}
          </article>
        </div>
      </div>
    </section>
  );
}
