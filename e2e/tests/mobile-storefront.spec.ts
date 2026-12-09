import { expect, test, type Route } from '@playwright/test';

const products = [
  {
    id: 'mobile-product-1',
    slug: 'tenis-running-mobile',
    name: 'Tenis Running Mobile',
    brand: 'Urban',
    price: 248000,
    original_price: null,
    discount: null,
    rating: 0,
    reviews: 0,
    image: 'https://images.example/mobile-main.jpg',
    main_image: 'https://images.example/mobile-main.jpg',
    images: [],
    category: 'Tenis Hombre',
    category_id: null,
    subcategory: 'Running',
    stock: 6,
    sku: 'MOB-001',
    description: 'Zapatilla de prueba para validar el flujo movil.',
    colors: [{ name: 'Negro', hex: '#111827' }],
    sizes: ['38', '39', '40'],
    specifications: [],
    is_active: true,
    gender: 'Hombre',
    is_new: true,
    is_featured: true,
  },
];

async function fulfillJson(route: Route, data: unknown) {
  await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(data) });
}

 test('mobile storefront navigation and policy routes stay usable', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });

  await page.route('**/*', async (route) => {
    const url = new URL(route.request().url());
    if (url.hostname === 'images.example') {
      await route.fulfill({
        status: 200,
        contentType: 'image/svg+xml',
        body: '<svg xmlns="http://www.w3.org/2000/svg" width="800" height="800"><rect width="800" height="800" fill="#e5e7eb"/><text x="400" y="420" text-anchor="middle" font-size="48">Producto</text></svg>',
      });
      return;
    }
    if (url.pathname.endsWith('/api/products') || url.pathname.endsWith('/products')) {
      await fulfillJson(route, { ok: true, data: products });
      return;
    }
    if (url.pathname.endsWith('/api/categories') || url.pathname.endsWith('/categories')) {
      await fulfillJson(route, { ok: true, data: [] });
      return;
    }
    if (url.pathname.endsWith('/api/home') || url.pathname.endsWith('/home')) {
      await fulfillJson(route, { ok: true, data: {} });
      return;
    }
    await route.continue();
  });

  await page.goto('/', { waitUntil: 'networkidle' });
  await expect(page).toHaveTitle(/Zapatillas y Ropa Deportiva en Colombia/);
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();

  const menuButton = page.getByRole('button', { name: 'Abrir menu' }).or(page.getByRole('button', { name: 'Abrir menú' })).first();
  await expect(menuButton).toBeVisible();
  await menuButton.click();

  const menu = page.locator('#store-mobile-menu');
  await expect(menu).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(menu).toBeHidden();

  await page.goto('/envios', { waitUntil: 'networkidle' });
  await expect(page.getByRole('heading', { level: 1, name: 'Envios a toda Colombia' })).toBeVisible();
  await expect(page.getByText(/No se crea un pedido si no existe una cotizacion de envio vigente/i)).toBeVisible();

  await page.goto('/?view=catalog', { waitUntil: 'networkidle' });
  await expect(page.getByRole('link', { name: 'Ver Tenis Running Mobile' })).toBeVisible();
  await page.getByRole('link', { name: 'Ver Tenis Running Mobile' }).first().click();
  await expect(page.getByRole('heading', { level: 1, name: 'Tenis Running Mobile' })).toBeVisible();

  await page.getByRole('button', { name: '39', exact: true }).click();
  await page.getByRole('button', { name: 'Agregar al carrito' }).click();

  const cartButton = page.getByRole('button', { name: /Abrir carrito/ });
  await expect(cartButton).toBeVisible();
  await cartButton.click();
  await expect(page.getByRole('dialog', { name: /Mi carrito/i })).toBeVisible();
  await expect(page.getByText('Continuar con la compra')).toBeVisible();
});
