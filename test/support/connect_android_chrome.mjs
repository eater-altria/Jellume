// Invoked only by tool/connect_android_chrome_check.py. Never pass or log the QR.
import { once } from 'node:events';
import { get } from 'node:http';
import { createRequire } from 'node:module';
import { cameraSteps, cameraUrl, requireLocalHost, syntheticComposition } from './connect_camera_steps.mjs';

const require = createRequire(import.meta.url);
const playwright = process.env.JELLUME_PLAYWRIGHT || '../../tool/connect_web/node_modules/playwright';
const { chromium } = require(playwright);
let checkpoint = 12;
const host = '127.0.0.1';
const [, , port, ...flags] = process.argv;
const shell = flags[0] === '--content-shell';
const preflight = flags.at(-1) === '--preflight';

async function metadata(path) {
  // Do not follow redirects, read another package's tabs, or trust a remote WS address.
  const request = get({ host, port, path, agent: false });
  request.setTimeout(4000, () => request.destroy(Error()));
  const [response] = await once(request, 'response');
  if (response.statusCode !== 200) throw Error();
  let data = '';
  for await (const chunk of response) {
    data += chunk;
    if (data.length > 65536) throw Error();
  }
  return JSON.parse(data);
}

async function blankShellTab() {
  const tabs = await metadata('/json/list');
  if (!Array.isArray(tabs) || tabs.length !== 1 ||
      tabs[0].type !== 'page' || tabs[0].url !== 'about:blank') throw Error();
}

async function endpoint() {
  const info = await metadata('/json/version');
  if (shell) {
    if (info['Android-Package'] !== 'org.chromium.content_shell_apk' ||
        info.Browser !== '' || info['Protocol-Version'] !== '1.3' ||
        !/Android.*Chrome\/999\.0\.0\.0 Mobile Safari\/537\.36/.test(info['User-Agent'])) throw Error();
    checkpoint = 18;
    await blankShellTab();
    checkpoint = 19;
  } else if (info['Android-Package'] !== 'com.android.chrome' ||
             !/^Chrome\//.test(info.Browser) || !/Android/.test(info['User-Agent'])) throw Error();
  const ws = new URL(info.webSocketDebuggerUrl);
  if (ws.protocol !== 'ws:' || ws.hostname !== host ||
      ws.port !== port || ws.username || ws.password || ws.search || ws.hash ||
      !/^\/devtools\/browser(?:\/[\w-]+)?$/.test(ws.pathname)) throw Error();
  return ws.href;
}

let browser, page;

async function run() {
  if (!/^[1-9]\d{3,4}$/.test(port) || Number(port) <= 1024 || Number(port) > 65535 ||
      flags.length !== Number(shell) + Number(preflight)) throw Error();
  const ws = await endpoint();
  checkpoint = 13;
  browser = await chromium.connectOverCDP(ws, { noDefaults: true, timeout: 10000 });
  checkpoint = 14;
  if (shell) {
    const pages = browser.contexts().flatMap(context => context.pages());
    if (pages.length !== 1 || pages[0].url() !== 'about:blank') throw Error();
    page = pages[0];
  } else {
    page = await browser.contexts()[0].newPage();
  }
  checkpoint = 15;
  if (!shell) await page.bringToFront();
  if (!await page.evaluate(() => /Android/.test(navigator.userAgent) &&
      document.visibilityState === 'visible' && navigator.maxTouchPoints > 0)) throw Error();
  if (preflight) {
    checkpoint = 20;
    await page.setContent('<dialog open><input type="text"></dialog>', { timeout: 4000 });
    const field = page.locator('dialog input');
    await field.click({ timeout: 4000 });
    if (shell) {
      checkpoint = 21;
      await field.evaluate(input => {
        input.addEventListener('compositionstart', event => {
          input.dataset.began = 'yes';
        });
        input.addEventListener('input', event => {
          if (event.isComposing) input.dataset.composing = input.value;
        });
        input.addEventListener('compositionend', event => {
          input.dataset.committed = event.data;
        });
      });
      const commit = await syntheticComposition(field);
      await page.waitForTimeout(650);
      if (await field.getAttribute('data-composing') !== 'xingji') throw Error();
      if (await field.getAttribute('data-began') !== 'yes') throw Error();
      if (await field.getAttribute('data-committed') !== null) throw Error();
      checkpoint = 22;
      await commit();
      if (await field.getAttribute('data-committed') !== '星际') throw Error();
    } else {
      await field.fill('星际', { timeout: 4000 });
    }
    if (await field.inputValue() !== '星际') throw Error();
    return;
  }
  checkpoint = 2;
  const url = await cameraUrl();
  requireLocalHost(url);
  await cameraSteps(page, url, true, value => { checkpoint = value; });
}

let closing;
function finish(status) {
  closing ??= (async () => {
    // ContentShell supplies its single test tab. Never close it.
    let clean = true;
    try {
      if (page && shell) {
        await page.goto('about:blank', { timeout: 5000 });
        if (!await page.evaluate(() => location.href === 'about:blank' && !document.body.children.length)) {
          throw Error();
        }
        await blankShellTab();
      } else {
        await page?.close();
      }
    } catch { clean = false; }
    try { await browser?.close(); } catch { clean = false; }
    process.exit(status || (clean ? 0 : 16));
  })();
}
process.on('SIGTERM', () => finish(17));
process.on('SIGINT', () => finish(17));
run().then(() => finish(0), () => finish(checkpoint));
