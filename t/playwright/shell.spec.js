// ABOUTME: The page shell on real pages: a tenant signed up through the funnel, its admin, staff, parent and student, and the platform admin.
// ABOUTME: At 375px and 1280px: the bar fits, the sheet opens, closes and yields to a wider screen, the menu is navigation, and the skip link works.
const fs = require('fs');
const path = require('path');
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { horizontalOverflow } = require('./fixtures/ui-checks');
const { helper, queryJson, execSql, openMenu, signUpTenant, signedInState, homePage, platformAdminId } = require('./journey_helpers');

// beforeAll has no test-scoped fixtures, so it reads the shared database's URL as base.js does.
const testDB = { dbUrl: fs.readFileSync(path.join(__dirname, '.shared-db-url'), 'utf8').trim() };

const PHONE = { width: 375, height: 812 };
const WIDTHS = [375, 768, 1280, 1920];
const SCHEMES = ['light', 'dark'];

const RUN = String(Date.now());
const state = {
  orgName: `Shell Arts ${RUN}`,
  adminName: 'Shell Admin', adminUsername: `shell_admin_${RUN}`, adminEmail: `shell_admin_${RUN}@test.com`,
  staffName: 'Shell Staff', staffEmail: `shell_staff_${RUN}@test.com`,
};

// Each persona: where they work, who they are, and the signed-in browser state beforeAll saved.
const personas = {
  admin:            { schema: null, base: null },
  staff:            { schema: null, base: null },
  parent:           { schema: null, base: null },
  student:          { schema: null, base: null },
  'platform admin': { schema: 'registry', base: '' },
};

test.beforeAll(async ({ browser }, testInfo) => {
  testInfo.setTimeout(240000);
  const page = await browser.newPage();
  await signUpTenant(page, testDB, state);
  await page.close();

  const tenantBase = `http://${state.slug}.localhost:3001`;
  personas.admin.id = state.adminId;
  personas.staff.id = state.staffId;
  personas.parent.id = helper(testDB, ['add-member', state.slug, 'parent', `shell_parent_${RUN}`, 'Shell Parent', `shell_parent_${RUN}@test.com`]);
  personas.student.id = helper(testDB, ['add-member', state.slug, 'student', `shell_student_${RUN}`, 'Shell Student', `shell_student_${RUN}@test.com`]);
  personas['platform admin'].id = platformAdminId(testDB);

  for (const name of ['admin', 'staff', 'parent', 'student']) Object.assign(personas[name], { schema: state.slug, base: tenantBase });
  for (const p of Object.values(personas)) {
    // The bar shows the host tenant's display name: its brand's, or its name.
    p.displayName = queryJson(testDB, 'registry', `
      SELECT COALESCE(b.display_name, t.name) AS name FROM tenants t
        LEFT JOIN tenant_brands b ON b.tenant_id = t.id WHERE t.slug = ?`, p.schema)[0].name;
    p.storageState = await signedInState(browser, testDB, p.schema, p.id, p.base);
  }
});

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
  expect(new URL(response.url()).pathname, `${name} (${href}) does not ask to sign in`).not.toBe('/auth/login');
}

// The server's own rule (Workflows#index): a workflow with a <slug>/index template renders that
// landing page on GET and starts no run.
const hasLanding = (href) => fs.existsSync(path.join(__dirname, '..', '..', 'templates', href.slice(1), 'index.html.ep'));

for (const [who, p] of Object.entries(personas)) {
  test.describe(`${who} persona shell`, () => {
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
      // A capture's wider screens close the sheet (UI_SCREENSHOTS); open it again to close it.
      if (await sheet.isHidden()) await button.click();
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
      await menuEntries(page); // a capture's wider screens close the sheet (UI_SCREENSHOTS)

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

test.describe('student persona shell: the family home', () => {
  test('a student home loads their bookings and messages panels, and no refusal', async ({ browser }, testInfo) => {
    const page = await homePage(browser, personas.student);
    await expect(page.locator('[data-home="tenant-storefront"]')).toBeVisible();
    const panels = await page.locator('[data-home-panel]').evaluateAll((els) => els.map((el) => el.dataset.homePanel));
    expect(panels, 'their bookings and messages').toEqual(['bookings', 'messages']);
    await expect(page.locator('[data-home-panel="bookings"]')).toContainText("You aren't booked");
    await expect(page.locator('[data-home-panel="messages"]')).toContainText('No recent messages');
    await expect(page.locator('[data-refusal]'), 'no panel is refused').toHaveCount(0);
    await captureScreens(page, 'student family home', testInfo);
    await page.context().close();
  });
});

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
      // theme.js follows the scheme on its change event: read the colours once it has.
      await expect(page.locator('html')).toHaveAttribute('data-theme', scheme);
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
    if (await sheet.isHidden()) await button.click(); // a capture's wider screens close the sheet (UI_SCREENSHOTS)

    await close.click();
    await expect(sheet, 'Close closes the sheet').toBeHidden();
    await expect(button).toHaveAttribute('aria-expanded', 'false');
    await expect(button, 'focus returns to Menu after Close').toBeFocused();

    await page.setViewportSize({ width: 1280, height: 800 });
    await expect(close, 'no Close in the desktop bar').toBeHidden();
    await page.context().close();
  });
});

