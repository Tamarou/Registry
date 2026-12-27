// ABOUTME: End-to-end journey tests for the Registry passwordless auth system
// ABOUTME: Covers magic link login, email verification, logout, and login page structure

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { execSync } = require('child_process');
const { helper, newTenant, queryJson } = require('./journey_helpers');

// A tenant signed up through the funnel: its people are accounts of its own schema, and every
// page is opened on its host.
const tenant = {};
test.use({ baseURL: async ({}, use) => use(tenant.base) });
test.beforeAll(async ({ browser, testDB }) => {
  test.setTimeout(240000);
  await newTenant(browser, testDB, tenant);
});

// ---------------------------------------------------------------------------
// Helper: create a test user and a magic link token via direct SQL, returning
// the plaintext token so the test can navigate to /auth/magic/<token>.
// ---------------------------------------------------------------------------
async function createUserWithMagicToken(testDB, opts = {}) {
  const email    = opts.email    || `playwright_${Date.now()}@example.com`;
  const username = opts.username || `pw_user_${Date.now()}`;
  const purpose  = opts.purpose  || 'login';

  // Use carton exec perl to run a small Perl one-liner against the test DB.
  // This keeps us in the real application stack (Registry::DAO) rather than
  // issuing raw SQL that could diverge from the ORM layer.
  const script = `
    use lib qw(lib t/lib);
    use Registry::DAO;
    use Registry::DAO::User;
    use Registry::DAO::MagicLinkToken;

    my \\$dao  = Registry::DAO->new(url => '${testDB.dbUrl}', schema => '${tenant.slug}');
    my \\$db   = \\$dao->db;

    my \\$user = Registry::DAO::User->find(\\$db, { email => '${email}' });
    unless (\\$user) {
        \\$user = Registry::DAO::User->create(\\$db, {
            username  => '${username}',
            email     => '${email}',
            name      => 'Playwright Test User',
            user_type => 'parent',
        });
    }

    my (\\$token, \\$plaintext) = Registry::DAO::MagicLinkToken->generate(\\$db, {
        user_id    => \\$user->id,
        purpose    => '${purpose}',
        expires_in => 24,
    });

    print \\$plaintext;
  `;

  const plaintext = execSync(
    `carton exec perl -e "${script.trim().replace(/\n\s*/g, ' ')}"`,
    { cwd: process.cwd(), encoding: 'utf8' }
  ).trim();

  if (!plaintext) {
    throw new Error('Failed to create magic link token -- empty output from Perl helper');
  }

  return { email, username, plaintext };
}

// ===========================================================================
// 1. Login page structure
// ===========================================================================
test.describe('Login page structure', () => {
  test('has email input form posted to /auth/magic/request', { tag: ['@route:login'] }, async ({ registryPage }, testInfo) => {
    await registryPage.goto('/auth/login');

    await captureScreens(registryPage, 'auth/login', testInfo);

    // Page title and heading
    await expect(registryPage).toHaveTitle(/Sign In/i);
    await expect(registryPage.locator('h1')).toContainText('Sign In');

    // Email input
    const emailInput = registryPage.locator('input[type="email"][name="email"]');
    await expect(emailInput).toBeVisible();
    await expect(emailInput).toHaveAttribute('required');

    // Submit button
    const submitBtn = registryPage.locator('button[type="submit"]');
    await expect(submitBtn).toBeVisible();

    // Form action
    const form = registryPage.locator('form');
    await expect(form).toHaveAttribute('action', '/auth/magic/request');
  });

  test('passkey section is shown only where passkeys are supported', async ({ registryPage }) => {
    await registryPage.goto('/auth/login');

    const passkeySection = registryPage.locator('#passkey-section');
    await expect(passkeySection).toBeAttached();

    const supported = await registryPage.evaluate(() => !!window.PublicKeyCredential);
    if (supported) await expect(passkeySection).toBeVisible();
    else await expect(passkeySection).toBeHidden();
  });
});

