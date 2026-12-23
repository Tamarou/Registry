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
      await name.fill('Our Summer Flow!');
      await expect(slug, 'an empty slug is filled in').toHaveValue('our-summer-flow');
      await name.fill('Our Winter Flow');
      await expect(slug, 'one that is there is kept').toHaveValue('our-summer-flow');

      await expect(steps(page).getByRole('button'), 'the first step cannot be removed').toHaveCount(0);
      await addStep(page, 'removed');
      await addStep(page, 'kept');
      await removeStep(page, 1);
      await nextPage(page);
      await expect(page.locator('main h1')).toHaveText('Review your workflow');
      await expect(page.locator('main dl ol li')).toHaveText(['landing', 'kept']);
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
