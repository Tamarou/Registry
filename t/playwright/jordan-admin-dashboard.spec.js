// ABOUTME: End-to-end browser test for Jordan's admin dashboard journey.
// ABOUTME: Tests navigation, program overview, data export, and tool access.

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { execSync } = require('child_process');

test.describe.configure({ mode: 'serial', timeout: 120000 });

function seedAdminData(testDB) {
  const output = execSync(
    'carton exec perl t/playwright/setup_admin_test_data.pl',
    {
      cwd: process.cwd(),
      env: { ...process.env, DB_URL: testDB.dbUrl },
      encoding: 'utf8',
    }
  ).trim();

  if (!output) {
    throw new Error('setup_admin_test_data.pl produced no output');
  }
  return JSON.parse(output);
}

// Mint a fresh single-use magic link token for the given user.
// Magic link tokens are single-use; call this right before each loginWithToken.
// Perl sigils must be escaped with \\$ so the shell does not consume them.
function freshToken(testDB, userId) {
  const script = `
    use lib qw(lib t/lib);
    use Registry::DAO;
    use Registry::DAO::MagicLinkToken;
    my \\$dao = Registry::DAO->new(url => '${testDB.dbUrl}');
    my \\$db  = \\$dao->db;
    my (undef, \\$pt) = Registry::DAO::MagicLinkToken->generate(\\$db, {
        user_id    => '${userId}',
        purpose    => 'login',
        expires_in => 24,
    });
    print \\$pt;
  `;

  const plaintext = execSync(
    `carton exec perl -e "${script.trim().replace(/\n\s*/g, ' ')}"`,
    { cwd: process.cwd(), encoding: 'utf8' }
  ).trim();

  if (!plaintext) {
    throw new Error('freshToken: empty output from Perl helper');
  }
  return plaintext;
}

async function loginWithToken(page, token) {
  await page.goto(`/auth/magic/${token}`);
  await page.waitForSelector('button[type="submit"]');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');
}

// ===========================================================================
// Jordan's Admin Dashboard Journey
// ===========================================================================
test.describe('Jordan admin dashboard journey', () => {
  let testData;

  test.beforeAll(async ({ testDB }) => {
    testData = seedAdminData(testDB);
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
    // pages no menu entry fronts.
    // (From 768px a group is a closed dropdown, so its links are in the page but not shown.)
    const menu = registryPage.locator('nav[aria-label="Main"]');
    await expect(menu.locator('a[data-menu-entry="user-creation"]')).toHaveCount(1);
    await expect(menu.locator('a[data-menu-entry="offer-publishing"]')).toHaveCount(1);
    const settings = registryPage.locator('#home-settings');
    await expect(settings.locator('a[href="/admin/domains"]')).toBeVisible();
    await expect(settings.locator('a[href="/admin/connections"]')).toBeVisible();
    await expect(settings.locator('a[href="/admin/brand"]')).toBeVisible();
    await captureScreens(registryPage, 'admin-dashboard/overview-nav', testInfo);
  });

  test('Jordan can navigate to people from the menu', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.admin_id));
    await registryPage.goto('/admin/dashboard');

    // Open the menu's group (a dropdown from 768px) and follow its entry
    const menu = registryPage.getByRole('navigation', { name: 'Main' });
    await menu.locator('summary', { hasText: 'Platform tenant' }).click();
    await menu.getByRole('link', { name: 'People' }).click();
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

  test('Jordan can open the template editor', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.admin_id));

    // A tenant admin's home lists it; the platform home does not, so he opens it by address.
    await registryPage.goto('/admin/templates');
    await expect(registryPage).not.toHaveURL(/\/auth\//);
    await captureScreens(registryPage, 'template-editor/templates-list', testInfo);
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
});
