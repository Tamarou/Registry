// ABOUTME: A family filters the programs, goes to register, and presses Back: the whole page is there, not the piece that HTMX asked for.
// ABOUTME: Both have the same address, so the browser would show the piece as a page of its own, without styles or menus.
const { test, expect } = require('./fixtures/base');
const { newTenant, queryJson, seedTenant } = require('./journey_helpers');

test.describe.configure({ timeout: 240000 });

test('Back from registering shows the filtered programs as a whole page', { tag: ['@journey:tenant-storefront'] }, async ({ browser, testDB, page }) => {
  const tenant = await newTenant(browser, testDB);
  const seeded = [0, 1].map(() => seedTenant(testDB, 'setup_nancy_storefront_data.pl', tenant.slug));
  const [{ id }] = queryJson(testDB, tenant.slug,
    'SELECT DISTINCT location_id AS id FROM events WHERE session_resource_id = ?', seeded[0].open_session.id);

  await page.goto(`${tenant.base}/tenant-storefront`);
  const programs = page.locator('#program-catalog article h3');
  await expect(programs).toHaveCount(2);
  await page.getByLabel('Location', { exact: true }).selectOption(id);
  await expect(programs).toHaveText([seeded[0].program_name]);

  await page.locator('#program-catalog a.landing-cta-button').first().click();
  await expect(page).toHaveURL(/\/session-checkout/);
  await page.goBack();

  await expect(programs).toHaveText([seeded[0].program_name]);
  await expect(page.locator('body > header, body header').first(), 'the page has its shell').toBeVisible();
  expect(await page.evaluate(() => document.styleSheets.length), 'and its styles').toBeGreaterThan(0);
});
