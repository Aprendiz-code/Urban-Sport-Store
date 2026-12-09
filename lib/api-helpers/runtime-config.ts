export type DeploymentEnvironment = 'development' | 'preview' | 'production';
export type WompiMode = 'sandbox' | 'production';

type RuntimeEnvironment = Record<string, string | undefined>;

export class RuntimeConfigurationError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'RuntimeConfigurationError';
  }
}

export interface SupabaseRuntimeConfig {
  deploymentEnvironment: DeploymentEnvironment;
  url: string;
  anonKey: string;
  serviceRoleKey: string | null;
}

export interface WompiRuntimeConfig {
  mode: WompiMode;
  eventEnvironment: 'test' | 'prod';
  apiBaseUrl: string;
  publicKey: string;
  privateKey: string;
}

function requiredValue(environment: RuntimeEnvironment, name: string): string {
  const value = environment[name];
  if (typeof value !== 'string' || value.trim() === '') {
    throw new RuntimeConfigurationError(`Required environment variable ${name} is missing or empty.`);
  }
  return value.trim();
}

function optionalValue(environment: RuntimeEnvironment, name: string): string | null {
  const value = environment[name];
  return typeof value === 'string' && value.trim() !== '' ? value.trim() : null;
}

export function getDeploymentEnvironment(
  environment: RuntimeEnvironment = process.env,
): DeploymentEnvironment {
  const value = environment.VERCEL_ENV;
  if (value === undefined) {
    if (environment.VERCEL === '1') {
      throw new RuntimeConfigurationError('VERCEL_ENV is missing in a Vercel deployment.');
    }
    return 'development';
  }
  if (value === '') {
    throw new RuntimeConfigurationError('VERCEL_ENV must not be empty.');
  }
  if (value === 'development' || value === 'preview' || value === 'production') return value;
  throw new RuntimeConfigurationError('VERCEL_ENV must be development, preview, or production.');
}

export function getSupabaseRuntimeConfig(
  environment: RuntimeEnvironment = process.env,
): SupabaseRuntimeConfig {
  const deploymentEnvironment = getDeploymentEnvironment(environment);
  const urlName = deploymentEnvironment === 'production'
    ? 'SUPABASE_URL_PRODUCTION'
    : 'SUPABASE_URL';
  const url = requiredValue(environment, urlName);

  let parsedUrl: URL;
  try {
    parsedUrl = new URL(url);
  } catch {
    throw new RuntimeConfigurationError(`${urlName} must be a valid URL.`);
  }
  if (parsedUrl.protocol !== 'https:' && deploymentEnvironment === 'production') {
    throw new RuntimeConfigurationError(`${urlName} must use HTTPS in Vercel Production.`);
  }

  return {
    deploymentEnvironment,
    url,
    anonKey: requiredValue(environment, 'SUPABASE_ANON_KEY'),
    serviceRoleKey: optionalValue(environment, 'SUPABASE_SERVICE_ROLE_KEY'),
  };
}

export function getWompiRuntimeConfig(
  environment: RuntimeEnvironment = process.env,
): WompiRuntimeConfig {
  const modeValue = requiredValue(environment, 'WOMPI_ENVIRONMENT');
  if (modeValue !== 'sandbox' && modeValue !== 'production') {
    throw new RuntimeConfigurationError('WOMPI_ENVIRONMENT must be sandbox or production.');
  }

  const mode: WompiMode = modeValue;
  const deploymentEnvironment = getDeploymentEnvironment(environment);
  if (mode === 'production' && deploymentEnvironment !== 'production') {
    throw new RuntimeConfigurationError(
      'WOMPI_ENVIRONMENT=production is allowed only when VERCEL_ENV=production.',
    );
  }

  const apiUrlName = mode === 'sandbox'
    ? 'WOMPI_API_BASE_URL'
    : 'WOMPI_API_BASE_URL_PRODUCTION';
  const publicKeyName = mode === 'sandbox'
    ? 'WOMPI_PUBLIC_KEY'
    : 'WOMPI_PUBLIC_KEY_PRODUCTION';
  const privateKeyName = mode === 'sandbox'
    ? 'WOMPI_PRIVATE_KEY'
    : 'WOMPI_PRIVATE_KEY_PRODUCTION';
  const publicKeyPrefix = mode === 'sandbox' ? 'pub_test_' : 'pub_prod_';
  const privateKeyPrefix = mode === 'sandbox' ? 'prv_test_' : 'prv_prod_';

  const configuredApiUrl = requiredValue(environment, apiUrlName);
  let parsedApiUrl: URL;
  try {
    parsedApiUrl = new URL(configuredApiUrl);
  } catch {
    throw new RuntimeConfigurationError(`${apiUrlName} must be a valid URL.`);
  }

  const path = parsedApiUrl.pathname.replace(/\/+$/, '');
  const hostAllowed = mode === 'sandbox'
    ? parsedApiUrl.hostname === 'sandbox.wompi.co'
    : parsedApiUrl.hostname === 'production.wompi.co';
  if (parsedApiUrl.protocol !== 'https:'
    || !hostAllowed
    || parsedApiUrl.port
    || parsedApiUrl.username
    || parsedApiUrl.password
    || parsedApiUrl.search
    || parsedApiUrl.hash
    || (path !== '' && path !== '/v1')) {
    const hostRequirement = mode === 'sandbox'
      ? 'https://sandbox.wompi.co/v1'
      : 'https://production.wompi.co/v1';
    throw new RuntimeConfigurationError(
      `${apiUrlName} must use ${hostRequirement} without credentials, port, query, or fragment.`,
    );
  }

  const publicKey = requiredValue(environment, publicKeyName);
  const privateKey = requiredValue(environment, privateKeyName);
  if (publicKeyPrefix && !publicKey.startsWith(publicKeyPrefix)) {
    throw new RuntimeConfigurationError(`${publicKeyName} has an invalid key prefix for ${mode}.`);
  }
  if (privateKeyPrefix && !privateKey.startsWith(privateKeyPrefix)) {
    throw new RuntimeConfigurationError(`${privateKeyName} has an invalid key prefix for ${mode}.`);
  }

  return {
    mode,
    eventEnvironment: mode === 'sandbox' ? 'test' : 'prod',
    apiBaseUrl: `${parsedApiUrl.origin}/v1`,
    publicKey,
    privateKey,
  };
}

