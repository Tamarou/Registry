// ABOUTME: The after-test checks' own proof: the menu sweep fails on a broken link and starts no run, and a
// ABOUTME: sign-in on the platform host fails a spec platform-journeys.json does not list with a reason.
const fs = require('fs');
const path = require('path');
const { test, expect, dispatchedTo, routeTable } = require('./fixtures/base');
const { signedInPersonas, platformJourneys, platformHostProblem, sweepMenu, isPlatformHost } = require('./fixtures/menu-sweep');
const {
  helper, queryJson, execSql, loginToken, loginWithToken, signUpTenant, seedFamily, signedInState,
} = require('./journey_helpers');

// beforeAll has no test-scoped fixtures, so it reads the shared database's URL as base.js does.
const testDB = { dbUrl: fs.readFileSync(path.join(__dirname, '.shared-db-url'), 'utf8').trim() };
const PORT = '3001';

// The personas of a scratch tenant, each { host, userId, cookies } as the fixture sees them.
const tenant = {};
const personas = {};

// Sweeps a persona's menu as the fixture does, in a context the fixture does not watch (the
// browser's own newContext, not the one it wraps for the test), so the sweep signs no one in.
const sweep = (browser, persona) => {
  const routes = routeTable();
  return sweepMenu(browser, persona, {
    port: PORT, newContext: Object.getPrototypeOf(browser).newContext, dispatchedTo: (p) => dispatchedTo(p, routes),
  });
};

const personaFrom = (storageState) => signedInPersonas(storageState.cookies)[0];

// Every place a GET could leave a run or a metering event: the tenant's schema and the platform's.
const runAndMeterCounts = (schema) => Object.fromEntries([schema, 'registry'].flatMap((s) => ['workflow_runs', 'metering_events']
  .map((table) => [`${s}.${table}`, queryJson(testDB, s, `SELECT count(*)::int AS n FROM ${table}`)[0].n])));

// The tenant's copy of a landing page, which the renderer prefers to the file.
const landing = 'user-creation/index';
const templateSql = 'SELECT content FROM templates WHERE name = ?';
const setLanding = (content) => execSql(testDB, tenant.slug, 'UPDATE templates SET content = ? WHERE name = ?', content, landing);
const breakLanding = () => setLanding('% stash status => 404;\nGone');
const mendLanding = () => setLanding(tenant.landingCopy);

test.describe.configure({ mode: 'serial' });

test.beforeAll(async ({ browser }, testInfo) => {
  testInfo.setTimeout(240000);
  const page = await browser.newPage();
  await signUpTenant(page, testDB, tenant);
  await page.close();
  const base = `http://${tenant.slug}.localhost:${PORT}`;
  const family = seedFamily(testDB, tenant.slug);
  const ids = { admin: tenant.adminId, staff: tenant.staffId, parent: family.parent, student: family.student };
  tenant.landingCopy = queryJson(testDB, tenant.slug, templateSql, landing)[0]?.content;
  for (const [who, id] of Object.entries(ids)) {
    personas[who] = personaFrom(await signedInState(browser, testDB, tenant.slug, id, base));
  }
  const platformAdmin = queryJson(testDB, 'registry', `
    SELECT tu.user_id AS id FROM tenant_users tu JOIN tenants t ON t.id = tu.tenant_id
     WHERE t.slug = 'registry' AND tu.is_primary`)[0].id;
  personas['platform admin'] = personaFrom(await signedInState(browser, testDB, 'registry', platformAdmin, `http://127.0.0.1:${PORT}`));
});

test.describe('menu sweep fails on a broken link', () => {
  test('a menu link answering 400 or above is a problem; the same menu mended is not', async ({ browser }) => {
    const admin = personas.admin;
    const clean = await sweep(browser, admin);
    expect(clean.problems, 'the signed-up tenant admin menu answers').toEqual([]);
    expect(clean.checked, 'People, a landing page, is requested').toContain('/user-creation');

    // A scratch copy of People's landing page that answers 404, then the copy put back.
    expect(tenant.landingCopy, `${tenant.slug} has its own copy of ${landing}`).toBeTruthy();
    breakLanding();
    try {
      const broken = await sweep(browser, admin);
      expect(broken.problems).toEqual(['/user-creation answers 404']);
    } finally {
      mendLanding();
    }
    expect((await sweep(browser, admin)).problems, 'mended, the menu answers again').toEqual([]);
  });

  test('the fixture fails a signed-in test whose menu has a broken link', async ({ browser }) => {
    test.fail();
    // Signed in as the admin of a tenant whose People page is broken, and left that way: the
    // fixture's sweep after the test is what fails it.
    breakLanding();
    const context = await browser.newContext();
    await context.addCookies(personas.admin.cookies);
    const page = await context.newPage();
    await page.goto(`http://${tenant.slug}.localhost:${PORT}/admin-dashboard`);
    await expect(page.locator('header.shell-bar')).toBeVisible();
  });
});

