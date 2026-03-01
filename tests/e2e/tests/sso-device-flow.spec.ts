import { test, expect } from '@playwright/test';
import { ApiClient } from '../helpers/api-client';
import { AzureLoginPage } from '../helpers/azure-login';

// Load env vars
const AZURE_TENANT_ID = process.env.AZURE_TENANT_ID!;
const AZURE_CLIENT_ID = process.env.AZURE_CLIENT_ID!;
const AZURE_CLIENT_SECRET = process.env.AZURE_CLIENT_SECRET!;
const AZURE_TEST_USER_EMAIL = process.env.AZURE_TEST_USER_EMAIL!;
const AZURE_TEST_USER_PASSWORD = process.env.AZURE_TEST_USER_PASSWORD!;
const ADMIN_EMAIL = process.env.ADMIN_EMAIL || 'admin@example.com';
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD!;
const API_BASE_URL = process.env.API_BASE_URL || 'http://localhost:8080';

test.describe('SSO Device Code Flow', () => {
  let api: ApiClient;

  test.beforeAll(async () => {
    // Validate required env vars
    const required = [
      'AZURE_TENANT_ID', 'AZURE_CLIENT_ID', 'AZURE_CLIENT_SECRET',
      'AZURE_TEST_USER_EMAIL', 'AZURE_TEST_USER_PASSWORD', 'ADMIN_PASSWORD',
    ];
    for (const key of required) {
      if (!process.env[key]) {
        throw new Error(`Missing required env var: ${key}`);
      }
    }

    api = new ApiClient(API_BASE_URL);

    // Wait for server to be healthy
    await api.waitForHealthy();

    // Login as admin
    await api.adminLogin(ADMIN_EMAIL, ADMIN_PASSWORD);

    // Ensure SSO is configured
    await api.configureSso({
      provider_id: 'azure',
      client_id: AZURE_CLIENT_ID,
      client_secret: AZURE_CLIENT_SECRET,
      tenant_id: AZURE_TENANT_ID,
    });

    // Ensure user_auth is enabled
    await api.setFeatureFlag('user_auth_enabled', true);
  });

  test('SSO providers list includes Azure', async () => {
    const providers = await api.getUserSsoProviders();
    expect(providers).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ id: 'azure' }),
      ])
    );
  });

  test('full SSO device code flow', async ({ page }) => {
    // 1. Start device code flow via API
    const deviceFlow = await api.startUserDeviceFlow('azure');
    expect(deviceFlow.user_code).toBeTruthy();
    expect(deviceFlow.device_code).toBeTruthy();
    expect(deviceFlow.verification_uri).toMatch(/microsoft\.com\/(devicelogin|device)/);

    console.log(`User code: ${deviceFlow.user_code}`);
    console.log(`Verification URI: ${deviceFlow.verification_uri}`);

    // 2. Complete browser login
    const azureLogin = new AzureLoginPage(page);
    await azureLogin.completeDeviceLogin({
      verificationUri: deviceFlow.verification_uri,
      userCode: deviceFlow.user_code,
      email: AZURE_TEST_USER_EMAIL,
      password: AZURE_TEST_USER_PASSWORD,
    });

    // 3. Poll for completion
    let pollResult: { status: number; body: any } | null = null;
    const maxAttempts = Math.ceil(deviceFlow.expires_in / deviceFlow.interval);
    let attempts = 0;

    while (attempts < maxAttempts) {
      await new Promise(r => setTimeout(r, deviceFlow.interval * 1_000));
      pollResult = await api.pollUserDeviceFlow('azure', deviceFlow.device_code);
      attempts++;

      console.log(`Poll attempt ${attempts}: status=${pollResult.status}`);

      if (pollResult.status === 200) {
        break;
      }

      // If we get something other than authorization_pending, stop
      if (pollResult.body.error_code && pollResult.body.error_code !== 'authorization_pending') {
        break;
      }
    }

    // 4. Verify successful authentication
    expect(pollResult).not.toBeNull();
    expect(pollResult!.status).toBe(200);
    expect(pollResult!.body.access_token).toBeTruthy();
    expect(pollResult!.body.refresh_token).toBeTruthy();
    expect(pollResult!.body.user).toBeTruthy();
    expect(pollResult!.body.user.email).toBe(AZURE_TEST_USER_EMAIL);
    expect(pollResult!.body.user.sso_provider).toBe('azure');

    console.log(`SSO login successful for: ${pollResult!.body.user.email}`);
  });

  test('unknown SSO provider returns 400', async () => {
    try {
      await api.startUserDeviceFlow('unknown-provider');
      // Should not reach here
      expect(true).toBe(false);
    } catch (e: any) {
      expect(e.message).toContain('400');
    }
  });

  test('invalid device code returns error', async () => {
    const result = await api.pollUserDeviceFlow('azure', 'fake-device-code');
    expect(result.status).not.toBe(200);
  });
});
