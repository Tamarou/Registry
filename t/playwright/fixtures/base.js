// ABOUTME: Base Playwright fixtures -- shared server + shared DB model, and the checks after every test:
// ABOUTME: coverage tags reached by a navigation, sign-in on the platform host only for a listed platform
// ABOUTME: journey, each signed-in persona's menu links answering below 400, and no script the page policy refused.
const base = require('@playwright/test');
const dns = require('dns');
const fs = require('fs');
const path = require('path');
const { signedInPersonas, platformJourneys, platformHostProblem, sweepMenu } = require('./menu-sweep');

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

// Records, in `seen`, each script the page policy refuses in any page of `ctx`:
// { directive, blocked, page, sample }.
const watchPolicy = async (ctx, seen) => {
  await ctx.exposeBinding('reportRefusedScript', (source, violation) => { seen.push(violation); });
  await ctx.addInitScript(() => {
    const report = window.reportRefusedScript;
    window.addEventListener('securitypolicyviolation', (e) => {
      if (!e.effectiveDirective.startsWith('script-src')) return;
      report({ directive: e.effectiveDirective, blocked: e.blockedURI, page: e.documentURI, sample: e.sample });
    }, true);
  });
};

// Why refused scripts fail a test, or null when there are none. Empties `seen`.
const refusedScriptsProblem = (seen) => {
  const refused = seen.splice(0).map((v) => `${v.directive} refused ${v.blocked} on ${v.page} ${v.sample}`.trim());
  return refused.length ? `the page policy refused a script:\n${[...new Set(refused)].join('\n')}` : null;
};

const test = base.test.extend({
  // The scripts the page policy has refused and no test has answered for, in every context of the
  // worker's browser: a test's own, one it makes with browser.newContext or newPage, and one made in
  // a beforeAll, which runs before any test's fixtures. Any left when a test ends fails it (see
  // coverage). A test that expects some takes them out: expect(refusedScripts.splice(0)).toEqual(...).
  refusedScripts: [async ({ browser }, use) => {
    const seen = [];
    const newContext = browser.newContext;
    browser.newContext = async (...args) => {
      const ctx = await newContext.apply(browser, args);
      await watchPolicy(ctx, seen);
      return ctx;
    };
    try { await use(seen); } finally { browser.newContext = newContext; }
    const problem = refusedScriptsProblem(seen);
    if (problem) throw new Error(problem);
  }, { scope: 'worker', auto: true }],

  // Watches every context the test uses, its own and any it makes with browser.newContext (or
  // newPage), and after a passing test runs the checks below. Each fails the test:
  // - coverage: a @route:/@journey: tag no main-frame navigation reached. A request a page makes for
  //   itself (an hx-get panel, a fetch) is no navigation, so it reaches nothing;
  // - host: a sign-in on the platform host by a spec platform-journeys.json does not list with a reason;
  // - menu: a link in a signed-in persona's Menu that answers 400 or above, or asks to sign in.
  //   Links whose GET would start a run (a workflow without a landing page) are not requested;
  // - policy: a script the page policy refused that the test did not take out of refusedScripts.
  coverage: [async ({ context, browser, refusedScripts }, use, testInfo) => {
    const visits = [];
    const personas = new Map(); // host|user -> persona, from each context's cookies at its close
    const record = async (ctx) => {
      for (const p of signedInPersonas(await ctx.cookies().catch(() => []))) personas.set(`${p.host}|${p.userId}`, p);
    };
    const watchPage = (page) => page.on('framenavigated', (frame) => {
      if (frame === page.mainFrame()) visits.push(new URL(frame.url()).pathname.replace(/(?<=.)\/$/, ''));
    });
    const watched = new Set();
    const watchContext = (ctx) => {
      watched.add(ctx);
      ctx.pages().forEach(watchPage);
      ctx.on('page', watchPage);
      const close = ctx.close;
      ctx.close = async (...args) => { await record(ctx); watched.delete(ctx); return close.apply(ctx, args); };
    };
    watchContext(context);
    const newContext = browser.newContext;
    browser.newContext = async (...args) => {
      const ctx = await newContext.apply(browser, args);
      watchContext(ctx);
      return ctx;
    };
    try { await use(visits); } finally { browser.newContext = newContext; }
    // Contexts made before the test (a beforeAll's page shared by a serial describe) count as well.
    for (const ctx of new Set([...watched, ...browser.contexts()])) await record(ctx);

    const refused = refusedScriptsProblem(refusedScripts);
    if (testInfo.status !== 'passed') {
      // The test has failed already; a refused script may be why.
      if (refused) throw new Error(refused);
      return;
    }
    const routes = routeTable();
    const problems = refused ? [refused] : [];
    const unvisited = unvisitedTags(testInfo.tags, visits, routes);
    if (unvisited.length) {
      problems.push(`coverage tags never reached by a navigation: ${unvisited.join(', ')}\n`
        + `visited: ${[...new Set(visits)].join(', ') || 'nothing'}`);
    }
    const signedIn = [...personas.values()];
    const host = platformHostProblem(path.basename(testInfo.file), signedIn, platformJourneys());
    if (host) problems.push(host);
    const port = new URL(testInfo.project.use.baseURL).port;
    const skipped = [];
    for (const persona of signedIn) {
      const swept = await sweepMenu(browser, persona, { port, newContext, dispatchedTo: (p) => dispatchedTo(p, routes) });
      problems.push(...swept.problems.map((p) => `menu of user ${persona.userId} on ${persona.host}: ${p}`));
      skipped.push(...swept.skipped);
    }
    if (skipped.length) testInfo.annotations.push({ type: 'menu sweep skipped (starts a run)', description: [...new Set(skipped)].join(' ') });
    if (problems.length) throw new Error(problems.join('\n'));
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

module.exports = { test, expect: base.expect, unvisitedTags, dispatchedTo, routeTable };
