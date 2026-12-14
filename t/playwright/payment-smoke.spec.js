// ABOUTME: Playwright smoke test for the Stripe payment happy path in a tenant's session-checkout workflow.
// ABOUTME: Self-skips without STRIPE_SECRET_KEY; live run requires pk_test_ STRIPE_PUBLISHABLE_KEY.

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { execSync, spawnSync } = require('child_process');

// ---------------------------------------------------------------------------
// Helper: run the Perl setup script and return parsed JSON.
// Mirrors the pattern in camp-registration.spec.js (execSync + JSON.parse).
// ---------------------------------------------------------------------------
function seedPaymentData(testDB) {
  const output = execSync(
    'carton exec perl t/playwright/setup_payment_test_data.pl',
    {
      cwd: process.cwd(),
      // The Connect account this creates has to outlive the seed process --
      // the browser drives a payment against the tenant it belongs to. Without
      // this the helper's END block deletes it on exit and Stripe answers the
      // payment intent with "the account has been deleted".
      env: {
        ...process.env,
        DB_URL: testDB.dbUrl,
        REGISTRY_STRIPE_KEEP_ACCOUNTS: '1',
      },
      encoding: 'utf8',
      timeout: 240000,   // ready_account() polls Stripe for up to 180 s
    }
  ).trim();

  if (!output) {
    throw new Error('setup_payment_test_data.pl produced no output');
  }

  return JSON.parse(output);
}

// ---------------------------------------------------------------------------
// Helper: authenticate via magic link (mirrors camp-registration.spec.js).
// Navigates to /auth/magic/<token>, waits for the confirm button, clicks it,
// and waits for the redirect to complete.
// ---------------------------------------------------------------------------
async function loginWithMagicLink(page, token) {
  await page.goto(`/auth/magic/${token}`);
  await page.waitForSelector('button[type="submit"]');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');
}

// ---------------------------------------------------------------------------
// Payment happy-path smoke test
// ---------------------------------------------------------------------------
// The account the seed disowned, deleted once the run is done with it.
let seededConnectAccount = null;

