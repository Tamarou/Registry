// ABOUTME: The way to the page editor in a browser: the platform's admin and a tenant's find it in the menu of
// ABOUTME: their home, and it says where they are.
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { signedInState, homePage, followMenu, newTenant, platformAdminId } = require('./journey_helpers');

test('an admin finds the pages in the menu', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }, testInfo) => {
  const admin = { base: '' };
  admin.storageState = await signedInState(browser, testDB, 'registry', platformAdminId(testDB), admin.base);
  const page = await homePage(browser, admin);
  await followMenu(page, 'Platform tenant', 'Pages');

  await expect(page).toHaveURL(/\/page-editor$/);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Pages');
  await expect(page.locator('#shell-nav a[aria-current="page"]'), 'the menu marks where they are').toHaveText('Pages');
  await captureScreens(page, 'page-editor/pages', testInfo);
  await page.context().close();
});

test('an admin of a tenant finds the pages in the menu', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }, testInfo) => {
  const tenant = await newTenant(browser, testDB);
  tenant.storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
  const page = await homePage(browser, tenant);
  await followMenu(page, 'Site', 'Pages');

  await expect(page).toHaveURL(`${tenant.base}/page-editor`);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Pages');
  await expect(page.locator('#shell-nav a[aria-current="page"]'), 'the menu marks where they are').toHaveText('Pages');
  await expect(page.locator('[data-page]').first(), 'the pages are theirs to edit').toBeVisible();
  await captureScreens(page, 'page-editor/pages-of-a-tenant', testInfo);
  await page.context().close();
});
