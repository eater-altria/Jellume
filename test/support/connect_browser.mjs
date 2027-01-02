import assert from 'node:assert/strict';
import {createRequire} from 'node:module';
import {mkdir} from 'node:fs/promises';

const { chromium, webkit } = createRequire(import.meta.url)(process.env.JELLUME_PLAYWRIGHT);
let input = '';
for await (const chunk of process.stdin) input += chunk;
const link = new URL(input.trim());
const engine = process.argv[2];
const browser = engine === 'webkit' ? await webkit.launch() :
  await chromium.launch({channel:'chrome',headless:true});
try {
  const page = await browser.newPage({locale:'zh-CN',viewport:{width:390,height:844},
    hasTouch:true,isMobile:true});
  page.setDefaultTimeout(8000);
  const errors = [], requests = [];
  page.on('pageerror',e=>errors.push(e.name));
  page.on('request', r=>{
    const url = new URL(r.url());
    if (url.origin !== link.origin || url.hash || url.search) errors.push('unexpected request');
    requests.push(url.pathname);
  });
  await page.addInitScript(()=>{
    // Even on localhost, exercise the LAN code path without a secure context.
    Object.defineProperty(crypto, 'subtle', {get:()=>undefined});
  });
  const click = name => page.locator('button[aria-label="'+name+'"]:visible').first().click();
  const shot = async name => {
    if (!process.env.JELLUME_WEB_PREVIEW) return;
    const folder='.tmp/connect/screens/paired';
    await mkdir(folder,{recursive:true});
    await page.screenshot({path:folder+'/'+engine+'-'+name+'.png'});
  };
  await page.goto(link.href);
  await page.locator('nav').waitFor();
  assert.equal(new URL(page.url()).hash, '');
  assert.ok(await page.evaluate(()=>!crypto.subtle));
  assert.equal(await page.evaluate(()=>Object.keys(localStorage).length),0);
  await shot('remote');
  await click('方向键');
  await click('右');
  const field = page.locator('dialog input');
  await field.waitFor();
  await field.evaluate(el=>{
    el.dispatchEvent(new CompositionEvent('compositionstart',{data:'zi'}));
    el.value='zi';
    el.dispatchEvent(new InputEvent('input',{data:'zi',isComposing:true}));
  });
  await page.waitForTimeout(300);
  await field.evaluate((el,text)=>{
    el.value=text;
    el.setSelectionRange(0,text.length);
    el.dispatchEvent(new CompositionEvent('compositionend',{data:text}));
    el.dispatchEvent(new InputEvent('input',{data:text}));
  },'紫罗兰🌸かな한국어');
  await page.waitForTimeout(400);
  await shot('keyboard');
  await click('搜索');
  await page.locator('dialog').waitFor({state:'hidden'});
  await page.locator('nav button').nth(1).click();
  await page.getByText('岛屿',{exact:true}).first().waitFor();
  await click('暂停');
  await page.locator('button[aria-label="播放"]').first().waitFor();
  await shot('playing');
  await click('字幕');
  await page.locator('dialog select').first().selectOption({label:'中文'});
  await page.waitForTimeout(300);
  assert.ok(requests.includes('/connect-crypto.mjs'));
  assert.ok(!requests.includes('/api'));
  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}
