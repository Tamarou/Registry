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
  await expect(page.locator('#passkey-message')).toHaveText('Passkey registered.');
}

test('a signed-in user registers a passkey', { tag: ['@route:registerpasskey'] }, async ({ page, testDB }) => {
  const user = seed(testDB);
  const { client, authenticatorId } = await addVirtualAuthenticator(page);
  await registerPasskey(page, ORIGIN, user.token);
  const { credentials } = await client.send('WebAuthn.getCredentials', { authenticatorId });
  expect(credentials).toHaveLength(1);
});

async function signInWithPasskey(page, origin, email) {
  await page.goto(`${origin}/auth/login`);
  await page.fill('#email', email);
  await page.click('#passkey-login-btn');
}

test('a registered passkey signs in', async ({ page, testDB }, testInfo) => {
  const user = seed(testDB);
  await addVirtualAuthenticator(page);
  await registerPasskey(page, ORIGIN, user.token);
  await page.context().clearCookies();
  await signInWithPasskey(page, ORIGIN, user.email);
  await page.waitForURL((url) => !url.pathname.startsWith('/auth/'));
  await page.goto(`${ORIGIN}/auth/register-passkey`);
  await expect(page.locator('#register-passkey-btn')).toBeVisible(); // served only to a signed-in user
  await captureScreens(page, 'auth/register-passkey', testInfo);
});

test('passkey sign-in with no email asks for one', async ({ page }) => {
  await addVirtualAuthenticator(page);
  const asked = [];
  page.on('request', (r) => { if (r.url().includes('/auth/webauthn/')) asked.push(r.url()); });
  await page.goto(`${ORIGIN}/auth/login`);
  await page.click('#passkey-login-btn');
  await expect(page.locator('#passkey-login-message')).toHaveText('Enter your email address first.');
  expect(asked).toEqual([]);
});

test('a prompt with no passkey to offer leaves the page usable', async ({ page, testDB }) => {
  const user = seed(testDB);
  const { client, authenticatorId } = await addVirtualAuthenticator(page);
  await registerPasskey(page, ORIGIN, user.token);
  await client.send('WebAuthn.clearCredentials', { authenticatorId });
  await page.context().clearCookies();
  await signInWithPasskey(page, ORIGIN, user.email);
  await expect(page.locator('#passkey-login-message')).toContainText('Could not sign in with a passkey');
  await expect(page.locator('form[action="/auth/magic/request"] button[type="submit"]')).toBeEnabled();
});

test('a deactivated account is refused', async ({ page, testDB }) => {
  const user = seed(testDB);
  await addVirtualAuthenticator(page);
  await registerPasskey(page, ORIGIN, user.token);
  execSql(testDB, 'registry', 'UPDATE users SET deactivated_at = now() WHERE id = ?', user.user_id);
  await page.context().clearCookies();
  await signInWithPasskey(page, ORIGIN, user.email);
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
  await page.fill('#email', staff.email);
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
