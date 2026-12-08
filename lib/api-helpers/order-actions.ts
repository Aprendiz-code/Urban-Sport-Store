import { createHash, randomUUID } from 'node:crypto';
import { createClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { jsonError, jsonResponse } from './response.ts';
import { supabaseAdmin } from './supabase.ts';
import {
  getSupabaseRuntimeConfig,
  getWompiPaymentSessionsEnabled,
  getWompiPaymentSessionsAllowedUserId,
  getWompiEventsSecret,
  getWompiReturnUrl,
  getWompiRuntimeConfig,
} from './runtime-config.ts';
import {
  authenticateOrderRequest,
  respondWithOrderError,
} from '../../api/orders.ts';
import { getBearerToken } from './auth.ts';
import { fetchWompiReadWithRetry, retryIdempotentRpc } from './wompi-retries.ts';
import {
  createUserOrderClient,
} from '../../api/orders.ts';
import { shippingQuoteRequestSchema } from '../../src/lib/commerce-validation.ts';

const orderUuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const providerSessionIdPattern = /^[A-Za-z0-9_-]{1,128}$/;
const MAX_PROVIDER_WAIT_MS = 12_000;

function checkoutUrlIsAllowed(value: unknown, expectedSessionId?: string): value is string {
  if (typeof value !== 'string' || value.length > 2048) return false;

  try {
    const url = new URL(value);
    const sessionId = url.pathname.match(/^\/l\/([A-Za-z0-9_-]{1,128})$/)?.[1];
    return url.origin === 'https://checkout.wompi.co'
      && !url.username
      && !url.password
      && !url.port
      && !url.search
      && !url.hash
      && sessionId !== undefined
      && (!expectedSessionId || sessionId === expectedSessionId);
  } catch {
    return false;
  }
}

function parseFutureExpiry(value: unknown): { iso: string; milliseconds: number } | null {
  if (typeof value !== 'string') return null;
  const milliseconds = Date.parse(value);
  if (!Number.isFinite(milliseconds) || milliseconds <= Date.now()) return null;
  return { iso: new Date(milliseconds).toISOString(), milliseconds };
}

function getSafeProviderErrorCode(error: unknown): string {
  const code = (error as { code?: unknown } | null)?.code;
  return typeof code === 'string' && /^[A-Z0-9_]{1,32}$/.test(code)
    ? code
    : 'SUPABASE_ERROR';
}

type WompiProviderErrorCategory =
  | 'credentials'
  | 'validation'
  | 'rate_limit'
  | 'provider_unavailable'
  | 'unknown';

function getSafeWompiProviderErrorCode(payload: unknown): string | undefined {
  if (!payload || typeof payload !== 'object') return undefined;
  const error = (payload as { error?: unknown }).error;
  if (!error || typeof error !== 'object') return undefined;
  const code = (error as { code?: unknown }).code;
  return typeof code === 'string' && /^[A-Z0-9_]{1,32}$/.test(code)
    ? code
    : undefined;
}

function getSafeWompiProviderErrorDetails(payload: unknown) {
  const details = {
    provider_error_classes: [] as string[],
    provider_error_codes: [] as string[],
    provider_error_fields: [] as string[],
    provider_error_paths: [] as string[],
    provider_validation_types: [] as string[],
  };

  const sanitize = (value: unknown, isPath = false): string | undefined => {
    if (
      typeof value !== 'string'
      || value.length > 96
      || /[\s:"'{}[\]]/.test(value)
      || /https?:\/\/|@|\d{8,}/i.test(value)
      || (value.length >= 24 && /^[A-Za-z0-9_-]+$/.test(value))
    ) return undefined;

    const normalized = isPath
      ? value.replace(/\[\d+\]/g, '').replace(/[\\/]/g, '.').replace(/^\.+/, '')
      : value;
    return /^[A-Za-z][A-Za-z0-9_.-]{0,95}$/.test(normalized)
      ? normalized
      : undefined;
  };

  const add = (target: string[], value: unknown, isPath = false) => {
    const safeValue = sanitize(value, isPath);
    if (safeValue && !target.includes(safeValue) && target.length < 10) {
      target.push(safeValue);
    }
  };

  const visit = (value: unknown, depth = 0) => {
    if (!value || typeof value !== 'object' || depth > 6) return;
    const entries = Array.isArray(value)
      ? value.slice(0, 20).map((item) => ['', item] as const)
      : Object.entries(value);

    for (const [key, child] of entries) {
      const normalizedKey = key.toLowerCase();

      if (
        normalizedKey === 'messages'
        && child
        && typeof child === 'object'
        && !Array.isArray(child)
      ) {
        for (const fieldName of Object.keys(child).slice(0, 10)) {
          add(details.provider_error_fields, fieldName);
        }
      }

      if (typeof child === 'string') {
        if (['code', 'error_code'].includes(normalizedKey)) {
          add(details.provider_error_codes, child);
        } else if (['type', 'kind', 'class', 'category', 'error_type'].includes(normalizedKey)) {
          add(details.provider_error_classes, child);
        } else if (['field', 'field_name', 'param', 'parameter'].includes(normalizedKey)) {
          add(details.provider_error_fields, child);
        } else if (['path', 'pointer', 'json_path'].includes(normalizedKey)) {
          add(details.provider_error_paths, child, true);
        } else if (['validation_type', 'constraint', 'rule'].includes(normalizedKey)) {
          add(details.provider_validation_types, child);
        }
      }
      if (child && typeof child === 'object') visit(child, depth + 1);
    }
  };

  visit(payload);
  return details;
}

function categorizeWompiProviderError(status: number): WompiProviderErrorCategory {
  if (status === 401 || status === 403) return 'credentials';
  if (status === 429) return 'rate_limit';
  if (status === 408 || status >= 500) return 'provider_unavailable';
  if (status >= 400 && status < 500) return 'validation';
  return 'unknown';
}

function createPaymentUserOrderClient(token: string) {
  const config = getSupabaseRuntimeConfig();

  return createClient(config.url, config.anonKey, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
}

async function completeClaim(
  attemptId: string,
  claimToken: string,
  outcome: 'ready' | 'retryable' | 'failed' | 'outcome_unknown',
  checkoutUrl: string | null = null,
  expiresAt: string | null = null,
  providerSessionId: string | null = null,
  providerSessionExpiresAt: string | null = null,
) {
  const { data, error } = await supabaseAdmin!.rpc(
    'complete_payment_session_with_provider_session',
    {
      p_attempt_id: attemptId,
      p_claim_token: claimToken,
      p_outcome: outcome,
      p_transaction_id: null,
      p_checkout_url: checkoutUrl,
      p_expires_at: expiresAt,
      p_provider_session_id: providerSessionId,
      p_provider_session_type: providerSessionId ? 'payment_link' : null,
      p_provider_session_expires_at: providerSessionExpiresAt,
    },
  );
  return { data, error };
}

function respondWithTemporaryPaymentError(res: any) {
  return jsonError(res, 503, 'No fue posible confirmar el inicio del pago. Intenta más tarde.');
}

const MAX_CANCELLATION_PROVIDER_PAGES = 100;
const MAX_CANCELLATION_PROVIDER_PAGE_BYTES = 262_144;
const CANCELLATION_PROVIDER_TIMEOUT_MS = 6000;

type CancellationProviderDiagnostics = {
  http_status: number | null;
  provider_error_code: string | null;
  validation_failure: string | null;
  pagination_shape: PaginationShape | null;
  pagination_keys: PaginationKeys | null;
};

type PaginationKeys = {
  root: string[];
  meta: string[];
};

type CancellationProviderStage =
  | 'deactivate_link'
  | 'verify_link_before_scan'
  | 'list_transactions'
  | 'verify_link_after_scan';

type PaginationShape =
  | 'missing_meta'
  | 'missing_page_size'
  | 'missing_total_results'
  | 'page_size_not_integer'
  | 'total_results_not_integer'
  | 'pagination_values_not_positive'
  | 'total_pages_out_of_range'
  | 'valid';

type TransactionPagination = {
  shape: PaginationShape;
  totalPages: number | null;
};

function getTransactionPagination(payload: unknown): TransactionPagination {
  const invalid = (shape: PaginationShape): TransactionPagination => ({ shape, totalPages: null });
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) return invalid('missing_meta');
  const meta = (payload as Record<string, unknown>).meta;
  if (!meta || typeof meta !== 'object' || Array.isArray(meta)) return invalid('missing_meta');
  const metadata = meta as Record<string, unknown>;
  if (!Object.hasOwn(metadata, 'page_size')) return invalid('missing_page_size');
  if (!Object.hasOwn(metadata, 'total_results')) return invalid('missing_total_results');

  const pageSize = metadata.page_size;
  const totalResults = metadata.total_results;
  if (!Number.isSafeInteger(pageSize)) return invalid('page_size_not_integer');
  if (!Number.isSafeInteger(totalResults)) return invalid('total_results_not_integer');
  if ((pageSize as number) <= 0 || (totalResults as number) <= 0) {
    return invalid('pagination_values_not_positive');
  }

  const totalPages = Math.ceil((totalResults as number) / (pageSize as number));
  if (!Number.isSafeInteger(totalPages)
      || totalPages < 1
      || totalPages > MAX_CANCELLATION_PROVIDER_PAGES) {
    return invalid('total_pages_out_of_range');
  }
  return { shape: 'valid', totalPages };
}

function getTransactionPaginationKeys(payload: unknown): PaginationKeys {
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
    return { root: [], meta: [] };
  }
  const root = payload as Record<string, unknown>;
  const meta = root.meta;
  return {
    root: Object.keys(root).sort(),
    meta: meta && typeof meta === 'object' && !Array.isArray(meta)
      ? Object.keys(meta).sort()
      : [],
  };
}

function createCancellationProviderDiagnostics(): CancellationProviderDiagnostics {
  return {
    http_status: null,
    provider_error_code: null,
    validation_failure: null,
    pagination_shape: null,
    pagination_keys: null,
  };
}

function logCancellationProviderStage(
  stage: CancellationProviderStage,
  startedAt: number,
  orderId: string,
  attemptId: unknown,
  linkId: unknown,
  diagnostics: CancellationProviderDiagnostics,
) {
  const validationFailure = diagnostics.validation_failure
    ?? (diagnostics.http_status !== null
      && (diagnostics.http_status < 200 || diagnostics.http_status >= 300)
      ? 'provider_http_error'
      : null);
  const fields = {
    stage,
    http_status: diagnostics.http_status,
    provider_error_code: diagnostics.provider_error_code,
    validation_failure: validationFailure,
    link_id: typeof linkId === 'string' && providerSessionIdPattern.test(linkId) ? linkId : null,
    order_id: orderUuidPattern.test(orderId) ? orderId : null,
    attempt_id: typeof attemptId === 'string' && orderUuidPattern.test(attemptId) ? attemptId : null,
    duration_ms: Math.max(0, Date.now() - startedAt),
    ...(stage === 'list_transactions' && diagnostics.pagination_shape
      ? { pagination_shape: diagnostics.pagination_shape }
      : {}),
    ...(stage === 'list_transactions' && diagnostics.pagination_keys
      ? { pagination_keys: diagnostics.pagination_keys }
      : {}),
  };
  if (validationFailure) console.warn('wompi_cancellation_guardrail', fields);
  else console.info('wompi_cancellation_guardrail', fields);
}

async function fetchCancellationProviderResponse(
  url: string,
  init: RequestInit,
  diagnostics: CancellationProviderDiagnostics,
) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), CANCELLATION_PROVIDER_TIMEOUT_MS);
  try {
    const response = await fetch(url, { ...init, signal: controller.signal, redirect: 'error' });
    diagnostics.http_status = response.status;
    const body = await response.text();
    if (Buffer.byteLength(body, 'utf8') > MAX_CANCELLATION_PROVIDER_PAGE_BYTES) {
      diagnostics.validation_failure = 'response_too_large';
      return null;
    }
    let payload: any = null;
    if (body) {
      try { payload = JSON.parse(body); } catch {
        diagnostics.validation_failure = 'invalid_json';
        return null;
      }
    }
    diagnostics.provider_error_code = getSafeWompiProviderErrorCode(payload) ?? null;
    return { response, payload };
  } catch {
    diagnostics.validation_failure = 'request_failed_or_timeout';
    return null;
  } finally {
    clearTimeout(timeout);
  }
}

