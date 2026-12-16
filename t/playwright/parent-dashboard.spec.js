// ABOUTME: End-to-end browser tests for the family home's panels: bookings, waitlist places, Drop and Transfer, unread messages.
// ABOUTME: Seeds PriceOps bookings (not the old enrollments) and checks another family's child never shows.

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { execFileSync } = require('child_process');

// Run tests serially to share a single test database instance.
test.describe.configure({ mode: 'serial', timeout: 120000 });

// Seeds a parent with a booked child and a child in a line, and a stranger with a booking.
function seedDashboardData(testDB) {
  const out = execFileSync('carton', ['exec', 'perl', 't/playwright/setup_parent_dashboard_data.pl'], {
    cwd: process.cwd(),
    env: { ...process.env, DB_URL: testDB.dbUrl },
    encoding: 'utf8',
  }).trim();
  if (!out) throw new Error('setup_parent_dashboard_data.pl produced no output');
  return JSON.parse(out);
}

async function loginWithToken(page, token) {
  await page.goto(`/auth/magic/${token}`);
  await page.waitForSelector('button[type="submit"]');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');
}

// /parent/dashboard redirects to the parent's home: on the platform host, where these
// families are, that is tenant-storefront at its own slug, with the panels loaded over HTMX.
test.describe('Parent dashboard', () => {
  test('shows each child with its booking and its place in line', async ({ registryPage, testDB }, testInfo) => {
    const data = seedDashboardData(testDB);
    await loginWithToken(registryPage, data.token);
    await registryPage.goto('/parent/dashboard');
    await registryPage.waitForLoadState('networkidle');

    const body = registryPage.locator('body');
    await expect(body).not.toContainText('Internal Server Error');
    // The listing below the panels shows every session on sale, the stranger's
    // included; what this family holds is the bookings panel's.
    const bookings = registryPage.locator('[data-home-panel="bookings"]');
    await expect(bookings).toContainText(data.booked.child);
    await expect(bookings).toContainText(data.booked.session);
    await expect(bookings).toContainText(data.waiting.child);
    await expect(bookings).toContainText(data.waiting.session);
    await expect(bookings).toContainText('number 1 in line');
    await expect(body).not.toContainText(data.stranger.child);
    await expect(bookings).not.toContainText(data.stranger.session);
    await captureScreens(registryPage, 'parent-dashboard/children-bookings-waitlist', testInfo);
  });

  test('Drop and Transfer start the entitlement workflows on the booking', async ({ registryPage, testDB }, testInfo) => {
    const data = seedDashboardData(testDB);
    await loginWithToken(registryPage, data.token);
    await registryPage.goto('/parent/dashboard');
    await registryPage.waitForLoadState('networkidle');

    const booking = registryPage.locator('article[data-booking]', { hasText: data.booked.session });
    await expect(booking.locator('a:text-is("Transfer")')).toHaveAttribute('href', /^\/entitlement-change\?entitlement_id=/);
    await booking.locator('a:text-is("Drop")').click();
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage).toHaveURL(/\/entitlement-refund\?entitlement_id=[0-9a-f-]{36}$/);
    await expect(registryPage.locator('#workflow-content form')).toBeVisible();
    await captureScreens(registryPage, 'entitlement-refund/refund-terms', testInfo);
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
  });

  test('shows unread messages count', async ({ registryPage, testDB }, testInfo) => {
    const data = seedDashboardData(testDB);
    await loginWithToken(registryPage, data.token);
    await registryPage.goto('/parent/dashboard');
    await registryPage.waitForLoadState('networkidle');

    // The messages panel's affordance is a link to /messages carrying the number unread.
    const messagesLink = registryPage.locator('[data-home-panel="messages"] a[href="/messages"]').first();
    await expect(messagesLink, 'the dashboard links to messages').toBeVisible();
    await expect(messagesLink, 'and shows the unread count on it').toContainText('1 unread');
    await captureScreens(registryPage, 'parent-dashboard/unread-messages', testInfo);
  });

  test('another family never sees this one', async ({ registryPage, testDB }) => {
    const data = seedDashboardData(testDB);
    await loginWithToken(registryPage, data.stranger_token);
    await registryPage.goto('/parent/dashboard');
    await registryPage.waitForLoadState('networkidle');

    const body = registryPage.locator('body');
    await expect(body).toContainText(data.stranger.child);
    await expect(body).not.toContainText(data.booked.child);
    await expect(body).not.toContainText(data.waiting.child);
  });
});
