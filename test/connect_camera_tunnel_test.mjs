import assert from 'node:assert/strict';
import { once } from 'node:events';
import { createServer, request } from 'node:http';
import { createRequire } from 'node:module';
import { test } from 'node:test';
import { cameraTunnel } from './support/connect_camera_tunnel.mjs';

const host = '10.0.2.16';
const authority = host + ':48001';
const origin = 'http://' + authority;
const loopback = '127.0.0.1';

// The guest authority is used only as an HTTP header. All sockets in these
// tests terminate at ephemeral local fixtures, without starting an emulator.
async function fixture(t, listener, options) {
  const server = createServer(listener);
  server.listen(0, loopback);
  await once(server, 'listening');
  t.after(() => server.close());
  const tunnel = await cameraTunnel(host, 48001, server.address().port, options);
  t.after(() => tunnel.close());
  return { server, tunnel, port: Number(new URL(tunnel.proxy.server).port) };
}

test('MobileSafari test tab forwards only its own GET and WS to this guest', async t => {
  const seen = [];
  const { server, tunnel, port } = await fixture(t, (req, res) => {
    seen.push([req.headers.host, req.headers.origin, req.url, req.headers.cookie]);
    res.end('fixture');
  }, { localPage: true });
  const local = tunnel.proxy.server;
  assert.equal(await (await fetch(local + '/connect', {
    headers: { origin: local, cookie: 'isolated-test' },
  })).text(), 'fixture');
  assert.equal((await fetch(local + '/connect', { headers: { origin } })).status, 403);
  assert.equal((await fetch(local + '/connect?value=1')).status, 403);
  assert.deepEqual(seen, [[authority, origin, '/connect', undefined]]);
  const require = createRequire(import.meta.url);
  const path = process.env.JELLUME_PLAYWRIGHT || '../tool/connect_web/node_modules/playwright';
  const { ws, wsServer } = createRequire(require.resolve(path))('playwright-core/lib/utilsBundle');
  const upstream = new wsServer({ server });
  t.after(() => upstream.close());
  const endpoint = 'ws://' + loopback + ':' + port + '/connect/ws';
  const rejected = new ws(endpoint, { origin });
  await once(rejected, 'error');
  assert.equal(upstream.clients.size, 0);
  const connected = once(upstream, 'connection');
  const browser = new ws(endpoint, { origin: local, headers: { Cookie: 'isolated-test' } });
  t.after(() => browser.terminate());
  await once(browser, 'open');
  const [socket, req] = await connected;
  assert.equal(req.headers.host, authority);
  assert.equal(req.headers.origin, origin);
  assert.equal(req.headers.cookie, undefined);
  assert.equal(req.url, '/connect/ws');
  const payload = Buffer.from([255, 0, 249, 1]);
  const received = once(browser, 'message');
  socket.send(payload);
  assert.deepEqual((await received)[0], payload);
  const closed = once(browser, 'close');
  socket.close(4410);
  assert.equal((await closed)[0], 4410);
});

test('camera test forwarding sends only known Connect resources to the fixed guest', async t => {
  const upstream = [];
  const { port } = await fixture(t, (req, res) => {
    upstream.push([req.url, req.headers.host, req.headers.origin]);
    res.writeHead(200).end();
  });
  async function get(path, hostname = authority, source = origin) {
    const call = request({
      host: loopback, port, path, agent: false,
      headers: { Host: hostname, Origin: source },
    });
    call.end();
    const [response] = await once(call, 'response');
    response.resume();
    return response.statusCode;
  }
  assert.equal(await get(origin + '/connect'), 200);
  assert.equal(await get(origin + '/connect.mjs'), 200);
  assert.equal(await get(origin + '/connect?x=1'), 403);
  assert.equal(await get(origin + '/api'), 403);
  assert.equal(await get(origin + '/connect', 'other.invalid'), 403);
  assert.equal(await get(origin + '/connect', authority, 'null'), 403);
  assert.equal(await get('http://other.invalid/connect'), 403);
  assert.deepEqual(upstream, [
    ['/connect', authority, origin], ['/connect.mjs', authority, origin],
  ]);
  await assert.rejects(cameraTunnel('127.0.0.1', 48001, port));
  await assert.rejects(cameraTunnel('192.168.1.2', 48001, port));
});

test('WebKit frame adapter preserves handshake authority and binary messages', async t => {
  const require = createRequire(import.meta.url);
  const path = process.env.JELLUME_PLAYWRIGHT || '../tool/connect_web/node_modules/playwright';
  const { ws, wsServer } = createRequire(require.resolve(path))('playwright-core/lib/utilsBundle');
  const { server, tunnel } = await fixture(t);
  const upstream = new wsServer({ server });
  t.after(() => upstream.close());
  const connected = once(upstream, 'connection');
  let route, deliver, received;
  const reply = new Promise(resolve => { received = resolve; });
  const page = {
    url: () => origin + '/connect',
    routeWebSocket: (_, handler) => { route = handler; },
  };
  await tunnel.webkitSocket(page, ws);
  let denied;
  await route({
    url: () => 'ws://other.invalid/connect/ws',
    close: ({ code }) => { denied = code; },
  });
  assert.equal(denied, 1008);
  const closed = new Promise(resolve => {
    route({
      url: () => 'ws://' + authority + '/connect/ws',
      send: received,
      close: resolve,
      onClose: () => {},
      onMessage: callback => { deliver = callback; },
    });
  });
  const [socket, req] = await connected;
  assert.equal(req.headers.host, authority);
  assert.equal(req.headers.origin, origin);
  assert.equal(req.url, '/connect/ws');
  const data = Buffer.from([0, 1, 2, 255]);
  socket.send(data);
  assert.deepEqual(await reply, data);
  const ack = once(socket, 'message');
  deliver(data);
  assert.deepEqual((await ack)[0], data);
  socket.close(4410);
  assert.equal((await closed).code, 4410);
});
