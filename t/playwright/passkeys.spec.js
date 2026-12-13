// ABOUTME: Passkey journeys in a real browser, with Chromium's virtual authenticator standing in for the device.
// ABOUTME: Registers a passkey while signed in, then signs in with it, on the platform and for the MCP connector.
const { test, expect } = require('./fixtures/base');
const { execFileSync } = require('child_process');
const { loginWithToken } = require('./journey_helpers');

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

test('a signed-in user registers a passkey', async ({ page, testDB }) => {
  const user = seed(testDB);
  const { client, authenticatorId } = await addVirtualAuthenticator(page);
  await registerPasskey(page, ORIGIN, user.token);
  const { credentials } = await client.send('WebAuthn.getCredentials', { authenticatorId });
  expect(credentials).toHaveLength(1);
});
