// ABOUTME: Journeys on a tenant's own host for the pages no other spec drives: each starts on the persona's home at 375px,
// ABOUTME: follows its menu or a home link, captures each step and asserts its result in the database; plus the helpers' own checks.
const fs = require('fs');
const path = require('path');
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const {
  helper, queryJson, execSql, daysFromNow, uniqueTag, signUpTenant, seedFamily, signedInState, homePage, followMenu, openMenu,
} = require('./journey_helpers');

// beforeAll has no test-scoped fixtures, so it reads the shared database's URL as base.js does.
const testDB = { dbUrl: fs.readFileSync(path.join(__dirname, '.shared-db-url'), 'utf8').trim() };

test.describe.configure({ timeout: 180000 });

const RUN = uniqueTag();
const state = {};
const personas = { admin: {}, staff: {}, parent: {}, student: {} };
let family;

test.beforeAll(async ({ browser }, testInfo) => {
  testInfo.setTimeout(300000);
  const page = await browser.newPage();
  await signUpTenant(page, testDB, state);
  await page.close();

  family = seedFamily(testDB, state.slug);
  const base = `http://${state.slug}.localhost:3001`;
  const ids = { admin: state.adminId, staff: state.staffId, parent: family.parent, student: family.student };
  for (const [who, p] of Object.entries(personas)) {
    Object.assign(p, { id: ids[who], base });
    p.storageState = await signedInState(browser, testDB, state.slug, p.id, base);
  }
});

const db = (sql, ...bind) => queryJson(testDB, state.slug, sql, ...bind);

// Continues the workflow form on the page and waits for the next step.
async function next(page, name = 'Continue') {
  await page.locator('#workflow-content').getByRole('button', { name, exact: true }).click();
  await page.waitForLoadState('networkidle');
  await expect(page.locator('body')).not.toContainText('Internal Server Error');
}

test.describe('the journey helpers', () => {
  test('signUpTenant is unique per call', async ({ browser }) => {
    const page = await browser.newPage();
    const second = await signUpTenant(page, testDB, {});
    await page.close();
    expect(second.orgName, 'each call names its own tenant').not.toBe(state.orgName);
    expect(second.slug, 'and gets its own slug').not.toBe(state.slug);
    for (const s of [state, second]) {
      expect(queryJson(testDB, 'registry', 'SELECT id FROM tenants WHERE slug = ?', s.slug), `one tenant ${s.slug}`).toHaveLength(1);
      expect(queryJson(testDB, s.slug, 'SELECT id FROM users WHERE id = ?', s.adminId), `${s.slug} has its admin`).toHaveLength(1);
    }
    const tags = Array.from({ length: 50 }, uniqueTag);
    expect(new Set(tags).size, 'tags made in one millisecond still differ').toBe(tags.length);
  });

  test('seedFamily student holds own booking', async () => {
    const role = (id) => queryJson(testDB, 'registry', `
      SELECT tu.role FROM tenant_users tu JOIN tenants t ON t.id = tu.tenant_id WHERE t.slug = ? AND tu.user_id = ?`,
      state.slug, id)[0]?.role;
    expect(role(family.parent), 'the parent is a member as parent').toBe('parent');
    expect(role(family.student), 'the student is a member as student').toBe('student');

    const children = db('SELECT id, child_name FROM family_members WHERE family_id = ?', family.parent);
    expect(children, "the parent's family is their child").toEqual([{ id: family.child, child_name: family.child_name }]);
    expect(db('SELECT id FROM family_members WHERE family_id = ?', family.student), 'the student has no family of their own').toHaveLength(0);
    expect(db('SELECT id FROM family_members WHERE child_name = ?', family.student_name), 'and is in no family').toHaveLength(0);

    expect(db(`SELECT e.holder_user_id, e.holder_family_member_id, e.payer_user_id, u.resource_id
                 FROM entitlements e JOIN entitlement_units u ON u.entitlement_id = e.id WHERE e.id = ?`, family.booking),
      'the student holds the booking and pays for it themselves')
      .toEqual([{ holder_user_id: family.student, holder_family_member_id: null, payer_user_id: null, resource_id: family.session }]);
    expect(db(`SELECT id FROM entitlements WHERE payer_user_id = ? OR holder_user_id = ?`, family.parent, family.parent),
      'the parent pays for nothing of the student').toHaveLength(0);
  });
});

