import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  getPaymentReturnDestination,
  isPaymentReturnPath,
} from '../payment-return';

afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('generic payment return', () => {
  it('recognizes only the generic return pathname and ignores result parameters', () => {
    const url = new URL('https://store.example/checkout/return?success=true&approved=true');
    expect(isPaymentReturnPath(url.pathname)).toBe(true);
    expect(isPaymentReturnPath('/checkout')).toBe(false);
  });

  it('offers account or login based on the existing session', () => {
    expect(getPaymentReturnDestination(true)).toBe('account');
    expect(getPaymentReturnDestination(false)).toBe('login');
  });

  it('captures Wompi return identifiers in memory and removes them from the browser URL', async () => {
    vi.resetModules();
    const replaceState = vi.fn();
    vi.stubGlobal('window', {
      location: {
        pathname: '/checkout/return',
        search: '?order_id=order-private&id=transaction-private',
        hash: '#provider-fragment',
      },
      history: { state: { source: 'test' }, replaceState },
    });

    const paymentReturn = await import('../payment-return');
    expect(paymentReturn.getPaymentReturnParameters()).toEqual({
      orderId: 'order-private',
      transactionId: 'transaction-private',
    });
    expect(replaceState).toHaveBeenCalledWith({ source: 'test' }, '', '/checkout/return');
  });
});