// ===========================================================================
// 2. Magic link request -- confirmation page
// ===========================================================================
test.describe('Magic link request flow', () => {
  test('submitting email shows check-your-email confirmation', async ({ registryPage, testDB }, testInfo) => {
    // Create a real user so the controller sends an email (captured by the
    // Email::Sender::Transport::Test transport -- nothing actually goes out).
    const ts    = Date.now();
    const email = `magic_request_${ts}@example.com`;
    execSync(
      `carton exec perl -e "` +
      `use lib qw(lib t/lib); use Registry::DAO; use Registry::DAO::User; ` +
      `my \\$dao = Registry::DAO->new(url => '${testDB.dbUrl}', schema => '${tenant.slug}'); ` +
      `my \\$db = \\$dao->db; ` +
      `Registry::DAO::User->create(\\$db, { username => 'mlu_${ts}', email => '${email}', name => 'Magic User', user_type => 'parent' });"`,
      { cwd: process.cwd(), encoding: 'utf8' }
    );

    // Fill the real browser form -- this exercises the full round-trip including
    // CSRF validation, since the form already contains the injected hidden field.
    await registryPage.goto('/auth/login');
    await registryPage.locator('input[name="email"]').fill(email);
    await registryPage.locator('button[type="submit"]').click();
    await registryPage.waitForLoadState('networkidle');

    // Should land on the magic-link-sent page
    await expect(registryPage.locator('h1')).toContainText('Check Your Email');
    await expect(registryPage.getByLabel('Code from the mail')).toBeVisible();
    await captureScreens(registryPage, 'auth/magic-link-sent', testInfo);
  });

  test('submitting unknown email still shows check-your-email (anti-enumeration)', async ({ registryPage }) => {
    await registryPage.goto('/auth/login');
    await registryPage.locator('input[name="email"]').fill('nobody_at_all@notreal.invalid');
    await registryPage.locator('button[type="submit"]').click();
    await registryPage.waitForLoadState('networkidle');

    // Must show the same confirmation page to prevent user enumeration
    await expect(registryPage.locator('h1')).toContainText('Check Your Email');
  });
});

// ===========================================================================
// 3. Magic link consumption -- successful login
// ===========================================================================
test.describe('Magic link consumption', () => {
  test('valid token authenticates user and redirects to /', { tag: ['@route:magictoken', '@route:root_handler'] }, async ({ registryPage, testDB }, testInfo) => {
    const { plaintext } = await createUserWithMagicToken(testDB, {
      email:    `valid_magic_${Date.now()}@example.com`,
      username: `valid_magic_user_${Date.now()}`,
    });

    await registryPage.goto(`/auth/magic/${plaintext}`);
    // New flow: GET renders a confirmation page, not a redirect
    await registryPage.waitForSelector('button[type="submit"]');
    await captureScreens(registryPage, 'auth/magic-link-confirm', testInfo);
    await registryPage.click('button[type="submit"]');
    await registryPage.waitForLoadState('networkidle');

    // After clicking Sign In we should be redirected away from /auth/
    expect(registryPage.url()).not.toContain('/auth/magic/');
    expect(registryPage.url()).not.toContain('/auth/login');

    // Session cookie should be set -- navigating to a public page works
    await registryPage.goto('/');
    await expect(registryPage.locator('body')).toBeAttached();
  });

  test('valid token grants access to a protected route', async ({ registryPage, testDB }) => {
    // Create an admin user so /admin/dashboard is accessible after auth
    const email    = `admin_magic_${Date.now()}@example.com`;
    const username = `admin_magic_${Date.now()}`;

    const script = `
      use lib qw(lib t/lib);
      use Registry::DAO;
      use Registry::DAO::User;
      use Registry::DAO::MagicLinkToken;

      my \\$dao  = Registry::DAO->new(url => '${testDB.dbUrl}', schema => '${tenant.slug}');
      my \\$db   = \\$dao->db;

      my \\$user = Registry::DAO::User->create(\\$db, {
          username  => '${username}',
          email     => '${email}',
          name      => 'Admin Magic User',
          user_type => 'admin',
      });

      my (\\$token, \\$plaintext) = Registry::DAO::MagicLinkToken->generate(\\$db, {
          user_id    => \\$user->id,
          purpose    => 'login',
          expires_in => 24,
      });

      print \\$plaintext;
    `;

    const plaintext = execSync(
      `carton exec perl -e "${script.trim().replace(/\n\s*/g, ' ')}"`,
      { cwd: process.cwd(), encoding: 'utf8' }
    ).trim();

    // Consume the magic link to establish a session via two-phase flow
    await registryPage.goto(`/auth/magic/${plaintext}`);
    await registryPage.waitForSelector('button[type="submit"]');
    await registryPage.click('button[type="submit"]');
    await registryPage.waitForLoadState('networkidle');

    // Now attempt a protected admin route -- should NOT redirect to login.
    // The page may 500 if workflows aren't imported in the test DB, but
    // the key assertion is that auth worked (no redirect to /auth/login).
    const adminResponse = await registryPage.goto('/admin/dashboard');
    expect(adminResponse.url()).not.toContain('/auth/login');
  });
});

