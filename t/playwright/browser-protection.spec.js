// ABOUTME: Text and addresses written into a Registry page are shown as they are and never run,
// ABOUTME: and a form with data-confirm sends nothing without a yes, checked in a real browser.
const { test, expect } = require('./fixtures/base');
const { newTenant, signedInState, execSql, seedTenant, tenantBase, loginWithToken } = require('./journey_helpers');

test('a step name is shown as text, never run as HTML', async ({ page }) => {
  await page.goto('/tenant-signup');
  const seen = await page.evaluate(async () => {
    await import('/js/components/workflow-progress.js');
    window.ran = false;
    const el = document.createElement('workflow-progress');
    el.setAttribute('data-total-steps', '2');
    el.setAttribute('data-current-step', '2');
    el.setAttribute('data-step-names', '<img src=x onerror="window.ran=true">,Two');
    el.setAttribute('data-step-urls', '/one"onmouseover="window.ran=true,');
    document.body.append(el);
    await new Promise((r) => setTimeout(r, 300));
    const root = el.shadowRoot;
    return { ran: window.ran, imgs: root.querySelectorAll('img').length,
             name: root.querySelector('.step-name').textContent,
             label: root.querySelector('.step').getAttribute('aria-label'),
             handler: root.querySelector('.step').hasAttribute('onmouseover') };
  });
  expect(seen).toEqual({ ran: false, imgs: 0, handler: false,
    name: '<img src=x onerror="window.ran=true">',
    label: 'Go to completed <img src=x onerror="window.ran=true">' });
});

test('a step address off this site is not a link', async ({ page }) => {
  await page.goto('/tenant-signup');
  const steps = await page.evaluate(async () => {
    await import('/js/components/workflow-progress.js');
    // The last completed step has no address, and the one before it has one no browser can parse.
    const urls = ['https://elsewhere.example/', '//elsewhere.example/', 'javascript:window.ran=true',
      '/three', `${location.origin}/four`, 'http://[', '', ''];
    const el = document.createElement('workflow-progress');
    el.setAttribute('data-total-steps', String(urls.length));
    el.setAttribute('data-current-step', String(urls.length));
    el.setAttribute('data-step-urls', urls.join(','));
    document.body.append(el);
    return [...el.shadowRoot.querySelectorAll('.step')].map((step) =>
      [step.localName, step.getAttribute('role'), step.getAttribute('href')]);
  });
  const plain = ['div', 'text', null];
  expect(steps).toEqual([plain, plain, plain,
    ['a', 'link', '/three'], ['a', 'link', `${new URL(page.url()).origin}/four`],
    plain, plain, plain]);
});

