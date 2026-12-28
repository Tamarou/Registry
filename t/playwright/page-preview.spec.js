// ABOUTME: The preview beside the editor's text box in a browser: its styles load, no script runs, and nothing in it sends or leads anywhere.
// ABOUTME: With JavaScript and without, after the sign-in ended, and words that were only previewed are not left without a question.
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { horizontalOverflow } = require('./fixtures/ui-checks');
const { newTenant, phoneOf, queryJson, seedTenant, signedInState } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 240000 });

const FRONT = 'tenant-storefront/program-listing';
const ADDRESS = `/page-editor?page=${encodeURIComponent(FRONT)}`;
const WORDS = 'Only previewed so far';
const TEXT = `# ${WORDS}\n\n\`\`\` family-home\n\`\`\`\n\n[a link](/classes) and [another](https://example.com/)\n\n\`\`\` program-list\n\`\`\`\n`;
const ROLES = ['Visitor', 'Parent', 'Student', 'Staff member', 'Admin'];
let tenant;
let storageState;

test.describe('the preview of a page', () => {
  test.beforeAll(async ({ browser, testDB }) => {
    tenant = await newTenant(browser, testDB);
    seedTenant(testDB, 'setup_nancy_storefront_data.pl', tenant.slug);
    storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);

    // A logo, so that a page has a picture.
    const context = await browser.newContext({ storageState });
    const page = await context.newPage();
    await page.goto(`${tenant.base}/admin/brand`);
    await page.locator('input[name=logo]').setInputFiles({
      name: 'logo.svg', mimeType: 'image/svg+xml',
      buffer: Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><circle cx="20" cy="20" r="20"/></svg>'),
    });
    await page.locator('main form').getByRole('button', { name: /save/i }).click();
    await expect(page.locator('body')).toContainText('Brand saved.');
    await context.close();
  });

  // Google's fonts are not asked here: a stylesheet of the test's own names a font there, as theirs does.
  const withFonts = async (context) => {
    await context.route('https://fonts.googleapis.com/**', (route) => route.fulfill({
      contentType: 'text/css', headers: { 'Access-Control-Allow-Origin': '*' },
      body: '@font-face { font-family: "Alegreya Sans"; src: url(https://fonts.gstatic.com/made.woff2) format("woff2"); } @font-face { font-family: "Chelsea Market"; src: url(https://fonts.gstatic.com/made.woff2) format("woff2"); }',
    }));
    await context.route('https://fonts.gstatic.com/**', (route) => route.fulfill({
      contentType: 'font/woff2', headers: { 'Access-Control-Allow-Origin': '*' }, body: 'none',
    }));
  };
  const editor = async (browser, options = {}) => {
    const context = await browser.newContext({ storageState, viewport: { width: 1280, height: 900 }, ...options });
    await withFonts(context);
    const page = await context.newPage();
    await page.goto(`${tenant.base}${ADDRESS}`);
    return page;
  };
  const box = (page) => page.getByLabel(/^(The text of the page|Your text, which is not saved)$/);
  const frame = (page) => page.frameLocator('iframe[name=preview]');
  const heading = (page) => frame(page).getByRole('heading', { level: 1 });
  const preview = async (page, role = 'Visitor') => {
    await page.getByLabel('See it as').selectOption({ label: role });
    const answer = page.waitForResponse((response) => response.url().endsWith('/page-editor/preview'));
    await page.getByRole('button', { name: 'Preview', exact: true }).click();
    return answer;
  };
  const runs = (testDB) => queryJson(testDB, tenant.slug, 'SELECT count(*)::int AS n FROM workflow_runs')[0].n;

  test('a preview loads its styles and runs no script', { tag: ['@journey:page-editor'] }, async ({ browser }, testInfo) => {
    const page = await editor(browser);
    const blocked = [];
    page.on('console', (message) => { if (/Content Security Policy/.test(message.text())) blocked.push(message.text()); });
    await box(page).fill(TEXT);
    const answer = await preview(page, 'Parent');
    expect(answer.status()).toBe(200);
    await expect(heading(page)).toHaveText(WORDS);
    await expect(frame(page).locator('[data-home-panel]')).toHaveCount(5);
    await page.waitForLoadState('networkidle');

    // The stylesheets and the picture.
    const styled = await frame(page).locator('.shell-bar').evaluate((bar) => {
      const root = getComputedStyle(document.documentElement);
      return { bar: getComputedStyle(bar).display, primary: root.getPropertyValue('--color-primary').trim(), sheets: document.styleSheets.length };
    });
    expect(styled.bar, 'the bar is laid out by app.css').toBe('flex');
    expect(styled.primary, 'theme.css is there').not.toBe('');
    expect(styled.sheets).toBeGreaterThanOrEqual(3);
    expect(blocked, 'the policy lets everything through that the page asks for').toEqual([]);
    expect(await frame(page).locator('[data-brand] img').evaluate((img) => img.complete && img.naturalWidth), 'the picture is there').toBeGreaterThan(0);

    // theme.js would write the theme on <html>, and nav-sheet.js would show the Menu button.
    await expect(frame(page).locator('html')).not.toHaveAttribute('data-theme');
    await expect(frame(page).locator('.shell-menu-button')).toBeHidden();
    expect(await frame(page).locator('html').evaluate(() => typeof window.htmx)).toBe('undefined');
    await captureScreens(page, 'page-editor/preview', testInfo);

    for (const role of ROLES) {
      await preview(page, role);
      await expect(heading(page), role).toHaveText(WORDS);
      await expect(frame(page).getByRole('link', { name: 'Sign in' })).toHaveCount(0);    // without an address it is no link
      await expect(frame(page).locator('.shell-link', { hasText: 'Sign in' })).toHaveCount(role === 'Visitor' ? 1 : 0);
    }

    // Mistakes are told above the box, which stays in sight, and there is no old page in the frame.
    await box(page).fill(`# ${WORDS} {{no.such}}\n`);
    await preview(page);
    const told = page.locator('[data-page-editor]').getByRole('alert');
    await expect(told).toContainText('Line 1, "# Only previewed so far {{no.such}}"');
    await expect(told).toBeFocused();
    await expect(told).toBeInViewport({ ratio: 1 });
    await expect(box(page)).toBeInViewport({ ratio: 0.8 });
    await expect(page.locator('iframe[name=preview]')).toBeHidden();
    await captureScreens(page, 'page-editor/preview-mistake', testInfo);
    await box(page).fill(TEXT);
    await preview(page);
    await expect(heading(page)).toHaveText(WORDS);
    await expect(told, 'what is mended is told no more').toHaveCount(0);

    // When the script gets no answer, the browser asks by itself.
    await box(page).fill(TEXT.replace(WORDS, 'Asked again'));
    let refused = 0;
    await page.route('**/page-editor/preview', (route) => (route.request().resourceType() === 'fetch' && ++refused ? route.abort() : route.continue()));
    await page.getByRole('button', { name: 'Preview', exact: true }).click();
    await expect(heading(page)).toHaveText('Asked again');
    expect(refused).toBe(1);
    await page.context().close();
  });

  test('a click sends nothing and adds nothing', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }) => {
    for (const role of ['Admin', 'Parent', 'Visitor']) {
      const page = await editor(browser);

      // What no page may hold is put into the answer on its way, whose headers stay Registry's.
      await page.route('**/page-editor/preview', async (route) => {
        const response = await route.fetch();
        const planted = '<div id="planted" hx-get="/planted" hx-trigger="load">asks</div><button id="asks" hx-get="/planted">asks</button>'
          + '<form action="/planted"><input name="planted" aria-label="planted"><button>send</button></form>'
          + '<form action="/planted" method="post" target="_top"><button>send to the top</button></form>';
        const body = (await response.text()).replace('<head>', '<head><meta http-equiv="refresh" content="1;url=/planted">').replace('</main>', `${planted}</main>`);
        await route.fulfill({ response, body });
      });
      await box(page).fill(TEXT);
      await preview(page, role);
      await expect(heading(page)).toHaveText(WORDS);
      await expect(frame(page).locator('#planted')).toBeVisible();
      await page.waitForLoadState('networkidle');
      const before = runs(testDB);
      const asked = [];
      const opened = [];
      page.context().on('request', (request) => asked.push(request.url()));
      page.context().on('page', (other) => opened.push(other.url()));

      const things = frame(page).locator('a, button, summary, label, area');
      const clicked = [];
      for (let i = 0, many = await things.count(); i < many; i++) {
        const thing = things.nth(i);
        if (!(await thing.isVisible())) continue;
        clicked.push(`${await thing.evaluate((node) => node.localName)} ${(await thing.innerText()).trim()}`);

        // An open menu may cover what comes after it. While it is tried, the page around the frame may be scrolled away from it.
        await thing.click({ timeout: 2000 }).catch(async () => {
          await page.locator('iframe[name=preview]').evaluate((node) => node.scrollIntoView({ block: 'end' }));
          await thing.click({ force: true });
        });
      }
      expect(clicked.filter((what) => /^a /.test(what)).length, `${role}: the links were pressed`).toBeGreaterThan(role === 'Visitor' ? 3 : 4);
      expect(clicked, 'the way to register among them').toContain('a Register');
      if (role === 'Admin') expect(clicked.filter((what) => /^summary /.test(what)).length, 'and the headings of the menu').toBeGreaterThan(0);
      const field = frame(page).getByLabel('planted');
      await field.fill('typed');
      await field.press('Enter');
      const list = frame(page).locator('select').first();
      if (await list.count() && await list.isVisible()) await list.selectOption({ index: 1 });

      // As long as the page would have waited before it went elsewhere.
      await page.waitForTimeout(1500);
      expect(asked, `${role}: nothing was asked for`).toEqual([]);
      expect(opened, 'no window was opened').toEqual([]);
      expect(runs(testDB), 'and no run was started').toBe(before);
      await expect(heading(page), 'the preview is still there').toHaveText(WORDS);
      await expect(box(page), 'and so is the text').toHaveValue(TEXT);
      await page.context().close();
    }
  });

  test('it works without JavaScript', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }) => {
    const page = await editor(browser, { ...phoneOf(browser), javaScriptEnabled: false });
    const before = runs(testDB);
    await box(page).fill(TEXT);
    for (const role of ROLES) {
      expect((await preview(page, role)).status()).toBe(200);
      await expect(heading(page), role).toHaveText(WORDS);
      await expect(frame(page).locator('[data-home-panel]')).toHaveCount({ Parent: 5, Student: 2 }[role] ?? 0);
    }
    await expect(page, 'the editor stays where it is').toHaveURL(`${tenant.base}${ADDRESS}`);
    await expect(box(page), 'with the text in its box').toHaveValue(TEXT);
    await expect(page.getByText('Nobody else sees this yet. The people in it are invented. It is always shown in light colours. It is narrower than the page, so menus may look as they do on a phone.')).toBeVisible();
    expect(await horizontalOverflow(page), 'nothing is wider than a phone').toBeLessThanOrEqual(0);
    expect(runs(testDB)).toBe(before);
    expect(queryJson(testDB, tenant.slug, 'SELECT id FROM theme_pages')).toEqual([]);
    await page.context().close();
  });

  test('the bar does not cover what was pressed', { tag: ['@journey:page-editor'] }, async ({ browser }) => {
    for (const size of [phoneOf(browser), { viewport: { width: 390, height: 600 } }, { viewport: { width: 800, height: 700 } }, { viewport: { width: 1280, height: 720 } }, { viewport: { width: 1280, height: 900 } }]) {
      const page = await editor(browser, size);
      const what = `${size.viewport.width} by ${size.viewport.height}`;
      await box(page).fill(TEXT);
      const covered = () => page.evaluate(() => {
        const bar = document.querySelector('.shell-bar').getBoundingClientRect().bottom;
        return [...document.querySelectorAll('label[for=as], #as, button[formtarget=preview]')].map((node) => {
          const { top, bottom } = node.getBoundingClientRect();
          return top >= bar && bottom <= window.innerHeight ? '' : `${node.textContent.trim().slice(0, 10)}: ${top} to ${bottom}, below a bar of ${bar}`;
        }).filter(Boolean);
      });
      // The button is at the lower edge of the window, then at the upper one.
      for (const block of ['end', 'start']) {
        await page.evaluate((edge) => {
          const button = document.querySelector('button[formtarget=preview]');
          button.scrollIntoView({ block: edge });
          if (edge === 'start') window.scrollBy(0, -document.querySelector('.shell-bar').offsetHeight);
        }, block);
        await preview(page);
        await expect(heading(page)).toHaveText(WORDS);
        expect(await covered(), `${what}, from the ${block}`).toEqual([]);
        await expect(page.locator('iframe[name=preview]'), 'and the frame is in sight').toBeInViewport({ ratio: 0.5 });
      }
      await page.context().close();
    }
  });

  test('there is no frame before there is a preview', { tag: ['@journey:page-editor'] }, async ({ browser }) => {
    for (const javaScriptEnabled of [true, false]) {
      const page = await editor(browser, { javaScriptEnabled });
      const shown = page.locator('iframe[name=preview]');
      await expect(shown).toBeHidden();

      // What is typed and chosen shows none.
      await box(page).fill(TEXT);
      await page.getByLabel('See it as').selectOption('Parent');
      await page.getByRole('button', { name: 'Preview', exact: true }).focus();
      await expect(shown).toBeHidden();
      await page.keyboard.press('Enter');
      await expect(heading(page)).toHaveText(WORDS);
      await expect(shown).toBeVisible();
      await page.context().close();
    }
  });

  test('Sign in stays on one line beside a long name', async ({ browser }) => {
    const page = await (await browser.newContext(phoneOf(browser))).newPage();
    await page.goto(`${tenant.base}/`);
    const link = page.locator('.shell-bar > .shell-link');
    const lines = () => link.evaluate((node) => {
      const words = document.createRange();
      words.selectNodeContents(node);
      return words.getClientRects().length;
    });
    await page.locator('.brand-name').evaluate((name) => { name.textContent = 'A very long name of a place to learn pottery'; });
    expect(await lines()).toBe(1);
    expect(await horizontalOverflow(page), 'and the bar is no wider than the phone').toBeLessThanOrEqual(0);
    await page.context().close();
  });

  test('the text stays when the sign-in ended', { tag: ['@journey:page-editor'] }, async ({ browser }) => {
    for (const javaScriptEnabled of [true, false]) {
      const page = await editor(browser, { javaScriptEnabled });
      page.on('dialog', (dialog) => dialog.accept());
      await box(page).fill(TEXT);
      await page.context().clearCookies();
      expect((await preview(page)).status()).toBe(403);
      await expect(frame(page).getByRole('alert')).toHaveText('You were signed out. Your text is still in the box. Press Save: nothing is saved, and you get your text to copy and a link to sign in.');
      await expect(box(page)).toHaveValue(TEXT);
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await expect(page.getByRole('heading', { level: 1 })).toHaveText('Nothing was saved');
      await expect(page.getByLabel('Your text, which is not saved'), 'Save gives the text back').toHaveValue(TEXT);
      await page.context().close();
    }
  });

  test('a preview does not count as a save', { tag: ['@journey:page-editor'] }, async ({ browser }) => {
    const page = await editor(browser);
    const asked = [];
    let leave = false;
    page.on('dialog', async (dialog) => {
      asked.push(dialog.type());
      if (leave) await dialog.accept(); else await dialog.dismiss();
    });
    await box(page).fill(TEXT);
    await preview(page);
    await expect(heading(page)).toHaveText(WORDS);
    expect(asked, 'a preview leaves nothing, so nothing is asked').toEqual([]);

    await page.locator('header [data-brand]').click();
    await expect.poll(() => asked, 'the words are not left without a question').toEqual(['beforeunload']);
    await expect(box(page)).toHaveValue(TEXT);

    // Save after a preview still leaves without one.
    await page.getByLabel('Use my own pages.').check();
    await preview(page, 'Parent');
    await expect(frame(page).locator('[data-home-panel]')).toHaveCount(5);
    await page.getByRole('button', { name: 'Save', exact: true }).click();
    await expect(page.locator('[data-page-editor]').getByRole('status')).toContainText('Saved.');
    expect(asked).toEqual(['beforeunload']);
    leave = true;
    await page.context().close();
  });
});
