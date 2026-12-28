// ABOUTME: The coverage fixture's own proof: a test tagged @route:<name> or @journey:<slug> fails unless
// ABOUTME: a main-frame navigation reached it; an hx-get does not count, and a placeholder matches one segment.
const { test, expect, unvisitedTags } = require('./fixtures/base');

// t/security/every-route-has-a-journey.t does not count this file's tags: they prove the fixture,
// and several are on tests that deliberately never reach them.
const ROUTES = [
  { name: 'terms', path: '/terms' },
  { name: 'waitlist_status', path: '/waitlist/status' },
  { name: 'waitlist_show', path: '/waitlist/:id' },
  { name: 'brand_logo', path: '/brand/logo/*file' },
  { name: 'workflow_index', path: '/:workflow' },
  { name: 'workflow_step', path: '/:workflow/:run/:step' },
];

test.describe('unvisited tags fail', () => {
  test('a visited route tag and journey tag pass', () => {
    expect(unvisitedTags(['@route:terms', '@journey:tenant-signup'], ['/terms', '/tenant-signup'], ROUTES)).toEqual([]);
  });

  test('a journey counts on any of its steps', () => {
    expect(unvisitedTags(['@journey:tenant-signup'], ['/tenant-signup/42/review'], ROUTES)).toEqual([]);
    expect(unvisitedTags(['@journey:tenant-signup'], ['/tenant-signup-old'], ROUTES)).toEqual(['@journey:tenant-signup']);
  });

  test('a placeholder matches one segment only', () => {
    expect(unvisitedTags(['@route:waitlist_show'], ['/waitlist/7'], ROUTES)).toEqual([]);
    expect(unvisitedTags(['@route:waitlist_show'], ['/waitlist/7/accept'], ROUTES)).toEqual(['@route:waitlist_show']);
  });

  test('a path counts for the route the router dispatches it to, not a later one it also matches', () => {
    expect(unvisitedTags(['@route:waitlist_show'], ['/waitlist/status'], ROUTES)).toEqual(['@route:waitlist_show']);
    expect(unvisitedTags(['@route:waitlist_status'], ['/waitlist/status'], ROUTES)).toEqual([]);
  });

  test('a tag naming no route is never visited', () => {
    expect(unvisitedTags(['@route:no_such_route'], ['/terms'], ROUTES)).toEqual(['@route:no_such_route']);
  });

  test('tags other than coverage tags are ignored', () => {
    expect(unvisitedTags(['@slow'], [], ROUTES)).toEqual([]);
  });

  test('a tagged test that reaches its route passes', { tag: ['@route:terms'] }, async ({ page }) => {
    await page.goto('/terms');
  });

  test('a tagged test that never reaches its route fails', { tag: ['@route:terms'] }, async ({ page }) => {
    test.fail();
    await page.goto('/health');
  });

  test('an hx-get request to the tagged route is not a visit', { tag: ['@route:magiclinksent'] }, async ({ page }) => {
    test.fail();
    await page.goto('/auth/login');
    const panel = page.waitForResponse((res) => new URL(res.url()).pathname === '/auth/magic-link-sent');
    await page.evaluate(() => window.htmx.ajax('GET', '/auth/magic-link-sent', { target: 'body', swap: 'none' }));
    expect((await panel).status()).toBeLessThan(400);
  });

  test('a path one segment longer than the placeholder route is not a visit', { tag: ['@route:waitlist_show'] }, async ({ page }) => {
    test.fail();
    await page.goto('/waitlist/1/accept');
  });
});
