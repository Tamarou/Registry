// ABOUTME: Going back in the page editor on a phone, with JavaScript and without: an admin puts an earlier version back,
// ABOUTME: shows the original pages of the whole site, and returns to their own. A visitor sees each at once.
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { horizontalOverflow } = require('./fixtures/ui-checks');
const { execSql, newTenant, queryJson, seedTenant, signedInState } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 240000 });

const FRONT = 'tenant-storefront/program-listing';
const LIST = '``` program-list\n```\n';
const PHONE = { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true };

// The buttons of the editor that reach out of a window of this width, or whose words reach out of the button. The window is
// not asked: a phone's is made wider by what does not fit.
const tooWide = (page, width) => page.locator('[data-page-editor] :is(button, .btn)').evaluateAll((all, edge) => all.filter((button) => {
  const { left, right } = button.getBoundingClientRect();
  return left < 0 || right > edge || button.scrollWidth > button.clientWidth;
}).map((button) => button.textContent), width);
let tenant;
let storageState;

test.describe('going back', () => {
  test.beforeAll(async ({ browser, testDB }) => {
    tenant = await newTenant(browser, testDB);
    seedTenant(testDB, 'setup_page_editor.pl', tenant.slug);
    storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
  });

  const plant = (testDB, source) => execSql(testDB, tenant.slug,
    'INSERT INTO theme_pages (page, source, base_version, saved_by) VALUES (?, ?, 1, ?)', FRONT, source, tenant.adminId);

  for (const javaScriptEnabled of [true, false]) {
    const how = javaScriptEnabled ? 'with JavaScript' : 'without JavaScript';

    test(`an earlier version is put back ${how}`, { tag: ['@journey:page-editor'] }, async ({ browser, testDB }, testInfo) => {
      execSql(testDB, tenant.slug, 'DELETE FROM theme_pages');
      execSql(testDB, tenant.slug, 'UPDATE theme_settings SET is_own = true');
      const spring = `# Spring ${'x'.repeat(120)}\n\n</pre><b>as text</b> {{tenant.name}}\n\n${LIST}`;
      const fine = `# Spring classes\n\n${LIST}`;
      plant(testDB, spring);
      plant(testDB, fine);
      plant(testDB, `# Summer classes\n\n${LIST}`);

      const context = await browser.newContext({ storageState, javaScriptEnabled, ...PHONE });
      const page = await context.newPage();
      const visitor = await (await browser.newContext(PHONE)).newPage();
      const status = page.locator('[data-page-editor]').getByRole('status');
      const versions = page.locator('[data-revision]');
      const visitorSees = async (words) => {
        await visitor.goto(`${tenant.base}/`);
        await expect(visitor.getByRole('heading', { level: 1 })).toHaveText(words);
      };
      const fits = async (what, title) => {
        await expect(page.getByRole('heading', { level: 1 }), 'the page has come').toHaveText(title);
        expect(await horizontalOverflow(page), `${what}: nothing is wider than the window`).toBeLessThanOrEqual(0);
        for (const width of [320, PHONE.viewport.width]) {
          await page.setViewportSize({ ...PHONE.viewport, width });
          expect(await tooWide(page, width), `${what}, ${width}: every button is inside`).toEqual([]);
        }
      };
      const HISTORY = 'History of "Front page: programs"';
      await visitorSees('Summer classes');

      await page.goto(`${tenant.base}/page-editor`);
      await page.getByRole('link', { name: 'History: Front page: programs' }).tap();
      await expect(versions).toHaveCount(3);
      await expect(versions.first()).toContainText('Visitors see this version now.');
      await fits('the history', HISTORY);
      await captureScreens(page, 'page-editor/history', testInfo);

      // The oldest, as text.
      await versions.nth(2).getByRole('link', { name: 'Look at it' }).tap();
      const text = page.locator('pre[data-version-source]');
      expect(await text.evaluate((node) => node.textContent)).toBe(spring);
      await fits('a version', HISTORY);
      await page.getByRole('link', { name: 'All versions' }).tap();

      await versions.nth(1).getByRole('link', { name: 'Look at it' }).tap();
      await expect(text).toContainText('# Spring classes');
      await captureScreens(page, 'page-editor/history-version', testInfo);
      await page.getByRole('button', { name: 'Put this one back' }).tap();
      await expect(status).toContainText('Version 2 is put back as version 4. Everyone sees this now.');
      await expect(status, 'the focus is on the message').toBeFocused();
      await expect(versions).toHaveCount(4);
      await visitorSees('Spring classes');

      // The original pages, and one's own again.
      await page.getByRole('link', { name: 'All pages' }).tap();
      await fits('the list', 'Pages');
      await page.getByRole('button', { name: 'Show the original pages instead of mine' }).tap();
      await expect(status).toHaveText('Everyone sees the original pages now. Yours are kept.');
      await captureScreens(page, 'page-editor/pages-original', testInfo);
      await visitor.goto(`${tenant.base}/`);
      await expect(visitor.getByText('Spring classes')).toHaveCount(0);

      // Putting back asks now.
      await page.getByRole('link', { name: 'History: Front page: programs' }).tap();
      await page.getByRole('button', { name: 'Put this one back' }).first().tap();
      await expect(page.locator('[data-page-editor]').getByRole('alert')).toHaveText('Tick the box to use your own pages. Nothing is put back yet.');
      await expect(page.getByLabel('Use my own pages.')).not.toBeChecked();
      await fits('the question', HISTORY);
      await captureScreens(page, 'page-editor/history-asks', testInfo);
      await page.getByRole('link', { name: 'All pages' }).tap();

      await page.getByRole('button', { name: 'Show my pages again' }).tap();
      await expect(status).toHaveText('Everyone sees your versions of: Front page: programs.');
      await visitorSees('Spring classes');
      expect(queryJson(testDB, tenant.slug, 'SELECT source FROM theme_pages ORDER BY saved_at').at(-1).source).toBe(fine);
      await visitor.context().close();
      await context.close();
    });
  }
});
