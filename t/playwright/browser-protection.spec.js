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
    await expect(page.locator('#session-selector')).toBeHidden();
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