test.describe('staff', () => {
  test('staff menu hides admin entries', async ({ browser }, testInfo) => {
    // The admin-only entries: those on the admin's menu whose workflow staff may not run.
    const adminOnly = db(`SELECT '/' || slug AS href FROM workflows WHERE roles = ARRAY['admin']::text[]`).map((r) => r.href);
    const entries = async (p) => {
      const page = await homePage(browser, p);
      const nav = await openMenu(page);
      for (const summary of await nav.locator('details.shell-group > summary').all()) {
        await openMenu(page, (await summary.textContent()).trim());
      }
      const hrefs = await nav.getByRole('link').evaluateAll((links) => links.map((a) => a.getAttribute('href')));
      return { page, hrefs };
    };
    const admin = await entries(personas.admin);
    const onAdminMenu = admin.hrefs.filter((href) => adminOnly.includes(href));
    expect(onAdminMenu.length, 'the admin menu has admin-only entries').toBeGreaterThan(0);
    await admin.page.context().close();

    const staff = await entries(personas.staff);
    await captureScreens(staff.page, 'staff menu at 375px', testInfo);
    expect(staff.hrefs.length, 'the staff menu has entries').toBeGreaterThan(0);
    expect(staff.hrefs.filter((href) => adminOnly.includes(href)), 'no admin-only entry on the staff menu').toEqual([]);
    for (const href of onAdminMenu) {
      const response = await staff.page.request.get(`${personas.staff.base}${href}`, { maxRedirects: 0 });
      expect(response.status(), `${href} answers staff 403`).toBe(403);
    }
    await staff.page.context().close();
  });
});

