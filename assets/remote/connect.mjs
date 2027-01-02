import { ConnectChannel } from './connect-channel.mjs';

const main = document.querySelector('main'),
  dialog = document.querySelector('dialog'),
  notice = document.querySelector('output');
let ticket = location.hash.slice(1);
history.replaceState(null, '', location.pathname);
const channel = new ConnectChannel({ onChange: () => queueMicrotask(render) });
let messages = {},
  errors = {};
const own = (map, key) => Object.prototype.hasOwnProperty.call(map, key);
const t = (k) => (own(messages, k) ? messages[k] : k);
const error = (k) => t(own(errors, k) ? errors[k] : '操作失败，请重试');
const has = (p) => channel.permissions.includes(p);
const state = () => channel.state;
const player = () => state().playback;
const online = () => channel.status === 'connected';
const allowed = (a, p = player()) =>
  has('playbackControl') && p?.actions?.includes('playback.' + a);
const paths = {
  library: 'M2 8l10-6 10 6-10 6zM2 13l10 6 10-6',
  repeat: 'M3 11V6h16m-3-3 3 3-3 3M21 13v5H5m3 3-3-3 3-3',
  plus: 'M4 12h16M12 4v16',
  minus: 'M5 12h14',
  levels: 'M4 19V10M12 19V4M20 19V8',
  tv: 'M3 4h18v13H3zM8 21h8M12 17v4',
  remote: 'M9 2h6q3 0 3 3v14q0 3-3 3H9q-3 0-3-3V5q0-3 3-3M12 6a2 2 0 1 0 .01 0M10 14h4M10 17h4',
  keyboard:
    'M2 5h20v14H2zM6 9h.3M10 9h.3M14 9h.3M18 9h.3M6 12h.3M10 12h.3M14 12h.3M18 12h.3M8 15h8',
  more: 'M4 12h.5M12 12h.5M20 12h.5',
  home: 'M3 10l9-8 9 8v11h-6v-6H9v6H3z',
  back: 'M8 4L2 10l6 6M2 10h13a5 5 0 0 1 0 10h-4',
  up: 'M5 15l7-7 7 7',
  down: 'M5 9l7 7 7-7',
  left: 'M15 5l-7 7 7 7',
  right: 'M9 5l7 7-7 7',
  touch: 'M9 5l3-3 3 3M9 19l3 3 3-3M5 9l-3 3 3 3M19 9l3 3-3 3M12 11a1 1 0 1 0 .01 0',
  playing: 'M12 2a10 10 0 1 0 .01 0M10 8l6 4-6 4z',
  queue: 'M3 6h.5M8 6h13M3 12h.5M8 12h13M3 18h.5M8 18h13',
  play: 'M6 4l13 8-13 8z',
  pause: 'M7 4h3v16H7zM14 4h3v16h-3z',
  previous: 'M5 5v14M19 5L8 12l11 7z',
  next: 'M19 5v14M5 5l11 7-11 7z',
  rewind: 'M12 1L8 5l4 4M8 5h5a8 8 0 1 1-9 8',
  forward: 'M12 1l4 4-4 4M16 5h-5a8 8 0 1 0 9 8',
  subtitle: 'M2 4h20v16H2zM6 12h5M15 12h3M6 16h2M12 16h6',
  audio: 'M3 17v-5a9 9 0 0 1 18 0v5M3 14h5v7H5q-2 0-2-2zM21 14h-5v7h3q2 0 2-2z',
  danmaku: 'M2 4h20v14h-8l-5 4v-4H2zM7 11h.5M12 11h.5M17 11h.5',
  rate: 'M3 18a10 10 0 1 1 18 0M12 15l5-6M11 15a1 1 0 1 0 2 0z',
  close: 'M5 5l14 14M19 5L5 19',
  move: 'M4 9h16M4 15h16',
};
function el(tag, props, ...children) {
  const e = document.createElement(tag);
  if (typeof props === 'string') e.className = props;
  else Object.assign(e, props);
  for (const child of children.flat()) if (child != null && child !== false) e.append(child);
  return e;
}
function icon(name, n) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  const path = document.createElementNS(svg.namespaceURI, 'path');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('aria-hidden', 'true');
  path.setAttribute('d', paths[name]);
  path.setAttribute(
    'fill',
    ['play', 'pause', 'previous', 'next'].includes(name) ? 'currentColor' : 'none',
  );
  path.setAttribute('stroke', 'currentColor');
  path.setAttribute('stroke-width', name === 'more' ? 3 : 1.7);
  path.setAttribute('stroke-linejoin', 'round');
  path.setAttribute('stroke-linecap', 'round');
  svg.append(path);
  if (n) {
    const label = document.createElementNS(svg.namespaceURI, 'text');
    label.textContent = n;
    label.setAttribute('x', '12');
    label.setAttribute('y', '16');
    label.setAttribute('font-size', '7');
    label.setAttribute('text-anchor', 'middle');
    label.setAttribute('fill', 'currentColor');
    svg.append(label);
  }
  return svg;
}
function named(node, key) {
  node.setAttribute('aria-label', t(key));
  return node;
}
function button(key, fn, image, cls = '', show = false) {
  const b = el(
    'button',
    { type: 'button', className: cls, disabled: !fn, onclick: fn || null, title: t(key) },
    image && icon(image, ['forward', 'rewind'].includes(image) ? skip : null),
    (!image || show) && t(key),
  );
  return named(b, key);
}
const row = (...children) => el('div', 'row', ...children);
const stack = (...children) => el('div', 'stack', ...children);
function choice(key, value, items, change) {
  const s = el(
    'select',
    { onchange: () => change(items[s.selectedIndex][0]) },
    items.map(([id, label]) => el('option', { selected: id === value }, label)),
  );
  return el('label', '', t(key), s);
}
// Some engines emit change before pointerup, or after a cancellation. Never
// commit an interrupted drag, even if the browser later delivers that change.
let activeRange;
function rangeEvents(s, preview, commit, reset) {
  let pointer = null, cancelled = false, deferred = false, dirty = false, lastCommit;
  const session = {
    cancel() {
      if (activeRange !== session) return;
      activeRange = null;
      cancelled = true;
      deferred = dirty = false;
      pointer = null;
      reset();
    },
    end(e) {
      if (e.pointerId !== pointer) return;
      pointer = null;
      if (deferred) change();
      else if (!dirty) activeRange = null;
    },
  };
  function start() {
    if (activeRange !== session) activeRange?.cancel();
    activeRange = session;
  }
  function change() {
    if (cancelled || document.hidden || s.disabled || !s.isConnected) return;
    if (pointer !== null) {
      deferred = true;
      return;
    }
    if (activeRange === session) activeRange = null;
    if (!dirty && s.value === lastCommit) return;
    deferred = dirty = false;
    lastCommit = s.value;
    commit(+s.value);
  }
  s.onpointerdown = e => {
    if (!e.isPrimary || e.button !== 0) return;
    start();
    pointer = e.pointerId;
    lastCommit = undefined;
    cancelled = deferred = dirty = false;
  };
  s.addEventListener('keydown', () => { cancelled = false; });
  s.onfocus = () => { cancelled = false; };
  s.oninput = () => {
    if (cancelled || document.hidden || !s.isConnected) return;
    start();
    dirty = true;
    preview();
  };
  s.onchange = change;
  s.onblur = s.onpointercancel = session.cancel;
}
window.addEventListener('pointerup', e => activeRange?.end(e), true);
window.addEventListener('pointercancel', () => activeRange?.cancel(), true);
window.addEventListener('blur', () => activeRange?.cancel());