test.describe('confirm', () => {
  const QUESTION = "O'Brien will no longer be able to sign in. "
    + 'Their attendance records and the classes they taught are kept. Continue?';
  const tenant = { staffName: "O'Brien" };
  test.use({
    baseURL: async ({}, use) => use(tenant.base),
    storageState: async ({}, use) => use(tenant.storageState),
  });

  test.beforeAll(async ({ browser, testDB }) => {
    test.setTimeout(240000);
    await newTenant(browser, testDB, tenant);
    tenant.storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
  });

  // The people page with O'Brien active, the POSTs it sends, the questions it asks, and the
  // answer the next question gets.
  async function peoplePage(page, testDB) {
    execSql(testDB, tenant.slug, 'UPDATE users SET deactivated_at = NULL WHERE id = ?', tenant.staffId);
    const seen = { posts: [], questions: [], answer: false };
    page.on('request', (request) => { if (request.method() === 'POST') seen.posts.push(request); });
    page.on('dialog', async (dialog) => {
      seen.questions.push(dialog.message());
      await (seen.answer ? dialog.accept() : dialog.dismiss());
    });
    await page.goto('/user-creation');
    return seen;
  }

  // Presses Deactivate twice, answering no and then yes: a question each time, and one POST in all.
  async function noThenYes(page, seen) {
    const deactivate = page.getByRole('button', { name: 'Deactivate', exact: true });
    await deactivate.click();
    await page.waitForLoadState('networkidle');
    expect(seen.questions).toEqual([QUESTION]);
    expect(seen.posts, 'a no sends nothing').toHaveLength(0);

    seen.answer = true;
    const answered = page.waitForResponse((response) => response.request().method() === 'POST');
    await deactivate.click();
    await answered;
    await page.waitForLoadState('networkidle');
    expect(seen.questions).toEqual([QUESTION, QUESTION]);
    expect(seen.posts, 'a yes sends once').toHaveLength(1);
    expect(new URL(seen.posts[0].url()).pathname).toBe(`/admin/people/${tenant.staffId}/deactivate`);
  }

  // Puts a copy of the deactivate form, with `attributes` added, in the form's place.
  const replaceForm = (page, attributes = {}) =>
    page.locator('form[action$="/deactivate"]').evaluate((form, extra) => {
      const copy = form.cloneNode(true);
      for (const [name, value] of Object.entries(extra)) copy.setAttribute(name, value);
      form.replaceWith(copy);
      window.htmx.process(copy);
    }, attributes);

  test('confirm: a no sends nothing and a yes sends once', async ({ page, testDB }) => {
    const seen = await peoplePage(page, testDB);
    await noThenYes(page, seen);
    await expect(page.getByText("O'Brien can no longer sign in.")).toBeVisible();
  });

  test('confirm: a form added to the page afterwards asks as well', async ({ page, testDB }) => {
    const seen = await peoplePage(page, testDB);
    await replaceForm(page);
    await noThenYes(page, seen);
  });

  test('confirm: a no also stops a form HTMX would send', async ({ page, testDB }) => {
    const seen = await peoplePage(page, testDB);
    await replaceForm(page, { 'hx-post': `/admin/people/${tenant.staffId}/deactivate`, 'hx-swap': 'none' });
    await noThenYes(page, seen);
    expect(seen.posts[0].headers()['hx-request'], 'HTMX sent it').toBe('true');
  });
});