type CancellationProviderResult =
  | { status: 'verified'; verification: Record<string, unknown> }
  | { status: 'active' | 'payment_in_progress' | 'payment_approved' | 'unknown' };

async function disableAndVerifyPaymentLink(
  attempt: Record<string, any>,
  wompiConfig: ReturnType<typeof getWompiRuntimeConfig>,
  orderId: string,
): Promise<CancellationProviderResult> {
  const startedAt = Date.now();
  const attemptId = attempt.id;
  const providerSessionId = attempt.provider_session_id;
  if (typeof providerSessionId !== 'string' || !providerSessionIdPattern.test(providerSessionId)
      || attempt.provider_session_type !== 'payment_link'
      || typeof attempt.reference !== 'string'
      || typeof attempt.session_created_at !== 'string'
      || !Number.isFinite(Date.parse(attempt.session_created_at))) {
    const diagnostics = createCancellationProviderDiagnostics();
    diagnostics.validation_failure = 'attempt_metadata_invalid';
    logCancellationProviderStage('deactivate_link', startedAt, orderId, attemptId, providerSessionId, diagnostics);
    return { status: 'unknown' };
  }

  const linkUrl = `${wompiConfig.apiBaseUrl}/payment_links/${encodeURIComponent(providerSessionId)}`;
  const headers = {
    Authorization: `Bearer ${wompiConfig.privateKey}`,
    Accept: 'application/json',
    'Content-Type': 'application/json',
  };
  const deactivationStartedAt = Date.now();
  const deactivationDiagnostics = createCancellationProviderDiagnostics();
  const deactivation = await fetchCancellationProviderResponse(linkUrl, {
    method: 'PATCH',
    headers,
    body: JSON.stringify({ active: false }),
  }, deactivationDiagnostics);
  logCancellationProviderStage('deactivate_link', deactivationStartedAt, orderId, attemptId, providerSessionId, deactivationDiagnostics);
  if (!deactivation?.response.ok) return { status: 'unknown' };

  const verifyLink = async (stage: 'verify_link_before_scan' | 'verify_link_after_scan') => {
    const startedAt = Date.now();
    const diagnostics = createCancellationProviderDiagnostics();
    const result = await fetchCancellationProviderResponse(linkUrl, { method: 'GET', headers }, diagnostics);
    if (!result?.response.ok) {
      logCancellationProviderStage(stage, startedAt, orderId, attemptId, providerSessionId, diagnostics);
      return null;
    }
    const link = result.payload?.data;
    if (link?.id !== providerSessionId || typeof link.active !== 'boolean') {
      diagnostics.validation_failure = 'link_response_invalid';
      logCancellationProviderStage(stage, startedAt, orderId, attemptId, providerSessionId, diagnostics);
      return null;
    }
    if (link.active) diagnostics.validation_failure = 'link_still_active';
    logCancellationProviderStage(stage, startedAt, orderId, attemptId, providerSessionId, diagnostics);
    return link.active as boolean;
  };

  const activeAfterDeactivation = await verifyLink('verify_link_before_scan');
  if (activeAfterDeactivation === null) return { status: 'unknown' };
  if (activeAfterDeactivation) return { status: 'active' };

  const sessionCreatedAt = new Date(attempt.session_created_at);
  const fromDate = sessionCreatedAt.toISOString().slice(0, 10);
  const untilDate = new Date().toISOString().slice(0, 10);
  const pageSize = 100;
  let totalPages: number | null = null;
  let page = 1;
  const transactionScanStartedAt = Date.now();
  let transactionDiagnostics = createCancellationProviderDiagnostics();

  while (page <= (totalPages ?? 1)) {
    const query = new URLSearchParams({
      from_date: fromDate,
      until_date: untilDate,
      page: String(page),
      page_size: String(pageSize),
    });
    transactionDiagnostics = createCancellationProviderDiagnostics();
    const result = await fetchCancellationProviderResponse(
      `${wompiConfig.apiBaseUrl}/transactions?${query}`,
      { method: 'GET', headers },
      transactionDiagnostics,
    );
    const pagination = result ? getTransactionPagination(result.payload) : null;
    if (result && pagination) {
      transactionDiagnostics.pagination_shape = pagination.shape;
      transactionDiagnostics.pagination_keys = getTransactionPaginationKeys(result.payload);
    }
    if (!result?.response.ok || !Array.isArray(result.payload?.data)) {
      if (result && !Array.isArray(result.payload?.data)) transactionDiagnostics.validation_failure = 'transactions_response_invalid';
      logCancellationProviderStage('list_transactions', transactionScanStartedAt, orderId, attemptId, providerSessionId, transactionDiagnostics);
      return { status: 'unknown' };
    }
    if (!pagination || pagination.shape !== 'valid' || pagination.totalPages === null) {
      transactionDiagnostics.validation_failure = 'pagination_invalid';
      logCancellationProviderStage('list_transactions', transactionScanStartedAt, orderId, attemptId, providerSessionId, transactionDiagnostics);
      return { status: 'unknown' };
    }
    const reportedPages = pagination.totalPages;
    if (totalPages !== null && totalPages !== reportedPages) {
      transactionDiagnostics.validation_failure = 'pagination_changed';
      logCancellationProviderStage('list_transactions', transactionScanStartedAt, orderId, attemptId, providerSessionId, transactionDiagnostics);
      return { status: 'unknown' };
    }
    totalPages = reportedPages;

    for (const transaction of result.payload.data) {
      if (transaction?.payment_link_id !== providerSessionId) continue;
      if (transaction.currency !== 'COP'
          || transaction.amount_in_cents !== Math.round(Number(attempt.expected_amount) * 100)) {
        transactionDiagnostics.validation_failure = 'transaction_amount_or_currency_mismatch';
        logCancellationProviderStage('list_transactions', transactionScanStartedAt, orderId, attemptId, providerSessionId, transactionDiagnostics);
        return { status: 'unknown' };
      }
      if (transaction.status === 'APPROVED') {
        transactionDiagnostics.validation_failure = 'approved_transaction_found';
        logCancellationProviderStage('list_transactions', transactionScanStartedAt, orderId, attemptId, providerSessionId, transactionDiagnostics);
        return { status: 'payment_approved' };
      }
      if (transaction.status === 'PENDING') {
        transactionDiagnostics.validation_failure = 'pending_transaction_found';
        logCancellationProviderStage('list_transactions', transactionScanStartedAt, orderId, attemptId, providerSessionId, transactionDiagnostics);
        return { status: 'payment_in_progress' };
      }
      if (!['DECLINED', 'ERROR', 'VOIDED'].includes(transaction.status)) {
        transactionDiagnostics.validation_failure = 'transaction_status_invalid';
        logCancellationProviderStage('list_transactions', transactionScanStartedAt, orderId, attemptId, providerSessionId, transactionDiagnostics);
        return { status: 'unknown' };
      }
    }

    page += 1;
  }

  logCancellationProviderStage('list_transactions', transactionScanStartedAt, orderId, attemptId, providerSessionId, transactionDiagnostics);
  const activeAfterTransactionScan = await verifyLink('verify_link_after_scan');
  if (activeAfterTransactionScan === null || activeAfterTransactionScan) return { status: 'unknown' };

  return {
    status: 'verified',
    verification: {
      provider_session_id: providerSessionId,
      reference: attempt.reference,
      link_active: false,
      transactions_terminal: true,
      verified_at: new Date().toISOString(),
    },
  };
}

