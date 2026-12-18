// ABOUTME: Nancy's user journey: find a program, register her child, see the enrolment afterwards.
// ABOUTME: Every step asserts the screen offered the control before using it.
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { execSync } = require('child_process');
const { loginToken, loginWithToken, queryJson, daysFromNow } = require('./journey_helpers');

// Nancy starts from a world a tenant has already built. She does not walk
// Morgan's screens to get here -- that is Morgan's journey, and requiring it
// would make this file unreadable without his in scope.
function seedWorld(testDB) {
  // stderr is carried into the failure. A seed that dies silently costs a run
  // to diagnose, which is the same complaint as #322 in a different place.
  let out;
  try {
    out = execSync('carton exec perl t/playwright/setup_nancy_storefront_data.pl', {
      cwd: process.cwd(),
      env: { ...process.env, DB_URL: testDB.dbUrl },
      encoding: 'utf8',
      timeout: 120000,
      stdio: ['ignore', 'pipe', 'pipe'],
    }).trim();
  } catch (e) {
    throw new Error(`seed failed: ${e.stderr || e.stdout || e.message}`);
  }
  if (!out) throw new Error('setup_nancy_storefront_data.pl produced no output');
  return JSON.parse(out);
}

test.describe.configure({ mode: 'serial', timeout: 180000 });

