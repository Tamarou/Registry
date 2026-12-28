// ABOUTME: An admin follows the alert of a change whose refund did not go through, to the end of the change.
// ABOUTME: They have Registry try again, or say that they made the refund by hand; the page then says that it is finished.

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { newTenant, seedTenant, loginWithToken } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 120000 });

const tenant = {};
test.use({ baseURL: async ({}, use) => use(tenant.base) });
test.beforeAll(async ({ browser, testDB }) => {
  test.setTimeout(240000);
  await newTenant(browser, testDB, tenant);
});

// The page that the alert names, opened on this server.
const linkIn = (alert) => new URL(alert.match(/Open (https:\S+)/)[1]);

test('an admin goes from the alert to a finished change', { tag: ['@journey:entitlement-decision'] }, async ({ registryPage: page, testDB }, testInfo) => {
  const seeded = seedTenant(testDB, 'setup_stopped_change.pl', tenant.slug);
  await loginWithToken(page, seeded.admin_token);
  const link = linkIn(seeded.alert);
  expect(link.hostname.split('.')[0], "the alert leads to the tenant's own address").toBe(tenant.slug);

  await page.goto(link.pathname + link.search);
  const content = page.locator('#workflow-content');
  await expect(content).toContainText(seeded.person);
  await expect(content).toContainText('A refund of $30.00');
  await expect(page.getByRole('button', { name: 'Try again' })).toBeVisible();
  await captureScreens(page, 'entitlement-decision/stopped-change', testInfo);

  // Stripe cannot be asked here, so the admin has to be sure.
  await page.getByRole('button', { name: 'I refunded it by hand' }).click();
  await expect(content).toContainText('I am sure that the family has this money back');
  await expect(page.getByRole('alert')).toContainText('tick the box');
  await page.getByLabel('I am sure').check();
  await page.getByRole('button', { name: 'I refunded it by hand' }).click();
  await expect(content).toContainText('The refund is recorded');

  expect(seedTenant(testDB, 'setup_stopped_change.pl', tenant.slug, 'drive', seeded.run_id).finished).toBe(1);
  await page.goto(link.pathname + link.search);
  await expect(content).toContainText('This change is finished');
  await expect(content.getByRole('button')).toHaveCount(0);
});

test('Try again says that Registry is at it', { tag: ['@journey:entitlement-decision'] }, async ({ registryPage: page, testDB }) => {
  const seeded = seedTenant(testDB, 'setup_stopped_change.pl', tenant.slug);
  await loginWithToken(page, seeded.admin_token);
  const link = linkIn(seeded.alert);
  await page.goto(link.pathname + link.search);
  await page.getByRole('button', { name: 'Try again' }).click();
  await expect(page.locator('#workflow-content')).toContainText('Registry is trying again');
});
