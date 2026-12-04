// ABOUTME: End-to-end browser tests for drop and transfer request workflows.
// ABOUTME: Tests parent dashboard drop/transfer buttons and admin approval pages.

const { test, expect } = require('./fixtures/base');
const { execSync } = require('child_process');

// Run tests serially.
test.describe.configure({ mode: 'serial', timeout: 120000 });

// ---------------------------------------------------------------------------
// Helper: seed data
// ---------------------------------------------------------------------------
function seedDropData(testDB) {
  const output = execSync(
    'carton exec perl t/playwright/setup_drop_test_data.pl',
    {
      cwd: process.cwd(),
      env: { ...process.env, DB_URL: testDB.dbUrl },
      encoding: 'utf8',
    }
  ).trim();

  if (!output) {
    throw new Error('setup_drop_test_data.pl produced no output');
  }

  return JSON.parse(output);
}

// ---------------------------------------------------------------------------
// Helper: authenticate via magic link
// ---------------------------------------------------------------------------
async function loginWithToken(page, token) {
  await page.goto(`/auth/magic/${token}`);
  await page.waitForSelector('button[type="submit"]');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');
}

// ===========================================================================
// Parent dashboard has drop/transfer actions
// ===========================================================================
test.describe('Drop and transfer from parent dashboard', () => {
  test('parent dashboard shows the booked child with action options', async ({ registryPage, testDB }) => {
    const data = seedDropData(testDB);
    await loginWithToken(registryPage, data.parent_token);

    await registryPage.goto('/parent/dashboard');
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText(data.child_name);
    await expect(registryPage.locator('body')).toContainText(data.session_name);
  });

  // Pressed from the dashboard, which is the only way in that exists: the Drop
  // link carries the booking's entitlement_id, and the choosing step completes
  // on arrival, leaving the parent at the refund terms. The offer's policy is
  // "no refunds", so asking ends at the done page saying so.
  test('parent presses Drop and reaches the refund terms', async ({ registryPage, testDB }) => {
    const data = seedDropData(testDB);
    await loginWithToken(registryPage, data.parent_token);

    await registryPage.goto('/parent/dashboard');
    await registryPage.waitForLoadState('networkidle');

    const drop = registryPage.locator(
      `a[href="/entitlement-refund?entitlement_id=${data.entitlement_id}"]`
    );
    await expect(drop, 'the dashboard offers Drop for the booking').toBeVisible({ timeout: 10000 });
    await drop.click();
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body'), "the offer's refund terms are shown")
      .toContainText(/all sales are final/i);

    const ask = registryPage.locator('#workflow-content form button[type="submit"]').first();
    await expect(ask, 'the terms offer a way to ask').toBeVisible({ timeout: 10000 });
    await ask.click();
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body'), 'and the answer is the policy\'s')
      .toContainText(/all sales are final: it gives no refunds/i);
  });

  test('parent presses Transfer and enters the change workflow on the booking', async ({ registryPage, testDB }) => {
    const data = seedDropData(testDB);
    await loginWithToken(registryPage, data.parent_token);

    await registryPage.goto('/parent/dashboard');
    await registryPage.waitForLoadState('networkidle');

    const transfer = registryPage.locator(
      `a[href="/entitlement-change?entitlement_id=${data.entitlement_id}"]`
    );
    await expect(transfer, 'the dashboard offers Transfer for the booking').toBeVisible({ timeout: 10000 });
    await transfer.click();
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage, 'the change workflow was started for that booking')
      .toHaveURL(new RegExp(`/entitlement-change\\?entitlement_id=${data.entitlement_id}`));
    await expect(registryPage.locator('#workflow-content'), 'and it is at the choose-a-place step')
      .toContainText(/Move to|There is no other place with room for this booking/);
  });
});

// ===========================================================================
// Admin approval pages render
// ===========================================================================
test.describe('Admin drop approval', () => {
  test('admin can view pending drop requests on dashboard', async ({ registryPage, testDB }) => {
    const data = seedDropData(testDB);
    await loginWithToken(registryPage, data.admin_token);

    await registryPage.goto('/admin/dashboard');
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

    // Admin dashboard should render
    const bodyText = await registryPage.locator('body').textContent();
    expect(bodyText).toMatch(/dashboard|admin|overview/i);
  });

  test('pending drop requests endpoint responds', async ({ registryPage, testDB }) => {
    const data = seedDropData(testDB);
    await loginWithToken(registryPage, data.admin_token);

    await registryPage.goto('/admin/dashboard/pending_drop_requests');
    await registryPage.waitForLoadState('networkidle');

    // Should render without error (may show the pending request or empty list)
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
  });
});

// ===========================================================================
// Transfer workflow pages
// ===========================================================================
test.describe('Transfer request', () => {
  test('change workflow page lists the parent\'s booking', async ({ registryPage, testDB }) => {
    const data = seedDropData(testDB);
    await loginWithToken(registryPage, data.parent_token);

    await registryPage.goto('/entitlement-change');
    await registryPage.waitForLoadState('networkidle');

    // The chooser lists the parent's own bookings.
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText(data.session_name);
  });

  test('pending transfer requests endpoint responds', async ({ registryPage, testDB }) => {
    const data = seedDropData(testDB);
    await loginWithToken(registryPage, data.admin_token);

    await registryPage.goto('/admin/dashboard/pending_transfer_requests');
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
  });
});
