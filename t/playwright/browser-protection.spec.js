// ABOUTME: Text and addresses written into a Registry page are shown as they are and never run,
// ABOUTME: and a form with data-confirm sends nothing without a yes, checked in a real browser.
const { test, expect } = require('./fixtures/base');
const { newTenant, signedInState, execSql } = require('./journey_helpers');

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

test.describe('csrf', () => {
  // Opens a page on the shell and swaps in, through HTMX, a form that starts a signup. The
  // server puts a token in every form it renders, so this fragment is one it did not: only the
  // shell's script can give the form its token. Returns the form, its address, the page's token
  // and the headers HTMX sent.
  async function swapInForm(page) {
    await page.goto('/tenant-signup');
    const action = await page.locator('form.start-form').getAttribute('action');
    const token = await page.locator('meta[name="csrf-token"]').getAttribute('content');
    expect(token).toBeTruthy();

    let headers;
    await page.route('**/csrf-fragment', (route) => {
      headers = route.request().headers();
      return route.fulfill({
        contentType: 'text/html',
        body: `<form id="swapped" method="post" action="${action}"><button>Start from the swap</button></form>`,
      });
    });
    await page.evaluate(() => window.htmx.ajax('GET', '/csrf-fragment', { target: '#main', swap: 'innerHTML' }));
    const form = page.locator('#main form#swapped');
    await expect(form).toBeVisible();
    return { form, action, token, headers };
  }

  test('csrf: a form added by an HTMX swap carries the token', async ({ page }) => {
    const { form, token, headers } = await swapInForm(page);
    const field = form.locator('input[type="hidden"][name="csrf_token"]');
    await expect(field).toHaveCount(1);
    await expect(field).toHaveValue(token);
    expect(headers['hx-request'], 'HTMX sent the request').toBe('true');
    expect(headers['x-csrf-token'], 'with the token').toBe(token);
  });

  test('csrf: a swapped-in form is accepted by the server', async ({ page }) => {
    const { form, action } = await swapInForm(page);
    const refused = await page.request.post(action, { form: { csrf_token: 'wrong' }, maxRedirects: 0 });
    expect(refused.status(), 'the route refuses a wrong token').toBe(403);
    expect(await refused.text()).toBe('CSRF token validation failed');

    const answered = page.waitForResponse((response) => response.request().method() === 'POST');
    await form.getByRole('button').click();
    expect((await answered).status(), 'the form is taken, and the signup starts').toBe(302);
    await expect(page).toHaveURL(/\/tenant-signup\/[^/]+\/profile$/);
  });
});
