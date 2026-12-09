import { useEffect, useRef, useState } from "react";
import { ArrowRight } from "lucide-react";
import discountBanner from "../../../img. baner promocional/Designer (4).png";
import "./home-promo-carousel.css";

type HomeHeroProps = {
  title: string;
  subtitle: string;
  onBrowse: () => void;
};

const HERO_SLIDES = [
  { src: discountBanner, alt: "Campaña 5% de descuento y envío gratis", label: "Oferta", loader: null },
  { src: null, alt: "Campaña Puma Nitro: domina la ciudad", label: "Puma", loader: () => import("../../../img. baner promocional/Designer (14).png") },
  { src: null, alt: "Campaña Adidas Adizero Evo SL", label: "Adidas", loader: () => import("../../../img. baner promocional/Designer (21).png") },
  { src: null, alt: "Campaña Asics: Move Your World", label: "Asics", loader: () => import("../../../img. baner promocional/Designer (3).png") },
] as const;

export default function HomeHero({ title, subtitle, onBrowse }: HomeHeroProps) {
  const [activeIndex, setActiveIndex] = useState(0);
  const [loadedSources, setLoadedSources] = useState<Record<number, string>>({});
  const [isPaused, setIsPaused] = useState(false);
  const touchStartX = useRef<number | null>(null);

  const showPrevious = () => {
    setActiveIndex((current) => (current - 1 + HERO_SLIDES.length) % HERO_SLIDES.length);
  };

  const showNext = () => {
    setActiveIndex((current) => (current + 1) % HERO_SLIDES.length);
  };

  useEffect(() => {
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;

    const nextIndex = (activeIndex + 1) % HERO_SLIDES.length;
    const nextSlide = HERO_SLIDES[nextIndex];
    if (!nextSlide.loader || loadedSources[nextIndex]) return;

    const timerId = window.setTimeout(() => {
      void nextSlide.loader().then((module) => {
        setLoadedSources((current) => ({ ...current, [nextIndex]: module.default }));
      });
    }, 2500);

    return () => window.clearTimeout(timerId);
  }, [activeIndex, loadedSources]);

  useEffect(() => {
    const slide = HERO_SLIDES[activeIndex];
    if (slide.loader && !loadedSources[activeIndex]) {
      void slide.loader().then((module) => {
        setLoadedSources((current) => ({ ...current, [activeIndex]: module.default }));
      });
    }
  }, [activeIndex, loadedSources]);

  useEffect(() => {
    if (isPaused || window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    const timer = window.setInterval(showNext, 4000);
    return () => window.clearInterval(timer);
  }, [isPaused]);

  const handleTouchStart = (event: React.TouchEvent<HTMLDivElement>) => {
    touchStartX.current = event.touches[0]?.clientX ?? null;
  };

  const handleTouchEnd = (event: React.TouchEvent<HTMLDivElement>) => {
    if (touchStartX.current === null) return;
    const touchEndX = event.changedTouches[0]?.clientX ?? touchStartX.current;
    const distance = touchStartX.current - touchEndX;
    touchStartX.current = null;
    if (Math.abs(distance) < 45) return;
    if (distance > 0) showNext();
    else showPrevious();
  };

  return (
    <section className="home-hero" aria-labelledby="home-hero-title">
      <div
        className="home-hero__visual"
        onMouseEnter={() => setIsPaused(true)}
        onMouseLeave={() => setIsPaused(false)}
        onTouchStart={handleTouchStart}
        onTouchEnd={handleTouchEnd}
        role="region"
        aria-label="Campañas publicitarias destacadas"
      >
        <div className="home-hero__slides" aria-live="off">
          {HERO_SLIDES.map((slide, index) => (
            <div
              key={slide.label}
              className={`home-hero__slide${activeIndex === index ? " is-active" : ""}`}
              aria-hidden={activeIndex !== index}
            >
              <img
                className="home-hero__image"
                src={slide.src ?? loadedSources[index]}
                alt={slide.alt}
                width={1536}
                height={1024}
                loading={index === 0 ? "eager" : "lazy"}
                fetchPriority={index === 0 ? "high" : "auto"}
                decoding="async"
              />
            </div>
          ))}
        </div>

        <div className="home-hero__counter" aria-live="polite">
          <strong>{String(activeIndex + 1).padStart(2, "0")}</strong>
          <span>/</span>
          <span>{String(HERO_SLIDES.length).padStart(2, "0")}</span>
        </div>

        <div className="home-hero__dots" role="tablist" aria-label="Seleccionar campaña">
          {HERO_SLIDES.map((slide, index) => (
            <button
              key={slide.label}
              type="button"
              role="tab"
              aria-label={`Mostrar campaña ${slide.label}`}
              aria-selected={activeIndex === index}
              className={activeIndex === index ? "is-active" : ""}
              onClick={() => setActiveIndex(index)}
            />
          ))}
        </div>
      </div>
      <div className="home-hero__copy">
        <p className="home-hero__eyebrow"><span>URBAN SPORT STORE</span><span>COLOMBIA · EN MOVIMIENTO</span></p>
        <h1 className="home-hero__title" id="home-hero-title" data-outline="URBAN SPORT" aria-label={title}>{title}</h1>
        <p className="home-hero__subtitle">{subtitle}</p>
        <div className="home-hero__actions">
          <button type="button" className="home-hero__primary" onClick={onBrowse}>
            Ver zapatillas <ArrowRight size={17} aria-hidden="true" />
          </button>
        </div>
        <div className="home-hero__note">
          <span className="home-hero__note-mark" aria-hidden="true" />
          <span>Tu próximo movimiento empieza aquí.</span>
        </div>
      </div>
      <span className="home-hero__index" aria-hidden="true">01 <span>/</span> URBAN SPORT</span>
    </section>
  );
}