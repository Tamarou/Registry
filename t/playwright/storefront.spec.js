// ABOUTME: The storefront in a browser: a visitor and a parent filter the programs and go to register,
// ABOUTME: with JavaScript, where a choice is enough, and without, where the Filter button sends it.
const { test, expect } = require('./fixtures/base');
const { execSql, newTenant, queryJson, seedTenant, signedInState } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 240000 });

const PANELS = ['My bookings', 'Upcoming events', 'Recent attendance', 'Waitlist', 'Messages'];
let tenant;
let camp;
let clay;
let states;

test.describe('the storefront', () => {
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
    states = {
      visitor: undefined,
      parent: await signedInState(browser, testDB, tenant.slug, camp.returning_parent.user_id, tenant.base),
    };
  });

  for (const who of ['visitor', 'parent']) {
    for (const javaScriptEnabled of [true, false]) {
      const how = javaScriptEnabled ? 'with JavaScript' : 'without JavaScript';

      test(`a ${who} filters the programs and goes to register, ${how}`, { tag: ['@journey:tenant-storefront'] }, async ({ browser }) => {
        const context = await browser.newContext({ storageState: states[who], javaScriptEnabled });
        const page = await context.newPage();
        await page.goto(`${tenant.base}/tenant-storefront`);
        const programs = page.locator('#program-catalog article h3');
        const both = [clay.program_name, camp.program_name];
        await expect(programs).toHaveText(both);

        const panels = page.locator('family-home article.card');
        await expect(panels).toHaveCount(who === 'parent' ? PANELS.length : 0);
        if (who === 'parent') {
          await expect(panels.locator('> h2')).toHaveText(PANELS);
          const loading = panels.getByText('Loading…', { exact: true });
          await expect(loading).toHaveCount(javaScriptEnabled ? 0 : PANELS.length);
          if (javaScriptEnabled) await expect(page.locator('#family-messages')).toContainText('No recent messages');
        }

        // A choice asks for the programs by itself, once; without a script the button does.
        const button = page.getByRole('button', { name: 'Filter' });
        await expect(button).toHaveCount(javaScriptEnabled ? 0 : 1);
        const asked = [];
        page.on('request', (request) => { if (new URL(request.url()).pathname === '/tenant-storefront') asked.push(request.url()); });
        const choose = async (label, option, query) => {
          asked.length = 0;
          await page.getByLabel(label, { exact: true }).selectOption({ label: option });
          if (!javaScriptEnabled) await button.click();
          // The application adds a CSRF field to every form, so without a script the address has it too.
          await expect.poll(() => {
            const { pathname, searchParams } = new URL(page.url());
            return [pathname, [...searchParams].filter(([name]) => javaScriptEnabled || name !== 'csrf_token')];
          }).toEqual(['/tenant-storefront', Object.entries(query)]);
          expect(asked, 'one request for one choice').toHaveLength(1);
        };

        await choose('Location', clay.location.name, { location: clay.location.id, program_type: '' });
        await expect(programs).toHaveText([clay.program_name]);
        await expect(page.getByLabel('Location', { exact: true })).toHaveValue(clay.location.id);

        await choose('Program Type', 'Summer Camp', { location: clay.location.id, program_type: 'summer-camp' });
        await expect(programs).toHaveCount(0);
        await expect(page.getByRole('heading', { level: 1 })).toHaveText('No programs match your filters');

        if (javaScriptEnabled) {
          await page.goBack();
          await expect(programs, 'Back shows what was listed').toHaveText([clay.program_name]);
          await expect(page.getByLabel('Location', { exact: true }), 'and what was chosen').toHaveValue(clay.location.id);
          await expect(page.getByLabel('Program Type', { exact: true })).toHaveValue('');
          await choose('Program Type', 'Summer Camp', { location: clay.location.id, program_type: 'summer-camp' });
        }

        await page.getByRole('link', { name: 'view all programs' }).click();
        await expect(page).toHaveURL(`${tenant.base}/tenant-storefront`);
        await expect(programs).toHaveText(both);

        await choose('Program Type', 'Summer Camp', { location: '', program_type: 'summer-camp' });
        await expect(programs).toHaveText([camp.program_name]);

        const session = page.locator('#program-catalog li').filter({ hasText: camp.open_session.name });
        await session.getByRole('link', { name: 'Register' }).click();
        await expect(page).toHaveURL(`${tenant.base}/session-checkout`);
        await expect(page.locator('#workflow-content')).toBeVisible();
        await context.close();
      });
    }
  }
});
