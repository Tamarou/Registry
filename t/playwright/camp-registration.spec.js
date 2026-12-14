// ABOUTME: End-to-end browser tests for camp registration through the session-checkout workflow.
// ABOUTME: Covers the account step, the returning parent's children and cart, and coming back to a run.

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { execSync } = require('child_process');

// Run tests serially to share a single test database instance.
// Increase timeout for DB setup + server startup.
test.describe.configure({ mode: 'serial', timeout: 120000 });

// ---------------------------------------------------------------------------
// Helper: seed registration test data via the Perl setup script.
// Returns parsed JSON with tenant, session, user IDs and magic link tokens.
// ---------------------------------------------------------------------------
function seedRegistrationData(testDB) {
  const output = execSync(
    'carton exec perl t/playwright/setup_registration_test_data.pl',
    {
      cwd: process.cwd(),
      env: { ...process.env, DB_URL: testDB.dbUrl },
      encoding: 'utf8',
    }
  ).trim();

  if (!output) {
    throw new Error('setup_registration_test_data.pl produced no output');
  }

  return JSON.parse(output);
}

// ---------------------------------------------------------------------------
// Helper: authenticate a user via magic link token
// ---------------------------------------------------------------------------
async function loginWithToken(page, token) {
  await page.goto(`/auth/magic/${token}`);
  await page.waitForSelector('button[type="submit"]');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');
}

// ===========================================================================
// 1. Account step
// ===========================================================================
test.describe('Account step', () => {
  test('shows login and create account options', async ({ registryPage, testDB }, testInfo) => {
    seedRegistrationData(testDB);

    // The workflow opens on its account step.
    await registryPage.goto('/session-checkout');
    await registryPage.waitForLoadState('networkidle');

    // Page renders without error
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

    // Shows account setup heading
    await expect(registryPage.locator('h1, h2').first()).toContainText(/account/i);

    await captureScreens(registryPage, 'session-checkout/account', testInfo);

    // Has login form
    const loginForm = registryPage.locator('form:has(input[value="login"])');
    await expect(loginForm).toBeVisible();

    // Has create account form
    const createForm = registryPage.locator('form:has(input[value="create_account"])');
    await expect(createForm).toBeVisible();
  });
});

// ===========================================================================
// 2. Returning parent - logged in flow
// ===========================================================================
test.describe('Returning parent registration', () => {
  test('logged-in parent continues to choose her existing child, then sees the sessions', async ({ registryPage, testDB }, testInfo) => {
    const testData = seedRegistrationData(testDB);

    // Authenticate as returning parent via magic link
    await loginWithToken(registryPage, testData.returning_parent.token);

    await registryPage.goto('/session-checkout');
    await registryPage.waitForLoadState('networkidle');

    // At the account step, the logged-in parent sees the continue option
    const continueForm = registryPage.locator('form:has(input[value="continue_logged_in"])');
    await expect(continueForm).toBeVisible({ timeout: 5000 });
    await continueForm.locator('button[type="submit"]').click();
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

    // Children: existing child Emma is offered, with a checkbox for selection
    await expect(registryPage).toHaveURL(/\/children/, { timeout: 10000 });
    await expect(registryPage.locator('body')).toContainText('Emma Johnson');
    await captureScreens(registryPage, 'session-checkout/children', testInfo);
    const chooseForm = registryPage.locator('form:has(input[name="action"][value="continue"])');
    const childCheckbox = chooseForm.locator('input[type="checkbox"]').first();
    await expect(childCheckbox).toBeVisible();
    await childCheckbox.check();
    await chooseForm.locator('button[type="submit"]').click();
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

    // Cart: the open sessions are offered as controls, the full one offers its waitlist
    await expect(registryPage).toHaveURL(/\/cart/, { timeout: 10000 });
    for (const key of ['week1', 'week2']) {
      await expect(
        registryPage.locator(
          `form:has(input[name="action"][value="add_line"]):has(input[name="resource_id"][value="${testData.sessions[key].id}"])`
        ),
        `${key} is offered`
      ).toBeVisible();
    }
    await expect(
      registryPage.locator(
        `form:has(input[name="action"][value="join_waitlist"]):has(input[name="resource_id"][value="${testData.sessions.week3_full.id}"])`
      ),
      'the full session offers the waitlist'
    ).toBeVisible();
    await captureScreens(registryPage, 'session-checkout/cart-sessions-and-waitlist', testInfo);
  });
});

// ===========================================================================
// 3. Workflow resume
// ===========================================================================
test.describe('Workflow resume', () => {
  test('navigating back to a run step loads without error', async ({ registryPage, testDB }) => {
    const testData = seedRegistrationData(testDB);
    await loginWithToken(registryPage, testData.returning_parent.token);

    // Start a run and go on to its children step
    await registryPage.goto('/session-checkout');
    await registryPage.locator('form:has(input[value="continue_logged_in"]) button[type="submit"]').click();
    await registryPage.waitForLoadState('networkidle');

    // Capture the children URL (contains run ID)
    const childrenUrl = registryPage.url();
    expect(childrenUrl).toContain('children');

    // Navigate away
    await registryPage.goto('/');
    await registryPage.waitForLoadState('networkidle');

    // Navigate back to the workflow URL
    await registryPage.goto(childrenUrl);
    await registryPage.waitForLoadState('networkidle');

    // Page should render without error, still on the children step
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText('Emma Johnson');
  });
});
