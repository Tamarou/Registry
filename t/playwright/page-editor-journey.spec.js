// ABOUTME: The guide docs/guides/editing-pages.md, followed in a browser: its tasks 1 to 7 in their order, typing its own examples,
// ABOUTME: with JavaScript and without, while a visitor looks on. Then a sign-in that ended, and a broken page mended on a phone.
const fs = require('fs');
const path = require('path');
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { horizontalOverflow } = require('./fixtures/ui-checks');
const { execSql, homePage, loginToken, loginWithToken, newTenant, queryJson, seedTenant, signedInState } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 240000 });

const FRONT = 'tenant-storefront/program-listing';

// The pages that a task of the guide types, by the start of the task's heading. A page with a mistake is none of them.
const GUIDE = fs.readFileSync(path.join(__dirname, '../../docs/guides/editing-pages.md'), 'utf8');
const examples = (task) => {
  const part = GUIDE.split(/^## (?=\d+\. )/m).find((text) => text.startsWith(`${task}. `));
  return [...part.matchAll(/^<!-- page: \S+ -->\n````markdown\n([^]*?)^````$/gm)].map((found) => found[1]);
};
const [SENTENCE] = examples(2);
const [CHANGED] = examples(4);
const [HEADINGS] = examples(5);
const [ONE_PLACE, TWO_PLACES] = examples(6);

// The words of a page that are neither a mark nor in a block.
const wordsIn = (text) => text.replace(/^``` [^]*?^```$/gm, '').split('\n').filter((line) => line !== '');

let tenant;
let storageState;
let inHall;
let inGarden;

test.describe('the guide to editing pages', () => {
  test.beforeAll(async ({ browser, testDB }) => {
    tenant = await newTenant(browser, testDB);
    const place = (name, slug) => {
      const seeded = seedTenant(testDB, 'setup_nancy_storefront_data.pl', tenant.slug);
      execSql(testDB, tenant.slug, `UPDATE locations SET name = ?, slug = ? WHERE id IN
        (SELECT location_id FROM events WHERE session_resource_id = ?)`, name, slug, seeded.open_session.id);
      return seeded.program_name;
    };
    inHall = place('Main Hall', 'main-hall');
    inGarden = place('Garden Room', 'garden-room');
    seedTenant(testDB, 'setup_page_editor.pl', tenant.slug);
    storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
  });

  // The tenant has no page of its own yet, or shows its own.
  const startAgain = (testDB, isOwn) => {
    execSql(testDB, tenant.slug, 'DELETE FROM theme_pages');
    execSql(testDB, tenant.slug, `UPDATE theme_settings SET is_own = ${isOwn}`);
  };
  const stored = (testDB) => queryJson(testDB, tenant.slug, 'SELECT source FROM theme_pages ORDER BY saved_at').map((row) => row.source);
  const box = (page) => page.getByLabel('The text of the page');
  const save = (page) => page.getByRole('button', { name: 'Save', exact: true }).click();
  const status = (page) => page.locator('[data-page-editor]').getByRole('status');
  const press = (page, name) => page.getByRole('button', { name, exact: true }).click();
  const openPages = (page) => page.goto(`${tenant.base}/page-editor`);
  const openFront = async (page) => {
    await openPages(page);
    await page.getByRole('link', { name: 'Edit: Front page: programs' }).click();
    await expect(page.getByRole('heading', { level: 1 })).toHaveText('Front page: programs');
  };

  // What a visitor is shown: these words above the programs, in this order, and these lists of programs.
  const visitorSees = async (visitor, words, ...lists) => {
    await visitor.goto(`${tenant.base}/`);
    const shown = visitor.locator('program-list');
    await expect(shown, 'the lists of programs').toHaveCount(lists.length);
    for (const [i, programs] of lists.entries()) await expect(shown.nth(i).locator('article .landing-feature-title')).toHaveText(programs);
    const text = await visitor.locator('main').innerText();
    let from = 0;
    for (const line of words) {
      const plain = line.replace(/^#+ /, '');
      const at = text.indexOf(plain, from);
      expect(at, `"${plain}" is there, in its place`).toBeGreaterThan(-1);
      from = at;
      if (plain !== line) await expect(visitor.getByRole('heading', { name: plain, level: line.indexOf(' '), exact: true })).toBeVisible();
    }
    return text;
  };

  for (const javaScriptEnabled of [true, false]) {
    const how = javaScriptEnabled ? 'with JavaScript' : 'without JavaScript';

    test(`an admin changes the storefront and goes back ${how}`, { tag: ['@journey:page-editor'] }, async ({ browser, testDB }) => {
      startAgain(testDB, false);
      const both = [inHall, inGarden].sort();
      const page = await (await browser.newContext({ storageState, javaScriptEnabled })).newPage();
      const visitor = await (await browser.newContext({ javaScriptEnabled })).newPage();
      const original = await visitorSees(visitor, [], both);
      const visitorSeesOriginal = async () => expect(await visitorSees(visitor, [], both), 'the page is as it was').toBe(original);
      const saveAs = async (text) => {
        await openFront(page);
        await box(page).fill(text);
        await save(page);
        await expect(status(page)).toContainText('Saved. Everyone sees this now.');
      };

      // 1. Open a page.
      await openPages(page);
      const front = page.locator(`[data-page="${FRONT}"]`);
      await expect(page.locator('[data-page]').first().getByRole('heading')).toHaveText('Front page: programs');
      await expect(front).toContainText('Not changed');
      await front.getByRole('link', { name: 'Edit' }).click();
      const text = box(page);

      // 2. Add a sentence above the programs, as a person does: the cursor stands behind the block above it.
      const shipped = await text.inputValue();
      const behind = shipped.indexOf('\n```\n') + '\n```'.length;
      await text.evaluate((node, at) => node.setSelectionRange(at, at), behind);
      await text.press('Enter');
      await text.press('Enter');
      await text.pressSequentially(wordsIn(SENTENCE)[0]);
      await expect(text, 'the text looks as the guide shows it').toHaveValue(SENTENCE);
      await visitorSeesOriginal();

      // 3. Save for the first time.
      await page.getByLabel('Use my own pages.').check();
      await save(page);
      await expect(status(page)).toContainText('Saved. Everyone sees this now.');
      await expect(page.getByLabel('Use my own pages.'), 'the question is gone').toHaveCount(0);
      await visitorSees(visitor, wordsIn(SENTENCE), both);
      await status(page).getByRole('link', { name: 'See the page' }).click();
      await expect(page.getByText(wordsIn(SENTENCE)[0])).toBeVisible();

      // 4. Change the sentence. 5. Add a heading.
      await saveAs(CHANGED);
      const changed = await visitorSees(visitor, wordsIn(CHANGED), both);
      expect(changed, 'the old sentence is gone').not.toContain(wordsIn(SENTENCE)[0]);
      await saveAs(HEADINGS);
      expect(wordsIn(HEADINGS).filter((line) => line.startsWith('#'))).toHaveLength(2);
      expect(await visitorSees(visitor, wordsIn(HEADINGS), both), 'no mark is shown').not.toContain('#');

      // 6. Show the programs of one place, whose short name the help gives, and then of two.
      await openFront(page);
      if (!javaScriptEnabled) await page.getByText('What this page may use').click();
      await expect(page.getByRole('heading', { name: 'Your places and kinds of program' })).toBeVisible();
      await expect(page.locator('[data-records]')).toContainText('Type main-hall for Main Hall');
      await expect(page.locator('.page-help')).toContainText('Your other places are listed below.');
      await saveAs(ONE_PLACE);
      await visitorSees(visitor, wordsIn(ONE_PLACE), [inHall]);
      await expect(visitor.getByLabel('Location'), 'and choose no location themselves').toHaveCount(0);
      await saveAs(TWO_PLACES);
      await visitorSees(visitor, wordsIn(TWO_PLACES), [inHall], [inGarden]);
      const saves = [SENTENCE, CHANGED, HEADINGS, ONE_PLACE, TWO_PLACES];
      expect(stored(testDB)).toEqual(saves);

      // 7. Undo: an earlier version, the original page, and the original pages of the whole site.
      const openHistory = async () => {
        await openFront(page);
        await page.getByRole('link', { name: 'History', exact: true }).click();
        await expect(page.getByRole('heading', { level: 1 })).toHaveText('History of "Front page: programs"');
      };
      await openHistory();
      const versions = page.locator('[data-revision]');
      await expect(versions).toHaveCount(saves.length);
      await versions.nth(2).getByRole('link', { name: 'Look at it' }).click();
      expect(await page.locator('[data-version-source]').evaluate((node) => node.textContent)).toBe(HEADINGS);
      await expect(page.getByRole('heading', { level: 2 })).toHaveText('Version 3');
      await press(page, 'Put this one back: version 3');
      await expect(status(page)).toContainText('Version 3 is put back as version 6. Everyone sees this now.');
      await visitorSees(visitor, wordsIn(HEADINGS), both);

      await openHistory();
      await press(page, 'Go back to the original page');
      await expect(status(page)).toContainText('The original page is back. Everyone sees this now.');
      await expect(versions.first()).toContainText('This is the original page.');
      await expect(page.getByText('This is the original page.'), 'and no other version is marked').toHaveCount(1);
      await visitorSeesOriginal();
      expect(stored(testDB), 'every version is kept, and the original page is the newest').toEqual([...saves, HEADINGS, shipped]);

      await openHistory();
      await versions.nth(1).getByRole('button', { name: 'Put this one back' }).click();
      await visitorSees(visitor, wordsIn(HEADINGS), both);
      await openFront(page);
      await page.getByRole('link', { name: 'All pages' }).click();
      await press(page, 'Show the original pages instead of mine');
      await expect(status(page)).toHaveText('Everyone sees the original pages now. Yours are kept.');
      await visitorSeesOriginal();
      await press(page, 'Show my pages again');
      await expect(status(page)).toHaveText('Everyone sees your versions of: Front page: programs.');
      await visitorSees(visitor, wordsIn(HEADINGS), both);

      await visitor.context().close();
      await page.context().close();
    });
  }

  test('the text is there when the sign-in ended', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }, testInfo) => {
    startAgain(testDB, true);
    const page = await (await browser.newContext({ storageState })).newPage();
    await openFront(page);
    await box(page).fill(HEADINGS);
    await page.context().clearCookies();
    await save(page);
    await expect(page.getByRole('heading', { level: 1 })).toHaveText('Nothing was saved');
    await expect(page.getByRole('alert')).toHaveText('You were signed out, so nothing was saved. Copy your text, sign in, and paste it into the page again.');
    await captureScreens(page, 'page-editor/ended', testInfo);
    const copied = await page.getByLabel('Your text, which is not saved').inputValue();
    expect(copied).toBe(HEADINGS);
    expect(stored(testDB)).toEqual([]);

    const [tab] = await Promise.all([page.waitForEvent('popup'), page.getByRole('link', { name: 'Sign in, in a new tab' }).click()]);
    await expect(tab.getByLabel('Email address')).toBeVisible();
    await loginWithToken(tab, loginToken(testDB, tenant.slug, tenant.adminId), tenant.base);
    await openFront(tab);
    await box(tab).fill(copied);
    await save(tab);
    await expect(status(tab)).toContainText('Saved. Everyone sees this now.');
    expect(stored(testDB)).toEqual([HEADINGS]);
    await expect(page.getByLabel('Your text, which is not saved'), 'the first tab still has it').toHaveValue(HEADINGS);
    await page.context().close();
  });

  test('a broken page is put right on a phone', { tag: ['@journey:page-editor'] }, async ({ browser, testDB }, testInfo) => {
    startAgain(testDB, true);
    const phone = { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true };
    const context = await browser.newContext({ storageState, ...phone });
    const editor = await context.newPage();
    execSql(testDB, tenant.slug, "INSERT INTO locations (name, slug, time_zone) VALUES ('Old Barn', 'old-barn', 'America/New_York')");
    await openFront(editor);
    await box(editor).fill(ONE_PLACE.replace('main-hall', 'old-barn'));
    await save(editor);
    await expect(status(editor)).toContainText('Saved.');
    await context.close();
    execSql(testDB, tenant.slug, "DELETE FROM locations WHERE slug = 'old-barn'");

    const visitor = await (await browser.newContext(phone)).newPage();
    await visitorSees(visitor, wordsIn(ONE_PLACE));

    const page = await homePage(browser, { ...tenant, storageState }, phone);
    const problems = page.locator('#pages-needing-attention');
    await expect(problems.getByRole('heading')).toHaveText('Pages with a problem');
    await expect(problems).toContainText('Visitors see this page without that part. Nobody can register on this page.');
    await captureScreens(page, 'page-editor/home-problem', testInfo);
    await problems.getByRole('link', { name: 'Front page: programs' }).tap();

    const alert = page.locator('[data-page-editor]').getByRole('alert');
    await expect(alert).toContainText('This page has a problem. Visitors see this page without that part.');
    await expect(alert).toContainText('"location old-barn": There is no location called old-barn.');
    expect(await horizontalOverflow(page), 'nothing is wider than the window').toBeLessThanOrEqual(0);
    await captureScreens(page, 'page-editor/edit-problem', testInfo);
    await page.getByText('What this page may use').tap();
    await expect(page.locator('[data-records]')).toContainText('Type main-hall for Main Hall');
    const broken = await box(page).inputValue();
    await box(page).fill(broken.replace('old-barn', 'main-hall'));
    await page.getByRole('button', { name: 'Save', exact: true }).tap();
    await expect(status(page)).toContainText('Saved. Everyone sees this now.');
    await visitorSees(visitor, wordsIn(ONE_PLACE), [inHall]);

    await page.goto(`${tenant.base}/admin-dashboard`);
    await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
    await expect(problems, 'the home has nothing more to say').toHaveCount(0);
    await visitor.context().close();
    await page.context().close();
  });
});
