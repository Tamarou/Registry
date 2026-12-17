// ABOUTME: The page shell on real pages: a tenant signed up through the funnel, its admin, staff and parent, and the platform admin.
// ABOUTME: At 375px the bar fits in 56px, the Menu sheet opens and closes with focus handled, every entry answers, and nothing scrolls sideways.
const fs = require('fs');
const path = require('path');
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { horizontalOverflow } = require('./fixtures/ui-checks');
const { helper, loginToken, queryJson, loginWithToken, openMenu } = require('./journey_helpers');

// beforeAll has no test-scoped fixtures, so it reads the shared database's URL as base.js does.
const testDB = { dbUrl: fs.readFileSync(path.join(__dirname, '.shared-db-url'), 'utf8').trim() };

const PHONE = { width: 375, height: 812 };
const WIDTHS = [375, 768, 1280, 1920];
const SCHEMES = ['light', 'dark'];

const RUN = String(Date.now());
const state = {
  orgName: `Shell Arts ${RUN}`,
  adminEmail: `shell_admin_${RUN}@test.com`,
  staffEmail: `shell_staff_${RUN}@test.com`,
};

// Each persona: where they work, who they are, and the signed-in browser state beforeAll saved.
const personas = {
  admin:            { schema: null, base: null },
  staff:            { schema: null, base: null },
  parent:           { schema: null, base: null },
  'platform admin': { schema: 'registry', base: '' },
};

// A tenant signed up through the funnel, as Morgan's journey does: an admin, and staff on the team.
async function signUpTenant(page) {
  await page.goto('/tenant-signup');
  await page.waitForLoadState('networkidle');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');

  await page.fill('input[name="name"]', state.orgName);
  await page.fill('input[name="billing_email"]', state.adminEmail);
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');

  await page.fill('input[name="admin_name"]', 'Shell Admin');
  await page.fill('input[name="admin_email"]', state.adminEmail);
  await page.fill('input[name="admin_username"]', `shell_admin_${RUN}`);
  await page.click('#add-member-btn');
  await page.fill('input[name="team_members[0][name]"]', 'Shell Staff');
  await page.fill('input[name="team_members[0][email]"]', state.staffEmail);
  await page.selectOption('select[name="team_members[0][user_type]"]', 'staff');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');

  await page.locator('input[name="terms_accepted"]').check();
  await page.locator('#create-tenant').click();
  await page.waitForLoadState('networkidle', { timeout: 15000 });
  await expect(page.locator('body')).toContainText(/your tenant is live/i, { timeout: 10000 });
}

test.beforeAll(async ({ browser }, testInfo) => {
  testInfo.setTimeout(240000);
  const page = await browser.newPage();
  await signUpTenant(page);
  await page.close();

  state.slug = queryJson(testDB, 'registry', 'SELECT slug FROM tenants WHERE name = ?', state.orgName)[0].slug;
  const tenantBase = `http://${state.slug}.localhost:3001`;
  const one = (schema, sql, ...bind) => queryJson(testDB, schema, sql, ...bind)[0].id;
  personas.admin.id = one(state.slug, 'SELECT id FROM users WHERE user_type = ?', 'admin');
  personas.staff.id = one(state.slug, 'SELECT id FROM users WHERE user_type = ?', 'staff');
  personas.parent.id = helper(testDB, ['add-member', state.slug, 'parent', `shell_parent_${RUN}`, 'Shell Parent', `shell_parent_${RUN}@test.com`]);
  personas['platform admin'].id = one('registry', `
    SELECT tu.user_id AS id FROM tenant_users tu JOIN tenants t ON t.id = tu.tenant_id
     WHERE t.slug = 'registry' AND tu.is_primary`);

  for (const name of ['admin', 'staff', 'parent']) Object.assign(personas[name], { schema: state.slug, base: tenantBase });
  for (const p of Object.values(personas)) {
    // The bar shows the host tenant's display name: its brand's, or its name.
    p.displayName = queryJson(testDB, 'registry', `
      SELECT COALESCE(b.display_name, t.name) AS name FROM tenants t
        LEFT JOIN tenant_brands b ON b.tenant_id = t.id WHERE t.slug = ?`, p.schema)[0].name;
    const context = await browser.newContext();
    const signIn = await context.newPage();
    await loginWithToken(signIn, loginToken(testDB, p.schema, p.id), p.base);
    p.storageState = await context.storageState();
    await context.close();
  }
});

