// The private IPC channel carries the QR and confirmation code. Diagnostics
// must never share this stream or expose URL parameters on failure.
import { networkInterfaces } from 'node:os';
import { createInterface } from 'node:readline';

let lines;
async function read() {
  lines ??= createInterface({ input: process.stdin })[Symbol.asyncIterator]();
  const line = await lines.next();
  if (line.done) throw Error();
  return line.value;
}

export async function cameraUrl() {
  return parseCameraUrl(await read());
}

export function parseCameraUrl(line) {
  const url = new URL(line);
  if (url.href !== line || url.protocol !== 'http:' || Number(url.port) <= 1024 ||
      url.port === '5277' || url.pathname !== '/connect' ||
      url.username || url.password || url.search || !/^#[\w-]{43}$/.test(url.hash)) throw Error();
  return url;
}

export function requireLocalHost(url) {
  if (!Object.values(networkInterfaces()).flat().some(
    n => !n.internal && n.family === 'IPv4' && n.address === url.hostname,
  )) throw Error();
}

export async function syntheticComposition(field) {
  await field.evaluate(input => {
    input.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
    input.value = 'xingji';
    input.setSelectionRange(6, 6);
    input.dispatchEvent(new InputEvent('input', {
      bubbles: true, isComposing: true, data: 'xingji', inputType: 'insertCompositionText',
    }));
    input.dispatchEvent(new KeyboardEvent('keydown', {
      bubbles: true, isComposing: true, key: 'Enter',
    }));
  });
  return () => field.evaluate(input => {
    input.value = '星际';
    input.setSelectionRange(2, 2);
    input.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true, data: '星际' }));
    input.dispatchEvent(new InputEvent('input', {
      bubbles: true, data: '星际', inputType: 'insertText',
    }));
  });
}

export async function cameraSteps(page, url, searchOnly, stage) {
  page.setDefaultTimeout(18000);
  let failed = false;
  page.on('pageerror', () => { failed = true; });
  await page.route('**/*', route => {
    const request = new URL(route.request().url());
    if (request.origin === url.origin && !request.search) return route.continue();
    failed = true;
    return route.abort();
  });
  stage(4);
  await page.goto(url.href);
  stage(5);
  const code = await page.locator('code:visible').innerText();
  if (!/^\d{6}$/.test(code) || new URL(page.url()).hash ||
      await page.evaluate(origin => window.isSecureContext || location.origin !== origin, url.origin)) throw Error();
  process.stdout.write(code + '\n');
  stage(6);
  if (await read() !== 'approved') throw Error();
  stage(7);
  if (!searchOnly) {
    await page.locator('button.device:visible').click();
    await page.getByRole('button', { name: /^(搜索|Search)$/ }).click();
  }
  const field = page.locator('dialog input[type=text]');
  await field.waitFor({ state: 'visible' });
  stage(8);
  if (searchOnly) {
    // Wait for the TV to request input. No keyboard button may be required.
    await field.click();
    const commit = await syntheticComposition(field);
    process.stdout.write('composing\n');
    if (await read() !== 'commit' || await field.inputValue() !== 'xingji') throw Error();
    await commit();
  } else {
    await field.fill('星际');
  }
  stage(9);
  if (await read() !== 'submit') throw Error();
  await field.press('Enter');
  stage(10);
  if (await read() !== 'passed' || failed) throw Error();
  if (searchOnly) {
    stage(11);
    await field.waitFor({ state: 'hidden' });
    await page.locator('article h2').filter({ hasText: /已断开连接|Disconnected|已中斷連線|切断されました/ }).waitFor();
    if (failed) throw Error();
    process.stdout.write('released\n');
  }
}
