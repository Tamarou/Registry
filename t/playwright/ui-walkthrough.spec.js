// ABOUTME: UI walkthrough gate: a representative page of every kind, in light and dark, at phone and desktop widths.
// ABOUTME: Fails on WCAG AA text contrast, sideways page scroll at 375px, and keyboard-focusable controls with no focus indicator.

const { test, expect } = require('./fixtures/base');
const { PLATFORM, newTenant, seedTenant, signedInState, platformAdminId } = require('./journey_helpers');
const { contrastFailures, horizontalOverflow, focusFailures } = require('./fixtures/ui-checks');
const { captureScreens } = require('./fixtures/screens');

const SCHEMES = ['light', 'dark'];
const SIZES = { phone: { width: 375, height: 812 }, desktop: { width: 1280, height: 800 } };

// One page per kind of screen. `role` names whose session loads it; `anon` loads signed out on the platform host.
// A tenant's admin and parent load theirs on its host; the platform admin loads the platform's pages on the platform host.
// Workflow first steps stand for the workflow layout; the rest stand for the default and dashboard layouts.
const PAGES = [
  { role: 'anon', path: '/', name: 'landing' },
  { role: 'anon', path: '/auth/login', name: 'login' },
  { role: 'anon', path: '/auth/magic-link-sent', name: 'magic-link-sent' },
  { role: 'anon', path: '/auth/magic/not-a-token', name: 'magic-link-error' },
  { role: 'anon', path: '/terms', name: 'terms' },
  { role: 'anon', path: '/no-such-page', name: 'not-found' },
  { role: 'anon', path: '/tenant-signup', name: 'tenant-signup' },
  { role: 'anon', path: '/session-checkout', name: 'checkout' },
  { role: 'anon', path: '/tenant-storefront', name: 'storefront' },
  { role: 'admin', path: '/admin-dashboard', name: 'admin-dashboard' }, // also /admin/dashboard's target
  { role: 'admin', path: '/admin/connections', name: 'admin-connections' },
  { role: 'admin', path: '/offer-publishing', name: 'workflow-offer-publishing' }, // the payments page, also /admin/billing's target
  { role: 'admin', path: '/admin/domains', name: 'admin-domains' },
  { role: 'admin', path: '/admin/brand', name: 'admin-brand' },
  { role: 'admin', path: '/admin/messaging', name: 'admin-messaging' },
  { role: 'admin', path: '/program-setup', name: 'program-setup' },
  { role: 'admin', path: '/teacher/', name: 'teacher' },
  { role: 'admin', path: '/messages', name: 'admin-messages' },
  { role: 'platform', path: '/platform-tenants', name: 'platform-tenants' }, // each /platform/* GET redirects to its page
  { role: 'platform', path: '/platform-revenue', name: 'platform-revenue' },
  { role: 'platform', path: '/platform-usage', name: 'platform-usage' },
  { role: 'platform', path: '/platform-runbook', name: 'platform-runbook' },
  { role: 'platform', path: '/platform-settings', name: 'platform-settings' },
  { role: 'admin', path: '/session-setup', name: 'workflow-session-setup' },
  { role: 'admin', path: '/program-creation', name: 'workflow-program-creation' },
  { role: 'admin', path: '/location-management', name: 'workflow-location-management' },
  { role: 'admin', path: '/user-creation', name: 'workflow-user-creation' }, // the people page, also /admin/people's target
  { role: 'parent', path: '/tenant-storefront', name: 'family-home' }, // a parent's home; /parent/dashboard redirects here
  { role: 'parent', path: '/messages', name: 'parent-messages' },
];

test.describe.configure({ timeout: 120000 });

let states; // role -> storageState, signed in once so each page test starts from a session
let bases;  // role -> the host its pages load on

test.beforeAll(async ({ browser, testDB }) => {
  test.setTimeout(300000);
  const tenant = await newTenant(browser, testDB);
  const platformAdmin = platformAdminId(testDB);
  const signIns = {
    admin: [tenant.slug, seedTenant(testDB, 'setup_admin_test_data.pl', tenant.slug).admin_id, tenant.base],
    parent: [tenant.slug, seedTenant(testDB, 'setup_parent_dashboard_data.pl', tenant.slug).parent_id, tenant.base],
    platform: ['registry', platformAdmin, PLATFORM],
  };
  states = { anon: undefined };
  bases = { anon: PLATFORM };
  for (const [role, [schema, id, base]] of Object.entries(signIns)) {
    states[role] = await signedInState(browser, testDB, schema, id, base);
    bases[role] = base;
  }
});

for (const scheme of SCHEMES) {
  for (const [size, viewport] of Object.entries(SIZES)) {
    test.describe(`${scheme} ${size}`, () => {
      for (const { role, path, name } of PAGES) {
        test(`${name} reads and fits`, async ({ browser }, testInfo) => {
          const ctx = await browser.newContext({ baseURL: bases[role], viewport, colorScheme: scheme, storageState: states[role] });
          const page = await ctx.newPage();
          // Sampled before any DOMContentLoaded handler of the page's own runs: a theme applied from there is a flash.
          await page.addInitScript(() => {
            document.addEventListener('DOMContentLoaded', () => { window.__themeAtDCL = document.documentElement.dataset.theme; });
          });
          const res = await page.goto(path);
          await page.waitForLoadState('networkidle');
          expect(res.status(), `${path} should render`).toBeLessThan(500);

          // The page must follow the colour scheme from first paint, not be switched by script afterwards.
          const dark = await page.evaluate(() => matchMedia('(prefers-color-scheme: dark)').matches);
          expect(dark).toBe(scheme === 'dark');
          expect(await page.evaluate(() => window.__themeAtDCL), 'theme is set on <html> before first paint').toBe(scheme);
          expect(await page.evaluate(() => document.body.dataset.theme), 'body does not override the theme').toBeUndefined();

          const contrast = await contrastFailures(page);
          expect(contrast, `text below WCAG AA on ${path}`).toEqual([]);

          if (size === 'phone') {
            expect(await horizontalOverflow(page), `${path} scrolls sideways at 375px`).toBe(0);
          }

          expect(await focusFailures(page), `controls with no focus indicator on ${path}`).toEqual([]);
          // After the checks: the capture switches scheme and width, which the checks must not see.
          if (scheme === SCHEMES[0] && size === 'phone') await captureScreens(page, name, testInfo);
          await ctx.close();
        });
      }
    });
  }
}