// A page signed in as the persona, on their home: the page the brand links.
async function homePage(browser, p, options = {}) {
  const context = await browser.newContext({ storageState: p.storageState, viewport: PHONE, ...options });
  const page = await context.newPage();
  await page.goto(`${p.base}/`);
  const home = await page.locator('a.shell-brand').getAttribute('href');
  await page.goto(`${p.base}${home}`);
  await page.waitForLoadState('networkidle');
  await expect(page.locator('header.shell-bar')).toBeVisible();
  return page;
}

// Every place a GET could leave a run or a metering event: the persona's schema and the platform's.
function runAndMeterCounts(schema) {
  const count = (s, table) => queryJson(testDB, s, `SELECT count(*)::int AS n FROM ${table}`)[0].n;
  const schemas = [...new Set([schema, 'registry'])];
  return Object.fromEntries(schemas.flatMap((s) => [
    [`${s}.workflow_runs`, count(s, 'workflow_runs')],
    [`${s}.metering_events`, count(s, 'metering_events')],
  ]));
}

// The menu's entries as a person finds them: the sheet opened, every group expanded, each link by role.
async function menuEntries(page) {
  const nav = await openMenu(page);
  for (const summary of await nav.locator('details.shell-group > summary').all()) {
    await openMenu(page, (await summary.textContent()).trim());
  }
  const links = await nav.getByRole('link').all();
  const entries = [];
  for (const link of links) entries.push({ name: (await link.textContent()).trim(), href: await link.getAttribute('href') });
  return entries;
}

