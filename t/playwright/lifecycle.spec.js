// ABOUTME: Serial lifecycle E2E — Morgan signs up, builds and prices a program; Nancy
// ABOUTME: holds a seat for her child; Amara takes attendance — all in Morgan's tenant schema.
//
// KEEP THIS, even though morgan.spec.js and nancy.spec.js now cover their own
// legs independently. What is only here is the meta journey: the handoff.
//
// Leg 2 holds a seat in the session Leg 1 priced and published, in the tenant
// Leg 0 provisioned, up to Stripe's payment page; Leg 3 marks attendance for
// the child Leg 2 registered, on a planted PriceOps booking (the payment is
// Stripe's page, which no spec here drives). The
// per-persona specs each seed the world they need, which is what makes them
// readable alone -- and means none of them proves that one persona's output is
// the next one's input. Three features working separately is not the same
// claim as a product working.
//
// The relay is the point, not an accident of how it was written. Splitting it
// would leave the seams untested and look like a tidy-up while doing it.
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { execFileSync } = require('child_process');
// These four were duplicated here, verbatim, from the module whose own first
// line says "one copy, because four copies of a login helper drift and only one
// of them is right". The drift it warned about had already happened: the shared
// queryJson now reads through psql and this copy still paid 6-9s of Perl module
// loading per call, 26 times in this file (#428).
const { loginToken, queryJson, execSql, loginWithToken, daysFromNow, priceSession } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 180000 });

const RUN = String(Date.now());
const state = {
  orgName: `Lifecycle Arts ${RUN}`,
  morganUsername: `morgan_${RUN}`, morganEmail: `morgan_${RUN}@test.com`,
  amaraUsername: `amara_${RUN}`,   amaraEmail: `amara_${RUN}@test.com`,
  nancyUsername: `nancy_${RUN}`,   nancyEmail: `nancy_${RUN}@test.com`,
  childName: `Kid ${RUN}`,
};

