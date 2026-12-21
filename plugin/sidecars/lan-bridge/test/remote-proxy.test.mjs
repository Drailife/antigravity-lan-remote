import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter, once } from 'node:events';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Duplex, Readable } from 'node:stream';
import { startBridge } from '../src/server.mjs';

const secret = 'tunnel-secret-keep-private';
const origin = 'https://bridge.example';
const proxy = { 'x-remote-proxy-secret': secret };
const status = '/api/v1/status';
const health = '/api/v1/health';

function setup(t) {
  for (const key of ['AGY_REMOTE_PROXY_PORT', 'AGY_REMOTE_PROXY_HOST', 'AGY_REMOTE_PROXY_SECRET', 'AGY_REMOTE_PUBLIC_ORIGIN']) {
    const saved = process.env[key];
    delete process.env[key];
    t.after(() => {
      if (saved === undefined) delete process.env[key];
      else process.env[key] = saved;
    });
  }
  // Exercise the real server callbacks without requiring a TCP bind in the sandbox.
  let nextPort = 20000;
  t.mock.method(http.Server.prototype, 'listen', function (port, address, ready) {
    const bound = { port: port || ++nextPort, address };
    this.address = () => bound;
    ready();
    return this;
  });
  return async (options = {}, file) => {
    const dataDir = mkdtempSync(join(tmpdir(), 'agy-remote-'));
    t.after(() => rmSync(dataDir, { recursive: true, force: true }));
    if (file !== undefined)
      writeFileSync(join(dataDir, 'remote-proxy.json'), typeof file === 'string' ? file : JSON.stringify(file));
    const bridge = await startBridge({
      dataDir, brainDir: dataDir, hostConfigPath: join(dataDir, 'config.json'),
      runtimePath: join(dataDir, 'runtime.json'), lsAddress: '', bonjour: false,
      tls: false, tlsCertPath: null, tlsKeyPath: null, lanPort: 0, webUiPort: 0, ...options,
    });
    t.after(() => bridge.close());
    const server = (port) => bridge.servers.find((s) => s.address().port === port);
    const remote = server(bridge.remoteProxyPort);
    const pairCode = bridge.auth.startPairing('localhost', bridge.lanPort).code;
    const device = bridge.auth.pair({ pairCode, deviceType: 'ios', devicePublicId: 'id', deviceName: 'Phone' });
    const bearer = { authorization: 'Bearer ' + device.deviceToken };
    function request(url, headers = {}, method = 'GET', listener = remote, body) {
      const req = Readable.from(body === undefined ? [] : [Buffer.from(body)]);
      Object.assign(req, { method, url, socket: { remoteAddress: '127.0.0.1' }, headers: { host: 'localhost', ...headers } });
      const res = new EventEmitter();
      res.writeHead = (code) => { res.status = code; };
      res.end = (bytes) => { res.data = JSON.parse(bytes); };
      return listener.listeners('request')[0](req, res).then(() => {
        assert.ok(!JSON.stringify(res.data).includes(secret));
        return { status: res.status, data: res.data, read: req.readableDidRead };
      });
    }
    function upgrade(headers, url = '/ws') {
      const socket = new EventEmitter();
      let wire = '';
      socket.write = (bytes) => { wire += bytes; return true; };
      socket.end = (bytes) => { socket.write(bytes); socket.emit('close'); };
      remote.emit('upgrade', {
        method: 'GET', url, socket: { remoteAddress: '127.0.0.1' },
        headers: {
          host: 'localhost', connection: 'upgrade', upgrade: 'websocket',
          'sec-websocket-version': '13', 'sec-websocket-key': 'dGhlIHNhbXBsZSBub25jZQ==', ...headers,
        },
      }, socket, Buffer.alloc(0));
      assert.ok(!wire.includes(secret));
      return wire;
    }
    return { bridge, remote, server, bearer, device, request, upgrade };
  };
}

test('remote blocks admin, IPC, assets and pairing before reading bodies on loopback', async (t) => {
  const { request, bearer, bridge } = await setup(t)({ remoteProxyPort: 0 });
  for (const host of ['localhost', '127.0.0.1:1234', '[::1]']) {
    const headers = { ...bearer, host, 'x-forwarded-for': '127.0.0.1', 'x-forwarded-host': 'localhost',
      'x-forwarded-proto': 'https', 'x-bridge-ipc-secret': bridge.ipcSecret };
    for (const [path, method] of [
      ['/', 'GET'], ['/ui/index.html', 'GET'], ['/ui/unknown', 'GET'],
      ['/api/v1/local/overview', 'GET'], ['/api/v1/local/pairing/start', 'POST'],
      ['/api/v1/local/mode', 'PUT'], ['/internal/hooks/stop', 'POST'], ['/api/v1/pair', 'POST'],
    ]) {
      const result = await request(path, headers, method, undefined, '{');
      assert.equal(result.status, 403, path);
      assert.equal(result.data.error.code, 'FORBIDDEN_NETWORK');
      assert.equal(result.read, false);
    }
  }
});