test.describe('the sheet and the screen size', () => {
  test('widening past 768px closes the open sheet and puts the menu in the bar', async ({ browser }, testInfo) => {
    const page = await homePage(browser, personas.admin);
    const button = page.getByRole('button', { name: 'Menu' });
    const sheet = page.locator('#shell-sheet');
    await button.click();
    await expect(sheet).toBeVisible();
    expect(await sheet.evaluate((el) => el.matches(':modal')), 'the sheet is modal on a phone').toBe(true);

    await page.setViewportSize({ width: 1280, height: 800 });
    await expect(sheet, 'widened, the sheet closes').toBeHidden();
    expect(await sheet.evaluate((el) => el.open), 'and is no longer open, modal or not').toBe(false);
    // Menu is out of the accessibility tree from 768px, so it is found by its class.
    await expect(page.locator('.shell-menu-button')).toHaveAttribute('aria-expanded', 'false');
    const nav = page.getByRole('navigation', { name: 'Main' });
    await expect(nav, 'the menu is in the bar').toBeVisible();
    expect(await nav.evaluate((el) => !!el.closest('header.shell-bar > .shell-nav')), 'back in the bar, out of the dialog').toBe(true);
    // Nothing is inert: a click on the page reaches it.
    await page.locator('main').click({ position: { x: 5, y: 5 } });
    await captureScreens(page, 'admin sheet closed by widening', testInfo);

    await page.setViewportSize(PHONE);
    await expect(button, 'narrowed again, Menu is back').toBeVisible();
    await button.click();
    await expect(sheet, 'and opens the sheet').toBeVisible();
    await page.context().close();
  });

  for (const width of [375, 1280]) {
    test(`at ${width}px the inline menu is navigation, not a dialog`, async ({ browser }) => {
      const page = await homePage(browser, personas.admin, { viewport: { width, height: 800 } });
      await expect(page.getByRole('dialog'), 'no dialog while the sheet is shut').toHaveCount(0);
      if (width >= 768) {
        const nav = page.getByRole('navigation', { name: 'Main' });
        await expect(nav).toBeVisible();
        expect(await nav.evaluate((el) => !!el.closest('dialog, [role="dialog"]')), 'the menu is in no dialog').toBe(false);
      } else {
        await page.getByRole('button', { name: 'Menu' }).click();
        const dialog = page.getByRole('dialog', { name: 'Menu' });
        await expect(dialog, 'the open sheet is the Menu dialog').toBeVisible();
        await expect(dialog.getByRole('navigation', { name: 'Main' }), 'holding the menu').toBeVisible();
      }
      await page.context().close();
    });
  }

  test('on a phone with script the inline menu never shows, even before the sheet script runs', async ({ browser }) => {
    // The script withheld: CSS alone (no inline menu while script is on) decides the first frames.
    const context = await browser.newContext({ storageState: personas.admin.storageState, viewport: PHONE });
    const page = await context.newPage();
    await page.route('**/js/components/nav-sheet.js', (route) => route.abort());
    await page.goto(`${personas.admin.base}/`);
    await expect(page.locator('header.shell-bar')).toBeVisible();
    await expect(page.locator('#shell-nav'), 'the inline menu is not laid out').toBeHidden();
    const bar = await page.locator('header.shell-bar').boundingBox();
    expect(bar.height, 'the bar keeps its phone height').toBeLessThanOrEqual(56);
    await context.close();
  });
});

