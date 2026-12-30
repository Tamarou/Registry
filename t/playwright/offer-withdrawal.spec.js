// ABOUTME: Taking back an offer in a browser: from the button on Payments, off sale first and then removed,
// ABOUTME: at the width of a computer and of a phone, and then what the publishing pages say of one that is off sale.
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { contrastFailures, focusFailures, horizontalOverflow } = require('./fixtures/ui-checks');
const { execSql, followMenu, homePage, newTenant, phoneOf, queryJson, signedInState } = require('./journey_helpers');

test.describe.configure({ timeout: 180000 });

test('an admin takes back an offer', { tag: ['@journey:offer-withdrawal', '@journey:offer-publishing'] }, async ({ browser, testDB }, testInfo) => {
  const tenant = await newTenant(browser, testDB);
  tenant.storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
  const db = (sql, ...bind) => queryJson(testDB, tenant.slug, sql, ...bind);

  // An offer of one resource, on sale at $45. A long name must not widen a phone's page.
  const LONG = 'Saturday pottery for beginners with clay, glazes and firing included';
  const run = (sql, ...bind) => execSql(testDB, tenant.slug, sql, ...bind);
  const offer = (name) => {
    run("INSERT INTO resources (name, kind, capacity) VALUES (?, 'finite', 12)", `Places for ${name}`);
    run('INSERT INTO offers (name) VALUES (?)', name);
    run(`INSERT INTO offer_versions (offer_id, version, resource_id, price_cents, units_per_acceptance, per_booking_cap, policies)
         SELECT o.id, 1, r.id, 4500, 1, 1, '{"refund": {"kind": "none"}, "use": {"kind": "none"}, "change": {"kind": "none"}, "expiry": {"kind": "never"}}'
           FROM resources r, offers o WHERE r.name = ? AND o.name = ?`, `Places for ${name}`, name);
    const version = db('SELECT v.id, v.offer_id FROM offer_versions v JOIN offers o ON o.id = v.offer_id WHERE o.name = ?', name)[0];
    run("INSERT INTO offer_version_payment_plans (offer_version_id, id, kind) VALUES (?, 'one_time', 'one_time')", version.id);
    run('UPDATE offer_versions SET published_at = now() WHERE id = ?', version.id);
    return version;
  };
  const state = (id) => db(`SELECT o.removed_at IS NOT NULL AS removed, EXISTS (SELECT 1 FROM offer_versions v WHERE v.offer_id = o.id
      AND v.published_at IS NOT NULL AND v.superseded_at IS NULL) AS on_sale FROM offers o WHERE o.id = ?`, id)[0];
  const is = (id, removed, onSale) => expect(state(id)).toEqual({ removed, on_sale: onSale });

  for (const [size, options] of [['computer', { viewport: { width: 1280, height: 800 } }], ['phone', phoneOf(browser)]]) {
    await test.step(`on a ${size}`, async () => {
      const name = `${LONG}, ${size}`;
      const version = offer(name);
      const context = await browser.newContext({ baseURL: tenant.base, storageState: tenant.storageState, ...options });
      const page = await context.newPage();
      const content = page.locator('#workflow-content');

      const looksRight = async (what) => {
        expect(await horizontalOverflow(page), `${what} is as wide as the window`).toBe(0);
        expect(await contrastFailures(page), `${what} can be read`).toEqual([]);
        expect(await focusFailures(page), `${what} shows where the keyboard is`).toEqual([]);
        await captureScreens(page, `${size}-${what}`, testInfo);
      };
      const toOffer = async (says, what) => {
        await page.goto('/offer-publishing');
        await looksRight('payments');
        const prices = await page.locator('[data-offers] tr > :nth-child(3)').evaluateAll((cells) => cells.map((cell) => cell.getBoundingClientRect().right - cell.closest('section').getBoundingClientRect().right));
        expect(prices.filter((past) => past > 0), 'the price of each offer is in sight').toEqual([]);
        await page.getByRole('button', { name: 'Take back an offer' }).click();
        await expect(page.getByRole('heading', { level: 1 })).toHaveText('Take back an offer');
        await content.getByLabel(`${name}, $45, ${says}`).check();
        await looksRight(what);
        await page.getByRole('button', { name: 'Continue' }).click();
        await expect(page.getByRole('heading', { level: 2, name })).toBeVisible();
      };

      await toOffer('on sale', 'the-list');
      await expect(content).toContainText('Whoever has it keeps what they have.');
      await looksRight('before-off-sale');
      is(version.offer_id, false, true);
      await page.getByRole('button', { name: 'Take it off sale' }).click();
      await expect(page.getByRole('heading', { level: 1 })).toHaveText('Done');
      await expect(content).toContainText(`"${name}" is off sale.`);
      await looksRight('done');
      is(version.offer_id, false, false);

      await page.goBack();
      await expect(content).toContainText('You have done this.');
      await expect(page.getByRole('button', { name: /offer$|off sale/ }), 'Back shows no button').toHaveCount(0);
      await looksRight('after-back');

      await toOffer('off sale', 'the-list-off-sale');
      await looksRight('before-removing');
      await page.getByRole('button', { name: 'Remove this offer' }).click();
      await expect(content).toContainText(`"${name}" was removed.`);
      is(version.offer_id, true, false);
      await page.getByRole('link', { name: 'Go to Payments' }).click();
      await expect(page.getByRole('heading', { level: 1 })).toHaveText('Payments');
      await context.close();
    });
  }

  await test.step('publishing says that an offer is off sale', async () => {
    const version = offer('Resting');
    run('UPDATE offer_versions SET superseded_at = now() WHERE id = ?', version.id);
    const page = await homePage(browser, tenant);
    await followMenu(page, 'Money', 'Payments');
    await page.getByRole('button', { name: 'Publish an offer' }).click();
    await page.locator('input[name="resource_mode"][value="existing"]').check();
    await page.getByRole('button', { name: 'Continue' }).click();
    await page.getByLabel('Places for Resting').check();
    await page.getByLabel('A new version of Resting (off sale)').check();
    await captureScreens(page, 'publishing-the-list', testInfo);
    for (let hops = 0; hops < 10 && !page.url().endsWith('/publish'); hops++) {
      const at = page.url();
      await page.getByRole('button', { name: 'Continue' }).click();
      await page.waitForURL((url) => url.href !== at);
    }
    await expect(page.locator('#workflow-content')).toContainText('Publishing puts it back on sale.');
    expect(await horizontalOverflow(page)).toBe(0);
    await captureScreens(page, 'publishing-the-last-page', testInfo);
    await page.getByRole('button', { name: 'Publish', exact: true }).click();
    await page.waitForURL(/\/complete$/);
    is(version.offer_id, false, true);
    await page.context().close();
  });
});
