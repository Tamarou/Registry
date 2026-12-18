// ABOUTME: After a signed-in test: who was signed in where (from the session cookie), the platform-host rule
// ABOUTME: (platform-journeys.json), and the menu sweep, which requests each menu link as that persona and starts no run.
const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, '..', '..', '..');
const PLATFORM_JOURNEYS = path.join(__dirname, '..', 'platform-journeys.json');

// The platform host: the bare loopback address or localhost. A tenant host is <slug>.localhost.
const isPlatformHost = (host) => /^(\d+\.\d+\.\d+\.\d+|localhost)$/i.test(host);

// The session a Mojolicious cookie carries: base64 JSON (`=` written as `-`), then `--` and its signature.
function sessionOf(value) {
  const body = String(value).replace(/--[^-]+$/, '').replace(/-/g, '=');
  const json = Buffer.from(body, 'base64').toString('utf8');
  try { return JSON.parse(json.slice(0, json.lastIndexOf('}') + 1)); } catch { return null; }
}

// Each signed-in persona among a context's cookies: one per host whose session names a user,
// { host, userId, cookies } with every cookie of that host, so an as-tenant choice goes with it.
function signedInPersonas(cookies) {
  const personas = [];
  for (const c of cookies.filter((c) => c.name === 'mojolicious')) {
    const session = sessionOf(c.value);
    if (!session || session.user_id == null) continue;
    const host = c.domain.replace(/^\./, '');
    personas.push({ host, userId: String(session.user_id), cookies: cookies.filter((o) => o.domain === c.domain) });
  }
  return personas;
}

// The listed platform journeys, [{ spec, reason }], read fresh so a test can bracket a scratch copy.
const platformJourneys = (file = PLATFORM_JOURNEYS) => JSON.parse(fs.readFileSync(file, 'utf8'));

// Why a spec may not sign in on the platform host, or null: it must be listed with a reason.
function platformHostProblem(spec, personas, list) {
  const onPlatform = personas.filter((p) => isPlatformHost(p.host));
  if (!onPlatform.length) return null;
  const entry = list.find((e) => e.spec === spec);
  const who = onPlatform.map((p) => `user ${p.userId} on ${p.host}`).join(', ');
  if (!entry) return `${spec} signs in on the platform host (${who}) but is not in platform-journeys.json`;
  if (typeof entry.reason !== 'string' || !entry.reason.trim()) {
    return `${spec} signs in on the platform host (${who}) and platform-journeys.json gives it no reason`;
  }
  return null;
}

// Whether a GET of `href` would start a run: the workflow route (workflow_index) renders a
// <slug>/index landing page without a run, and starts one for any other workflow (Workflows#index).
const startsRun = (href, dispatchedTo) =>
  dispatchedTo(href) === 'workflow_index'
  && !fs.existsSync(path.join(ROOT, 'templates', href.replace(/^\//, ''), 'index.html.ep'));

// Signs in as `persona` in a fresh context, opens the Menu on their home, and requests each link's
// target as them. Returns { problems, checked, skipped }: a problem for each answer of 400 or more,
// or one that asks to sign in; the links whose GET would start a run are skipped and named.
async function sweepMenu(browser, persona, { port, dispatchedTo, newContext }) {
  const base = `http://${persona.host}:${port}`;
  const context = await newContext.call(browser, { viewport: { width: 375, height: 812 } });
  const problems = [], checked = [], skipped = [];
  try {
    await context.addCookies(persona.cookies.map(({ sameSite, ...c }) => ({ ...c, sameSite: sameSite || 'Lax' })));
    const page = await context.newPage();
    // The Menu is the same on every page of the shell. The passkey page is one every signed-in
    // persona may open that is no workflow, so opening it starts no run (/ may: a storefront).
    await page.goto(`${base}/auth/register-passkey`);
    const button = page.getByRole('button', { name: 'Menu' });
    if (await button.isVisible()) await button.click();
    const hrefs = await page.locator('nav[aria-label="Main"] a[href]')
      .evaluateAll((links) => links.map((a) => a.getAttribute('href')));
    for (const href of [...new Set(hrefs)]) {
      if (startsRun(href, dispatchedTo)) { skipped.push(href); continue; }
      const response = await page.request.get(`${base}${href}`);
      checked.push(href);
      if (response.status() >= 400) problems.push(`${href} answers ${response.status()}`);
      else if (/^\/auth\//.test(new URL(response.url()).pathname)) problems.push(`${href} asks to sign in`);
    }
  } finally {
    await context.close();
  }
  return { problems, checked, skipped };
}

module.exports = { isPlatformHost, sessionOf, signedInPersonas, platformJourneys, platformHostProblem, startsRun, sweepMenu };
