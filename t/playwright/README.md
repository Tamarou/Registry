# Playwright Tests for Registry

This directory contains automated browser tests for Registry using Playwright.

## What These Tests Do

These tests complement Registry's existing comprehensive test suite by adding:

- **Visual regression testing** - Catch layout and styling issues
- **UTF-8/emoji rendering validation** - Ensure proper encoding across browsers
- **HTMX interaction testing** - Verify dynamic behavior works correctly
- **Cross-browser compatibility** - Test in Chrome, Firefox, Safari
- **Mobile responsiveness** - Ensure mobile experience is solid
- **Component integration** - Test web components within workflow contexts

## Test Files

- `smoke-test.spec.js` - Basic connectivity and setup verification
- `workflow-layout-visual.spec.js` - Comprehensive workflow layout testing (would have caught Issue #60)
- `all-workflows-visual.spec.js` - Cross-workflow consistency testing
- `component-integration.spec.js` - Web component and HTMX interaction testing
- `fixtures/base.js` - Shared test utilities and database setup

## Running Tests

Playwright tests are **optional** and will only run if Playwright is installed:

```bash
# Run all Playwright tests (skips if Playwright not installed)
make test-playwright

# Run all tests (Perl + Playwright if available)
make test-all

# Install Playwright first if needed
npm install && npx playwright install

# Run with UI (for debugging)
npm run test:playwright:ui

# Run specific test file
npx playwright test workflow-layout-visual.spec.js

# Run with headed browser (see what's happening)
npm run test:playwright:headed
```

**Note**: If Playwright isn't installed, `make test-playwright` will show a helpful message and continue without failing.

## Test Requirements

- **Database**: Tests create isolated test databases automatically
- **Server**: Playwright config starts Registry server automatically
- **Dependencies**: Run `npm install` and `npx playwright install` first

## Coverage Tags

A test declares what it drives with Playwright tags:

```js
test('Nancy registers her child', { tag: ['@journey:session-checkout', '@route:root_handler'] }, async ({ page }) => { ... });
```

- `@journey:<workflow-slug>` is reached by a navigation to `/<slug>` or one of its steps.
- `@route:<route-name>` is reached by a navigation the router dispatches to that route (each `:placeholder` is one segment).

The base fixture records every main-frame navigation and fails a passing test that never reached one of its tags; an `hx-get` or `fetch` is no navigation. `t/security/every-route-has-a-journey.t` requires every workflow and page GET route to be tagged in some spec, or listed in `journey-exclusions.json` with a reason. Entries marked `"gap": true` are pages no journey drives yet; tag a journey and remove its entry.

## Hosts and Menus

After every passing test the base fixture (`fixtures/menu-sweep.js`) reads who was signed in where from each context's session cookie, and:

- fails a test that signed in on the platform host (`127.0.0.1` or `localhost`) unless its spec is listed in `platform-journeys.json` with a reason the journey is about the platform. A tenant's journey signs a tenant up with `newTenant` (or `signUpTenant`) in `beforeAll`, seeds its schema (`seedTenant` runs a `setup_*.pl` with `SCHEMA` set to its slug) and opens its pages on `http://<slug>.localhost:3001`, usually with `test.use({ baseURL: async ({}, use) => use(tenant.base) })`;
- opens each signed-in persona's Menu and requests each link's target as them, failing on a status of 400 or above or a sign-in page. A link to a workflow with no `<slug>/index` landing page is not requested, because its GET starts (and meters) a run; the test's annotations name the links skipped.

`fixture-checks.spec.js` is the proof of both.

## CI Integration

These tests run automatically on:
- Every push to main/develop branches
- Every pull request
- Results and screenshots are uploaded as GitHub Actions artifacts

## Following Registry Patterns

These tests follow Registry's established patterns:
- **100% pass rate required** - No failing tests allowed
- **TDD approach** - Tests define expected behavior first
- **Isolated test data** - Each test gets fresh database
- **Comprehensive coverage** - Visual, functional, and integration testing
- **Real data usage** - No mocks, tests use actual Registry workflows

## Issue #60 Prevention

The workflow layout tests specifically prevent regressions like GitHub Issue #60 by:
- Verifying complete HTML structure (html, head, body tags)
- Checking CSS and JavaScript inclusion
- Validating UTF-8 encoding and emoji rendering
- Testing layout consistency across all workflow types
- Cross-browser compatibility verification

These tests would have immediately caught the missing layout wrapper issue that caused broken styling and emoji rendering.