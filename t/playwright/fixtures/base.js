// ABOUTME: Base Playwright fixtures -- shared server + shared DB model.
// ABOUTME: Exposes the shared DB URL and a registryPage with helper methods, and fails a test whose
// ABOUTME: @route:/@journey: coverage tags it never reached by a main-frame navigation.
const base = require('@playwright/test');
const dns = require('dns');
const fs = require('fs');
const path = require('path');

// RFC 6761: every *.localhost name is loopback. The browser hard-codes that, but
// page.request runs in Node, which asks the system resolver -- and only
// systemd-resolved (CI's runner) answers for tenant subdomains. Anywhere else a
// page.request to `${slug}.localhost` died with getaddrinfo ENOTFOUND.
const lookup = dns.promises.lookup;
dns.promises.lookup = (host, ...rest) =>
  lookup(/\.localhost\.?$/i.test(host) ? 'localhost' : host, ...rest);

// __dirname here is t/playwright/fixtures/; the dotfile is written by
// global-setup.js to t/playwright/ (one level up).
const dbUrl = () =>
  fs.readFileSync(path.join(__dirname, '..', '.shared-db-url'), 'utf8').trim();

// The app's GET routes in dispatch order, [{ name, path }], written by global-setup.js.
const routeTable = () =>
  JSON.parse(fs.readFileSync(path.join(__dirname, '..', '.route-patterns.json'), 'utf8'));

// A route path as a regex over a whole path: each :name or <name> placeholder is one segment,
// a *name wildcard the rest.
const routeRegex = (routePath) =>
  new RegExp('^' + routePath.split('/').map((seg) => {
    if (/^\*/.test(seg)) return '.+';
    if (/^[:<]/.test(seg)) return '[^/]+';
    return seg.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  }).join('/') + '$');

// The name of the route the router dispatches a path to: the first in the table that matches.
const dispatchedTo = (pathname, routes) => {
  const hit = routes.find((r) => routeRegex(r.path).test(pathname));
  return hit && hit.name;
};

// The coverage tags among `tags` that no path in `paths` reached. @route:<name> is reached by a path
// the router dispatches to that route; @journey:<slug> by /<slug> or one of its steps. Other tags
// are not coverage tags.
const unvisitedTags = (tags, paths, routes) => {
  const reached = new Set(paths.map((p) => dispatchedTo(p, routes)));
  return tags.filter((tag) => {
    const [, kind, name] = tag.match(/^@(route|journey):(.+)$/) || [];
    if (kind === 'route') return !reached.has(name);
    if (kind === 'journey') return !paths.some((p) => p === `/${name}` || p.startsWith(`/${name}/`));
    return false;
  });
};

const test = base.test.extend({
  // Records every main-frame navigation of every page the test opens, in its own context or one it
  // makes, and fails a test that passed without reaching each of its coverage tags. A request a page
  // makes for itself (an hx-get panel, a fetch) is no navigation, so it reaches nothing.
  coverage: [async ({ context, browser }, use, testInfo) => {
    const visits = [];
    const watchPage = (page) => page.on('framenavigated', (frame) => {
      if (frame === page.mainFrame()) visits.push(new URL(frame.url()).pathname.replace(/(?<=.)\/$/, ''));
    });
    const watchContext = (ctx) => { ctx.pages().forEach(watchPage); ctx.on('page', watchPage); };
    watchContext(context);
    const newContext = browser.newContext;
    browser.newContext = async (...args) => {
      const ctx = await newContext.apply(browser, args);
      watchContext(ctx);
      return ctx;
    };
    try { await use(visits); } finally { browser.newContext = newContext; }

    if (testInfo.status !== 'passed') return;
    const unvisited = unvisitedTags(testInfo.tags, visits, routeTable());
    if (unvisited.length) {
      throw new Error(`coverage tags never reached by a navigation: ${unvisited.join(', ')}\n`
        + `visited: ${[...new Set(visits)].join(', ') || 'nothing'}`);
    }
  }, { auto: true }],

  testDB: async ({}, use) => { await use({ dbUrl: dbUrl() }); },
  registryPage: async ({ page }, use) => {
    page.workflowUrl = (slug) => `/${slug}`;
    page.workflowRunStepUrl = (slug, runId, step) => `/${slug}/${runId}/${step}`;
    page.expectWorkflowLayout = async () => {
      await base.expect(page.locator('html')).toHaveAttribute('lang');
      await base.expect(page.locator('head meta[charset]')).toBeAttached();
      await base.expect(page.locator('script[src*="htmx"]')).toBeAttached();
    };
    page.expectUTF8Rendering = async () => {
      const emojis = await page.locator(
        'text=/[\\u{1F600}-\\u{1F64F}]|[\\u{1F300}-\\u{1F5FF}]|[\\u{1F680}-\\u{1F6FF}]|[\\u{1F1E0}-\\u{1F1FF}]/u'
      ).all();
      for (const e of emojis) { await base.expect(e).toBeVisible(); }
    };
    page.expectHTMXResponse = async (trigger, expected) => {
      await page.locator(trigger).click();
      await base.expect(page.locator(expected)).toBeVisible({ timeout: 5000 });
    };
    await use(page);
  },
});

module.exports = { test, expect: base.expect, unvisitedTags };
