// ABOUTME: The page editor in a browser, on the platform host, which alone has it: the platform's admin
// ABOUTME: finds it in the menu of their home, and it says where they are.
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { signedInState, homePage, followMenu, platformAdminId } = require('./journey_helpers');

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
