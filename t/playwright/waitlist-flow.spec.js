// ABOUTME: End-to-end browser tests for a waitlist offer: the freed seat is held, the payer opens its checkout, nobody else can.
// ABOUTME: The offer is a session-checkout run made for the payer; the waitlist page lets them accept it, decline it, or follow it.

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { newTenant, seedTenant, loginWithToken } = require('./journey_helpers');

// Run tests serially to share a single test database instance.
test.describe.configure({ mode: 'serial', timeout: 120000 });

// A tenant signed up through the funnel; every page is opened on its host.
const tenant = {};
test.use({ baseURL: async ({}, use) => use(tenant.base) });
test.beforeAll(async ({ browser, testDB }) => {
  test.setTimeout(240000);
  await newTenant(browser, testDB, tenant);
});

// Seeds a full queue session, its seat freed and offered to a waiting child.
const seedOffer = (testDB) => seedTenant(testDB, 'setup_waitlist_test_data.pl', tenant.slug);

test.describe('Open a waitlist offer', () => {
  test('the payer sees the held place and the offered line in the cart', async ({ registryPage, testDB }, testInfo) => {
    const data = seedOffer(testDB);
    await loginWithToken(registryPage, data.payer_token);

    await registryPage.goto(`/session-checkout/${data.run_id}/cart`);
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText(data.session_name);
    await expect(registryPage.locator('body')).toContainText(data.child_name);
    // The held place and when it ends, in the location's zone.
    await expect(registryPage.locator('body')).toContainText(/has a place held in .* until .*\(America\/New_York\)/);
    // The offered line is already in the cart at the price on offer, ready to check out.
    await expect(registryPage.locator('body')).toContainText('In your cart');
    await expect(registryPage.locator('body')).toContainText('$300.00');
    // The offered session itself reads as in the cart, not full (other seeded sessions in the tenant may be full).
    // The cart names a session with its days.
    const offered = registryPage.locator('h3', { hasText: data.session_name }).locator('+ p');
    await expect(registryPage.locator('h3', { hasText: data.session_name })).toHaveText(/, \d{4}-\d\d-\d\d( to \d{4}-\d\d-\d\d)?$/);
    await expect(offered).toHaveText('In your cart.');
    await expect(registryPage.locator('button:has-text("Continue")')).toBeVisible();
    await captureScreens(registryPage, 'session-checkout/cart-waitlist-offer', testInfo);
  });
});

test.describe('Open someone else\'s waitlist offer', () => {
  test('another signed-in parent gets a 404', async ({ registryPage, testDB }, testInfo) => {
    const data = seedOffer(testDB);
    await loginWithToken(registryPage, data.stranger_token);

    const response = await registryPage.goto(`/session-checkout/${data.run_id}/cart`);
    expect(response.status()).toBe(404);
    await captureScreens(registryPage, 'session-checkout/offer-cart-not-found-404', testInfo);
    await expect(registryPage.locator('body')).not.toContainText(data.child_name);
  });
});

test.describe('Accept or decline a waitlist offer', () => {
  test('the offer page shows both choices, and accept goes to the offer cart', { tag: ['@route:waitlist_show'] }, async ({ registryPage, testDB }, testInfo) => {
    const data = seedOffer(testDB);
    await loginWithToken(registryPage, data.payer_token);
    await registryPage.goto(`/waitlist/${data.waitlist_id}`);
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText(data.session_name);
    await expect(registryPage.locator('body')).toContainText(data.child_name);
    await expect(registryPage.locator('body')).toContainText(/\(America\/New_York\)/);
    await expect(registryPage.locator('button:has-text("Decline")')).toBeVisible();
    await captureScreens(registryPage, 'waitlist/offer', testInfo);

    await registryPage.click('button:has-text("Accept")');
    await registryPage.waitForLoadState('networkidle');
    expect(registryPage.url()).toContain(`/session-checkout/${data.run_id}/cart`);
    await expect(registryPage.locator('body')).toContainText('In your cart');
  });

  test('decline gives the place up and says so', async ({ registryPage, testDB }, testInfo) => {
    const data = seedOffer(testDB);
    await loginWithToken(registryPage, data.payer_token);
    await registryPage.goto(`/waitlist/${data.waitlist_id}`);
    await registryPage.waitForLoadState('networkidle');

    await registryPage.click('button:has-text("Decline")');
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText('You have declined the offer');
    await captureScreens(registryPage, 'waitlist/offer-declined', testInfo);
    // The entry has left the queue: the status page no longer lists the child.
    await registryPage.goto('/waitlist/status');
    await captureScreens(registryPage, 'waitlist/status', testInfo);
    await expect(registryPage.locator('body')).not.toContainText(data.child_name);
  });

  test('another signed-in parent gets a 404 for the entry', async ({ registryPage, testDB }, testInfo) => {
    const data = seedOffer(testDB);
    await loginWithToken(registryPage, data.stranger_token);
    const response = await registryPage.goto(`/waitlist/${data.waitlist_id}`);
    expect(response.status()).toBe(404);
    await captureScreens(registryPage, 'waitlist/entry-not-found-404', testInfo);
    await expect(registryPage.locator('body')).not.toContainText(data.child_name);
  });
});
