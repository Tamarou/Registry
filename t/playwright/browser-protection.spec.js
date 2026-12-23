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

test.describe('messages', () => {
  const { loginToken, loginWithToken, queryJson, seedFamily, helper, uniqueTag } = require('./journey_helpers');
  const tenant = {};
  test.use({ baseURL: async ({}, use) => use(tenant.base) });

  test.beforeAll(async ({ browser, testDB }) => {
    test.setTimeout(240000);
    await newTenant(browser, testDB, tenant);
    // The family's student holds a booking, so a tenant-wide message has someone to reach.
    tenant.family = seedFamily(testDB, tenant.slug);
  });

  // Signs `userId` in on the tenant and collects the page's script errors.
  async function signIn(page, testDB, userId) {
    const errors = [];
    page.on('pageerror', (error) => errors.push(error.message));
    await loginWithToken(page, loginToken(testDB, tenant.slug, userId), tenant.base);
    return errors;
  }

  // Each page's script does nothing, without an error, on the other page.
  async function loadElsewhere(page, script) {
    await page.addScriptTag({ url: `/js/pages/${script}.js` });
  }

  // The compose page with everything but the recipients filled in, and the questions it asks.
  async function composing(page, testDB, subject) {
    const seen = { errors: await signIn(page, testDB, tenant.adminId), asked: [], posts: 0 };
    page.on('dialog', async (dialog) => { seen.asked.push(dialog.message()); await dialog.accept(); });
    page.on('request', (request) => { if (request.method() === 'POST') seen.posts++; });
    await page.goto('/messages');
    await page.selectOption('#message_type', 'announcement');
    await page.fill('#subject', subject);
    await page.fill('#body', 'Bring food');
    return seen;
  }

  test('messages: compose asks for a session', async ({ page, testDB }) => {
    const seen = await composing(page, testDB, 'Picnic');
    await page.selectOption('#scope', 'session');
    await expect(page.locator('#session-selector')).toBeVisible();
    for (const other of ['program', 'location', 'child']) {
      await expect(page.locator(`#${other}-selector`)).toBeHidden();
    }
    await page.click('#send-now');
    expect(seen.asked).toEqual(['Please select a specific target for your message scope.']);
    expect(seen.posts, 'nothing is sent').toBe(0);
    await loadElsewhere(page, 'inbox');
    expect(seen.errors).toEqual([]);
  });

  test('messages: changing the scope does not block sending', async ({ page, testDB }) => {
    const subject = `Picnic ${uniqueTag()}`;
    const seen = await composing(page, testDB, subject);
    await page.selectOption('#scope', 'session');
    await page.selectOption('#scope', 'child-specific');
    await page.locator('#child_search').pressSequentially('Kid');
    await expect(page.locator('#child_results')).toHaveText('Child search functionality would go here');
    await page.selectOption('#scope', 'tenant-wide');
    await expect(page.locator('#recipients-count')).toContainText('recipients will receive this message');
    await page.click('#send-now');
    await page.waitForLoadState('networkidle');
    expect(seen.asked).toEqual([]);
    expect(queryJson(testDB, tenant.slug,
      'SELECT scope FROM messages WHERE subject = ? AND sent_at IS NOT NULL', subject))
      .toEqual([{ scope: 'tenant-wide' }]);
    expect(seen.errors).toEqual([]);
  });

  test('messages: the inbox filters by type', async ({ page, testDB }) => {
    const { parent } = tenant.family;
    for (const subject of ['Snow day', 'New hours']) {
      helper(testDB, ['send-message', tenant.slug, tenant.adminId, parent, subject]);
    }
    execSql(testDB, tenant.slug, "UPDATE messages SET message_type = 'announcement' WHERE subject = ?", 'Snow day');
    const errors = await signIn(page, testDB, parent);
    await page.goto('/messages');
    const titles = page.locator('.message-card .item-title');
    await expect(titles).toHaveText(['New hours', 'Snow day']);
    await page.selectOption('#type-filter', 'announcement');
    await page.click('#apply-filters');
    await expect(titles).toHaveText(['Snow day']);
    expect(new URL(page.url()).searchParams.get('type')).toBe('announcement');
    await loadElsewhere(page, 'compose-message');
    expect(errors).toEqual([]);
  });
});