test('remote requires a live device token even for health, and never grants admin privileges', async (t) => {
  const { request, bearer, bridge, device } = await setup(t)({ remoteProxyPort: 0 });
  for (const path of [health, status, '/api/v1/unknown']) {
    for (const headers of [{}, { authorization: 'Bearer ' + 'a'.repeat(64) }]) {
      const result = await request(path, headers);
      assert.equal(result.status, 401);
      assert.equal(result.data.error.code, 'UNAUTHORIZED');
      assert.ok(!JSON.stringify(result.data).includes(bridge.auth.bridgeId));
    }
  }
  assert.equal((await request(health, bearer)).data.bridgeId, bridge.auth.bridgeId);
  assert.equal((await request(status, bearer)).data.mode, 'remote');
  assert.equal((await request('/api/v1/overview', bearer)).status, 404);
  assert.equal((await request('/api/v1/mode', {}, 'PUT', undefined, '{')).status, 401);
  assert.equal((await request(status, { ...bearer, origin: 'http://localhost' })).status, 403);
  assert.equal((await request(status, { ...bearer, origin: '' })).status, 403);
  bridge.auth.revoke(device.deviceId);
  assert.equal((await request(health, bearer)).status, 401);
});

test('secret and exact Origin checks precede credentials for both HTTP and WS', async (t) => {
  const { request, upgrade, bearer } = await setup(t)({
    remoteProxyPort: 0, remoteProxySecret: secret, remotePublicOrigin: origin,
  });
  for (const headers of [{}, bearer, { ...bearer, 'x-remote-proxy-secret': 'wrong' },
    ...['', 'null', 'http://localhost', origin + '/', origin + '.invalid'].map((origin) => ({ ...proxy, ...bearer, origin }))]) {
    const result = await request(health, headers);
    assert.equal(result.status, 403);
    assert.equal(result.data.error.code, 'FORBIDDEN_NETWORK');
    assert.match(upgrade(headers), /^HTTP\/1.1 403 .*FORBIDDEN_NETWORK/s);
  }
  assert.equal((await request(status, proxy)).status, 401);
  assert.match(upgrade(proxy), /^HTTP\/1.1 401 /);
  for (const headers of [{ ...proxy, ...bearer }, { ...proxy, ...bearer, origin }]) {
    assert.equal((await request(status, headers)).status, 200);
    assert.match(upgrade(headers), /^HTTP\/1.1 101 .*snapshot/s);
  }
});

test('remote WS refuses query, admin and unscoped tickets, accepts one-use device protocol and Bearer', async (t) => {
  const { bridge, request, server, upgrade, bearer, device } = await setup(t)({ remoteProxyPort: 0 });
  const { data: { wsTicket } } = await request('/api/v1/local/overview', {}, 'GET', server(bridge.webUiPort));
  const { data: { ticket } } = await request('/api/v1/ws-ticket', bearer, 'POST');
  const offer = (value) => ({ 'sec-websocket-protocol': 'agyremote.v1, agyremote.ticket.' + value });
  for (const value of [wsTicket, bridge.auth.issueWsTicket({}).ticket,
    bridge.auth.issueWsTicket({ isLocalAdmin: true, deviceId: device.deviceId }).ticket]) {
    assert.match(upgrade(offer(value)), /^HTTP\/1.1 403 .*FORBIDDEN_NETWORK/s);
  }
  for (const query of ['?ticket=' + ticket, '?ticket=', '?t%69cket=' + wsTicket]) {
    assert.match(upgrade(bearer, '/ws' + query), /^HTTP\/1.1 403 .*FORBIDDEN_NETWORK/s);
  }
  assert.match(upgrade({ ...bearer, origin: 'http://localhost' }), /^HTTP\/1.1 403 /);
  assert.match(upgrade({ 'sec-websocket-protocol': 'agyremote.ticket.' + ticket }), /^HTTP\/1.1 401 /);
  assert.match(upgrade(offer(ticket)), /^HTTP\/1.1 101 .*Sec-WebSocket-Protocol: agyremote.v1\r/s);
  assert.match(upgrade(offer(ticket)), /^HTTP\/1.1 401 /);
  assert.match(upgrade(bearer), /^HTTP\/1.1 101 /);
  assert.equal(bridge.peers.size, 2);
  for (const peer of bridge.peers) assert.deepEqual(peer.identity, { deviceId: device.deviceId, isLocalAdmin: false });
});

