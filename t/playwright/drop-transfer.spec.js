// ABOUTME: End-to-end browser tests for dropping and changing a booking.
// ABOUTME: Tests parent dashboard drop/change buttons and the admin approval queue and its decision.

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { execSync } = require('child_process');

// Run tests serially.
test.describe.configure({ mode: 'serial', timeout: 120000 });

// ---------------------------------------------------------------------------
// Helper: seed data
// ---------------------------------------------------------------------------
function seedDropData(testDB, ...args) {
  const output = execSync(
    ['carton exec perl t/playwright/setup_drop_test_data.pl', ...args].join(' '),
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
  test('parent dashboard shows the booked child with action options', async ({ registryPage, testDB }, testInfo) => {
    const data = seedDropData(testDB);
    await loginWithToken(registryPage, data.parent_token);

    await registryPage.goto('/parent/dashboard');
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText(data.child_name);
    await expect(registryPage.locator('body')).toContainText(data.session_name);
    await captureScreens(registryPage, 'parent-dashboard/booked-child-actions', testInfo);
  });

  // Pressed from the dashboard, which is the only way in that exists: the Drop
  // link carries the booking's entitlement_id, and the choosing step completes
  // on arrival, leaving the parent at the refund terms. The offer's policy is
  // "no refunds", so asking ends at the done page saying so.
  test('parent presses Drop and reaches the refund terms', { tag: ['@journey:entitlement-refund'] }, async ({ registryPage, testDB }, testInfo) => {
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
    await captureScreens(registryPage, 'entitlement-refund/refund-terms', testInfo);

    const ask = registryPage.locator('#workflow-content form button[type="submit"]').first();
    await expect(ask, 'the terms offer a way to ask').toBeVisible({ timeout: 10000 });
    await ask.click();
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body'), 'and the answer is the policy\'s')
      .toContainText(/all sales are final: it gives no refunds/i);
    await captureScreens(registryPage, 'entitlement-refund/done-no-refund', testInfo);
  });

  test('parent presses Transfer and enters the change workflow on the booking', { tag: ['@journey:entitlement-change'] }, async ({ registryPage, testDB }, testInfo) => {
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
    await captureScreens(registryPage, 'entitlement-change/choose-a-place', testInfo);
  });
});

// ===========================================================================
// Admin approval: one queue, one decision workflow
// ===========================================================================
test.describe('Admin approval', () => {
  test('admin can view the dashboard', async ({ registryPage, testDB }, testInfo) => {
    const data = seedDropData(testDB);
    await loginWithToken(registryPage, data.admin_token);

    await registryPage.goto('/admin/dashboard');
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

    // Admin dashboard should render
    const bodyText = await registryPage.locator('body').textContent();
    expect(bodyText).toMatch(/dashboard|admin|overview/i);
    await captureScreens(registryPage, 'admin-dashboard/overview', testInfo);
  });

  test('a refund waiting for approval is in the queue and opens its decision', { tag: ['@journey:entitlement-decision'] }, async ({ registryPage, testDB }, testInfo) => {
    const data = seedDropData(testDB, 'pending-request');
    await loginWithToken(registryPage, data.admin_token);

    await registryPage.goto('/admin/dashboard/pending_requests');
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

    const row = registryPage.locator(`tr[data-request-id="${data.request_id}"]`);
    await expect(row, 'the request is queued for a decision').toBeVisible({ timeout: 10000 });
    await expect(row).toContainText(data.child_name);
    await captureScreens(registryPage, 'admin-dashboard/pending-requests', testInfo);

    // Opening the link decides nothing; the decision workflow offers the choice.
    await row.getByRole('link', { name: /Approve or decline/ }).click();
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage).toHaveURL(/\/entitlement-decision/);
    await expect(registryPage.locator('#workflow-content'), 'the admin can approve it')
      .toContainText(/Approve/);
    await expect(registryPage.locator('#workflow-content'), 'or decline it')
      .toContainText(/Decline/);
    await captureScreens(registryPage, 'entitlement-decision/decide', testInfo);
  });
});

// ===========================================================================
// Transfer workflow pages
// ===========================================================================
test.describe('Transfer request', () => {
  test('change workflow page lists the parent\'s booking', async ({ registryPage, testDB }, testInfo) => {
    const data = seedDropData(testDB);
    await loginWithToken(registryPage, data.parent_token);

    await registryPage.goto('/entitlement-change');
    await registryPage.waitForLoadState('networkidle');

    // The chooser lists the parent's own bookings.
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText(data.session_name);
    await captureScreens(registryPage, 'entitlement-change/list-bookings', testInfo);
  });
});