// ===========================================================================
// 4. Invalid and expired magic links
// ===========================================================================
test.describe('Invalid magic links', () => {
  test('completely invalid token shows error page', async ({ registryPage }, testInfo) => {
    await registryPage.goto('/auth/magic/this_is_not_a_real_token_at_all');

    await expect(registryPage.locator('h1')).toContainText('Invalid Link');
    await expect(registryPage.locator('body')).toContainText('invalid');
    // The page offers a link back to the login page (the bar's Sign in is the shell's)
    await expect(registryPage.locator('main a[href="/auth/login"]')).toBeVisible();
    await captureScreens(registryPage, 'auth/magic-link-invalid', testInfo);
  });

  test('already-consumed token shows already-used error', async ({ registryPage, testDB }, testInfo) => {
    const { plaintext } = await createUserWithMagicToken(testDB, {
      email:    `consumed_magic_${Date.now()}@example.com`,
      username: `consumed_magic_${Date.now()}`,
    });

    // Verify (GET) then consume (POST) to simulate legitimate login
    await registryPage.goto(`/auth/magic/${plaintext}`);
    await registryPage.waitForSelector('button[type="submit"]');
    await registryPage.click('button[type="submit"]');
    await registryPage.waitForLoadState('networkidle');

    // Attempt to reuse the same token -- GET on a consumed token shows already-signed-in
    await registryPage.goto(`/auth/magic/${plaintext}`);
    await registryPage.waitForLoadState('networkidle');

    await expect(registryPage.locator('h2')).toContainText('already signed in', { ignoreCase: true });
    await expect(registryPage.locator('body')).not.toContainText('Invalid Link');
    await captureScreens(registryPage, 'auth/magic-link-already-used', testInfo);
  });
});

// ===========================================================================
// 5. Logout
// ===========================================================================
test.describe('Logout flow', () => {
  test('logout clears session and redirects', async ({ registryPage, testDB }, testInfo) => {
    // First authenticate via magic link using two-phase flow
    const { plaintext } = await createUserWithMagicToken(testDB, {
      email:    `logout_user_${Date.now()}@example.com`,
      username: `logout_user_${Date.now()}`,
    });

    await registryPage.goto(`/auth/magic/${plaintext}`);
    await registryPage.waitForSelector('button[type="submit"]');
    await registryPage.click('button[type="submit"]');
    await registryPage.waitForLoadState('networkidle');

    // Confirm we're authenticated -- the root page loads without redirect to login
    const beforeLogout = await registryPage.goto('/');
    expect(beforeLogout.url()).not.toContain('/auth/login');

    // Perform logout via the login page's form (which has CSRF injected).
    // Navigate to login page first to get a page with a form we can POST from.
    await registryPage.goto('/auth/login');

    // Extract the CSRF token from the hidden input injected by the after_render hook
    const csrf = await registryPage.evaluate(() => {
      const input = document.querySelector('input[name="csrf_token"]');
      return input ? input.value : '';
    });

    // POST to /auth/logout via fetch, maintaining the session cookie
    const logoutResult = await registryPage.evaluate(
      async ({ csrf }) => {
        const fd = new FormData();
        fd.append('csrf_token', csrf);
        const res = await fetch('/auth/logout', {
          method: 'POST',
          body: fd,
          credentials: 'include',
          redirect: 'follow',
        });
        return { url: res.url, status: res.status };
      },
      { csrf }
    );

    // Navigate to a protected route -- should now redirect to login
    const afterLogout = await registryPage.goto('/admin/dashboard');
    // After logout, require_auth redirects browsers to /auth/login
    expect(afterLogout.url()).toContain('/auth/login');
    await captureScreens(registryPage, 'auth/login-after-logout-redirect', testInfo);
  });
});

