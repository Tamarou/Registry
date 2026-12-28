// ABOUTME: End-to-end browser tests for the admin dashboard.
// ABOUTME: Covers the program overview with its seats and revenue, the approval queue, and the HTMX sections.

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { newTenant, seedTenant, loginWithToken } = require('./journey_helpers');

// Run tests serially to share state.
test.describe.configure({ mode: 'serial', timeout: 120000 });

// A tenant signed up through the funnel; every page is opened on its host.
const tenant = {};
test.use({ baseURL: async ({}, use) => use(tenant.base) });
test.beforeAll(async ({ browser, testDB }) => {
  test.setTimeout(240000);
  await newTenant(browser, testDB, tenant);
});

// An admin of the tenant with a magic link, and the session, booking and request they oversee.
const seedAdminData = (testDB) => seedTenant(testDB, 'setup_admin_test_data.pl', tenant.slug);

// ===========================================================================
// Admin Dashboard Tests
// ===========================================================================
test.describe('Admin dashboard', () => {
  test('dashboard renders with program overview section', async ({ registryPage, testDB }, testInfo) => {
    const data = seedAdminData(testDB);
    await loginWithToken(registryPage, data.token);

    await registryPage.goto('/admin/dashboard');
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await captureScreens(registryPage, 'admin-dashboard/overview', testInfo);

    // Dashboard should show some content
    const bodyText = await registryPage.locator('body').textContent();
    expect(bodyText).toMatch(/dashboard|overview|program|enrollment|admin/i);
  });

  // The numbers the dashboard exists to show, against what the seed paid and booked.
  test('the dashboard shows the seeded session, its seat and what it took', async ({ registryPage, testDB }, testInfo) => {
    const data = seedAdminData(testDB);
    await loginWithToken(registryPage, data.token);

    await registryPage.goto('/admin/dashboard');
    await registryPage.waitForLoadState('networkidle');

    const row = registryPage.locator(`li[data-session-id="${data.session_id}"]`);
    await expect(row, 'the session is listed under its program').toBeVisible({ timeout: 15000 });
    await expect(row, 'with the seat held').toContainText('1/16 held');
    await expect(row.locator('.session-revenue'), 'and what it was paid, in its currency').toHaveText('USD 300.00');
    await captureScreens(registryPage, 'admin-dashboard/session-seats-and-revenue', testInfo);
  });

  test('a pending request is in the approval queue and links to its decision', async ({ registryPage, testDB }, testInfo) => {
    const data = seedAdminData(testDB);
    await loginWithToken(registryPage, data.token);

    await registryPage.goto('/admin/dashboard');
    await registryPage.waitForLoadState('networkidle');

    const queue = registryPage.locator('#approval-queue');
    await expect(queue).toContainText(/pending/i);
    await expect(queue.locator(`tr[data-request-id="${data.request_id}"]`), 'the request is queued')
      .toContainText(data.child_name);
    await expect(queue.locator(`a[href="/entitlement-decision?request_id=${data.request_id}"]`),
      'with the link that opens it for a decision').toBeVisible();
    await captureScreens(registryPage, 'admin-dashboard/approval-queue', testInfo);
  });

  test('HTMX program overview endpoint loads', async ({ registryPage, testDB }) => {
    const data = seedAdminData(testDB);
    await loginWithToken(registryPage, data.token);

    await registryPage.goto('/admin/dashboard');
    await registryPage.waitForLoadState('networkidle');

    // Wait for HTMX endpoints to load (they fire on page load)
    await registryPage.waitForTimeout(2000);

    // The page should have loaded HTMX content sections
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
  });

  test('HTMX endpoint URLs are present in dashboard page', async ({ registryPage, testDB }) => {
    const data = seedAdminData(testDB);
    await loginWithToken(registryPage, data.token);

    await registryPage.goto('/admin/dashboard');
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');

    // `ok: true;` is a JavaScript label, not an assertion -- it is what stood
    // here, and it computed hasHTMXEndpoints without ever looking at it. The
    // dashboard loads its panels over HTMX, so the attributes that fetch them
    // are the thing to require: without them the page renders empty shells.
    const htmxTargets = registryPage.locator('[hx-get], [hx-post]');
    await expect(htmxTargets.first(), 'the dashboard wires up its HTMX panels')
      .toBeAttached({ timeout: 10000 });

    // Pointed at the section endpoints the page actually uses -- `?section=`
    // through the workflow, not the `/admin/dashboard/<section>` fragment routes
    // the old Jordan tests asserted and no screen ever called.
    const targets = await htmxTargets.evaluateAll((els) =>
      els.map((el) => el.getAttribute('hx-get') || el.getAttribute('hx-post'))
    );
    expect(targets.some((t) => t && t.includes('section=')),
      'at least one panel fetches a section').toBeTruthy();
  });

  test('unauthenticated access redirects to login', async ({ registryPage, testDB }, testInfo) => {
    seedAdminData(testDB);

    // Access without login
    await registryPage.goto('/admin/dashboard');
    await registryPage.waitForLoadState('networkidle');

    // The old test also accepted body text matching /sign in|login|unauthorized/,
    // which the dashboard's own navigation satisfies -- so it passed whether or
    // not the guard held. What matters is that the dashboard's content is NOT
    // served, so that is the assertion.
    await expect(registryPage.locator('[data-home="admin-dashboard"]')).toHaveCount(0);
    await expect(registryPage).not.toHaveTitle(/Admin Dashboard/);
    await captureScreens(registryPage, 'auth/admin-dashboard-unauthenticated-redirect', testInfo);
  });

  // An admin of the tenant, signed in, on the dashboard with its panels loaded.
  async function openDashboard(page, testDB) {
    const data = seedAdminData(testDB);
    await loginWithToken(page, data.token);
    await page.goto('/admin/dashboard');
    await page.waitForLoadState('networkidle');
  }

  const trendsRequest = (page, period) =>
    page.waitForRequest((r) => r.url().includes(`/admin/dashboard/enrollment_trends?period=${period}`),
      { timeout: 10000 });

  // The dashboard as HTMX delivers it: its fragment, swapped into another page of the shell.
  const swapInDashboard = (page) => Promise.all([
    trendsRequest(page, 'month'),
    page.evaluate(() => window.htmx.ajax('GET', '/admin-dashboard', { target: '#main', swap: 'innerHTML' })),
  ]).then(() => page.waitForLoadState('networkidle'));

  test('each chart button requests its period', async ({ registryPage, testDB }) => {
    await openDashboard(registryPage, testDB);

    for (const [name, period] of [['Week', 'week'], ['Month', 'month'], ['Quarter', 'quarter']]) {
      await Promise.all([
        trendsRequest(registryPage, period),
        registryPage.getByRole('button', { name, exact: true }).click(),
      ]);
    }
  });

  test('Message Parents opens the form and Cancel closes and clears it', async ({ registryPage, testDB }) => {
    await openDashboard(registryPage, testDB);
    const modal = registryPage.locator('#bulk-message-modal');
    await expect(modal).toBeHidden();

    await registryPage.getByRole('button', { name: 'Message Parents' }).click();
    await expect(modal).toBeVisible();
    await modal.locator('#bulk-subject').fill('Snow day');

    await modal.getByRole('button', { name: 'Cancel' }).click();
    await expect(modal).toBeHidden();
    await expect(modal.locator('#bulk-subject')).toHaveValue('');
  });

  test('Export Data opens its menu and clicking elsewhere closes it', async ({ registryPage, testDB }) => {
    await openDashboard(registryPage, testDB);
    const menu = registryPage.locator('#export-dropdown');
    await expect(menu).toBeHidden();

    await registryPage.getByRole('button', { name: 'Export Data' }).click();
    await expect(menu).toBeVisible();

    await registryPage.getByRole('heading', { name: 'Admin Dashboard' }).click();
    await expect(menu).toBeHidden();
  });

  test('a dashboard swapped in by HTMX gets its chart', async ({ registryPage, testDB }) => {
    const data = seedAdminData(testDB);
    await loginWithToken(registryPage, data.token);
    const errors = [];
    registryPage.on('pageerror', (e) => errors.push(e.message));
    await registryPage.goto('/admin/domains');

    await swapInDashboard(registryPage);
    await swapInDashboard(registryPage);
    expect(await registryPage.evaluate(() =>
      Boolean(window.Chart.getChart(document.getElementById('enrollment-chart')))),
    'the canvas now on the page has a chart').toBe(true);

    let sent = 0;
    registryPage.on('request', (r) => {
      if (r.url().includes('/admin/dashboard/send_bulk_message')) sent += 1;
    });
    registryPage.on('dialog', (d) => d.accept());
    const modal = await fillBulkMessage(registryPage);
    await modal.getByRole('button', { name: 'Send Message' }).click();
    await registryPage.waitForLoadState('networkidle');
    await registryPage.waitForTimeout(1000);

    expect(sent, 'one message sent for one submit').toBe(1);
    expect(errors, 'no script error').toEqual([]);
  });

  test('the buttons work after the dashboard is swapped in again', async ({ registryPage, testDB }) => {
    await openDashboard(registryPage, testDB);
    await swapInDashboard(registryPage);
    await swapInDashboard(registryPage);

    const modal = registryPage.locator('#bulk-message-modal');
    await registryPage.getByRole('button', { name: 'Message Parents' }).click();
    await expect(modal).toBeVisible();
    await modal.locator('#bulk-subject').fill('Snow day');
    await modal.getByRole('button', { name: 'Cancel' }).click();
    await expect(modal).toBeHidden();
    await expect(modal.locator('#bulk-subject')).toHaveValue('');

    const menu = registryPage.locator('#export-dropdown');
    await registryPage.getByRole('button', { name: 'Export Data' }).click();
    await expect(menu).toBeVisible();
    await registryPage.getByRole('heading', { name: 'Admin Dashboard' }).click();
    await expect(menu).toBeHidden();
  });

  // Holds each request for `url` until the test releases it to the app, to choose the order of the answers.
  async function holdRequests(page, url) {
    const held = [];
    await page.route(url, (route) => { held.push(route); });
    return {
      arrived: (n) => expect.poll(() => held.length).toBe(n),
      release: async (i) => {
        await held[i].fulfill({ response: await held[i].fetch() });
        await page.waitForTimeout(500);
      },
    };
  }

  async function fillBulkMessage(page) {
    await page.getByRole('button', { name: 'Message Parents' }).click();
    const modal = page.locator('#bulk-message-modal');
    await modal.locator('#bulk-scope').selectOption('tenant-wide');
    await modal.locator('#bulk-subject').fill('Snow day');
    await modal.locator('#bulk-message').fill('No class today.');
    return modal;
  }

  test('the buttons work when the chart script does not load', async ({ registryPage, testDB }) => {
    const errors = [];
    registryPage.on('pageerror', (e) => errors.push(e.message));
    await registryPage.route('**/js/vendor/chart.umd.min.js', (route) => route.abort());
    await openDashboard(registryPage, testDB);

    const menu = registryPage.locator('#export-dropdown');
    await registryPage.getByRole('button', { name: 'Export Data' }).click();
    await expect(menu).toBeVisible();

    const modal = registryPage.locator('#bulk-message-modal');
    await registryPage.getByRole('button', { name: 'Message Parents' }).click();
    await expect(modal).toBeVisible();
    await modal.getByRole('button', { name: 'Cancel' }).click();
    await expect(modal).toBeHidden();

    await registryPage.getByRole('button', { name: 'Week', exact: true }).click();
    expect(errors, 'no script error').toEqual([]);
  });

  // The week's labels are days; the month's are weeks.
  test('a late chart answer does not replace a newer one', async ({ registryPage, testDB }) => {
    const data = seedAdminData(testDB);
    await loginWithToken(registryPage, data.token);
    const trends = await holdRequests(registryPage, '**/admin/dashboard/enrollment_trends**');
    const firstLabel = () => registryPage.evaluate(() =>
      window.Chart.getChart(document.getElementById('enrollment-chart')).data.labels[0]);
    const week = registryPage.getByRole('button', { name: 'Week', exact: true });

    await registryPage.goto('/admin/dashboard');
    await trends.arrived(1);
    await week.click();
    await trends.arrived(2);
    await trends.release(1);
    await trends.release(0);
    expect(await firstLabel(), 'the week asked for last').toMatch(/^\d{4}-\d\d-\d\d$/);

    await week.click();
    await trends.arrived(3);
    await registryPage.evaluate(() => window.htmx.ajax('GET', '/admin-dashboard', { target: '#main', swap: 'innerHTML' }));
    await trends.arrived(4);
    await trends.release(3);
    await trends.release(2);
    expect(await firstLabel(), "the new dashboard's month").toMatch(/^\d{4}-W\d\d$/);
  });

  test('a message sent as the dashboard is swapped out is not reported as failed', async ({ registryPage, testDB }) => {
    await openDashboard(registryPage, testDB);
    const dialogs = [];
    registryPage.on('dialog', (d) => { dialogs.push(d.message()); d.accept(); });
    const send = await holdRequests(registryPage, '**/admin/dashboard/send_bulk_message');

    const modal = await fillBulkMessage(registryPage);
    await modal.getByRole('button', { name: 'Send Message' }).click();
    await send.arrived(1);
    await registryPage.evaluate(() => window.htmx.ajax('GET', '/admin/domains', { target: '#main', swap: 'innerHTML' }));
    await expect(modal).toHaveCount(0);
    await send.release(0);

    expect(dialogs).toEqual([expect.stringMatching(/^Message sent successfully/)]);
  });

  test('the dashboard refreshes each section once every five minutes', async ({ registryPage, testDB }) => {
    await registryPage.clock.install();
    await openDashboard(registryPage, testDB);
    let refreshed = [];
    registryPage.on('request', (r) => {
      const section = new URL(r.url()).pathname.match(/\/dashboard\/(program_overview|todays_events|waitlist_management)$/);
      if (section) refreshed.push(section[1]);
    });
    const each = ['program_overview', 'todays_events', 'waitlist_management'];
    const expectEachOnce = async () => {
      await expect.poll(() => [...refreshed].sort()).toEqual(each);
      await registryPage.waitForTimeout(500);
      expect([...refreshed].sort()).toEqual(each);
    };

    await registryPage.clock.runFor(240000);
    await registryPage.waitForTimeout(500);
    expect(refreshed, 'nothing before five minutes').toEqual([]);
    await registryPage.clock.runFor(60000);
    await expectEachOnce();

    // A swapped-in dashboard loads today's events itself: let that finish before counting again.
    for (let swaps = 0; swaps < 2; swaps += 1) {
      await Promise.all([
        registryPage.waitForResponse((r) => r.url().includes('/admin/dashboard/todays_events')),
        swapInDashboard(registryPage),
      ]);
    }
    refreshed = [];
    await registryPage.clock.runFor(300000);
    await expectEachOnce();
  });
});
