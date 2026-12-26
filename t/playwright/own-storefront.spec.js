// ABOUTME: A tenant's own storefront with two program lists, in a browser: what is chosen in one list stays when something is chosen in the other,
// ABOUTME: when the address is opened again and, with JavaScript, after Back.
const { test, expect } = require('./fixtures/base');
const { execSql, newTenant, queryJson, seedTenant } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 240000 });

const PAGE = ['# Two ways to look', '', '``` program-list', '# First', '```', '', '``` program-list', '# Second', '```', ''].join('\n');
let tenant;
let camp;
let clay;

test.describe('an own storefront', () => {
  test.beforeAll(async ({ browser, testDB }) => {
    tenant = await newTenant(browser, testDB);
    camp = seedTenant(testDB, 'setup_nancy_storefront_data.pl', tenant.slug);
    clay = seedTenant(testDB, 'setup_nancy_storefront_data.pl', tenant.slug);
    execSql(testDB, tenant.slug, "INSERT INTO program_types (slug, name) VALUES ('evening-clay', 'Evening Clay')");
    execSql(testDB, tenant.slug, "UPDATE projects SET program_type_slug = 'evening-clay' WHERE name = ?", clay.program_name);
    for (const seeded of [camp, clay]) {
      [seeded.location] = queryJson(testDB, tenant.slug,
        'SELECT DISTINCT l.id, l.name FROM events e JOIN locations l ON l.id = e.location_id WHERE e.session_resource_id = ?', seeded.open_session.id);
    }
    execSql(testDB, tenant.slug, 'UPDATE theme_settings SET is_own = true');
    execSql(testDB, tenant.slug, "INSERT INTO theme_pages (page, source, base_version, saved_by) VALUES ('tenant-storefront/program-listing', ?, 1, ?)",
      PAGE, tenant.adminId);
  });

  for (const javaScriptEnabled of [true, false]) {
    const how = javaScriptEnabled ? 'with JavaScript' : 'without JavaScript';

    test(`Two lists keep their own filters, ${how}`, { tag: ['@journey:tenant-storefront'] }, async ({ browser }) => {
      const context = await browser.newContext({ javaScriptEnabled });
      const page = await context.newPage();
      await page.goto(`${tenant.base}/tenant-storefront`);
      await expect(page.getByRole('heading', { level: 1 })).toHaveText('Two ways to look');
      const lists = page.locator('program-list');
      await expect(lists).toHaveCount(2);

      // What each list shows: its programs, and what is chosen in its Location and its Program Type.
      const both = [clay.program_name, camp.program_name];
      const shows = async (...expected) => {
        for (const [i, { programs, location = '', type = '' }] of expected.entries()) {
          const list = lists.nth(i);
          await expect(list.locator('article h4'), `list ${i + 1}: its programs`).toHaveText(programs);
          await expect(list.getByLabel('Location', { exact: true }), `list ${i + 1}: its location`).toHaveValue(location);
          await expect(list.getByLabel('Program Type', { exact: true }), `list ${i + 1}: its program type`).toHaveValue(type);
        }
      };

      // Chooses in one list, and sees one request and an address with these choices in it, each name once.
      const asked = [];
      page.on('request', (request) => { if (new URL(request.url()).pathname === '/tenant-storefront') asked.push(request.url()); });
      const choose = async (i, label, option, chosen) => {
        asked.length = 0;
        const list = lists.nth(i);
        await list.getByLabel(label, { exact: true }).selectOption({ label: option });
        if (!javaScriptEnabled) await list.getByRole('button', { name: 'Filter' }).click();
        await expect.poll(() => {
          const sent = [...new URL(page.url()).searchParams];
          return sent.filter(([name, value]) => value !== '' && name !== 'csrf_token').sort();
        }).toEqual(Object.entries(chosen).sort());
        const names = [...new URL(page.url()).searchParams.keys()];
        expect(names, 'no name is in the address twice').toEqual([...new Set(names)]);
        await page.waitForLoadState('networkidle');
        expect(asked, 'one request for one choice').toHaveLength(1);
      };

      await shows({ programs: both }, { programs: both });

      const inFirst = { programs: [clay.program_name], location: clay.location.id };
      await choose(0, 'Location', clay.location.name, { location: clay.location.id });
      await shows(inFirst, { programs: both });

      const inSecond = { programs: [camp.program_name], type: 'summer-camp' };
      await choose(1, 'Program Type', 'Summer Camp', { location: clay.location.id, program_type_2: 'summer-camp' });
      await shows(inFirst, inSecond);

      await page.goto(page.url());
      await shows(inFirst, inSecond);

      if (javaScriptEnabled) {
        const back = async (chosen) => {
          await page.goBack();
          await expect.poll(() => [...new URL(page.url()).searchParams].filter(([, value]) => value !== ''), 'Back takes the last choice away').toEqual(chosen);
        };

        // First to an address that the browser loads again, and further down to one that HTMX goes back to by itself.
        await back([['location', clay.location.id]]);
        await shows(inFirst, { programs: both });

        const nowInFirst = { programs: [camp.program_name], location: camp.location.id };
        await choose(0, 'Location', camp.location.name, { location: camp.location.id });
        await shows(nowInFirst, { programs: both });
        await choose(1, 'Location', clay.location.name, { location: camp.location.id, location_2: clay.location.id });
        await shows(nowInFirst, { programs: [clay.program_name], location: clay.location.id });

        await back([['location', camp.location.id]]);
        await shows(nowInFirst, { programs: both });
        await choose(1, 'Program Type', 'Evening Clay', { location: camp.location.id, program_type_2: 'evening-clay' });
        await shows(nowInFirst, { programs: [clay.program_name], type: 'evening-clay' });
      }
      await context.close();
    });
  }
});
