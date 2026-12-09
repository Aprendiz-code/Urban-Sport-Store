import { ArrowLeft, ArrowRight, MessageCircle } from "lucide-react";

export type LegalKind = "privacy" | "terms" | "shipping" | "returns" | "contact" | "cookies" | "payments" | "about" | "faq" | "sizing";

const LEGAL_CONTENT: Record<LegalKind, { title: string; eyebrow: string; paragraphs: string[] }> = {
  privacy: {
    title: "Política de privacidad",
    eyebrow: "Tus datos",
    paragraphs: [
      "Urban Sport Store recoge los datos necesarios para procesar pedidos, atender solicitudes, gestionar envios y responder consultas de clientes.",
      "Los datos se utilizan para fines operativos y de servicio. Puedes solicitar acceso, correccion o eliminacion de tus datos personales por los canales de contacto publicados en esta tienda.",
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
    title: "Envios a toda Colombia",
    eyebrow: "Entrega nacional",
    paragraphs: [
      "Realizamos envios a ciudades y municipios de todo el pais. El costo y el tiempo de entrega dependen de la direccion, la disponibilidad del producto y la transportadora asignada.",
      "El envio se calcula automaticamente en el carrito y checkout antes de finalizar la compra. Recibiras la confirmacion del despacho y el numero de guia por WhatsApp o correo electronico.",
      "El costo del envío se calcula antes de finalizar tu compra. No se crea un pedido si no existe una cotización de envío vigente.",
    ],
  },
  returns: {
    title: "Cambios y devoluciones",
    eyebrow: "Solicitud dentro de 30 dias",
    paragraphs: [
      "Puedes solicitar un cambio o devolucion dentro de los primeros 30 dias calendario despues de recibir el pedido, siempre que el producto este sin usar, con etiquetas, empaque original y accesorios incluidos.",
      "El costo del envio de regreso corre por cuenta del cliente, salvo que el producto llegue defectuoso, incompleto o diferente al solicitado.",
      "Para iniciar una solicitud, escribenos por WhatsApp con tu numero de pedido, fotos del producto y motivo del cambio.",
    ],
  },
  contact: {
    title: "Contacto",
    eyebrow: "Atencion al cliente",
    paragraphs: [
      "Para asesorias, soporte, pedidos y seguimiento puedes escribirnos a Urbansportstore@outlook.com o por WhatsApp.",
      "Horario publicado: lunes a sabado, con respuesta en el menor tiempo posible.",
    ],
  },
  cookies: {
    title: "Politica de cookies",
    eyebrow: "Preferencias de navegacion",
    paragraphs: [
      "Esta tienda puede utilizar tecnologias esenciales para mantener la sesion, el carrito y preferencias tecnicas necesarias para operar.",
      "Antes de habilitar nuevas categorias no esenciales, Urban Sport Store debe informar el alcance y solicitar el consentimiento correspondiente.",
    ],
  },
  payments: {
    title: "Metodos de pago",
    eyebrow: "Pago seguro",
    paragraphs: [
      "Aceptamos los metodos de pago disponibles en el checkout. Puedes pagar con tarjeta, PSE u otros metodos habilitados segun tu ubicacion y disponibilidad.",
      "El pago contra entrega puede estar disponible en ciudades seleccionadas. La disponibilidad final se confirma antes de completar tu pedido.",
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
      "¿Como calculo el envio? Selecciona tu destino en el carrito o checkout. El costo se calcula con Coordinadora antes de crear el pedido.",
      "¿Puedo consultar una talla? Si tienes dudas sobre talla o disponibilidad, escribe al canal oficial de WhatsApp.",
      "¿Como solicito un cambio? Conserva la guia y solicita el cambio dentro de 30 dias con fotos y el numero de pedido.",
    ],
  },
  sizing: {
    title: "Guia de tallas",
    eyebrow: "Elige con claridad",
    paragraphs: [
      "Revisa la guia antes de comprar para elegir la talla correcta. Las medidas pueden variar segun marca y modelo.",
      "La tienda no cuenta actualmente con una tabla universal de tallas verificadas por marca. Si tienes dudas, escribenos por WhatsApp y te ayudamos a elegir la talla adecuada.",
    ],
  },
};

export default function LegalPage({ kind, onNavigate }: { kind: LegalKind; onNavigate: (view: "home" | "catalog") => void }) {
  const item = LEGAL_CONTENT[kind];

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

        <div className="mt-8 flex flex-col gap-3 sm:flex-row">
          <button type="button" onClick={() => onNavigate("catalog")} className="flex min-h-12 items-center justify-center gap-2 rounded-xl bg-[#0b1220] px-5 text-sm font-bold text-white hover:bg-slate-800">
            Explorar catálogo <ArrowRight size={16} aria-hidden="true" />
          </button>
          <a
            href="https://wa.me/573157760273?text=Hola%2C%20necesito%20informacion%20sobre%20mi%20pedido%20en%20Urban%20Sport%20Store."
            target="_blank"
            rel="noreferrer"
            className="flex min-h-12 items-center justify-center gap-2 rounded-xl border border-emerald-200 bg-emerald-50 px-5 text-sm font-bold text-emerald-800 hover:bg-emerald-100"
          >
            <MessageCircle size={17} aria-hidden="true" /> WhatsApp
          </a>
          <button type="button" onClick={() => onNavigate("home")} className="flex min-h-12 items-center justify-center gap-2 rounded-xl border border-slate-200 px-5 text-sm font-bold text-slate-700 hover:bg-slate-50">
            <ArrowLeft size={16} aria-hidden="true" /> Volver
          </button>
        </div>
      </article>
    </main>
  );
}