test.describe('Nancy: finding a program and enrolling her child', () => {
  let data;

  test.beforeAll(async ({ testDB }) => { data = seedWorld(testDB); });

  // Discovery. A program nobody can find is not for sale, so this asserts the
  // screen renders what Nancy needs to decide -- the program, a session with
  // dates and the price she can get -- and then that it offers her a way in.
  test('the storefront shows a program Nancy can register for', { tag: ['@journey:tenant-storefront'] }, async ({ registryPage }, testInfo) => {
    // The default host: the platform's own storefront.
    await registryPage.goto('/tenant-storefront');
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    // This run's program, not any program sharing the name: the name carries
    // the process id so seeds from other specs can be told apart.
    const card = registryPage.locator('article').filter({ hasText: data.program_name });
    await expect(card, 'the program has a card of its own').toBeVisible({ timeout: 10000 });

    const session = card.locator('li').filter({ hasText: data.open_session.name });
    await expect(session, 'the session is dated').toContainText(daysFromNow(14));
    await expect(session, 'the card says what it costs').toContainText(`From $${data.open_session.price}`);
    await expect(session, 'and whether there is still room').toContainText(/\b\d+ spots? left\b/i);
    await expect(session.locator('a.landing-cta-button'), 'and offers the way in into session-checkout')
      .toHaveAttribute('href', '/session-checkout');
    await captureScreens(registryPage, 'tenant-storefront/program-list', testInfo);
  });

  // Every purchase crosses the same screens. Entering from the storefront,
  // signed in, she is taken past the account step to choosing children, and her
  // existing child has to be offered by name.
  async function walkToCart(page, testInfo) {
    await page.goto('/tenant-storefront');
    await page.waitForLoadState('networkidle');
    await page.locator('article')
      .filter({ hasText: data.program_name })
      .locator('li').filter({ hasText: data.open_session.name })
      .locator('a.landing-cta-button')
      .click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');
    await expect(page).toHaveURL(/\/session-checkout\/?$/);

    // Account step: signed in, she continues rather than making a second account.
    const continueForm = page.locator('form:has(input[name="action"][value="continue_logged_in"])');
    await expect(continueForm).toBeVisible({ timeout: 5000 });
    if (testInfo) await captureScreens(page, 'session-checkout/account-logged-in', testInfo);
    await continueForm.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');

    // Children: her existing child is offered by name.
    await expect(page).toHaveURL(/\/children/, { timeout: 10000 });
    await expect(page.locator('body')).toContainText(data.returning_parent.child_name);
    const chooseForm = page.locator('form:has(input[name="action"][value="continue"])');
    if (testInfo) await captureScreens(page, 'session-checkout/children', testInfo);
    await chooseForm.locator('input[type="checkbox"]').first().check();
    await chooseForm.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');
    await expect(page).toHaveURL(/\/cart/, { timeout: 10000 });
    if (testInfo) await captureScreens(page, 'session-checkout/cart', testInfo);
  }

  test('Nancy registers her child through session-checkout to payment', { tag: ['@journey:session-checkout'] }, async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, data.returning_parent.token);
    await walkToCart(registryPage, testInfo);

    // Cart: the session she chose, offered at its price; add it, agree, go on.
    const line = registryPage.locator(
      `form:has(input[name="action"][value="add_line"]):has(input[name="resource_id"][value="${data.open_session.id}"])`
    );
    await expect(line, 'the session is offered as a control').toBeVisible({ timeout: 10000 });
    await expect(line).toContainText(`$${data.open_session.price}`);
    await line.locator('button[type="submit"]').click();
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText('In your cart');
    await captureScreens(registryPage, 'session-checkout/cart-with-line', testInfo);

    await registryPage.check('input[name="agree_to_terms"]');
    await registryPage.locator('form:has(input[name="action"][value="checkout"]) button[type="submit"]').click();
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

    // Hold: a seat is held for her child while she pays.
    await expect(registryPage).toHaveURL(/\/hold/, { timeout: 10000 });
    await expect(registryPage.locator('body')).toContainText(data.returning_parent.child_name);
    await captureScreens(registryPage, 'session-checkout/hold', testInfo);
    await registryPage.getByRole('button', { name: /Hold the seats/ }).click();
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage).toHaveURL(/\/payment/, { timeout: 10000 });
    await captureScreens(registryPage, 'session-checkout/payment', testInfo);

    // Asserted off the row: taking the card is Stripe's page, which this
    // journey does not drive. A held seat is the session's, for her child.
    const holds = queryJson(testDB, 'registry',
      'SELECT id FROM holds WHERE resource_id = ?', data.open_session.id);
    expect(holds.length, 'a seat of the session is held while Nancy pays').toBe(1);
  });

  // The week Nancy wanted is full. She should be able to wait for it rather
  // than be told to pick a different one.
  test('Nancy joins the waitlist for a session that is full', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(
      registryPage,
      loginToken(testDB, 'registry', data.returning_parent.user_id)
    );
    await walkToCart(registryPage);

    // The full session is still shown, and honest about what it offers.
    const full = registryPage.locator(
      `form:has(input[name="action"][value="join_waitlist"]):has(input[name="resource_id"][value="${data.full_session.id}"])`
    );
    await expect(full, 'the full session offers the waitlist').toBeVisible({ timeout: 10000 });
    await full.locator('button[type="submit"]').click();
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText(/in line for this session/i);
    await captureScreens(registryPage, 'session-checkout/waitlist-joined', testInfo);

    // Asserted off the row, not the page.
    const rows = queryJson(testDB, 'registry',
      'SELECT state FROM waitlist_entries WHERE resource_id = ? AND family_member_id = ?',
      data.full_session.id, data.returning_parent.child_id);
    expect(rows.length, 'a waitlist entry exists for her child').toBe(1);
    expect(rows[0].state).toBe('waiting');
  });

  // The job is not done when the form is submitted. It is done when Nancy can
  // see what she bought. The dashboard reads bookings (entitlements), which the
  // registration screens above do not yet write, so her child is booked into a
  // session out of band and the dashboard is checked for it.
  test('her dashboard shows the child she enrolled', async ({ registryPage, testDB }, testInfo) => {
    const booked = JSON.parse(execSync(
      `carton exec perl t/playwright/setup_dashboard_booking.pl ${data.returning_parent.user_id} ${data.returning_parent.child_id}`,
      { cwd: process.cwd(), env: { ...process.env, DB_URL: testDB.dbUrl }, encoding: 'utf8' }
    ).trim());

    // A fresh token: each test gets its own browser context, and a magic link
    // is single-use. Minting one here also keeps this test independent of the
    // one before it.
    await loginWithToken(
      registryPage,
      loginToken(testDB, 'registry', data.returning_parent.user_id)
    );

    await registryPage.goto('/parent/dashboard');
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText(data.returning_parent.child_name);
    await expect(registryPage.locator('body')).toContainText(booked.session_name);
    await captureScreens(registryPage, 'parent-dashboard/after-enrolment', testInfo);
  });
});