function slider(key, value, min, max, step, change) {
  const label = el('span', '');
  const s = named(
    el('input', {
      type: 'range',
      min,
      max,
      step,
      value,
    }),
    key,
  );
  function update() {
    label.textContent = t(key) + ' · ' + s.value;
  }
  rangeEvents(s, update, next => {
    value = next;
    change(next);
  }, () => {
    s.value = value;
    update();
  });
  update();
  return el('label', '', label, s);
}
let toastTimer;
function toast(message) {
  (dialog.open ? dialog : document.body).append(notice);
  notice.textContent = message;
  notice.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => (notice.hidden = true), 3500);
}
async function send(action, data = {}) {
  if (!online()) return;
  try {
    return (await channel.send(action, data)) ?? {};
  } catch (e) {
    stopGesture();
    toast(error(e.code));
  }
}
function pref(key, values, initial) {
  try {
    const v = localStorage.getItem('jellume.connect.' + key);
    if (values.includes(v)) return v;
  } catch {}
  return initial;
}
function save(key, value) {
  try {
    localStorage.setItem('jellume.connect.' + key, value);
  } catch {}
}
let haptics = pref('haptics', ['on', 'off'], 'on');
let mode = pref('pad', ['touch', 'directions'], 'touch'),
  threshold = +pref('threshold', ['20', '36', '56'], '36'),
  skip = +pref('skip', ['5', '10', '15', '30', '60'], '10');
let tab = 'remote',
  panel = '',
  restore,
  signature,
  previousId,
  editor,
  gesture,
  seek,
  queueDrag;
function dismiss() {
  if (editor) editor.cancel();
  else close();
}
function close() {
  activeRange?.cancel();
  if (panel === 'info') subscribe(false);
  editor?.dispose();
  editor = null;
  panel = '';
  if (dialog.contains(notice) && !notice.hidden) document.body.append(notice);
  dialog.close();
  dialog.replaceChildren();
  if (restore?.isConnected) restore.focus({ preventScroll: true });
  else main.querySelector('nav [aria-current]')?.focus({ preventScroll: true });
  restore = null;
  scheduleThumbnail();
}
dialog.oncancel = (e) => {
  e.preventDefault();
  dismiss();
};
function sheet(id, title, ...nodes) {
  activeRange?.cancel();
  stopGesture();
  if (dialog.open) close();
  panel = id;
  restore = document.activeElement;
  const heading = el('h2', { id: 'heading' }, t(title));
  dialog.setAttribute('aria-labelledby', 'heading');
  dialog.replaceChildren(
    el('header', '', heading, button('关闭', dismiss, 'close')),
    stack(...nodes),
  );
  dialog.style.maxHeight = '';
  dialog.style.bottom = '';
  dialog.classList.remove('compact-input');
  dialog.showModal();
  dialog.scrollTop = 0;
  fitKeyboard();
}
function switchTab(next) {
  activeRange?.cancel();
  if (next !== 'queue') queueEditing = false;
  if (seek?.drag) seek = null;
  stopGesture();
  tab = next;
  render();
}
function settings() {
  const n = state().navigation;
  sheet(
    'settings',
    '更多操作',
    row(
      navButton('search', '搜索'),
      navButton('menu', '菜单'),
      navButton('longSelect', '长按确认'),
    ),
    choice(
      '遥控模式',
      mode,
      [
        ['touch', t('触控板')],
        ['directions', t('方向键')],
      ],
      (v) => {
        save('pad', (mode = v));
        render();
      },
    ),
    choice(
      '触控灵敏度',
      threshold,
      [
        [56, t('低')],
        [36, t('中')],
        [20, t('高')],
      ],
      (v) => save('threshold', (threshold = v)),
    ),
    navigator.vibrate &&
      choice(
        '触觉反馈',
        haptics,
        [
          ['on', t('开启')],
          ['off', t('关闭')],
        ],
        (value) => save('haptics', (haptics = value)),
      ),
    choice(
      '跳转秒数',
      skip,
      [5, 10, 15, 30, 60].map((n) => [n, n + ' s']),
      (v) => {
        save('skip', (skip = v));
        render();
      },
    ),
    n && el('p', '', t('滑动移动焦点，轻点确认，长按打开更多操作。')),
    has('navigation') &&
      button('远程配置', async () => {
        if ((await send('config.open')) && panel === 'settings')
          sheet(
            'config',
            '远程配置',
            el('p', '', t('如要用遥控手机扫码，请先用电视遥控器选择“用这部手机扫码”。')),
            el('p', '', t('请另行扫描电视上的配置二维码并授权。关闭配置页即可返回遥控器。')),
          );
      }),
    button('切换电视', () =>
      sheet(
        'device',
        '切换电视',
        el('p', '', t('请重新扫描电视上的二维码')),
        button('断开连接', disconnect),
      ),
    ),
    button('断开连接', disconnect),
  );
}
function disconnect() {
  close();
  channel.disconnect().catch((e) => toast(error(e.code)));
}
const directions = ['up', 'left', 'right', 'down'];
const canKey = (k) => has('navigation') && state().navigation?.actions.includes(k);
let lastMove = -Infinity;
function key(k, revision = state().navigation?.revision) {
  if (dialog.open || document.hidden || !online() || !canKey(k) || revision !== state().navigation.revision) return;
  if (directions.includes(k)) {
    if (performance.now() - lastMove < 100) return;
    lastMove = performance.now();
  }
  if (haptics === 'on') navigator.vibrate?.(6);
  send('navigation.key', { key: k, revision });
}
function navButton(k, label, image, cls) {
  return button(
    label,
    canKey(k) &&
      (() => {
        if (dialog.open) close();
        if (canKey(k)) key(k);
        else toast(error('stale'));
      }),
    image,
    cls,
  );
}
function stopGesture() {
  if (!gesture) return;
  queueMicrotask(() => {
    if (online()) render();
  });
  clearTimeout(gesture.timer);
  clearInterval(gesture.repeat);
  gesture.node.classList.remove('held');
  gesture = null;
}
window.addEventListener('pointerdown', e => {
  if (gesture && e.pointerId !== gesture.pointer) stopGesture();
  if (!e.isPrimary) activeRange?.cancel();
}, true);
function padButton(k, label) {
  const touch = k === 'touch',
    select = touch || k === 'select';
  const b = button(
    label,
    (touch ? canKey('select') || canKey('longSelect') || directions.some(canKey) : canKey(k)) &&
      ((e) => {
        if (e.detail === 0) key(select ? 'select' : k);
      }),
    k === 'select' ? null : k,
    k === 'select' ? 'center' : k,
    touch,
  );
  if (touch) b.replaceChildren(...directions.map((d) => icon(d)), el('span', 'dot'));
  b.oncontextmenu = (e) => e.preventDefault();
  b.onpointerdown = (e) => {
    if (b.disabled || !e.isPrimary || e.button !== 0) return;
    stopGesture();
    b.setPointerCapture(e.pointerId);
    b.classList.add('held');
    const g = (gesture = {
      node: b,
      pointer: e.pointerId,
      x: e.clientX,
      y: e.clientY,
      rev: state().navigation.revision,
      moved: false,
    });
    function hold(direction, delay) {
      g.direction = direction;
      clearTimeout(g.timer);
      clearInterval(g.repeat);
      key(direction, g.rev);
      g.timer = setTimeout(() => {
        key(direction, g.rev);
        g.repeat = setInterval(() => key(direction, g.rev), 115);
      }, delay);
    }
    if (!select) hold(k, 370);
    else
      g.timer = setTimeout(() => {
        if (canKey('longSelect')) {
          // A held touch can still turn into a continuous swipe. Wait for
          // release before treating a stationary hold as confirmation.
          if (touch) {
            g.long = true;
            return;
          }
          g.moved = true;
          key('longSelect', g.rev);
        }
      }, 550);
    b.onpointermove = (m) => {
      if (gesture !== g || m.pointerId !== e.pointerId) return;
      const bounds = b.getBoundingClientRect();
      if (
        m.clientX < bounds.left ||
        m.clientX > bounds.right ||
        m.clientY < bounds.top ||
        m.clientY > bounds.bottom
      ) {
        stopGesture();
        return;
      }
      if (!touch) {
        if (!b.contains(document.elementFromPoint(m.clientX, m.clientY))) stopGesture();
        return;
      }
      const dx = m.clientX - g.x,
        dy = m.clientY - g.y;
      if (Math.max(Math.abs(dx), Math.abs(dy)) > 10 && !g.moved) {
        clearTimeout(g.timer);
        g.slip = true;
      }
      if (!g.axis || Math.abs(g.axis === 'x' ? dy : dx) > 1.5 * Math.abs(g.axis === 'x' ? dx : dy))
        g.axis = Math.abs(dx) > Math.abs(dy) ? 'x' : 'y';
      if (Math.max(Math.abs(dx), Math.abs(dy)) < threshold) return;
      g.moved = true;
      g.x = m.clientX;
      g.y = m.clientY;
      hold(g.axis === 'x' ? (dx > 0 ? 'right' : 'left') : dy > 0 ? 'down' : 'up', 260);
    };
    b.onpointerup = (m) => {
      if (gesture === g && m.pointerId === e.pointerId) {
        stopGesture();
        if (select && !g.moved && !g.slip && b.contains(document.elementFromPoint(m.clientX, m.clientY)))
          key(g.long ? 'longSelect' : 'select', g.rev);
      }
    };
    b.onlostpointercapture = b.onpointercancel = (m) => {
      if (gesture === g && m.pointerId === e.pointerId) stopGesture();
    };
  };
  return b;
}
window.addEventListener('blur', stopGesture);
document.addEventListener('keydown', (e) => {
  if (
    dialog.open ||
    !online() ||
    e.isComposing ||
    e.altKey ||
    e.ctrlKey ||
    e.metaKey ||
    e.target.matches('input,select,textarea')
  )
    return;
  const k = {
    ArrowUp: 'up',
    ArrowDown: 'down',
    ArrowLeft: 'left',
    ArrowRight: 'right',
    Escape: 'back',
    Backspace: 'back',
    Home: 'home',
    Enter: 'select',
  }[e.key];
  if (e.code === 'Space' && !e.repeat && !e.target.closest('button') && allowed('setPlaying')) {
    e.preventDefault();
    play(player(), 'setPlaying', { playing: !player().playing });
    return;
  }
  if (k && canKey(k) && !(k === 'select' && e.target.closest('button'))) {
    e.preventDefault();
    if (!e.repeat || directions.includes(k)) key(k);
  }
});
function remote(p) {
  const pad = el(
    'div',
    'pad ' + mode,
    mode === 'touch'
      ? padButton('touch', '滑动或轻点确认')
      : [
          padButton('up', '上'),
          padButton('left', '左'),
          padButton('select', '确认'),
          padButton('right', '右'),
          padButton('down', '下'),
        ],
  );
  return el(
    'section',
    '',
    pad,
    el(
      'div',
      'column',
      el(
        'div',
        'bar',
        navButton('back', '返回', 'back', 'round'),
        navButton('home', '首页', 'home', 'round'),
        toggle(p, 'round'),
      ),
      p
        ? stack(
            row(
              el('h2', '', t('正在播放')),
              button('正在播放', () => switchTab('playing'), 'right'),
            ),
            el(
              'button',
              { className: 'preview', onclick: () => switchTab('playing') },
              cover(p, true),
              el(
                'div',
                '',
                el('strong', '', p.title),
                el('small', 'elapsed'),
                el('progress', { max: p.durationMs || 1, value: p.positionMs || 0 }),
              ),
            ),
          )
        : el('p', '', error('noPlayback')),
    ),
  );
}

