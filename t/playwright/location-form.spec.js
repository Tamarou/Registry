// ABOUTME: The location form in a browser: refused twice, it keeps everything typed, with JavaScript and without,
// ABOUTME: and a new location is not sent before a time zone is chosen.
const { test, expect } = require('./fixtures/base');
const { execSql, newTenant, queryJson, signedInState } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 180000 });

const CAPACITY = 'Capacity must be a positive integer';
let tenant;
let storageState;

test.describe('the location form', () => {
  test.beforeAll(async ({ browser, testDB }) => {
    tenant = await newTenant(browser, testDB);
    storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
  });

  // The form of a new location, or of the one with this name, opened by the admin as a person does.
  const openForm = async (browser, name, options = {}) => {
    const context = await browser.newContext({ storageState, ...options });
    const page = await context.newPage();
    await page.goto(`${tenant.base}/location-management`);
    const list = name
      ? page.getByRole('listitem').filter({ hasText: name }).getByRole('button', { name: 'Edit' })
      : page.getByRole('button', { name: 'Create New Location' });
    await list.click();
    await expect(page).toHaveURL(/\/location-details$/);
    await expect(page.getByRole('heading', { level: 1 })).toHaveText(name ? 'Edit Location' : 'New Location');
    return page;
  };
  const field = (page, label) => page.locator('#workflow-content').getByLabel(label, { exact: true });
  const send = (page) => page.getByRole('button', { name: 'Continue' }).click();

  for (const javaScriptEnabled of [true, false]) {
    const how = javaScriptEnabled ? 'with JavaScript' : 'without JavaScript';

    test(`refused twice, it keeps everything typed, ${how}`, { tag: ['@journey:location-management'] }, async ({ browser, testDB }) => {
      const before = `Hall ${how}`;
      const after = `Kiln & <b>"Main"</b> ${how}`;
      execSql(testDB, tenant.slug, `INSERT INTO locations (name, slug, time_zone, capacity, address_info) VALUES (?, ?, 'America/Chicago', 20,
        '{"street_address":"100 River Rd","unit":"2B","city":"Orlando","state":"FL","postal_code":"32819","country":"US"}')`,
      before, `hall-${javaScriptEnabled}`);
      const stored = (name) => queryJson(testDB, tenant.slug, 'SELECT time_zone, capacity, address_info FROM locations WHERE name = ?', name);

      const page = await openForm(browser, before, { javaScriptEnabled });
      await field(page, 'City').fill('');
      await field(page, 'Name').fill(after);
      await field(page, 'Capacity').fill('1e2');

      const typed = {
        Name: after, 'Time zone': 'America/Chicago', Street: '100 River Rd', City: '', State: 'FL', 'Postal code': '32819', Capacity: '1e2',
      };
      for (const time of ['first', 'second']) {
        // A number field takes 1e2, so the browser sends it. The answer is a page of its own, not the one that is there.
        const [answer] = await Promise.all([
          page.waitForResponse((response) => response.request().method() === 'POST'),
          send(page),
        ]);
        expect(answer.status(), `the ${time} time, it is sent and answered`).toBe(200);
        await page.waitForLoadState('load');
        await expect(page.getByRole('alert')).toHaveText(CAPACITY);
        const capacity = field(page, 'Capacity');
        await expect(capacity).toHaveAttribute('aria-invalid', 'true');
        await expect(capacity).toHaveAccessibleDescription(CAPACITY);
        for (const [label, value] of Object.entries(typed)) {
          await expect(field(page, label), `the ${time} time, ${label} is as typed`).toHaveValue(value);
        }
      }
      expect(stored(before), 'nothing is stored yet').toHaveLength(1);

      await field(page, 'Capacity').fill('100');
      await send(page);
      await expect(page).toHaveURL(/\/select-contact$/);
      await page.locator('select[name="contact_id"]').selectOption(tenant.adminId);
      await page.locator('#workflow-content button[type="submit"]').click();
      await expect(page).toHaveURL(/\/complete$/);
      expect(stored(after), 'saved, with the unit and the country that the form does not show').toEqual([{
        time_zone: 'America/Chicago',
        capacity: 100,
        address_info: { street_address: '100 River Rd', unit: '2B', state: 'FL', postal_code: '32819', country: 'US' },
      }]);
      expect(stored(before)).toHaveLength(0);
      await page.context().close();
    });
  }

  test('a new location is not sent while no time zone is chosen', { tag: ['@journey:location-management'] }, async ({ browser }) => {
    const page = await openForm(browser);
    const sent = [];
    page.on('request', (request) => { if (request.method() === 'POST') sent.push(request.url()); });
    const zone = field(page, 'Time zone');
    await expect(zone).toHaveValue('');
    await expect(zone.locator('option:checked')).toHaveText('Choose one');

    await field(page, 'Name').fill('Boat House');
    await send(page);
    await expect(zone, 'the browser asks for it').toBeFocused();
    expect(await zone.evaluate((select) => select.validity.valueMissing)).toBe(true);
    expect(sent, 'nothing is sent').toEqual([]);

    await zone.selectOption('America/Denver');
    await send(page);
    await expect(page).toHaveURL(/\/select-contact$/);
    expect(sent, 'with one chosen it is').toHaveLength(1);
    await page.context().close();
  });

  for (const width of [1280, 390]) {
    test(`every step of the progress bar is in view at ${width}`, { tag: ['@journey:location-management'] }, async ({ browser }) => {
      const page = await openForm(browser, undefined, { viewport: { width, height: 900 } });
      const outside = await page.locator('workflow-progress').evaluate((bar) => {
        const box = bar.shadowRoot.querySelector('.progress-container').getBoundingClientRect();
        const steps = [...bar.shadowRoot.querySelectorAll('.step')];
        return { steps: steps.length, cut: steps.map((step) => step.getBoundingClientRect())
          .filter((step) => step.left < box.left || step.right > box.right || step.bottom > box.bottom).length };
      });
      expect(outside).toEqual({ steps: 4, cut: 0 });
      expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width);
      await page.context().close();
    });
  }

  test('the menu and the last page lead back to the list', { tag: ['@journey:location-management'] }, async ({ browser, testDB }) => {
    execSql(testDB, tenant.slug, `INSERT INTO locations (name, slug, time_zone, address_info) VALUES ('Loft', 'loft', 'America/Chicago', '{}')`);
    const page = await openForm(browser);
    await page.goBack();
    await page.getByRole('listitem').filter({ hasText: 'Loft' }).getByRole('button', { name: 'Edit' }).click();
    await expect(field(page, 'Name'), 'the form shows the one that was chosen').toHaveValue('Loft');
    await field(page, 'City').fill('Tampa');
    await send(page);
    await page.locator('select[name="contact_id"]').selectOption(tenant.adminId);
    await page.locator('#workflow-content button[type="submit"]').click();
    await page.getByRole('link', { name: 'Back to locations' }).click();
    await expect(page.getByRole('listitem').filter({ hasText: 'Loft' })).toContainText('Tampa');
    expect(queryJson(testDB, tenant.slug, "SELECT name FROM locations WHERE name LIKE 'Loft%'")).toHaveLength(1);
    await page.getByRole('button', { name: 'Create New Location' }).click();
    await page.goto(`${tenant.base}/location-management`);
    await expect(page.getByRole('button', { name: 'Create New Location' })).toBeVisible();
    await page.context().close();
  });
});