export async function handleOrderCancellation(
  res: any,
  userId: string,
  orderId: string,
) {
  if (!supabaseAdmin) return jsonError(res, 503, 'El servicio de pedidos no está disponible.');

  const { data: order, error: orderError } = await supabaseAdmin
    .from('orders')
    .select('id,user_id,status')
    .eq('id', orderId)
    .maybeSingle();
  if (orderError) return respondWithOrderError(res, 'Read order before cancellation failed', orderError);
  if (!order || order.user_id !== userId) return jsonError(res, 404, 'Pedido no encontrado.');
  if (order.status !== 'pending_payment' && order.status !== 'cancelled') {
    return jsonError(res, 409, 'El pedido ya no está pendiente y no puede cancelarse.');
  }

  const { data: attempts, error: attemptsError } = await supabaseAdmin
    .from('payment_attempts')
    .select('id,reference,status,session_state,session_created_at,expected_amount,transaction_id,provider_session_id,provider_session_type')
    .eq('order_id', orderId)
    .order('attempt_number', { ascending: true })
    .order('id', { ascending: true });
  if (attemptsError) return respondWithOrderError(res, 'Read payment attempts before cancellation failed', attemptsError);

  const providerVerifications: Record<string, unknown>[] = [];
  if (order.status !== 'cancelled') {
    const linkedAttempts = (attempts ?? []).filter((attempt: Record<string, any>) => attempt.provider_session_id !== null);
    if (linkedAttempts.length > 0) {
      let wompiConfig: ReturnType<typeof getWompiRuntimeConfig>;
      try {
        wompiConfig = getWompiRuntimeConfig();
      } catch {
        return jsonError(res, 503, 'No fue posible verificar el estado del enlace de pago.');
      }

      for (const attempt of linkedAttempts) {
        const verification = await disableAndVerifyPaymentLink(attempt, wompiConfig, orderId);
        if (verification.status === 'active') return jsonError(res, 409, 'El enlace de pago sigue activo.');
        if (verification.status === 'payment_approved') return jsonError(res, 409, 'El pago ya fue aprobado.');
        if (verification.status === 'payment_in_progress') return jsonError(res, 409, 'Hay una transacción de pago en curso.');
        if (verification.status !== 'verified') return jsonError(res, 503, 'No fue posible verificar completamente el enlace de pago.');
        providerVerifications.push(verification.verification);
      }
    }
  }

  const { data, error } = await supabaseAdmin.rpc('cancel_pending_order', {
    p_order_id: orderId,
    p_user_id: userId,
    p_provider_verifications: providerVerifications,
  });
  if (error) return respondWithOrderError(res, 'Cancel pending order failed', error);

  const status = data && typeof data === 'object' ? (data as any).status : null;
  if (status === 'not_found_or_not_owned') return jsonError(res, 404, 'Pedido no encontrado.');
  if (status && status !== 'cancelled') {
    const messages: Record<string, string> = {
      payment_approved: 'El pago ya fue aprobado.',
      payment_link_active: 'El enlace de pago sigue activo.',
      payment_link_unknown: 'No fue posible confirmar el estado del enlace de pago.',
      state_conflict: 'El pedido ya no está pendiente y no puede cancelarse.',
    };
    return jsonError(res, status === 'payment_link_unknown' ? 503 : 409, messages[status] ?? 'No se pudo cancelar el pedido.');
  }
  if (status !== 'cancelled') {
    console.error('Pending order cancellation RPC returned an unexpected result.');
    return jsonError(res, 500, 'No se confirmó la cancelación del pedido.');
  }

  return jsonResponse(res, {
    ok: true,
    data: { order: { id: orderId, status: 'cancelled' } },
  });
}