function clock(ms) {
  const seconds = Math.floor(Math.max(0, ms || 0) / 1000),
    hours = Math.floor(seconds / 3600);
  return [hours || null, Math.floor(seconds / 60) % 60, seconds % 60]
    .filter((n) => n != null)
    .map((n, i) => (i ? String(n).padStart(2, '0') : n))
    .join(':');
}
function cover(p, small = false) {
  const a = state().artwork;
  const meta = [
    p.subtitle ||
      [
        p.series,
        p.season != null ? 'S' + p.season : null,
        p.episode != null ? 'E' + p.episode : null,
      ]
        .filter(Boolean)
        .join(' · '),
    p.year,
    p.durationMs ? clock(p.durationMs) : null,
    p.resolution,
  ].filter(Boolean);
  const art = el('div', 'cover', icon('tv'));
  if (a?.playbackId === p.playbackId && a.data && a.mime === 'image/jpeg')
    art.append(
      el('img', {
        alt: '',
        src: 'data:image/jpeg;base64,' + a.data,
        onerror: (e) => e.target.remove(),
      }),
    );
  if (!small)
    art.append(
      el(
        'div',
        'caption',
        el('h2', '', p.title),
        el('small', '', meta.join(' · ')),
        el('div', 'status', statusLabel(p)),
      ),
    );
  return art;
}
function statusLabel(p) {
  return t(p.buffering ? '缓冲中' : p.completed ? '播放完成' : p.playing ? '播放中' : '已暂停');
}
function play(p, a, data = {}) {
  if (p.playbackId === player()?.playbackId && allowed(a))
    return send('playback.' + a, { playbackId: p.playbackId, ...data });
}
function toggle(p, cls) {
  return button(
    p?.playing ? '暂停' : '播放',
    p && allowed('setPlaying', p) && (() => play(p, 'setPlaying', { playing: !p.playing })),
    p?.playing ? 'pause' : 'play',
    cls,
  );
}
let syncAt = 0,
  syncValue = '';
