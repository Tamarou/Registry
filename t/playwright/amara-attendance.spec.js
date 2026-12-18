// ABOUTME: End-to-end browser test for Amara's teacher attendance journey.
// ABOUTME: Tests dashboard access, the register of a session day, and marking present or absent on it.

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { queryJson, openMenu } = require('./journey_helpers');
const { execSync } = require('child_process');

test.describe.configure({ mode: 'serial', timeout: 120000 });

function seedTeacherData(testDB) {
  const output = execSync(
    'carton exec perl t/playwright/setup_teacher_test_data.pl',
    {
      cwd: process.cwd(),
      env: { ...process.env, DB_URL: testDB.dbUrl },
      encoding: 'utf8',
    }
  ).trim();

  if (!output) {
    throw new Error('setup_teacher_test_data.pl produced no output');
  }
  return JSON.parse(output);
}

// Mint a fresh single-use magic link token for the given user.
// Magic link tokens are single-use; call this right before each loginWithToken.
// Perl sigils must be escaped with \\$ so the shell does not consume them.
function freshToken(testDB, userId) {
  const script = `
    use lib qw(lib t/lib);
    use Registry::DAO;
    use Registry::DAO::MagicLinkToken;
    my \\$dao = Registry::DAO->new(url => '${testDB.dbUrl}');
    my \\$db  = \\$dao->db;
    my (undef, \\$pt) = Registry::DAO::MagicLinkToken->generate(\\$db, {
        user_id    => '${userId}',
        purpose    => 'login',
        expires_in => 24,
    });
    print \\$pt;
  `;

  const plaintext = execSync(
    `carton exec perl -e "${script.trim().replace(/\n\s*/g, ' ')}"`,
    { cwd: process.cwd(), encoding: 'utf8' }
  ).trim();

  if (!plaintext) {
    throw new Error('freshToken: empty output from Perl helper');
  }
  return plaintext;
}

async function loginWithToken(page, token) {
  await page.goto(`/auth/magic/${token}`);
  await page.waitForSelector('button[type="submit"]');
  await page.click('button[type="submit"]');
  await page.waitForLoadState('networkidle');
}

