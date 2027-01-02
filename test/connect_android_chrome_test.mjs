// Uses only a fixed loopback HTTP fixture. No SDK, Android device, or browser.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { parseCameraUrl, requireLocalHost } from './support/connect_camera_steps.mjs';

const driver = fileURLToPath(new URL('./support/connect_android_chrome.mjs', import.meta.url));

test('camera input accepts only canonical test links and rejects loopback targets', () => {
  const fragment = '#' + 'x'.repeat(43);
  const base = 'http://127.0.0.1:43213/connect';
  const parsed = parseCameraUrl(base + fragment);
  assert.equal(parsed.pathname, '/connect');
  assert.throws(() => requireLocalHost(parsed));
  for (const value of [
    base, base + fragment.slice(1), base + '?query' + fragment, base + '/extra' + fragment,
    base.replace('43213', '5277') + fragment, base.replace('43213', '512') + fragment,
    base.replace('127.0.0.1', '127.1') + fragment, base.replace('http', 'https') + fragment,
    base.replace('//', '//user@') + fragment,
  ]) assert.throws(() => parseCameraUrl(value));
});

async function preflight(t, change, shellTabs) {
  const paths = [];
  const host = '127.0.0.1';
  const server = createServer((request, response) => {
    paths.push(request.url);
    if (request.url === '/json/list') return response.end(JSON.stringify(shellTabs));
    const version = {
      'Android-Package': 'com.android.chrome',
      Browser: 'Chrome/141.0',
      'User-Agent': 'Android',
      webSocketDebuggerUrl: 'ws://' + host + ':' + port + '/devtools/browser',
    };
    change(version, response);
    response.end(JSON.stringify(version));
  });
  server.on('upgrade', (request, socket) => {
    paths.push(request.url);
    socket.destroy();
  });
  server.listen(0, host);
  await once(server, 'listening');
  t.after(() => server.close());
  const port = server.address().port;
  const env = { ...process.env };
  for (const key of ['FORCE_COLOR', 'NODE_DEBUG', 'DEBUG', 'PWDEBUG']) delete env[key];
  const flags = shellTabs ? ['--content-shell'] : [];
  const run = spawn(process.execPath, [driver, String(port), ...flags, '--preflight'], {
    timeout: 15000, stdio: ['ignore', 'pipe', 'pipe'], env,
  });
  let output = '';
  run.stdout.on('data', data => { output += data; });
  run.stderr.on('data', data => { output += data; });
  const [status] = await once(run, 'close');
  assert.equal(output, '');
  return { status, paths };
}

test('Android Chrome only attaches to the verified loopback browser endpoint', async t => {
  for (const change of [
    v => { v['Android-Package'] = 'com.other'; },
    v => { v['User-Agent'] = 'Desktop Chrome'; },
    v => { v.webSocketDebuggerUrl = 'ws://127.0.0.1:1/devtools/browser'; },
    v => { v.webSocketDebuggerUrl += '?other=1'; },
    v => { v.webSocketDebuggerUrl = v.webSocketDebuggerUrl.replace('browser', 'page/1'); },
    (_, res) => res.writeHead(302, { location: '/redirect' }),
  ]) {
    assert.deepEqual(await preflight(t, change), { status: 12, paths: ['/json/version'] });
  }
});

test('Android Chrome reports CDP disconnection without starting the TV fixture', async t => {
  assert.deepEqual(await preflight(t, () => {}), {
    status: 13, paths: ['/json/version', '/devtools/browser'],
  });
});

test('ContentShell requires explicit selection, the expected package and a single blank tab', async t => {
  const blank = { type: 'page', url: 'about:blank' };
  const shell = v => Object.assign(v, {
    'Android-Package': 'org.chromium.content_shell_apk',
    'Protocol-Version': '1.3',
    Browser: '',
    'User-Agent': 'Android Chrome/999.0.0.0 Mobile Safari/537.36',
  });
  const wrongPackage = { status: 12, paths: ['/json/version'] };
  assert.deepEqual(await preflight(t, shell), wrongPackage);
  assert.deepEqual(await preflight(t, () => {}, [blank]), wrongPackage);
  for (const tabs of [[], [blank, blank], [{ type: 'page', url: 'about:srcdoc' }]]) {
    assert.deepEqual(await preflight(t, shell, tabs), {
      status: 18, paths: ['/json/version', '/json/list'],
    });
  }
  assert.deepEqual(await preflight(t, shell, [blank]), {
    status: 13, paths: ['/json/version', '/json/list', '/devtools/browser'],
  });
});