// The entry's target, requested as the persona, following redirects so a sign-in page reached by a
// 302 is caught by its URL.
async function expectAnswers(page, p, { name, href }) {
  const response = await page.request.get(`${p.base}${href}`);
  expect(response.status(), `${name} (${href}) answers below 400`).toBeLessThan(400);
  expect(new URL(response.url()).pathname, `${name} (${href}) does not ask to sign in`).not.toMatch(/^\/auth\//);
}

// The server's own rule (Workflows#index): a workflow with a <slug>/index template renders that
// landing page on GET and starts no run.
const hasLanding = (href) => fs.existsSync(path.join(__dirname, '..', '..', 'templates', href.slice(1), 'index.html.ep'));

for (const [who, p] of Object.entries(personas)) {
  test.describe(`the shell for the ${who}`, () => {
    test(`${who}: the bar fits, shows the display name, and nothing scrolls sideways`, async ({ browser }, testInfo) => {
      const page = await homePage(browser, p);
      await captureScreens(page, `${who} home`, testInfo);

      await expect(page.locator('a.shell-brand .brand-name')).toHaveText(p.displayName);
      for (const scheme of SCHEMES) {
        await page.emulateMedia({ colorScheme: scheme });
        await page.setViewportSize(PHONE);
        const bar = await page.locator('header.shell-bar').boundingBox();
        expect(bar.height, `${scheme}: the bar at 375px`).toBeLessThanOrEqual(56);
        await expect(page.locator('a.shell-brand .brand-name'), `${scheme}: the display name shows`).toBeVisible();
        for (const width of WIDTHS) {
          await page.setViewportSize({ width, height: PHONE.height });
          expect(await horizontalOverflow(page), `${scheme}: overflow at ${width}px`).toBe(0);
        }
      }
      await page.context().close();
    });

    test(`${who}: sheet closes and returns focus`, async ({ browser }, testInfo) => {
      const page = await homePage(browser, p);
      const button = page.getByRole('button', { name: 'Menu' });
      const sheet = page.locator('#shell-sheet');

      await expect(button).toBeVisible();
      await expect(sheet, 'the sheet is closed on load').toBeHidden();
      await expect(button).toHaveAttribute('aria-expanded', 'false');

      await button.click();
      await expect(sheet).toBeVisible();
      await expect(button).toHaveAttribute('aria-expanded', 'true');
      expect(await sheet.evaluate((el) => el.matches(':modal')), 'the sheet is modal').toBe(true);
      await captureScreens(page, `${who} menu open`, testInfo);
      await page.keyboard.press('Escape');
      await expect(sheet, 'Escape closes the sheet').toBeHidden();
      await expect(button).toHaveAttribute('aria-expanded', 'false');
      await expect(button, 'focus returns to Menu after Escape').toBeFocused();

      await button.click();
      await expect(sheet).toBeVisible();
      // The sheet fills the screen; its empty lower area is the dialog itself, the backdrop.
      await page.mouse.click(PHONE.width / 2, PHONE.height - 10);
      await expect(sheet, 'a backdrop click closes the sheet').toBeHidden();
      await expect(button, 'focus returns to Menu after a backdrop click').toBeFocused();
      await captureScreens(page, `${who} menu closed`, testInfo);

      await page.setViewportSize({ width: 768, height: 1024 });
      await expect(button, 'at 768px the Menu button is hidden').toBeHidden();
      await expect(page.getByRole('navigation', { name: 'Main' }), 'and the menu is in the bar').toBeVisible();
      await page.context().close();
    });

    test(`${who}: every menu link answers below 400`, async ({ browser }, testInfo) => {
      const page = await homePage(browser, p);
      const entries = await menuEntries(page);
      expect(entries.length, 'the menu has entries').toBeGreaterThan(0);
      await captureScreens(page, `${who} menu expanded`, testInfo);

      // Each entry by role and name, then requested as this persona. A task workflow's GET starts
      // (and meters) a run, so this test leaves runs; the annotation names the entries that did.
      const started = [];
      for (const entry of entries) {
        await expect(page.getByRole('navigation', { name: 'Main' }).getByRole('link', { name: entry.name, exact: true })).toBeVisible();
        const before = runAndMeterCounts(p.schema);
        await expectAnswers(page, p, entry);
        if (JSON.stringify(runAndMeterCounts(p.schema)) !== JSON.stringify(before)) started.push(entry.href);
      }
      testInfo.annotations.push({ type: 'started a run', description: started.join(' ') || 'none' });
      await page.context().close();
    });

    test(`${who}: menu check leaves no runs`, async ({ browser }) => {
      // Only the landing pages are requested: an entry whose workflow has a <slug>/index template,
      // which the server renders without a run (Workflows#index). A task workflow's GET starts a run.
      const page = await homePage(browser, p);
      const landings = (await menuEntries(page)).filter(({ href }) => hasLanding(href));
      const before = runAndMeterCounts(p.schema);
      for (const entry of landings) await expectAnswers(page, p, entry);
      expect(runAndMeterCounts(p.schema), `no run or metering event outlives ${landings.map((e) => e.href).join(' ') || 'the check'}`)
        .toEqual(before);
      await page.context().close();
    });
  });
}

test.describe('text in the shell', () => {
  test('an error on a metadata line reads in the danger colour, in both schemes', async ({ browser }) => {
    // The class pair the domain row and today's events give their error lines.
    const page = await homePage(browser, personas.admin);
    await page.locator('main').evaluate((main) => main.insertAdjacentHTML('beforeend',
      '<p class="item-meta error" id="meta-error">Attendance not taken</p>' +
      '<p style="color: var(--color-danger-text)" id="danger">danger</p>' +
      '<p class="item-meta" id="meta">metadata</p>'));
    const colour = (id) => page.locator(`#${id}`).evaluate((el) => getComputedStyle(el).color);
    for (const scheme of SCHEMES) {
      await page.emulateMedia({ colorScheme: scheme });
      expect(await colour('meta-error'), `${scheme}: the error is the danger colour`).toBe(await colour('danger'));
      expect(await colour('meta-error'), `${scheme}: not the metadata colour`).not.toBe(await colour('meta'));
    }
    await page.context().close();
  });
});

test.describe('the phone sheet', () => {
  test('on a phone the sheet has a Close button that returns focus to Menu', async ({ browser }, testInfo) => {
    const page = await homePage(browser, personas.admin);
    const button = page.getByRole('button', { name: 'Menu' });
    const sheet = page.locator('#shell-sheet');
    const close = sheet.getByRole('button', { name: 'Close' });

    await expect(close, 'no Close while the sheet is shut').toBeHidden();
    await button.click();
    await expect(close, 'the open sheet shows Close').toBeVisible();
    const box = await close.boundingBox();
    expect(box.y, 'at the top of the sheet').toBeLessThan(PHONE.height / 4);
    expect(Math.min(box.width, box.height), 'a touch target of at least 44px').toBeGreaterThanOrEqual(44);
    await captureScreens(page, 'admin menu open with Close', testInfo);

    await close.click();
    await expect(sheet, 'Close closes the sheet').toBeHidden();
    await expect(button).toHaveAttribute('aria-expanded', 'false');
    await expect(button, 'focus returns to Menu after Close').toBeFocused();

    await page.setViewportSize({ width: 1280, height: 800 });
    await expect(close, 'no Close in the desktop bar').toBeHidden();
    await page.context().close();
  });
});

test.describe('the shell without script and on the desktop', () => {
  test('without script the menu renders inline and no Menu button shows', async ({ browser }, testInfo) => {
    const page = await homePage(browser, personas.admin, { javaScriptEnabled: false });
    await expect(page.locator('.shell-menu-button')).toBeHidden();
    const nav = page.getByRole('navigation', { name: 'Main' });
    await expect(nav).toBeVisible();
    const group = nav.locator('details.shell-group > summary').first();
    await group.click();
    await expect(nav.locator('details[open]').getByRole('link').first()).toBeVisible();
    await captureScreens(page, 'admin menu without script', testInfo);
    expect(await horizontalOverflow(page)).toBe(0);
    await page.context().close();
  });

  test('without script on a phone the menu is in the flow and covers nothing', async ({ browser }, testInfo) => {
    const page = await homePage(browser, personas.admin, { javaScriptEnabled: false });
    const nav = page.getByRole('navigation', { name: 'Main' });
    await nav.locator('details.shell-group > summary').first().click();
    const heading = page.locator('main h1').first();
    await expect(heading, "the page's heading shows").toBeVisible();

    const sheet = await page.locator('#shell-sheet').boundingBox();
    const main = await page.locator('main').boundingBox();
    expect(sheet.y + sheet.height, 'the menu ends before the page starts').toBeLessThanOrEqual(main.y + 1);

    // What a tap on the heading's centre lands on, at the top of the page and scrolled to it.
    const hitsHeading = () => heading.evaluate((h1) => {
      const box = h1.getBoundingClientRect();
      return h1.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2));
    });
    expect(await hitsHeading(), 'nothing covers the heading').toBe(true);
    // A page taller than the screen, scrolled so the heading sits at the top: the menu scrolled away.
    await page.locator('main').evaluate((m) => m.insertAdjacentHTML('beforeend', '<div style="block-size: 200vh"></div>'));
    await heading.evaluate((h1) => window.scrollTo(0, h1.getBoundingClientRect().top + window.scrollY - 4));
    expect(await hitsHeading(), 'scrolled to the heading, nothing stays over it').toBe(true);
    await captureScreens(page, 'admin menu without script at 375px', testInfo);
    await page.context().close();
  });

  test('from 1280px the groups are dropdowns in the bar, one open at a time', async ({ browser }, testInfo) => {
    const page = await homePage(browser, personas.admin, { viewport: { width: 1280, height: 800 } });
    await expect(page.getByRole('button', { name: 'Menu' })).toBeHidden();
    const groups = page.getByRole('navigation', { name: 'Main' }).locator('details.shell-group');
    expect(await groups.count(), 'the admin menu has several groups').toBeGreaterThan(1);
    const [first, second] = [groups.nth(0), groups.nth(1)];

    await first.locator('summary').click();
    await expect(first.getByRole('link').first()).toBeVisible();
    await captureScreens(page, 'admin dropdown open', testInfo);
    await second.locator('summary').click();
    await expect(second).toHaveAttribute('open', '');
    await expect(first).not.toHaveAttribute('open', '');

    await page.keyboard.press('Escape');
    await expect(second).not.toHaveAttribute('open', '');
    await expect(second.locator('summary')).toBeFocused();

    await first.locator('summary').click();
    await page.locator('main').click({ position: { x: 5, y: 5 } });
    await expect(first).not.toHaveAttribute('open', '');
    await page.context().close();
  });
});
