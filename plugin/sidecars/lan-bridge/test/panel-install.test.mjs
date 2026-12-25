import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, readdirSync, readFileSync, writeFileSync, rmSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { EventEmitter } from 'node:events';
import http from 'node:http';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { Readable } from 'node:stream';
import { openRemotePanel } from '../../../hooks/panel.mjs';
import { dispatch } from '../../../mcp/server.mjs';

const script = fileURLToPath(new URL('../../../../scripts/windows/install-panel.mjs', import.meta.url));
test('面板安装合并配置并备份，重复运行不新增备份，保留已有插件', t => {
  const home = mkdtempSync(join(tmpdir(), 'panel test '));
  t.after(() => rmSync(home, {recursive:true, force:true}));
  const dir = join(home,'.gemini','config');
  const plugin = join(dir,'plugins','antigravity-lan-remote');
  const config = join(dir,'config.json');
  const key = 'antigravity-lan-remote/lan-bridge';
  const install = () => execFileSync(process.execPath,[script,'--home',home],{stdio:'pipe'});
  mkdirSync(plugin,{recursive:true});
  const original = JSON.stringify({plugins:{other:{enabled:true}},sidecars:{[key]:{projectId:'demo'}}});
  writeFileSync(config,original);
  assert.throws(install,/Existing plugin preserved/);
  assert.equal(readFileSync(config,'utf8'), original);
  rmSync(plugin,{recursive:true});
  install();
  install();
  const data = JSON.parse(readFileSync(config));
  assert.deepEqual(data.sidecars[key],{projectId:'demo',enabled:true});
  assert.equal(data.plugins.other.enabled,true);
  const backups = readdirSync(dir).filter(s=>s.startsWith('config.json.bak.'));
  assert.equal(backups.length,1);
  assert.equal(readFileSync(join(dir,backups[0]),'utf8'),original);
  const panel = JSON.parse(readFileSync(join(plugin,'sidecars','lan-bridge','sidecar.json')));
  assert.equal(panel.has_web_ui,true);
  assert.equal(panel.command,process.execPath);
  assert.match(panel.args[0],/panel\.mjs$/);
});

test('panel and MCP expose pairing credentials only on explicit boolean opt-in', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'agy-panel-pairing-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const runtimePath = join(dir, 'runtime.json');
  writeFileSync(runtimePath, JSON.stringify({ ipcPort: 1234, ipcSecret: 'fixture', lanPort: 1235 }));
  const oldRuntimePath = process.env.AGY_REMOTE_RUNTIME_PATH;
  process.env.AGY_REMOTE_RUNTIME_PATH = runtimePath;
  t.after(() => {
    if (oldRuntimePath === undefined) delete process.env.AGY_REMOTE_RUNTIME_PATH;
    else process.env.AGY_REMOTE_RUNTIME_PATH = oldRuntimePath;
  });

  const session = {
    code: '123456',
    expiresAt: '2027-01-01T00:00:00.000Z',
    qrPayload: 'agyremote://pair?code=123456',
  };
  let starts = 0;
  t.mock.method(http, 'request', ({ method, path }, callback) => {
    let body;
    switch (method + ' ' + path) {
      case 'POST /internal/ping':
        body = { ok: true };
        break;
      case 'GET /api/v1/local/overview':
        body = { pairingSession: starts ? session : null };
        break;
      case 'POST /api/v1/local/pairing/start':
        starts++;
        body = session;
        break;
      default:
        assert.fail('Unexpected panel request ' + method + ' ' + path);
    }
    const request = new EventEmitter();
    request.end = () => {
      const response = Readable.from([JSON.stringify(body)]);
      response.statusCode = 200;
      response.on('end', () => request.emit('close'));
      callback(response);
    };
    return request;
  });

  const options = { openBrowser: false, runtimePath };
  const initial = await openRemotePanel(options);
  assert.equal(initial.pairingActive, false);
  assert.equal(initial.expiresAt, null);
  assert.equal(starts, 0);

  const started = await openRemotePanel({ ...options, startPairing: true });
  assert.equal(started.pairingActive, true);
  assert.deepEqual(started.pairing, session);
  assert.equal(starts, 1);

  function assertStatus(result) {
    assert.equal(result.ok, true);
    assert.equal(result.pairingActive, true);
    assert.equal(result.expiresAt, session.expiresAt);
    assert.equal(Object.hasOwn(result, 'pairing'), false);
    assert.equal(Object.hasOwn(result, 'qrPayload'), false);
  }
  for (const startPairing of [false, 'true']) {
    assertStatus(await openRemotePanel({ ...options, startPairing }));
  }
  assert.equal(starts, 1);

  const call = (startPairing) => dispatch({
    method: 'tools/call',
    params: { name: 'open_remote_panel', arguments: { openBrowser: false, startPairing } },
  });
  for (const startPairing of [undefined, false, 'true', 1]) {
    const result = await call(startPairing);
    assertStatus(result.structuredContent);
    assertStatus(JSON.parse(result.content[0].text));
  }
  assert.equal(starts, 1);
  const result = await call(true);
  assert.deepEqual(result.structuredContent.pairing, session);
  assert.equal(starts, 2);
});