export async function handlePaymentSession(req: any, res: any) {
  if (req.method !== 'POST') {
    return jsonError(res, 405, 'Método no permitido.');
  }
  if (!getWompiPaymentSessionsEnabled()) {
    return jsonError(res, 503, 'La creación de sesiones de pago está deshabilitada temporalmente.');
  }

  let wompiConfig;
  try {
    wompiConfig = getWompiRuntimeConfig();
    getWompiEventsSecret(wompiConfig.mode);
  } catch {
    return jsonError(res, 503, 'El servicio de pago no está configurado para el ambiente seleccionado.');
  }

  const user = await authenticateOrderRequest(req, res);
  if (!user) return;
  try {
    const allowedUserId = getWompiPaymentSessionsAllowedUserId(wompiConfig.mode);
    if (allowedUserId && allowedUserId !== user.id) {
      return jsonError(res, 403, 'La creación de pagos no está habilitada para esta cuenta.');
    }
  } catch {
    return jsonError(res, 503, 'El servicio de pago no está configurado para el ambiente seleccionado.');
  }

  const orderId = req.query?.id;
  if (typeof orderId !== 'string' || !orderUuidPattern.test(orderId)) {
    return jsonError(res, 400, 'El identificador del pedido no es válido.');
  }
  if (!supabaseAdmin) {
    return jsonError(res, 503, 'El servicio de pedidos no está disponible.');
  }

  const userClient = createPaymentUserOrderClient(user.token);
  if (!userClient) {
    return jsonError(res, 503, 'El servicio de pedidos no está disponible.');
  }

  const { data: ownedOrder, error: ownershipError } = await userClient
    .from('orders')
    .select('id')
    .eq('id', orderId)
    .maybeSingle();

  if (ownershipError) {
    console.error('Payment-session ownership check failed', {
      code: getSafeProviderErrorCode(ownershipError),
    });
    return jsonError(res, 503, 'El servicio de pedidos no está disponible.');
  }
  if (!ownedOrder) {
    return jsonError(res, 404, 'Pedido no encontrado.');
  }

  const { data: order, error: orderError } = await supabaseAdmin
    .from('orders')
    .select('id,user_id,email,status,total,currency,expires_at,inventory_reservations(status,expires_at)')
    .eq('id', orderId)
    .maybeSingle();

  if (orderError) {
    return respondWithOrderError(res, 'Read order for payment session failed', orderError);
  }
  if (!order || order.user_id !== user.id) {
    return jsonError(res, 404, 'Pedido no encontrado.');
  }
  if (order.status !== 'pending_payment') {
    return jsonError(res, 409, 'El pedido ya no está pendiente de pago.');
  }
  if (!z.string().trim().email().safeParse(order.email).success) {
    return jsonError(res, 422, 'El correo del pedido no es válido para continuar con el pago.');
  }

  const claimToken = randomUUID();
  const { data: claim, error: claimError } = await supabaseAdmin.rpc('claim_payment_session', {
    p_order_id: orderId,
    p_user_id: user.id,
    p_claim_token: claimToken,
  });

  if (claimError) {
    console.error('Claim payment session failed', { code: getSafeProviderErrorCode(claimError) });
    return respondWithTemporaryPaymentError(res);
  }
  if (!claim || typeof claim !== 'object' || typeof claim.status !== 'string') {
    console.error('Claim payment session returned an invalid result.');
    return respondWithTemporaryPaymentError(res);
  }

  if (claim.status === 'ready') {
    const expiry = parseFutureExpiry(claim.checkout_expires_at);
    if (!checkoutUrlIsAllowed(claim.checkout_url) || !expiry) {
      console.error('Persisted payment session failed response validation.');
      return respondWithTemporaryPaymentError(res);
    }
    return jsonResponse(res, {
      ok: true,
      data: { checkoutUrl: claim.checkout_url, expiresAt: expiry.iso },
    });
  }

  if (claim.status === 'in_progress') {
    return jsonResponse(res, { ok: true, data: { status: 'in_progress' } }, 202);
  }
  if (claim.status === 'outcome_unknown') {
    return respondWithTemporaryPaymentError(res);
  }
  if (claim.status === 'conflict') {
    return jsonError(res, 409, 'No es posible iniciar el pago para este pedido.');
  }
  if (claim.status !== 'claimed') {
    console.error('Claim payment session returned an unsupported status.');
    return respondWithTemporaryPaymentError(res);
  }

  const attemptId = claim.attempt_id;
  const rpcClaimToken = claim.claim_token;
  if (typeof attemptId !== 'string' || !uuidPattern.test(attemptId)) {
    console.error('Claimed payment session has an invalid attempt identifier.');
    return respondWithTemporaryPaymentError(res);
  }
  if (typeof rpcClaimToken !== 'string' || !uuidPattern.test(rpcClaimToken) || rpcClaimToken !== claimToken) {
    console.error('Claimed payment session has invalid claim identifiers.');
    const { error } = await completeClaim(attemptId, claimToken, 'retryable');
    if (error) {
      console.error('Release payment-session claim with invalid token failed', {
        code: getSafeProviderErrorCode(error),
      });
    }
    return respondWithTemporaryPaymentError(res);
  }

  const attemptReference = claim.reference;
  if (typeof attemptReference !== 'string' || !/^[A-Za-z0-9_-]{1,120}$/.test(attemptReference)) {
    console.error('Claimed payment session has an invalid attempt reference.');
    const { error } = await completeClaim(attemptId, rpcClaimToken, 'retryable');
    if (error) {
      console.error('Release payment-session claim with invalid reference failed', {
        code: getSafeProviderErrorCode(error),
      });
    }
    return respondWithTemporaryPaymentError(res);
  }

  const amount = Number(claim.expected_amount);
  const currency = claim.currency;
  if (
    !Number.isFinite(amount)
    || amount <= 0
    || !Number.isSafeInteger(Math.round(amount * 100))
    || Math.abs(amount * 100 - Math.round(amount * 100)) > 0.000001
    || currency !== 'COP'
    || Number(order.total) !== amount
    || order.currency !== currency
  ) {
    console.error('Claimed payment session has invalid server-side payment details.');
    const { error } = await completeClaim(attemptId, rpcClaimToken, 'retryable');
    if (error) {
      console.error('Release invalid payment-session details failed', {
        code: getSafeProviderErrorCode(error),
      });
    }
    return respondWithTemporaryPaymentError(res);
  }

  const reservations = order.inventory_reservations;
  const orderExpiry = parseFutureExpiry(order.expires_at);
  if (!Array.isArray(reservations) || reservations.length === 0 || !orderExpiry || reservations.some((reservation: any) => reservation.status !== 'active')) {
    const { error } = await completeClaim(attemptId, rpcClaimToken, 'retryable');
    if (error) {
      console.error('Release invalid payment-session claim failed', {
        code: getSafeProviderErrorCode(error),
      });
      return respondWithTemporaryPaymentError(res);
    }
    return jsonError(res, 409, 'La reserva del pedido ya no está vigente.');
  }

  const reservationExpiries = reservations.map((reservation: any) => parseFutureExpiry(reservation.expires_at));
  if (reservationExpiries.some((expiry: ReturnType<typeof parseFutureExpiry>) => !expiry)) {
    const { error } = await completeClaim(attemptId, rpcClaimToken, 'retryable');
    if (error) {
      console.error('Release expired payment-session claim failed', {
        code: getSafeProviderErrorCode(error),
      });
      return respondWithTemporaryPaymentError(res);
    }
    return jsonError(res, 409, 'La reserva del pedido ya no está vigente.');
  }

  const earliestReservationExpiry = (reservationExpiries as Array<NonNullable<ReturnType<typeof parseFutureExpiry>>>).reduce(
    (earliest, expiry) => Math.min(earliest, expiry.milliseconds),
    Number.POSITIVE_INFINITY,
  );
  const providerExpiresAt = new Date(Math.min(orderExpiry.milliseconds, earliestReservationExpiry)).toISOString();
  const redirectUrl = getWompiReturnUrl(wompiConfig, process.env, orderId);
  if (wompiConfig.mode === 'production' && !redirectUrl) {
    const { error } = await completeClaim(attemptId, rpcClaimToken, 'retryable');
    if (error) {
      console.error('Release payment-session claim without a Production return URL failed', {
        code: getSafeProviderErrorCode(error),
      });
    }
    return jsonError(res, 503, 'El retorno seguro de pago no está configurado.');
  }

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), MAX_PROVIDER_WAIT_MS);
  let providerResponse: Response;
  try {
    providerResponse = await fetch(`${wompiConfig.apiBaseUrl}/payment_links`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${wompiConfig.privateKey}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        name: 'Pago de pedido',
        description: 'Pago de pedido Urban Sport Store',
        reference: attemptReference,
        single_use: true,
        collect_shipping: false,
        amount_in_cents: Math.round(amount * 100),
        currency,
        expires_at: providerExpiresAt,
        ...(redirectUrl ? { redirect_url: redirectUrl } : {}),
      }),
      signal: controller.signal,
    });
  } catch {
    clearTimeout(timeout);
    const { error } = await completeClaim(attemptId, rpcClaimToken, 'outcome_unknown');
    if (error) {
      console.error('Persist ambiguous payment-link outcome failed', {
        code: getSafeProviderErrorCode(error),
      });
    }
    return respondWithTemporaryPaymentError(res);
  } finally {
    clearTimeout(timeout);
  }

  if (!providerResponse.ok) {
    let providerErrorCode: string | undefined;
    let providerErrorDetails: ReturnType<typeof getSafeWompiProviderErrorDetails> | undefined;
    try {
      const providerErrorPayload = await providerResponse.json();
      providerErrorCode = getSafeWompiProviderErrorCode(providerErrorPayload);
      providerErrorDetails = getSafeWompiProviderErrorDetails(providerErrorPayload);
    } catch {
      providerErrorCode = undefined;
      providerErrorDetails = undefined;
    }
    console.error('Wompi payment-link rejected', {
      provider_http_status: providerResponse.status,
      ...(providerErrorCode ? { provider_error_code: providerErrorCode } : {}),
      provider_error_category: categorizeWompiProviderError(providerResponse.status),
      ...(providerErrorDetails ?? {}),
    });

    const isDefinitiveRejection = providerResponse.status >= 400
      && providerResponse.status < 500
      && providerResponse.status !== 408
      && providerResponse.status !== 429;
    const { data, error } = await completeClaim(attemptId, rpcClaimToken, isDefinitiveRejection ? 'failed' : 'outcome_unknown');
    if (error || !data || typeof data !== 'object') {
      console.error('Complete rejected/ambiguous payment link failed', {
        code: getSafeProviderErrorCode(error),
      });
    }
    return jsonError(res, 502, 'Wompi no pudo iniciar el enlace de pago.');
  }

  let providerPayload: any;
  try {
    providerPayload = await providerResponse.json();
  } catch {
    const { error } = await completeClaim(attemptId, rpcClaimToken, 'outcome_unknown');
    if (error) {
      console.error('Persist invalid payment-link response failed', {
        code: getSafeProviderErrorCode(error),
      });
    }
    return jsonError(res, 502, 'Wompi devolvió una respuesta inválida.');
  }

  const providerSessionId = providerPayload?.data?.id;
  const providerUrl = providerPayload?.data?.url;
  const providerAmount = providerPayload?.data?.amount_in_cents;
  const providerCurrency = providerPayload?.data?.currency;
  const providerMerchantPublicKey = providerPayload?.data?.merchant_public_key;
  const providerSingleUse = providerPayload?.data?.single_use;
  const providerExpiry = parseFutureExpiry(providerPayload?.data?.expires_at);
  const validProviderSessionId = typeof providerSessionId === 'string' && providerSessionIdPattern.test(providerSessionId)
    ? providerSessionId
    : null;
  const safeProviderExpiry = providerExpiry && providerExpiry.milliseconds <= Date.parse(providerExpiresAt)
    ? providerExpiry
    : null;
  const checkoutUrl = validProviderSessionId
    ? checkoutUrlIsAllowed(providerUrl, validProviderSessionId)
      ? new URL(providerUrl).toString()
      : `https://checkout.wompi.co/l/${validProviderSessionId}`
    : null;

  if (!validProviderSessionId
    || !checkoutUrlIsAllowed(checkoutUrl, validProviderSessionId)
    || !safeProviderExpiry
    || providerAmount !== Math.round(amount * 100)
    || providerCurrency !== currency
    || providerMerchantPublicKey !== wompiConfig.publicKey
    || providerSingleUse !== true) {
    const { error } = await completeClaim(attemptId, rpcClaimToken, 'outcome_unknown', null, null, validProviderSessionId, providerExpiry?.iso ?? null);
    if (error) {
      console.error('Persist invalid payment-link metadata failed', {
        code: getSafeProviderErrorCode(error),
      });
    }
    return jsonError(res, 502, 'Wompi devolvió una respuesta inválida.');
  }

  const { data: completion, error: completionError } = await completeClaim(
    attemptId,
    rpcClaimToken,
    'ready',
    checkoutUrl,
    safeProviderExpiry.iso,
    validProviderSessionId,
    safeProviderExpiry.iso,
  );
  if (completionError || !completion || completion.status !== 'ready') {
    console.error('Persist payment-link session failed', {
      code: getSafeProviderErrorCode(completionError),
      status: typeof completion?.status === 'string' ? completion.status : 'INVALID_RESULT',
    });
    return respondWithTemporaryPaymentError(res);
  }

  const { data: lookup, error: lookupError } = await supabaseAdmin.rpc('lookup_payment_link_session', {
    p_provider_session_id: validProviderSessionId,
    p_expected_user_id: user.id,
    p_expected_order_id: orderId,
  });
  if (
    lookupError
    || !lookup
    || lookup.status !== 'matched'
    || lookup.attempt_id !== attemptId
    || lookup.user_id !== user.id
    || lookup.order_id !== orderId
    || lookup.session_state !== 'ready'
    || lookup.provider_session_type !== 'payment_link'
  ) {
    console.error('Persisted payment-link session lookup did not match its order.', {
      code: getSafeProviderErrorCode(lookupError),
    });
    return respondWithTemporaryPaymentError(res);
  }

  const persistedExpiry = parseFutureExpiry(completion.checkout_expires_at);
  if (!checkoutUrlIsAllowed(completion.checkout_url) || !persistedExpiry || persistedExpiry.milliseconds !== safeProviderExpiry.milliseconds) {
    console.error('Persisted payment-link session failed final response validation.');
    return respondWithTemporaryPaymentError(res);
  }

  return jsonResponse(res, {
    ok: true,
    data: {
      checkoutUrl: completion.checkout_url,
      expiresAt: persistedExpiry.iso,
    },
  });
}