test.describe('Lifecycle: Morgan -> Nancy -> Amara', () => {


  test('Leg 0: Morgan signs up and her tenant is provisioned', async ({ registryPage, testDB }, testInfo) => {
    // Clear session so we always get a fresh workflow run
    await registryPage.context().clearCookies();

    // ----------------------------------------------------------------
    // Landing step
    // ----------------------------------------------------------------
    await registryPage.goto('/tenant-signup');
    await registryPage.waitForLoadState('networkidle');
    await registryPage.click('button[type="submit"]');
    await registryPage.waitForLoadState('networkidle');

    // ----------------------------------------------------------------
    // Profile step
    // ----------------------------------------------------------------
    await expect(registryPage.locator('input[name="name"]')).toBeVisible({ timeout: 5000 });
    await registryPage.fill('input[name="name"]', state.orgName);
    await registryPage.fill('input[name="billing_email"]', state.morganEmail);
    await registryPage.click('button[type="submit"]');
    await registryPage.waitForLoadState('networkidle');

    // ----------------------------------------------------------------
    // Users step — fill Morgan's admin account and invite Amara as staff
    // ----------------------------------------------------------------
    await expect(registryPage.locator('input[name="admin_name"]')).toBeVisible({ timeout: 5000 });
    await registryPage.fill('input[name="admin_name"]', 'Morgan Admin');
    await registryPage.fill('input[name="admin_email"]', state.morganEmail);
    await registryPage.fill('input[name="admin_username"]', state.morganUsername);

    // Click "Add Team Member" to inject the dynamic card for Amara
    await registryPage.click('#add-member-btn');
    await registryPage.waitForTimeout(300); // let JS render the card

    // Fill the dynamically-inserted first team member card (index 0)
    await registryPage.fill('input[name="team_members[0][name]"]', 'Amara Teacher');
    await registryPage.fill('input[name="team_members[0][email]"]', state.amaraEmail);
    // Role select defaults to "staff"; ensure it is set explicitly
    await registryPage.selectOption('select[name="team_members[0][user_type]"]', 'staff');

    await registryPage.click('button[type="submit"]');
    await registryPage.waitForLoadState('networkidle');

    // ----------------------------------------------------------------
    // Review step — the last page. The sentence beside the button says pressing it
    // accepts the terms, and the button provisions: nobody picks a plan and nobody is asked for a card.
    // ----------------------------------------------------------------
    await expect(registryPage.locator('.form-actions .terms-text')).toContainText('you agree to the Terms of Service', { timeout: 5000 });
    const proceedBtn = registryPage.locator('#create-tenant');
    await expect(proceedBtn).toBeEnabled({ timeout: 5000 });
    await proceedBtn.click();
    await registryPage.waitForLoadState('networkidle', { timeout: 15000 });

    // ----------------------------------------------------------------
    // Completion — assert welcome page rendered
    // ----------------------------------------------------------------
    await expect(registryPage.locator('body')).not.toContainText('Internal Server Error');
    await expect(registryPage.locator('body')).toContainText(/your tenant is live/i, { timeout: 10000 });
    await captureScreens(registryPage, 'tenant-signup/complete', testInfo);

    // ----------------------------------------------------------------
    // Capture state.slug from the DB (do not derive in JS)
    // ----------------------------------------------------------------
    const slugRows = queryJson(testDB, 'registry', 'SELECT slug FROM tenants WHERE name = ?', state.orgName);
    expect(slugRows.length, 'tenant row exists in registry.tenants').toBeGreaterThan(0);
    state.slug = slugRows[0].slug;

    // Slug must be subdomain-routable: lowercase letters/digits/underscores, starts with a letter
    expect(state.slug, 'slug matches /^[a-z][a-z0-9_]+$/').toMatch(/^[a-z][a-z0-9_]+$/);

    // ----------------------------------------------------------------
    // Amara-in-tenant gate: Amara must exist in the tenant schema
    // ----------------------------------------------------------------
    const staffRows = queryJson(testDB, state.slug, 'SELECT id FROM users WHERE user_type = ?', 'staff');
    expect(staffRows.length, 'at least one staff user in tenant schema').toBeGreaterThan(0);
    state.amaraId = staffRows[0].id;

    const adminRows = queryJson(testDB, state.slug, 'SELECT id FROM users WHERE user_type = ?', 'admin');
    expect(adminRows.length, 'at least one admin user in tenant schema').toBeGreaterThan(0);
    state.morganId = adminRows[0].id;

    // ----------------------------------------------------------------
    // Workflows gate: tenant schema must include the workflows later legs need
    // ----------------------------------------------------------------
    const workflowRows = queryJson(testDB, state.slug, 'SELECT slug FROM workflows');
    const workflowSlugs = workflowRows.map(r => r.slug);
    expect(workflowSlugs, 'program-creation workflow exists').toContain('program-creation');
    expect(workflowSlugs, 'program-location-assignment workflow exists').toContain('program-location-assignment');
    expect(workflowSlugs, 'session-checkout workflow exists').toContain('session-checkout');
  });

  // ==========================================================================
  // Leg 1: Morgan builds and publishes a free program in her tenant
  // ==========================================================================
  test('Leg 1: Morgan creates a program, location, assigns + publishes, storefront shows it', { tag: ['@journey:program-location-assignment'] }, async ({ page, testDB }, testInfo) => {
    const SUB = `http://${state.slug}.localhost:3001`;

    // -----------------------------------------------------------------------
    // GATE: login on subdomain using a tenant-schema token
    // -----------------------------------------------------------------------
    const morganToken = loginToken(testDB, state.slug, state.morganId);
    await loginWithToken(page, morganToken, SUB);
    // After consuming the magic link the auth controller redirects to '/'.
    // Navigate to /admin-dashboard explicitly to confirm the session is live.
    await page.goto(`${SUB}/admin-dashboard`);
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');
    await expect(page.locator('body')).not.toContainText('An Error Occurred');
    // Confirm this is an authenticated admin page
    await expect(page.locator('meta[name="csrf-token"]')).toBeAttached();

    // -----------------------------------------------------------------------
    // Step 1: Create program via program-creation workflow
    // -----------------------------------------------------------------------
    state.programName = `Lifecycle Art ${RUN}`;

    await page.goto(`${SUB}/program-creation`);
    await page.waitForLoadState('networkidle');
    await expect(page.locator('h2')).toContainText('Create New Program');

    // Step 1a: program-type-selection
    const radio = page.locator('input[name="program_type_slug"][value="afterschool"]');
    await expect(radio).toBeVisible();
    await radio.check();
    await page.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/curriculum-details/);

    // Step 1b: curriculum-details
    await page.fill('input[name="name"]', state.programName);
    await page.fill('textarea[name="description"]', 'A free after-school art program for young artists.');
    await page.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/requirements-and-patterns/);

    // Step 1c: requirements-and-patterns (all optional — submit with defaults)
    await page.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/review-and-create/);

    // Step 1d: review-and-create
    await page.locator('button[name="confirm"][value="1"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/complete/);
    await expect(page.locator('h2')).toContainText('Program Created Successfully');

    // Capture program id
    const programRows = queryJson(testDB, state.slug, 'SELECT id FROM projects WHERE name = ?', state.programName);
    expect(programRows.length, 'program row exists in tenant schema').toBeGreaterThan(0);
    state.programId = programRows[0].id;

    // -----------------------------------------------------------------------
    // Step 2: Create a location via location-management workflow
    // -----------------------------------------------------------------------
    await page.goto(`${SUB}/location-management`);
    await page.waitForLoadState('networkidle');
    // list-or-create step: submit action=new to go to location-details
    await expect(page.locator('h1')).toContainText('Locations');
    const newLocBtn = page.locator('button[type="submit"]').filter({ hasText: /create new location/i });
    await expect(newLocBtn).toBeVisible();
    await newLocBtn.click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/location-details/);

    // location-details step: fill name + address
    await expect(page.locator('input[name="name"]')).toBeVisible();
    await page.fill('input[name="name"]', `Lifecycle Studio ${RUN}`);
    await page.selectOption('select[name="time_zone"]', 'America/New_York');
    await page.fill('input[name="street_address"]', '123 Art Lane');
    await page.fill('input[name="city"]', 'Orlando');
    await page.fill('input[name="state"]', 'FL');
    await page.fill('input[name="postal_code"]', '32801');
    await page.fill('input[name="capacity"]', '20');
    await page.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/select-contact/);

    // select-contact step: use Morgan as contact (existing user)
    await expect(page.locator('select[name="contact_id"]')).toBeVisible();
    // Pick Morgan by her user id
    await page.selectOption('select[name="contact_id"]', state.morganId);
    // contact_mode radio: 'existing' should be checked by default, confirm it
    const existingRadio = page.locator('input[name="contact_mode"][value="existing"]');
    if (await existingRadio.isVisible()) {
      await existingRadio.check();
    }
    await page.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/complete/);
    await expect(page.locator('h1')).toContainText('Location saved');

    // Capture location id from tenant schema
    const locationRows = queryJson(testDB, state.slug, 'SELECT id FROM locations WHERE name = ?', `Lifecycle Studio ${RUN}`);
    expect(locationRows.length, 'location row exists in tenant schema').toBeGreaterThan(0);
    state.locationId = locationRows[0].id;

    // -----------------------------------------------------------------------
    // Step 3: Assign + generate via program-location-assignment
    // -----------------------------------------------------------------------
    // No menu lists it: her home's programs panel links it, so she follows that link.
    await page.goto(`${SUB}/admin-dashboard`);
    await page.locator('#home-programs a[href="/program-location-assignment"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/\/program-location-assignment/);
    await expect(page.locator('h1')).toContainText('Select Program');

    // Step 3a: select-program
    const programRadio = page.locator(`input[name="project_id"][value="${state.programId}"]`);
    await expect(programRadio).toBeVisible();
    await programRadio.check();
    await page.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/choose-locations/);

    // Step 3b: choose-locations
    const locationCheckbox = page.locator(`input[name="location_ids"][value="${state.locationId}"]`);
    await expect(locationCheckbox).toBeVisible();
    await locationCheckbox.check();
    await page.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/configure-location/);

    // Step 3c: configure-location (capacity; prices are set in session setup)
    const capacityInput = page.locator(`input[name="location_configs[${state.locationId}][capacity]"]`);
    await expect(capacityInput).toBeVisible();
    await capacityInput.fill('20');

    await expect(
      page.locator(`input[name="location_configs[${state.locationId}][pricing_override]"]`),
      'configure-location no longer asks for a price'
    ).toHaveCount(0);

    await page.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/generate-events/);

    // Step 3d: generate-events
    // start_date must be within the next 7 days so Amara's teacher dashboard
    // surfaces the event in Leg 3. Use tomorrow.
    const startDate = daysFromNow(1);
    await page.fill('input[name="generation_params[start_date]"]', startDate);
    await page.fill('input[name="generation_params[duration_weeks]"]', '1');

    // Assign Amara as teacher for the location
    const teacherSelect = page.locator(`select[name="teacher_assignments[${state.locationId}]"]`);
    if (await teacherSelect.isVisible({ timeout: 2000 }).catch(() => false)) {
      await teacherSelect.selectOption(state.amaraId);
    }

    await page.locator('input[name="confirm_generation"]').check();
    await page.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page).toHaveURL(/complete/);
    await expect(page.getByRole('heading', { level: 1, name: 'Program Assignment Complete' })).toBeVisible();

    // Capture the session resource and its first day. Generation
    // writes no offer versions; an admin prices the session in session-setup.
    const sessionRows = queryJson(
      testDB, state.slug,
      'SELECT DISTINCT e.session_resource_id AS id FROM events e WHERE e.project_id = ? AND e.session_resource_id IS NOT NULL',
      state.programId
    );
    expect(sessionRows.length, 'one session resource generated').toBe(1);
    state.sessionId = sessionRows[0].id;
    await expect(page.locator('form[action*="session-setup"]').first(), 'the complete page links to session-setup').toBeVisible();

    const eventRows = queryJson(
      testDB, state.slug,
      'SELECT e.id FROM events e WHERE e.session_resource_id = ? ORDER BY e.time LIMIT 1',
      state.sessionId
    );
    expect(eventRows.length, 'at least one event generated').toBeGreaterThan(0);
    state.eventId = eventRows[0].id;

    const offerRows = queryJson(
      testDB, state.slug,
      'SELECT count(*) AS offers FROM offer_versions'
    )[0];
    expect(Number(offerRows.offers), 'generation priced nothing').toBe(0);

    // Generated sessions start as drafts: nothing is for sale until it is
    // priced and an admin publishes it.
    const draftStatus = () => queryJson(
      testDB, state.slug, 'SELECT DISTINCT status FROM events WHERE session_resource_id = ?', state.sessionId
    ).map(r => r.status);
    expect(draftStatus(), 'every day of the generated session is a draft').toEqual(['draft']);

    // -----------------------------------------------------------------------
    // Step 3e: price it in session-setup: a published offer version of $25.00.
    // -----------------------------------------------------------------------
    state.offerName = `Lifecycle Camp ${RUN}`;
    await priceSession(page, { offerName: state.offerName, cents: 2500 });
    const versionRows = queryJson(
      testDB, state.slug,
      `SELECT v.price_cents FROM offer_versions v JOIN offers o ON o.id = v.offer_id
        WHERE o.name = ? AND v.published_at IS NOT NULL`, state.offerName
    );
    expect(versionRows.map(r => Number(r.price_cents)), 'session-setup published a $25.00 version').toEqual([2500]);

    // -----------------------------------------------------------------------
    // Step 4: Publish program then session via admin API
    // -----------------------------------------------------------------------
    await page.goto(`${SUB}/admin-dashboard`);
    await page.waitForLoadState('networkidle');
    const csrfToken = await page.locator('meta[name="csrf-token"]').getAttribute('content');
    expect(csrfToken).toBeTruthy();
    const post = (path, status) => page.request.post(`${SUB}${path}`, {
      headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'X-CSRF-Token': csrfToken },
      form: { status },
    });

    const progResp = await post(`/admin/programs/${state.programId}/status`, 'published');
    expect(progResp.ok(), 'program publish response ok').toBeTruthy();
    expect((await progResp.json()).status).toBe('published');

    // A priced session needs a studio that can be paid: refused until Connect.
    const refused = await post(`/admin/sessions/${state.sessionId}/status`, 'published');
    expect(refused.status(), 'a priced session is refused while the tenant cannot be paid').toBe(409);
    expect(draftStatus(), 'and stays a draft').toEqual(['draft']);

    execSql(
      testDB, 'registry',
      `UPDATE registry.tenants
          SET stripe_connect_account_id = ?,
              stripe_charges_enabled    = TRUE,
              stripe_details_submitted  = TRUE
        WHERE slug = ?`,
      `acct_lifecycle_${RUN}`, state.slug
    );
    const sessResp = await post(`/admin/sessions/${state.sessionId}/status`, 'published');
    expect(sessResp.ok(), 'session publish response ok').toBeTruthy();
    expect((await sessResp.json()).status).toBe('published');
    expect(draftStatus(), 'every day of the session is published').toEqual(['published']);

    // -----------------------------------------------------------------------
    // Step 5: Storefront lists the session at its price (unauthenticated)
    // -----------------------------------------------------------------------
    await page.context().clearCookies();
    const storefrontRes = await page.goto(`${SUB}/`);
    expect(storefrontRes.status(), 'storefront renders').toBe(200);
    await expect(page.locator('body')).not.toContainText('Internal Server Error');
    await expect(page.locator('body')).not.toContainText('An Error Occurred');

    const card = page.locator('article').filter({ hasText: state.programName });
    await expect(card, 'the program is on the storefront').toBeVisible({ timeout: 10000 });
    await expect(card, 'at the price anyone can get').toContainText(/From \$25(\.00)?\b/);
    await expect(card.locator('a.landing-cta-button[href*="session-checkout"]'), 'with a Register link into session-checkout')
      .toHaveCount(1);
    await captureScreens(page, 'tenant-storefront/new-tenant-program', testInfo);
  });

  // ==========================================================================
  // Leg 2: Nancy discovers Morgan's program and puts her child in the session
  // ==========================================================================
  test('Leg 2: Nancy puts her child in the session and reaches payment', { tag: ['@route:magiclinksent'] }, async ({ page, testDB }, testInfo) => {
    const SUB = `http://${state.slug}.localhost:3001`;

    // -----------------------------------------------------------------------
    // Step 1: Fresh context; find Morgan's program card and click Register
    // -----------------------------------------------------------------------
    await page.context().clearCookies();
    await page.goto(`${SUB}/`);
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');

    // The storefront shows program cards; find the one for Morgan's program.
    const programCard = page.locator('article').filter({ hasText: state.programName });
    await expect(programCard).toBeVisible({ timeout: 10000 });

    // Follow the session's Register link into session-checkout.
    const registerBtn = programCard.locator('a.landing-cta-button');
    await expect(registerBtn).toBeVisible();
    await registerBtn.click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');

    // Should land on the account step of session-checkout.
    const accountCheckUrl = page.url();
    expect(accountCheckUrl, 'landed on the account step').toMatch(/\/session-checkout\/?$/);

    // -----------------------------------------------------------------------
    // Step 2: Create Nancy's account via the create_account form
    // -----------------------------------------------------------------------
    const createForm = page.locator('form:has(input[name="action"][value="create_account"])');
    await expect(createForm).toBeVisible({ timeout: 5000 });
    await captureScreens(page, 'session-checkout/account-new-parent', testInfo);
    await createForm.locator('input[name="name"]').fill(`Nancy Parent ${state.nancyUsername}`);
    await createForm.locator('input[name="email"]').fill(state.nancyEmail);
    await createForm.locator('input[name="username"]').fill(state.nancyUsername);
    await createForm.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    // Account creation redirects to /auth/magic-link-sent (not the next workflow step).
    await expect(page.locator('body')).not.toContainText('Internal Server Error');

    // -----------------------------------------------------------------------
    // Step 3: Login-then-resume
    // Nancy's account exists in the tenant schema; mint a login token and
    // authenticate her, then navigate back to the account-check URL so the
    // workflow can resume with her session active.
    // -----------------------------------------------------------------------
    const nancyRows = queryJson(testDB, state.slug,
      'SELECT id FROM users WHERE username = ?', state.nancyUsername);
    expect(nancyRows.length, 'Nancy user row in tenant schema').toBeGreaterThan(0);
    state.nancyId = nancyRows[0].id;

    const nancyToken = loginToken(testDB, state.slug, state.nancyId);
    await loginWithToken(page, nancyToken, SUB);

    // Navigate back to the account-check URL; the controller will detect the
    // authenticated session and show the "Continue with Registration" form.
    await page.goto(accountCheckUrl);
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');

    // Should show the "already logged in" continue form.
    const continueForm = page.locator('form:has(input[name="action"][value="continue_logged_in"])');
    await expect(continueForm).toBeVisible({ timeout: 5000 });
    await captureScreens(page, 'session-checkout/account-logged-in', testInfo);
    await continueForm.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');

    // -----------------------------------------------------------------------
    // Step 4: select-children — add the child, then continue
    // -----------------------------------------------------------------------
    await expect(page).toHaveURL(/\/children/, { timeout: 10000 });

    // Add Nancy's child via the add-child form.
    const addChildForm = page.locator('form:has(input[name="action"][value="add_child"])');
    await expect(addChildForm).toBeVisible({ timeout: 5000 });
    await captureScreens(page, 'session-checkout/children-add-child', testInfo);
    await addChildForm.locator('input[name="new_child_name"]').fill(state.childName);
    // Birth date: a child aged ~8 years
    await addChildForm.locator('input[name="new_birth_date"]').fill('2017-06-01');
    await addChildForm.locator('input[name="new_emergency_name"]').fill('Emergency Contact');
    await addChildForm.locator('input[name="new_emergency_phone"]').fill('555-0100');
    await addChildForm.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');

    // After add_child the page stays on select-children. Check the child appeared.
    await expect(page.locator('body')).toContainText(state.childName, { timeout: 5000 });
    await captureScreens(page, 'session-checkout/children-child-added', testInfo);

    // Now select the child checkbox and continue.
    const continueChildForm = page.locator('form:has(input[name="action"][value="continue"])');
    await expect(continueChildForm).toBeVisible({ timeout: 5000 });
    // Check any child checkbox (the newly added one).
    const childCheckbox = continueChildForm.locator('input[type="checkbox"]').first();
    await expect(childCheckbox).toBeVisible({ timeout: 3000 });
    await childCheckbox.check();
    await continueChildForm.locator('button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');

    // -----------------------------------------------------------------------
    // Step 5: cart -- the child, Morgan's session, the $25.00 price, one-time
    // payment; agree to the terms and go on.
    // -----------------------------------------------------------------------
    await expect(page).toHaveURL(/\/cart/, { timeout: 10000 });
    await expect(page.locator('body')).toContainText(state.offerName);
    await captureScreens(page, 'session-checkout/cart', testInfo);
    await page.getByRole('button', { name: 'Add to cart' }).first().click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');
    await page.check('input[name="agree_to_terms"]');
    await page.locator('form:has(input[name="action"][value="checkout"]) button[type="submit"]').click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');

    // -----------------------------------------------------------------------
    // Step 6: hold -- one seat held for the child while Nancy pays.
    // -----------------------------------------------------------------------
    await expect(page).toHaveURL(/\/hold/, { timeout: 10000 });
    await expect(page.locator('body')).toContainText(state.childName);
    await captureScreens(page, 'session-checkout/hold', testInfo);
    await page.getByRole('button', { name: /Hold the seats/ }).click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');
    await expect(page).toHaveURL(/\/payment/, { timeout: 10000 });
    await captureScreens(page, 'session-checkout/payment', testInfo);

    // The seat is held in the TENANT schema. Taking the card is Stripe's page,
    // which this journey does not drive: payment-smoke and the controller
    // tests cover it, so Leg 3 plants the booking this payment would make.
    const childRows = queryJson(testDB, state.slug,
      'SELECT id FROM family_members WHERE child_name = ?', state.childName);
    expect(childRows.length, 'child exists in tenant schema family_members').toBeGreaterThan(0);
    state.childId = childRows[0].id;
    const nancyRows2 = queryJson(testDB, state.slug, 'SELECT id FROM users WHERE id = ?', state.nancyId);
    expect(nancyRows2.length, 'Nancy exists in tenant schema').toBeGreaterThan(0);
    const holdRows = queryJson(testDB, state.slug,
      'SELECT h.id FROM holds h WHERE h.resource_id = ?', state.sessionId);
    expect(holdRows.length, 'a seat of the session is held while Nancy pays').toBe(1);
  });

  // ==========================================================================
  // Leg 3: Amara logs in, opens her session day's register, and marks Nancy's
  // child present
  //
  // The teacher register now runs on PriceOps entitlements (step 8.7): its
  // roster is the children holding units of the day's session resource, and it
  // posts marks[<entitlement_id>]. Leg 2 stops at Stripe's payment page, so this
  // leg plants the PriceOps booking that payment would make: a session day
  // taught by Amara, started already, that Nancy's child holds a place in.
  // Everything after is the UI.
  // ==========================================================================
  test('Leg 3: Amara marks attendance for Nancy\'s child', async ({ page, testDB }, testInfo) => {
    const SUB = `http://${state.slug}.localhost:3001`;

    // -----------------------------------------------------------------------
    // Plant the booking in Morgan's tenant schema, then gate on it: Amara
    // teaches the day, and Nancy's child holds an entitlement to its session.
    // -----------------------------------------------------------------------
    const planted = JSON.parse(execFileSync(
      'carton', ['exec', 'perl', 't/playwright/setup_teacher_test_data.pl'],
      {
        cwd: process.cwd(), encoding: 'utf8',
        env: {
          ...process.env, DB_URL: testDB.dbUrl, SCHEMA: state.slug,
          TEACHER_ID: state.amaraId, CHILD_ID: state.childId, PAYER_ID: state.nancyId,
        },
      }
    ).trim());

    const teacherRows = queryJson(testDB, state.slug,
      'SELECT teacher_id FROM events WHERE id = ?', planted.event_id);
    expect(teacherRows.length, 'session day exists in tenant schema').toBeGreaterThan(0);
    expect(teacherRows[0].teacher_id, 'day teacher_id equals amaraId').toBe(state.amaraId);

    const bookedRows = queryJson(testDB, state.slug,
      'SELECT id FROM entitlements WHERE id = ? AND holder_family_member_id = ?',
      planted.entitlement_id, state.childId);
    expect(bookedRows.length, 'Nancy\'s child holds the planted booking').toBe(1);

    // -----------------------------------------------------------------------
    // Step 1: Amara logs in on the tenant subdomain.
    // -----------------------------------------------------------------------
    const amaraToken = loginToken(testDB, state.slug, state.amaraId);
    await loginWithToken(page, amaraToken, SUB);
    await page.goto(`${SUB}/teacher/`);
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');
    await expect(page.locator('body')).not.toContainText('An Error Occurred');
    // The teacher page is her home now: the admin and staff home.
    await expect(page).toHaveTitle(/Admin Dashboard/);
    await captureScreens(page, 'teacher-dashboard/overview', testInfo);

    // -----------------------------------------------------------------------
    // Step 2: Open the register and find Nancy's child on it.
    // -----------------------------------------------------------------------
    const registerUrl = `${SUB}/teacher/attendance/${planted.event_id}`;
    await page.goto(registerUrl);
    await page.waitForLoadState('networkidle');
    await expect(page.locator('body')).not.toContainText('Internal Server Error');
    await expect(page).toHaveTitle(/Take Attendance/);
    await expect(page.locator('body')).toContainText(state.childName, { timeout: 5000 });
    await captureScreens(page, 'teacher-dashboard/attendance-register', testInfo);

    // -----------------------------------------------------------------------
    // Step 3: Mark present through the form, as Amara does.
    // -----------------------------------------------------------------------
    await page.locator(`input[name="marks[${planted.entitlement_id}]"][value="present"]`).check();
    await page.getByRole('button', { name: 'Save attendance' }).click();
    await page.waitForLoadState('networkidle');
    await expect(page.locator('.alert-error')).toHaveCount(0);

    // -----------------------------------------------------------------------
    // Step 4: The mark lives in the TENANT schema, and the register shows it.
    // -----------------------------------------------------------------------
    const useRows = queryJson(testDB, state.slug,
      'SELECT mark, recorded_by FROM entitlement_uses WHERE entitlement_id = ? AND event_id = ?',
      planted.entitlement_id, planted.event_id);
    expect(useRows.length, 'a use is recorded in the tenant schema').toBe(1);
    expect(useRows[0].mark, 'the mark is present').toBe('present');
    expect(useRows[0].recorded_by, 'recorded by Amara').toBe(state.amaraId);

    await page.goto(registerUrl);
    await expect(page.locator(`[data-entitlement-id="${planted.entitlement_id}"] input:checked`))
      .toHaveValue('present');
    await captureScreens(page, 'teacher-dashboard/attendance-saved', testInfo);
  });

});