export function getWompiPaymentSessionsEnabled(
  environment: RuntimeEnvironment = process.env,
): boolean {
  const value = environment.WOMPI_PAYMENT_SESSIONS_ENABLED;
  return typeof value === 'string' && value.trim().toLowerCase() === 'true';
}

export function getWompiPaymentSessionsAllowedUserId(
  mode: WompiMode,
  environment: RuntimeEnvironment = process.env,
): string | null {
  const value = mode === 'production'
    ? requiredValue(environment, 'WOMPI_PAYMENT_SESSIONS_ALLOWED_USER_ID')
    : optionalValue(environment, 'WOMPI_PAYMENT_SESSIONS_ALLOWED_USER_ID');
  if (value && !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value)) {
    throw new RuntimeConfigurationError('WOMPI_PAYMENT_SESSIONS_ALLOWED_USER_ID must be a UUID.');
  }
  return value;
}

export function getWompiEventsSecret(
  mode: WompiMode,
  environment: RuntimeEnvironment = process.env,
): string {
  const selectedName = mode === 'production'
    ? 'WOMPI_EVENTS_KEY_PRODUCTION'
    : environment.WOMPI_SANDBOX_EVENTS_SECRET !== undefined
      ? 'WOMPI_SANDBOX_EVENTS_SECRET'
      : 'WOMPI_EVENTS_SECRET';
  const secret = requiredValue(environment, selectedName);
  const expectedPrefix = mode === 'production' ? 'prod_events_' : 'test_events_';
  if (!secret.startsWith(expectedPrefix)) {
    throw new RuntimeConfigurationError(`${selectedName} has an invalid prefix for ${mode}.`);
  }
  return secret;
}

export function getWompiReturnUrl(
  config: WompiRuntimeConfig,
  environment: RuntimeEnvironment = process.env,
  orderId?: string,
): string | undefined {
  const production = config.mode === 'production';
  const configuredUrl = optionalValue(
    environment,
    production ? 'WOMPI_RETURN_URL_PRODUCTION' : 'WOMPI_SANDBOX_RETURN_URL',
  );
  const allowedOrigins = new Set(
    (environment[production ? 'WOMPI_RETURN_ORIGINS_PRODUCTION' : 'WOMPI_SANDBOX_RETURN_ORIGINS'] ?? '')
      .split(',')
      .map((origin) => origin.trim())
      .filter(Boolean),
  );
  if (!configuredUrl || allowedOrigins.size === 0) return undefined;

  try {
    const url = new URL(configuredUrl);
    if (url.protocol !== 'https:'
      || url.username
      || url.password
      || url.port
      || url.search
      || url.hash
      || url.pathname !== '/checkout/return') return undefined;

    const originAllowed = [...allowedOrigins].some((origin) => {
      try {
        const allowlistedUrl = new URL(origin);
        return allowlistedUrl.protocol === 'https:'
          && allowlistedUrl.origin === origin
          && url.origin === allowlistedUrl.origin;
      } catch {
        return false;
      }
    });

    if (!originAllowed) return undefined;
    if (orderId !== undefined) {
      if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(orderId)) {
        return undefined;
      }
      url.searchParams.set('order_id', orderId);
    }
    return url.toString();
  } catch {
    return undefined;
  }
}

export function validateWompiPaymentConfiguration(
  environment: RuntimeEnvironment = process.env,
): void {
  const config = getWompiRuntimeConfig(environment);
  getWompiEventsSecret(config.mode, environment);
  getWompiPaymentSessionsAllowedUserId(config.mode, environment);
  if (config.mode === 'production'
    && !getWompiReturnUrl(config, environment, '00000000-0000-4000-8000-000000000000')) {
    throw new RuntimeConfigurationError(
      'WOMPI_RETURN_URL_PRODUCTION and WOMPI_RETURN_ORIGINS_PRODUCTION must allow the payment return URL.',
    );
  }
}