const wompiTransactionStatuses: Record<string, string> = {
  APPROVED: 'approved',
  DECLINED: 'rejected',
  VOIDED: 'voided',
  ERROR: 'error',
  PENDING: 'pending',
};
const MAX_RETURN_BODY_BYTES = 4096;
const MAX_RETURN_TRANSACTION_BYTES = 65_536;
const RETURN_TRANSACTION_TIMEOUT_MS = 5000;

export async function handleWompiPaymentReturn(req: any, res: any) {
  if (req.method !== 'POST') return jsonError(res, 405, 'Método no permitido.');
  if (!getWompiPaymentSessionsEnabled()) {
    return jsonError(res, 503, 'La verificación de pagos está deshabilitada temporalmente.');
  }
  if (!supabaseAdmin) return jsonError(res, 503, 'El servicio de pagos no está disponible.');

  const orderId = req.query?.id;
  if (typeof orderId !== 'string' || !orderUuidPattern.test(orderId)) {
    return jsonError(res, 400, 'El identificador del pedido no es válido.');
  }

  let token: string;
  let userClient: ReturnType<typeof createPaymentUserOrderClient>;
  try {
    token = await getBearerToken(req);
    userClient = createPaymentUserOrderClient(token);
  } catch {
    return jsonError(res, 401, 'No autenticado.');
  }
  if (!supabaseAdmin) return jsonError(res, 503, 'El servicio de autenticación no está disponible.');
  const { data: authData, error: authError } = await supabaseAdmin.auth.getUser(token);
  if (authError || !authData?.user) return jsonError(res, 401, 'No autenticado.');
  const user = { id: authData.user.id };
  const { data: profile, error: profileError } = await userClient
    .from('profiles')
    .select('id,is_active')
    .eq('id', user.id)
    .maybeSingle();
  if (profileError) {
    console.warn('wompi_payment_return', { category: 'profile_read_failed' });
    return jsonError(res, 503, 'No fue posible verificar la cuenta.');
  }
  if (!profile || profile.id !== user.id || profile.is_active !== true) {
    return jsonError(res, 403, 'La cuenta no está autorizada para consultar este pago.');
  }

  let body: unknown = req.body;
  if (typeof body === 'string') {
    if (Buffer.byteLength(body, 'utf8') > MAX_RETURN_BODY_BYTES) {
      return jsonError(res, 413, 'La solicitud no es válida.');
    }
    try {
      body = JSON.parse(body);
    } catch {
      body = null;
    }
  }
  const request = z.object({
    transactionId: z.string().regex(/^[A-Za-z0-9_-]{1,128}$/),
  }).strict().safeParse(body);
  if (!request.success) return jsonError(res, 400, 'El identificador de transacción no es válido.');

  let wompiConfig;
  try {
    wompiConfig = getWompiRuntimeConfig();
  } catch {
    return jsonError(res, 503, 'El servicio de pago no está configurado para el ambiente seleccionado.');
  }
  try {
    const allowedUserId = getWompiPaymentSessionsAllowedUserId(wompiConfig.mode);
    if (allowedUserId && allowedUserId !== user.id) {
      return jsonError(res, 403, 'La verificación de pagos no está habilitada para esta cuenta.');
    }
  } catch {
    return jsonError(res, 503, 'El servicio de pago no está configurado para el ambiente seleccionado.');
  }

  let providerResponse: Response;
  let providerBody: string;
  try {
    providerResponse = await fetchWompiReadWithRetry(
      `${wompiConfig.apiBaseUrl}/transactions/${encodeURIComponent(request.data.transactionId)}`,
      {
        method: 'GET',
        headers: {
          Authorization: `Bearer ${wompiConfig.privateKey}`,
          Accept: 'application/json',
        },
        redirect: 'error',
      },
      RETURN_TRANSACTION_TIMEOUT_MS,
    );
    providerBody = await providerResponse.text();
  } catch {
    console.warn('wompi_payment_return', { category: 'provider_unavailable', retryable: true });
    return jsonError(res, 503, 'No fue posible verificar el pago. Intenta nuevamente.');
  }

  if (!providerResponse.ok) {
    console.warn('wompi_payment_return', {
      category: providerResponse.status === 401 || providerResponse.status === 403
        ? 'provider_credentials_rejected'
        : 'provider_transaction_unavailable',
      provider_http_status: providerResponse.status,
    });
    return jsonError(res, 503, 'No fue posible verificar el pago. Intenta nuevamente.');
  }
  if (Buffer.byteLength(providerBody, 'utf8') > MAX_RETURN_TRANSACTION_BYTES) {
    return jsonError(res, 502, 'Wompi devolvió una respuesta inválida.');
  }

  let providerPayload: unknown;
  try {
    providerPayload = JSON.parse(providerBody);
  } catch {
    return jsonError(res, 502, 'Wompi devolvió una respuesta inválida.');
  }
  const transaction = providerPayload && typeof providerPayload === 'object'
    && 'data' in providerPayload
    && (providerPayload as { data?: unknown }).data
    && typeof (providerPayload as { data: unknown }).data === 'object'
    ? (providerPayload as { data: Record<string, unknown> }).data
    : null;
  const transactionId = request.data.transactionId;
  const paymentLinkId = transaction?.payment_link_id;
  const amountInCents = transaction?.amount_in_cents;
  const currency = transaction?.currency;
  const providerStatus = transaction?.status;
  if (transaction?.id !== transactionId
    || typeof paymentLinkId !== 'string'
    || !providerSessionIdPattern.test(paymentLinkId)
    || !Number.isSafeInteger(amountInCents)
    || Number(amountInCents) <= 0
    || currency !== 'COP'
    || typeof providerStatus !== 'string'
    || !Object.hasOwn(wompiTransactionStatuses, providerStatus)) {
    console.warn('wompi_payment_return', { category: 'provider_response_invalid', retryable: false });
    return jsonError(res, 502, 'Wompi devolvió una respuesta inválida.');
  }

  const fingerprint = createHash('sha256')
    .update(`transaction-return:${transactionId}:${providerStatus}:${amountInCents}:${currency}`)
    .digest('hex');
  const providerReference = typeof transaction.reference === 'string'
    && /^[A-Za-z0-9_-]{1,120}$/.test(transaction.reference)
    ? transaction.reference
    : null;
  let reconciliationCall;
  try {
    reconciliationCall = await retryIdempotentRpc(() => supabaseAdmin.rpc(
      'process_verified_wompi_event_by_provider_session',
      {
      p_event_fingerprint: fingerprint,
      p_provider_event_id: null,
      p_provider_session_id: paymentLinkId,
      p_transaction_id: transactionId,
      p_event_type: 'transaction.updated',
      p_provider_status: wompiTransactionStatuses[providerStatus],
      p_amount: Number(amountInCents) / 100,
      p_currency: currency,
      p_received_at: new Date().toISOString(),
      p_provider_transaction_reference: providerReference,
      p_expected_user_id: user.id,
      p_expected_order_id: orderId,
      },
    ));
  } catch {
    console.error('wompi_payment_return', { category: 'reconciliation_failed' });
    return jsonError(res, 503, 'No fue posible actualizar el estado del pago. Intenta nuevamente.');
  }
  const { data: reconciliation, error: reconciliationError } = reconciliationCall;
  if (reconciliationError) {
    console.error('wompi_payment_return', {
      category: 'reconciliation_failed',
      code: getSafeProviderErrorCode(reconciliationError),
    });
    return jsonError(res, 503, 'No fue posible actualizar el estado del pago. Intenta nuevamente.');
  }
  const reconciliationStatus = reconciliation && typeof reconciliation === 'object'
    ? (reconciliation as { status?: unknown }).status
    : null;
  if (!['applied', 'duplicate', 'stale', 'review_required'].includes(String(reconciliationStatus))) {
    console.warn('wompi_payment_return', { category: 'reconciliation_unmatched', retryable: false });
    return jsonError(res, 409, 'El pago no pudo conciliarse con el pedido.');
  }

  const { data: order, error: orderError } = await userClient
    .from('orders')
    .select('id,status,payment_status')
    .eq('id', orderId)
    .maybeSingle();
  if (orderError || !order) {
    console.error('wompi_payment_return', {
      category: 'reconciled_order_read_failed',
      code: getSafeProviderErrorCode(orderError),
    });
    return jsonError(res, 503, 'No fue posible consultar el estado actualizado del pago.');
  }

  return jsonResponse(res, {
    ok: true,
    data: {
      status: order.payment_status,
      orderStatus: order.status,
      reconciliation: reconciliationStatus,
    },
  });
}