// ===========================================================================
// 6. Email verification
// ===========================================================================
test.describe('Email verification flow', () => {
  test('valid verify_email token shows success message', { tag: ['@route:verifyemailtoken'] }, async ({ registryPage, testDB }, testInfo) => {
    const { plaintext } = await createUserWithMagicToken(testDB, {
      email:    `verify_user_${Date.now()}@example.com`,
      username: `verify_user_${Date.now()}`,
      purpose:  'verify_email',
    });

    await registryPage.goto(`/auth/verify-email/${plaintext}`);

    await expect(registryPage.locator('h2')).toContainText('Email Verified');
    await expect(registryPage.locator('body')).toContainText('confirmed');
    await captureScreens(registryPage, 'auth/email-verified', testInfo);
    // The page offers a sign-in link of its own
    await expect(registryPage.locator('main a[href="/auth/login"]')).toBeVisible();
  });

  test('invalid verification token shows failure message', async ({ registryPage }, testInfo) => {
    await registryPage.goto('/auth/verify-email/not_a_real_verify_token_123');

    await expect(registryPage.locator('h2')).toContainText('Verification Failed');
    await expect(registryPage.locator('body')).toContainText('invalid');
    await captureScreens(registryPage, 'auth/email-verification-failed', testInfo);
  });

  test('already-consumed verification token shows expired/used message', async ({ registryPage, testDB }) => {
    const { plaintext } = await createUserWithMagicToken(testDB, {
      email:    `verify_twice_${Date.now()}@example.com`,
      username: `verify_twice_${Date.now()}`,
      purpose:  'verify_email',
    });

    // Consume once
    await registryPage.goto(`/auth/verify-email/${plaintext}`);
    await registryPage.waitForLoadState('networkidle');

    // Second attempt
    await registryPage.goto(`/auth/verify-email/${plaintext}`);
    await expect(registryPage.locator('h2')).toContainText('Verification Failed');
  });
});

