import { once } from 'node:events';
import { createServer, request } from 'node:http';
import { createConnection, isIPv4 } from 'node:net';

// Keep the browser URL, Host and WebSocket Origin exactly as displayed on
// the TV. Every outgoing socket goes to one adb-assigned loopback port.
// The browser cannot supply the upstream address or select any other port.
export async function cameraTunnel(host, port, forward, { localPage = false } = {}) {
  const validPort = n => Number.isInteger(n) && n > 1024 && n <= 65535;
  if (!isIPv4(host) || !host.startsWith('10.0.2.') ||
      !validPort(port) || !validPort(forward)) throw Error();
  const authority = host + ':' + port;
  const origin = 'http://' + authority;
  // MobileSafari cannot set an HTTP proxy for a single test tab. In that
  // case accept only our own loopback URL and translate its authority for
  // the fixed guest. The app and the browser still own every WS frame.
  const incoming = () => localPage ? '127.0.0.1:' + server.address().port : authority;
  const resources = new Set([
    '/connect', '/connect.css', '/connected.webp', '/connect.mjs', '/connect-channel.mjs',
    '/connect-crypto.mjs', '/cipher.mjs', '/strings.json', '/favicon.ico',
  ]);
  const destination = { host: '127.0.0.1', port: forward };
  const clients = new Set();
  const sockets = new Set();
  const server = createServer({ maxHeaderSize: 16384 }, (req, res) => {
    const source = 'http://' + incoming();
    const path = !localPage && req.url.startsWith(source + '/') ? req.url.slice(source.length) : req.url;
    if (req.headers.host !== incoming() || req.method !== 'GET' || !resources.has(path) ||
        (req.headers.origin && req.headers.origin !== source) ||
        req.headers['content-length'] || req.headers['transfer-encoding']) {
      res.writeHead(403).end();
      return;
    }
    const headers = { ...req.headers, host: authority, connection: 'close' };
    if (headers.origin) headers.origin = origin;
    delete headers.cookie;
    delete headers.authorization;
    delete headers.referer;
    delete headers['proxy-connection'];
    delete headers['proxy-authorization'];
    const upstream = request({ ...destination, path, headers, agent: false }, response => {
      res.writeHead(response.statusCode, response.headers);
      response.on('error', () => res.destroy()).pipe(res);
    });
    upstream.on('error', () => res.destroy());
    res.once('close', () => upstream.destroy());
    upstream.setTimeout(15000, () => upstream.destroy());
    upstream.end();
  });
  server.maxConnections = 16;
  server.on('connection', client => {
    if (client.remoteAddress !== '127.0.0.1') return client.destroy();
    clients.add(client);
    client.on('error', () => client.destroy()).on('close', () => clients.delete(client));
  });

  function upgrade(req, client, head) {
    const connect = req.method === 'CONNECT';
    const path = '/connect/ws';
    if (req.headers.host !== incoming() || (localPage && (connect || req.url !== path)) ||
        (connect ? req.url !== authority :
          req.method !== 'GET' || req.headers.origin !== 'http://' + incoming() ||
          ![path, origin + path, 'ws://' + authority + path].includes(req.url))) {
      client.destroy();
      return;
    }
    const upstream = createConnection(destination);
    client.on('close', () => upstream.destroy()).setTimeout(120000, () => client.destroy());
    upstream.on('error', () => client.destroy()).on('connect', () => {
      if (connect) {
        client.write('HTTP/1.1 200 Connection Established\r\n\r\n');
      } else {
        // Some engines send an absolute-form Upgrade instead of CONNECT.
        const lines = ['GET ' + path + ' HTTP/1.1', 'Host: ' + authority, 'Origin: ' + origin];
        for (let i = 0; i < req.rawHeaders.length; i += 2) {
          const name = req.rawHeaders[i];
          if (!/^proxy-|^(?:host|origin|cookie|authorization|referer)$/i.test(name)) {
            lines.push(name + ': ' + req.rawHeaders[i + 1]);
          }
        }
        upstream.write(lines.join('\r\n') + '\r\n\r\n');
      }
      if (head.length) upstream.write(head);
      client.pipe(upstream).pipe(client);
    });
  }
  server.on('connect', upgrade).on('upgrade', upgrade);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return {
    proxy: { server: 'http://127.0.0.1:' + server.address().port },
    // macOS WebKit bypasses the browser proxy for WebSockets. Route the
    // encrypted frames through Playwright's bundled ws client, pinned to the
    // same adb port as HTTP. The browser still runs the production channel.
    async webkitSocket(page, WebSocketClient) {
      await page.routeWebSocket('**/*', route => {
        if (route.url() !== 'ws://' + authority + '/connect/ws' ||
            new URL(page.url()).origin !== origin || sockets.size) {
          return route.close({ code: 1008 });
        }
        const upstream = new WebSocketClient('ws://127.0.0.1:' + forward + '/connect/ws', {
          origin, headers: { Host: authority }, followRedirects: false,
          perMessageDeflate: false, handshakeTimeout: 8000, maxPayload: 512 * 1024,
        });
        sockets.add(upstream);
        upstream.on('message', (bytes, binary) => route.send(binary ? bytes : bytes.toString('utf8')));
        upstream.on('error', () => upstream.terminate());
        upstream.on('close', code => {
          sockets.delete(upstream);
          void route.close({ code });
        });
        route.onMessage(message => {
          if (upstream.readyState === WebSocketClient.OPEN) upstream.send(message);
          else upstream.terminate();
        });
        route.onClose(code => {
          if (code === 1000 || (code >= 3000 && code <= 4999)) upstream.close(code);
          else upstream.terminate();
        });
      });
    },
    close() {
      server.close();
      for (const socket of sockets) socket.terminate();
      for (const socket of clients) socket.destroy();
    },
  };
}