test.describe('in-studio classes', () => {
  // Ordered: the class is set up before it is scheduled, scheduled before it is booked, and the
  // make-up is booked before the day view marks it.
  test.describe.configure({ mode: 'serial' });
  const cls = { name: `Wheel ${RUN}`, offer: `Drop-in ${RUN}`, location: `Kiln room ${RUN}`, locationSlug: `kiln-room-${RUN}`.replace(/_/g, '-') };

  test('an admin sets up a class and publishes its offer', { tag: ['@journey:in-studio-class-setup'] }, async ({ browser }, testInfo) => {
    // The tenant has a room to hold the class in.
    execSql(testDB, state.slug, 'INSERT INTO locations (name, slug, time_zone) VALUES (?, ?, ?)', cls.location, cls.locationSlug, 'America/New_York');
    cls.locationId = db('SELECT id FROM locations WHERE slug = ?', cls.locationSlug)[0].id;

    const page = await homePage(browser, personas.admin);
    await captureScreens(page, 'in-studio-class-setup/home', testInfo);
    await followMenu(page, 'Programs', 'Class setup');
    await expect(page).toHaveURL(/\/in-studio-class-setup$/);
    await captureScreens(page, 'in-studio-class-setup/class', testInfo);
    await page.check('input[name="class_mode"][value="create"]');
    await page.fill('input[name="class_name"]', cls.name);
    await page.selectOption('select[name="location_id"]', cls.locationId);
    await page.fill('input[name="seats_per_occurrence"]', '6');
    await next(page);

    await expect(page).toHaveURL(/\/offer-basics$/);
    await captureScreens(page, 'in-studio-class-setup/offer-basics', testInfo);
    await page.fill('input[name="offer_name"]', cls.offer);
    await next(page);
    await captureScreens(page, 'in-studio-class-setup/offer-price', testInfo);
    await page.fill('input[name="price_cents"]', '4500');
    await page.fill('input[name="per_booking_cap"]', '2');
    await next(page);
    const answers = {
      'one-time-payment': 'input[name="one_time"][value="offered"]',
      'refund-policy': 'input[name="refund"][value="none"]',
      'change-policy': 'input[name="change"][value="none"]',
      'use-policy': 'input[name="use"][value="optional_attendance"]',
      'expiry-policy': 'input[name="expiry"][value="end_of_occurrence"]',
    };
    for (const [step, choice] of Object.entries(answers)) {
      await expect(page).toHaveURL(new RegExp(`/${step}$`));
      await captureScreens(page, `in-studio-class-setup/${step}`, testInfo);
      await page.check(choice);
      await next(page);
    }
    await expect(page).toHaveURL(/\/publish$/);
    await captureScreens(page, 'in-studio-class-setup/publish', testInfo);
    await next(page, 'Publish');
    await expect(page).toHaveURL(/\/complete$/);
    await expect(page.locator('#workflow-content')).toContainText(`${cls.offer} is published`);
    await captureScreens(page, 'in-studio-class-setup/complete', testInfo);

    const rows = db(`SELECT p.id, p.seats_per_occurrence, v.price_cents, v.per_booking_cap FROM offer_versions v
                       JOIN projects p ON p.id = v.class_project_id JOIN offers o ON o.id = v.offer_id
                      WHERE p.name = ? AND o.name = ? AND v.published_at IS NOT NULL`, cls.name, cls.offer);
    expect(rows.map(({ id, ...r }) => r), 'the class and its published offer, as typed')
      .toEqual([{ seats_per_occurrence: 6, price_cents: 4500, per_booking_cap: 2 }]);
    cls.id = rows[0].id;
    await page.context().close();
  });

  test('an admin schedules a week of the class', { tag: ['@journey:in-studio-schedule'] }, async ({ browser }, testInfo) => {
    const page = await homePage(browser, personas.admin);
    await followMenu(page, 'Programs', 'Class schedule');
    await expect(page).toHaveURL(/\/in-studio-schedule$/);
    await captureScreens(page, 'in-studio-schedule/schedule', testInfo);
    await page.selectOption('select[name="class_project_id"]', cls.id);
    await page.selectOption('select[name="teacher_id"]', state.staffId);
    for (const day of await page.locator('input[name="weekdays"]').all()) await day.check();
    await page.fill('input[name="start_time"]', '10:00');
    await page.fill('input[name="duration"]', '60');
    await page.fill('input[name="first_date"]', daysFromNow(2));
    await page.fill('input[name="last_date"]', daysFromNow(8));
    await next(page, 'Generate occurrences');
    await expect(page).toHaveURL(/\/complete$/);
    await expect(page.locator('#workflow-content')).toContainText('7 created');
    await captureScreens(page, 'in-studio-schedule/complete', testInfo);

    const events = db(`SELECT e.teacher_id, e.location_id, e.status, e.capacity FROM events e WHERE e.project_id = ?`, cls.id);
    expect(events, 'seven published occurrences in the class\'s room, taught by staff, with its seats')
      .toEqual(Array(7).fill({ teacher_id: state.staffId, location_id: cls.locationId, status: 'published', capacity: 6 }));
    await page.context().close();
  });

  test('a parent books a class, reading its room and the terms on the way',
    { tag: ['@journey:in-studio-booking', '@route:show_location', '@route:terms'] }, async ({ browser }, testInfo) => {
      const page = await homePage(browser, personas.parent);
      await captureScreens(page, 'in-studio-booking/home', testInfo);
      await followMenu(page, 'Book', 'Book a class');
      await expect(page).toHaveURL(/\/in-studio-booking$/);
      await captureScreens(page, 'in-studio-booking/occurrence', testInfo);

      // The soonest class time: its room has a page of its own.
      const first = page.locator('#workflow-content [data-occurrence]').filter({ hasText: cls.name }).first();
      await first.getByRole('link', { name: cls.location }).click();
      await expect(page).toHaveURL(new RegExp(`/locations/${cls.locationSlug}$`));
      await expect(page.locator('main h1')).toHaveText(cls.location);
      await captureScreens(page, 'in-studio-booking/location', testInfo);
      await page.goBack();

      const occurrence = await first.locator('input[name="occurrence_id"]').getAttribute('value');
      await first.locator('input[name="occurrence_id"]').check();
      await next(page);
      await expect(page).toHaveURL(/\/offer$/);
      await captureScreens(page, 'in-studio-booking/offer', testInfo);

      await page.locator('#workflow-content').getByRole('link', { name: 'terms of service' }).click();
      await expect(page).toHaveURL(/\/terms$/);
      await captureScreens(page, 'in-studio-booking/terms', testInfo);
      await page.goBack();

      await page.locator('#workflow-content label').filter({ hasText: cls.offer }).click();
      await page.fill('input[name="count"]', '2');
      await page.check('input[name="agree_to_terms"]');
      await next(page);
      await expect(page).toHaveURL(/\/account$/);
      await captureScreens(page, 'in-studio-booking/account', testInfo);
      await next(page);
      await expect(page).toHaveURL(/\/hold$/);
      await expect(page.locator('#workflow-content')).toContainText('Total: $90.00');
      await captureScreens(page, 'in-studio-booking/hold', testInfo);
      await next(page, 'Hold and continue to payment');
      await expect(page).toHaveURL(/\/payment$/);
      await captureScreens(page, 'in-studio-booking/payment', testInfo);

      expect(db(`SELECT h.units, h.state FROM holds h JOIN workflow_runs r ON r.id = h.workflow_run_id
                  WHERE h.resource_id = ? AND r.data #>> '{user,id}' = ?`, occurrence, family.parent),
        'two seats of the class time are held for the parent while they pay').toEqual([{ units: 2, state: 'held' }]);
      await page.context().close();
    });

  test('staff book a make-up class with a child\'s credit', { tag: ['@journey:makeup-booking'] }, async ({ browser }, testInfo) => {
    // The child missed a day of a session whose use policy earns make-ups.
    Object.assign(cls, { makeup: JSON.parse(helper(testDB, ['seed-makeup-credit', state.slug, family.parent, family.child, state.staffId])) });

    const page = await homePage(browser, personas.staff);
    await followMenu(page, 'Today', 'Make-up booking');
    await expect(page).toHaveURL(/\/makeup-booking/);
    await captureScreens(page, 'makeup-booking/search', testInfo);
    await page.fill('input[name="q"]', family.child_name);
    await page.locator('#workflow-content form[method="GET"]').getByRole('button').click();
    await page.waitForLoadState('networkidle');
    await captureScreens(page, 'makeup-booking/credit', testInfo);
    await page.check(`input[name="credit_id"][value="${cls.makeup.credit}"]`);
    await next(page);
    await expect(page).toHaveURL(/\/occurrence$/);
    await captureScreens(page, 'makeup-booking/occurrence', testInfo);
    await page.check(`input[name="occurrence_id"][value="${cls.makeup.occurrence}"]`);
    await page.locator('#workflow-content form[method="POST"] button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/\/done$/);
    await expect(page.locator('main h1')).toHaveText('Make-up class booked');
    await captureScreens(page, 'makeup-booking/done', testInfo);

    expect(db('SELECT unit FROM entitlement_units WHERE entitlement_id = ? AND resource_id = ?', cls.makeup.credit, cls.makeup.occurrence),
      'the credit holds a seat in the make-up class').toHaveLength(1);
    await page.context().close();
  });

  test('staff mark the make-up present on the day view', { tag: ['@journey:in-studio-day-view'] }, async ({ browser }, testInfo) => {
    const [{ location_id: locationId, day }] = db(`
      SELECT e.location_id, to_char(e.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD') AS day
        FROM resources r JOIN events e ON e.id = r.event_id JOIN locations l ON l.id = e.location_id WHERE r.id = ?`,
    cls.makeup.occurrence);

    const page = await homePage(browser, personas.staff);
    await followMenu(page, 'Today', 'Day view');
    await expect(page).toHaveURL(/\/in-studio-day-view/);
    await captureScreens(page, 'in-studio-day-view/today', testInfo);
    const locations = page.locator('select[name="location_id"]');
    if (await locations.count()) await locations.selectOption(locationId);
    await page.fill('input[name="day"]', day);
    await page.getByRole('button', { name: 'Show' }).click();
    await page.waitForLoadState('networkidle');
    const booking = page.locator(`[data-occurrence="${cls.makeup.occurrence}"] tr[data-entitlement="${cls.makeup.credit}"]`);
    await expect(booking, "the child's make-up is on the day").toBeVisible();
    await captureScreens(page, 'in-studio-day-view/day', testInfo);
    await booking.getByRole('button', { name: 'Mark present' }).click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator(`[data-occurrence="${cls.makeup.occurrence}"] tr[data-entitlement="${cls.makeup.credit}"]`)).toContainText('Present');
    await captureScreens(page, 'in-studio-day-view/marked', testInfo);

    expect(db(`SELECT u.mark, u.recorded_by FROM entitlement_uses u JOIN events e ON e.id = u.event_id JOIN resources r ON r.event_id = e.id
                WHERE u.entitlement_id = ? AND r.id = ?`, cls.makeup.credit, cls.makeup.occurrence),
      'the make-up is used, recorded by the staff member').toEqual([{ mark: 'present', recorded_by: state.staffId }]);
    await page.context().close();
  });
});

