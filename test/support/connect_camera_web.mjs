// stdin and stdout share a private simulator socket. Never print diagnostics here.
import { createRequire } from 'node:module';
import { cameraSteps, cameraUrl, requireLocalHost } from './connect_camera_steps.mjs';
import { cameraTunnel } from './connect_camera_tunnel.mjs';

const require = createRequire(import.meta.url);
const playwright = process.env.JELLUME_PLAYWRIGHT || '../../tool/connect_web/node_modules/playwright';
const { chromium, webkit } = require(playwright);

// Return only a numeric checkpoint to the parent process, never the QR URL
// or the contents of third-party diagnostics.
let checkpoint = 2;
async function run() {
  const flags = process.argv.slice(3);
  const searchOnly = flags.at(-1) === '--search-only';
  if (searchOnly) flags.pop();
  const url = await cameraUrl();
  let tunnel, browser;
  try {
    if (flags.length) {
      if (flags.length !== 4 || flags[0] !== '--avd' || url.hostname !== flags[1] ||
          url.port !== flags[2] || !url.hostname.startsWith('10.0.2.')) throw Error();
      tunnel = await cameraTunnel(url.hostname, Number(url.port), Number(flags[3]));
    } else {
      requireLocalHost(url);
    }
    checkpoint = 3;
    const options = tunnel ? { proxy: tunnel.proxy } : {};
    browser = process.argv[2] === 'webkit'
      ? await webkit.launch(options)
      : await chromium.launch({ ...options, channel: 'chrome', headless: true });
    const page = await browser.newPage({
      locale: 'zh-CN', viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true,
      serviceWorkers: 'block',
    });
    if (tunnel && process.argv[2] === 'webkit') {
      const { ws } = createRequire(require.resolve(playwright))('playwright-core/lib/utilsBundle');
      await tunnel.webkitSocket(page, ws);
    }
    await cameraSteps(page, url, searchOnly, value => { checkpoint = value; });
  } finally {
    await browser?.close();
    tunnel?.close();
  }
}

run().then(() => process.exit(0), () => process.exit(checkpoint));
