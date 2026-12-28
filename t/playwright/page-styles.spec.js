// ABOUTME: How an own storefront's words look in a browser, on a phone and in a wide window: a column with room at its sides, headings that
// ABOUTME: fall in size, an empty list of a normal height with one main heading, and nothing pasted that is wider than the window.
// ABOUTME: And how words look around the form of a step's page, in its card.
const { test, expect } = require('./fixtures/base');
const { contrastFailures, horizontalOverflow } = require('./fixtures/ui-checks');
const { execSql, newTenant, seedTenant, signedInState } = require('./journey_helpers');

test.describe.configure({ mode: 'serial', timeout: 240000 });

const WINDOWS = [{ width: 390, height: 844 }, { width: 1280, height: 720 }, { width: 1800, height: 1000 }];
const LIST = '``` program-list\n```\n';
const WORDS = 'Clay is dug, dried, mixed and left to rest before anyone shapes it, and what is made of it is fired twice.';
const EVERY_BLOCK = [
  '# Clay in spring', WORDS, '## What we make', `**Bowls**, *cups* and \`tiles\`. [Read more](/teachers). ${WORDS}`,
  '### For children', `- ${WORDS}\n- Bring\n  - an apron\n  - a snack`, '#### In the morning', `1. ${WORDS}\n2. Clean up`,
  '##### Good to know', `> ${WORDS}\n>\n> A parent`, '###### Small print', '```\nMonday   3:30 to 5:00\n```', '---', LIST, 'Words below the list.', '',
].join('\n\n');

let tenant;

const show = (source) => execSql(tenant.testDB, tenant.slug,
  "INSERT INTO theme_pages (page, source, base_version, saved_by) VALUES ('tenant-storefront/program-listing', ?, 1, ?)", source, tenant.adminId);

// Runs `check` on the storefront in a window of each size.
async function inEachWindow(browser, windows, check, options = {}) {
  for (const viewport of windows) {
    const context = await browser.newContext({ viewport, ...options });
    const page = await context.newPage();
    await page.goto(`${tenant.base}/tenant-storefront`);
    await check(page, viewport);
    await context.close();
  }
}

// The words and elements of the page that stand, or reach, outside of the window: `room` pixels inside it for the
// page's own words, and its edge for all else. What a box scrolls within itself counts as the box. The page hides
// what is too wide, so that it does not scroll says little.
const outside = (page, room) => page.evaluate((space) => {
  const root = document.querySelector('.landing-page');
  const found = [];
  const look = (what, box, from) => {
    if (box.width > 0 && (box.left < from - 0.5 || box.right > innerWidth - from + 0.5)) found.push(`${what}: ${box.left} to ${box.right}`);
  };
  for (const element of root.querySelectorAll('*')) {
    if (!element.parentElement.closest('pre')) look(element.tagName, element.getBoundingClientRect(), 0);
  }
  const texts = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  while (texts.nextNode()) {
    const parent = texts.currentNode.parentElement;
    if (!/\S/.test(texts.currentNode.data) || parent.closest('pre, select, script, noscript')) continue;
    const range = document.createRange();
    range.selectNodeContents(texts.currentNode);
    for (const box of range.getClientRects()) look(texts.currentNode.data.slice(0, 30), box, parent.closest('program-list') ? 0 : space);
  }
  return found;
}, room);

// Each heading must be smaller than the one before it, or as large and of another colour.
const headingsNotTold = (page, root) => page.evaluate((selector) => {
  const looks = [1, 2, 3, 4, 5, 6].map((level) => {
    const style = getComputedStyle(document.querySelector(`${selector} > h${level}`));
    return { level, size: parseFloat(style.fontSize), color: style.color };
  });
  return looks.slice(1).filter((look, i) => look.size > looks[i].size || (look.size === looks[i].size && look.color === looks[i].color));
}, root);

