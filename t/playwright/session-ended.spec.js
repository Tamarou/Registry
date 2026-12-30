// ABOUTME: A form sent after its session has gone, in a browser: a page says that nothing was saved, and what Back shows is as it says.
// ABOUTME: A visitor starts signup again; a parent and an admin sign in again and are back on their page.
const { test, expect } = require('./fixtures/base');
const { horizontalOverflow } = require('./fixtures/ui-checks');
const { chromium } = require('@playwright/test');
const { execSql, loginToken, newTenant, phoneOf, seedFamily, signedInState, PLATFORM } = require('./journey_helpers');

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

// What the page says of Back: the browser may still have the text. Chromium shows the page that it kept. Firefox asks for it
// again, and without a session there is none. Never is the form there without the words.
const backIsHonest = async (page, field, browserName) => {
  await page.goBack();
  if (browserName === 'chromium') await expect(field).toHaveValue(TYPED);
  await expect(page.locator('h1').first()).toBeVisible();
  await expect(refusal(page)).toHaveCount(0);
  if (await field.count()) await expect(field).toHaveValue(TYPED);
};

test('a visitor in signup', async ({ browser, browserName }, testInfo) => {
  const context = await browser.newContext({ baseURL: PLATFORM });
  const page = await context.newPage();
  const toProfile = async () => {
    await page.goto('/tenant-signup');
    while (!(await page.locator('#name').count())) await page.locator('main form button[type="submit"]').first().click();
  };
  await toProfile();
  const field = page.locator('#description');

  // A check that htmx makes while one types is told in its place, and the text stays.
  await field.fill(TYPED);
  await context.clearCookies();
  await page.locator('#name').pressSequentially('Clay');
  await expect(refusal(page)).toContainText('Anything you typed is still on this page');
  await expect(field).toHaveValue(TYPED);
  await shot(page, testInfo, 'htmx');

  await refused(page, field);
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

  await toProfile();
  await field.fill(TYPED);
  await context.clearCookies();
  await refused(page, field);
  await backIsHonest(page, field, browserName);
  await context.close();
});

// Rows that a script added are in no page that the browser keeps, so repeat-rows.js brings them back.
for (const isWhole of [false, true]) {
  test(`the team rows of signup, when Back ${isWhole ? 'has the page whole' : 'loads the page again'}`, async ({ browser, browserName }) => {
    // Only a Chromium that is started for it keeps a page whole. Another browser does as it does, and has the rows too.
    const own = isWhole && browserName === 'chromium' ? await chromium.launch({
      executablePath: process.env.PW_CHROMIUM_PATH || undefined, ignoreDefaultArgs: ['--disable-back-forward-cache'] }) : null;
    const context = await (own || browser).newContext({ baseURL: PLATFORM });
    const page = await context.newPage();
    await page.goto('/tenant-signup');
    const next = () => page.locator('main form button[type="submit"]').last().click();
    while (!(await page.locator('#name').count())) await next();
    await page.fill('#name', `Rows ${Date.now()}`);
    await page.fill('#billing_email', 'rows@test.com');
    await next();
    await page.fill('#admin_name', 'Ann');
    await page.fill('#admin_email', 'ann@test.com');
    await page.fill('#admin_username', `ann${Date.now()}`);
    const rows = () => page.locator('[data-row-item]').evaluateAll((all) => all.map((row) =>
      [...row.querySelectorAll('input, select')].map((field) => `${field.name}=${field.value}`)));
    for (const [i, name] of ['Gone', 'Sam', 'Bea'].entries()) {
      await page.click('#add-member-btn');
      await page.fill(`#member_name_${i}`, name);
    }
    await page.selectOption('#member_role_2', 'admin');
    await page.locator('[data-remove-row]').first().click();
    const typed = await rows();
    expect(typed).toHaveLength(2);
    const team = page.url();

    const cookies = await context.cookies();
    await context.clearCookies();
    await next();
    await expect(refusal(page)).toBeVisible();
    await context.addCookies(cookies);
    await page.goBack();
    await expect(page.locator('#admin_name')).toBeVisible();
    // What the page itself asks is the browser's to bring back.
    if (browserName === 'chromium') await expect(page.locator('#admin_name')).toHaveValue('Ann');
    await expect.poll(rows).toEqual(typed);
    await page.click('#add-member-btn');
    await expect(page.locator('#member_name_3')).toBeVisible();

    // They are brought back once: one that is removed now stays away when the page is loaded again.
    for (let left = 3; left > 0; left -= 1) await page.locator('[data-remove-row]').first().click();
    await page.reload();
    await expect(page.locator('#admin_name')).toBeVisible();
    expect(await rows()).toEqual([]);

    // Loaded from the refusal it is another page of the tab's history, and has none of them.
    await page.fill('#admin_name', 'Ann');
    await page.fill('#admin_email', 'ann@test.com');
    await page.fill('#admin_username', `ann${Date.now()}`);
    await page.click('#add-member-btn');
    await page.fill('#member_name_0', 'Again');
    await page.fill('#member_email_0', 'again@test.com');
    await context.clearCookies();
    await next();
    await expect(refusal(page)).toBeVisible();
    await context.addCookies(cookies);
    await page.goto(team);
    expect(await rows()).toEqual([]);

    // Once a form is taken, its rows are not brought back.
    await page.fill('#admin_name', 'Ann');
    await page.fill('#admin_email', 'ann@test.com');
    await page.fill('#admin_username', `ann${Date.now()}`);
    await page.click('#add-member-btn');
    await page.fill('#member_name_0', 'Taken');
    await page.fill('#member_email_0', 'taken@test.com');
    await next();
    await expect(page).toHaveURL(/\/review$/);
    expect(await page.evaluate(() => sessionStorage.getItem('refused'))).toBeNull();
    await context.close();
    if (own) await own.close();
  });
}

