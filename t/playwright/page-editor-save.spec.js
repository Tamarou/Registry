// ABOUTME: Editing a page in a browser: an admin breaks it, mends it and saves it, with JavaScript and without, and a visitor sees it.
// ABOUTME: Words that are not saved are not left without a question, and a long page is edited on a phone.
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { horizontalOverflow } = require('./fixtures/ui-checks');
const { execSql, newTenant, phoneOf, queryJson, signedInState } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 240000 });

const FRONT = 'tenant-storefront/program-listing';
const LIST = '``` program-list\n```\n';
const ADDRESS = `/page-editor?page=${encodeURIComponent(FRONT)}`;
let tenant;
let storageState;

test.describe('editing a page', () => {
  test.beforeAll(async ({ browser, testDB }) => {
    tenant = await newTenant(browser, testDB);
    storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
  });

  // The tenant has no page of its own yet, or shows its own.
  const startAgain = (testDB, isOwn) => {
    execSql(testDB, tenant.slug, 'DELETE FROM theme_pages');
    execSql(testDB, tenant.slug, `UPDATE theme_settings SET is_own = ${isOwn}`);
  };
  const stored = (testDB) => queryJson(testDB, tenant.slug, 'SELECT id, source FROM theme_pages ORDER BY saved_at');
  const plant = (testDB, source) => execSql(testDB, tenant.slug,
    'INSERT INTO theme_pages (page, source, base_version, saved_by) VALUES (?, ?, 1, ?)', FRONT, source, tenant.adminId);

  // An admin's page, and the questions that the browser asked there. Each is answered with what answers.leave says.
  const adminPage = async (browser, options = {}) => {
    const context = await browser.newContext({ storageState, ...options });
    const page = await context.newPage();
    const asked = [];
    const answers = { leave: true };
    page.on('dialog', async (dialog) => {
      asked.push(dialog.type());
      if (answers.leave) await dialog.accept(); else await dialog.dismiss();
    });
    return { page, asked, answers };
  };
  const box = (page) => page.getByLabel(/^(The text of the page|Your text, which is not saved)$/);
  const save = (page, name = 'Save') => page.getByRole('button', { name, exact: true }).click();
  const alert = (page) => page.locator('[data-page-editor]').getByRole('alert');
  const status = (page) => page.locator('[data-page-editor]').getByRole('status');

  for (const javaScriptEnabled of [true, false]) {
    const how = javaScriptEnabled ? 'with JavaScript' : 'without JavaScript';

    test(`an admin edits the storefront ${how}`, { tag: ['@journey:page-editor'] }, async ({ browser, testDB }, testInfo) => {
      startAgain(testDB, false);
      const words = `Clay for everyone, ${how}`;
      const { page, asked } = await adminPage(browser, { javaScriptEnabled });
      await page.goto(`${tenant.base}/page-editor`);
      await page.getByRole('link', { name: 'Edit: Front page: programs' }).click();
      await expect(page.getByRole('heading', { level: 1 })).toHaveText('Front page: programs');
      await captureScreens(page, 'page-editor/edit', testInfo);
      const shipped = await box(page).inputValue();
      expect(shipped).toContain('``` program-list');

      // Broken, and without the tick.
      const broken = `# ${words}\n\n{{tenant.nmae}}\n\n${shipped}`;
      await box(page).fill(broken);
      await save(page);
      const question = page.locator('#make_own_asks');
      await expect(question).toHaveText('Tick the box to use your own pages. Nothing is saved yet.');
      await expect(alert(page).first(), 'the mistake is told in the same answer').toContainText('Line 3, "{{tenant.nmae}}"');
      await expect(alert(page).first()).toBeFocused();
      await expect(box(page)).toHaveValue(broken);

      // The question alone, which has the focus and stands at its box.
      await box(page).fill(broken.replace('nmae', 'name'));
      await save(page);
      await expect(question).toBeFocused();
      await expect(question).toBeInViewport({ ratio: 1 });
      await expect(page.getByLabel('Use my own pages.')).toBeInViewport({ ratio: 1 });
      await captureScreens(page, 'page-editor/edit-asks', testInfo);
      await box(page).fill(broken);
      await page.getByLabel('Use my own pages.').check();
      await save(page);
      await expect(alert(page)).toContainText('Line 3, "{{tenant.nmae}}"');
      await expect(alert(page), 'the focus is on the errors').toBeFocused();
      await expect(box(page), 'the text is as it was typed').toHaveValue(broken);
      await expect(page.getByLabel('Use my own pages.'), 'and the box still ticked').toBeChecked();
      await captureScreens(page, 'page-editor/edit-errors', testInfo);
      expect(stored(testDB)).toEqual([]);

      // Mended.
      const mended = broken.replace('nmae', 'name');
      await box(page).fill(mended);
      await save(page);
      await expect(status(page)).toContainText('Saved. Everyone sees this now.');
      await expect(status(page), 'the focus is on the message').toBeFocused();
      await captureScreens(page, 'page-editor/edit-saved', testInfo);
      expect(stored(testDB).map((row) => row.source)).toEqual([mended]);
      expect(asked, 'the browser asked nothing').toEqual([]);

      const visitor = await (await browser.newContext()).newPage();
      await visitor.goto(`${tenant.base}/`);
      await expect(visitor.getByRole('heading', { level: 1, name: words })).toBeVisible();
      await visitor.context().close();
      await status(page).getByRole('link', { name: 'See the page' }).click();
      await expect(page.getByRole('heading', { level: 1, name: words })).toBeVisible();
      await page.context().close();
    });
  }

  test('unsaved words are not left without a question', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }) => {
    startAgain(testDB, true);
    const { page, asked, answers } = await adminPage(browser);
    await page.goto(`${tenant.base}${ADDRESS}`);
    await box(page).click();
    await page.goto(`${tenant.base}/page-editor`);
    expect(asked, 'nothing was typed, so nothing is asked').toEqual([]);

    await page.goto(`${tenant.base}${ADDRESS}`);
    await box(page).fill(`# Typed\n\n${LIST}`);
    answers.leave = false;
    await page.locator('header [data-brand]').click();
    await expect.poll(() => asked).toEqual(['beforeunload']);
    await expect(box(page), 'whoever stays has the words').toHaveValue(`# Typed\n\n${LIST}`);

    await save(page);
    await expect(status(page)).toContainText('Saved.');
    expect(asked, 'the form is sent without a question').toEqual(['beforeunload']);
    await page.getByRole('link', { name: 'Go on with this page' }).click();
    await expect(status(page)).toHaveCount(0);
    expect(asked, 'and what is saved is left without one').toEqual(['beforeunload']);

    // Back to a page that the browser no longer has: it asks for it again, and puts back what was typed. Not once somebody
    // has saved, or the words would stand beside the id of a revision that their writer never saw, and replace it.
    answers.leave = true;
    // Only Chromium can be told to forget the page. Another browser may still have it, as it was.
    const canForget = browser.browserType().name() === 'chromium';
    const opened = () => page.locator('[name=opened]').inputValue();
    const awayAndBack = async (meanwhile) => {
      await box(page).fill(`# Mine\n\n${LIST}`);
      await page.locator('header [data-brand]').click();
      await expect(page.locator('[data-page-editor]')).toHaveCount(0);
      meanwhile();
      if (canForget) {
        const cdp = await page.context().newCDPSession(page);
        await cdp.send('Network.enable');
        await cdp.send('Network.clearBrowserCache');
      }
      await page.goBack();
      await expect(box(page)).toBeVisible();
    };
    const before = await opened();
    await awayAndBack(() => {});
    await expect(box(page), 'the words are back').toHaveValue(`# Mine\n\n${LIST}`);
    await awayAndBack(() => plant(testDB, `# Theirs\n\n${LIST}`));
    if (canForget || await opened() !== before) {
      expect(await opened(), 'the form is a new one').not.toBe(before);
      await expect(box(page), 'with the text of its revision').toHaveValue(`# Theirs\n\n${LIST}`);
    } else {
      await expect(box(page), 'the page as it was left').toHaveValue(`# Mine\n\n${LIST}`);
      await save(page);
      await expect(page.locator('[data-saved-source]'), 'and it replaces nothing unseen').toContainText('# Theirs');
    }
    await page.context().close();
  });

  test('refused words are not left without a question', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }) => {
    startAgain(testDB, true);
    const { page, asked, answers } = await adminPage(browser);
    await page.goto(`${tenant.base}${ADDRESS}`);
    const mine = `# Mine\n\n${LIST}`;

    // After a mistake, a link of the menu.
    await box(page).fill('# Mine\n');
    await save(page);
    await expect(alert(page)).toContainText('Nothing is saved.');
    expect(asked).toEqual([]);
    answers.leave = false;
    await page.locator('header [data-brand]').click();
    await expect.poll(() => asked).toEqual(['beforeunload']);
    await expect(box(page)).toHaveValue('# Mine\n');

    // After somebody else's save, the link that keeps it.
    plant(testDB, `# Theirs\n\n${LIST}`);
    await box(page).fill(mine);
    await save(page);
    await expect(page.locator('[data-saved-source]')).toContainText('# Theirs');
    const keep = page.getByRole('link', { name: 'Keep the saved one' });
    await keep.click();
    await expect.poll(() => asked).toEqual(['beforeunload', 'beforeunload']);
    await expect(box(page)).toHaveValue(mine);
    answers.leave = true;
    await keep.click();
    await expect(box(page), 'whoever says so gets the saved one').toHaveValue(`# Theirs\n\n${LIST}`);
    expect(asked).toHaveLength(3);

    // After a save, nothing.
    await box(page).fill(mine);
    await save(page);
    await expect(status(page)).toContainText('Saved.');
    await page.locator('header [data-brand]').click();
    await expect(page.locator('[data-page-editor]')).toHaveCount(0);
    expect(asked, 'nothing is asked after a save').toHaveLength(3);
    await page.context().close();
  });

  test('a text that is far too long is still there after Back', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }) => {
    startAgain(testDB, true);
    const { page } = await adminPage(browser);

    // The first is cut on its way, and the second arrives whole.
    for (const size of [17 * 1024 * 1024, 1000 * 1000]) {
      const long = `# Long ${'x'.repeat(size)}`;
      await page.goto(`${tenant.base}${ADDRESS}`);
      await box(page).evaluate((node, text) => { node.value = text; }, long);
      await save(page);
      await expect(alert(page)).toHaveText('What you sent is too long to show here, and nothing is saved. Press Back to have your text whole, and make it shorter.');
      await expect(alert(page)).toBeFocused();
      await page.goBack();
      expect(await box(page).evaluate((node) => node.value) === long, `${size}: the text is whole`).toBe(true);
      await box(page).fill('');
    }
    expect(stored(testDB)).toEqual([]);
    await page.context().close();
  });

  test("a mistake's line leads to it in the box", { tag: ['@journey:page-editor'] }, async ({ browser, testDB }) => {
    startAgain(testDB, true);
    for (const options of [{ viewport: { width: 1280, height: 900 } }, phoneOf(browser)]) {
      const { page } = await adminPage(browser, options);
      await page.goto(`${tenant.base}${ADDRESS}`);
      const text = `# Clay\n\n${'word '.repeat(120)}\n\n${'A line of words.\n\n'.repeat(60)}{{tenant.nmae}} is here\n\n${LIST}`;
      const chosen = () => box(page).evaluate((node) => node.value.slice(node.selectionStart, node.selectionEnd));
      // Nothing, or where the line is and what it had to be between.
      const outOfSight = () => box(page).evaluate((node) => {
        // The same words in a plain block of the same width say how high the line ends. A copy of the box does not: Firefox
        // gives it the height of a part of its text.
        const style = getComputedStyle(node);
        const row = parseFloat(style.lineHeight);
        const block = document.createElement('div');
        block.textContent = node.value.slice(0, node.selectionEnd);
        for (const name of ['font-family', 'font-size', 'font-weight', 'letter-spacing', 'line-height', 'tab-size', 'padding-left', 'padding-right']) {
          block.style.setProperty(name, style.getPropertyValue(name));
        }
        for (const [name, value] of Object.entries({ 'box-sizing': 'border-box', width: `${node.clientWidth}px`, 'white-space': 'pre-wrap', 'overflow-wrap': 'break-word' })) {
          block.style.setProperty(name, value);
        }
        document.body.append(block);
        const bottom = parseFloat(style.paddingTop) + block.getBoundingClientRect().height - node.scrollTop;
        block.remove();
        const { top } = node.getBoundingClientRect();
        const bar = document.querySelector('.shell-bar').getBoundingClientRect().bottom;
        const seen = bottom - row >= 0 && bottom <= node.clientHeight + row && top + bottom - row >= bar && top + bottom <= window.innerHeight;
        return seen ? '' : `a line of ${row} ends at ${bottom} of a box of ${node.clientHeight}, which begins at ${top}, below a bar to ${bar}, in a window of ${window.innerHeight}`;
      });

      // With the keyboard, and when a line more stands above.
      await box(page).fill(text);
      await save(page);
      await expect(alert(page)).toBeFocused();
      // The message has the focus before the script has made a button of the line.
      await expect(page.getByRole('button', { name: 'Line 125' })).toBeVisible();
      await page.keyboard.press('Tab');
      await expect(page.getByRole('button', { name: 'Line 125' })).toBeFocused();
      await page.keyboard.press('Enter');
      expect(await chosen()).toBe('{{tenant.nmae}} is here');
      await expect.poll(outOfSight, 'and the line is in sight').toBe('');
      await expect(box(page)).toBeFocused();

      await box(page).fill(`More\n\n${text}`);
      await page.getByRole('button', { name: 'Line 125' }).click();
      expect(await chosen()).toBe('{{tenant.nmae}} is here');
      await expect.poll(outOfSight, 'also then').toBe('');
      expect(await horizontalOverflow(page)).toBeLessThanOrEqual(0);
      await page.context().close();
    }
  });

  test('pasted text is saved with a hint', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }, testInfo) => {
    startAgain(testDB, true);
    const { page } = await adminPage(browser);
    await page.goto(`${tenant.base}${ADDRESS}`);
    await box(page).fill(`What to bring:\n• clay\n• an apron\n\n    Mondays only\n\n${LIST}`);
    await page.getByRole('button', { name: 'Preview', exact: true }).click();
    await expect(page.frameLocator('iframe[name=preview]').locator('[data-hints]')).toContainText('Lines 2 to 3, "• clay": These lines begin with •.');
    await captureScreens(page, 'page-editor/preview-hints', testInfo);
    await save(page);
    await expect(status(page)).toContainText('Saved.');
    await page.locator('[data-hints]').getByRole('button', { name: 'Lines 2 to 3' }).click();
    expect(await box(page).evaluate((node) => node.value.slice(node.selectionStart, node.selectionEnd))).toBe('• clay\n• an apron');
    await captureScreens(page, 'page-editor/edit-hints', testInfo);
    await page.context().close();
  });

  test('a long page is edited on a phone', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }) => {
    startAgain(testDB, true);
    const long = `# Long\n\n${'word '.repeat(400)}\n\n${'x'.repeat(600)}\n\n${'A line of words.\n\n'.repeat(300)}${LIST}`;
    plant(testDB, long);
    const { page } = await adminPage(browser, phoneOf(browser));
    const fits = async (what) => expect(await horizontalOverflow(page), `${what}: nothing is wider than the window`).toBeLessThanOrEqual(0);
    await page.goto(`${tenant.base}${ADDRESS}`);
    await expect(box(page)).toHaveValue(long);
    await fits('the text');

    const help = page.locator('.page-help');
    const lists = help.getByRole('heading', { name: 'Ready-made parts (platform web components)' });
    await expect(lists).toBeHidden();
    const below = (await help.boundingBox()).y - (await page.getByRole('button', { name: 'Save' }).boundingBox()).y;
    expect(below, 'the help stands under the box').toBeGreaterThan(0);
    await help.locator('summary').tap();
    await expect(lists, 'and can be opened').toBeVisible();
    await fits('the help');

    await box(page).fill(`{{${'y'.repeat(300)}}}\n\n${long}`);
    await save(page);
    await expect(alert(page)).toContainText('Line 1');
    await fits('an error');
    plant(testDB, `# Theirs ${'z'.repeat(300)}\n\n${LIST}`);
    await box(page).fill(`More\n\n${long}`);
    await save(page);
    await expect(page.locator('[data-saved-source]')).toBeVisible();
    await fits('both versions');
    await save(page, 'Replace it with mine');
    await expect(status(page)).toContainText('Saved.');
    expect(stored(testDB).at(-1).source).toBe(`More\n\n${long}`);
    await page.context().close();
  });
});
