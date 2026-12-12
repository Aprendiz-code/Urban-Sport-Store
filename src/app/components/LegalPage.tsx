import { ArrowLeft, ArrowRight } from "lucide-react";
import { buildWhatsAppUrl, getConfiguredEmail, getConfiguredHttpUrl, isConfiguredStoreValue, SHIPPING_ESTIMATED_DELIVERY_DAYS, SHIPPING_RATE_STARTS, STORE_CONFIG } from "../store-config";

export type LegalKind = "privacy" | "terms" | "shipping" | "returns" | "contact" | "cookies" | "payments" | "about" | "faq" | "sizing";

const LEGAL_CONTENT: Record<LegalKind, { title: string; eyebrow: string; paragraphs: string[] }> = {
  privacy: {
    title: "Política de privacidad",
    eyebrow: "Tus datos",
    paragraphs: [
      "Urban Sport Store informa de manera transparente cómo trata los datos personales dentro de su actividad comercial.",
      "La medición opcional del sitio se ofrece por separado del newsletter: Analítica habilita Google Analytics 4 y Marketing habilita Meta Pixel. Estas etiquetas reciben eventos de producto y compra con datos comerciales de artículos, sin nombres, correos, teléfonos ni direcciones. La elección se puede cambiar desde Preferencias de privacidad en el pie de página.",
      "De acuerdo con la Ley 1581 de 2012, como titular puedes conocer, actualizar y rectificar tus datos, solicitar prueba de la autorización, conocer el uso dado, presentar consultas o reclamos y solicitar la revocatoria o supresión cuando proceda.",
      "Para ejercer estos derechos debes presentar una consulta o reclamo ante el responsable del tratamiento. La autoridad colombiana de protección de datos personales es la Superintendencia de Industria y Comercio (SIC); antes de acudir a ella, debes agotar el trámite ante el responsable.",
    ],
  },
  terms: {
    title: "Términos y condiciones",
    eyebrow: "Compra responsable",
    paragraphs: [
      "Al realizar una compra aceptas las condiciones de venta, disponibilidad, metodos de pago, despacho y atencion al cliente publicados por Urban Sport Store.",
      "Los pedidos pueden requerir validacion antes de confirmar el pago o el envio. Una operacion se debe confirmar con el numero de pedido y la informacion entregada por los canales oficiales.",
    ],
  },
  shipping: {
    title: "Envíos y tarifas",
    eyebrow: "Cotización antes del pago",
    paragraphs: [
      "La disponibilidad de envío se valida por municipio. El cotizador usa la zona configurada, el peso facturable y el valor declarado de los productos.",
      "Los valores de la tabla son tarifas base desde para la banda inicial de peso. No representan el total final: la cotización vigente del carrito o checkout es la que aplica antes de pagar.",
      `El plazo estimado configurado es de ${SHIPPING_ESTIMATED_DELIVERY_DAYS.min} a ${SHIPPING_ESTIMATED_DELIVERY_DAYS.max} días hábiles. Si el destino requiere validación adicional, el checkout indicará que debes consultar con un asesor.`,
    ],
  },
  returns: {
    title: "Cambios y devoluciones",
    eyebrow: `Cambios dentro de ${STORE_CONFIG.changesWindowDays} días`,
    paragraphs: [
      `Puedes solicitar un cambio dentro de los primeros ${STORE_CONFIG.changesWindowDays} días calendario, sujeto a las condiciones aplicables al producto y a la solicitud.`,
      "Antes de enviar el producto de regreso, confirma con el comercio quién asume el flete y qué procedimiento aplica. No se publican excepciones por defectos o errores hasta que el comercio las configure.",
    ],
  },
  contact: {
    title: "Contacto",
    eyebrow: "Atencion al cliente",
    paragraphs: ["Consulta aquí los canales de atención que el comercio ha configurado para esta tienda."],
  },
  cookies: {
    title: "Politica de cookies",
    eyebrow: "Preferencias de navegacion",
    paragraphs: [
      "Esta tienda puede utilizar tecnologias esenciales para mantener la sesion, el carrito y preferencias tecnicas necesarias para operar.",
      "Las categorias opcionales son Analitica (Google Analytics 4) y Marketing (Meta Pixel); empiezan desactivadas, se eligen por separado y no dependen del consentimiento del newsletter. Sin una eleccion no se descargan sus etiquetas ni se envian eventos a esos proveedores.",
      "La elección se conserva en el almacenamiento local del navegador. La tienda también registra un identificador aleatorio, las categorías elegidas, la versión del aviso y la acción realizada para dejar constancia de la autorización, el rechazo o su cambio.",
      "Los eventos de medición describen actividad de navegación y comercio, como productos consultados o compras confirmadas; no incluyen intencionalmente nombres, correos, teléfonos ni direcciones. El identificador aleatorio y los datos de navegación aún pueden ser datos personales seudonimizados.",
      "Al retirar una elección se bloquean los eventos futuros y se eliminan las cookies propias de medición que el navegador permite borrar. Google y Meta pueden conservar cookies gestionadas en sus dominios y tratar los datos conforme a sus propias políticas, incluso fuera de Colombia.",
    ],
  },
  payments: {
    title: "Metodos de pago",
    eyebrow: "Pago seguro",
    paragraphs: [
      `El pago en línea se procesa mediante ${STORE_CONFIG.paymentProvider}. Confirma las opciones disponibles en el checkout alojado antes de autorizar el pago.`,
    ],
  },
  about: {
    title: "Sobre nosotros",
    eyebrow: "Urban Sport Store",
    paragraphs: [
      "Urban Sport Store es una tienda deportiva en Colombia orientada a zapatillas, ropa deportiva y accesorios.",
      "Nuestro enfoque es facilitar una compra clara, con informacion de talla, envio, pago y atencion por WhatsApp antes y despues del pedido.",
    ],
  },
  faq: {
    title: "Preguntas frecuentes",
    eyebrow: "Resuelve tus dudas",
    paragraphs: [
      "¿Cómo calculo el envío? Selecciona tu municipio en el carrito o checkout para consultar cobertura, valor y plazo antes de pagar.",
      "¿Puedo consultar una talla? Revisa la información publicada en la ficha del producto y utiliza los canales de contacto disponibles.",
      `¿Cómo solicito un cambio? Consulta las condiciones aplicables y solicita el cambio dentro de ${STORE_CONFIG.changesWindowDays} días calendario.`,
    ],
  },
  sizing: {
    title: "Guia de tallas",
    eyebrow: "Elige con claridad",
    paragraphs: [
      "Revisa la guia antes de comprar para elegir la talla correcta. Las medidas pueden variar segun marca y modelo.",
      "La tienda no cuenta actualmente con una tabla universal de tallas verificadas por marca. Revisa las medidas del modelo y consulta los canales de contacto disponibles si tienes dudas.",
    ],
  },
};

