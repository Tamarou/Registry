// ABOUTME: The platform admin's journeys on the platform host, one per platform page: each starts on their home at 375px,
// ABOUTME: follows the Platform menu, captures each step and checks what the page shows or changes against the database.
const fs = require('fs');
const path = require('path');
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { queryJson, execSql, signUpTenant, seedFamily, signedInState, homePage, followMenu, platformAdminId } = require('./journey_helpers');

// beforeAll has no test-scoped fixtures, so it reads the shared database's URL as base.js does.
const testDB = { dbUrl: fs.readFileSync(path.join(__dirname, '.shared-db-url'), 'utf8').trim() };

test.describe.configure({ timeout: 120000 });

const tenant = {};
const admin = { base: '' };
let family;

// A tenant of the fleet to find on the platform's pages, with a payment that owes a family money back.
test.beforeAll(async ({ browser }, testInfo) => {
  testInfo.setTimeout(300000);
  const page = await browser.newPage();
  await signUpTenant(page, testDB, tenant);
  await page.close();
  family = seedFamily(testDB, tenant.slug);
  execSql(testDB, tenant.slug, `
    INSERT INTO payments (user_id, amount_cents, status, refund_owed_cents, metadata)
    VALUES (?, 5000, 'completed', 1250, '{}'::jsonb)`, family.parent);
  tenant.paymentId = queryJson(testDB, tenant.slug, 'SELECT id FROM payments WHERE user_id = ? AND refund_owed_cents = 1250', family.parent)[0].id;

  admin.id = platformAdminId(testDB);
  admin.storageState = await signedInState(browser, testDB, 'registry', admin.id, admin.base);
});

const registry = (sql, ...bind) => queryJson(testDB, 'registry', sql, ...bind);

// The platform admin's home, then the Platform menu's entry `name`.
async function platformPage(browser, name, testInfo) {
  const page = await homePage(browser, admin);
  await captureScreens(page, `platform home for ${name}`, testInfo);
  await followMenu(page, 'Platform', name);
  await expect(page.locator('body')).not.toContainText('Internal Server Error');
  return page;
}

// The tenant slugs a page lists in rows marked data-slug.
const listedSlugs = (page) => page.locator('main tr[data-slug]').evaluateAll((rows) => rows.map((r) => r.dataset.slug));

test('the platform admin finds a new tenant in the fleet', { tag: ['@journey:platform-tenants'] }, async ({ browser }, testInfo) => {
  const page = await platformPage(browser, 'Tenants', testInfo);
  await expect(page).toHaveURL(/\/platform-tenants$/);
  await captureScreens(page, 'platform-tenants/fleet', testInfo);
  const row = page.locator(`main tr[data-slug="${tenant.slug}"]`);
  await expect(row, 'the new tenant is in the fleet').toContainText(tenant.orgName);
  await expect(row, 'provisioned without a problem').toHaveAttribute('data-healthy', 'true');
  const known = registry('SELECT slug FROM tenants').map((t) => t.slug);
  expect((await listedSlugs(page)).filter((s) => !known.includes(s)), 'every tenant listed is a tenant').toEqual([]);
  await page.context().close();
});

test("the platform admin reads each tenant's revenue share", { tag: ['@journey:platform-revenue'] }, async ({ browser }, testInfo) => {
  const page = await platformPage(browser, 'Revenue', testInfo);
  await expect(page).toHaveURL(/\/platform-revenue$/);
  await captureScreens(page, 'platform-revenue/shares', testInfo);
  await expect(page.locator(`main tr[data-slug="${tenant.slug}"]`), 'the new tenant has a row').toContainText(tenant.orgName);
  const known = registry('SELECT slug FROM tenants').map((t) => t.slug);
  expect((await listedSlugs(page)).filter((s) => !known.includes(s)), 'every tenant listed is a tenant').toEqual([]);
  await page.context().close();
});

test('the platform admin finds money owed back to a family on the runbook', { tag: ['@journey:platform-runbook'] }, async ({ browser }, testInfo) => {
  const page = await platformPage(browser, 'Runbook', testInfo);
  await expect(page).toHaveURL(/\/platform-runbook$/);
  await captureScreens(page, 'platform-runbook/queue', testInfo);
  const row = page.locator(`main tr[data-payment="${tenant.paymentId}"]`);
  await expect(row, 'the payment owing $12.50 is queued').toHaveAttribute('data-owed', '1250');
  await expect(row, 'under its tenant').toContainText(tenant.orgName);
  await page.context().close();
});