test('file config binds loopback, reports only the assigned port and leaves LAN and aux unchanged', async (t) => {
  const { bridge, remote, request, bearer, server } = await setup(t)({}, {
    enabled: true, port: 0, secret, publicOrigin: origin,
  });
  assert.ok(bridge.remoteProxyPort > 0);
  assert.equal(remote.address().address, '127.0.0.1');
  const runtime = readFileSync(bridge.path, 'utf8');
  assert.ok(!runtime.includes(secret));
  assert.equal(JSON.parse(runtime).remoteProxyPort, bridge.remoteProxyPort);
  assert.equal((await request(health, bearer)).status, 403);
  assert.equal((await request(health, { ...proxy, ...bearer, origin })).status, 200);
  for (const port of [bridge.lanPort, bridge.webUiPort]) {
    assert.equal((await request(health, {}, 'GET', server(port))).status, 200);
    const { data } = await request('/api/v1/local/overview', {}, 'GET', server(port));
    assert.equal(data.remoteProxyPort, bridge.remoteProxyPort);
    assert.ok(!Object.hasOwn(data, 'remoteProxySecret'));
  }
});

test('options override env, defined env port suppresses file, explicit disable stays disabled', async (t) => {
  const start = setup(t);
  for (const file of [undefined, { enabled: false, port: 1234 }, { enabled: 'true', port: 0 }, { enabled: true }]) {
    const { bridge } = await start({}, file);
    assert.equal(bridge.runtime.remoteProxyPort, null);
    assert.equal(bridge.servers.length, 3);
  }
  Object.assign(process.env, { AGY_REMOTE_PROXY_HOST: '127.0.0.2', AGY_REMOTE_PROXY_PORT: '0',
    AGY_REMOTE_PROXY_SECRET: secret, AGY_REMOTE_PUBLIC_ORIGIN: origin });
  const env = await start({}, 'invalid file');
  assert.equal(env.remote.address().address, '127.0.0.2');
  assert.equal((await env.request(status, env.bearer)).status, 403);
  assert.equal((await env.request(status, { ...proxy, ...env.bearer, origin })).status, 200);
  const explicit = await start({ remoteProxyPort: 65535 }, 'invalid file');
  assert.deepEqual(explicit.remote.address(), { address: '127.0.0.1', port: 65535 });
  assert.equal((await explicit.request(status, explicit.bearer)).status, 200);
  for (const remoteProxyPort of ['', null])
    assert.equal((await start({ remoteProxyPort })).bridge.remoteProxyPort, null);
  process.env.AGY_REMOTE_PROXY_PORT = '';
  assert.equal((await start({}, 'invalid file')).bridge.remoteProxyPort, null);
});

test('invalid enabled ports fail startup without silently binding another port', async (t) => {
  const start = setup(t);
  for (const port of [-1, 65536, 1.5, Number.MAX_SAFE_INTEGER + 1, '123']) {
    await assert.rejects(start({ remoteProxyPort: port }), /port/i);
    await assert.rejects(start({}, { enabled: true, port }), /port/i);
  }
  for (const value of ['-1', '65536', '1.2', '1x', ' ']) {
    process.env.AGY_REMOTE_PROXY_PORT = value;
    await assert.rejects(start(), /port/i);
  }
});

test('malformed remote config cannot leak secret fragments in the startup error', async (t) => {
  await assert.rejects(setup(t)({}, '{"secret":privateKey}'), (error) => {
    assert.doesNotMatch(error.message, /private/);
    assert.match(error.message, /remote-proxy.json/);
    return true;
  });
});

test('HTTP parser dispatches proxy requests and upgrades to the isolated listener', { timeout: 3000 }, async (t) => {
  const { remote, bearer } = await setup(t)({ remoteProxyPort: 0, remoteProxySecret: secret });
  async function exchange(path, headers) {
    let output = '';
    const socket = new Duplex({
      read() {},
      write(bytes, encoding, done) { output += bytes; done(); },
    });
    socket.remoteAddress = '127.0.0.1';
    const finished = once(socket, 'finish');
    remote.emit('connection', socket);
    socket.push(Buffer.from([
      'GET ' + path + ' HTTP/1.1', 'Host: localhost', 'Authorization: ' + bearer.authorization,
      'X-Remote-Proxy-Secret: ' + secret, ...headers, '', '',
    ].join('\r\n')));
    await finished;
    socket.destroy();
    assert.ok(!output.includes(secret));
    return output;
  }
  assert.match(await exchange(status, ['Connection: close']), /^HTTP\/1.1 200 .*onlineDeviceCount/s);
  assert.match(await exchange('/api/v1/local/overview', ['Connection: close']), /^HTTP\/1.1 403 .*FORBIDDEN_NETWORK/s);
  assert.match(await exchange('/ws?ticket=blocked', [
    'Connection: Upgrade', 'Upgrade: websocket', 'Sec-WebSocket-Version: 13',
    'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==',
  ]), /^HTTP\/1.1 403 .*FORBIDDEN_NETWORK/s);
});