test('the steps of a new workflow, and a refusal for a row of a table', async ({ browser, browserName, testDB }) => {
  const tenant = await newTenant(browser, testDB);
  const storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
  const context = await browser.newContext({ baseURL: tenant.base, storageState });
  const page = await context.newPage();
  await page.goto('/workflow-creation');
  await page.fill('#name', 'Two steps');
  await page.fill('#slug', 'two-steps');
  await page.fill('#step-0-slug', 'first');
  await page.click('#add-step');
  await page.fill('#step-1-slug', 'second');
  await page.selectOption('#step-1-class', { index: 1 });
  const kind = await page.locator('#step-1-class').inputValue();
  await context.clearCookies();
  await page.getByRole('button', { name: 'Create Workflow' }).click();
  await expect(refusal(page)).toBeVisible();
  // Signed in again in another tab, a browser that asks for the page again gets it too.
  await context.addCookies(storageState.cookies);
  await page.goBack();
  // The first step is of the page, which is the browser's to bring back; the second is a row of the script's.
  if (browserName === 'chromium') await expect(page.locator('#step-0-slug')).toHaveValue('first');
  await expect(page.locator('#step-1-slug')).toHaveValue('second');
  await expect(page.locator('#step-1-class')).toHaveValue(kind);

  execSql(testDB, 'registry', "INSERT INTO tenant_domains (tenant_id, domain, status) SELECT id, ?, 'pending' FROM tenants WHERE slug = ?",
    `rows-${Date.now()}.example.com`, tenant.slug);
  await page.goto('/admin/domains');
  await context.clearCookies();
  const row = page.locator('tr[id^="domain-row-"]');
  const before = await row.innerText();
  for (let i = 0; i < 2; i += 1) {
    const answered = page.waitForResponse((r) => r.request().method() === 'POST');
    await page.getByRole('button', { name: 'Check now' }).click();
    await answered;
    await expect(refusal(page)).toHaveCount(1);
  }
  expect(await row.innerText()).toBe(before);
  expect(await refusal(page).evaluate((el) => [el.nextElementSibling.localName, !!el.closest('table')])).toEqual(['table', false]);
  await context.close();
});

test('a parent and an admin on a tenant\'s site', async ({ browser, browserName, testDB }, testInfo) => {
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

    // Signing in again leads back to the page.
    await page.getByRole('link', { name: 'Sign in again' }).click();
    await expect(page).toHaveURL(/\/auth\/login/);
    await page.goto(`/auth/magic/${loginToken(testDB, tenant.slug, id)}`);
    await page.locator('button[type="submit"]').first().click();
    await expect(page).toHaveURL(new RegExp(`${address}$`));

    await field.fill(TYPED);
    await context.clearCookies();
    await refused(page, field);
    await backIsHonest(page, field, browserName);
    await context.close();
  }
});
