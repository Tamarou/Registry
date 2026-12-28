// ABOUTME: Shows that the deploy check for script files fails when it should.
// ABOUTME: Runs that check against a local server; the live site is never contacted.

const { test, expect } = require('@playwright/test');
const { execFile } = require('child_process');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');

const ROOT = path.join(__dirname, '../..');

// Serves the checkout's public/ behind a front page that loads /js/theme.js.
// `alter` may replace one response's content: null means the site does not have it.
async function serveSite(alter = (url, body) => body) {
  const server = http.createServer((req, res) => {
    const file = path.join(ROOT, 'public', req.url);
    let body = null;
    if (req.url === '/') body = alter(req.url, '<!DOCTYPE html><script src="/js/theme.js"></script>');
    else if (fs.existsSync(file)) body = alter(req.url, fs.readFileSync(file));
    res.statusCode = body ? 200 : 404;
    res.end(body);
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  return server;
}

// Runs the real deploy check against that server. The child must be
// asynchronous, because this process is the one serving it.
async function runDeployCheck(alter) {
  const server = await serveSite(alter);
  const output = fs.mkdtempSync(path.join(os.tmpdir(), 'static-check-'));
  try {
    return await new Promise(resolve => {
      execFile('npx', [
        'playwright', 'test', '--config=playwright.deploy.config.js',
        '-g', 'static site serves every script file as committed',
        '--retries=0', '--reporter=line', `--output=${output}`,
      ], {
        cwd: ROOT,
        env: {
          ...process.env,
          DEPLOY_VALIDATION_URL: `http://127.0.0.1:${server.address().port}`,
          STATIC_WAIT_MS: '2000',
        },
      }, (error, stdout, stderr) => {
        resolve({ code: error ? error.code : 0, output: stdout + stderr });
      });
    });
  } finally {
    server.close();
    fs.rmSync(output, { recursive: true, force: true });
  }
}

test('static check: a complete site passes', async () => {
  const { code, output } = await runDeployCheck();

  expect(code, output).toBe(0);
});

test('static check: a missing file fails and is named', async () => {
  const { code, output } = await runDeployCheck(
    (url, body) => url === '/js/components/workflow-progress.js' ? null : body);

  expect(code, output).not.toBe(0);
  expect(output).toContain('components/workflow-progress.js: answered 404');
});

test('static check: a changed file fails and is named', async () => {
  const { code, output } = await runDeployCheck((url, body) => {
    if (url === '/js/components/nav-sheet.js') body[0] ^= 1;
    return body;
  });

  expect(code, output).not.toBe(0);
  expect(output).toContain('components/nav-sheet.js: differs from the committed file');
});

test('static check: a front page that fails once is retried', async () => {
  let fetches = 0;
  const { code, output } = await runDeployCheck(
    (url, body) => url === '/' && fetches++ === 0 ? null : body);

  expect(fetches, output).toBeGreaterThan(1);
  expect(code, output).toBe(0);
});