test.describe('the look of an own storefront', () => {
  test.beforeAll(async ({ browser, testDB }) => {
    tenant = await newTenant(browser, testDB);
    tenant.testDB = testDB;
    seedTenant(testDB, 'setup_nancy_storefront_data.pl', tenant.slug);
    execSql(testDB, tenant.slug, 'UPDATE theme_settings SET is_own = true');
  });

  test('words and headings on a page of full width can be read', { tag: ['@journey:tenant-storefront'] }, async ({ browser }) => {
    show(EVERY_BLOCK);
    for (const colorScheme of ['light', 'dark']) {
      await inEachWindow(browser, WINDOWS, async (page, { width }) => {
        await expect(page.getByRole('heading', { level: 1 })).toHaveText('Clay in spring');
        expect(await outside(page, 12), `${width}: the words have room at the sides, and nothing is wider than the window`).toEqual([]);
        expect(await headingsNotTold(page, '.landing-page'), `${width}: each heading is less than the one before`).toEqual([]);
        expect((await contrastFailures(page)).filter(({ el }) => /landing-page/.test(el)), `${width}: ${colorScheme}: the words stand out`).toEqual([]);

        // One column that is no wider than a line can be read, and begins where the cards do.
        const boxes = await page.locator('.landing-page > :not(program-list, script)').evaluateAll((all) => all.map((element) => {
          const { left, right } = element.getBoundingClientRect();
          return [Math.round(left), Math.round(innerWidth - right)];
        }));
        expect(new Set(boxes.map(String)).size, `${width}: every block has the same edges`).toBe(1);
        const cards = await page.locator('.landing-features-container').first().evaluate((node) => Math.round(node.getBoundingClientRect().left));
        expect(boxes[0][0], `${width}: in line with the programs`).toBe(cards);
        expect(width - boxes[0][0] - boxes[0][1], `${width}: as wide as a line can be read`).toBeLessThanOrEqual(800);

        // The storefront's contract has no form and no photo yet, so these are put in as Registry::PageHtml writes them.
        await page.locator('.landing-page').evaluate((root) => {
          const wide = `data:image/svg+xml,${encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="3000" height="300"/>')}`;
          root.insertAdjacentHTML('beforeend', `<p><img src="${wide}" alt="A kiln"></p>
            <form method="POST" action=""><div class="form-group"><label class="form-label" for="a.name">Name</label><input type="text" id="a.name" name="name"></div><button type="submit">Send</button></form>`);
          return root.querySelector('img').decode();
        });
        expect(await outside(page, 12), `${width}: nor is a photo or a form`).toEqual([]);

        // The same headings on a page that is not of full width.
        await page.evaluate(() => {
          const main = document.querySelector('main');
          main.innerHTML = [1, 2, 3, 4, 5, 6].map((level) => `<h${level}>Heading</h${level}>`).join('');
          main.className = 'shell-main';
        });
        expect(await headingsNotTold(page, '.shell-main'), `${width}: nor in the shell's column`).toEqual([]);
      }, { colorScheme });
    }
  });

  test('the title of a kind of program looks the same at every level', { tag: ['@journey:tenant-storefront'] }, async ({ browser }) => {
    const look = async (page, level) => {
      const title = page.locator('.landing-features-title', { hasText: 'Summer Camp' });
      await expect(title).toHaveCount(1);
      expect(await title.evaluate((node) => node.tagName)).toBe(`H${level}`);
      return title.evaluate((node) => {
        const style = getComputedStyle(node);
        return Object.fromEntries([...style].filter((name) => !name.startsWith('--')).map((name) => [name, style.getPropertyValue(name)]));
      });
    };
    for (const viewport of WINDOWS) {
      const looks = [];
      for (const [source, level] of [[LIST, 2], [`# Clay\n\n## Now\n\n${LIST}`, 3], [`# Clay\n\n### Now\n\n${LIST}`, 4]]) {
        show(source);
        await inEachWindow(browser, [viewport], async (page) => { looks.push(await look(page, level)); });
      }
      expect(looks[1], `${viewport.width}: under a heading`).toEqual(looks[0]);
      expect(looks[2], `${viewport.width}: and a smaller one`).toEqual(looks[0]);
    }
  });

  test('a long word and a wide block stay inside a phone', { tag: ['@journey:tenant-storefront'] }, async ({ browser }) => {
    const address = `https://www.example.com/${'a'.repeat(176)}`;
    const arabic = 'الطين يُستخرج ويُجفف ويُخلط ثم يُترك ليرتاح قبل أن يشكله أحد، وما يُصنع منه يُحرق مرتين.';
    show([
      `# ${'Clay'.repeat(30)}`, `[${address}](${address})`, `- ${'b'.repeat(200)}\n- [${address}](${address})`, `> ${'c'.repeat(200)}`, `\`${'d'.repeat(200)}\``,
      `\`\`\`\n${'e'.repeat(200)}\n\`\`\``, arabic, `- ${arabic}\n- ${arabic}`, `\`\`\` program-list\n# ${'Kiln'.repeat(30)}\n\`\`\``, '',
    ].join('\n\n'));
    await inEachWindow(browser, [WINDOWS[0]], async (page) => {
      expect(address).toHaveLength(200);
      expect(await outside(page, 12), 'nothing is wider than the window').toEqual([]);
      expect(await horizontalOverflow(page), 'the page does not scroll sideways').toBe(0);
      expect(await page.locator('.landing-page').evaluate((root) => root.scrollWidth - root.clientWidth), 'nor does it hide something').toBe(0);

      const block = page.locator('.landing-page > pre');
      expect(await block.evaluate((pre) => { pre.scrollLeft = 9999; return pre.scrollLeft; }), 'the block of code scrolls within itself').toBeGreaterThan(0);

      await page.getByRole('link', { name: 'Register' }).first().click();
      await expect(page, 'the button to register can be pressed').toHaveURL(/\/session-checkout/);
    });
  });

  test('an empty list has a normal height', { tag: ['@journey:tenant-storefront'] }, async ({ browser, testDB }) => {
    execSql(testDB, tenant.slug, "UPDATE projects SET status = 'draft'");
    for (const [source, level, title] of [[`# Clay in spring\n\n${LIST}`, 2, 'Clay in spring'], [LIST, 1, 'Coming Soon']]) {
      show(source);
      await inEachWindow(browser, WINDOWS, async (page, { width, height }) => {
        await expect(page.getByRole('heading', { level, name: 'Coming Soon' })).toBeVisible();
        await expect(page.getByRole('heading', { level: 1 }), `${width}: one main heading`).toHaveText([title]);
        const section = await page.locator('program-list section', { hasText: 'Coming Soon' }).boundingBox();
        expect(section.height, `${width}: less than half of the window`).toBeLessThan(height / 2);
        expect(await outside(page, 12), `${width}: nothing is wider than the window`).toEqual([]);
      });
    }
  });
});

