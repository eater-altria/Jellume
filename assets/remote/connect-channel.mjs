import { gcm } from './cipher.mjs';
import { hkdf, sha256 } from './connect-crypto.mjs';

// LAN HTTP origins may not expose crypto.subtle. All primitives except the
// browser CSPRNG are bundled, as in the independently paired setup channel.
const version = 1, limit = 24 * 1024, responseLimit = 512 * 1024;
const random = n => crypto.getRandomValues(new Uint8Array(n));
const utf8 = new TextEncoder(), decoder = new TextDecoder('utf-8', { fatal: true });
const encode = bytes => btoa(String.fromCharCode(...bytes))
  .replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
const failure = code => Object.assign(new Error(code), {code});
const check = (ok, code = 'invalid') => { if (!ok) throw failure(code); };
const record = o => !!o && typeof o === 'object' && !Array.isArray(o);
function decode(text, length) {
  check(typeof text === 'string' && text.length === Math.ceil(length * 4 / 3) && /^[\w-]+$/.test(text));
  const bytes = Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), c => c.charCodeAt(0));
  check(bytes.length === length && encode(bytes) === text);
  return bytes;
}
function counter(seq) {
  check(seq < 2 ** 32, 'expired');
  const nonce = new Uint8Array(12);
  new DataView(nonce.buffer).setUint32(8, seq);
  return nonce;
}

class Cipher {
  outgoing = 0;
  incoming = 0;
  constructor(secret, sessionId, clientNonce, hostId, deviceId) {
    this.id = sessionId;
    const keys = hkdf(sha256, secret, new Uint8Array([
      ...decode(sessionId, 24), ...decode(clientNonce, 24),
    ]), utf8.encode('Jellume Connect/1/' + hostId + '/' + deviceId), 68);
    this.send = keys.slice(0, 32);
    this.receive = keys.slice(32, 64);
    this.code = String(new DataView(keys.buffer, keys.byteOffset).getUint32(64) % 1000000).padStart(6, '0');
    keys.fill(0);
  }
  seal(message) {
    const sequence = this.outgoing;
    const clear = utf8.encode(JSON.stringify({...message, protocolVersion: version,
      sequence, sessionId: this.id, timestamp: Date.now()}));
    try {
      check(clear.length + 16 <= limit);
      return gcm(this.send, counter(this.outgoing++), new Uint8Array([version, 0])).encrypt(clear);
    } finally {
      clear.fill(0);
    }
  }
  open(data) {
    check(data instanceof ArrayBuffer && data.byteLength > 16 && data.byteLength <= responseLimit);
    const clear = gcm(this.receive, counter(this.incoming), new Uint8Array([version, 1]))
      .decrypt(new Uint8Array(data));
    try {
      const p = JSON.parse(decoder.decode(clear));
      check(record(p) && p.protocolVersion === version && p.sessionId === this.id &&
        p.sequence === this.incoming++ && Number.isSafeInteger(p.timestamp) && record(p.payload));
      return p;
    } finally {
      clear.fill(0);
    }
  }
  destroy() {
    this.send.fill(0);
    this.receive.fill(0);
  }
}

const reasons = {4401:'unauthorized',4403:'denied',4404:'expired',4406:'incompatible',
  4410:'disconnected',4412:'busy',4422:'invalid',4429:'rateLimited',4450:'storage'};
const capabilities = ['navigation','textInput','playbackControl','playbackInfo','queueManagement'];
const timeout = action => action === 'navigation.key' ? 2000 : action.startsWith('input.') ? 6000 :
  ['playback.previous','playback.next','queue.play'].includes(action) ? 120000 : 25000;

function patch(state, diff) {
  const next = {...state};
  for (const [key, fields] of Object.entries(diff)) {
    check(['navigation','input','playback','queue','artwork','technical'].includes(key));
    if (fields === null) { delete next[key]; continue; }
    check(record(fields));
    const values = {...next[key], ...fields};
    for (const k of Object.keys(values)) if (values[k] === null) delete values[k];
    next[key] = values;
  }
  return next;
}

