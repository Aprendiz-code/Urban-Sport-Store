export function isPaymentReturnPath(pathname: string): boolean {
  return pathname === '/checkout/return';
}

export function getPaymentReturnDestination(
  hasAuthenticatedUser: boolean,
): 'account' | 'login' {
  return hasAuthenticatedUser ? 'account' : 'login';
}

export type PaymentReturnParameters = {
  orderId: string | null;
  transactionId: string | null;
};

let capturedPaymentReturnParameters: PaymentReturnParameters | null = null;

function capturePaymentReturnParameters(): PaymentReturnParameters | null {
  if (typeof window === 'undefined' || !isPaymentReturnPath(window.location.pathname)) return null;

  const query = new URLSearchParams(window.location.search);
  capturedPaymentReturnParameters = {
    orderId: query.get('order_id'),
    transactionId: query.get('id'),
  };
  if (window.location.search || window.location.hash) {
    window.history.replaceState(window.history.state, '', window.location.pathname);
  }
  return capturedPaymentReturnParameters;
}

capturePaymentReturnParameters();

export function getPaymentReturnParameters(): PaymentReturnParameters {
  return capturedPaymentReturnParameters ?? capturePaymentReturnParameters() ?? { orderId: null, transactionId: null };
}
