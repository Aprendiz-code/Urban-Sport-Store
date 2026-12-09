import { defineConfig } from '@playwright/test';

const localBaseUrl = 'http://127.0.0.1:5173';
const syntheticSupabaseUrl = 'https://checkout-test.supabase.test';
const syntheticSupabaseAnonKey = 'phase1-synthetic-anon-key';

process.env.E2E_BASE_URL = localBaseUrl;

export default defineConfig({
  testDir: './tests',
  timeout: 30 * 1000,
  fullyParallel: false,
  reporter: [['list'], ['html', { outputFolder: '../test-results/playwright-report', open: 'never' }]],
  outputDir: '../test-results/playwright-artifacts',
  use: {
    headless: true,
    baseURL: localBaseUrl,
    viewport: { width: 390, height: 844 },
    screenshot: 'only-on-failure',
    trace: 'retain-on-failure',
  },
  webServer: {
    command: 'pnpm dev --host 127.0.0.1 --port 5173 --strictPort',
    url: localBaseUrl,
    reuseExistingServer: !process.env.CI,
    env: {
      VITE_API_URL: `${localBaseUrl}/api`,
      VITE_SUPABASE_URL: syntheticSupabaseUrl,
      VITE_SUPABASE_ANON_KEY: syntheticSupabaseAnonKey,
    },
  },
});
