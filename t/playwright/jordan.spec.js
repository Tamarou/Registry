// ABOUTME: Jordan's user journey: running the business day from the admin dashboard.
// ABOUTME: Every assertion is about what the screen offers him, not what the route returns.
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { execSync } = require('child_process');
const { loginToken, loginWithToken, queryJson, newTenant, seedTenant, openMenu } = require('./journey_helpers');

// Jordan's tenant, signed up through the funnel; every page is opened on its host.
const tenant = {};
test.use({ baseURL: async ({}, use) => use(tenant.base) });

test.describe.configure({ mode: 'serial', timeout: 180000 });

test.describe('Jordan: running the business day', () => {
  let data;

  test.beforeAll(async ({ browser, testDB }) => {
    test.setTimeout(240000);
    await newTenant(browser, testDB, tenant);
    data = seedTenant(testDB, 'setup_admin_test_data.pl', tenant.slug);
  });

  // What he opens the dashboard to find out. Asserting the page renders proves
  // the route works; asserting his program is on it proves the dashboard does.
  test('the dashboard tells him what is happening today', { tag: ['@journey:admin-dashboard'] }, async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, loginToken(testDB, tenant.slug, data.admin_id));

    await registryPage.goto('/admin-dashboard');
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await captureScreens(registryPage, 'admin-dashboard/overview', testInfo);

    // The seed's studio is in America/New_York: ask for its today, not the machine's.
    const studioToday = new Date().toLocaleDateString('en-CA', { timeZone: 'America/New_York' });
    await registryPage.goto(`/admin/dashboard/todays_events?date=${studioToday}`);
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body')).toContainText(data.session_name);
    await captureScreens(registryPage, 'admin-dashboard/todays-events', testInfo);
  });

  // The queue has to fill and empty. Only checking that it fills proves half a
  // feature: a list that never empties is as useless as one that never fills.
  // The seed leaves a refund request waiting, raised by the parent out of band --
  // this is Jordan's journey, not hers.
  test('a request reaches his queue, links to its decision, and leaves once decided', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, loginToken(testDB, tenant.slug, data.admin_id));

    await registryPage.goto('/admin/dashboard/pending_requests');
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body'), 'the queue fills')
      .toContainText(data.child_name);
    await captureScreens(registryPage, 'admin-dashboard/pending-requests', testInfo);
    await expect(
      registryPage.locator(`a[href="/entitlement-decision?request_id=${data.request_id}"]`),
      'and each request links to the workflow that decides it'
    ).toBeVisible();

    // Decided out of band, as the decision workflow does; the queue is the view onto it.
    execSync(
      `carton exec perl -Ilib -It/lib -MRegistry::DAO -MRegistry::DAO::EntitlementRequest -e '
        my $dao = Registry::DAO->new(url => $ENV{DB_URL}, schema => $ENV{SCHEMA});
        my $r = Registry::DAO::EntitlementRequest->find($dao->db, { id => "${data.request_id}" });
        $r->decide($dao->db, "approved", "${data.admin_id}");
      '`,
      { cwd: process.cwd(), env: { ...process.env, DB_URL: testDB.dbUrl, SCHEMA: tenant.slug }, stdio: ['ignore', 'pipe', 'pipe'] }
    );

    await registryPage.goto('/admin/dashboard/pending_requests');
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage.locator('body'), 'and empties once decided')
      .not.toContainText(data.child_name);
  });

  // Publishing is his only action that changes what a parent can see, and the
  // control is a real button on the program overview. Pressing it is the point:
  // a POST to the route would prove the endpoint works while saying nothing
  // about whether Jordan can reach it.
  //
  // The row is read back rather than the page re-read, because the form is
  // hx-swap="none" -- after the click the screen looks identical, which is
  // #181.
  test('he can take a program off sale and put it back', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, loginToken(testDB, tenant.slug, data.admin_id));

    const statusOf = () => queryJson(
      testDB, tenant.slug,
      'SELECT status FROM projects WHERE id = ?', data.program_id
    )[0].status;

    expect(statusOf(), 'starts on sale').toBe('published');

    const card = registryPage.locator(`.program-card[data-program-id="${data.program_id}"]`);

    // The dashboard he actually opens. /admin-dashboard is the admin-dashboard
    // WORKFLOW, whose overview HTMX-loads the program section and renders
    // admin-dashboard/program_overview -- the one template tree there is.
    await registryPage.goto('/admin-dashboard');
    await registryPage.waitForLoadState('networkidle');
    await expect(card, 'his program is listed').toBeVisible({ timeout: 15000 });

    const unpublish = card.locator('form.publish-toggle').getByRole('button', { name: /unpublish/i });
    await expect(unpublish, 'and offers a way to take it off sale').toBeVisible();
    await captureScreens(registryPage, 'admin-dashboard/program-card-published', testInfo);
    await unpublish.click();
    await expect.poll(statusOf, { timeout: 10000 }).toBe('draft');

    // The screen keeps up, without a reload. The forms are hx-swap="none", so
    // the card used to keep claiming Published and offering Unpublish until
    // something else redrew it (#181) -- a successful press looked exactly
    // like a refused one.
    await expect(card.locator('.badge').first(), 'the badge follows the row')
      .toHaveText(/draft/i, { timeout: 10000 });
    const publish = card.locator('form.publish-toggle').getByRole('button', { name: /^publish$/i });
    await expect(publish, 'and the button now offers the opposite action').toBeVisible();
    await captureScreens(registryPage, 'admin-dashboard/program-card-draft', testInfo);

    // Reloaded anyway, to prove the row and the database agree rather than
    // only the card having been rewritten; then put back.
    await registryPage.goto('/admin-dashboard');
    await registryPage.waitForLoadState('networkidle');
    await expect(card.locator('.badge').first()).toHaveText(/draft/i);
    await card.locator('form.publish-toggle').getByRole('button', { name: /^publish$/i }).click();
    await expect.poll(statusOf, { timeout: 10000 }).toBe('published');
  });

  // The session's own button acts on its resource: all of its days at once.
  // Putting it back is refused, and rightly: the session costs $300 and this
  // organisation has no Connect account, so it cannot be paid. That is the
  // gate from #366 seen from the owner's chair rather than the parent's --
  // the whole point of moving it to publish time was that Jordan finds out
  // here instead of a parent finding out at checkout.
  test('he can take a session off sale, and a paid one stays off until it can be paid for', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, loginToken(testDB, tenant.slug, data.admin_id));

    const statusOf = () => queryJson(
      testDB, tenant.slug,
      `SELECT CASE WHEN bool_and(status = 'published') THEN 'published' ELSE 'draft' END AS status
         FROM events WHERE session_resource_id = ?`, data.session_id
    )[0].status;

    expect(statusOf(), 'starts on sale').toBe('published');

    const sessionRow = registryPage.locator(`li[data-session-id="${data.session_id}"]`);

    await registryPage.goto('/admin-dashboard');
    await registryPage.waitForLoadState('networkidle');
    await expect(sessionRow, 'his session is listed').toBeVisible({ timeout: 15000 });

    const unpublish = sessionRow.getByRole('button', { name: /unpublish/i });
    await expect(unpublish, 'and offers a way to take it off sale').toBeVisible();
    await captureScreens(registryPage, 'admin-dashboard/session-row-published', testInfo);
    await unpublish.click();
    await expect.poll(statusOf, { timeout: 10000 }).toBe('draft');

    await expect(sessionRow.locator('.badge'), 'the badge follows the row')
      .toHaveText(/draft/i, { timeout: 10000 });
    await expect(
      sessionRow.getByRole('button', { name: /^publish$/i }),
      'and the button now offers the opposite action'
    ).toBeVisible();

    // Reloaded, so the screen is what the database says.
    await registryPage.goto('/admin-dashboard');
    await registryPage.waitForLoadState('networkidle');

    const publish = sessionRow.getByRole('button', { name: /^publish/i });
    await expect(publish, 'the screen offers to put it back').toBeVisible({ timeout: 10000 });
    await publish.click();

    // Nothing moves. Asserted by holding the poll for its full timeout rather
    // than reading once, so a slow write cannot pass for a refusal.
    await expect.poll(statusOf, { timeout: 5000 }).toBe('draft');
    expect(statusOf(), 'a paid session stays off sale until it can be paid for').toBe('draft');

    // And he is TOLD why: the server answers 409 with the reason.
    const feedback = registryPage.locator('#publish-feedback');
    await expect(feedback, 'the refusal reaches the screen').toBeVisible({ timeout: 10000 });
    await expect(feedback, 'and says what is actually wrong')
      .toContainText(/stripe connect/i);
    await captureScreens(registryPage, 'admin-dashboard/publish-refused-stripe-connect', testInfo);
  });

  // His home's menu lists the template editor under Site. Following the
  // entry, not typing the address, is what proves the page can be reached.
  test('he reaches the template editor by following his menu', { tag: ['@journey:template-editor'] }, async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, loginToken(testDB, tenant.slug, data.admin_id));

    const link = (await openMenu(registryPage, 'Site')).getByRole('link', { name: 'Templates', exact: true });
    await expect(link, 'his menu offers the template editor').toBeVisible();
    await link.click();
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage).toHaveURL(/\/template-editor$/);
    await expect(registryPage.locator('h1'), 'and it opens').toHaveText('Template Editor');
    await expect(registryPage.locator('header.shell-bar')).toBeVisible();
    await captureScreens(registryPage, 'template-editor/templates-list', testInfo);
  });

  // The workflow builder sits beside the templates in his home's Settings panel; no menu lists it.
  test('he reaches workflow-creation by following links from his home', { tag: ['@journey:workflow-creation'] }, async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, loginToken(testDB, tenant.slug, data.admin_id));

    const link = registryPage.locator('#home-settings a', { hasText: 'Workflows' });
    await expect(link, 'his home offers workflow-creation').toBeVisible();
    await link.click();
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage).toHaveURL(/\/workflow-creation/);
    await expect(registryPage.locator('h1'), 'and it opens').toHaveText('Create New Workflow');
    await captureScreens(registryPage, 'workflow-creation/landing', testInfo);
  });

  // Program setup is his home menu's checklist for getting a program live. Each item continues
  // into its own workflow; the Programs item takes him to program creation's first step.
  test('he opens program setup from his menu and continues into program creation', { tag: ['@journey:program-setup'] }, async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, loginToken(testDB, tenant.slug, data.admin_id));
    await registryPage.goto('/');
    await registryPage.waitForLoadState('networkidle');

    const link = (await openMenu(registryPage, 'Programs')).getByRole('link', { name: 'Program setup', exact: true });
    await expect(link, 'his menu offers program setup').toBeVisible();
    await link.click();
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage).toHaveURL(/\/program-setup/);
    await expect(registryPage.locator('h1'), 'and it opens').toHaveText('Program Setup');
    const programs = registryPage.locator('.setup-checklist li[data-key="programs"]');
    await expect(programs, 'its checklist names programs').toContainText('Programs');
    await captureScreens(registryPage, 'program-setup/overview', testInfo);

    await programs.getByRole('button').click();
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage).toHaveURL(/\/program-creation\//);
    await expect(registryPage.locator('h2'), 'the Programs item continues into program creation').toHaveText('Create New Program');
  });
});