// The running server makes a payment form only once Stripe has made a payment, and this run has no
// Stripe key. So each real page is rendered by render_payment_page.pl and served at an address of
// the app's own, under the app's own policy, with a stub in place of Stripe's script.
test.describe('payment', () => {
  const { execFileSync } = require('child_process');
  test.describe.configure({ timeout: 120000 });
  const KEY = 'pk_test_dummy';
  const FIRST = { account: 'acct_first', secret: 'pi_first_secret_1' };
  const SECOND = { account: 'acct_second', secret: 'pi_second_secret_2' };
  const PAGES = { 'session-checkout': 'payment', 'in-studio-booking': 'payment', 'entitlement-change': 'pay' };
  const PAY_BUTTON = '#payment-form button[type="submit"]';
  const NOT_LOADED = 'The payment form could not load. Reload the page to try again.';

  // Records what the page asks of Stripe. confirmPayment gives the next of stripeAnswers; with none
  // left it stays unanswered, as a payment that is still going through or leaving for the bank is.
  const STRIPE_STUB = `
    window.stripeCalls = window.stripeCalls || [];
    window.stripeAnswers = window.stripeAnswers || [];
    window.Stripe = function (key, options) {
      stripeCalls.push({ call: 'Stripe', key, options });
      return {
        elements(given) {
          const id = stripeCalls.push({ call: 'elements', given });
          return { id, given, create: (type) => ({ mount(place) {
            const el = typeof place === 'string' ? document.querySelector(place) : place;
            stripeCalls.push({ call: 'mount', type, place: el.id,
              disabled: el.closest('form').querySelector('button').disabled });
          } }) };
        },
        confirmPayment({ elements, confirmParams }) {
          stripeCalls.push({ call: 'confirmPayment', key, options, elements: elements.id,
            given: elements.given, confirmParams });
          return stripeAnswers.length ? Promise.resolve(stripeAnswers.shift()) : new Promise(() => {});
        },
      };
    };`;

  const rendered = {};
  function render(testDB, baseURL, workflow, payment, ...fragment) {
    const args = [`${workflow}/${PAGES[workflow]}`, baseURL, payment.account, payment.secret, ...fragment];
    return rendered[args] ??= execFileSync('carton', ['exec', 'perl', 't/playwright/render_payment_page.pl', ...args],
      { cwd: process.cwd(), env: { ...process.env, DB_URL: testDB.dbUrl }, encoding: 'utf8',
        stdio: ['ignore', 'pipe', 'pipe'] });
  }

  // Serves `html` at `path` on the app's origin, with the policy the app sends.
  async function serve(page, path, html) {
    const policy = (await page.request.get('/tenant-signup')).headers()['content-security-policy'];
    expect(policy, 'the app sends a policy').toContain('script-src');
    await page.route(path, (route) => route.fulfill({
      contentType: 'text/html; charset=utf-8', headers: { 'Content-Security-Policy': policy }, body: html }));
  }

  const answerStripe = (page) => page.route('https://js.stripe.com/v3/',
    (route) => route.fulfill({ contentType: 'text/javascript', body: STRIPE_STUB }));

  // Opens the whole page for the first payment.
  async function open(page, testDB, baseURL, workflow) {
    await serve(page, '/payment-page', render(testDB, baseURL, workflow, FIRST));
    await page.goto('/payment-page');
  }

  // Swaps the form for `payment` into the open page with HTMX, and waits for it to be ready.
  async function swap(page, testDB, baseURL, workflow, payment) {
    const path = `/payment-fragment-${payment.account}`;
    await serve(page, path, render(testDB, baseURL, workflow, payment, 'fragment'));
    await page.evaluate((url) => window.htmx.ajax('GET', url, { target: '#workflow-content', swap: 'innerHTML' }), path);
    await expect(page.locator(`#payment-form[data-client-secret="${payment.secret}"][data-ready]`)).toBeAttached();
  }

  // The calls the page has made to Stripe, all of them or those named `name`.
  const calls = (page, name) => page.evaluate(
    (wanted) => window.stripeCalls.filter(({ call }) => !wanted || call === wanted), name);

  // The confirmPayment call for `payment`, returning to the step the rendered form names.
  async function confirmation(page, baseURL, workflow, payment) {
    const returnUrl = await page.locator('#payment-form').getAttribute('data-return-url');
    expect(returnUrl).toMatch(new RegExp(`^${baseURL}/${workflow}/[0-9a-f-]{36}/${PAGES[workflow]}$`));
    return { call: 'confirmPayment', key: KEY, options: { stripeAccount: payment.account }, elements: expect.any(Number),
      given: { clientSecret: payment.secret }, confirmParams: { return_url: returnUrl } };
  }

  for (const workflow of Object.keys(PAGES)) {
    test(`payment: the form is confirmed once with the right values: ${workflow}`, async ({ page, testDB, baseURL }) => {
      await answerStripe(page);
      await open(page, testDB, baseURL, workflow);
      await expect(page.locator(PAY_BUTTON)).toBeEnabled();
      await page.locator(PAY_BUTTON).click();
      expect(await calls(page)).toEqual([
        { call: 'Stripe', key: KEY, options: { stripeAccount: FIRST.account } },
        { call: 'elements', given: { clientSecret: FIRST.secret } },
        { call: 'mount', type: 'payment', place: 'payment-element', disabled: true },
        await confirmation(page, baseURL, workflow, FIRST),
      ]);
      expect(new URL(page.url()).pathname, 'the page stays').toBe('/payment-page');
    });

    test(`payment: a form loaded by an HTMX swap is confirmed once: ${workflow}`, async ({ page, testDB, baseURL }) => {
      await answerStripe(page);
      await page.goto('/tenant-signup');
      await swap(page, testDB, baseURL, workflow, FIRST);
      // Our script running a second time over the same form adds nothing.
      await page.evaluate(() => new Promise((loaded) => {
        const again = document.createElement('script');
        again.src = '/js/pages/stripe-payment.js';
        again.onload = loaded;
        document.body.append(again);
      }));
      await page.locator(PAY_BUTTON).click();
      expect(await calls(page, 'elements')).toHaveLength(1);
      expect(await calls(page, 'confirmPayment')).toEqual([await confirmation(page, baseURL, workflow, FIRST)]);
    });

    test(`payment: with our script blocked, nothing is sent: ${workflow}`, async ({ page, testDB, baseURL }) => {
      await answerStripe(page);
      await page.route('**/js/pages/stripe-payment.js', (route) => route.abort());
      await open(page, testDB, baseURL, workflow);
      await expect(page.locator(PAY_BUTTON)).toBeDisabled();
      const sent = [];
      page.on('request', (request) => sent.push(request.url()));
      // Stripe's fields are not there, so a field of the test's own takes the Enter.
      await page.locator('#payment-element').evaluate((place) => place.append(document.createElement('input')));
      await page.locator('#payment-element input').press('Enter');
      await page.waitForTimeout(500);
      expect(sent).toEqual([]);
      expect(await calls(page)).toEqual([]);
    });

    test(`payment: with Stripe blocked, the page says so: ${workflow}`, async ({ page, testDB, baseURL }) => {
      await page.route('https://js.stripe.com/**', (route) => route.abort());
      await open(page, testDB, baseURL, workflow);
      await expect(page.getByRole('alert')).toHaveText(NOT_LOADED);
      await expect(page.locator(PAY_BUTTON)).toBeDisabled();
    });

    test(`payment: a declined card can be tried again: ${workflow}`, async ({ page, testDB, baseURL }) => {
      const shown = [];
      page.on('dialog', async (dialog) => { shown.push(dialog.message()); await dialog.accept(); });
      await answerStripe(page);
      await open(page, testDB, baseURL, workflow);
      await page.evaluate(() => window.stripeAnswers.push({ error: { message: 'Your card was declined.' } }));
      await page.locator(PAY_BUTTON).click();
      await expect.poll(() => shown).toEqual(['Your card was declined.']);
      expect(new URL(page.url()).pathname, 'the person stays on the page').toBe('/payment-page');
      await page.locator(PAY_BUTTON).click();
      const again = await confirmation(page, baseURL, workflow, FIRST);
      expect(await calls(page, 'confirmPayment')).toEqual([again, again]);
    });

    test(`payment: a replaced form pays its own payment: ${workflow}`, async ({ page, testDB, baseURL }) => {
      await answerStripe(page);
      await open(page, testDB, baseURL, workflow);
      const first = await confirmation(page, baseURL, workflow, FIRST);
      await swap(page, testDB, baseURL, workflow, SECOND);
      await page.locator(PAY_BUTTON).click();
      const second = await confirmation(page, baseURL, workflow, SECOND);
      expect(second.confirmParams, 'the forms return to different runs').not.toEqual(first.confirmParams);
      expect(await calls(page, 'confirmPayment')).toEqual([second]);
    });

    test(`payment: pressing Pay twice confirms the same payment twice: ${workflow}`, async ({ page, testDB, baseURL }) => {
      await answerStripe(page);
      await open(page, testDB, baseURL, workflow);
      await page.locator(PAY_BUTTON).click();
      await expect(page.locator(PAY_BUTTON), 'while the first is unanswered').toBeEnabled();
      await page.locator(PAY_BUTTON).click();
      expect(await calls(page, 'elements')).toEqual([{ call: 'elements', given: { clientSecret: FIRST.secret } }]);
      const confirmed = await calls(page, 'confirmPayment');
      const expected = await confirmation(page, baseURL, workflow, FIRST);
      expect(confirmed).toEqual([expected, expected]);
      expect(confirmed[1].elements, 'the same elements').toBe(confirmed[0].elements);
      await expect(page.locator(PAY_BUTTON)).toBeEnabled();
    });
  }
});