test.describe('Payment happy path', () => {
  test.afterAll(async () => {
    if (!seededConnectAccount || !process.env.STRIPE_SECRET_KEY) return;

    const res = await fetch(
      `https://api.stripe.com/v1/accounts/${seededConnectAccount}`,
      { method: 'DELETE',
        headers: { Authorization: `Bearer ${process.env.STRIPE_SECRET_KEY}` } }
    );
    console.log(`# Connect account ${seededConnectAccount} delete: ${res.status}`);
  });

  // Run serially -- the single test is inherently sequential.
  // Seeding may wait up to 240 s for Stripe to enable charges, and the
  // browser leg's own waits add about 150 s more.
  test.describe.configure({ mode: 'serial', timeout: 420000 });

  test('card payment charges Stripe and books the child in the tenant schema',
    async ({ registryPage, testDB }, testInfo) => {
      // Self-skip unless BOTH keys are test keys -- the same predicate
      // global-setup.js uses to decide what the server may see.
      //
      // This used to skip only on an ABSENT key, which is not what the line
      // above it claimed. A developer shell exporting sk_live_ therefore did
      // not skip: it ran on into the seed, which refused ("live keys are
      // forbidden in tests") and failed the suite for a reason that had
      // nothing to do with the change under test. Half a pair is also wrong --
      // global-setup strips it, so the server would have no key while the
      // browser mounts Stripe.js against nothing.
      const testMode =
        /^sk_test_/.test(process.env.STRIPE_SECRET_KEY || '') &&
        /^pk_test_/.test(process.env.STRIPE_PUBLISHABLE_KEY || '');
      test.skip(
        !testMode,
        'requires STRIPE_SECRET_KEY=sk_test_... and STRIPE_PUBLISHABLE_KEY=pk_test_...'
      );

      // -----------------------------------------------------------------------
      // 1. Provision test data (Connect-ready tenant, $150 session, parent/child,
      //    session-checkout run with the child's seat held, so next_step()
      //    returns payment).
      // -----------------------------------------------------------------------
      // What the browser saw, for the step-6 failure message: the card form
      // has failed to mount in CI with no other sign, and a Content-Security-
      // Policy refusal or a Stripe.js error shows only in the browser.
      // Redacted: Stripe's request URLs carry the PaymentIntent client_secret.
      const redact = (s) => String(s)
        .replace(/(client_secret|payment_intent_client_secret)=[^&\s"']+/g, '$1=[redacted]')
        .replace(/\b(pi_[A-Za-z0-9]+)_secret_[A-Za-z0-9]+/g, '$1_secret_[redacted]')
        .replace(/\b(pk|sk|rk)_(test|live)_[A-Za-z0-9]+/g, '$1_$2_[redacted]');
      const browserLog = [];
      registryPage.on('console', (m) => {
        if (['error', 'warning'].includes(m.type())) browserLog.push(`console.${m.type()}: ${redact(m.text())}`);
      });
      registryPage.on('pageerror', (e) => browserLog.push(`pageerror: ${redact(e.message)}`));
      registryPage.on('requestfailed', (r) =>
        browserLog.push(`requestfailed: ${redact(r.url())} (${r.failure() && r.failure().errorText})`));

      const data = seedPaymentData(testDB);
      const { tenant_slug, run_id, child_id, parent } = data;
      seededConnectAccount = data.connect_account;

      // -----------------------------------------------------------------------
      // 2. Log in via magic link (auth endpoint uses registry schema; token lives
      //    there).  Sets the session cookie so subsequent requests are authed.
      // -----------------------------------------------------------------------
      await loginWithMagicLink(registryPage, parent.token);

      // -----------------------------------------------------------------------
      // 3. Set the as-tenant cookie so subsequent requests route to the tenant
      //    schema.  The cookie is only honoured for authenticated sessions, so
      //    this must come after step 2.
      // -----------------------------------------------------------------------
      await registryPage.context().addCookies([{
        name:   'as-tenant',
        value:  tenant_slug,
        domain: '127.0.0.1',
        path:   '/',
      }]);

      // -----------------------------------------------------------------------
      // 4. Navigate directly to the pre-seeded run's payment step.
      //    The run already holds the child's seat and owes the cart's charge,
      //    so next_step() returns payment.
      // -----------------------------------------------------------------------
      await registryPage.goto(`/session-checkout/${run_id}/payment`);
      await registryPage.waitForLoadState('networkidle');
      await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

      // Page should show the cart's one charge, $150.
      await expect(registryPage.locator('body')).toContainText(/150/);
      await captureScreens(registryPage, 'session-checkout/payment-summary', testInfo);

      // -----------------------------------------------------------------------
      // 5. Submit the pay form to trigger Stripe intent creation.
      //    The server responds inline (stay path) with the Stripe Payment Element.
      // -----------------------------------------------------------------------
      const payBtn = registryPage.locator('#workflow-content form button[type="submit"]').first();
      await expect(payBtn).toBeVisible({ timeout: 10000 });
      await payBtn.click();
      await registryPage.waitForLoadState('networkidle', { timeout: 20000 });

      await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

      // -----------------------------------------------------------------------
      // 6. Wait for the Stripe Payment Element iframe to mount inside #payment-element.
      //    Stripe.js loads asynchronously; allow up to 30 s.
      // -----------------------------------------------------------------------
      try {
        await registryPage.waitForSelector('#payment-element iframe', { timeout: 30000 });
      } catch (err) {
        const page = await registryPage.evaluate(() => ({
          stripeLoaded: typeof window.Stripe,
          paymentElement: (document.querySelector('#payment-element') || {}).outerHTML || '(no #payment-element)',
          url: location.pathname,
          // The step answers a refusal or a failed intent with an error and
          // no card form; the page's own words say which.
          text: (document.querySelector('main') || document.body).innerText.replace(/\s+/g, ' ').trim(),
        }));
        const csp = await registryPage.evaluate(async () =>
          (await fetch(location.href, { method: 'HEAD' })).headers.get('content-security-policy'));
        console.log([
          'Payment Element did not mount. What the browser saw:',
          `  typeof window.Stripe: ${page.stripeLoaded}`,
          `  #payment-element: ${redact(page.paymentElement).slice(0, 500)}`,
          `  Content-Security-Policy: ${csp}`,
          `  page: ${page.url}`,
          `  page text: ${redact(page.text).slice(0, 1200)}`,
          ...(browserLog.length ? browserLog.map((l) => `  ${l}`) : ['  (no console errors, page errors or failed requests)']),
        ].join('\n'));
        throw err;
      }

      // The intent is a direct charge on the tenant's account, so Stripe.js
      // must be initialised on that account or it cannot confirm the intent.
      // Read from the form's data attribute, not matched against the page's
      // script text, so a reformat of the template's JavaScript cannot break it.
      await expect(registryPage.locator('#payment-form'),
        'the payment form names the seeded connected account'
      ).toHaveAttribute('data-stripe-account', seededConnectAccount);
      await captureScreens(registryPage, 'session-checkout/payment-element-mounted', testInfo);

      // -----------------------------------------------------------------------
      // 7. Fill the Stripe test card (4242... instant approval, no 3DS) inside
      //    the Stripe-hosted iframe.  Selectors target the input names the
      //    Payment Element gives its card fields.
      // -----------------------------------------------------------------------
      // Target the fields by name. The placeholders are display copy: the
      // postal code's is "12345", not "ZIP", so the old selector matched
      // nothing, the field was left empty, and Stripe refused the confirm with
      // "Your ZIP code is invalid." Names are part of the Element's API.
      const stripeFrame = registryPage.frameLocator('#payment-element iframe').first();

      await stripeFrame.locator('input[name="number"]')
        .fill('4242424242424242', { timeout: 15000 });
      await stripeFrame.locator('input[name="expiry"]').fill('12 / 34');
      await stripeFrame.locator('input[name="cvc"]').fill('123');

      // The postal code renders once the card number is recognised, so it needs
      // a wait rather than a visibility probe. Required, not optional: treating
      // it as optional is what let an unfilled field reach Stripe unnoticed.
      // The Element guesses the country from the browser's location, so a
      // runner it places in Canada asked for a Canadian postal code and
      // reformatted '10001' as '100 01'. Choose the country the ZIP belongs to.
      const postalCode = stripeFrame.locator('input[name="postalCode"]');
      await expect(postalCode).toBeVisible({ timeout: 15000 });
      await stripeFrame.locator('select[name="country"]').selectOption('US');
      await postalCode.fill('10001');
      await expect(postalCode).toHaveValue('10001');

      // -----------------------------------------------------------------------
      // 8. Submit the Stripe form.  stripe.confirmPayment() processes the card and
      //    redirects the browser to the return_url, onto which Stripe appends
      //    payment_intent.  The GET handler hands that intent to the payment step,
      //    which triggers handle_payment_callback and advances the run to
      //    'complete'.
      // -----------------------------------------------------------------------
      await registryPage.locator('#payment-form button[type="submit"]').click();

      // The confirm ends on the booked page. Wait for it by its own heading:
      // networkidle cannot tell a booking from a refused card, which never
      // navigates.
      // Matched on the booked page's title heading (the layout h1), not on body text. The
      // workflow progress indicator renders every step's name into its shadow
      // DOM, and Playwright's text engine pierces shadow DOM -- so a bare
      // "Booked" matches the PAYMENT page too.
      await expect(
        registryPage.locator('h1:has-text("You are booked")')
      ).toBeVisible({ timeout: 45000 });
      await captureScreens(registryPage, 'session-checkout/booked', testInfo);

      // -----------------------------------------------------------------------
      // 9. Assert the workflow reached the booked page.
      // -----------------------------------------------------------------------
      await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

      // -----------------------------------------------------------------------
      // 10. Assert via psql that an active booking (entitlement) exists in the
      //     TENANT schema for the child (mirrors the DB assertion pattern in
      //     tenant-signup.spec.js).
      // -----------------------------------------------------------------------
      const dbUrl = testDB.dbUrl;

      const bookingCheck = spawnSync('psql', [
        dbUrl, '-t', '-A',
        '-c',
        `SELECT COUNT(*) FROM "${tenant_slug}".entitlements`
        + ` WHERE holder_family_member_id = '${child_id}'`
        + `   AND state = 'active'`,
      ], { cwd: process.cwd(), encoding: 'utf8' });

      const bookingCount = parseInt(bookingCheck.stdout.trim(), 10);
      expect(
        bookingCount,
        'active booking exists in tenant schema after payment'
      ).toBeGreaterThan(0);
    }
  );
});
