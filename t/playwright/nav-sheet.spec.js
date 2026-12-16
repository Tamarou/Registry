// ABOUTME: nav-sheet.js in a browser, on the shell's bar markup (layouts/app) served beside the real CSS and script:
// ABOUTME: the phone sheet opens modal, closes on Escape, backdrop and entry with focus returned; groups are dropdowns from 768px.
const { test, expect } = require('@playwright/test');

// The bar as layouts/app renders it for a signed-in viewer with a two-group menu: the sheet
// arrives open and the button hidden, for browsers without script.
const PAGE = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Shell probe</title>
  <link rel="stylesheet" href="/css/theme.css">
  <link rel="stylesheet" href="/css/app.css">
</head>
<body data-layout="app">
  <div class="shell">
    <header class="shell-bar">
      <a class="shell-brand" href="/admin-dashboard" data-brand><span class="brand-name">Probe Tenant</span></a>
      <button type="button" class="shell-menu-button" aria-expanded="false" aria-controls="shell-sheet" hidden>Menu</button>
      <dialog class="shell-sheet" id="shell-sheet" aria-label="Menu" open>
        <nav aria-label="Main">
          <details class="shell-group">
            <summary>Today</summary>
            <ul>
              <li><a class="shell-link" href="#day-view" data-menu-entry="in-studio-day-view">Day view</a></li>
            </ul>
          </details>
          <details class="shell-group">
            <summary>Programs</summary>
            <ul>
              <li><a class="shell-link" href="#program-setup" data-menu-entry="program-setup" aria-current="page">Program setup</a></li>
            </ul>
          </details>
        </nav>
      </dialog>
    </header>
    <main class="shell-main" id="main"><p>The page</p></main>
    <footer class="shell-footer">Powered by Registry</footer>
  </div>
  <script src="/js/components/nav-sheet.js"></script>
</body>
</html>`;

async function openProbe(page) {
  await page.route('**/shell-probe', (route) => route.fulfill({ contentType: 'text/html', body: PAGE }));
  await page.goto('/shell-probe');
}

test.describe('nav-sheet at 375px', () => {
  test.use({ viewport: { width: 375, height: 812 } });

  test('the Menu button opens the sheet as a modal and Escape closes it, returning focus', async ({ page }) => {
    await openProbe(page);
    const button = page.locator('.shell-menu-button');
    const sheet = page.locator('#shell-sheet');

    await expect(button).toBeVisible();
    await expect(sheet).toBeHidden();
    const bar = await page.locator('.shell-bar').boundingBox();
    expect(bar.height).toBeLessThanOrEqual(56);

    await button.click();
    await expect(sheet).toBeVisible();
    await expect(button).toHaveAttribute('aria-expanded', 'true');
    expect(await sheet.evaluate((el) => el.matches(':modal'))).toBe(true);

    await page.keyboard.press('Escape');
    await expect(sheet).toBeHidden();
    await expect(button).toHaveAttribute('aria-expanded', 'false');
    await expect(button).toBeFocused();
  });

  test('a backdrop click and an entry click close the sheet', async ({ page }) => {
    await openProbe(page);
    const button = page.locator('.shell-menu-button');
    const sheet = page.locator('#shell-sheet');

    await button.click();
    await expect(sheet).toBeVisible();
    // The sheet fills the screen; its empty lower area is the dialog itself, the backdrop.
    await page.mouse.click(187, 780);
    await expect(sheet).toBeHidden();
    await expect(button).toBeFocused();

    await button.click();
    await page.locator('summary', { hasText: 'Programs' }).click();
    await page.locator('a.shell-link', { hasText: 'Program setup' }).click();
    await expect(sheet).toBeHidden();
    await expect(button).toHaveAttribute('aria-expanded', 'false');
  });

  test('without script the menu renders inline and no button shows', async ({ browser }) => {
    const context = await browser.newContext({ javaScriptEnabled: false, viewport: { width: 375, height: 812 } });
    const page = await context.newPage();
    await openProbe(page);
    await expect(page.locator('.shell-menu-button')).toBeHidden();
    await expect(page.locator('#shell-sheet')).toBeVisible();
    await page.locator('summary', { hasText: 'Today' }).click();
    await expect(page.locator('a.shell-link', { hasText: 'Day view' })).toBeVisible();
    await context.close();
  });

  test('the page does not scroll sideways', async ({ page }) => {
    await openProbe(page);
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    expect(overflow).toBe(0);
  });
});

test.describe('nav-sheet at 1280px', () => {
  test.use({ viewport: { width: 1280, height: 800 } });

  test('the groups are dropdowns in the bar, one open at a time', async ({ page }) => {
    await openProbe(page);
    await expect(page.locator('.shell-menu-button')).toBeHidden();
    await expect(page.locator('#shell-sheet')).toBeVisible();

    const today = page.locator('details.shell-group', { hasText: 'Today' });
    const programs = page.locator('details.shell-group', { hasText: 'Programs' });
    await today.locator('summary').click();
    await expect(page.locator('a.shell-link', { hasText: 'Day view' })).toBeVisible();

    await programs.locator('summary').click();
    await expect(programs).toHaveAttribute('open', '');
    await expect(today).not.toHaveAttribute('open', '');

    await page.keyboard.press('Escape');
    await expect(programs).not.toHaveAttribute('open', '');
    await expect(programs.locator('summary')).toBeFocused();

    await today.locator('summary').click();
    await page.locator('main').click();
    await expect(today).not.toHaveAttribute('open', '');
  });
});