test('the platform admin raises a usage limit and puts it back', { tag: ['@journey:platform-usage'] }, async ({ browser }, testInfo) => {
  const page = await platformPage(browser, 'Usage', testInfo);
  await expect(page).toHaveURL(/\/platform-usage$/);
  await captureScreens(page, 'platform-usage/meters', testInfo);
  const limit = page.locator('#resource-limits tr[data-limit-meter]').first();
  await expect(limit, 'the platform has a resource limit').toBeVisible();
  const meter = await limit.getAttribute('data-limit-meter');
  const resource = await limit.getAttribute('data-limit-resource');
  const unitsIn = () => registry(`
    SELECT (l->>'units')::int AS units FROM resources r, jsonb_array_elements(r.limits) l
     WHERE r.name = ? AND l->>'meter' = ?`, resource, meter)[0].units;
  const before = unitsIn();

  // Each change through the row's own form; the limit is shared, so it goes back as it was.
  for (const units of [before + 1, before]) {
    const row = page.locator(`#resource-limits tr[data-limit-resource="${resource}"][data-limit-meter="${meter}"]`);
    await row.locator('input[name="units"]').fill(String(units));
    await row.getByRole('button', { name: 'Set' }).click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/\/platform-usage$/);
    await expect(row.locator('td.units')).toHaveText(String(units));
    await captureScreens(page, `platform-usage/limit-${units === before ? 'restored' : 'raised'}`, testInfo);
    expect(unitsIn(), `${resource} ${meter} allows ${units}`).toBe(units);
  }
  await page.context().close();
});

test('the platform admin sets a platform setting and unsets it', { tag: ['@journey:platform-settings'] }, async ({ browser }, testInfo) => {
  const page = await platformPage(browser, 'Settings', testInfo);
  await expect(page).toHaveURL(/\/platform-settings$/);
  await captureScreens(page, 'platform-settings/list', testInfo);
  // The signup limit, set well above what any run signs up and then unset: settings are the
  // platform's, so it goes back to how it was.
  const key = 'signups_per_ip_per_day';
  const stored = () => registry('SELECT value, updated_by FROM platform_settings WHERE key = ?', key)[0];
  expect(stored().value, `${key} starts unset`).toBeNull();
  const row = page.locator(`#platform-settings tr[data-setting="${key}"]`);

  await row.locator('input[name="value"]').fill('1000');
  await row.getByRole('button', { name: 'Set' }).click();
  await page.waitForLoadState('networkidle');
  await expect(row.locator('td.setting-value')).toHaveText('1000');
  await captureScreens(page, 'platform-settings/set', testInfo);
  expect(stored(), `${key} is 1000, set by the platform admin`).toEqual({ value: '1000', updated_by: admin.id });

  await row.getByRole('button', { name: 'Unset' }).click();
  await page.waitForLoadState('networkidle');
  await expect(row.locator('td.setting-value')).toHaveText('(not set)');
  await captureScreens(page, 'platform-settings/unset', testInfo);
  expect(stored(), `${key} is unset again, by the platform admin`).toEqual({ value: null, updated_by: admin.id });
  await page.context().close();
});

test('the platform admin lands on the platform home', { tag: ['@journey:platform-dashboard'] }, async ({ browser }, testInfo) => {
  const page = await homePage(browser, admin);
  await expect(page).toHaveURL(/\/platform-dashboard$/);
  await expect(page.locator('nav[aria-label="Main"] a[data-menu-entry="platform-tenants"]'),
    'the Platform menu is theirs').toHaveCount(1);
  await captureScreens(page, 'platform-dashboard/home', testInfo);
  await page.context().close();
});

// No menu lists the fee-refund exception: it sits beside the job queue in the home's More panel.
test('the platform admin reaches fee refund exceptions from their home', { tag: ['@journey:platform-fee-refund-exception'] }, async ({ browser }, testInfo) => {
  const page = await homePage(browser, admin);
  const link = page.locator('#home-links a', { hasText: 'Fee refund exceptions' });
  await expect(link, 'the home offers it').toBeVisible();
  await link.click();
  await page.waitForLoadState('networkidle');
  await expect(page).toHaveURL(/\/platform-fee-refund-exception/);
  await expect(page.locator('h1'), 'and it opens').toHaveText('Return the platform fee');
  await captureScreens(page, 'platform-fee-refund-exception/landing', testInfo);
  await page.context().close();
});