export default function LegalPage({ kind, onNavigate }: { kind: LegalKind; onNavigate: (view: "home" | "catalog") => void }) {
  const item = LEGAL_CONTENT[kind];
  const contactEmail = getConfiguredEmail(STORE_CONFIG.contact.email);
  const contactWhatsApp = buildWhatsAppUrl(STORE_CONFIG.contact.whatsapp, "la página de contacto");
  const instagramUrl = getConfiguredHttpUrl(STORE_CONFIG.contact.instagramUrl);
  const deliveryCoverageConfigured = isConfiguredStoreValue(STORE_CONFIG.shipping.contraDeliveryCoverage);
  const returnFreightConfigured = isConfiguredStoreValue(STORE_CONFIG.shipping.returnFreightPayer);
  const returnExceptionConfigured = isConfiguredStoreValue(STORE_CONFIG.shipping.defectOrSellerErrorException);
  const numberFormat = new Intl.NumberFormat("es-CO", { maximumFractionDigits: 0 });

  return (
    <main className="mx-auto min-h-screen max-w-3xl px-4 pb-16 pt-28 sm:px-6">
      <article className="rounded-2xl border border-slate-200 bg-white p-6 shadow-[0_18px_45px_-30px_rgba(15,23,42,0.35)] sm:p-8">
        <nav aria-label="Ruta de navegación" className="mb-6 flex items-center gap-2 text-sm text-slate-500">
          <button type="button" onClick={() => onNavigate("home")} className="min-h-11 rounded-lg px-2 hover:text-slate-900">Inicio</button>
          <span aria-hidden="true">/</span>
          <span className="font-semibold text-slate-700" aria-current="page">{item.title}</span>
        </nav>

        <p className="mb-2 text-xs font-bold uppercase tracking-[0.18em] text-[#1e3a8a]">{item.eyebrow}</p>
        <h1 className="text-3xl font-extrabold leading-tight text-slate-900 sm:text-4xl">{item.title}</h1>

        <div className="mt-5 space-y-4">
          {item.paragraphs.map((paragraph) => (
            <p key={paragraph} className="text-base leading-7 text-slate-600">{paragraph}</p>
          ))}
        </div>

        {kind === "shipping" && (
          <section className="mt-7" aria-labelledby="shipping-rate-table-title">
            <h2 id="shipping-rate-table-title" className="text-lg font-bold text-slate-900">Tarifas base por zona</h2>
            {STORE_CONFIG.shipping.freeShippingEnabled
              && typeof STORE_CONFIG.shipping.freeShippingThresholdCop === "number"
              && STORE_CONFIG.shipping.freeShippingThresholdCop > 0 && (
                <p className="mt-2 text-sm font-semibold text-slate-800">Envío gratis en compras desde ${numberFormat.format(STORE_CONFIG.shipping.freeShippingThresholdCop)} COP, sujeto a las condiciones publicadas.</p>
              )}
            <p className="mt-2 text-sm leading-6 text-slate-600">Valores desde para la banda inicial de 1 a 2 kg, tomados del tarifario que utiliza el cotizador.</p>
            <div className="mt-3 overflow-x-auto rounded-lg border border-slate-200">
              <table className="w-full min-w-[22rem] border-collapse text-left text-sm">
                <thead className="bg-slate-50 text-slate-700">
                  <tr><th scope="col" className="px-4 py-3 font-semibold">Zona de tarifa</th><th scope="col" className="px-4 py-3 font-semibold">Tarifa base desde</th></tr>
                </thead>
                <tbody>
                  {SHIPPING_RATE_STARTS.map(({ zone, rateCop }) => (
                    <tr key={zone} className="border-t border-slate-200">
                      <th scope="row" className="px-4 py-3 font-medium text-slate-800">{zone.replace(/_/g, " ")}</th>
                      <td className="px-4 py-3 text-slate-700">${numberFormat.format(rateCop)} COP</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <p className="mt-3 text-sm leading-6 text-slate-600">El total puede incluir seguro y varía según municipio, peso facturable y valor declarado. La cotización vigente del carrito o checkout prevalece y se confirma antes de pagar.</p>
          </section>
        )}

        {kind === "returns" && (
          <section className="mt-6 space-y-3 rounded-lg border border-amber-200 bg-amber-50 p-4 text-sm leading-6 text-amber-950" aria-label="Condiciones de flete y excepciones">
            {returnFreightConfigured && <p>Responsable del flete de devolución: {STORE_CONFIG.shipping.returnFreightPayer}.</p>}
            {returnExceptionConfigured && <p>Excepción por producto defectuoso o error del comercio: {STORE_CONFIG.shipping.defectOrSellerErrorException}.</p>}
            {(!returnFreightConfigured || !returnExceptionConfigured) && <p>Las condiciones del flete de devolución y las excepciones están pendientes de confirmación por el comercio. Confírmalas antes de enviar el producto.</p>}
          </section>
        )}

        {kind === "contact" && (
          <address className="mt-6 space-y-2 not-italic text-sm leading-6 text-slate-700">
            {isConfiguredStoreValue(STORE_CONFIG.contact.legalName) && <p>Razón social: {STORE_CONFIG.contact.legalName}</p>}
            {isConfiguredStoreValue(STORE_CONFIG.contact.taxId) && <p>NIT: {STORE_CONFIG.contact.taxId}</p>}
            {isConfiguredStoreValue(STORE_CONFIG.contact.address) && <p>Dirección: {STORE_CONFIG.contact.address}</p>}
            {contactEmail && <p>Correo: <a className="underline" href={`mailto:${contactEmail}`}>{contactEmail}</a></p>}
            {contactWhatsApp && <p>WhatsApp: <a className="underline" href={contactWhatsApp} target="_blank" rel="noreferrer">Escríbenos por WhatsApp</a></p>}
            {isConfiguredStoreValue(STORE_CONFIG.contact.businessHours) && <p>Horario de atención: {STORE_CONFIG.contact.businessHours}</p>}
            {instagramUrl && <p><a className="underline" href={instagramUrl} target="_blank" rel="noreferrer">Instagram</a></p>}
            {!contactEmail && !contactWhatsApp && !instagramUrl && <p>Los canales de contacto se publicarán cuando el comercio confirme sus datos.</p>}
          </address>
        )}

        {kind === "payments" && (
          <section className="mt-6" aria-labelledby="active-payment-methods-title">
            <h2 id="active-payment-methods-title" className="text-lg font-bold text-slate-900">Pago en línea</h2>
            <p className="mt-3 inline-flex rounded border border-slate-300 bg-white px-3 py-2 text-sm font-bold text-slate-800">Procesador: {STORE_CONFIG.paymentProvider}</p>
            {STORE_CONFIG.shipping.contraDeliveryEnabled && deliveryCoverageConfigured && (
              <p className="mt-3 text-sm font-semibold text-slate-800">Pago contra entrega disponible. Cobertura: {STORE_CONFIG.shipping.contraDeliveryCoverage}.</p>
            )}
            <p className="mt-3 text-sm text-slate-600">La disponibilidad de cada opción se confirma en el checkout de pago.</p>
          </section>
        )}

        <div className="mt-8 flex flex-col gap-3 sm:flex-row">
          <button type="button" onClick={() => onNavigate("catalog")} className="flex min-h-12 items-center justify-center gap-2 rounded-xl bg-[#0b1220] px-5 text-sm font-bold text-white hover:bg-slate-800">
            Explorar catálogo <ArrowRight size={16} aria-hidden="true" />
          </button>
          <button type="button" onClick={() => onNavigate("home")} className="flex min-h-12 items-center justify-center gap-2 rounded-xl border border-slate-200 px-5 text-sm font-bold text-slate-700 hover:bg-slate-50">
            <ArrowLeft size={16} aria-hidden="true" /> Volver
          </button>
        </div>
      </article>
    </main>
  );
}