test.describe('the shell for keyboards and screen readers', () => {
  for (const width of [375, 1280]) {
    test(`at ${width}px the first Tab is Skip to content, which reaches the page`, async ({ browser }) => {
      const page = await homePage(browser, personas.admin, { viewport: { width, height: 800 } });
      const skip = page.getByRole('link', { name: 'Skip to content' });
      const hidden = await skip.boundingBox();
      expect(hidden.width * hidden.height, 'hidden until it has focus').toBeLessThanOrEqual(1);
      await page.keyboard.press('Tab');
      await expect(skip, 'the first stop').toBeFocused();
      const shown = await skip.boundingBox();
      expect(shown.width, 'shown once focused').toBeGreaterThan(40);
      await page.keyboard.press('Enter');
      await expect(page).toHaveURL(/#main$/);
      await expect(page.locator('main#main'), 'to the main of the page').toBeVisible();

      // A page on the shell's own main, as well as the workflow layout's.
      for (const path of ['/admin/brand', '/admin-dashboard']) {
        await page.goto(`${personas.admin.base}${path}`);
        await expect(page.locator('a.shell-skip[href="#main"]')).toHaveCount(1);
        await expect(page.locator('main#main'), `${path}: the skip target`).toHaveCount(1);
      }
      await page.context().close();
    });
  }

  test('a group the home menu lists twice is one group, at 375px and 1280px', async ({ browser }) => {
    const admin = personas.admin;
    const page = await homePage(browser, admin);
    const home = (await page.locator('a.shell-brand').getAttribute('href')).replace(/^\//, '');
    const menuSql = `SELECT s.metadata -> 'menu' AS menu FROM workflows w
                       JOIN workflow_steps s ON s.workflow_id = w.id AND s.slug = w.first_step WHERE w.slug = ?`;
    const original = queryJson(testDB, admin.schema, menuSql, home)[0].menu;
    const grouped = original.filter((e) => e.group);
    const first = grouped[0];
    expect(grouped.some((e) => e.group !== first.group), 'the menu has another group to list it after').toBe(true);
    const setMenu = (menu) => execSql(testDB, admin.schema, `
      UPDATE workflow_steps s SET metadata = jsonb_set(s.metadata, '{menu}', ?::jsonb)
        FROM workflows w WHERE w.id = s.workflow_id AND s.slug = w.first_step AND w.slug = ?`, JSON.stringify(menu), home);
    // The first group named again after the others, apart from where it began.
    setMenu([...original, { slug: first.slug, label: 'Listed again', group: first.group }]);
    try {
      for (const width of [375, 1280]) {
        await page.setViewportSize({ width, height: 800 });
        await page.reload();
        const nav = await openMenu(page);
        const names = (await nav.locator('details.shell-group > summary').allTextContents()).map((t) => t.trim());
        expect(names.filter((n) => n === first.group), `${width}px: ${first.group} is one <details>`).toHaveLength(1);
        expect(new Set(names).size, `${width}px: no group name twice`).toBe(names.length);
        await openMenu(page, first.group);
        await expect(nav.locator('details[open]').getByRole('link', { name: 'Listed again', exact: true }),
          `${width}px: the entry listed again sits in its group`).toBeVisible();
        if (width < 768) await page.keyboard.press('Escape');
      }
    } finally {
      setMenu(original);
    }
    await page.context().close();
  });

  test("an htmx refusal shows the refusal, not the panel's placeholder", async ({ browser }) => {
    // Staff may not see money: the instalments panel's endpoint refuses them, as it would a panel
    // left on a page by a role change.
    const page = await homePage(browser, personas.staff);
    await page.locator('main').evaluate((main) => {
      main.insertAdjacentHTML('beforeend',
        '<div id="refused-panel" hx-get="/admin/dashboard/outstanding_instalments" hx-trigger="load" hx-swap="innerHTML">'
        + '<p>Loading payment plans…</p></div>');
      window.htmx.process(document.getElementById('refused-panel'));
    });
    const panel = page.locator('#refused-panel');
    await expect(panel.locator('[data-refusal]'), 'the refusal is swapped in').toBeVisible();
    await expect(panel).toContainText('You do not have access');
    await expect(panel).not.toContainText('Loading payment plans');
    await page.context().close();
  });

  test('the brand name is read once, with a logo', { tag: ['@route:admin_brand'] }, async ({ browser }) => {
    // The admin sets a logo through the brand page, as a tenant would.
    const admin = personas.admin;
    const page = await homePage(browser, admin, { viewport: { width: 1280, height: 800 } });
    const png = Buffer.from(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64');
    await page.goto(`${admin.base}/admin/brand`);
    await page.locator('input[name="display_name"]').fill(admin.displayName);
    await page.locator('input[name="logo"]').setInputFiles({ name: 'logo.png', mimeType: 'image/png', buffer: png });
    await page.locator('form button[type="submit"]').first().click();
    await page.waitForLoadState('networkidle');

    await page.goto(`${admin.base}/`);
    const brand = page.locator('a.shell-brand');
    await expect(brand.locator('img.brand-logo'), 'the bar shows the logo').toHaveCount(1);
    await expect(brand.locator('img.brand-logo')).toHaveAttribute('alt', '');
    await expect(brand, 'the link is named once, by the name that follows the logo').toHaveAccessibleName(admin.displayName);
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

    const menu = await page.locator('#shell-nav').boundingBox();
    const main = await page.locator('main').boundingBox();
    expect(menu.y + menu.height, 'the menu ends before the page starts').toBeLessThanOrEqual(main.y + 1);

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

test.describe('the group Account', () => {
  // The bar's group, opened as a person does, and its Sign out.
  async function signOut(page) {
    const nav = await openMenu(page, 'Account');
    await expect(nav.getByRole('link', { name: 'Add a passkey', exact: true })).toBeVisible();
    const button = nav.getByRole('button', { name: 'Sign out', exact: true });
    const box = await button.boundingBox();
    expect(box.height, 'a touch target of at least 44px').toBeGreaterThanOrEqual(44);
    await button.click();
    await expect(page.locator('header.shell-bar a[href="/auth/login"]'), 'signed out').toBeVisible();
  }

  // A session of its own: signing out must not end the one the other tests use.
  const ownPage = async (browser, p, options) => {
    const storageState = await signedInState(browser, testDB, p.schema, p.id, p.base);
    return homePage(browser, { ...p, storageState }, options);
  };

  for (const [who, p] of Object.entries(personas)) {
    test(`${who}: signs out on a phone, and Back shows no private page`, async ({ browser }, testInfo) => {
      const page = await ownPage(browser, p);
      await openMenu(page, 'Account');
      await captureScreens(page, `${who} account`, testInfo);
      await page.goto(`${p.base}/auth/register-passkey`);
      await signOut(page);
      expect(new URL(page.url()).pathname, 'on the front page').toBe('/');
      await page.goBack();
      await expect(page.locator('#register-passkey-btn'), 'the page is asked for again').toHaveCount(0);
      await expect(page.getByRole('button', { name: 'Sign out' })).toHaveCount(0);
      await expect(page).toHaveURL(/\/auth\/login\?/);
      await page.context().close();
    });
  }

  // Playwright turns off the store in which a browser keeps whole pages for Back, so the event with
  // which such a page returns is made here.
  test('a page the browser kept asks again after a sign-out in another tab, and only then', async ({ browser }) => {
    const kept = await ownPage(browser, personas.admin);
    await kept.goto(`${personas.admin.base}/admin/brand`);
    const typed = kept.locator('input[name="display_name"]');
    await typed.fill('Typed and not saved');
    const comesBack = () => kept.evaluate(() => { window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true })); });
    await comesBack();
    await kept.waitForTimeout(500);
    await expect(typed, 'signed in, what was typed is still there').toHaveValue('Typed and not saved');

    const other = await kept.context().newPage();
    await other.setViewportSize(PHONE);
    await other.goto(`${personas.admin.base}/auth/register-passkey`);
    await signOut(other);
    await comesBack();
    await expect(kept, 'signed out, it is the sign-in page').toHaveURL(/\/auth\/login$/);
    await kept.context().close();
  });

  test('signs out in the bar at 1280px', async ({ browser }) => {
    const page = await ownPage(browser, personas.admin, { viewport: { width: 1280, height: 800 } });
    await signOut(page);
    await page.context().close();
  });

  for (const width of [375, 1280]) {
    test(`signs out without JavaScript at ${width}px`, async ({ browser }) => {
      const page = await ownPage(browser, personas.parent, { viewport: { width, height: 800 }, javaScriptEnabled: false });
      await signOut(page);
      await page.context().close();
    });
  }
});