const requoteOrderUuidPattern = orderUuidPattern;
const requoteRequestSchema = shippingQuoteRequestSchema.extend({
  shippingQuoteId: z.string().uuid(),
  confirmedTotal: z.number().finite().nonnegative(),
  expectedUpdatedAt: z.string().datetime(),
}).strict();

const conflictMessages: Record<string, string> = {
  attempt_not_terminal: 'Existe un intento activo o desconocido.',
  order_unavailable: 'El pedido ya no está disponible para re-cotizar.',
  payment_unavailable: 'El pago ya no está disponible para re-cotizar.',
  quote_unavailable: 'La cotización venció o no coincide con el pedido.',
  rate_changed: 'La tarifa cambió; solicita una cotización nueva.',
  rate_snapshot_changed: 'La tarifa cambió; solicita una cotización nueva.',
  cart_changed: 'El carrito del pedido cambió; vuelve a cotizar.',
  product_changed: 'Un producto cambió; vuelve a cotizar.',
  shipping_data_missing: 'Faltan datos logísticos del producto.',
  weight_band_changed: 'El peso ya no coincide con la tarifa.',
  inventory_unavailable: 'No hay inventario disponible para re-reservar.',
  reservation_consumed: 'La reserva ya fue consumida.',
  quote_stale: 'La cotización ya no coincide con los precios o condiciones actuales.',
};

