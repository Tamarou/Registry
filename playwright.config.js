// ABOUTME: Playwright configuration for Registry visual and interaction testing
// ABOUTME: Configures browsers, timeouts, and test patterns for comprehensive UI testing

const { defineConfig, devices } = require('@playwright/test');

module.exports = defineConfig({
  testDir: './t/playwright',
  fullyParallel: false,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 2 : 0,
  workers: 1,
  reporter: [
    // open: 'never' is load-bearing. Without it, a run with any failure ends by
    // serving the HTML report and blocking on "Press Ctrl+C to quit" -- a full
    // suite that finished in 45 minutes sat for six hours before anyone noticed
    // it was a web server and not a test run. The report is still written; it
    // just is not served unless someone asks for it with `npx playwright
    // show-report`.
    ['html', { open: 'never' }],
    ['junit', { outputFile: 'test-results/junit.xml' }],
    ['list']
  ],
  globalSetup: require.resolve('./t/playwright/global-setup.js'),
  globalTeardown: require.resolve('./t/playwright/global-teardown.js'),
  use: {
    baseURL: 'http://127.0.0.1:3001',
    trace: 'on-first-retry',
    screenshot: 'only-on-failure',
    video: 'retain-on-failure',
  },

  // No webServer here: Playwright starts webServer BEFORE globalSetup, but our
  // server needs the DB that globalSetup provisions. globalSetup starts both the
  // DB and the server itself, in order.

  projects: [
    {
      name: 'chromium',
      // deploy-validation runs against the LIVE production site and belongs to
      // playwright.deploy.config.js -- never the PR e2e gate, or every PR goes
      // red whenever prod is unhealthy.
      testIgnore: 'deploy-validation.spec.js',
      // PW_CHROMIUM_PATH runs on a machine whose Chromium is not the one this
      // Playwright version downloads (a sandbox with a preinstalled browser).
      use: {
        ...devices['Desktop Chrome'],
        ...(process.env.PW_CHROMIUM_PATH ? { launchOptions: { executablePath: process.env.PW_CHROMIUM_PATH } } : {}),
      },
    },
    {
      name: 'firefox',
      testIgnore: 'deploy-validation.spec.js',
      use: { ...devices['Desktop Firefox'] },
    },
  ],
});