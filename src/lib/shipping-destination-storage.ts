import type { ShippingDestination } from '../types/domain';

const STORAGE_KEY = 'urbansport_shipping_destination_v1';

export interface SavedShippingDestination {
  code: string;
  ruralAddress: boolean;
}

export function readSavedShippingDestination(): SavedShippingDestination | null {
  if (typeof window === 'undefined') return null;
  try {
    const value = JSON.parse(window.localStorage.getItem(STORAGE_KEY) ?? 'null') as Partial<SavedShippingDestination> | null;
    return value && typeof value.code === 'string' && /^\d{8}$/.test(value.code)
      ? { code: value.code, ruralAddress: value.ruralAddress === true }
      : null;
  } catch {
    return null;
  }
}

export function saveShippingDestination(destination: ShippingDestination | null, ruralAddress: boolean): void {
  if (typeof window === 'undefined') return;
  try {
    if (!destination) {
      window.localStorage.removeItem(STORAGE_KEY);
      return;
    }
    window.localStorage.setItem(STORAGE_KEY, JSON.stringify({ code: destination.code, ruralAddress }));
  } catch {
    console.warn('No se pudo recordar el destino de envío en este dispositivo.');
  }
}