// ABOUTME: Passkey journeys in a real browser, with Chromium's virtual authenticator standing in for the device.
// ABOUTME: Registers a passkey while signed in, then signs in with it, on the platform and for the MCP connector.
const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { execFileSync } = require('child_process');
const { loginWithToken, execSql } = require('./journey_helpers');

// An IP address is not a valid relying-party id, so these pages are served by name.
const ORIGIN = 'http://localhost:3001';

test.skip(({ browserName }) => browserName !== 'chromium', 'only Chromium has a virtual authenticator');

function seed(testDB, ...args) {
  return JSON.parse(execFileSync('carton', ['exec', 'perl', 't/playwright/setup_passkey_test_data.pl', ...args], {
    cwd: process.cwd(), env: { ...process.env, DB_URL: testDB.dbUrl }, encoding: 'utf8',
  }));
}

async function addVirtualAuthenticator(page) {
  const client = await page.context().newCDPSession(page);
  await client.send('WebAuthn.enable');
  const { authenticatorId } = await client.send('WebAuthn.addVirtualAuthenticator', {
    options: { protocol: 'ctap2', transport: 'internal', hasResidentKey: true, hasUserVerification: true, isUserVerified: true },
  });
  return { client, authenticatorId };
}

async function registerPasskey(page, origin, token) {
  await loginWithToken(page, token, origin);
  await page.goto(`${origin}/auth/register-passkey`);
  await page.click('#register-passkey-btn');
  await expect(page.locator('#passkey-message')).toHaveText('Passkey added. You can now sign in with it on this device.');
}

test('a signed-in user registers a passkey', { tag: ['@route:registerpasskey'] }, async ({ page, testDB }) => {
  const user = seed(testDB);
  const { client, authenticatorId } = await addVirtualAuthenticator(page);
  await registerPasskey(page, ORIGIN, user.token);
  const { credentials } = await client.send('WebAuthn.getCredentials', { authenticatorId });
  expect(credentials).toHaveLength(1);
});

