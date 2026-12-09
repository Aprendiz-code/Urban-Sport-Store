import { createOrderRequestSchema } from './api/dist/src/lib/commerce-validation.js';

const body = {
  address: {
    recipientName: 'Usuario de prueba',
    addressLine1: 'Calle de prueba 123',
    city: 'Bogota',
    state: 'Cundinamarca',
    postalCode: '110111',
    country: 'CO',
    phone: '+570000000000'
  },
  items: [
    {
      productId: '1f607870-7e36-4e84-9c7d-4ea8bd532665',
      quantity: 1
    }
  ]
};

const result = createOrderRequestSchema.safeParse(body);

console.log(JSON.stringify({
  success: result.success,
  error: result.error?.issues ?? null
}, null, 2));
