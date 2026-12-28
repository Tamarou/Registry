// ABOUTME: Shared helpers for the per-persona user-journey specs.
// ABOUTME: One copy, because four copies of a login helper drift and only one of them is right.
const { execFileSync } = require('child_process');

// Run a command through the Perl side-channel, for the two things that need
// application code rather than SQL: minting a login token, and writing through
// a DAO. Reads use psql instead -- see queryJson.
function helper(testDB, args) {
  return execFileSync(
    'carton',
    ['exec', 'perl', 't/playwright/lifecycle_helpers.pl', ...args],
    { cwd: process.cwd(), env: { ...process.env, DB_URL: testDB.dbUrl }, encoding: 'utf8' }
  ).trim();
}

function loginToken(testDB, schema, userId) {
  return helper(testDB, ['login-token', schema, userId]);
}

// Reads go through psql, not the Perl side-channel. The Perl script's first act
// is to load Registry::DAO, which costs 6-9s of module compilation per call, and
// these specs make 61 reads between them -- about half of morgan.spec.js's
// runtime and lifecycle.spec.js's (#428). psql costs ~0.2s a call, and
// payment-smoke.spec.js already reads the database this way.
//
// The contract is unchanged: `?` placeholders, a schema to resolve against, a
// parsed array back.
//
// Two things about psql make this safe rather than string-slinging. It does NOT
// interpolate variables given to -c -- that string goes straight to the server
// -- so the query arrives on stdin, where the lexer does process them. And
// :'v' interpolates a value as a quoted literal while :"v" interpolates an
// identifier, each escaping what it contains, so a tenant named O'Brien Arts
// cannot change the shape of the query.
function queryJson(testDB, schema, sql, ...bind) {
  const binds = bind.map(String);

  // A `?` here is always a placeholder: no caller uses jsonb's ? / ?| / ?&
  // operators, and none has a literal ? inside a string. Counting rather than
  // trusting that, because a mismatch would otherwise interpolate the wrong
  // value into the wrong column and still return rows.
  const holes = (sql.match(/\?/g) || []).length;
  if (holes !== binds.length) {
    throw new Error(
      `queryJson: ${holes} placeholder(s) but ${binds.length} bind(s) in: ${sql}`
    );
  }

  let n = 0;
  const interpolated = sql.replace(/\?/g, () => `:'v${++n}'`);

  const args = [testDB.dbUrl, '-At', '-q', '-v', 'ON_ERROR_STOP=1', '-v', `s=${schema}`];
  binds.forEach((b, i) => args.push('-v', `v${i + 1}=${b}`));
  args.push('-f', '-');

  // search_path matches what Registry::DAO sets, so a tenant query resolves
  // against the same schema it always did.
  const script =
    'SET search_path TO :"s", public;\n'
    + `SELECT COALESCE(json_agg(t), '[]'::json)::text FROM (${interpolated}) t;\n`;

  const out = execFileSync('psql', args, {
    input: script,
    env: { ...process.env, PGCLIENTENCODING: 'UTF8' },
    encoding: 'utf8',
  }).trim();

  return JSON.parse(out);
}

function execSql(testDB, schema, sql, ...bind) {
  return helper(testDB, ['exec-sql', schema, sql, ...bind.map(String)]);
}

// Magic-link sign-in. The confirm button is a real click rather than a direct
// POST, because a journey that cannot press the button has not signed in.
async function loginWithToken(page, token, baseUrl = '') {
  await page.goto(`${baseUrl}/auth/magic/${token}`);
  await page.waitForSelector('button[type="submit"]');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');
}

// Dates are derived, never written down. A fixture pinned to a literal date
// stops testing what it says the day it expires -- see #368.
function daysFromNow(n) {
  const d = new Date();
  d.setDate(d.getDate() + n);
  return d.toISOString().split('T')[0];
}