// Scripts and pages are served apart, so for some minutes of a deploy they can be of two releases.
test.describe('a passkey is added while a deploy is under way', () => {
  test('by this script on the page of the release before', async ({ page, testDB }) => {
    await addVirtualAuthenticator(page);
    await loginWithToken(page, seed(testDB).token, ORIGIN);
    await page.route('**/auth/register-passkey', async (route) => {
      const response = await route.fetch();
      const body = (await response.text()).replace(/(<button id="register-passkey-btn")[^]*?(?=<script src="[^"]*passkeys\.js")/, `$1 class="btn btn-primary">Register Passkey</button>
        <div id="passkey-status" style="display:none;"><p id="passkey-message"></p></div></div>`);
      await route.fulfill({ response, body });
    });
    await page.goto(`${ORIGIN}/auth/register-passkey`);
    await page.getByRole('button', { name: 'Register Passkey' }).click();
    await expect(page.locator('#passkey-message')).toHaveText('Passkey added. You can now sign in with it on this device.');
    await expect(page.locator('#passkey-message')).toBeVisible();
  });

  test('by the script of the release before on this page', async ({ page, testDB }) => {
    await addVirtualAuthenticator(page);
    await loginWithToken(page, seed(testDB).token, ORIGIN);
    // That script began with this, and wrote to #passkey-message.
    await page.route('**/js/pages/passkeys.js', (route) => route.fulfill({ contentType: 'text/javascript', body: `
      document.getElementById('register-passkey-btn').addEventListener('click', function () {
        document.getElementById('passkey-status').style.display = 'block';
        document.getElementById('passkey-message').textContent = 'Passkey registered.';
      });` }));
    await page.goto(`${ORIGIN}/auth/register-passkey`);
    await page.click('#register-passkey-btn');
    await expect(page.locator('#passkey-message')).toHaveText('Passkey registered.');
  });
});

// The email field stays empty: the passkey says whose it is.
async function signInWithPasskey(page, origin) {
  await page.goto(`${origin}/auth/login`);
  await expect(page.locator('#email')).toHaveValue('');
  await page.click('#passkey-login-btn');
}

test('a registered passkey signs in', async ({ page, testDB }, testInfo) => {
  const user = seed(testDB);
  await addVirtualAuthenticator(page);
  await registerPasskey(page, ORIGIN, user.token);
  await page.context().clearCookies();
  await signInWithPasskey(page, ORIGIN);
  await page.waitForURL((url) => !url.pathname.startsWith('/auth/'));
  await page.goto(`${ORIGIN}/auth/register-passkey`);
  await expect(page.locator('#register-passkey-btn')).toBeVisible(); // served only to a signed-in user
  await captureScreens(page, 'auth/register-passkey', testInfo);
});

test('a prompt with no passkey to offer leaves the page usable', async ({ page, testDB }) => {
  const user = seed(testDB);
  const { client, authenticatorId } = await addVirtualAuthenticator(page);
  await registerPasskey(page, ORIGIN, user.token);
  await client.send('WebAuthn.clearCredentials', { authenticatorId });
  await page.context().clearCookies();
  await signInWithPasskey(page, ORIGIN);
  await expect(page.locator('#passkey-login-message')).toHaveText('No passkey was used. If this device has none for this site, sign in by email, then add one.');
  await expect(page.locator('form[action="/auth/magic/request"] button[type="submit"]')).toBeEnabled();
});

// The browser's and the network's own words never reach the page, whatever goes wrong.
const LOGIN_FAILED = 'Signing in with a passkey did not work. Try again, or sign in by email.';
const ADD_FAILED = 'The passkey was not added, because something went wrong. Try again later.';
const fails = (page, method, name) => page.addInitScript(([method, name]) => {
  navigator.credentials[method] = () => Promise.reject(new DOMException('The user agent says so.', name));
}, [method, name]);

test('whatever goes wrong at sign-in is said in plain words', async ({ page }) => {
  const message = page.locator('#passkey-login-message');
  const press = async () => { await page.goto(`${ORIGIN}/auth/login`); await page.click('#passkey-login-btn'); };
  await fails(page, 'get', 'SecurityError');
  await press();
  await expect(message).toHaveText(LOGIN_FAILED);
  for (const [answer, says] of [
    [{ status: 429, json: { error: 'Rate limit exceeded.' } }, 'That was too many tries. Wait a minute, then try again.'],
    [{ status: 400, json: { error: 'Passkey not found' } }, LOGIN_FAILED],
    [{ status: 502, body: '<html>Bad gateway</html>' }, LOGIN_FAILED],
    ['offline', LOGIN_FAILED],
  ]) {
    await page.route('**/auth/webauthn/auth/begin', (route) => (answer === 'offline' ? route.abort() : route.fulfill(answer)));
    await press();
    await expect(message).toHaveText(says);
    await page.unroute('**/auth/webauthn/auth/begin');
  }
});

for (const [name, says] of [['NotAllowedError', 'No passkey was added. Try again when you are ready.'], ['InvalidStateError', ADD_FAILED]]) {
  test(`a passkey that was not added says so in plain words: ${name}`, async ({ page, testDB }) => {
    await fails(page, 'create', name);
    await loginWithToken(page, seed(testDB).token, ORIGIN);
    await page.goto(`${ORIGIN}/auth/register-passkey`);
    await page.click('#register-passkey-btn');
    await expect(page.locator('#passkey-message')).toHaveText(says);
  });
}

test('adding a passkey after the sign-in ended says so', async ({ page, testDB }) => {
  await addVirtualAuthenticator(page);
  await loginWithToken(page, seed(testDB).token, ORIGIN);
  await page.goto(`${ORIGIN}/auth/register-passkey`);
  await page.context().clearCookies();
  await page.click('#register-passkey-btn');
  await expect(page.locator('#passkey-message')).toHaveText('Your sign-in has ended. Sign in again, then add a passkey.');
});

test('the buttons stand clear of the sentences around them', async ({ page, testDB }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await addVirtualAuthenticator(page);
  // The room above and below `button`, between the boxes of the sentences.
  const room = async (button) => {
    await page.waitForTimeout(300);
    return page.locator(button).evaluate((el) => {
      const box = el.getBoundingClientRect();
      const rect = (e) => e.getBoundingClientRect();
      return [box.top - rect(el.previousElementSibling).bottom, rect(el.nextElementSibling).top - box.bottom];
    });
  };
  await page.goto(`${ORIGIN}/auth/login`);
  await page.click('#passkey-login-btn');
  await expect(page.locator('#passkey-login-message')).not.toBeEmpty();
  for (const px of await room('#passkey-login-btn')) expect(px, 'on the login page').toBeGreaterThanOrEqual(12);
  await registerPasskey(page, ORIGIN, seed(testDB).token);
  for (const px of await room('#register-passkey-btn')) expect(px, 'on the page to add one').toBeGreaterThanOrEqual(12);
});

test('a deactivated account is refused', async ({ page, testDB }) => {
  const user = seed(testDB);
  await addVirtualAuthenticator(page);
  await registerPasskey(page, ORIGIN, user.token);
  execSql(testDB, 'registry', 'UPDATE users SET deactivated_at = now() WHERE id = ?', user.user_id);
  await page.context().clearCookies();
  await signInWithPasskey(page, ORIGIN);
  await expect(page.locator('#passkey-login-message')).toContainText('This account is no longer active.');
  expect(new URL(page.url()).pathname).toBe('/auth/login');
});

test('the MCP connector consent is reached by passkey', { tag: ['@route:oauthauthorize'] }, async ({ page, testDB }, testInfo) => {
  const staff = seed(testDB, 'tenant');
  const origin = `http://${staff.tenant}.localhost:3001`;
  // A loopback callback, as a local MCP client registers (RFC 8252), so the redirect stays on the test server.
  const callback = 'http://127.0.0.1:3001/mcp-callback';
  await addVirtualAuthenticator(page);
  await registerPasskey(page, origin, staff.token);
  await page.context().clearCookies();

  const authorize = new URLSearchParams({
    response_type: 'code', client_id: staff.client_id, redirect_uri: callback,
    code_challenge: 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM', code_challenge_method: 'S256', state: 'xyz',
  });
  await page.goto(`${origin}/oauth/authorize?${authorize}`);
  await expect(page).toHaveURL(/\/auth\/login/);
  await page.click('#passkey-login-btn');
  await expect(page.locator('button[name="decision"][value="approve"]')).toBeVisible();
  await captureScreens(page, 'oauth/mcp-connector-consent', testInfo);
  await page.locator('button[name="decision"][value="approve"]').click();
  await page.waitForURL((url) => url.href.startsWith(callback));
  const query = new URL(page.url()).searchParams;
  expect(query.get('code')).toBeTruthy();
  expect(query.get('state')).toBe('xyz');
});

test.describe('a browser without passkeys', () => {
  test.beforeEach(async ({ page }) => {
    await page.addInitScript(() => { delete window.PublicKeyCredential; });
  });

  test('the login page offers only the magic link, and it still works', async ({ page, testDB }) => {
    const user = seed(testDB);
    await page.goto(`${ORIGIN}/auth/login`);
    await expect(page.locator('#passkey-section')).toBeHidden();
    await page.fill('#email', user.email);
    await page.click('form[action="/auth/magic/request"] button[type="submit"]');
    await expect(page).toHaveURL(/\/auth\/magic\/request/);
  });

  test('the register page says passkeys are unsupported instead of failing', async ({ page, testDB }) => {
    const user = seed(testDB);
    const asked = [];
    page.on('request', (r) => { if (r.url().includes('/auth/webauthn/')) asked.push(r.url()); });
    await loginWithToken(page, user.token, ORIGIN);
    await page.goto(`${ORIGIN}/auth/register-passkey`);
    await expect(page.locator('#register-passkey-btn')).toBeDisabled();
    await expect(page.locator('#passkey-message')).toHaveText('This browser does not support passkeys.');
    expect(asked).toEqual([]);
  });
});

test.describe('the offer after a sign-in by email', () => {
  const offer = (page) => page.getByRole('region', { name: 'Face ID or a fingerprint' });

  test('leads to the page for a passkey, and from there on', async ({ page, testDB }, testInfo) => {
    const user = seed(testDB);
    // Where the page begins, on every frame: panels that load later move things below that, not it.
    await page.addInitScript(() => {
      window.tops = new Set();
      const look = () => {
        const main = document.querySelector('main');
        if (main) window.tops.add(Math.round(main.getBoundingClientRect().top + window.scrollY));
        requestAnimationFrame(look);
      };
      requestAnimationFrame(look);
    });
    await addVirtualAuthenticator(page);
    await loginWithToken(page, user.token, ORIGIN);
    const home = new URL(page.url()).pathname;
    expect(home, 'the sign-in lands where it always did').not.toMatch(/^\/auth\//);
    await expect(offer(page)).toBeVisible();
    await expect(offer(page)).toContainText('Use Face ID or a fingerprint next time?');
    expect(await page.evaluate(() => document.activeElement === document.body), 'it does not take the focus').toBe(true);
    expect(await page.evaluate(() => document.querySelector('header.shell-bar').getBoundingClientRect().bottom
      - document.getElementById('passkey-offer').getBoundingClientRect().top), 'under the bar').toBeLessThanOrEqual(1);
    expect(await page.evaluate(() => [...window.tops]), 'and does not move the page').toHaveLength(1);
    await captureScreens(page, 'passkey offer', testInfo);

    await offer(page).getByRole('link', { name: 'Set it up' }).focus();
    await page.keyboard.press('Enter');
    await expect(page.locator('h1')).toHaveText('Add a Passkey');
    await expect(page.getByRole('link', { name: 'Go on' })).toBeHidden();
    await page.click('#register-passkey-btn');
    await page.getByRole('link', { name: 'Go on' }).click();
    await expect(page, 'on their home').toHaveURL(`${ORIGIN}${home}`);
    await expect(offer(page)).toHaveCount(0);
  });

  test('"Not now" hides it, and this browser is not asked again', async ({ page, testDB }) => {
    await addVirtualAuthenticator(page);
    await loginWithToken(page, seed(testDB).token, ORIGIN);
    await offer(page).getByRole('button', { name: 'Not now' }).focus();
    await page.keyboard.press('Enter');
    await expect(offer(page)).toBeHidden();
    await expect(page.locator('main'), 'the keyboard goes on with the page').toBeFocused();
    expect(await page.evaluate(() => Object.entries({ ...localStorage })), 'only a time is kept')
      .toEqual([['no-passkey-offer-until', expect.stringMatching(/^\d+$/)]]);

    await page.context().clearCookies();
    await loginWithToken(page, seed(testDB).token, ORIGIN);
    await expect(page.locator('#passkey-offer'), 'the server offers').toHaveCount(1);
    await expect(page.locator('#passkey-offer'), 'the browser does not show it').toBeHidden();
    // A year later it may.
    await page.evaluate(() => localStorage.setItem('no-passkey-offer-until', Date.now() - 1));
    await page.context().clearCookies();
    await loginWithToken(page, seed(testDB).token, ORIGIN);
    await expect(offer(page)).toBeVisible();
  });

  for (const [what, options] of [['on a device that cannot do it', {}], ['without JavaScript', { javaScriptEnabled: false }]]) {
    test(`is not shown ${what}`, async ({ browser, testDB }) => {
      const page = await (await browser.newContext(options)).newPage();
      await loginWithToken(page, seed(testDB).token, ORIGIN);
      await expect(page.locator('#passkey-offer')).toHaveCount(1);
      await expect(page.locator('#passkey-offer')).toBeHidden();
      await page.context().close();
    });
  }
});

test('the long button stays inside a narrow phone', async ({ page }) => {
  for (const width of [320, 390]) {
    await page.setViewportSize({ width, height: 844 });
    await page.goto(`${ORIGIN}/auth/login`);
    const button = page.getByRole('button', { name: 'Sign in with Face ID, fingerprint or passkey' });
    const [box, card] = [await button.boundingBox(), await page.locator('main .card').boundingBox()];
    expect(box.x + box.width, `${width}px`).toBeLessThanOrEqual(card.x + card.width - 8);
    expect(await button.evaluate((el) => el.scrollWidth - el.clientWidth), 'with all its words').toBeLessThanOrEqual(0);
  }
});