function position(p) {
  if (seek?.id === p.playbackId) return seek.value;
  const delta =
    p.playing && !p.buffering && !p.completed
      ? Math.min(2500, performance.now() - syncAt) * (p.rate || 1)
      : 0;
  return Math.min(p.durationMs || Infinity, (p.positionMs || 0) + delta);
}
function tick() {
  const p = online() && player();
  if (!p || document.hidden) return;
  const pos = position(p),
    elapsed = clock(pos),
    total = p.durationMs;
  const update = (s, v) => {
    const n = main.querySelector(s);
    if (n && n.textContent !== v) n.textContent = v;
  };
  update('.elapsed', elapsed + (total ? ' / ' + clock(total) : ''));
  update('.current', elapsed);
  update('.remaining', total ? '−' + clock(total - pos) : '');
  update('.status', statusLabel(p));
  const track = main.querySelector('.seek');
  if (track) {
    if (!seek?.drag) track.value = Math.round(pos);
    track.setAttribute('aria-valuetext', elapsed + (total ? ' / ' + clock(total) : ''));
  }
  const bar = main.querySelector('progress');
  if (bar && total) bar.value = pos;
}
setInterval(tick, 250);
function canSeek(p) {
  return p.seekable && p.durationMs > 0 && allowed('seek', p);
}
async function jump(p, ms) {
  if (!canSeek(p) || p.playbackId !== player()?.playbackId) return;
  const pending = (seek = {
    id: p.playbackId,
    value: Math.round(Math.max(0, Math.min(p.durationMs, ms))),
  });
  tick();
  const result = await play(p, 'seek', { positionMs: pending.value });
  if (seek !== pending) return;
  const done = () => {
    if (seek === pending) {
      seek = null;
      tick();
    }
  };
  if (result) setTimeout(done, 1300);
  else done();
}
function playing(p) {
  if (!p)
    return el(
      'article',
      'idle-tv',
      el('img', { src: '/connected.webp', alt: '' }),
      stack(
        el('h2', '', t('电视已连接')),
        el('p', '', t('选一部影片，在电视上播放')),
        row(browse(false, true), button('使用遥控器', () => switchTab('remote'), 'remote', '', true)),
      ),
    );
  const s = named(
    el('input', {
      type: 'range',
      className: 'seek',
      min: 0,
      max: p.durationMs || 1,
      step: 1,
      value: p.positionMs || 0,
      disabled: !canSeek(p),
    }),
    '播放进度',
  );
  const preview = () => {
    seek = { id: p.playbackId, value: +s.value, drag: true };
    tick();
  };
  rangeEvents(s, preview, ms => jump(p, ms), () => {
    if (seek?.drag) {
      seek = null;
      tick();
      queueMicrotask(render);
    }
  });
  s.onkeydown = (e) => {
    if (['ArrowLeft', 'ArrowRight', 'ArrowDown', 'ArrowUp'].includes(e.key)) {
      e.preventDefault();
      if (!e.repeat)
        jump(
          p,
          position(player()) + (['ArrowRight', 'ArrowUp'].includes(e.key) ? 1 : -1) * skip * 1000,
        );
    }
  };
  const skipBy = (n) => canSeek(p) && (() => jump(p, position(player()) + n * 1000));
  const tool = (id, name) => {
    const nodes = options(p, id);
    return button(
      name,
      nodes.length && (() => sheet(id, name, ...options(player(), id))),
      id,
      '',
      true,
    );
  };
  return el(
    'section',
    '',
    cover(p),
    el(
      'div',
      'column',
      el('div', '', s, el('div', 'time', el('span', 'current'), el('span', 'remaining'))),
      el(
        'div',
        'actions',
        button(
          '上一集',
          p.hasPrevious && allowed('previous') && (() => play(p, 'previous')),
          'previous',
        ),
        button('快退', skipBy(-skip), 'rewind'),
        toggle(p, 'primary'),
        button('快进', skipBy(skip), 'forward'),
        button('下一集', p.hasNext && allowed('next') && (() => play(p, 'next')), 'next'),
      ),
      el(
        'div',
        'tools',
        tool('subtitle', '字幕'),
        tool('audio', '音轨'),
        tool('danmaku', '弹幕'),
        tool('rate', '倍速'),
      ),
    ),
  );
}
const menuNames = {
  subtitleSearch: '搜索字幕',
  subtitleSync: '字幕同步',
  danmakuMatch: '匹配弹幕',
  danmakuSync: '弹幕同步',
  more: '更多操作',
};
function options(p, id) {
  const nodes = [];
  const set = (a, data) => {
    close();
    play(p, a, data);
  };
  const rates = p.rates ?? [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3];
  if (id === 'rate' && rates.length && allowed(id))
    nodes.push(
      choice(
        '倍速',
        p.rate,
        rates.map((r) => [r, r + '×']),
        (rate) => set(id, { rate }),
      ),
    );
  if (id === 'audio' || id === 'subtitle') {
    const tracks = (p[id + 'Tracks'] || []).map((x) => [
      x.id,
      id === 'subtitle' && x.id === 'off'
        ? t('关闭字幕')
        : [x.label, x.language, x.codec, x.channels].filter(Boolean).join(' · '),
    ]);
    if (tracks.length && allowed(id))
      nodes.push(
        choice(id === 'audio' ? '音轨' : '字幕', p[id + 'Id'], tracks, (v) => set(id, { id: v })),
      );
    const delay = id + 'Delay';
    if (allowed(delay))
      nodes.push(
        slider(
          id === 'audio' ? '音频延迟 (ms)' : '字幕延迟 (ms)',
          p[delay + 'Ms'] || 0,
          -10000,
          10000,
          50,
          (delayMs) => play(p, delay, { delayMs }),
        ),
      );
  }
  if (id === 'danmaku' && allowed(id))
    nodes.push(button(p.danmaku ? '关闭弹幕' : '开启弹幕', () => set(id, { enabled: !p.danmaku })));
  if (allowed('setting'))
    for (const s of p.settings || []) {
      if (
        (s.id.startsWith('danmaku.')
          ? 'danmaku'
          : s.id.startsWith('subtitle.')
            ? 'subtitle'
            : 'more') !== id
      )
        continue;
      const change = (value) => play(p, 'setting', { id: s.id, value });
      if (s.options?.length)
        nodes.push(
          choice(
            s.label,
            s.value,
            s.options.map((o) => [o.id, t(o.label)]),
            change,
          ),
        );
      else if (typeof s.value === 'boolean')
        nodes.push(
          choice(
            s.label,
            s.value,
            [
              [true, t('开启')],
              [false, t('关闭')],
            ],
            change,
          ),
        );
      else if (typeof s.value === 'number')
        nodes.push(slider(s.label, s.value, s.min, s.max, s.step, change));
    }
  if (allowed('menu') && has('navigation'))
    for (const menu of p.menus || []) {
      if (menu.startsWith(id) && own(menuNames, menu))
        nodes.push(
          button(menuNames[menu], () => {
            set('menu', { menu });
            switchTab('remote');
          }),
        );
    }
  return nodes;
}
function more() {
  const p = player();
  const act = (a, k) =>
    allowed(a) &&
    button(k, () => {
      close();
      play(p, a);
    });
  const items = [];
  if (p) {
    if (has('playbackInfo'))
      items.push(
        button('播放技术信息', () => {
          sheet('info', '播放技术信息', el('div', 'technical'));
          subscribe(true);
          technical();
        }),
      );
    if (canSeek(p)) {
      const input = named(
        el('input', { value: clock(position(p)), placeholder: '1:23:45', maxLength: 12 }),
        '跳转时间',
      );
      items.push(
        row(
          input,
          button('精确跳转', () => {
            if (!/^\d{1,6}(?::[0-5]?\d){0,2}$/.test(input.value)) return toast(t('时分秒格式无效'));
            const ms = input.value.split(':').reduce((n, v) => n * 60 + Number(v), 0) * 1000;
            if (ms > p.durationMs) return toast(t('超出播放时长'));
            close();
            jump(p, ms);
          }),
        ),
      );
      if (p.chapters?.length)
        items.push(
          choice(
            '章节',
            null,
            [
              [null, t('选择章节')],
              ...p.chapters.map((c) => [c.positionMs, c.title + ' · ' + clock(c.positionMs)]),
            ],
            (ms) => {
              if (ms != null) {
                close();
                jump(p, ms);
              }
            },
          ),
        );
    }
    if (allowed('volume'))
      items.push(
        slider(
          p.volumeKind === 'system'
            ? '电视系统媒体音量'
            : p.volumeKind === 'player'
              ? '播放器音量'
              : '音量',
          p.volume,
          0,
          100,
          1,
          (volume) => play(p, 'volume', { volume }),
        ),
      );
    if (allowed('mute'))
      items.push(
        button(p.muted ? '取消静音' : '静音', () => {
          close();
          play(p, 'mute', { muted: !p.muted });
        }),
      );
    items.push(
      act('skipIntro', '跳过片头'),
      act('skipOutro', '跳过片尾'),
      act('nextChapter', '下一章节'),
      ...options(p, 'more'),
      act('stop', '停止播放'),
    );
  }
  sheet(
    'more',
    '更多操作',
    button('播放队列', () => {
      close();
      switchTab('queue');
    }),
    modeChoice(),
    ...items,
    button('遥控设置', settings),
    button('断开连接', disconnect),
  );
}
function subscribe(enabled) {
  if (online() && has('playbackInfo')) send('info.subscribe', { enabled });
}
function technical() {
  const data = state().technical;
  const groups = [];
  if (data && data.playbackId === player()?.playbackId)
    for (const [key, title] of Object.entries({
      source: '媒体源',
      decoder: '实际解码',
      output: '设备输出',
      network: '网络',
    })) {
      const entries = Object.entries(data[key] || {});
      if (entries.length)
        groups.push(
          el('h3', '', t(title)),
          el(
            'dl',
            '',
            entries.flatMap(([k, v]) => [el('dt', '', t(k)), el('dd', '', t(String(v)))]),
          ),
        );
    }
  dialog.querySelector('.technical').replaceChildren(...(groups.length ? groups : [t('暂无数据')]));
}

