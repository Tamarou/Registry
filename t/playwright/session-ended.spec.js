// ABOUTME: A form sent after its session has gone, in a browser: a page says that nothing was saved, and Back still has the text.
// ABOUTME: A visitor starts signup again; a parent and an admin sign in again and are back on their page.
const { test, expect } = require('./fixtures/base');
const { horizontalOverflow } = require('./fixtures/ui-checks');
const { loginToken, newTenant, phoneOf, seedFamily, signedInState, PLATFORM } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 240000 });

const TYPED = 'Words that nobody has saved';
const refusal = (page) => page.locator('[data-refusal="session"]');
const shot = async (page, testInfo, name) => testInfo.attach(name, { body: await page.screenshot({ fullPage: true }), contentType: 'image/png' });

// Sends the form around the field, and is answered with the page.
const refused = async (page, field) => {
  const answered = page.waitForResponse((r) => r.request().method() === 'POST' && r.request().isNavigationRequest());
  await field.evaluate((el) => el.form.submit());
  expect((await answered).status()).toBe(403);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Nothing was saved');
  await expect(refusal(page)).toContainText('Your session had ended');
  await expect(refusal(page)).not.toContainText(TYPED);
};

// What the page promises: the text is there after Back.
const backHasIt = async (page, field) => {
  await page.goBack();
  await expect(field).toHaveValue(TYPED);
  await page.goForward();
  await expect(refusal(page)).toBeVisible();
};

test('a visitor in signup', async ({ browser }, testInfo) => {
  const context = await browser.newContext({ baseURL: PLATFORM });
  const page = await context.newPage();
  await page.goto('/tenant-signup');
  while (!(await page.locator('#name').count())) await page.locator('main form button[type="submit"]').first().click();
  const field = page.locator('#description');

  // A check that htmx makes while one types is told in its place, and the text stays.
  await field.fill(TYPED);
  await context.clearCookies();
  await page.locator('#name').pressSequentially('Clay');
  await expect(refusal(page)).toContainText('What you typed is still on this page');
  await expect(field).toHaveValue(TYPED);
  await shot(page, testInfo, 'htmx');

  await refused(page, field);
  await backHasIt(page, field);
  for (const colorScheme of ['light', 'dark']) {
    for (const [size, width, height] of [['wide', 1280, 800], ['narrow', 360, 740]]) {
      await page.emulateMedia({ colorScheme });
      await page.setViewportSize({ width, height });
      expect(await horizontalOverflow(page)).toBeFalsy();
      await shot(page, testInfo, `${size}-${colorScheme}`);
    }
  }
  await page.getByRole('link', { name: 'Start again' }).click();
  await expect(page).toHaveURL(/\/tenant-signup/);
  await expect(page.locator('main form').first()).toBeVisible();
  await context.close();
});

test('a parent and an admin on a tenant\'s site', async ({ browser, testDB }, testInfo) => {
  const tenant = await newTenant(browser, testDB);
  const family = seedFamily(testDB, tenant.slug);
  const people = [
    { who: 'parent', id: family.parent, path: '/session-checkout' },
    { who: 'admin', id: tenant.adminId, path: '/location-management' },
  ];
  for (const { who, id, path } of people) {
    const storageState = await signedInState(browser, testDB, tenant.slug, id, tenant.base);
    const context = await browser.newContext({ baseURL: tenant.base, storageState, ...(who === 'parent' ? phoneOf(browser) : {}) });
    const page = await context.newPage();
    await page.goto(path);
    const field = page.locator('main form input[type="text"], main form textarea').first();
    for (let i = 0; i < 3 && !(await field.count()); i += 1) {
      await page.locator('main form button[type="submit"]').first().click();
      await page.waitForLoadState('networkidle');
    }
    await shot(page, testInfo, `${who}-form`);
    await field.fill(TYPED);
    const address = new URL(page.url()).pathname;
    await context.clearCookies();
    await refused(page, field);
    expect(await horizontalOverflow(page)).toBeFalsy();
    await shot(page, testInfo, `${who}-refused`);
    await backHasIt(page, field);

    // Signing in again leads back to the page.
    await page.getByRole('link', { name: 'Sign in again' }).click();
    await expect(page).toHaveURL(/\/auth\/login/);
    await page.goto(`/auth/magic/${loginToken(testDB, tenant.slug, id)}`);
    await page.locator('button[type="submit"]').first().click();
    await expect(page).toHaveURL(new RegExp(`${address}$`));
    await context.close();
  }
});
