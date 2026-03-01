import { defineConfig } from '@playwright/test';
import * as dotenv from 'dotenv';
import * as path from 'path';

dotenv.config({ path: path.resolve(__dirname, '.env') });

export default defineConfig({
  testDir: './tests',
  timeout: 300_000, // 5 min — allows time for manual MFA
  expect: { timeout: 30_000 },
  fullyParallel: false,
  workers: 1,
  retries: 0,
  reporter: 'html',
  use: {
    browserName: 'chromium',
    headless: false,
    slowMo: 500,
    screenshot: 'only-on-failure',
    trace: 'on-first-retry',
  },
});
