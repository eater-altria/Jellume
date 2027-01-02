import { createRequire } from 'node:module';
import { readFile, mkdir } from 'node:fs/promises';
import assert from 'node:assert/strict';
const { chromium, webkit } = createRequire(import.meta.url)(
  process.env.PLAYWRIGHT_PATH || 'playwright',
);
const output = '.tmp/connect/screens/web';
await mkdir(output, { recursive: true });
const portraitTablets = [
  [834, 1210],
  [960, 1280],
];
const isPortraitTablet = (width, height) =>
  portraitTablets.some(([w, h]) => w === width && h === height);
const protocol = await readFile('lib/core/connect/protocol.dart', 'utf8');
const actions = [...protocol.matchAll(/'([a-z]+\.\w+)': ConnectPermission/g)].map((x) => x[1]);
const data = {
  navigation: {
    actions: [
      'up',
      'down',
      'left',
      'right',
      'select',
      'longSelect',
      'back',
      'home',
      'menu',
      'search',
    ],
    revision: 1,
  },
  playback: {
    playbackId: 'p',
    title: '远海之光',
    series: '冬季航程',
    season: 1,
    episode: 2,
    subtitle: '冬季航程 · S01E02',
    year: 2026,
    resolution: '4K',
    playing: true,
    positionMs: 2800000,
    durationMs: 8400000,
    rate: 1,
    seekable: true,
    actions: actions.filter((a) => a.startsWith('playback.')),
    hasPrevious: true,
    hasNext: true,
    audioTracks: [{ id: 'a', language: '中文', label: '原声', codec: 'AAC', channels: '5.1' }],
    audioId: 'a',
    subtitleTracks: [
      { id: 'off', label: '关闭' },
      { id: 's', label: '中文' },
    ],
    subtitleId: 'off',
    volume: 60,
    volumeKind: 'system',
    danmaku: true,
    settings: [{ id: 'danmaku.opacity', label: '透明度', value: 80, min: 10, max: 100, step: 5 }],
  },
  queue: {
    revision: 4,
    currentId: 'a',
    mode: 'sequential',
    modes: ['sequential', 'repeatAll'],
    items: ['远海之光', '风起时', '北极星', '静水', '回航'].map((title, i) => ({
      id: String.fromCharCode(97 + i),
      title,
      subtitle: '第 ' + (i + 1) + ' 集',
    })),
  },
  technical: { playbackId: 'p', decoder: { 视频编码: 'HEVC' } },
};
const fixture = `
export class ConnectChannel{
 constructor({onChange}){this.update=onChange;this.status='disconnected';this.state={};this.permissions=['navigation','textInput','playbackInfo','playbackControl','queueManagement'];this.sent=[];window.host=this}
 pair(ticket){if(ticket!=='test')throw Error();this.device={name:'客厅 Apple TV'};this.status='connected';this.state=${JSON.stringify(data)};this.update()}
 async send(a,p){
   this.sent.push([a,p]);
   if (a==='input.edit'||a==='input.submit'){
     if(this.delayInput){
       this.delayInput=false;
       await new Promise(resolve=>this.releaseInput=resolve);
     }
     if(p.text.includes('://'))throw Object.assign(Error(),{code:'invalid'});
   }
   if (a==='input.edit')return {revision:p.revision+1};
   if (a==='queue.page'){
     const result={revision:p.revision,items:this.list.slice(p.offset,p.offset+80),total:this.list.length,offset:p.offset};
     if(this.delayPage)await new Promise(resolve=>this.releasePage=resolve);
     return result;
   }
   if(a==='queue.thumbnail'){
     const {data,mime}=this.state.artwork||this.art;
     if(p.id==='c')return {};
     if(this.list){
       this.times.push(performance.now());
       this.concurrent++;
       this.max=Math.max(this.concurrent,this.max);
       await new Promise(resolve=>setTimeout(resolve,160));
       this.concurrent--;
     }
     return {data,mime};
   }
   return {}
 }
 disconnect(){this.status='disconnected';this.update()}
}`;
for (const [name, engine] of [
  ['chrome', chromium],
  ['webkit', webkit],
]) {
  const browser = await engine.launch(name === 'chrome' ? { channel: 'chrome' } : {});
  try {
    const page = await browser.newPage({
      viewport: { width: 390, height: 844 },
      hasTouch: true,
      isMobile: true,
    });
    page.setDefaultTimeout(4000);
    let useFixture = true;
    const errors = [];
    page.on('pageerror', (e) => {
      errors.push(e);
      console.error(e);
    });
    const serve = async (route) => {
      const path = new URL(route.request().url()).pathname;
      if (path === '/strings.json')
        return route.fulfill({
          json: { lang: 'zh-Hans', text: {}, errors: { invalid: '连接请求无效，请重新扫码' } },
        });
      if (useFixture && path === '/connect-channel.mjs')
        return route.fulfill({ contentType: 'text/javascript', body: fixture });
      assert.ok(
        [
          '/connect',
          '/connect.css',
          '/connected.webp',
          '/connect.mjs',
          '/connect-channel.mjs',
          '/cipher.mjs',
          '/connect-crypto.mjs',
          '/favicon.ico',
        ].includes(path),
      );
      if (path === '/favicon.ico') return route.abort();
      return route.fulfill({
        path: 'assets/remote' + (path === '/connect' ? '/connect.html' : path),
        contentType: path.endsWith('mjs')
          ? 'text/javascript'
          : path.endsWith('css')
            ? 'text/css'
            : path.endsWith('.webp') ? 'image/webp' : 'text/html',
      });
    };
    await page.route('**/*', serve);
    const click = (label) =>
      page
        .locator('button[aria-label="' + label + '"]:visible')
        .first()
        .click();
    const tab = (key) => page.locator('nav button').nth(key).click();
    const shot = async (id) => {
      await page.waitForTimeout(250);
      const view = page.viewportSize();
      const tablet = isPortraitTablet(view.width, view.height);
      assert.equal(
        await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
        true,
        id,
      );
      if (tablet) {
        const geometry = await page.evaluate(() => {
          const bounds = (selector) => {
            const { top, bottom, width, height, left } =
              document.querySelector(selector).getBoundingClientRect();
            return { top, bottom, width, height, offset: left + width / 2 - innerWidth / 2 };
          };
          return {
            hero: bounds('section > :first-child'),
            controls: bounds('section > :last-child'),
            nav: bounds('nav'),
            scroll: scrollY,
          };
        });
        const context = name + ' ' + id + ' ' + JSON.stringify(geometry);
        const { hero, controls, nav, scroll } = geometry;
        const queue = id.startsWith('queue');
        const playing = id.startsWith('playing');
        assert.equal(scroll, 0, context);
        for (const box of [hero, controls, nav]) assert.ok(Math.abs(box.offset) < 1, context);
        assert.ok(controls.top >= hero.bottom + 10, context);
        assert.ok(controls.bottom <= nav.top - 8 && nav.bottom <= view.height, context);
        assert.ok(controls.bottom >= view.height * (queue ? 0.65 : 0.8), context);
        assert.ok(Math.abs(nav.width - 480) < 1, context);
        assert.ok(Math.abs(controls.width - (queue ? 660 : 560)) < 1, context);
        assert.ok(Math.abs(hero.width - (queue ? 668 : playing ? 660 : 608)) < 1, context);
        assert.ok(Math.abs(hero.height - (queue ? 385 : playing ? 576 : 608)) < 1, context);
      }
      if (id.startsWith('touch') || id.startsWith('directions') || id === 'dark') {
        const layout = await page.evaluate(() => {
          const nav = document.querySelector('nav').getBoundingClientRect();
          const art = document.querySelector('.preview .cover').getBoundingClientRect();
          const device = document.querySelector('button.device');
          const button = device.getBoundingClientRect();
          const hit = [button.top - 3, button.bottom + 3].every(
            (y) =>
              document.elementFromPoint(button.left + button.width / 2, y)?.closest('button') ===
              device,
          );
          return {
            hit,
            scroll: scrollY,
            bottom: nav.bottom,
            limit: innerHeight,
            width: art.width,
            height: art.height,
            gap: nav.top - art.bottom,
          };
        });
        const context = name + ' ' + id + ' ' + JSON.stringify(layout);
        assert.equal(layout.scroll, 0, context);
        assert.equal(layout.hit, true, context);
        assert.ok(layout.bottom <= layout.limit, context);
        assert.ok(layout.limit - layout.bottom >= 6, context);
        assert.ok(layout.width > layout.height && layout.height > 0, context);
        assert.ok(layout.gap >= 8, context);
      }
      if (id.startsWith('queue')) {
        const result = await page.evaluate(() => {
          const rect = (selector) => document.querySelector(selector).getBoundingClientRect();
          const hero = rect('.queue-hero'),
            control = rect('.hero-toggle'),
            thumb = rect('.thumb'),
            nav = rect('nav');
          return {
            shortcutGap: nav.top - rect('.browse-tv').bottom,
            ratio: hero.width / hero.height,
            width: hero.width / innerWidth,
            thumb: thumb.width / thumb.height,
            button: control.width,
            visible: nav.bottom <= innerHeight && hero.bottom <= nav.top,
          };
        });
        const context = name + ' ' + id + ' ' + JSON.stringify(result);
        if (id !== 'queue-fallback') assert.ok(result.shortcutGap >= 0, context);
        assert.ok(Math.abs(result.ratio - (tablet ? 668 / 385 : 1.56)) < 0.02, context);
        assert.ok(result.visible && result.button >= 44, context);
        if (id === 'queue-edit-568') {
          // The narrow split column trades artwork for readable text and both edit handles.
          assert.equal(await page.locator('.item:has(.remove) .thumb:visible').count(), 0);
          assert.ok(await page.locator('.item .remove').first().isVisible());
        } else {
          assert.ok(result.thumb > 1.65, context);
        }
        if (page.viewportSize().width < 500)
          assert.ok(Math.abs(result.width - 0.92) < 0.015, context);
      }
      if (id.startsWith('playing')) {
        assert.ok(
          await page.evaluate(
            () => document.querySelector('nav').getBoundingClientRect().bottom <= innerHeight,
          ),
          id,
        );
        const gap = await page.evaluate(
          () =>
            document.querySelector('nav').getBoundingClientRect().top -
            document.querySelector('.tools').getBoundingClientRect().bottom,
        );
        assert.ok(gap >= 11, id + ' tool spacing ' + gap);
      }
      await page.screenshot({ path: output + '/' + name + '-' + id + '.png' });
    };
    const last = () =>
      page.evaluate(() => host.sent.filter(([a]) => a !== 'queue.thumbnail').at(-1));
    await page.goto('http://127.0.0.1/connect#test');
    await page.waitForSelector('.seek');
    assert.equal(new URL(page.url()).hash, '');
    await page.evaluate(() => {
      // Generate a synthetic fixture entirely in the browser, without network or private media.
      const canvas = document.createElement('canvas');
      canvas.width = 720;
      canvas.height = 480;
      const c = canvas.getContext('2d');
      const sky = c.createLinearGradient(0, 0, 0, 370);
      sky.addColorStop(0, '#375277');
      sky.addColorStop(0.68, '#f5b699');
      sky.addColorStop(1, '#f6dea5');
      c.fillStyle = sky;
      c.fillRect(0, 0, 720, 480);
      c.fillStyle = '#fff0b7';
      c.beginPath();
      c.arc(445, 213, 48, 0, Math.PI * 2);
      c.fill();
      for (let i = 0; i < 4; i++) {
        c.fillStyle = ['#957b81', '#74667e', '#404d65', '#20354e'][i];
        c.beginPath();
        c.moveTo(0, 480);
        for (let x = 0; x <= 720; x += 3)
          c.lineTo(
            x,
            205 +
              42 * i +
              Math.sin(x / 94 + i) * 40 +
              Math.cos(x / 42 + i) * 13 +
              Math.sin(x / 7) * 2,
          );
        c.lineTo(720, 480);
        c.fill();
      }
      host.state.artwork = {
        playbackId: 'p',
        mime: 'image/jpeg',
        data: canvas.toDataURL('image/jpeg').split(',')[1],
      };
      host.update();
    });
    await page.waitForSelector('.cover img');
    await shot('playing');
    assert.equal((await page.locator('.caption small').innerText()).split('冬季航程').length, 2);
    await click('倍速');
    assert.deepEqual(await page.locator('dialog option').allTextContents(), [
      '0.5×',
      '0.75×',
      '1×',
      '1.25×',
      '1.5×',
      '1.75×',
      '2×',
      '3×',
    ]);
    await click('关闭');
    await page.evaluate(() => {
      host.state.playback.rates = [1, 1.5, 3];
      host.update();
    });
    await click('倍速');
    assert.deepEqual(await page.locator('dialog option').allTextContents(), ['1×', '1.5×', '3×']);
    await page.locator('dialog select').selectOption({ index: 2 });
    assert.deepEqual(await last(), ['playback.rate', { playbackId: 'p', rate: 3 }]);
    for (const tool of ['字幕', '音轨', '弹幕', '倍速']) {
      await click(tool);
      await shot(tool);
      await click('关闭');
    }
    await click('字幕');
    assert.deepEqual(await page.locator('dialog option').allTextContents(), ['关闭字幕', '中文']);
    await page.locator('dialog select').selectOption({ index: 1 });
    assert.deepEqual(await last(), ['playback.subtitle', { playbackId: 'p', id: 's' }]);
    await page.evaluate(() => {
      host.state.playback.subtitleTracks.shift();
      host.state.playback.subtitleId = 's';
      host.update();
    });
    await click('字幕');
    assert.deepEqual(await page.locator('dialog option').allTextContents(), ['中文']);
    await click('关闭');
    await click('弹幕');
    await click('关闭弹幕');
    assert.deepEqual(await last(), ['playback.danmaku', { playbackId: 'p', enabled: false }]);
    await click('更多操作');
    await page.locator('dialog').getByText('电视系统媒体音量', { exact: false }).waitFor();
    const cancelledRange = async (locator, value) => {
      const count = await page.evaluate(() => host.sent.length);
      await locator.evaluate((slider, next) => {
        slider.dispatchEvent(new PointerEvent('pointerdown', {
          pointerId: 20, bubbles: true, isPrimary: true, button: 0,
        }));
        slider.value = next;
        slider.dispatchEvent(new Event('input', { bubbles: true }));
        // Model engines that send a change during tracking and one after
        // the native recognizer cancelled the pointer.
        slider.dispatchEvent(new Event('change', { bubbles: true }));
        slider.dispatchEvent(new PointerEvent('pointercancel', { pointerId: 20, bubbles: true }));
        slider.dispatchEvent(new Event('change', { bubbles: true }));
      }, value);
      assert.equal(await page.evaluate(() => host.sent.length), count);
      assert.notEqual(await locator.inputValue(), value);
    };
    await cancelledRange(page.locator('dialog input[type=range]').first(), '91');
    await click('播放技术信息');
    assert.deepEqual(await last(), ['info.subscribe', { enabled: true }]);
    await click('关闭');
    assert.deepEqual(await last(), ['info.subscribe', { enabled: false }]);
    await page.evaluate(() => {
      const s = document.querySelector('.seek');
      s.value = 52000;
      s.dispatchEvent(new Event('input'));
      host.state.playback.positionMs = 55000;
      host.update();
    });
    assert.equal(await page.locator('.seek').inputValue(), '52000');
    await page.locator('.seek').dispatchEvent('change');
    assert.deepEqual(await last(), ['playback.seek', { playbackId: 'p', positionMs: 52000 }]);
    await cancelledRange(page.locator('.seek'), '840000');
    await page.locator('.seek').focus();
    const beforeRelease = await page.evaluate(() => host.sent.length);
    await page.locator('.seek').evaluate(s => {
      const p = { pointerId: 81, isPrimary: true, bubbles: true, button: 0 };
      s.dispatchEvent(new PointerEvent('pointerdown', p));
      s.value = '72500';
      s.dispatchEvent(new Event('input'));
      s.dispatchEvent(new Event('change'));
      s.dispatchEvent(new PointerEvent('pointerup', p));
      s.dispatchEvent(new Event('change'));
    });
    assert.deepEqual(await page.evaluate(n => host.sent.slice(n), beforeRelease), [
      ['playback.seek', { playbackId: 'p', positionMs: 72500 }],
    ]);
    await page.locator('.seek').press('ArrowRight');
    assert.equal((await last())[0], 'playback.seek');
    assert.notEqual((await last())[1].positionMs, 840000);
    await tab(2);
    await page.waitForFunction(() =>
      host.sent.some(([a, p]) => a === 'queue.thumbnail' && p.id === 'e'),
    );
    assert.equal(await page.locator('.thumb img').count(), 3);
    assert.equal(await page.locator('[data-id=c] .thumb svg').count(), 1);
    await shot('queue-fallback');
    await click('暂停');
    assert.deepEqual(await last(), ['playback.setPlaying', { playbackId: 'p', playing: false }]);
    await page.evaluate(() => {
      host.state.playback.playing = false;
      host.update();
    });
    await click('播放');
    assert.deepEqual(await last(), ['playback.setPlaying', { playbackId: 'p', playing: true }]);
    await page.locator('.item button[aria-label="更多操作"]').nth(1).click();
    await click('下一部播放');
    assert.deepEqual(await last(), ['queue.move', { revision: 4, id: 'c', beforeId: 'b' }]);
    await page.evaluate(() => {
      host.state.playback.playing = true;
      host.state.playback.positionMs = 2800000;
      host.state.queue = {
        ...host.state.queue,
        revision: 7,
        items: [
          host.state.queue.items[0],
          { id: 'b', title: '风起时外传 永远的北方与远航的人们' },
          { id: 'd', title: '静水' },
        ],
      };
      host.update();
    });
    await page.waitForFunction(() => document.querySelectorAll('.thumb img').length === 2);
    assert.equal(await page.locator('.count').textContent(), '2');
    await shot('queue');
    await click('编辑');
    await shot('queue-edit');
    await page.locator('.remove').first().click();
    await page.locator('dialog').getByRole('button', { name: '移除' }).click();
    assert.deepEqual(await last(), ['queue.remove', { revision: 7, id: 'b' }]);
    await click('完成');
    await page.locator('.hero-link').click();
    await page.waitForSelector('.seek');
    await tab(2);
    await click('在电视上浏览');
    assert.equal((await last())[1].key, 'home');
    await shot('touch');
    await page.locator('.pad button').tap();
    assert.equal((await last())[1].key, 'select');
    await page.mouse.move(170, 200);
    await page.mouse.down();
    await page.mouse.move(245, 200);
    await page.mouse.up();
    assert.equal((await last())[1].key, 'right');
    const touchCommands = await page.evaluate(() => host.sent.length);
    await page.mouse.move(170, 200);
    await page.mouse.down();
    await page.waitForTimeout(620);
    await page.mouse.move(245, 200);
    await page.mouse.up();
    assert.deepEqual(
      await page.evaluate(n => host.sent.slice(n).map(([, p]) => p.key), touchCommands),
      ['right'],
    );
    await click('方向键');
    await shot('directions');
    const sectors = await page.locator('.directions').evaluate((pad) => {
      const r = pad.getBoundingClientRect();
      return [
        [0.2, 0.22],
        [0.78, 0.2],
        [0.8, 0.78],
        [0.22, 0.8],
        [0.5, 0.5],
      ].map(([x, y]) => document.elementFromPoint(r.x + x * r.width, r.y + y * r.height).className);
    });
    assert.deepEqual(sectors, ['left', 'up', 'right', 'down', 'center']);
    assert.equal(await page.locator('.directions button').count(), 5);
    await page.locator('.up').hover();
    await page.mouse.down();
    await page.waitForTimeout(620);
    await page.mouse.up();
    assert.ok(await page.evaluate(() => host.sent.filter(([, p]) => p.key === 'up').length >= 2));
    await page.waitForTimeout(130);
    await page.mouse.down();
    await page.locator('.up').evaluate(b => b.dispatchEvent(new PointerEvent('pointerdown', {
      pointerId: 42, pointerType: 'touch', isPrimary: false, bubbles: true,
    })));
    const interrupted = await page.evaluate(() => host.sent.length);
    await page.waitForTimeout(475);
    await page.mouse.up();
    assert.equal(await page.evaluate(() => host.sent.length), interrupted);
    await page.evaluate(() => {
      host.state.input = {
        inputSessionId: 'i',
        revision: 3,
        currentText: '',
        selection: { base: 0, extent: 0 },
        fieldType: 'search',
        label: '搜索影片',
        maxLength: 64,
        isSensitive: false,
        submitAction: 'search',
      };
      host.update();
    });
    await shot('input');
    const field = page.locator('dialog input');
    await page.locator('dialog input').blur();
    await click('开始输入');
    assert.ok(await field.evaluate((e) => e === document.activeElement));
    // Replicate the short, panned visual viewport reported by MobileSafari
    // with its Chinese keyboard open. Keep all actions above the accessory bar.
    const initialSize = page.viewportSize();
    await page.setViewportSize({ width: 382, height: 580 });
    await page.evaluate(() => {
      Object.defineProperties(visualViewport, {
        height: { configurable: true, value: 271 },
        offsetTop: { configurable: true, value: 294 },
      });
      visualViewport.dispatchEvent(new Event('resize'));
    });
    const compactRect = await page.evaluate(() => {
      const rows = [...document.querySelectorAll('dialog form button')].filter(b => b.offsetWidth);
      return rows.map(b => {
        const {left, top, bottom, width, height} = b.getBoundingClientRect();
        return [top, bottom, document.elementFromPoint(left + width / 2, top + height / 2) === b];
      });
    });
    assert.equal(compactRect.length, 3);
    assert.ok(compactRect.every(([top, bottom, hit]) => hit && top >= 294 && bottom <= 545 &&
      Math.abs(top - compactRect[0][0]) < 1), JSON.stringify(compactRect));
    await shot('compact-input');
    await page.evaluate(() => {
      delete visualViewport.height;
      delete visualViewport.offsetTop;
      visualViewport.dispatchEvent(new Event('resize'));
    });
    await page.setViewportSize(initialSize);
    await page.locator('dialog:not(.compact-input)').waitFor();
    await field.evaluate((e) => {
      e.focus();
      e.dispatchEvent(new CompositionEvent('compositionstart'));
      e.value = 'ni';
      e.dispatchEvent(new InputEvent('input', { isComposing: true }));
      e.form.requestSubmit();
      e.dispatchEvent(new InputEvent('beforeinput', {
        inputType:'insertLineBreak', isComposing:true, cancelable:true,
      }));
    });
    await page.waitForTimeout(200);
    assert.notEqual((await last())[0], 'input.edit');
    assert.notEqual((await last())[0], 'input.submit');
    await field.evaluate((e) => {
      e.value = '你🌊';
      e.dispatchEvent(new CompositionEvent('compositionend'));
    });
    await page.waitForTimeout(250);
    assert.deepEqual(await last(), [
      'input.edit',
      { inputSessionId: 'i', revision: 3, text: '你🌊', selection: { base: 3, extent: 3 } },
    ]);
    await click('搜索');
    assert.equal((await last())[1].revision, 4);
    const freshField = async (id, maxLength = 512) => {
      await page.evaluate(({ id, maxLength }) => {
        host.state.input = {
          inputSessionId: id, revision: 4, currentText: '已确认', owner: 'mine',
          selection: { base: 3, extent: 3 }, fieldType: 'search', label: '搜索影片',
          maxLength, isSensitive: false, submitAction: 'search',
        };
        host.update();
      }, { id, maxLength });
      await field.waitFor();
    };
    for (const method of ['form', 'insertLineBreak', 'insertParagraph']) {
      await freshField(method);
      const sent = await page.evaluate(() => host.sent.length);
      await field.evaluate((e, method) => {
        if (method === 'form') e.form.requestSubmit();
        else e.dispatchEvent(new InputEvent('beforeinput', { inputType: method, cancelable:true }));
        // A browser may also deliver a subsequent keyboard event.
        e.dispatchEvent(new KeyboardEvent('keydown', {key:'Enter',cancelable:true}));
      }, method);
      await field.waitFor({ state: 'hidden' });
      assert.deepEqual(await page.evaluate(n => host.sent.slice(n), sent), [
        ['input.submit', {
          inputSessionId: method, revision: 4, text: '已确认', selection: {base:3,extent:3},
        }],
      ]);
    }
    await freshField('reject');
    await field.fill('https://example.invalid/');
    await page.locator('#input-feedback').getByText('请移除网址、文件路径或敏感信息后重试。').waitFor();
    assert.equal(await field.inputValue(), 'https://example.invalid/');
    assert.ok(await field.isEditable());
    assert.ok(await page.locator('dialog button.solid').isDisabled());
    await field.fill('修正');
    await page.waitForFunction(() => host.sent.at(-1)[1].text === '修正');
    await click('取消');
    assert.deepEqual(await last(), ['input.cancel', { inputSessionId: 'reject', revision: 5 }]);
    await freshField('unicode', 5);
    const beforeLength = await page.evaluate(() => host.sent.length);
    await field.fill('👩‍🚀星');
    await field.press('Enter');
    await page.waitForTimeout(200);
    assert.equal(await field.inputValue(), '👩‍🚀星');
    assert.equal(await page.evaluate(() => host.sent.length), beforeLength);
    assert.equal(await field.getAttribute('aria-invalid'), 'true');
    await field.fill('👩‍🚀');
    await page.waitForFunction(() => host.sent.at(-1)[1].text === '👩‍🚀');
    assert.deepEqual((await last())[1].selection, { base: 5, extent: 5 });
    await click('取消');
    await freshField('pending');
    await page.evaluate(() => { host.delayInput = true; });
    await field.fill('https://example.invalid/');
    await page.waitForFunction(() => !!host.releaseInput);
    await click('取消');
    await page.evaluate(() => host.releaseInput());
    await page.waitForFunction(() => host.sent.at(-1)[0] === 'input.cancel');
    assert.deepEqual(await last(), ['input.cancel', { inputSessionId: 'pending', revision: 4 }]);
    await freshField('hidden');
    await page.evaluate(() => window.dispatchEvent(new Event('pagehide')));
    assert.deepEqual(await last(), ['input.cancel', { inputSessionId: 'hidden', revision: 4 }]);
    await page.evaluate(() => {
      delete host.state.input;
      host.update();
    });
    await click('触控板');
    for (const [width, height] of [
      [568, 320],
      [600, 800],
      [320, 568],
      [360, 640],
      [375, 667],
      [393, 720],
      [390, 775],
      [390, 776],
      [390, 780],
      [412, 780],
      [412, 800],
      [430, 932],
      [844, 390],
      ...portraitTablets,
      [1024, 768],
      [1440, 900],
    ]) {
      await page.setViewportSize({ width, height });
      const tablet = isPortraitTablet(width, height);
      const size = width === 390 || width === 412 || tablet ? width + 'x' + height : width;
      await shot('touch-' + size);
      await click('方向键');
      await shot('directions-' + size);
      await click('触控板');
      await tab(1);
      await shot('playing-' + size);
      await tab(2);
      await shot('queue-' + size);
      if (width === 568 || tablet) {
        await page.locator('.queue-edit').click();
        const label = page.locator('.item:has(.remove) .entry-text').first();
        await label.waitFor();
        assert.ok((await label.boundingBox()).width > 100);
        await shot('queue-edit-' + size);
        await page.locator('.queue-edit').click();
      }
      await tab(0);
    }
    // A shorter tablet needs room for enlarged labels and the browser's viewport.
    await page.setViewportSize({ width: 768, height: 1024 });
    await page.evaluate(() => (document.documentElement.style.fontSize = '165%'));
    for (const [index, label] of ['touch', 'playing', 'queue'].entries()) {
      await tab(index);
      const fits = await page.evaluate(() => {
        const nav = document.querySelector('nav').getBoundingClientRect();
        const controls = document.querySelector('section > :last-child').getBoundingClientRect();
        return (
          document.documentElement.scrollWidth <= innerWidth &&
          scrollY === 0 &&
          controls.bottom + 8 <= nav.top &&
          nav.bottom <= innerHeight
        );
      });
      assert.ok(fits, name + ' ' + label + ' with enlarged tablet text');
    }
    await page.evaluate(() => document.documentElement.style.removeProperty('font-size'));
    await tab(0);
    await page.setViewportSize({ width: 390, height: 844 });
    await page.emulateMedia({ colorScheme: 'dark', reducedMotion: 'reduce' });
    await shot('dark');
    await tab(2);
    await shot('queue-dark');
    await tab(0);
    await page.evaluate(() => {
      host.state.input = { inputSessionId: 'blocked', isSensitive: true };
      host.update();
    });
    assert.equal(await page.locator('dialog[open]').count(), 0);
    await page.evaluate(() => {
      host.state.input = {
        inputSessionId: 'old',
        revision: 7,
        currentText: '',
        selection: { base: 0, extent: 0 },
        fieldType: 'text',
        label: '旧会话',
        maxLength: 64,
        isSensitive: false,
        submitAction: 'done',
      };
      host.update();
    });
    await field.evaluate((e) => {
      e.focus();
      e.value = 'old';
      e.dispatchEvent(new InputEvent('input'));
      delete host.state.input;
      host.update();
    });
    await page.waitForTimeout(230);
    assert.equal(
      await page.evaluate(() => host.sent.some(([, p]) => p.inputSessionId === 'old')),
      false,
    );
    await page.evaluate(() => {
      host.art = host.state.artwork;
      delete host.state.artwork;
      delete host.state.playback;
      host.times = [];
      host.max = host.concurrent = 0;
      host.list = Array.from({ length: 166 }, (_, i) => ({
        id: 'row' + i,
        title: '影片 ' + (i + 1),
        subtitle: '测试队列',
      }));
      host.state.queue = {
        revision: 5,
        offset: 0,
        total: 166,
        items: host.list.slice(0, 80),
        modes: ['sequential'],
        mode: 'sequential',
      };
      host.update();
    });
    await tab(2);
    await page.waitForFunction(() => host.times.length >= 2);
    await page.waitForSelector('.thumb img');
    assert.equal(await page.locator('.item').count(), 80);
    await shot('long-queue');
    await page.evaluate(() => {
      Object.defineProperty(document, 'hidden', { value: true, configurable: true });
      document.dispatchEvent(new Event('visibilitychange'));
    });
    const count = await page.evaluate(() => host.times.length);
    await page.waitForTimeout(500);
    assert.equal(await page.evaluate(() => host.times.length), count);
    assert.ok(await page.evaluate(() => host.times[1] - host.times[0] >= 330 && host.max === 1));
    await page.evaluate(() => {
      delete document.hidden;
      document.dispatchEvent(new Event('visibilitychange'));
    });
    await page.locator('.item button').first().click();
    assert.deepEqual(await last(), ['queue.play', { id: 'row0', revision: 5 }]);
    await page.locator('.item button[aria-label="更多操作"]').nth(1).click();
    await click('上移');
    assert.deepEqual(await last(), ['queue.move', { id: 'row1', beforeId: 'row0', revision: 5 }]);
    const handle = await page.locator('.grip').nth(2).boundingBox();
    await page.mouse.move(handle.x + 20, handle.y + 20);
    await page.mouse.down();
    await page.mouse.move(handle.x + 20, handle.y - 95, { steps: 4 });
    await page.mouse.up();
    assert.deepEqual(await last(), ['queue.move', { id: 'row2', beforeId: 'row1', revision: 5 }]);
    assert.ok(
      await page.evaluate(
        () => !host.sent.some(([a, p]) => a === 'queue.thumbnail' && p.id === 'row79'),
      ),
    );
    await click('下一页');
    await page.waitForSelector('[data-id=row80]');
    await page.locator('.item button[aria-label="更多操作"]').first().click();
    await click('上移');
    assert.deepEqual(await last(), ['queue.move', { id: 'row80', beforeId: 'row79', revision: 5 }]);
    await click('下一页');
    await page.waitForSelector('[data-id=row160]');
    assert.equal(await page.locator('.item').count(), 6);
    await click('上一页');
    await page.waitForSelector('[data-id=row80]');
    await page.evaluate(() => (host.delayPage = true));
    await click('上一页');
    await page.waitForFunction(() => !!host.releasePage);
    await page.evaluate(() => {
      host.state.queue = {
        revision: 6,
        offset: 0,
        total: 1,
        items: [{ id: 'new', title: '新队列', subtitle: '' }],
      };
      host.update();
      host.releasePage();
    });
    await page.waitForSelector('[data-id=new]');
    assert.equal(await page.locator('.item').count(), 1);
    await page.evaluate(() => {
      host.permissions = ['queueManagement'];
      host.update();
    });
    await tab(2);
    await page.locator('.item button').first().click();
    assert.notEqual((await last())[0], 'queue.play');
    await click('关闭');
    await page.evaluate(() => {
      host.state.queue.items = [];
      delete host.state.playback;
      delete host.state.artwork;
      host.update();
    });
    await tab(1);
    await page.locator('.idle-tv img').evaluate((image) => image.decode());
    assert.equal(await page.locator('.idle-tv h2').textContent(), '电视已连接');
    assert.ok(await page.locator('.idle-tv .solid').isDisabled());
    await click('使用遥控器');
    await page.waitForSelector('.pad');
    await page.evaluate(() => {
      host.permissions = ['navigation', 'playbackInfo'];
      host.state.navigation.actions = ['home'];
      host.update();
    });
    await tab(1);
    await shot('empty');
    await page.emulateMedia({ colorScheme: 'light' });
    await shot('connected');
    await click('浏览媒体库');
    await page.waitForSelector('.pad');
    assert.equal((await last())[0], 'navigation.key');
    assert.equal((await last())[1].key, 'home');
    await page.evaluate(() => {
      host.permissions = [];
      host.update();
    });
    assert.ok(await page.locator('.pad button').isDisabled());
    await page.evaluate(() => host.disconnect());
    await page.waitForSelector('article');
    assert.deepEqual(errors, []);
    for (const [a] of await page.evaluate(() => host.sent)) assert.ok(actions.includes(a), a);
    const desktop = await browser.newPage({ viewport: { width: 1280, height: 800 } });
    desktop.setDefaultTimeout(4000);
    desktop.on('pageerror', (e) => errors.push(e));
    await desktop.route('**/*', serve);
    await desktop.goto('http://127.0.0.1/connect#test');
    await desktop.locator('nav button').first().click();
    await desktop.keyboard.press('ArrowLeft');
    assert.deepEqual(await desktop.evaluate(() => host.sent.at(-1)), [
      'navigation.key',
      { key: 'left', revision: 1 },
    ]);
    await desktop.locator('button.device').click();
    await desktop.getByRole('button', { name: '远程配置' }).click();
    await desktop.locator('dialog h2').getByText('远程配置').waitFor();
    assert.deepEqual(await desktop.evaluate(() => host.sent.at(-1)), ['config.open', {}]);
    await desktop.keyboard.press('Escape');
    await desktop.locator('dialog').waitFor({ state: 'hidden' });
    assert.equal(await desktop.evaluate(() => host.status), 'connected');
    await desktop.screenshot({ path: output + '/' + name + '-desktop.png' });
    await desktop.close();
    useFixture = false;
    await page.goto('about:blank');
    await page.goto('http://127.0.0.1/connect#malformed');
    await page.locator('article').getByText('连接请求无效，请重新扫码').waitFor();
    assert.equal(new URL(page.url()).hash, '');
    assert.deepEqual(errors, []);
    console.log(name, 'passed');
  } finally {
    await browser.close();
  }
}