test.describe('a tenant admin\'s money and settings', () => {
  test('an admin publishes an offer for a resource', { tag: ['@journey:offer-publishing'] }, async ({ browser }, testInfo) => {
    const offer = `Studio hire ${RUN}`;
    const resource = `Studio hire hour ${RUN}`;
    const page = await homePage(browser, personas.admin);
    await followMenu(page, 'Money', 'Payments');
    await expect(page).toHaveURL(/\/offer-publishing$/);
    await captureScreens(page, 'offer-publishing/landing', testInfo);
    await page.locator('main form button[type="submit"]').first().click();
    await page.waitForLoadState('networkidle');

    await expect(page).toHaveURL(/\/resource$/);
    await captureScreens(page, 'offer-publishing/resource', testInfo);
    await page.check('input[name="resource_mode"][value="create"]');
    await page.fill('input[name="resource_name"]', resource);
    await page.check('input[name="resource_kind"][value="finite"]');
    await page.fill('input[name="capacity"]', '3');
    await next(page);
    await expect(page).toHaveURL(/\/offer-basics$/);
    await captureScreens(page, 'offer-publishing/offer-basics', testInfo);
    await page.locator('#workflow-content label').filter({ hasText: resource }).click();
    await page.fill('input[name="offer_name"]', offer);
    await next(page);
    await captureScreens(page, 'offer-publishing/offer-price', testInfo);
    await page.fill('input[name="price_cents"]', '2500');
    await next(page);
    const answers = {
      'one-time-payment': 'input[name="one_time"][value="offered"]',
      'percentage-of-sales-payment': 'input[name="percentage_of_sales"][value="declined"]',
      'refund-policy': 'input[name="refund"][value="none"]',
      'change-policy': 'input[name="change"][value="none"]',
      'use-policy': 'input[name="use"][value="optional_attendance"]',
      'expiry-policy': 'input[name="expiry"][value="never"]',
    };
    for (const [step, choice] of Object.entries(answers)) {
      await expect(page).toHaveURL(new RegExp(`/${step}$`));
      await captureScreens(page, `offer-publishing/${step}`, testInfo);
      await page.check(choice);
      await next(page);
    }
    await expect(page).toHaveURL(/\/publish$/);
    await captureScreens(page, 'offer-publishing/publish', testInfo);
    await next(page, 'Publish');
    await captureScreens(page, 'offer-publishing/complete', testInfo);

    expect(db(`SELECT r.capacity, v.price_cents FROM offer_versions v JOIN offers o ON o.id = v.offer_id
                 JOIN resources r ON r.id = v.resource_id WHERE o.name = ? AND r.name = ? AND v.published_at IS NOT NULL`, offer, resource),
      'the offer is published for the new resource at its price').toEqual([{ capacity: 3, price_cents: 2500 }]);
    await page.context().close();
  });

  test("an admin changes a session's capacity from the programs panel", { tag: ['@route:admin_session_edit'] }, async ({ browser }, testInfo) => {
    const page = await homePage(browser, personas.admin);
    // The student's session is next summer: the programs panel lists it under Upcoming.
    await page.getByRole('button', { name: 'Upcoming', exact: true }).click();
    const row = page.locator(`li[data-session-id="${family.session}"]`);
    await expect(row, 'the session is listed').toBeVisible({ timeout: 15000 });
    await captureScreens(page, 'admin-session-edit/programs', testInfo);
    await row.getByRole('link', { name: 'Edit' }).click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(new RegExp(`/admin/sessions/${family.session}/edit$`));
    await captureScreens(page, 'admin-session-edit/edit', testInfo);
    await page.fill('input[name="capacity"]', '13');
    await page.getByRole('button', { name: 'Save changes' }).click();
    await page.waitForLoadState('networkidle');
    await captureScreens(page, 'admin-session-edit/saved', testInfo);

    expect(db('SELECT capacity FROM resources WHERE id = ?', family.session), 'the session holds 13').toEqual([{ capacity: 13 }]);
    await page.context().close();
  });

  test('an admin narrows whom messages reach', { tag: ['@route:admin_messaging'] }, async ({ browser }, testInfo) => {
    const page = await homePage(browser, personas.admin);
    await page.locator('main').getByRole('link', { name: 'Messaging', exact: true }).click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/\/admin\/messaging$/);
    await captureScreens(page, 'admin-messaging/form', testInfo);
    await page.locator('label.choice-card').filter({ hasText: 'The people paying' }).filter({ hasNotText: 'attendees' }).click();
    await page.getByRole('button', { name: 'Save' }).click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('main')).toContainText('Messaging saved.');
    await captureScreens(page, 'admin-messaging/saved', testInfo);

    expect(queryJson(testDB, 'registry', 'SELECT message_reach FROM tenants WHERE slug = ?', state.slug),
      "the tenant's messages reach the people paying").toEqual([{ message_reach: 'payers' }]);
    await page.context().close();
  });

  test('an admin disconnects a connected app', { tag: ['@route:admin_connections'] }, async ({ browser }, testInfo) => {
    // An app the admin connected: its client and the grant's refresh token.
    const app = `Notebook ${RUN}`;
    execSql(testDB, state.slug, `INSERT INTO oauth_clients (client_name, redirect_uris) VALUES (?, ARRAY['https://app.example/cb'])`, app);
    const client = db('SELECT id FROM oauth_clients WHERE client_name = ?', app)[0].id;
    const tenantId = queryJson(testDB, 'registry', 'SELECT id FROM tenants WHERE slug = ?', state.slug)[0].id;
    execSql(testDB, state.slug, `
      INSERT INTO oauth_tokens (token_hash, kind, grant_id, client_id, user_id, tenant_id, scopes, resource, expires_at)
      VALUES (?, 'refresh', gen_random_uuid(), ?, ?, ?, ARRAY['read'], 'mcp', now() + interval '30 days')`,
    `hash-${RUN}`, client, state.adminId, tenantId);

    const page = await homePage(browser, personas.admin);
    await page.locator('main').getByRole('link', { name: 'Connected apps', exact: true }).click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/\/admin\/connections$/);
    await expect(page.locator('main')).toContainText(app);
    await captureScreens(page, 'admin-connections/listed', testInfo);
    await page.locator('main tr').filter({ hasText: app }).getByRole('button').click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('main')).toContainText(`${app} is disconnected.`);
    await captureScreens(page, 'admin-connections/disconnected', testInfo);

    expect(db('SELECT revoked_at IS NOT NULL AS revoked FROM oauth_tokens WHERE client_id = ?', client),
      "the app's grant is revoked").toEqual([{ revoked: true }]);
    await page.context().close();
  });
});

test.describe('a family reads its messages', () => {
  test('a parent opens a message from their home', { tag: ['@route:messages_index', '@route:messages_show'] }, async ({ browser }, testInfo) => {
    const subject = `Studio closed ${RUN}`;
    const message = helper(testDB, ['send-message', state.slug, state.adminId, family.parent, subject]);

    const page = await homePage(browser, personas.parent);
    await page.locator('main').getByRole('link', { name: 'All messages' }).click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/\/messages$/);
    await captureScreens(page, 'messages/inbox', testInfo);
    await page.locator('main').getByRole('link', { name: subject }).click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(new RegExp(`/messages/${message}$`));
    await expect(page.locator('main')).toContainText(`About ${subject}.`);
    await captureScreens(page, 'messages/show', testInfo);

    expect(db('SELECT read_at IS NOT NULL AS read FROM message_recipients WHERE message_id = ? AND recipient_id = ?', message, family.parent),
      'the parent has read it').toEqual([{ read: true }]);
    await page.context().close();
  });
});