const modes = {
  sequential: '顺序播放',
  single: '单集播放',
  repeatOne: '单集循环',
  repeatAll: '列表循环',
  shuffle: '随机播放',
};
// A page is a view of one TV revision, never a second mutable queue.
let queueKey,
  queuePage,
  queueRequest,
  queueEditing = false;
let thumbnailObserver,
  thumbnailTimer,
  thumbnailBusy = false,
  thumbnailAfter = 0;
const thumbnails = new Map(),
  visibleRows = new Set();

function pauseThumbnails() {
  thumbnailObserver?.disconnect();
  thumbnailObserver = null;
  clearTimeout(thumbnailTimer);
  visibleRows.clear();
}
function resetQueue(key) {
  pauseThumbnails();
  queueKey = key;
  thumbnails.clear();
  queueRequest = queuePage = null;
  queueScroll = 0;
}
function canReadQueue() {
  return online() && has('playbackInfo') && tab === 'queue' && !document.hidden;
}
function showThumbnail(node, data) {
  if (!data || node.querySelector('img')) return;
  node.append(
    el('img', {
      alt: '',
      decoding: 'async',
      src: 'data:image/jpeg;base64,' + data,
      onerror: (e) => e.target.remove(),
    }),
  );
}
function observeThumbnails() {
  pauseThumbnails();
  if (!canReadQueue() || !window.IntersectionObserver) return;
  thumbnailObserver = new IntersectionObserver(
    (entries, observer) => {
      if (observer !== thumbnailObserver) return;
      for (const entry of entries) {
        if (entry.isIntersecting) visibleRows.add(entry.target);
        else visibleRows.delete(entry.target);
      }
      scheduleThumbnail();
    },
    { rootMargin: '0px 0px -74px 0px' },
  );
  for (const node of main.querySelectorAll('.thumb')) {
    const id = node.closest('.item').dataset.id;
    if (thumbnails.has(id)) showThumbnail(node, thumbnails.get(id));
    else thumbnailObserver.observe(node);
  }
}
function scheduleThumbnail() {
  clearTimeout(thumbnailTimer);
  if (!thumbnailBusy && visibleRows.size && canReadQueue() && !dialog.open) {
    thumbnailTimer = setTimeout(fetchThumbnail, Math.max(100, thumbnailAfter - performance.now()));
  }
}
async function fetchThumbnail() {
  if (thumbnailBusy || !canReadQueue() || dialog.open) return;
  const node = [...visibleRows].find((n) => {
    const r = n.getBoundingClientRect();
    return n.isConnected && r.bottom > 0 && r.top < innerHeight - 74;
  });
  if (!node) return;
  visibleRows.delete(node);
  thumbnailObserver.unobserve(node);
  const key = queueKey,
    id = node.closest('.item').dataset.id,
    revision = state().queue.revision;
  if (!thumbnails.has(id)) {
    thumbnailBusy = true;
    // Keep the transport free for input and playback. Empty results are cached too.
    thumbnailAfter = performance.now() + 350;
    try {
      const result = await channel.send('queue.thumbnail', { id, revision });
      if (key === queueKey && online()) {
        const data =
          result?.mime === 'image/jpeg' &&
          typeof result.data === 'string' &&
          result.data.length <= 131072 &&
          result.data.startsWith('/9j/')
            ? result.data
            : null;
        thumbnails.set(id, data);
        if (thumbnails.size > 48) thumbnails.delete(thumbnails.keys().next().value);
      }
    } catch {
      // Optional artwork must never interrupt queue management.
    } finally {
      thumbnailBusy = false;
    }
  }
  if (key === queueKey && node.isConnected) showThumbnail(node, thumbnails.get(id));
  scheduleThumbnail();
}
function initialQueue() {
  const q = state().queue;
  if (!q) return;
  const offset = q.offset ?? 0;
  const current = q.items.findIndex((x) => x.id === q.currentId);
  return {
    ...q,
    offset,
    total: q.total ?? q.items.length,
    currentIndex: current < 0 ? -1 : offset + current,
  };
}
async function loadQueueRange(q, offset) {
  if (!canReadQueue() || q.revision !== state().queue?.revision) return;
  const token = queueKey;
  try {
    const page = await channel.send('queue.page', { offset, revision: q.revision });
    if (!canReadQueue() || token !== queueKey) return;
    if (
      page?.offset !== offset ||
      page.revision !== q.revision ||
      page.total !== q.total ||
      !Array.isArray(page.items) ||
      !page.items.length ||
      page.items.length > 80 ||
      page.items.length + offset > q.total ||
      page.items.some((x) => typeof x?.id !== 'string')
    ) {
      toast(error('conflict'));
      return;
    }
    return page.items;
  } catch (e) {
    if (token === queueKey && canReadQueue()) toast(error(e.code));
  }
}
async function changePage(q, offset) {
  if (queueRequest) return;
  const request = (queueRequest = {});
  const buttons = main.querySelectorAll('.pager button:enabled');
  for (const b of buttons) {
    b.disabled = true;
    b.dataset.loading = 'true';
  }
  const items = await loadQueueRange(q, offset);
  if (queueRequest !== request) return;
  queueRequest = null;
  for (const b of buttons) {
    b.disabled = false;
    delete b.dataset.loading;
  }
  if (!items || dialog.open) return;
  queuePage = { ...q, offset, items };
  render();
  const range = main.querySelector('.pager span');
  range?.focus({ preventScroll: true });
  range?.scrollIntoView({ block: 'start' });
}
function pager(q) {
  if (!q || q.total <= q.items.length || !has('playbackInfo')) return null;
  const end = q.offset + q.items.length;
  return el(
    'div',
    'row pager',
    button('上一页', q.offset > 0 && (() => changePage(q, Math.max(0, q.offset - 80))), 'left'),
    el('span', { tabIndex: -1 }, q.offset + 1 + '–' + end + ' / ' + q.total),
    button('下一页', end < q.total && (() => changePage(q, end)), 'right'),
  );
}
// Resolve an insertion boundary even when it lies just outside this page.
// Only the actual queue end may use null.
async function moveTo(q, x, index) {
  if (q.revision !== state().queue?.revision) return toast(error('conflict'));
  const from = q.offset + q.items.indexOf(x);
  if (index === from || index === from + 1) return;
  const token = queueKey;
  const original = initialQueue();
  let beforeId = null;
  if (index < q.total) {
    beforeId = q.items[index - q.offset]?.id ?? original.items[index - original.offset]?.id;
    if (beforeId == null) beforeId = (await loadQueueRange(q, index))?.[0]?.id;
    if (beforeId == null || token !== queueKey) return;
  }
  manage(q, 'move', { id: x.id, beforeId });
}