// ===========================================================================
// Amara's Teacher Attendance Journey
// ===========================================================================
test.describe('Amara teacher attendance journey', () => {
  let testData;

  test.beforeAll(async ({ testDB }) => {
    testData = seedTeacherData(testDB);
  });

  test('Amara logs in via magic link', async ({ registryPage, testDB }) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.teacher_id));

    // Every URL contains a slash, so the assertion this replaces was true of the
    // login page, the error page and a 500 alike. Being signed in means a page
    // that requires it renders her own, so that is what gets asserted.
    await registryPage.goto('/teacher/');
    await expect(registryPage).not.toHaveURL(/\/auth\//);
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator(`a[href*="/teacher/attendance/"]`).first())
      .toBeVisible({ timeout: 10000 });
  });

  test('Amara lands on her home from the teacher page', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.teacher_id));
    await registryPage.goto('/teacher/');

    // The teacher page is the admin and staff home now, with her classes on it.
    await expect(registryPage).toHaveURL(/\/admin-dashboard$/);
    await expect(registryPage.locator('header.shell-bar')).toBeVisible();
    await expect(registryPage).toHaveTitle(/Admin Dashboard/);
    await expect(registryPage.locator('#home-events')).toContainText('My Classes');
    await captureScreens(registryPage, 'teacher-dashboard/overview', testInfo);
  });

  test('Amara sees navigation with staff links', async ({ registryPage, testDB }) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.teacher_id));
    await registryPage.goto('/teacher/');

    // The brand takes her home; the bar carries her home's menu
    await expect(registryPage.locator('a.shell-brand')).toHaveAttribute('href', '/admin-dashboard');
    const menu = await openMenu(registryPage, 'Today');
    await expect(menu.getByRole('link', { name: 'Day view', exact: true })).toBeVisible();

    // Staff should NOT see admin-only domains link
    await expect(registryPage.locator('a[href="/admin/domains"]')).toHaveCount(0);
  });

  test('Amara can view attendance page for her event', async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.teacher_id));
    await registryPage.goto(`/teacher/attendance/${testData.event_id}`);

    await expect(registryPage).toHaveTitle(/Take Attendance/);
    await captureScreens(registryPage, 'teacher-dashboard/attendance-register', testInfo);
  });

  test('Amara can navigate from dashboard to attendance', async ({ registryPage, testDB }) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.teacher_id));
    await registryPage.goto('/teacher/');

    // Required, not conditional. The seed puts a class on today at the current
    // time, so a dashboard with no link to it is the bug -- and the branch this
    // replaces passed in exactly that case.
    const attendanceLink = registryPage.locator(`a[href*="/teacher/attendance/"]`);
    await expect(attendanceLink.first(), "today's class is linked from the dashboard")
      .toBeVisible({ timeout: 10000 });

    await attendanceLink.first().click();
    await registryPage.waitForLoadState('networkidle');
    await expect(registryPage).toHaveURL(/teacher\/attendance/);
    await expect(registryPage).toHaveTitle(/Take Attendance/);
  });

  // The bug this test exists for: a form that looks submitted and records
  // nothing. This one presses the real button, reads the rows back out of the
  // database, and then reopens the register the way Amara does after lunch.
  test('Amara marks attendance on the real screen and it is recorded', { tag: ['@journey:admin-dashboard', '@route:teacher_attendance'] }, async ({ registryPage, testDB }, testInfo) => {
    await loginWithToken(registryPage, freshToken(testDB, testData.teacher_id));
    await registryPage.goto(`/teacher/attendance/${testData.event_id}`);

    const rows = registryPage.locator('[data-entitlement-id]');
    await expect(rows).toHaveCount(testData.entitlement_ids.length);
    await captureScreens(registryPage, 'teacher-dashboard/attendance-roster', testInfo);

    // Pick a mark per child, taking the ids from the screen rather than the
    // fixture, and mixing present with absent so a server that recorded one
    // blanket mark would fail here.
    const ids = await rows.evaluateAll((els) => els.map((el) => el.getAttribute('data-entitlement-id')));
    const expected = {};
    for (let i = 0; i < ids.length; i++) {
      const mark = i === ids.length - 1 ? 'absent' : 'present';
      await registryPage.locator(`input[name="marks[${ids[i]}]"][value="${mark}"]`).check();
      expected[ids[i]] = mark;
    }

    await registryPage.getByRole('button', { name: 'Save attendance' }).click();
    await expect(registryPage.locator('.alert-error')).toHaveCount(0);

    const recorded = queryJson(
      testDB,
      'registry',
      'SELECT entitlement_id, mark, recorded_by FROM entitlement_uses WHERE event_id = ?',
      testData.event_id
    );
    const byEntitlement = new Map(recorded.map((r) => [r.entitlement_id, r]));

    for (const id of ids) {
      expect(byEntitlement.get(id)).toMatchObject({
        mark: expected[id],
        recorded_by: testData.teacher_id,
      });
    }

    // The absence earned a make-up credit.
    const credits = queryJson(
      testDB,
      'registry',
      'SELECT count(*)::int AS n FROM entitlement_uses WHERE event_id = ? AND credit_entitlement_id IS NOT NULL',
      testData.event_id
    );
    expect(credits[0].n).toBe(1);

    // Reopening the register is the other half of taking it: each row must
    // come back carrying the mark she made.
    await registryPage.goto(`/teacher/attendance/${testData.event_id}`);
    await expect(rows).toHaveCount(ids.length);
    await captureScreens(registryPage, 'teacher-dashboard/attendance-marked-reopened', testInfo);

    for (const id of ids) {
      const checked = registryPage.locator(`[data-entitlement-id="${id}"] input:checked`);
      await expect(checked).toHaveCount(1);
      await expect(checked).toHaveValue(expected[id]);
    }
  });

});
