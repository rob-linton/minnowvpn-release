import { Page } from '@playwright/test';

/**
 * Page object for Microsoft's device login flow.
 * Handles the browser-side of the OAuth device code flow.
 *
 * After entering email + password, if MFA is required the test pauses
 * so the user can complete MFA manually in the headed browser.
 */
export class AzureLoginPage {
  constructor(private page: Page) {}

  /**
   * Complete the full device login flow:
   * 1. Navigate to verification URL
   * 2. Enter user code
   * 3. Enter email
   * 4. Enter password
   * 5. Pause for MFA if prompted (user completes manually)
   * 6. Handle post-login prompts (stay signed in, consent)
   *
   * After MFA or page close, the browser side is done — the test
   * continues with API polling to verify the token exchange completed.
   */
  async completeDeviceLogin(params: {
    verificationUri: string;
    userCode: string;
    email: string;
    password: string;
  }): Promise<void> {
    const { verificationUri, userCode, email, password } = params;

    // 1. Navigate to device login page
    await this.page.goto(verificationUri);
    await this.page.waitForLoadState('networkidle');

    // 2. Enter user code
    const codeInput = this.page.locator('input[name="otc"]');
    await codeInput.waitFor({ state: 'visible', timeout: 15_000 });
    await codeInput.fill(userCode);
    await this.page.locator('input[type="submit"][value="Next"], button[type="submit"]').first().click();
    await this.page.waitForLoadState('networkidle');

    // 3. Enter email
    const emailInput = this.page.locator('input[name="loginfmt"]');
    await emailInput.waitFor({ state: 'visible', timeout: 15_000 });
    await emailInput.fill(email);
    await this.page.locator('input[type="submit"][value="Next"], button[type="submit"]').first().click();
    await this.page.waitForLoadState('networkidle');

    // 4. Enter password
    const passwordInput = this.page.locator('input[name="passwd"]');
    await passwordInput.waitFor({ state: 'visible', timeout: 15_000 });
    await passwordInput.fill(password);
    await this.page.locator('input[type="submit"][value="Sign in"], button[type="submit"]').first().click();
    await this.page.waitForLoadState('networkidle');

    // 5. Check for MFA — if present, pause for manual completion
    await this.handleMfaIfPresent();

    // 6. Handle post-login prompts (page may have been closed by user/Microsoft)
    await this.handlePostLoginPrompts();
  }

  /**
   * Detect MFA prompts and pause for manual completion.
   */
  private async handleMfaIfPresent(): Promise<void> {
    // Give the page a moment to settle
    await this.page.waitForTimeout(2_000);

    let pageText: string;
    try {
      pageText = await this.page.textContent('body') || '';
    } catch {
      // Page closed — MFA was completed and Microsoft closed the tab
      return;
    }

    const mfaIndicators = [
      'More information required',
      'Approve sign-in request',
      'Enter code',
      'Verify your identity',
      'Set up your account',
      'Keep your account secure',
      'Microsoft Authenticator',
      'authenticator app',
      'additional security verification',
    ];

    const hasMfa = mfaIndicators.some(indicator =>
      pageText.toLowerCase().includes(indicator.toLowerCase())
    );

    if (hasMfa) {
      console.log('\n════════════════════════════════════════════════');
      console.log('  MFA REQUIRED — Complete MFA in the browser.');
      console.log('  Then press "Resume" in the Playwright Inspector.');
      console.log('════════════════════════════════════════════════\n');

      await this.page.pause();
    }
  }

  /**
   * Handle "Stay signed in?" and consent prompts.
   * Wrapped in try/catch because Microsoft may close/redirect the page.
   */
  private async handlePostLoginPrompts(): Promise<void> {
    // "Stay signed in?" prompt — click "No"
    try {
      const noButton = this.page.locator('input[type="button"][value="No"], #declineButton');
      await noButton.waitFor({ state: 'visible', timeout: 5_000 });
      await noButton.click();
      await this.page.waitForLoadState('networkidle');
    } catch {
      // Not shown or page already closed — fine
    }

    // Consent page — click "Accept"
    try {
      const acceptButton = this.page.locator('input[type="submit"][value="Accept"], #idSIButton9');
      await acceptButton.waitFor({ state: 'visible', timeout: 3_000 });
      await acceptButton.click();
      await this.page.waitForLoadState('networkidle');
    } catch {
      // Not shown or page already closed — fine
    }

    // Brief wait for any final redirects
    try {
      await this.page.waitForTimeout(2_000);
    } catch {
      // Page closed — that's OK
    }
  }
}