test.describe('sweep leaves no runs', () => {
  test('sweeping every persona leaves workflow_runs and metering counts unchanged', async ({ browser }) => {
    mendLanding(); // the fixture test above leaves it broken
    for (const [who, persona] of Object.entries(personas)) {
      const schema = isPlatformHost(persona.host) ? 'registry' : tenant.slug;
      const before = runAndMeterCounts(schema);
      const swept = await sweep(browser, persona);
      expect(swept.problems, `${who}: the menu answers`).toEqual([]);
      expect(runAndMeterCounts(schema), `${who}: no run or metering event outlives the sweep of ${swept.checked.join(' ')}`)
        .toEqual(before);
      if (who === 'admin') expect(swept.skipped.length, 'the admin menu has task workflows the sweep leaves alone').toBeGreaterThan(0);
    }
  });
});

test.describe('platform host needs a listed reason', () => {
  const onPlatform = [{ host: '127.0.0.1', userId: 'u1', cookies: [] }];
  const onTenant = [{ host: 'acme.localhost', userId: 'u2', cookies: [] }];

  test('only a listed spec with a reason may sign in on the platform host', () => {
    expect(isPlatformHost('127.0.0.1')).toBe(true);
    expect(isPlatformHost('localhost')).toBe(true);
    expect(isPlatformHost('acme.localhost')).toBe(false);

    expect(platformHostProblem('x.spec.js', onTenant, []), 'a tenant host needs no listing').toBeNull();
    expect(platformHostProblem('x.spec.js', [], []), 'no sign-in needs no listing').toBeNull();
    expect(platformHostProblem('x.spec.js', onPlatform, []), 'unlisted').toMatch(/x\.spec\.js signs in on the platform host .* not in platform-journeys\.json/);
    expect(platformHostProblem('x.spec.js', onPlatform, [{ spec: 'x.spec.js' }]), 'no reason').toMatch(/gives it no reason/);
    expect(platformHostProblem('x.spec.js', onPlatform, [{ spec: 'x.spec.js', reason: '  ' }]), 'a blank reason').toMatch(/gives it no reason/);
    expect(platformHostProblem('x.spec.js', onPlatform, [{ spec: 'y.spec.js', reason: 'the platform' }]), 'another spec listed').toMatch(/not in/);
    expect(platformHostProblem('x.spec.js', onPlatform, [{ spec: 'x.spec.js', reason: 'the platform admin' }]), 'listed with a reason').toBeNull();
  });

  test('a scratch copy of platform-journeys.json is read as written', () => {
    const scratch = path.join(test.info().outputPath(), 'platform-journeys.json');
    fs.writeFileSync(scratch, JSON.stringify([{ spec: 'x.spec.js', reason: '' }]));
    expect(platformHostProblem('x.spec.js', onPlatform, platformJourneys(scratch))).toMatch(/gives it no reason/);
    fs.writeFileSync(scratch, JSON.stringify([{ spec: 'x.spec.js', reason: 'the platform admin works there' }]));
    expect(platformHostProblem('x.spec.js', onPlatform, platformJourneys(scratch))).toBeNull();
  });

  test('platform-journeys.json lists real specs, once each, each with a reason', () => {
    const list = platformJourneys();
    const specs = list.map((e) => e.spec);
    expect(new Set(specs).size, 'each spec once').toBe(specs.length);
    for (const { spec, reason } of list) {
      expect(fs.existsSync(path.join(__dirname, spec)), `${spec} exists`).toBe(true);
      expect(typeof reason === 'string' && reason.trim().length > 0, `${spec} has a reason`).toBe(true);
    }
    expect(specs, 'this spec is not listed, so the test below proves the rule').not.toContain(path.basename(__filename));
  });

  test('the fixture fails an unlisted spec that signs in on the platform host', async ({ page }) => {
    test.fail();
    const platformAdmin = queryJson(testDB, 'registry', `
      SELECT tu.user_id AS id FROM tenant_users tu JOIN tenants t ON t.id = tu.tenant_id
       WHERE t.slug = 'registry' AND tu.is_primary`)[0].id;
    await loginWithToken(page, loginToken(testDB, 'registry', platformAdmin));
    await expect(page.locator('header.shell-bar')).toBeVisible();
  });
});