async function parseRequoteBody(req: any): Promise<unknown> {
  if (req.body !== undefined) {
    if (typeof req.body !== 'string') return req.body;
    try {
      return JSON.parse(req.body);
    } catch {
      return null;
    }
  }

  if (typeof req?.[Symbol.asyncIterator] !== 'function') return null;
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of req) {
    const part = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    size += part.byteLength;
    if (size > 16384) throw new Error('BODY_TOO_LARGE');
    chunks.push(part);
  }
  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
  } catch {
    return null;
  }
}

export async function handleOrderRequote(req: any, res: any) {
  if (req.method !== 'POST') return jsonError(res, 405, 'Método no permitido.');
  const user = await authenticateOrderRequest(req, res);
  if (!user) return;
  const orderId = req.query?.id;
  if (typeof orderId !== 'string' || !requoteOrderUuidPattern.test(orderId)) {
    return jsonError(res, 400, 'El identificador del pedido no es válido.');
  }
  if (!supabaseAdmin) return jsonError(res, 503, 'El servicio de pedidos no está disponible.');

  let body: unknown;
  try {
    body = await parseRequoteBody(req);
  } catch (error: any) {
    return jsonError(res, error?.message === 'BODY_TOO_LARGE' ? 413 : 400, 'La solicitud no es válida.');
  }
  const parsed = requoteRequestSchema.safeParse(body);
  if (!parsed.success) return jsonError(res, 400, parsed.error.issues[0]?.message ?? 'La solicitud no es válida.');

  const { data, error } = await supabaseAdmin.rpc('confirm_pending_order_requote', {
    p_order_id: orderId,
    p_user_id: user.id,
    p_shipping_quote_id: parsed.data.shippingQuoteId,
    p_destination_code: parsed.data.destinationCode,
    p_address: parsed.data.address,
    p_items: [...parsed.data.items].sort((left, right) => left.productId.localeCompare(right.productId)),
    p_confirmed_total: parsed.data.confirmedTotal,
    p_expected_updated_at: parsed.data.expectedUpdatedAt,
  });
  if (error) return respondWithOrderError(res, 'Confirm pending order reprice failed', error);
  if (!data || typeof data !== 'object' || typeof (data as any).status !== 'string') {
    return jsonError(res, 503, 'No se confirmó el nuevo total.');
  }

  const result = data as Record<string, unknown>;
  if (result.status === 'confirmation_required') {
    return jsonResponse(res, {
      ok: false,
      error: { code: 'confirmation_required', message: 'El total cambió. Revisa y confirma el nuevo importe.' },
      data: {
        previousTotal: result.previous_total,
        subtotal: result.subtotal,
        shipping: result.shipping,
        total: result.total,
      },
    }, 409);
  }
  if (result.status === 'conflict') {
    const reason = typeof result.reason === 'string' ? result.reason : 'order_unavailable';
    return jsonResponse(res, {
      ok: false,
      error: { code: reason, message: conflictMessages[reason] ?? 'No se puede retomar el pedido.' },
    }, 409);
  }
  if (result.status !== 'updated' && result.status !== 'already_applied') {
    return jsonError(res, 409, 'No se puede retomar el pedido.');
  }

  return jsonResponse(res, {
    ok: true,
    data: {
      status: result.status,
      orderId,
      total: result.total,
      shippingQuoteId: result.shipping_quote_id ?? parsed.data.shippingQuoteId,
      expiresAt: result.expires_at,
      reservationExpiresAt: result.reservation_expires_at,
    },
  });
}