function manage(q, command, data = {}) {
  if (q.revision !== state().queue?.revision) return toast(error('conflict'));
  if (has('queueManagement')) return send('queue.' + command, { revision: q.revision, ...data });
}
function modeChoice() {
  const q = state().queue;
  return q?.modes?.length && has('queueManagement')
    ? choice(
        '播放模式',
        q.mode,
        q.modes.map((k) => [k, t(modes[k])]),
        (mode) => {
          close();
          manage(q, 'mode', { mode });
        },
      )
    : null;
}
function browse(queueLink = false, idle = false) {
  return button(
    queueLink ? '在电视上浏览' : '浏览媒体库',
    canKey('home') &&
      (() => {
        if (dialog.open) close();
        switchTab('remote');
        key('home');
      }),
    queueLink ? 'plus' : idle ? 'library' : null,
    queueLink ? 'browse-tv' : idle ? 'solid' : '',
    queueLink || idle,
  );
}
function queueMore() {
  const q = state().queue;
  sheet(
    'queueMenu',
    '更多操作',
    browse(),
    q?.items.length && has('queueManagement')
      ? button('清空队列', () =>
          sheet(
            'clear',
            '清空队列',
            el('p', '', t('确定清空电视播放队列？')),
            row(
              button('取消', close),
              button('确认', () => {
                close();
                manage(q, 'clear');
              }),
            ),
          ),
        )
      : null,
    button('遥控设置', settings),
  );
}
function itemMenu(q, x) {
  const i = q.offset + q.items.indexOf(x),
    current = q.currentIndex;
  const move = (index) => {
    close();
    moveTo(q, x, index);
  };
  sheet(
    'item',
    x.title,
    el('p', '', x.subtitle),
    button(
      '播放',
      has('playbackControl') &&
        (() => {
          close();
          manage(q, 'play', { id: x.id });
        }),
    ),
    button('下一部播放', i !== current + 1 && (() => move(current + 1))),
    row(
      button('上移', i > 0 && (() => move(i - 1))),
      button('下移', i < q.total - 1 && (() => move(i + 2))),
    ),
    button('移除', () => {
      close();
      manage(q, 'remove', { id: x.id });
    }),
  );
}
function queueItem(q, x) {
  const active = has('queueManagement');
  const grip = button('更多操作', active && (() => itemMenu(q, x)), 'move', 'grip');
  grip.title = t('排序') + ' · ' + t('更多操作');
  const remove = () =>
    sheet(
      'remove',
      '移除',
      el('p', '', x.title),
      row(
        button('取消', close),
        button('移除', () => {
          close();
          manage(q, 'remove', { id: x.id });
        }),
      ),
    );
  const launch = () => {
    if (active && queueEditing) itemMenu(q, x);
    else if (active && has('playbackControl')) manage(q, 'play', { id: x.id });
    else sheet('detail', x.title, el('p', '', x.subtitle));
  };
  const open = el(
    'button',
    { className: 'queue-entry', onclick: launch },
    el('span', 'thumb', icon('playing')),
    el('span', 'entry-text', el('strong', '', x.title), x.subtitle && el('small', '', x.subtitle)),
  );
  const item = el(
    'div',
    'item',
    active && queueEditing && button('移除', remove, 'minus', 'remove'),
    open,
    active && grip,
  );
  item.dataset.id = x.id;
  if (!active) return item;
  let start;
  open.onpointerdown = (e) => {
    start = e;
  };
  open.onpointerup = (e) => {
    if (start && e.clientX - start.clientX < -65 && Math.abs(e.clientY - start.clientY) < 28) {
      open.onclick = null;
      setTimeout(() => (open.onclick = launch), 450);
      remove();
    }
  };
  grip.onpointerdown = (e) => {
    if (!e.isPrimary || e.button !== 0) return;
    grip.setPointerCapture(e.pointerId);
    let target,
      moved = false;
    function reset() {
      target?.classList.remove('drop');
      queueDrag = null;
    }
    queueDrag = reset;
    grip.onpointermove = (m) => {
      if (queueDrag !== reset || (Math.abs(m.clientY - e.clientY) < 6 && !moved)) return;
      moved = true;
      if (m.clientY < 65) window.scrollBy(0, -16);
      if (m.clientY > innerHeight - 90) window.scrollBy(0, 16);
      target?.classList.remove('drop');
      target = [...item.parentElement.querySelectorAll('.item')].find((node) => {
        const r = node.getBoundingClientRect();
        return m.clientY < r.top + r.height / 2;
      });
      target?.classList.add('drop');
    };
    grip.onpointerup = () => {
      if (queueDrag !== reset) return;
      reset();
      if (!moved) return;
      grip.onclick = null;
      setTimeout(() => (grip.onclick = () => itemMenu(q, x)), 450);
      const end = q.offset + q.items.length;
      const before = target
        ? q.offset + q.items.findIndex((y) => y.id === target.dataset.id)
        : q.offset + q.items.indexOf(x) < q.currentIndex
          ? Math.min(q.currentIndex, end)
          : end;
      moveTo(q, x, before);
    };
    grip.onpointercancel = grip.onlostpointercapture = () => {
      if (queueDrag === reset) reset();
    };
  };
  return item;
}
function queueHero(p) {
  return el(
    'div',
    'queue-hero',
    cover(p, true),
    el(
      'button',
      { className: 'hero-link', onclick: () => switchTab('playing') },
      el('span', 'badge', icon('levels'), el('span', 'status', statusLabel(p))),
      el('strong', '', p.title),
      el('span', 'elapsed'),
    ),
    toggle(p, 'hero-toggle'),
    p.durationMs > 0 &&
      named(el('progress', { max: p.durationMs, value: p.positionMs || 0 }), '播放进度'),
  );
}
function editQueue() {
  queueEditing = !queueEditing;
  render();
  main.querySelector('.queue-edit')?.focus({ preventScroll: true });
}
function queue(p) {
  const q = queuePage ?? initialQueue();
  const split = q ? Math.max(0, q.currentIndex - q.offset) : 0;
  const current = q && q.currentIndex >= q.offset ? q.items[split] : null;
  const items = q?.items.slice(split + (current ? 1 : 0)) ?? [],
    earlier = q?.items.slice(0, split) ?? [];
  const previousOnly = !items.length && earlier.length > 0;
  const upcoming = q ? q.total - q.currentIndex - 1 : 0;
  function heading(label, count) {
    return el('h2', '', t(label), el('span', 'count', String(count)));
  }
  const list = (entries) =>
    el(
      'div',
      'stack list',
      entries.map((x) => queueItem(q, x)),
    );
  const canEdit = has('queueManagement') && !!(items.length || earlier.length);
  return el(
    'section',
    'queue',
    p && queueHero(p),
    !p &&
      current &&
      stack(
        el('h2', '', t('正在播放')),
        el('strong', '', current.title),
        el('p', '', current.subtitle),
      ),
    el(
      'div',
      'queue-body',
      el(
        'div',
        'row queue-heading',
        previousOnly ? heading('之前的项目', q.currentIndex) : heading('接下来播放', upcoming),
        canEdit && button(queueEditing ? '完成' : '编辑', editQueue, null, 'queue-edit'),
      ),
      pager(q),
      items.length ? list(items) : !earlier.length && el('p', '', t('暂无待播项目')),
      earlier.length
        ? el('div', '', !previousOnly && heading('之前的项目', q.currentIndex), list(earlier))
        : null,
      q?.items.length > 8 && pager(q),
      canKey('home') && browse(true),
    ),
  );
}
function inputState() {
  const f = state().input;
  return has('textInput') && f?.isSensitive === false ? f : null;
}
let seenInput;
async function keyboard() {
  const field = inputState();
  if (field) return edit(field);
  const result = await send('input.request');
  if (result && online() && !dialog.open && inputState()) edit(inputState());
}
function edit(f) {
  if (f.owner === 'other') return toast(error('inputBusy'));
  if (dialog.open) close();
  const id = f.inputSessionId;
  let revision = f.revision,
    composing = false,
    timer,
    releaseTimer,
    disposed = false,
    busy = false,
    rejected,
    pending,
    terminal;
  const text = el('input', {
    type: 'text',
    autocomplete: 'off',
    enterKeyHint: f.submitAction,
  });
  named(text, f.label);
  const feedback = el('p', { id: 'input-feedback', hidden: true });
  feedback.setAttribute('role', 'alert');
  text.setAttribute('aria-describedby', feedback.id);
  const submit = button(f.submitAction === 'search' ? '搜索' : '确认', () => finish('submit'), null, 'solid');
  // Mobile keyboards may submit a form without a desktop-style Enter event.
  // No field has a name or a network form action. Only the controller
  // channel can receive text, and finish serializes the terminal action.
  const form = el('form', { className: 'stack', method: 'dialog', autocomplete: 'off' });
  form.onsubmit = (event) => {
    event.preventDefault();
    finish('submit');
  };
  submit.type = 'submit';
  // Preserve the complete local paste, including grapheme clusters, until
  // its UTF-16 length fits the current TV field.
  function validate() {
    if (rejected !== text.value) rejected = undefined;
    const problem = text.value.length > f.maxLength
      ? t('文字过长，请缩短后再发送。')
      : rejected !== undefined
      ? t('请移除网址、文件路径或敏感信息后重试。')
      : '';
    feedback.hidden = !problem;
    feedback.textContent = problem;
    text.setAttribute('aria-invalid', String(!!problem));
    submit.disabled = !!problem;
    return !problem;
  }
  function replace(field) {
    text.value = field.currentText;
    const { base, extent } = field.selection;
    text.setSelectionRange(
      Math.min(base, extent),
      Math.max(base, extent),
      base > extent ? 'backward' : 'forward',
    );
  }
  replace(f);
  function value() {
    const [a, b] = [text.selectionStart, text.selectionEnd];
    return {
      text: text.value,
      selection:
        text.selectionDirection === 'backward' ? { base: b, extent: a } : { base: a, extent: b },
    };
  }
  let snapshot = JSON.stringify(value());
  function schedule() {
    if (disposed || composing || terminal || document.activeElement !== text) return;
    if (!validate()) {
      clearTimeout(timer);
      pending = null;
      snapshot = null;
      return;
    }
    const next = value();
    if (snapshot === JSON.stringify(next)) return;
    snapshot = JSON.stringify(next);
    pending = next;
    clearTimeout(timer);
    timer = setTimeout(flush, 110);
  }
  async function flush() {
    if (disposed || busy || composing || (!pending && !terminal)) return;
    if (document.hidden && !terminal) return;
    const command = terminal || 'edit',
      data = command === 'cancel' ? {} : pending;
    busy = true;
    pending = null;
    let result;
    try {
      result = await channel.send('input.' + command, { inputSessionId: id, revision, ...data });
    } catch (e) {
      if (disposed) return;
      busy = false;
      const current = inputState();
      if (!online() || current?.inputSessionId !== id || current.owner === 'other') {
        close();
        return;
      }
      revision = Math.max(revision, current.revision);
      // A rejected edit does not release the lease. Keep the same field
      // editable, or finish a cancellation queued behind the failed edit.
      if (terminal === 'cancel' && command === 'edit') return flush();
      snapshot = null;
      if (command !== 'cancel' && e.code === 'invalid' && data.text === text.value) {
        rejected = data.text;
        pending = terminal = null;
      } else if (command !== 'edit') {
        terminal = null;
      }
      if (!terminal) text.readOnly = false;
      if (!composing && validate() && !pending) toast(error(e.code));
      if (pending || terminal) flush();
      return;
    }
    if (disposed) return;
    busy = false;
    if (!result || command !== 'edit') {
      close();
      return;
    }
    revision = result.revision;
    flush();
  }
  function finish(command) {
    if (terminal || (command === 'submit' && (composing || !validate()))) return;
    clearTimeout(timer);
    composing = false;
    terminal = command;
    pending = value();
    text.readOnly = true;
    flush();
  }
  text.addEventListener('compositionstart', () => {
    composing = true;
    clearTimeout(timer);
  });
  text.addEventListener('compositionend', () => {
    composing = false;
    schedule();
    clearTimeout(timer);
    if (pending) timer = setTimeout(flush, 110);
  });
  text.oninput = (e) => {
    if (!e.isComposing) schedule();
  };
  text.onkeydown = (e) => {
    if (e.key === 'Enter' && !e.isComposing && e.keyCode !== 229) {
      e.preventDefault();
      finish('submit');
    }
  };
  text.onbeforeinput = (e) => {
    if (!e.isComposing && !composing &&
        (e.inputType === 'insertLineBreak' || e.inputType === 'insertParagraph')) {
      e.preventDefault();
      finish('submit');
    }
  };
  text.onselect = text.onkeyup = text.onpointerup = schedule;
  document.addEventListener('selectionchange', schedule);
  form.append(
    el('p', '', channel.device?.name),
    text,
    feedback,
    row(
      button('开始输入', () => text.focus()),
      button('清空', () => {
        if (!composing) {
          text.value = '';
          text.focus();
          schedule();
        }
      }),
    ),
    row(
      button('取消', () => finish('cancel')),
      submit,
    ),
  );
  sheet('input', f.label, form);
  editor = {
    id,
    cancel: () => finish('cancel'),
    leave() {
      if (busy || inputState()?.owner === 'mine') finish('cancel');
      else {
        seenInput = undefined;
        close();
      }
    },
    visibility(hidden) {
      clearTimeout(releaseTimer);
      if (hidden) {
        clearTimeout(timer);
        // Brief app switches for copy/paste should preserve the draft. A
        // hidden browser must not keep another controller locked out.
        releaseTimer = setTimeout(() => {
          if (document.hidden && !disposed && inputState()?.owner === 'mine') finish('cancel');
        }, 30000);
      } else if (pending && !terminal) {
        flush();
      }
    },
    dispose() {
      disposed = true;
      clearTimeout(timer);
      clearTimeout(releaseTimer);
      document.removeEventListener('selectionchange', schedule);
    },
    update(field) {
      if (field?.inputSessionId !== id || field.owner === 'other') {
        close();
        return;
      }
      if (field.revision <= revision) return;
      if (field.owner !== 'mine') {
        close();
        toast(error('conflict'));
        return;
      }
      if (!busy && !pending && !composing && !terminal) {
        replace(field);
        revision = field.revision;
        snapshot = JSON.stringify(value());
      }
    },
  };
  text.focus();
}

