// ABOUTME: In-page UI audits shared by the UI walkthrough spec: WCAG AA text contrast and horizontal overflow.
// ABOUTME: Pure page.evaluate helpers, so they work under @playwright/test and under a plain playwright script.

// Every visible text element's computed colour against its effective background.
// The background is found by walking up the ancestors, compositing translucent
// layers until an opaque one is reached; the canvas (white, since the app does not
// declare color-scheme) is the floor. A gradient background or gradient-clipped text
// is judged by its worst colour stop, because the text can land on any of them.
// Returns [{ el, text, fg, bg, ratio, need }] for each failure.
async function contrastFailures(page) {
  return page.evaluate(() => {
    const parse = (s) => {
      const m = s.match(/rgba?\(([^)]+)\)/);
      if (!m) return null;
      const p = m[1].split(/[ ,/]+/).filter(Boolean).map(Number);
      return { r: p[0], g: p[1], b: p[2], a: p.length > 3 ? p[3] : 1 };
    };
    const stops = (img) => (img.match(/rgba?\([^)]+\)/g) || []).map(parse).filter(Boolean);
    const over = (top, under) => {
      const a = top.a + under.a * (1 - top.a);
      if (a === 0) return { r: 0, g: 0, b: 0, a: 0 };
      const mix = (t, u) => (t * top.a + u * under.a * (1 - top.a)) / a;
      return { r: mix(top.r, under.r), g: mix(top.g, under.g), b: mix(top.b, under.b), a };
    };
    const lum = (c) => {
      const f = (v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); };
      return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
    };
    const ratio = (a, b) => {
      const [hi, lo] = [lum(a), lum(b)].sort((x, y) => y - x);
      return (hi + 0.05) / (lo + 0.05);
    };
    // Each possible effective backgrounds for el: one per gradient-stop combination, worst-case.
    const backgrounds = (el) => {
      let layers = [{ r: 255, g: 255, b: 255, a: 1 }]; // canvas
      const chain = [];
      for (let e = el; e; e = e.parentElement) chain.unshift(e);
      for (const e of chain) {
        const cs = getComputedStyle(e);
        const bgc = parse(cs.backgroundColor);
        const imgStops = cs.backgroundImage !== 'none' && cs.backgroundClip !== 'text' ? stops(cs.backgroundImage) : [];
        let next = layers;
        if (bgc && bgc.a > 0) next = next.map((l) => over(bgc, l));
        if (imgStops.length) next = imgStops.flatMap((s) => next.map((l) => over(s, l)));
        layers = next;
      }
      return layers;
    };
    const failures = [];
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    const seen = new Set();
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (!/\S/.test(n.nodeValue)) continue;
      const el = n.parentElement;
      if (!el || seen.has(el) || ['SCRIPT', 'STYLE', 'NOSCRIPT', 'OPTION'].includes(el.tagName)) continue;
      seen.add(el);
      const cs = getComputedStyle(el);
      const rect = el.getBoundingClientRect();
      if (cs.visibility === 'hidden' || cs.display === 'none' || rect.width < 2 || rect.height < 2) continue;
      let hidden = false;
      let opacity = 1;
      for (let e = el; e; e = e.parentElement) {
        const c = getComputedStyle(e);
        opacity *= parseFloat(c.opacity);
        if (c.display === 'none' || c.visibility === 'hidden') hidden = true;
        if (e.hasAttribute('disabled') || e.getAttribute('aria-disabled') === 'true') hidden = true; // WCAG exempts inactive controls
      }
      if (hidden || opacity === 0) continue; // opacity 0 is not visible (htmx indicators)
      const size = parseFloat(cs.fontSize);
      const large = size >= 24 || (size >= 18.66 && parseInt(cs.fontWeight, 10) >= 700);
      const need = large ? 3 : 4.5;
      const fgc = parse(cs.color) || { r: 0, g: 0, b: 0, a: 1 };
      const clipped = cs.webkitBackgroundClip === 'text' || cs.backgroundClip === 'text';
      const fgs = clipped && fgc.a === 0 ? stops(cs.backgroundImage) : [fgc];
      if (!fgs.length) continue;
      let worst = Infinity;
      let worstPair = null;
      for (const bg of backgrounds(el)) {
        for (const f of fgs) {
          const fg = over({ ...f, a: f.a * opacity }, bg);
          const r = ratio(fg, bg);
          if (r < worst) { worst = r; worstPair = [fg, bg]; }
        }
      }
      if (worst < need) {
        const hex = (c) => '#' + [c.r, c.g, c.b].map((v) => Math.round(v).toString(16).padStart(2, '0')).join('');
        const path = [];
        for (let e = el; e && e !== document.body && path.length < 4; e = e.parentElement) {
          path.unshift(e.tagName.toLowerCase() + (e.className && typeof e.className === 'string' ? '.' + e.className.trim().split(/\s+/).join('.') : ''));
        }
        failures.push({ el: path.join(' > '), text: n.nodeValue.trim().slice(0, 40), fg: hex(worstPair[0]), bg: hex(worstPair[1]), ratio: Math.round(worst * 100) / 100, need });
      }
    }
    return failures;
  });
}

// Pixels the page extends past the viewport (0 when it does not scroll sideways).
async function horizontalOverflow(page) {
  return page.evaluate(() => Math.max(0, document.documentElement.scrollWidth - window.innerWidth));
}

// Interactive elements that show no focus indicator when focused from the keyboard.
async function focusFailures(page, limit = 25) {
  const count = await page.evaluate(() =>
    document.querySelectorAll('a[href], button:not([disabled]), input:not([type=hidden]):not([disabled]), select:not([disabled]), textarea:not([disabled]), summary, [tabindex="0"]').length);
  const failures = [];
  await page.evaluate(() => document.activeElement && document.activeElement.blur());
  for (let i = 0; i < Math.min(count, limit); i++) {
    await page.keyboard.press('Tab');
    await page.waitForTimeout(60); // let a focus transition settle before reading its style
    const f = await page.evaluate(() => {
      let e = document.activeElement;
      while (e && e.shadowRoot && e.shadowRoot.activeElement) e = e.shadowRoot.activeElement; // web components keep focus inside
      if (!e || e === document.body) return null;
      const r = e.getBoundingClientRect();
      if (r.width < 2 || r.height < 2 || getComputedStyle(e).visibility === 'hidden') return null;
      const cs = getComputedStyle(e);
      const outline = cs.outlineStyle !== 'none' && parseFloat(cs.outlineWidth) > 0;
      const shadow = cs.boxShadow !== 'none';
      if (outline || shadow) return null;
      return { el: e.tagName.toLowerCase() + (e.className ? '.' + String(e.className).trim().split(/\s+/).join('.') : ''), text: (e.textContent || e.value || e.name || '').trim().slice(0, 30) };
    });
    if (f) failures.push(f);
  }
  return failures;
}

module.exports = { contrastFailures, horizontalOverflow, focusFailures };
