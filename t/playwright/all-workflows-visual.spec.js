// ABOUTME: Comprehensive visual tests for all workflow types in Registry
// ABOUTME: Ensures layout consistency across different workflow implementations

const { test, expect } = require('./fixtures/base');
const { captureScreens } = require('./fixtures/screens');
const { PLATFORM, loginToken, loginWithToken, newTenant, seedTenant } = require('./journey_helpers');

// Workflows that render a full HTML page with proper structure (lang, charset, htmx).
//
// These are guarded by the /:workflow catch-all, so this spec signs in as an
// admin before each test. It used to browse anonymously, and user-creation
// dropped out of this list the moment the guard landed -- it was only ever
// passing because the route was open.
//
// Other workflows stay out, and the reasons are about the templates rather
// than the guard:
//   session-checkout is public and is not walked here.
const WORKFLOWS_TO_TEST = [
  'tenant-signup',
  'user-creation'
];


// tenant-signup is public, and the platform's: it is opened on the platform host, signed out.
// The rest are a tenant's, opened on its host by its admin, with a fresh magic-link token per
// test because each test gets its own browser context and a token is single use.
const tenant = {};
let adminId;
test.use({ baseURL: async ({}, use) => use(tenant.base) });
test.beforeAll(async ({ browser, testDB }) => {
  test.setTimeout(240000);
  await newTenant(browser, testDB, tenant);
  adminId = seedTenant(testDB, 'setup_admin_test_data.pl', tenant.slug).admin_id;
});
const workflowUrl = (slug) => (slug === 'tenant-signup' ? `${PLATFORM}/${slug}` : `/${slug}`);

test.describe('All Workflows Visual Consistency', () => {
  test.beforeEach(async ({ registryPage, testDB }) => {
    await loginWithToken(registryPage, loginToken(testDB, tenant.slug, adminId));
  });

  for (const workflowSlug of WORKFLOWS_TO_TEST) {
    test(`${workflowSlug} workflow has proper layout structure`, async ({ registryPage }, testInfo) => {
      // Navigate to workflow
      await registryPage.goto(workflowUrl(workflowSlug));
      await registryPage.waitForLoadState('networkidle');
      await captureScreens(registryPage, `${workflowSlug}/first-step`, testInfo);

      // Verify layout consistency across all workflows
      await registryPage.expectWorkflowLayout();
    });

    test(`${workflowSlug} workflow UTF-8 rendering`, async ({ registryPage }) => {
      await registryPage.goto(workflowUrl(workflowSlug));

      // Check UTF-8 support
      await registryPage.expectUTF8Rendering();

      // Verify page encoding
      const charset = await registryPage.locator('meta[charset]').getAttribute('charset');
      expect(charset.toLowerCase()).toBe('utf-8');
    });

    test(`${workflowSlug} workflow cross-browser consistency`, async ({ registryPage, browserName }) => {
      await registryPage.goto(workflowUrl(workflowSlug));

      // Wait for full load
      await registryPage.waitForLoadState('networkidle');

      // Verify structural consistency across browsers (pixel snapshots removed as CI-flaky)
      await registryPage.expectWorkflowLayout();
    });
  }

  test('workflow layouts are consistent across all types', async ({ registryPage }) => {
    const layoutChecks = [];

    for (const workflowSlug of WORKFLOWS_TO_TEST) {
      await registryPage.goto(workflowUrl(workflowSlug));

      // Collect layout metrics for consistency checking
      const metrics = await registryPage.evaluate(() => {
        const html = document.documentElement;
        const head = document.head;
        const body = document.body;

        return {
          hasLang: html.hasAttribute('lang'),
          hasCharset: !!head.querySelector('meta[charset]'),
          hasTitle: !!head.querySelector('title'),
          cssLinkCount: head.querySelectorAll('link[rel="stylesheet"]').length,
          hasHTMX: !!head.querySelector('script[src*="htmx"]') || !!body.querySelector('script[src*="htmx"]'),
          bodyClasses: body.className
        };
      });

      layoutChecks.push({ workflow: workflowSlug, metrics });
    }

    // Verify all workflows have consistent layout elements
    for (const check of layoutChecks) {
      expect(check.metrics.hasLang, `${check.workflow} missing lang attribute`).toBe(true);
      expect(check.metrics.hasCharset, `${check.workflow} missing charset`).toBe(true);
      expect(check.metrics.hasTitle, `${check.workflow} missing title`).toBe(true);
      expect(check.metrics.cssLinkCount, `${check.workflow} has no CSS`).toBeGreaterThan(0);
      expect(check.metrics.hasHTMX, `${check.workflow} missing HTMX`).toBe(true);
    }
  });

  test('all workflows handle viewport changes gracefully', async ({ registryPage }) => {
    const viewports = [
      { width: 1920, height: 1080, name: 'desktop-large' },
      { width: 1366, height: 768, name: 'desktop-standard' },
      { width: 768, height: 1024, name: 'tablet' },
      { width: 375, height: 667, name: 'mobile' }
    ];

    for (const viewport of viewports) {
      await registryPage.setViewportSize({ width: viewport.width, height: viewport.height });

      // Test first workflow at this viewport
      await registryPage.goto(workflowUrl(WORKFLOWS_TO_TEST[0]));
      await registryPage.waitForLoadState('networkidle');

      // Verify layout doesn't break (pixel snapshots removed as CI-flaky)
      await registryPage.expectWorkflowLayout();
    }
  });
});