// Prices the session a program-location-assignment run just made, the way an
// admin does: the complete page's button into session-setup, then every step
// to a published offer version at $cents with a one-time payment, no refund,
// no change and optional attendance. Leaves the page on session-setup's last
// screen.
// onStep(step), when given, is awaited once each step has rendered (and on the last one), so a caller can capture it.
async function priceSession(page, { offerName, cents, onStep }) {
  const { expect } = require('@playwright/test');
  await page.getByRole('button', { name: /Price this session in session setup/ }).first().click();
  await page.waitForLoadState('networkidle');
  for (let hops = 0; hops < 20; hops++) {
    const step = new URL(page.url()).pathname.split('/').pop();
    if (onStep) await onStep(step);
    if (step === 'complete') return;
    await expect(page.locator('body'), `session-setup ${step} renders`).not.toContainText('Internal Server Error');
    switch (step) {
      case 'sessions': await page.getByRole('button', { name: 'Continue' }).click(); break;
      case 'offer-basics':
        await page.locator('input[name="resource_ids"]').first().check();
        await page.fill('input[name="offer_name"]', offerName);
        await page.getByRole('button', { name: 'Continue' }).click(); break;
      case 'offer-price':
        await page.fill('input[name="price_cents"]', String(cents));
        await page.getByRole('button', { name: 'Continue' }).click(); break;
      case 'conditions': await page.check('input[name="sibling"][value="none"]'); await page.getByRole('button', { name: 'Continue' }).click(); break;
      case 'one-time-payment': await page.check('input[name="one_time"][value="offered"]'); await page.getByRole('button', { name: 'Continue' }).click(); break;
      case 'instalment-payment': await page.check('input[name="instalments"][value="declined"]'); await page.getByRole('button', { name: 'Continue' }).click(); break;
      case 'refund-policy': await page.check('input[name="refund"][value="none"]'); await page.getByRole('button', { name: 'Continue' }).click(); break;
      case 'change-policy': await page.check('input[name="change"][value="none"]'); await page.getByRole('button', { name: 'Continue' }).click(); break;
      case 'use-policy': await page.check('input[name="use"][value="optional_attendance"]'); await page.getByRole('button', { name: 'Continue' }).click(); break;
      case 'expiry-policy': await page.getByRole('button', { name: 'Continue' }).click(); break;
      case 'publish': await page.getByRole('button', { name: 'Publish' }).click(); break;
      default: throw new Error(`unexpected session-setup step ${step} at ${page.url()}`);
    }
    await page.waitForLoadState('networkidle');
  }
  throw new Error(`session-setup did not finish: ${page.url()}`);
}

// Opens the shell's menu as a person does and returns its Main navigation, so a caller
// selects an entry by role and name: below 768px the Menu button opens the modal sheet;
// from 768px the button is hidden and the groups are dropdowns in the bar. With `group`,
// that group's dropdown (or accordion, in the sheet) is opened too.
async function openMenu(page, group) {
  const button = page.getByRole('button', { name: 'Menu' });
  if (await button.isVisible() && (await button.getAttribute('aria-expanded')) !== 'true') await button.click();
  const nav = page.getByRole('navigation', { name: 'Main' });
  if (group) {
    const exactly = new RegExp(`^\\s*${group.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*$`);
    const details = nav.locator('details.shell-group').filter({ has: page.locator('summary', { hasText: exactly }) });
    if ((await details.getAttribute('open')) === null) await details.locator('summary').click();
  }
  return nav;
}

// Ids for what one call makes, unique across the calls of a process and across the parallel
// workers, each its own process, that share one database.
let made = 0;
const uniqueTag = () => `${Date.now()}_${process.pid}_${++made}`;

// A tenant signed up through the funnel on the platform host: an admin, and staff on its team.
// Fields `state` lacks are made unique for the call, so two calls never collide on name or slug.
// Sets state.slug, state.adminId and state.staffId from the database. onStep(name), when given,
// is awaited on each screen once it has rendered, so a caller can capture it.
async function signUpTenant(page, testDB, state = {}, { onStep = async () => {} } = {}) {
  const { expect } = require('@playwright/test');
  const tag = uniqueTag();
  state.orgName ??= `Tenant ${tag}`;
  state.adminName ??= 'Tenant Admin';
  state.adminEmail ??= `admin_${tag}@test.com`;
  state.adminUsername ??= `admin_${tag}`;
  state.staffName ??= 'Tenant Staff';
  state.staffEmail ??= `staff_${tag}@test.com`;

  await page.goto('/tenant-signup');
  await page.waitForLoadState('networkidle');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');

  await expect(page.locator('input[name="name"]')).toBeVisible({ timeout: 5000 });
  await onStep('profile');
  await page.fill('input[name="name"]', state.orgName);
  await page.fill('input[name="billing_email"]', state.adminEmail);
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');

  await expect(page.locator('input[name="admin_name"]')).toBeVisible({ timeout: 5000 });
  await page.fill('input[name="admin_name"]', state.adminName);
  await page.fill('input[name="admin_email"]', state.adminEmail);
  await page.fill('input[name="admin_username"]', state.adminUsername);
  await page.click('#add-member-btn');
  await page.fill('input[name="team_members[0][name]"]', state.staffName);
  await page.fill('input[name="team_members[0][email]"]', state.staffEmail);
  await page.selectOption('select[name="team_members[0][user_type]"]', 'staff');
  await onStep('users-with-team-member');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');

  // The review is the last page: the sentence beside the button says that pressing it accepts the terms, and the button provisions.
  await expect(page.locator('.form-actions .terms-text')).toContainText('you agree to the Terms of Service', { timeout: 5000 });
  await onStep('review');
  await expect(page.locator('#create-tenant')).toBeEnabled({ timeout: 5000 });
  await page.locator('#create-tenant').click();
  await page.waitForLoadState('networkidle', { timeout: 15000 });
  await expect(page.locator('body')).not.toContainText('Internal Server Error');
  await expect(page.locator('body')).toContainText(/your tenant is live/i, { timeout: 10000 });
  await onStep('complete');

  const tenant = queryJson(testDB, 'registry', 'SELECT slug FROM tenants WHERE name = ?', state.orgName);
  expect(tenant, `one tenant named ${state.orgName}`).toHaveLength(1);
  state.slug = tenant[0].slug;
  const idOf = (type) => queryJson(testDB, state.slug, 'SELECT id FROM users WHERE user_type = ?', type)[0]?.id;
  state.adminId = idOf('admin');
  state.staffId = idOf('staff');
  return state;
}

