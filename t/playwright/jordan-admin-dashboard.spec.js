// ABOUTME: End-to-end browser test for Jordan's admin dashboard journey.
// ABOUTME: Tests navigation, program overview, data export, and tool access.

const { createHash } = require('crypto');
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { openMenu, newTenant, seedTenant, loginToken, loginWithToken } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 120000 });

// Jordan's tenant, signed up through the funnel; every page is opened on its host.
const tenant = {};
test.use({ baseURL: async ({}, use) => use(tenant.base) });

// A fresh single-use magic link for Jordan, in his tenant: call it right before each loginWithToken.
const freshToken = (testDB, userId) => loginToken(testDB, tenant.slug, userId);

// ===========================================================================
// Jordan's Admin Dashboard Journey
// ===========================================================================
test.describe('Jordan admin dashboard journey', () => {
  let testData;

  test.beforeAll(async ({ browser, testDB }) => {
    test.setTimeout(240000);
    await newTenant(browser, testDB, tenant);
    testData = seedTenant(testDB, 'setup_admin_test_data.pl', tenant.slug);
  });

  test('Jordan logs in via magic link', async ({ registryPage, testDB }) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.admin_id));

    // Every URL contains a slash, so the assertion this replaces held on the
    // login page and on a 500 as readily as on a signed-in one. Being signed in
    // means the dashboard renders as his, so that is what gets asserted.
    await registryPage.goto('/admin/dashboard');
    await expect(registryPage).not.toHaveURL(/\/auth\//);
    await expect(registryPage).toHaveTitle(/Admin Dashboard/);
  });

  test('Jordan navigates to admin dashboard', async ({ registryPage, testDB }) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.admin_id));
    await registryPage.goto('/admin/dashboard');

    // Dashboard renders in the shell, under its bar
    await expect(registryPage.locator('header.shell-bar')).toBeVisible();
    await expect(registryPage).toHaveTitle(/Admin Dashboard/);
  });

  test('Jordan sees navigation with admin tools', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.admin_id));
    await registryPage.goto('/admin/dashboard');

    // The bar carries his home's menu; the Settings panel reaches the admin
    // pages no menu entry fronts. From 768px each group is a dropdown in the bar.
    await expect((await openMenu(registryPage, 'People')).getByRole('link', { name: 'People', exact: true })).toBeVisible();
    await expect((await openMenu(registryPage, 'Money')).getByRole('link', { name: 'Payments', exact: true })).toBeVisible();
    const settings = registryPage.locator('#home-settings');
    await expect(settings.locator('a[href="/admin/domains"]')).toBeVisible();
    await expect(settings.locator('a[href="/admin/connections"]')).toBeVisible();
    await expect(settings.locator('a[href="/admin/brand"]')).toBeVisible();
    await expect(settings.locator('a[href="/admin/messaging"]')).toBeVisible();
    await captureScreens(registryPage, 'admin-dashboard/overview-nav', testInfo);
  });

  test('Jordan can navigate to people from the menu', { tag: ['@journey:user-creation'] }, async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.admin_id));
    await registryPage.goto('/admin/dashboard');

    // Open the menu's group (a dropdown from 768px) and follow its entry
    const menu = await openMenu(registryPage, 'People');
    await menu.getByRole('link', { name: 'People', exact: true }).click();
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage).toHaveURL(/\/user-creation$/);
    await captureScreens(registryPage, 'user-creation/index', testInfo);
  });

  test('Jordan can navigate to domains from Settings', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.admin_id));
    await registryPage.goto('/admin/dashboard');

    await registryPage.locator('#home-settings a[href="/admin/domains"]').click();
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage).toHaveURL(/admin\/domains/);
    await expect(registryPage.locator('header.shell-bar')).toBeVisible();
    await captureScreens(registryPage, 'admin/domains', testInfo);
  });

  test('Jordan can export enrollment data', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.admin_id));
    await registryPage.goto('/admin/dashboard');
    await registryPage.waitForLoadState('networkidle');

    // The export lives behind a dropdown button, and the screen is what has to
    // offer it. Requesting the URL directly -- which is what this test used to
    // do -- passes just as well when the button, the dropdown or the link has
    // gone, and Jordan then has no way to reach a working endpoint.
    await registryPage.getByRole('button', { name: /export data/i }).click();

    const link = registryPage.locator('#export-dropdown a', { hasText: 'Enrollments (CSV)' });
    await expect(link, 'the dropdown offers a CSV of enrolments').toBeVisible();
    await captureScreens(registryPage, 'admin-dashboard/export-dropdown-open', testInfo);

    // Followed rather than guessed: the href the screen carries is the one that
    // must work, so a link pointing at the wrong type or format fails here.
    const href = await link.getAttribute('href');
    const response = await registryPage.request.get(href);
    expect(response.status()).toBe(200);
    expect(response.headers()['content-type']).toMatch(/csv/);

    // A 200 of nothing is not an export. The header row names the columns, so
    // its absence means the endpoint answered without the data behind it.
    const csv = await response.text();
    expect(csv.split('\n')[0], 'the CSV has the entitlement columns').toMatch(/"child","offer","paid_cents","session","state"/);
    expect(csv, 'and the seeded booking, paid in full').toContain(`${testData.child_name}`);
    expect(csv).toContain('"30000"');
  });

  test('Jordan disconnects an app on a phone', async ({ registryPage: page, testDB }, testInfo) => {
    // The app connects as claude.ai does. The consent page is sent without the browser, which would follow it to claude.ai.
    const callback = 'https://claude.ai/api/mcp/auth_callback';
    const verifier = 'v'.repeat(43);
    const app = await (await page.request.post('/oauth/register', { data: { client_name: 'Claude', redirect_uris: [callback] } })).json();

    await loginWithToken(page, freshToken(testDB, testData.admin_id));
    await page.goto('/oauth/authorize?' + new URLSearchParams({
      response_type: 'code', client_id: app.client_id, redirect_uri: callback, code_challenge_method: 'S256',
      code_challenge: createHash('sha256').update(verifier).digest('base64url'), scope: 'registry:pages registry:read',
    }));
    await expect(page.getByRole('button', { name: 'Approve' })).toBeVisible();
    const fields = await page.locator('form[action="/oauth/authorize"]').evaluate((form) => Object.fromEntries(new FormData(form)));
    const approved = await page.request.post('/oauth/authorize', { form: { ...fields, decision: 'approve' }, maxRedirects: 0 });
    const code = new URL(approved.headers().location).searchParams.get('code');
    const bought = await page.request.post('/oauth/token', { form: {
      grant_type: 'authorization_code', code, redirect_uri: callback,
      client_id: app.client_id, code_verifier: verifier,
    } });
    expect(bought.status()).toBe(200);

    await page.setViewportSize({ width: 375, height: 812 });
    await page.goto('/admin/connections');
    const row = page.locator('.admin-table tbody tr');
    await expect(row).toContainText('Figures and pages');
    await expect(row).toContainText(/Connected \d{4}-\d\d-\d\d,\s+never used/);
    const button = row.getByRole('button', { name: 'Disconnect' });
    await expect(button, 'the whole button is on the screen').toBeInViewport({ ratio: 1 });
    await captureScreens(page, 'admin-connections/one-app', testInfo);
    await button.click();
    await expect(page.getByText('Claude is disconnected.')).toBeVisible();
    await expect(row).toHaveCount(0);
  });
});
