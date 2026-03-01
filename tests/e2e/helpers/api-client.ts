import { APIRequestContext, request } from '@playwright/test';

export class ApiClient {
  private baseUrl: string;
  private adminToken: string | null = null;

  constructor(baseUrl?: string) {
    this.baseUrl = baseUrl || process.env.API_BASE_URL || 'http://localhost:8080';
  }

  private get apiUrl(): string {
    return `${this.baseUrl}/api/v1`;
  }

  async waitForHealthy(timeoutMs = 30_000): Promise<void> {
    const start = Date.now();
    while (Date.now() - start < timeoutMs) {
      try {
        const ctx = await request.newContext();
        const res = await ctx.get(`${this.apiUrl}/health`);
        if (res.ok()) {
          await ctx.dispose();
          return;
        }
        await ctx.dispose();
      } catch {
        // Server not ready yet
      }
      await new Promise(r => setTimeout(r, 1_000));
    }
    throw new Error(`Server not healthy after ${timeoutMs}ms`);
  }

  async checkSetupStatus(): Promise<boolean> {
    const ctx = await request.newContext();
    const res = await ctx.get(`${this.apiUrl}/auth/setup/status`);
    const data = await res.json();
    await ctx.dispose();
    return data.needs_setup as boolean;
  }

  async createAdminAccount(email: string, password: string): Promise<void> {
    const ctx = await request.newContext();
    const res = await ctx.post(`${this.apiUrl}/auth/setup`, {
      data: { email, password },
    });
    if (!res.ok()) {
      const body = await res.text();
      throw new Error(`Setup failed (${res.status()}): ${body}`);
    }
    await ctx.dispose();
  }

  async adminLogin(email: string, password: string): Promise<string> {
    const ctx = await request.newContext();
    const res = await ctx.post(`${this.apiUrl}/auth/login`, {
      data: { email, password },
    });
    if (!res.ok()) {
      const body = await res.text();
      throw new Error(`Admin login failed (${res.status()}): ${body}`);
    }
    const data = await res.json();
    this.adminToken = data.access_token;
    await ctx.dispose();
    return this.adminToken!;
  }

  async configureSso(config: {
    provider_id: string;
    client_id: string;
    client_secret: string;
    tenant_id: string;
    scopes?: string[];
    enabled?: boolean;
  }): Promise<void> {
    const ctx = await request.newContext();
    const res = await ctx.post(`${this.apiUrl}/admin/sso/configs`, {
      headers: { Authorization: `Bearer ${this.adminToken}` },
      data: {
        scopes: ['openid', 'profile', 'email'],
        enabled: true,
        ...config,
      },
    });
    if (!res.ok()) {
      const body = await res.text();
      throw new Error(`SSO config failed (${res.status()}): ${body}`);
    }
    await ctx.dispose();
  }

  async setFeatureFlag(flag: string, value: boolean): Promise<void> {
    const ctx = await request.newContext();
    const res = await ctx.put(`${this.apiUrl}/admin/features/${flag}`, {
      headers: { Authorization: `Bearer ${this.adminToken}` },
      data: { enabled: value },
    });
    if (!res.ok()) {
      const body = await res.text();
      throw new Error(`Feature flag update failed (${res.status()}): ${body}`);
    }
    await ctx.dispose();
  }

  async getUserSsoProviders(): Promise<Array<{ id: string; name: string }>> {
    const ctx = await request.newContext();
    const res = await ctx.get(`${this.apiUrl}/user/auth/sso/providers`);
    const data = await res.json();
    await ctx.dispose();
    return data.providers;
  }

  async startUserDeviceFlow(
    providerId: string,
    deviceInfo?: { hardware_id: string; platform: string; hostname: string; public_key: string }
  ): Promise<{
    device_code: string;
    user_code: string;
    verification_uri: string;
    verification_uri_complete: string | null;
    expires_in: number;
    interval: number;
  }> {
    const ctx = await request.newContext();
    const res = await ctx.post(`${this.apiUrl}/user/auth/sso/${providerId}/device`, {
      data: deviceInfo || {
        hardware_id: `e2e-test-${Date.now()}`,
        platform: 'macos',
        hostname: 'e2e-test-machine',
        public_key: 'dGVzdHB1YmxpY2tleQ==',
      },
    });
    if (!res.ok()) {
      const body = await res.text();
      throw new Error(`Device flow start failed (${res.status()}): ${body}`);
    }
    const data = await res.json();
    await ctx.dispose();
    return data;
  }

  async pollUserDeviceFlow(
    providerId: string,
    deviceCode: string
  ): Promise<{
    status: number;
    body: any;
  }> {
    const ctx = await request.newContext();
    const res = await ctx.post(`${this.apiUrl}/user/auth/sso/${providerId}/device/poll`, {
      data: { device_code: deviceCode },
    });
    const body = await res.json();
    await ctx.dispose();
    return { status: res.status(), body };
  }
}