test.describe('sign-in', () => {
  // A new tenant's staff member: their email, a login token and the tenant's address.
  function newStaff(testDB) {
    const staff = seedTenant(testDB, 'setup_passkey_test_data.pl', 'registry', 'tenant');
    return { ...staff, base: tenantBase(staff.tenant) };
  }

  // The page shown after asking for a link. Its polls get `seen.answer`, or what it resolves to;
  // `seen` counts them and keeps the POSTs sent from the page.
  async function askForLink(page, staff, answer) {
    const seen = { answer, polls: 0, posts: [] };
    await page.route('**/auth/magic/poll/*', async (route) => {
      seen.polls++;
      const reply = await seen.answer;
      await (reply === 'offline' ? route.abort() : route.fulfill(reply));
    });
    await page.goto(`${staff.base}/auth/login`);
    await page.fill('#email', staff.email);
    await page.click('form[action="/auth/magic/request"] button[type="submit"]');
    await expect(page.locator('h1')).toHaveText('Check Your Email');
    await page.waitForLoadState();
    page.on('request', (request) => { if (request.method() === 'POST') seen.posts.push(request); });
    seen.hash = await page.locator('#poll-target').getAttribute('data-token-hash');
    expect(seen.hash).toBeTruthy();
    return seen;
  }

  // From here the page's clock moves only when told to.
  async function stopClock(page) {
    await page.clock.install({ time: 0 });
    await page.clock.pauseAt(1000);
  }

  const isPoll = (request) => /\/auth\/magic\/poll\/[^/]+$/.test(request.url());

  // Moves the clock to the next poll, which gets `answer`, and waits until its answer has arrived.
  async function nextPoll(page, seen, answer) {
    seen.answer = answer;
    const answered = page.waitForEvent(answer === 'offline' ? 'requestfailed' : 'requestfinished', isPoll);
    await page.clock.runFor(2000);
    await answered;
    await settled(page);
  }

  // Sends a request from the page and waits for its answer. By then the page has acted on every
  // earlier answer, and the requests it made before this one have been seen.
  const settled = (page) => page.evaluate(async () => {
    await (await fetch('/js/confirm.js', { cache: 'no-store' })).text();
  });

  test('sign-in: a verified magic link completes once', async ({ page, testDB }) => {
    // The completion is held for two more polls' time, so the page is still there to send a second.
    await page.route('**/auth/magic/poll/*/complete', async (route) => {
      await new Promise((resolve) => { setTimeout(resolve, 4500); });
      await route.continue();
    });
    const completed = page.waitForResponse('**/auth/magic/poll/*/complete');
    const seen = await askForLink(page, newStaff(testDB), { json: { status: 'verified' } });
    const token = await page.locator('#poll-form input[name="csrf_token"]').inputValue();
    expect(token).toBeTruthy();

    expect((await completed).status(), 'the server accepts the token').toBe(200);
    expect(seen.polls, 'the polling has stopped').toBe(1);
    expect(seen.posts.map((post) => new URL(post.url()).pathname))
      .toEqual([`/auth/magic/poll/${seen.hash}/complete`]);
    expect(seen.posts[0].postDataJSON()).toEqual({ csrf_token: token });
  });

  test('sign-in: overlapping verified answers complete once', async ({ page, testDB }) => {
    // An empty answer leaves the page in place, free to send a second completion.
    await page.route('**/auth/magic/poll/*/complete', (route) => route.fulfill({ status: 204 }));
    await stopClock(page);
    const seen = await askForLink(page, newStaff(testDB));
    const release = [];
    for (const polls of [1, 2]) {
      seen.answer = new Promise((resolve) => { release.push(() => resolve({ json: { status: 'verified' } })); });
      await page.clock.runFor(2000);
      await expect.poll(() => seen.polls).toBe(polls);
    }

    for (const answer of release) {
      const answered = page.waitForEvent('requestfinished', isPoll);
      answer();
      await answered;
      await expect.poll(() => seen.posts.length).toBeGreaterThan(0);
      await settled(page);
    }
    expect(seen.posts.map((post) => new URL(post.url()).pathname))
      .toEqual([`/auth/magic/poll/${seen.hash}/complete`]);
  });

  test('sign-in: an unopened magic link completes nothing', async ({ page, testDB }) => {
    const staff = newStaff(testDB);
    await stopClock(page);
    for (const last of ['consumed', 'not_found']) {
      const seen = await askForLink(page, staff);
      const url = page.url();
      const answers = [{ json: { status: 'pending' } }, 'offline', { status: 500, body: 'no' }, { json: {} },
        { json: { status: last } }];
      for (const answer of answers) await nextPoll(page, seen, answer);

      await page.clock.runFor(10000);
      await settled(page);
      expect(seen.polls, `every other answer polls again, ${last} does not`).toBe(answers.length);
      expect(seen.posts).toEqual([]);
      expect(page.url()).toBe(url);
      await expect(page.locator('h1')).toHaveText('Check Your Email');
      await page.unrouteAll();
    }
  });

  test('sign-in: the passkey buttons are set up', async ({ page, testDB }) => {
    const staff = newStaff(testDB);
    await page.goto(`${staff.base}/auth/login`);
    await page.click('#passkey-login-btn');
    await expect(page.locator('#passkey-login-message')).toHaveText('Enter your email address first.');

    await loginWithToken(page, staff.token, staff.base);
    await page.goto(`${staff.base}/auth/register-passkey`);
    const begun = page.waitForRequest('**/auth/webauthn/register/begin');
    await page.click('#register-passkey-btn');
    expect((await begun).method()).toBe('POST');
  });
});
