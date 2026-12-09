const MAX_SAFE_ATTEMPTS = 2;

function waitBeforeRetry(attempt: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 50 * attempt));
}

export async function fetchWompiReadWithRetry(
  url: string,
  init: RequestInit,
  timeoutMs: number,
  fetchImpl: typeof fetch = fetch,
): Promise<Response> {
  let lastError: unknown;
  for (let attempt = 1; attempt <= MAX_SAFE_ATTEMPTS; attempt += 1) {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), timeoutMs);
    let response: Response | undefined;
    try {
      response = await fetchImpl(url, { ...init, signal: controller.signal });
    } catch (error) {
      lastError = error;
    } finally {
      clearTimeout(timeout);
    }

    const transientStatus = response
      && (response.status === 408 || response.status === 429 || response.status >= 500);
    if (response && !transientStatus) return response;
    if (attempt < MAX_SAFE_ATTEMPTS) {
      await waitBeforeRetry(attempt);
      continue;
    }
  }
  if (lastError instanceof Error) throw lastError;
  throw new Error('Wompi read request failed.');
}

export async function retryIdempotentRpc<T extends { data: unknown; error: unknown }>(
  operation: () => Promise<T>,
): Promise<T> {
  let lastResult: T | undefined;
  let lastError: unknown;
  for (let attempt = 1; attempt <= MAX_SAFE_ATTEMPTS; attempt += 1) {
    try {
      lastResult = await operation();
      if (!lastResult.error) return lastResult;
    } catch (error) {
      lastError = error;
    }
    if (attempt < MAX_SAFE_ATTEMPTS) await waitBeforeRetry(attempt);
  }
  if (lastResult) return lastResult;
  if (lastError instanceof Error) throw lastError;
  throw new Error('Idempotent Wompi RPC failed.');
}