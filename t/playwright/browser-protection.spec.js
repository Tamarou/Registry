// ABOUTME: Text and addresses written into a Registry page are shown as they are and never run,
// ABOUTME: and a form with data-confirm sends nothing without a yes, checked in a real browser.
const { test, expect } = require('./fixtures/base');
const { newTenant, signedInState, execSql, seedTenant, tenantBase, loginWithToken, PLATFORM } = require('./journey_helpers');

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

  test('confirm: without the script nothing can be sent', async ({ page, testDB }) => {
    await page.route('**/js/confirm.js', (route) => route.abort());
    const seen = await peoplePage(page, testDB);
    const deactivate = page.getByRole('button', { name: 'Deactivate', exact: true });
    await expect(deactivate).toBeDisabled();
    await deactivate.click({ force: true });
    await page.waitForTimeout(500);
    expect(seen.posts).toHaveLength(0);
  });

  test('confirm: a form HTMX swaps in can be sent after a yes', async ({ page, testDB }) => {
    const seen = await peoplePage(page, testDB);
    // The form as the server writes it, its button still disabled.
    const form = await page.evaluate(async () => {
      const html = await (await fetch('/user-creation')).text();
      return new DOMParser().parseFromString(html, 'text/html').querySelector('form[action$="/deactivate"]').outerHTML;
    });
    expect(form).toMatch(/<button[^>]* disabled/);
    await page.route('**/confirm-fragment', (route) => route.fulfill({ contentType: 'text/html', body: form }));
    await page.evaluate(() => window.htmx.ajax('GET', '/confirm-fragment',
      { target: 'form[action$="/deactivate"]', swap: 'outerHTML' }));
    await noThenYes(page, seen);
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
    for (const other of ['program', 'location']) {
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
    await page.selectOption('#scope', 'tenant-wide');
    await expect(page.locator('#session-selector')).toBeHidden();
    await expect(page.locator('#recipients-count')).toContainText('recipients will receive this message');
    await page.click('#send-now');
    await page.waitForLoadState('networkidle');
    expect(seen.asked).toEqual([]);
    expect(queryJson(testDB, tenant.slug,
      'SELECT scope FROM messages WHERE subject = ? AND sent_at IS NOT NULL', subject))
      .toEqual([{ scope: 'tenant-wide' }]);
    expect(seen.errors).toEqual([]);
  });

  test.describe('in New York', () => {
    test.use({ timezoneId: 'America/New_York' });

    test('messages: a message is scheduled in the sender\'s own time', async ({ page, testDB }) => {
      const subject = `Later ${uniqueTag()}`;
      const seen = await composing(page, testDB, subject);
      await page.selectOption('#scope', 'tenant-wide');
      await page.check('#schedule_later');
      await expect(page.locator('#schedule-zone')).toContainText('America/New_York');
      await page.click('#send-now');
      await page.fill('#schedule_at', '2020-07-01T10:30');
      await page.click('#send-now');
      expect(seen.asked).toEqual(['Please select a date and time for scheduling.', 'Please select a time in the future.']);
      expect(seen.posts, 'nothing is sent without a time to come').toBe(0);

      await page.fill('#schedule_at', '2099-07-01T10:30');
      await page.click('#send-now');
      await expect(page.locator('.alert-success')).toContainText('scheduled');
      const listed = page.locator('#scheduled-messages form', { hasText: subject });
      await expect(listed.locator('time')).toHaveText(/Jul 1, 2099.*10:30.AM/);
      expect(queryJson(testDB, tenant.slug,
        `SELECT sent_at, to_char(scheduled_for AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI') AS at FROM messages WHERE subject = ?`, subject))
        .toEqual([{ sent_at: null, at: '2099-07-01 14:30' }]);
      expect(seen.errors).toEqual([]);
    });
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

  // Sends the family's parent a new unread message.
  function sendUnread(testDB) {
    const subject = `Unread ${uniqueTag()}`;
    const id = helper(testDB, ['send-message', tenant.slug, tenant.adminId, tenant.family.parent, subject]);
    return { subject, id };
  }

  // The parent's inbox, and the page's script errors.
  async function openInbox(page, testDB) {
    const errors = await signIn(page, testDB, tenant.family.parent);
    await page.goto('/messages');
    return errors;
  }

  // A sent message's card on the inbox, the answer to the request its button and link send, and
  // what the server has stored.
  function inInbox(page, testDB, { subject, id }) {
    const card = page.locator('.message-card', { hasText: subject });
    return {
      card,
      button: card.getByRole('button', { name: 'Mark as Read' }),
      dot: card.locator('.item-dot'),
      link: card.getByRole('link', { name: subject }),
      answered: () => page.waitForResponse((response) =>
        new URL(response.url()).pathname === `/messages/${id}/mark_read`),
      isRead: () => queryJson(testDB, tenant.slug,
        'SELECT read_at IS NOT NULL AS read FROM message_recipients WHERE message_id = ?', id)[0].read,
    };
  }

  test('messages: Mark as Read marks the message read', async ({ page, testDB }) => {
    const [first, second] = [sendUnread(testDB), sendUnread(testDB)];
    const errors = await openInbox(page, testDB);
    const message = inInbox(page, testDB, first);
    const badge = page.locator('.unread-count');
    const unread = parseInt(await badge.textContent(), 10);

    const answered = message.answered();
    await message.button.click();
    expect((await answered).status()).toBe(200);
    await expect(message.button).toHaveCount(0);
    await expect(message.dot).toHaveCount(0);
    await expect(message.card).not.toHaveClass(/is-unread/);
    await expect(badge).toHaveText(`${unread - 1} unread`);
    expect(message.isRead()).toBeTruthy();

    await page.reload();
    await expect(message.card).toBeVisible();
    await expect(message.button).toHaveCount(0);
    await expect(message.dot).toHaveCount(0);

    // The subject's link sends the same request; opening it in a new tab keeps this page to hear the answer.
    const linked = inInbox(page, testDB, second);
    const followed = linked.answered();
    await linked.link.click({ modifiers: ['Control'] });
    expect((await followed).status(), "the link's request").toBe(200);
    expect(errors).toEqual([]);
  });

  test('messages: a refused Mark as Read leaves the message unread', async ({ page, testDB }) => {
    const sent = sendUnread(testDB);
    const errors = await openInbox(page, testDB);
    const message = inInbox(page, testDB, sent);
    // A token the session does not hold, so the server itself refuses.
    await page.locator('meta[name="csrf-token"]').evaluate((meta) => meta.setAttribute('content', 'stale'));

    const answered = message.answered();
    await message.button.click();
    const response = await answered;
    expect(response.status()).toBe(403);
    await response.finished();
    // Nothing on the page is due to change, so give the script a moment to have changed it.
    await page.waitForTimeout(500);
    await expect(message.button).toBeVisible();
    await expect(message.dot).toBeVisible();
    await expect(message.card).toHaveClass(/is-unread/);
    expect(message.isRead()).toBeFalsy();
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
      // The browser may fetch one of the layout's fonts late, when the new field first needs it.
      page.on('request', (request) => { if (request.resourceType() !== 'font') sent.push(request.url()); });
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

test.describe('forms that change as they are filled in', () => {
  const { queryJson, uniqueTag } = require('./journey_helpers');

  const nextPage = async (page) => {
    await page.locator('main button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
  };

  // The id of the workflow run whose page is open.
  const runId = (page) => new URL(page.url()).pathname.split('/')[2];

  // The indexes in the names of the fields `prefix`[index][`field`], in page order.
  const indexes = (page, prefix, field) =>
    page.locator(`[name^="${prefix}["][name$="[${field}]"]`)
      .evaluateAll((fields) => fields.map((f) => Number(f.name.match(/\[(\d+)\]/)[1])));

  // No two fields of the open form share a name or an id, and every label names a field.
  async function expectUniqueFields(page) {
    const fields = await page.locator('main form').evaluate((form) => {
      const inputs = [...form.querySelectorAll('input, select, textarea')];
      return { names: inputs.map((f) => f.name), ids: inputs.map((f) => f.id).filter(Boolean),
               strayLabels: [...form.querySelectorAll('label[for]')].filter((l) => !l.control).length };
    });
    expect(new Set(fields.names).size, `unique names in ${fields.names}`).toBe(fields.names.length);
    expect(new Set(fields.ids).size, `unique ids in ${fields.ids}`).toBe(fields.ids.length);
    expect(fields.strayLabels, 'every label names a field').toBe(0);
  }

  test.describe('on the platform host', () => {
    const members = (page) => page.locator('.team-member-card');
    const member = (name) => ({ name, email: `${name.toLowerCase()}@test.com`, user_type: 'staff' });

    // Signup's team page, with the administrator filled in. With `stored`, two members, Ada and Bea, are put in the
    // run's data first, so the server renders them: a run past this step discards what is posted to it again.
    async function teamPage(page, testDB, stored = false) {
      const tag = uniqueTag();
      await page.goto('/tenant-signup');
      await nextPage(page);
      await page.fill('input[name="name"]', `Rows ${tag}`);
      await page.fill('input[name="billing_email"]', `rows_${tag}@test.com`);
      await nextPage(page);
      if (stored) {
        execSql(testDB, 'registry', 'UPDATE workflow_runs SET data = data || ?::jsonb WHERE id = ?',
          JSON.stringify({ team_members: ['Ada', 'Bea'].map(member) }), runId(page));
        await page.reload();
        await expect(members(page)).toHaveCount(2);
      }
      await page.fill('input[name="admin_name"]', 'Row Admin');
      await page.fill('input[name="admin_email"]', `rows_${tag}@test.com`);
      await page.fill('input[name="admin_username"]', `rows_${tag}`);
    }

    // Presses Add Team Member and fills in the row it adds.
    async function addMember(page, name) {
      await page.click('#add-member-btn');
      const row = members(page).last();
      await row.getByLabel('Full Name').fill(name);
      await row.getByLabel('Email Address').fill(member(name).email);
    }

    const removeMember = (page, position) =>
      members(page).nth(position).getByRole('button', { name: 'Remove' }).click();

    // Submits the team page and expects exactly `names` on the review page and in the run.
    async function expectStored(page, testDB, names) {
      await nextPage(page);
      await expect(page).toHaveURL(/\/review$/);
      await expect(page.locator('.team-members-info .user-name')).toHaveText(names);
      const [run] = queryJson(testDB, 'registry', 'SELECT data FROM workflow_runs WHERE id = ?', runId(page));
      expect(run.data.team_members).toEqual(names.map(member));
    }

    test('forms: team members keep unique names', async ({ page, testDB }) => {
      await teamPage(page);
      await addMember(page, 'Ada');
      await addMember(page, 'Bea');
      await removeMember(page, 0);
      await addMember(page, 'Cal');
      await expectUniqueFields(page);
      await expectStored(page, testDB, ['Bea', 'Cal']);
    });

    test('forms: signup waits for the terms', async ({ page }) => {
      await teamPage(page);
      await nextPage(page);
      const create = page.locator('#create-tenant');
      const terms = page.locator('#terms-accepted');
      await expect(create).toBeDisabled();
      await terms.check();
      await expect(create).toBeEnabled();
      await terms.uncheck();
      await expect(create).toBeDisabled();
    });

    test('rows: rows the server rendered do not collide with new ones', async ({ page, testDB }) => {
      test.slow(); // two signups, up to the review page
      await teamPage(page, testDB, true);
      await expect(page.locator('[data-repeat]')).toHaveAttribute('data-next-index', '2');
      await removeMember(page, 0);
      await addMember(page, 'Cal');
      expect(await indexes(page, 'team_members', 'name')).toEqual([1, 2]);
      await expectUniqueFields(page);
      await expectStored(page, testDB, ['Bea', 'Cal']);

      // The same page with a gap: its members are at 0 and 2, so a count of them would give 2 again.
      await page.route('**/tenant-signup/*/users', async (route) => {
        if (route.request().method() !== 'GET') return route.fallback();
        const response = await route.fetch();
        const body = (await response.text())
          .replaceAll('team_members[1]', 'team_members[2]')
          .replace(/(member_(?:name|email|role))_1"/g, '$1_2"')
          .replace('data-next-index="2"', 'data-next-index="3"');
        await route.fulfill({ response, body });
      });
      await teamPage(page, testDB, true);
      expect(await indexes(page, 'team_members', 'name'), 'the page has a gap').toEqual([0, 2]);
      await removeMember(page, 0);
      await addMember(page, 'Cal');
      expect(await indexes(page, 'team_members', 'name')).toEqual([2, 3]);
      await expectUniqueFields(page);
      await expectStored(page, testDB, ['Bea', 'Cal']);
    });

    test('rows: a script loaded twice adds one row per press', async ({ page }) => {
      await teamPage(page);
      await page.addScriptTag({ url: '/js/pages/repeat-rows.js' });
      await page.click('#add-member-btn');
      await expect(members(page)).toHaveCount(1);
      await page.click('#add-member-btn');
      await expect(members(page)).toHaveCount(2);
      expect(await indexes(page, 'team_members', 'name')).toEqual([0, 1]);
      await removeMember(page, 0);
      await expect(members(page)).toHaveCount(1);
    });
  });

  test.describe('on a tenant host', () => {
    const tenant = {};
    test.use({
      baseURL: async ({}, use) => use(tenant.base),
      storageState: async ({}, use) => use(tenant.storageState),
    });

    test.beforeAll(async ({ browser, testDB }) => {
      test.setTimeout(240000);
      await newTenant(browser, testDB, tenant);
      tenant.storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
    });

    // The workflow builder's form, with its first step filled in.
    async function builderPage(page) {
      await page.goto('/workflow-creation');
      await nextPage(page);
      await page.fill('input[name="steps[0][slug]"]', 'landing');
    }

    const steps = (page) => page.locator('#steps-container .step');

    // Presses Add Another Step and names the step it adds.
    async function addStep(page, slug) {
      await page.click('#add-step');
      await steps(page).last().getByLabel('Step Slug:').fill(slug);
    }

    const removeStep = (page, position) =>
      steps(page).nth(position).getByRole('button', { name: 'Remove Step' }).click();

    test('forms: the workflow builder keeps the steps that remain', async ({ page }) => {
      await builderPage(page);
      const name = page.getByLabel('Workflow Name:');
      const slug = page.getByLabel('Workflow Slug:');
      await name.pressSequentially('Our Summer Flow!');
      await expect(slug, 'the slug follows the name as it is typed').toHaveValue('our-summer-flow');
      await slug.fill('summer');
      await name.fill('Our Winter Flow');
      await expect(slug, 'one the person typed is kept').toHaveValue('summer');

      await expect(steps(page).getByRole('button'), 'the first step cannot be removed').toHaveCount(0);
      await addStep(page, 'removed');
      await addStep(page, 'kept');
      await removeStep(page, 1);
      await nextPage(page);
      await expect(page.locator('main h1')).toHaveText('Review your workflow');
      await expect(page.locator('main dl ol li')).toHaveText(['landing', 'kept']);
    });

    test('forms: a slug the browser restores is kept', async ({ page }) => {
      await builderPage(page);
      const slug = page.getByLabel('Workflow Slug:');
      // As going Back does: the value is put back after the script has run, with no event.
      await slug.evaluate((input) => { input.value = 'restored'; });
      await page.getByLabel('Workflow Name:').fill('Our Winter Flow');
      await expect(slug).toHaveValue('restored');
    });

    test("rows: a removed row's index is never reused", async ({ page }) => {
      await builderPage(page);
      await addStep(page, 'one');
      await addStep(page, 'two');
      await removeStep(page, 1);
      await addStep(page, 'three');
      for (const field of ['slug', 'description', 'class']) {
        expect(await indexes(page, 'steps', field)).toEqual([0, 2, 3]);
      }
      await expect(steps(page).locator('h3')).toHaveText(['Step 1', 'Step 3', 'Step 4']);
      await expectUniqueFields(page);
    });

    test('forms: location buttons follow the form', async ({ page, testDB }) => {
      const tag = uniqueTag();
      const program = `Program ${tag}`;
      const places = [`Hall ${tag}`, `Yard ${tag}`];
      execSql(testDB, tenant.slug, 'INSERT INTO projects (name, slug) VALUES (?, ?)', program, `program-${tag}`);
      for (const [i, place] of places.entries()) {
        execSql(testDB, tenant.slug, 'INSERT INTO locations (name, slug, time_zone) VALUES (?, ?, ?)',
          place, `place-${i}-${tag}`, 'America/New_York');
      }

      await page.goto('/program-location-assignment');
      await page.getByRole('radio', { name: program }).check();
      await nextPage(page);

      const proceed = page.getByRole('button', { name: 'Continue' });
      const [hall, yard] = places.map((place) => page.getByRole('checkbox', { name: place }));
      await expect(proceed, 'no location is chosen').toBeDisabled();
      await hall.check();
      await expect(proceed).toBeEnabled();
      await hall.uncheck();
      await expect(proceed, 'the only location is unchosen').toBeDisabled();
      await hall.check();
      await yard.check();
      await nextPage(page);

      const generate = page.getByRole('button', { name: 'Generate Events' });
      const capacities = page.getByLabel('Capacity');
      await expect(capacities).toHaveCount(2);
      await expect(generate, 'no capacity is filled in').toBeDisabled();
      await capacities.first().fill('10');
      await expect(generate, 'one of two is filled in').toBeDisabled();
      await capacities.last().fill('12');
      await expect(generate).toBeEnabled();
      await capacities.first().fill('0');
      await expect(generate, 'a capacity of 0 is none').toBeDisabled();
    });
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
      answer();
      await expect.poll(() => seen.posts.length).toBeGreaterThan(0);
      // Not a wait for the poll to finish: a browser may drop the second once the page is submitting
      // the first completion. This gives the page time to act on an answer that does arrive.
      await page.waitForTimeout(500);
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

test.describe('policy', () => {
  const INLINE = '<script>window.ran = 1</script><img src=x onerror="window.ran = 1">';
  const REFUSED = [
    expect.objectContaining({ directive: 'script-src-attr', blocked: 'inline' }),
    expect.objectContaining({ directive: 'script-src-elem', blocked: 'inline' }),
  ];

  // Takes the refused scripts out of the fixture's list, once there are as many as `INLINE` holds.
  async function takeRefused(refusedScripts) {
    await expect.poll(() => refusedScripts.length).toBe(REFUSED.length);
    return refusedScripts.splice(0).sort((a, b) => a.directive.localeCompare(b.directive));
  }

  // Opens the terms page on `page` with INLINE written into its HTML, under the headers the app sent.
  async function openWithInline(page) {
    await page.route('**/terms', async (route) => {
      const response = await route.fetch();
      const html = await response.text();
      expect(html).toContain('</main>');
      await route.fulfill({ response, body: html.replace('</main>', `${INLINE}</main>`) });
    });
    await page.goto('/terms');
    await expect(page.locator('main img[src="x"]'), 'the text is in the page').toBeAttached();
  }

  test('policy: a script or event attribute written into a page does not run', async ({ page, refusedScripts }) => {
    await openWithInline(page);
    expect(await takeRefused(refusedScripts)).toEqual(REFUSED);
    expect(await page.evaluate(() => window.ran)).toBeUndefined();
  });

  test('policy: a script or event attribute swapped in by HTMX does not run', async ({ page, refusedScripts }) => {
    await page.goto('/tenant-signup');
    await page.route('**/inline-fragment', (route) => route.fulfill({ contentType: 'text/html', body: INLINE }));
    await page.evaluate(() => window.htmx.ajax('GET', '/inline-fragment', { target: '#main', swap: 'innerHTML' }));
    await expect(page.locator('#main script'), 'HTMX put the script into the page').toBeAttached();
    expect(await takeRefused(refusedScripts)).toEqual(REFUSED);
    expect(await page.evaluate(() => window.ran)).toBeUndefined();
  });

  test.describe('in a context the spec made', () => {
    let early;
    test.beforeAll(async ({ browser, refusedScripts }) => {
      const page = await browser.newPage({ baseURL: PLATFORM });
      await openWithInline(page);
      early = await takeRefused(refusedScripts);
      await page.close();
    });

    test('policy: a violation in a context the spec made is seen', async ({ browser, refusedScripts }) => {
      expect(early, 'in one a beforeAll made').toEqual(REFUSED);
      const context = await browser.newContext({ baseURL: PLATFORM });
      await openWithInline(await context.newPage());
      expect(await takeRefused(refusedScripts), 'in one the test made').toEqual(REFUSED);
      await context.close();
    });

    test('policy: a violation the test does not expect fails it', async ({ page }) => {
      test.fail();
      await openWithInline(page);
    });
  });
});
