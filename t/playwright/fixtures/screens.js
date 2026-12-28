// ABOUTME: Screenshots the page a test is on at phone, tablet, desktop and wide widths, in light and dark, for UX review.
// ABOUTME: A no-op unless UI_SCREENSHOTS names a directory, so CI runs pay nothing; restores the viewport and scheme after.

const fs = require('fs');
const path = require('path');
const { horizontalOverflow } = require('./ui-checks');

const SIZES = {
  phone:   { width: 375,  height: 812 },
  tablet:  { width: 768,  height: 1024 },
  desktop: { width: 1280, height: 800 },
  wide:    { width: 1920, height: 1080 },
};
const SCHEMES = ['light', 'dark'];

// The shell bar's height in px, or null on a page without the shell.
const barHeight = (page) => page.evaluate(() => {
  const bar = document.querySelector('header.shell-bar');
  return bar ? Math.round(bar.getBoundingClientRect().height) : null;
});

let seq = 0; // orders shots within a run, so a journey's steps sort in the order they were taken

// Capture the current page as <UI_SCREENSHOTS>/<spec>/<NNN>-<name>/<scheme>-<size>.png, and append
// one line per shot to <UI_SCREENSHOTS>/index.jsonl with the URL, its sideways overflow and its shell bar's height in px.
// The page's own state (a workflow run, a filled form) is untouched: only the viewport and the
// emulated colour scheme change, and theme.js follows prefers-color-scheme live.
async function captureScreens(page, name, testInfo) {
  const root = process.env.UI_SCREENSHOTS;
  if (!root) return;
  const spec = testInfo ? path.basename(testInfo.file, '.spec.js') : 'adhoc';
  const slug = name.replace(/[^a-z0-9]+/gi, '-').replace(/^-|-$/g, '').toLowerCase();
  const dir = path.join(root, spec, `${String(++seq).padStart(3, '0')}-${slug}`);
  fs.mkdirSync(dir, { recursive: true });

  const viewport = page.viewportSize();
  const dark = await page.evaluate(() => matchMedia('(prefers-color-scheme: dark)').matches);
  try {
    for (const scheme of SCHEMES) {
      await page.emulateMedia({ colorScheme: scheme });
      for (const [size, vp] of Object.entries(SIZES)) {
        await page.setViewportSize(vp);
        await page.waitForTimeout(100); // let layout and the theme's change listener settle
        const file = path.join(dir, `${scheme}-${size}.png`);
        await page.screenshot({ path: file, fullPage: true });
        const overflow = await horizontalOverflow(page);
        const bar = await barHeight(page);
        fs.appendFileSync(path.join(root, 'index.jsonl'),
          JSON.stringify({ spec, name, scheme, size, url: page.url(), overflow, bar, file }) + '\n');
      }
    }
  } finally {
    await page.emulateMedia({ colorScheme: dark ? 'dark' : 'light' });
    if (viewport) await page.setViewportSize(viewport);
  }
}

module.exports = { captureScreens, SIZES, SCHEMES };