const tabs = { remote: '遥控器', playing: '正在播放', queue: '播放队列' };
const statuses = {
  disconnected: '已断开连接',
  pairing: '正在配对',
  connecting: '正在连接',
  awaitingApproval: '等待电视确认',
  suspended: '连接已暂停',
  reconnecting: '正在重新连接',
  unauthorized: '未授权',
  incompatible: '版本不兼容',
  error: '连接失败',
};
let lastTab,
  queueScroll = 0,
  access = '';
function render() {
  if (!online()) {
    activeRange?.cancel();
    queueEditing = false;
    resetQueue();
    if (dialog.open) close();
    stopGesture();
    queueDrag?.();
    seek = null;
    signature = seenInput = previousId = undefined;
    const retry = ['suspended', 'disconnected', 'error'].includes(channel.status) && channel.device;
    main.replaceChildren(
      el(
        'article',
        '',
        icon('tv'),
        el('h1', '', t('连接电视')),
        el('p', '', channel.device?.name),
        el('h2', '', t(statuses[channel.status] || '正在连接')),
        channel.code && el('code', '', channel.code),
        channel.code && el('p', '', t('请核对电视上的配对码并确认连接')),
        channel.errorCode && el('p', '', error(channel.errorCode)),
        retry && button('重新连接', () => channel.reconnect().catch((e) => toast(error(e.code)))),
        (channel.errorCode || channel.status === 'disconnected') &&
          el('p', '', t('请重新扫描电视上的二维码')),
        el('small', '', t('请仅在可信局域网内使用。关闭网页后，电视会继续播放。')),
      ),
    );
    return;
  }
  const p = player(),
    id = p?.playbackId,
    f = inputState(),
    n = state().navigation,
    q = state().queue;
  const permissions = JSON.stringify(channel.permissions);
  if (access !== permissions) {
    activeRange?.cancel();
    if (dialog.open) close();
    access = permissions;
    seenInput = undefined;
  }
  if (!has('queueManagement') || !q?.items.some((item) => item.id !== q.currentId))
    queueEditing = false;
  const queueVersion = JSON.stringify([
    permissions,
    channel.device?.id,
    q?.revision,
    q?.currentId,
    q?.offset,
    q?.total,
  ]);
  if (queueKey?.version !== queueVersion) {
    resetQueue({ version: queueVersion });
    if (['item', 'remove', 'clear', 'mode', 'queueMenu'].includes(panel)) close();
  }
  if (previousId !== id) {
    activeRange?.cancel();
    seek = null;
    if (['more', 'audio', 'subtitle', 'rate', 'danmaku', 'info'].includes(panel)) close();
    if (id && !dialog.open && !f && !gesture && !document.hidden && tab === 'remote')
      tab = 'playing';
    previousId = id;
  }
  if (seek?.drag && (!p || !canSeek(p))) {
    activeRange?.cancel();
    seek = null;
  }
  if (gesture && (!has('navigation') || gesture.rev !== n?.revision || !n?.actions?.length ||
      (gesture.direction && !canKey(gesture.direction))))
    stopGesture();
  const sync = JSON.stringify([id, p?.positionMs, p?.rate, p?.playing, p?.buffering]);
  if (syncValue !== sync) {
    syncValue = sync;
    syncAt = performance.now();
    if (seek && !seek.drag && Math.abs(p.positionMs - seek.value) < 1500) seek = null;
  }
  if (panel === 'info') technical();
  editor?.update(f);
  if (!f || f.owner === 'other') seenInput = undefined;
  const next = JSON.stringify([
    tab,
    permissions,
    channel.device?.name,
    mode,
    skip,
    n,
    tab === 'queue' && [queueVersion, queuePage?.offset, queueEditing],
    id,
    p?.title,
    p?.subtitle,
    p?.resolution,
    p?.rates,
    p?.actions,
    p?.menus,
    p?.hasNext,
    p?.hasPrevious,
    p?.durationMs,
    p?.seekable,
    p?.playing,
    state().artwork?.data?.length,
  ]);
  if (signature !== next && !gesture && !seek?.drag) {
    const focused = document.activeElement,
      focusName = focused.getAttribute('aria-label'),
      within = main.contains(focused);
    if (lastTab === 'queue' && tab !== 'queue') queueScroll = scrollY;
    queueDrag?.();
    pauseThumbnails();
    if (tab !== 'queue') queueRequest = null;
    signature = next;
    const device = button('切换电视', settings, null, 'device');
    device.textContent = channel.device?.name || 'Jellume';
    device.setAttribute('aria-label', [device.textContent, t('已连接'), t('切换电视')].join(' · '));
    device.append(icon('down'));
    device.append(el('small', '', t('已连接')));
    const modeToggle = button(
      mode === 'touch' ? '方向键' : '触控板',
      () => {
        save('pad', (mode = mode === 'touch' ? 'directions' : 'touch'));
        render();
        main.querySelector('.glass button:last-child').focus({ preventScroll: true });
      },
      mode === 'touch' ? 'remote' : 'touch',
    );
    const tools =
      tab === 'remote'
        ? [button('键盘', has('textInput') && keyboard, 'keyboard'), modeToggle]
        : [
            tab === 'queue'
              ? button(
                  '播放模式',
                  modeChoice() && (() => sheet('mode', '播放模式', modeChoice())),
                  'repeat',
                )
              : button('切换电视', settings, 'tv'),
            button('更多操作', tab === 'playing' ? more : queueMore, 'more'),
          ];
    main.replaceChildren(
      el(
        'header',
        '',
        el('div', '', el('h1', '', t(tabs[tab])), device),
        el('div', 'glass', tools),
      ),
      tab === 'remote' ? remote(p) : tab === 'playing' ? playing(p) : queue(p),
      el(
        'nav',
        '',
        Object.entries(tabs).map(([name, label]) => {
          const b = button(label, () => switchTab(name), name, '', true);
          if (tab === name) b.setAttribute('aria-current', 'page');
          return b;
        }),
      ),
    );
    if (lastTab !== tab) {
      scrollTo(0, tab === 'queue' ? queueScroll : 0);
      lastTab = tab;
    }
    if (tab === 'queue') observeThumbnails();
    if (within && focusName)
      [...main.querySelectorAll('[aria-label]')]
        .find((e) => e.getAttribute('aria-label') === focusName && !e.disabled)
        ?.focus({ preventScroll: true });
  }
  tick();
  if (
    !document.hidden &&
    f &&
    seenInput !== f.inputSessionId &&
    f.owner !== 'other' &&
    !dialog.open
  ) {
    seenInput = f.inputSessionId;
    edit(f);
  }
}
// Keep input reachable when Safari resizes only the visual viewport.
function fitKeyboard() {
  if (panel !== 'input' || !window.visualViewport) return;
  const viewport = window.visualViewport;
  // Safari can shrink innerHeight and pan the visual viewport at the same
  // time. The layout viewport still includes the covered keyboard area.
  const layout = Math.max(innerHeight, document.documentElement.clientHeight);
  const compact = layout - viewport.height > 80 && viewport.height < 480;
  dialog.classList.toggle('compact-input', compact);
  const extra = compact ? Math.min(24, viewport.height * .08) : 0;
  dialog.style.maxHeight = Math.max(120, viewport.height - extra - 12) + 'px';
  dialog.style.bottom = Math.max(0, layout - viewport.offsetTop - viewport.height) + extra + 'px';
}
window.visualViewport?.addEventListener('resize', fitKeyboard);
window.visualViewport?.addEventListener('scroll', fitKeyboard);
document.addEventListener('visibilitychange', () => {
  activeRange?.cancel();
  stopGesture();
  queueDrag?.();
  editor?.visibility(document.hidden);
  if (panel === 'info') subscribe(!document.hidden);
  if (!document.hidden) {
    render();
    observeThumbnails();
  } else {
    pauseThumbnails();
    queueRequest = null;
    for (const b of main.querySelectorAll('.pager button[data-loading]')) b.disabled = false;
  }
});
window.addEventListener('pagehide', () => {
  activeRange?.cancel();
  pauseThumbnails();
  stopGesture();
  queueDrag?.();
  if (editor) editor.leave();
  else if (dialog.open) close();
});
async function start() {
  try {
    const result = await fetch('/strings.json', {
      credentials: 'omit',
      cache: 'no-store',
      redirect: 'error',
    });
    const { lang, text, errors: map } = await result.json();
    messages = text;
    errors = map || {};
    document.documentElement.lang = lang;
  } catch {}
  render();
  if (!ticket) return;
  try {
    const attempt = channel.pair(ticket);
    ticket = '';
    await attempt;
  } catch (e) {
    render();
    toast(error(e.code));
  }
}
start();
