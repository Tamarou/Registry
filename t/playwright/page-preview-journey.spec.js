// ABOUTME: An admin's way through a preview, as docs/guides/editing-pages.md tells it: type, preview, mend, save, see it as a visitor, go back.
// ABOUTME: With JavaScript, and without it on a phone, typing the guide's own first example and its own mistake.
const fs = require('fs');
const path = require('path');
const { test, expect } = require('./fixtures/base');
const { horizontalOverflow } = require('./fixtures/ui-checks');
const { followMenu, newTenant, phoneOf, queryJson, seedTenant, signedInState } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 240000 });

// The guide's first example, and the page with a mistake as it stands under the words that the screen says of it.
const GUIDE = fs.readFileSync(path.join(__dirname, '../../docs/guides/editing-pages.md'), 'utf8');
const [, SENTENCE] = GUIDE.match(/^<!-- page: \S+ -->\n````markdown\n([^]*?)^````$/m);
const [, TOLD, WRONG] = GUIDE.match(/^> (Line 1, .*)\n\n<!-- page: \S+ error: \w+ -->\n````markdown\n(# .*)\n/m);
const WORDS = SENTENCE.match(/^\w.*$/m)[0];

let tenant;
let storageState;
let program;

test.describe('the preview on the way to a save', () => {
  test.beforeAll(async ({ browser, testDB }) => {
    tenant = await newTenant(browser, testDB);
    program = seedTenant(testDB, 'setup_nancy_storefront_data.pl', tenant.slug).program_name;
    storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
  });

  for (const javaScriptEnabled of [true, false]) {
    const how = javaScriptEnabled ? 'with JavaScript' : 'without JavaScript';

    test(`an admin previews and saves and goes back ${how}`, { tag: ['@journey:page-editor'] }, async ({ browser, testDB }) => {
      const page = await (await browser.newContext({ storageState, javaScriptEnabled, ...(javaScriptEnabled ? {} : phoneOf(browser)) })).newPage();
      const box = page.getByLabel('The text of the page');
      const frame = page.frameLocator('iframe[name=preview]');
      const status = page.locator('[data-page-editor]').getByRole('status');
      const press = (name) => page.getByRole('button', { name, exact: true }).click();
      const preview = async (role) => {
        await page.getByLabel('See it as').selectOption({ label: role });
        const answer = page.waitForResponse((response) => response.url().endsWith('/page-editor/preview'));
        await press('Preview');
        expect((await answer).status(), role).toBe(200);
      };
      const versions = () => queryJson(testDB, tenant.slug, 'SELECT id FROM theme_pages').length;
      const before = versions();

      // No script runs in the frame, so a visitor whose browser runs none sees the same words.
      const visitor = await (await browser.newContext({ javaScriptEnabled: false })).newPage();
      const visitorSees = async () => {
        await visitor.goto(`${tenant.base}/`);
        await expect(visitor.locator('program-list')).toContainText(program);
        return visitor.locator('main').innerText();
      };
      const original = await visitorSees();
      expect(original).not.toContain(WORDS);

      // From the menu to the front page, and the guide's first example into the box.
      await page.goto(`${tenant.base}/admin-dashboard`);
      await followMenu(page, 'Site', 'Pages');
      await page.getByRole('link', { name: 'Edit: Front page: programs' }).click();
      await box.fill(SENTENCE);

      await preview('Visitor');
      await expect(frame.getByText(WORDS)).toBeVisible();
      await expect(frame.locator('program-list')).toContainText(program);
      await expect(frame.locator('[data-home-panel]')).toHaveCount(0);
      await preview('Parent');
      await expect(frame.locator('[data-home-panel]')).toHaveCount(5);
      await expect(frame.getByText(WORDS)).toBeVisible();

      // A mistake is told above the box, and in the frame without JavaScript, in the guide's words, and is mended in the box.
      await box.fill(`${WRONG}\n\n${SENTENCE}`);
      await preview('Visitor');
      const alert = (javaScriptEnabled ? page.locator('[data-page-editor]') : frame).getByRole('alert');
      await expect(alert).toContainText('There is no preview yet.');
      await expect(alert).toContainText(TOLD.replace(/`/g, ''));
      const mended = `${WRONG.replace('tenant.nam}}', 'tenant.name}}')}\n\n${SENTENCE}`;
      await box.fill(mended);
      await preview('Visitor');
      await expect(frame.getByRole('heading', { level: 1 })).toHaveText(/^Spring classes at \S/);
      const previewed = await frame.locator('main').innerText();
      expect(previewed).toContain(WORDS);
      expect(await horizontalOverflow(page), 'nothing is wider than the window').toBeLessThanOrEqual(0);

      // So far nobody has seen any of it.
      expect(await visitorSees(), 'a visitor sees the original page').toBe(original);
      expect(versions(), 'and nothing is stored').toBe(before);

      await page.getByLabel('Use my own pages.').check();
      await press('Save');
      await expect(status).toContainText('Saved. Everyone sees this now.');
      expect(await visitorSees(), 'a visitor sees what was previewed').toBe(previewed);
      expect(versions()).toBe(before + 1);

      // Back to the original page, and the question before the first save is asked again for the next one.
      await page.getByRole('link', { name: 'History', exact: true }).click();
      await press('Go back to the original page');
      await expect(status).toContainText('The original page is back. Everyone sees this now.');
      expect(await visitorSees(), 'the page is as it was').toBe(original);
      await page.getByRole('link', { name: 'All pages' }).click();
      await press('Show the original pages instead of mine');
      await expect(status).toContainText('Everyone sees the original pages now.');

      await visitor.context().close();
      await page.context().close();
    });
  }
});