// A family in tenant `slug`: a parent with a child, and a student, each a member in their role.
// The student is no member of the parent's family and holds a place of their own, paid by
// themselves. Returns { parent, child, child_name, student, student_name, booking, session }.
function seedFamily(testDB, slug) {
  return JSON.parse(helper(testDB, ['seed-family', slug, uniqueTag()]));
}

// The platform host, where tenants sign up; a tenant's own host is http://<slug>.localhost:3001.
const PLATFORM = 'http://127.0.0.1:3001';
const tenantBase = (slug) => `http://${slug}.localhost:3001`;

// A tenant signed up through the funnel (signUpTenant) in a context of its own, for a beforeAll:
// sets state.base, its host, besides what signUpTenant sets.
async function newTenant(browser, testDB, state = {}) {
  const context = await browser.newContext({ baseURL: PLATFORM });
  await signUpTenant(await context.newPage(), testDB, state);
  await context.close();
  state.base = tenantBase(state.slug);
  return state;
}

// The platform admin: the platform tenant's primary member.
const platformAdminId = (testDB) => queryJson(testDB, 'registry', `
  SELECT tu.user_id AS id FROM tenant_users tu JOIN tenants t ON t.id = tu.tenant_id
   WHERE t.slug = 'registry' AND tu.is_primary`)[0].id;

// Runs t/playwright/<script> against tenant `slug`'s schema (its SCHEMA) and returns the JSON it prints.
function seedTenant(testDB, script, slug, ...args) {
  let out;
  try {
    out = execFileSync('carton', ['exec', 'perl', `t/playwright/${script}`, ...args], {
      cwd: process.cwd(), env: { ...process.env, DB_URL: testDB.dbUrl, SCHEMA: slug },
      encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], timeout: 120000,
    }).trim();
  } catch (e) {
    throw new Error(`${script} failed: ${e.stderr || e.stdout || e.message}`);
  }
  if (!out) throw new Error(`${script} printed nothing`);
  return JSON.parse(out.split('\n').pop());
}

// The browser state of `userId` signed in on `base` through a magic link, for newContext.
async function signedInState(browser, testDB, schema, userId, base) {
  const context = await browser.newContext();
  await loginWithToken(await context.newPage(), loginToken(testDB, schema, userId), base);
  const state = await context.storageState();
  await context.close();
  return state;
}

// A page signed in as `persona` ({ base, storageState }) at 375px, on their home: the page the
// brand links. Every journey starts here.
async function homePage(browser, persona, options = {}) {
  const { expect } = require('@playwright/test');
  const context = await browser.newContext({ storageState: persona.storageState, viewport: { width: 375, height: 812 }, ...options });
  const page = await context.newPage();
  await page.goto(`${persona.base}/`);
  const home = await page.locator('a.shell-brand').getAttribute('href');
  await page.goto(`${persona.base}${home}`);
  await page.waitForLoadState('networkidle');
  await expect(page.locator('header.shell-bar')).toBeVisible();
  return page;
}

// Follows the home menu's entry `name` in `group`, as a person does, and waits for its page.
async function followMenu(page, group, name) {
  const nav = await openMenu(page, group);
  await nav.getByRole('link', { name, exact: true }).click();
  await page.waitForLoadState('networkidle');
}

// The options of a phone's window. Playwright's Firefox knows a small window and touch, but not isMobile.
const phoneOf = (browser) => ({
  viewport: { width: 390, height: 844 }, hasTouch: true,
  ...(browser.browserType().name() === 'firefox' ? {} : { isMobile: true }),
});

module.exports = {
  phoneOf,
  helper, loginToken, queryJson, execSql, loginWithToken, daysFromNow, priceSession, openMenu,
  uniqueTag, signUpTenant, seedFamily, signedInState, homePage, followMenu,
  PLATFORM, tenantBase, newTenant, seedTenant, platformAdminId,
};