test.describe("the look of words on a step's page", () => {
  const FORM = '``` form location "Continue"\ntext-input name "Name"\nselect time_zone @time_zones label="Time zone"\n```';
  let storageState;

  test.beforeAll(async ({ browser, testDB }) => {
    tenant = await newTenant(browser, testDB);
    tenant.testDB = testDB;
    storageState = await signedInState(browser, testDB, tenant.slug, tenant.adminId, tenant.base);
    execSql(testDB, tenant.slug, 'UPDATE theme_settings SET is_own = true');
  });

  // Opens the form of a new location, with this text, in a window of each size.
  const eachWay = async (browser, source, check) => {
    execSql(tenant.testDB, tenant.slug,
      "INSERT INTO theme_pages (page, source, base_version, saved_by) VALUES ('location-management/location-details', ?, 1, ?)", source, tenant.adminId);
    for (const viewport of WINDOWS) {
      for (const colorScheme of ['light', 'dark']) {
        const context = await browser.newContext({ storageState, viewport, colorScheme });
        const page = await context.newPage();
        await page.goto(`${tenant.base}/location-management`);
        await page.getByRole('button', { name: 'Create New Location' }).click();
        await expect(page).toHaveURL(/\/location-details$/);
        await check(page, `${viewport.width}, ${colorScheme}`);
        await context.close();
      }
    }
  };

  test('words around a form have room and stay in the card', { tag: ['@journey:location-management'] }, async ({ browser }) => {
    const long = 'Longword'.repeat(20);
    const source = [
      `# ${long}`, 'Please fill in **every** line.', '## Before you start', `- the address\n- ${long}\n  - the keys`, '1. one\n2. two', `> Ask Ana.\n>\n> ${long}`,
      '```\nMonday   3:30 to 5:00\n```', '---', '##### Good to know', `[${long}](/x) and \`${long}\``, FORM, 'Thanks for this.', '',
    ].join('\n\n');
    await eachWay(browser, source, async (page, how) => {
      expect(await horizontalOverflow(page), `${how}: the page does not scroll sideways`).toBe(0);
      const found = await page.locator('#workflow-content').evaluate((card) => {
        const { paddingLeft, paddingRight } = getComputedStyle(card);
        const edges = card.getBoundingClientRect();
        const [left, right] = [edges.left + parseFloat(paddingLeft), edges.right - parseFloat(paddingRight)];
        const blocks = [...card.querySelectorAll('form')].at(-1).parentElement.children;
        const shown = [...blocks].filter((block) => block.tagName !== 'SCRIPT');
        const wrong = [];
        shown.forEach((block, i) => {
          const box = block.getBoundingClientRect();
          if (box.left < left - 1 || box.right > right + 1) wrong.push(`${block.tagName} is outside`);
          if (i && box.top - shown[i - 1].getBoundingClientRect().bottom < 12) wrong.push(`${block.tagName} is close to what is above it`);
        });
        for (const list of card.querySelectorAll('ul, ol')) {
          if (parseFloat(getComputedStyle(list).paddingLeft) < 24) wrong.push(`${list.tagName} has no room for its marks`);
        }
        const quote = getComputedStyle(card.querySelector('blockquote'));
        if (!(parseFloat(quote.borderLeftWidth) > 0 && parseFloat(quote.paddingLeft) > 0)) wrong.push('the quote looks like text');
        return { wrong, many: shown.length };
      });
      expect(found, how).toEqual({ wrong: [], many: 11 });
      expect((await contrastFailures(page)).filter(({ el }) => /page-content/.test(el)), `${how}: the words stand out`).toEqual([]);

      // No step's contract has a photo yet, so one is put in as Registry::PageHtml writes it.
      const [width, room] = await page.locator('#workflow-content blockquote').evaluate(async (quote) => {
        const wide = `data:image/svg+xml,${encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="3000" height="300"/>')}`;
        quote.insertAdjacentHTML('afterend', `<p><img src="${wide}" alt="A kiln"></p>`);
        const photo = quote.nextElementSibling.firstElementChild;
        await photo.decode();
        return [photo.getBoundingClientRect().width, photo.parentElement.getBoundingClientRect().width];
      });
      expect(width, `${how}: a photo is no wider than the words`).toBeLessThanOrEqual(room);
    });
  });

  test('a form alone stands at the top of its card', { tag: ['@journey:location-management'] }, async ({ browser }) => {
    await eachWay(browser, `# Place\n\n${FORM}\n`, async (page, how) => {
      const [above, below] = await page.locator('#workflow-content').evaluate((card) => {
        const [outer, form] = [card, [...card.querySelectorAll('form')].at(-1)].map((node) => node.getBoundingClientRect());
        const { paddingTop, paddingBottom, borderTopWidth } = getComputedStyle(card);
        const edge = parseFloat(borderTopWidth);
        return [form.top - outer.top - edge - parseFloat(paddingTop), outer.bottom - form.bottom - edge - parseFloat(paddingBottom)].map(Math.round);
      });
      expect([above, below], `${how}: with no more room than the card's`).toEqual([0, 0]);
      await expect(page.locator('#workflow-content label.required')).toHaveText(['Name', 'Time zone']);
    });
  });
});