// ===========================================================================
// 7. The code in the mail
// ===========================================================================
test.describe('The code in the mail', () => {
  // Asks for a mail on `page` for a new parent of the tenant, and gives the link and the code in it.
  async function askForMail(page, testDB, tag) {
    const ts = Date.now();
    const email = `${tag}_${ts}@example.com`;
    helper(testDB, ['add-member', tenant.slug, 'parent', `${tag}_${ts}`, 'Code Reader', email]);
    await page.goto('/auth/login');
    await page.fill('#email', email);
    await page.click('form[action="/auth/magic/request"] button[type="submit"]');
    await expect(page.locator('h1')).toHaveText('Check Your Email');
    const [{ link }] = queryJson(testDB, tenant.slug, `SELECT n.metadata->>'magic_link_url' AS link
      FROM notifications n JOIN user_profiles p USING (user_id) WHERE p.email = ? ORDER BY n.created_at DESC LIMIT 1`, email);
    return { link, code: helper(testDB, ['mailed-code', tenant.slug, email]) };
  }

  for (const javaScriptEnabled of [true, false]) {
    test(`typed on the page that asked, it signs that browser in, ${javaScriptEnabled ? 'with' : 'without'} JavaScript`, async ({ browser, testDB }, testInfo) => {
      const page = await (await browser.newContext({ baseURL: tenant.base, javaScriptEnabled })).newPage();
      const { link, code } = await askForMail(page, testDB, javaScriptEnabled ? 'code_js' : 'code_nojs');
      expect(code).toMatch(/^\d{6}$/);

      const phone = await (await browser.newContext()).newPage();
      await phone.goto(link);
      await expect(phone.locator('main input:not([type="hidden"])'), 'the link has its button only').toHaveCount(0);

      await page.getByLabel('Code from the mail').fill(String((Number(code) + 1) % 1000000).padStart(6, '0'));
      await page.getByRole('button', { name: 'Sign in' }).click();
      await expect(page.locator('#code-error')).toContainText('did not work');
      await captureScreens(page, 'auth/wrong-code', testInfo);
      await page.getByLabel('Code from the mail').fill(`${code.slice(0, 3)} ${code.slice(3)}`);
      await page.getByRole('button', { name: 'Sign in' }).click();
      await expect(page).not.toHaveURL(/\/auth\//);
      await page.goto('/auth/register-passkey');
      await expect(page.locator('#register-passkey-btn')).toBeVisible(); // served only to a signed-in user

      await phone.reload();
      await expect(phone.locator('main'), 'the code has spent the link').toContainText('already been used');
      await phone.context().close();
      await page.context().close();
    });
  }

  // Presses `button` twice, 40 ms apart, as a hurried hand does, while the server takes a second to answer.
  // Gives how often `path` was asked, and what the button said meanwhile.
  async function pressTwice(page, path, button) {
    let asked = 0;
    await page.route(`**${path}`, async (route) => {
      asked += 1;
      await new Promise((r) => setTimeout(r, 1000));
      await route.continue();
    });
    const said = await button.evaluate(async (el) => {
      el.click();
      await new Promise((r) => setTimeout(r, 40));
      el.click();
      return el.textContent;
    });
    await expect(button).toHaveCount(0); // the next page is here
    await page.waitForLoadState('networkidle');
    await page.unroute(`**${path}`);
    return { asked, said };
  }
  const isIn = async (page) => {
    await page.goto('/auth/register-passkey');
    await expect(page.locator('#register-passkey-btn')).toBeVisible();
  };

  test('two presses, 40 ms apart, send each form of the sign-in once', async ({ browser, testDB }) => {
    const page = await (await browser.newContext({ baseURL: tenant.base })).newPage();
    const { code } = await askForMail(page, testDB, 'twice');
    await page.getByLabel('Code from the mail').fill(code);
    expect(await pressTwice(page, '/auth/magic/code', page.locator('form[action="/auth/magic/code"] button')))
      .toEqual({ asked: 1, said: 'Signing in…' });
    await isIn(page);
    await page.context().close();

    const other = await (await browser.newContext({ baseURL: tenant.base })).newPage();
    await other.goto('/auth/login');
    await other.fill('#email', 'nobody_at_all@notreal.invalid');
    expect(await pressTwice(other, '/auth/magic/request', other.locator('form[action="/auth/magic/request"] button')))
      .toEqual({ asked: 1, said: 'Sending…' });
    await expect(other.locator('h1')).toHaveText('Check Your Email');

    const { plaintext } = await createUserWithMagicToken(testDB, { email: `twice_link_${Date.now()}@example.com`, username: `twice_link_${Date.now()}` });
    await other.goto(`/auth/magic/${plaintext}`);
    expect(await pressTwice(other, `/auth/magic/${plaintext}/complete`, other.locator('main form button')))
      .toEqual({ asked: 1, said: 'Signing in…' });
    await isIn(other);
    await other.context().close();
  });

  test('the button works again after a refusal, after Back and when no answer comes', async ({ browser, testDB }) => {
    const page = await (await browser.newContext({ baseURL: tenant.base })).newPage();
    const { code } = await askForMail(page, testDB, 'again');
    await page.goBack();
    await expect(page.locator('form[action="/auth/magic/request"] button')).toHaveText('Send Magic Link');
    await page.goForward();

    const button = page.locator('form[action="/auth/magic/code"] button');
    await page.getByLabel('Code from the mail').fill(String((Number(code) + 1) % 1000000).padStart(6, '0'));
    await button.click();
    await expect(page.locator('#code-error')).toBeVisible();
    await expect(button).toHaveText('Sign in');
    await page.getByLabel('Code from the mail').fill(code);

    // The page stays while the answer is waited for: the form is sent into a frame, and never arrives.
    await page.clock.install();
    await page.route('**/auth/magic/code', (route) => route.abort());
    await page.evaluate(() => {
      const frame = document.createElement('iframe');
      frame.name = 'nowhere';
      document.body.appendChild(frame);
      document.querySelector('form[action="/auth/magic/code"]').target = 'nowhere';
    });
    // Playwright turns the browser's store of whole pages off, so the page is told of its return as the browser would.
    const comesBack = () => page.evaluate(() => window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true })));
    for (const [what, happens] of [['after Back', comesBack], ['after half a minute', () => page.clock.runFor(31000)]]) {
      await button.click();
      await expect(button).toHaveText('Signing in…');
      await expect(button).toHaveAttribute('aria-disabled', 'true');
      await expect(button, 'the keyboard stays where it was').toBeFocused();
      await happens();
      await expect(button, what).toHaveText('Sign in');
      await expect(button).not.toHaveAttribute('aria-disabled');
    }
    await page.unroute('**/auth/magic/code');
    await page.evaluate(() => { document.querySelector('form[action="/auth/magic/code"]').target = ''; });
    await button.click();
    await expect(page).not.toHaveURL(/\/auth\//);
    await page.context().close();
  });
});