export class ConnectChannel {
  status = 'disconnected';
  device = null;
  permissions = [];
  state = {};
  code = null;
  errorCode = null;
  #cipher;
  #secret;
  #deviceId;
  #hostId;
  #socket;
  #opening;
  #revision = 0;
  #approved = false;
  #pending = new Map();
  #timer;
  #heartbeat;
  #lastReply = 0;
  #retry = 0;
  #notify;
  #create;
  constructor({onChange, createSocket = url => new WebSocket(url)}) {
    this.#notify = onChange;
    this.#create = createSocket;
  }

  #status(value, error = null) {
    this.status = value;
    this.errorCode = error;
    this.#notify();
  }

  async pair(fragment) {
    await this.disconnect();
    try {
      this.#secret = decode(fragment, 32);
    } catch (_) {
      this.#status('error', 'invalid');
      throw failure('invalid');
    }
    return this.#start();
  }

  async reconnect() {
    check(this.#deviceId && this.#secret, 'expired');
    if (this.status === 'connected' || this.#opening) return;
    return this.#start();
  }

  #start() {
    clearTimeout(this.#timer);
    this.#revision = 0;
    this.#approved = false;
    this.#status(this.#deviceId ? 'reconnecting' : 'pairing');
    return new Promise((resolve, reject) => {
      this.#opening = {resolve, reject};
      try {
        const socket = this.#socket = this.#create('ws://' + location.host + '/connect/ws');
        socket.binaryType = 'arraybuffer';
        this.#timer = setTimeout(() => this.#finish('network'), 10000);
        socket.onmessage = ({data}) => {
          if (this.#socket !== socket) return;
          try { this.#receive(data); }
          catch (e) { this.#finish(e.code === 'incompatible' ? e.code : 'invalid'); }
        };
        socket.onclose = ({code}) => {
          if (this.#socket === socket) this.#finish(reasons[code] || 'network');
        };
        socket.onerror = () => {}; // close follows error; don't print URLs.
      } catch (_) { this.#finish('network'); }
    });
  }

  #receive(data) {
    if (!this.#cipher) {
      check(typeof data === 'string' && data.length < 4096);
      const hello = JSON.parse(data);
      check(hello.messageType === 'challenge' && hello.protocolVersion === version, 'incompatible');
      decode(hello.hostId, 16);
      check(!this.#hostId || hello.hostId === this.#hostId);
      this.#hostId = hello.hostId;
      const clientNonce = encode(random(24)), deviceId = this.#deviceId || 'pair';
      const cipher = this.#cipher = new Cipher(this.#secret, hello.sessionId, clientNonce, hello.hostId, deviceId);
      const proof = cipher.seal({messageType:'hello', payload:{
        type:'browser', name:'Web', code:cipher.code, capabilities,
      }});
      this.#socket.send(JSON.stringify({messageType:'authenticate',protocolVersion:version,
        deviceId,clientNonce,proof:encode(proof)}));
      return;
    }

    const packet = this.#cipher.open(data), p = packet.payload;
    this.#lastReply = performance.now();
    switch (packet.messageType) {
      case 'waiting':
        check(this.status === 'pairing');
        this.code = this.#cipher.code;
        clearTimeout(this.#timer);
        this.#timer = setTimeout(() => this.#finish('expired'), 185000);
        this.#status('awaitingApproval');
        break;
      case 'approved':
        check(!this.#approved && this.#opening && p.host?.id === this.#hostId && !p.remembered);
        this.#approved = true;
        decode(p.deviceId, 16);
        if (!this.#deviceId) {
          const next = decode(p.credential, 32);
          this.#secret.fill(0);
          this.#secret = next;
          this.#deviceId = p.deviceId;
        } else check(this.#deviceId === p.deviceId);
        this.device = p.host;
        this.code = null;
        this.#transmit({messageType:'ready', payload:{}});
        break;
      case 'snapshot':
        check(this.#approved && this.#deviceId && packet.host?.id === this.#hostId &&
          packet.stateRevision === this.#revision + 1);
        this.#revision = packet.stateRevision;
        this.permissions = capabilities.filter(item => packet.permissions.includes(item));
        this.state = patch({}, p);
        this.device = packet.host || this.device;
        if (this.#opening) {
          this.#opening.resolve();
          this.#opening = null;
          clearTimeout(this.#timer);
          this.#retry = 0;
          this.#heartbeat = setInterval(() => {
            if (performance.now() - this.#lastReply > 35000) return this.#finish('network');
            try { this.#transmit({messageType:'ping',payload:{}}); }
            catch (_) { this.#finish('network'); }
          }, 15000);
        }
        this.#status('connected');
        break;
      case 'event':
        check(this.status === 'connected' && packet.stateRevision === this.#revision + 1);
        this.#revision = packet.stateRevision;
        this.state = patch(this.state, p);
        this.#notify();
        break;
      case 'result': {
        const pending = this.#pending.get(packet.requestId);
        if (!pending) break;
        clearTimeout(pending.timer);
        this.#pending.delete(packet.requestId);
        if (packet.errorCode) pending.reject(failure(packet.errorCode));
        else pending.resolve(p);
        break;
      }
      case 'pong': break;
      default: throw failure('invalid');
    }
  }

  #transmit(message) {
    check(this.#socket?.readyState === 1, 'disconnected');
    check(this.#socket.bufferedAmount < 65536, 'busy');
    this.#socket.send(this.#cipher.seal(message));
  }

  async send(action, payload = {}) {
    check(this.status === 'connected', 'disconnected');
    check(this.#pending.size < 12, 'busy');
    const requestId = encode(random(16));
    this.#transmit({messageType:'command', requestId, action, payload, stateRevision:this.#revision});
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.#pending.delete(requestId);
        try { this.#transmit({messageType:'cancel',requestId,payload:{}}); } catch (_) {}
        reject(failure('timeout'));
      }, timeout(action));
      this.#pending.set(requestId, {resolve,reject,timer});
    });
  }

  #finish(code) {
    const socket = this.#socket;
    this.#socket = null;
    if (socket && socket.readyState < 2) socket.close(code === 'disconnected' ? 4410 : 1000);
    clearTimeout(this.#timer);
    clearInterval(this.#heartbeat);
    this.#cipher?.destroy();
    this.#cipher = null;
    this.code = null;
    this.#opening?.reject(failure(code));
    this.#opening = null;
    for (const p of this.#pending.values()) {
      clearTimeout(p.timer);
      p.reject(failure('disconnected'));
    }
    this.#pending.clear();
    this.state = {};
    this.permissions = [];
    if (this.#deviceId && (code === 'network' || code === 'busy')) {
      if (this.#retry < 7) {
        const delay = Math.min(15000, 450 * 2 ** this.#retry++) * (.8 + Math.random() * .4);
        this.#timer = setTimeout(() => this.reconnect().catch(() => {}), delay);
        this.#status('reconnecting');
      } else this.#status('error', code);
      return;
    }
    this.#secret?.fill(0);
    this.#secret = this.#deviceId = this.#hostId = this.device = null;
    this.#retry = 0;
    if (code === 'disconnected') this.#status('disconnected');
    else if (code === 'incompatible') this.#status('incompatible', code);
    else if (['denied','unauthorized','expired'].includes(code)) this.#status('unauthorized', code);
    else this.#status('error', code);
  }

  async disconnect() {
    if (this.status === 'connected') {
      try { this.#transmit({messageType:'end',payload:{}}); } catch (_) {}
    }
    this.#finish('disconnected');
  }
}
