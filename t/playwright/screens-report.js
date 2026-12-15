// ABOUTME: Builds <dir>/index.html, a contact sheet of the UI_SCREENSHOTS captures grouped by spec, then shot in order.
// ABOUTME: Usage: node t/playwright/screens-report.js <dir>. One row per shot per scheme, phone|tablet|desktop|wide; red badge on overflow.

const fs = require('fs');
const path = require('path');

const SIZES = ['phone', 'tablet', 'desktop', 'wide'];
const SCHEMES = ['light', 'dark'];

const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

function build(root) {
  const lines = fs.readFileSync(path.join(root, 'index.jsonl'), 'utf8').split('\n').filter(Boolean);
  const specs = new Map(); // spec -> Map(shotDir -> { name, url, cells: { scheme/size: rec } })
  for (const rec of lines.map((l) => JSON.parse(l))) {
    if (!specs.has(rec.spec)) specs.set(rec.spec, new Map());
    const shots = specs.get(rec.spec);
    const key = path.dirname(rec.file);
    if (!shots.has(key)) shots.set(key, { name: rec.name, url: rec.url, cells: {} });
    shots.get(key).cells[`${rec.scheme}/${rec.size}`] = rec;
  }

  let shotCount = 0, overflowCount = 0;
  const body = [];
  for (const [spec, shots] of specs) {
    body.push(`<h2 id="${esc(spec)}">${esc(spec)} <small>${shots.size} shots</small></h2>`);
    for (const shot of shots.values()) {
      shotCount++;
      const rows = SCHEMES.map((scheme) => {
        const cells = SIZES.map((size) => {
          const rec = shot.cells[`${scheme}/${size}`];
          if (!rec) return '<td class="missing">missing</td>';
          const rel = path.relative(root, rec.file).split(path.sep).map(encodeURIComponent).join('/');
          if (rec.overflow > 0) overflowCount++;
          const badge = rec.overflow > 0 ? `<span class="badge">+${rec.overflow}px</span>` : '';
          return `<td class="${size}"><a href="${rel}"><img loading="lazy" src="${rel}" alt="${esc(shot.name)} ${scheme} ${size}"></a>${badge}</td>`;
        }).join('');
        return `<tr><th>${scheme}</th>${cells}</tr>`;
      }).join('');
      body.push(`<section><h3>${esc(shot.name)}</h3><p class="url">${esc(shot.url)}</p>
<table><thead><tr><th></th>${SIZES.map((s) => `<th>${s}</th>`).join('')}</tr></thead><tbody>${rows}</tbody></table></section>`);
    }
  }

  const nav = [...specs].map(([s, shots]) => `<a href="#${esc(s)}">${esc(s)} (${shots.size})</a>`).join(' ');
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>UI screenshots</title>
<style>
body { font: 14px/1.4 system-ui, sans-serif; margin: 16px; background: #fff; color: #111; }
nav a { margin-right: 12px; white-space: nowrap; }
h2 { margin-top: 32px; border-bottom: 2px solid #888; } h2 small { font-weight: normal; color: #666; }
section { margin: 16px 0 24px; } h3 { margin: 0; } .url { margin: 0 0 4px; color: #555; font-size: 12px; word-break: break-all; }
table { border-collapse: collapse; table-layout: fixed; width: 100%; }
th, td { border: 1px solid #ccc; padding: 4px; vertical-align: top; position: relative; }
thead th { background: #eee; } tbody th { width: 3.5em; font-weight: normal; text-align: left; background: #f6f6f6; }
td a { display: block; max-height: 360px; overflow: hidden; }
td img { width: 100%; height: auto; display: block; }
td.phone { width: 14%; } td.tablet { width: 22%; } td.desktop { width: 28%; } td.wide { width: 36%; }
.badge { position: absolute; top: 6px; right: 6px; background: #d00; color: #fff; font-weight: bold; padding: 1px 6px; border-radius: 8px; font-size: 12px; }
.missing { color: #999; text-align: center; }
</style></head><body>
<h1>UI screenshots</h1>
<p>${shotCount * SIZES.length * SCHEMES.length} images in ${shotCount} shots; ${overflowCount} with sideways overflow (red badge). Thumbnails link to full size and are cropped at 360px tall.</p>
<nav>${nav}</nav>
${body.join('\n')}
</body></html>
`;
}

if (require.main === module) {
  const root = process.argv[2];
  if (!root) { console.error('usage: node screens-report.js <UI_SCREENSHOTS dir>'); process.exit(2); }
  const out = path.join(root, 'index.html');
  fs.writeFileSync(out, build(path.resolve(root)));
  console.log(out);
}

module.exports = { build };
