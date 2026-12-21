import test from 'node:test';
import assert from 'node:assert/strict';
import {
  mkdtempSync,
  mkdirSync,
  readFileSync,
  writeFileSync,
  appendFileSync,
  rmSync,
  statSync,
  existsSync,
} from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import { startBridge } from '../src/server.mjs';

function childJson(t, script, input, runtime) {
  const child = spawn(
    process.execPath,
    [fileURLToPath(new URL('../../../' + script, import.meta.url))],
    {
      env: { ...process.env, AGY_REMOTE_RUNTIME_PATH: runtime, AGY_REMOTE_HOOK_TIMEOUT_MS: '4000' },
      stdio: ['pipe', 'pipe', 'pipe'],
    }
  );
  t.after(() => child.kill());
  let out = '',
    err = '';
  child.stdout.on('data', (b) => (out += b));
  child.stderr.on('data', (b) => (err += b));
  const done = once(child, 'close').then(([code]) => {
    assert.equal(code, 0, err);
    return JSON.parse(out);
  });
  child.stdin.end(JSON.stringify(input) + '\n');
  return done;
}
function client(t, url, protocols) {
  const ws = new WebSocket(url, protocols);
  const inbox = [];
  let seq = 0;
  ws.addEventListener('message', (event) => {
    const m = JSON.parse(event.data);
    assert.ok(Number.isInteger(m.seq) && m.seq > seq);
    assert.ok(Number.isFinite(Date.parse(m.timestamp)));
    seq = m.seq;
    inbox.push(m);
  });
  t.after(() => ws.close());
  return {
    ws,
    send: (type, payload) => ws.send(JSON.stringify({ type, payload })),
    async next(type) {
      const deadline = Date.now() + 3000;
      do {
        const i = inbox.findIndex((m) => m.type === type);
        if (i >= 0) return inbox.splice(i, 1)[0].payload;
        await delay(5);
      } while (Date.now() < deadline);
      assert.fail('Missing ' + type + '; queued ' + inbox.map((m) => m.type));
    },
    inbox,
  };
}
test(
  'live bridge, Node WebSocket, spawned hooks and MCP, concurrent REST decisions, and revocation',
  { timeout: 15000 },
  async (t) => {
    const dataDir = mkdtempSync(join(tmpdir(), 'agy-live-')),
      brainDir = join(dataDir, 'brain');
    t.after(() => rmSync(dataDir, { force: true, recursive: true }));
    const logDir = join(brainDir, 'conv', '.system_generated', 'logs');
    mkdirSync(logDir, { recursive: true });
    const transcript = join(logDir, 'transcript.jsonl');
    writeFileSync(transcript, '{"id":"one","role":"user","text":"first"}\n');
    const bridge = await startBridge({
      dataDir,
      brainDir,
      hostConfigPath: join(dataDir, 'host-config.json'),
      runtimePath: join(dataDir, 'runtime.json'),
      lsAddress: '',
      tls: false,
      tlsCertPath: null,
      tlsKeyPath: null,
      lanHost: '127.0.0.1',
      lanPort: 0,
      webUiPort: 0,
      bonjour: false,
      exec: async () => ({ stdout: '{"conversationId":"new"}' }),
    });
    t.after(() => bridge.close());
    const path = join(dataDir, 'runtime.json'),
      rt = JSON.parse(readFileSync(path));
    assert.equal(statSync(path).mode & 0o777, 0o600);
    assert.equal(rt.ipcHost, '127.0.0.1');
    assert.equal(new Set([rt.lanPort, rt.ipcPort, rt.webUiPort]).size, 3);
    const base = 'http://127.0.0.1:' + rt.lanPort,
      wsUrl = 'ws://127.0.0.1:' + rt.lanPort + '/ws';
    let token;
    async function api(route, method = 'GET', body, auth = token) {
      const headers = { 'content-type': 'application/json' };
      if (auth) headers.authorization = 'Bearer ' + auth;
      const r = await fetch(base + '/api/v1/' + route, {
        method,
        headers,
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(3500),
      });
      return { status: r.status, data: await r.json() };
    }
    const health = await api('health');
    assert.equal(health.data.protocolVersion, 1);
    assert.equal(health.data.pairingActive, false);
    assert.equal((await api('status')).data.error.code, 'UNAUTHORIZED');
    const aux = await fetch('http://127.0.0.1:' + rt.webUiPort + '/');
    assert.match(await aux.text(), /\/ui\/app.js/);
    const ipc = await fetch('http://127.0.0.1:' + rt.ipcPort + '/internal/hooks/stop', {
      method: 'POST',
      body: '{}',
    });
    assert.equal(ipc.status, 401);
    assert.equal(
      (await fetch(base + '/internal/hooks/stop', { method: 'POST', body: '{}' })).status,
      404
    );
    const overview = (await api('local/overview')).data;
    const admin = client(t, wsUrl + '?ticket=' + overview.wsTicket);
    await admin.next('snapshot');
    const pairing = (await api('local/pairing/start', 'POST', {})).data;
    const paired = (
      await api('pair', 'POST', {
        pairCode: pairing.code,
        deviceName: 'Phone',
        deviceType: 'ios',
        devicePublicId: 'test',
      })
    ).data;
    token = paired.deviceToken;
    const ticket = (await api('ws-ticket', 'POST', {})).data.ticket;
    const phone = client(t, wsUrl, ['agyremote.v1', 'agyremote.ticket.' + ticket]);
    const snapshot = await phone.next('snapshot');
    assert.equal(phone.ws.protocol, 'agyremote.v1');
    assert.equal(snapshot.connectedDevices[0].deviceId, paired.deviceId);
    assert.deepEqual(snapshot.pendingApprovals, []);
    const peer = [...bridge.peers].find((p) => p.identity.deviceId === paired.deviceId);
    peer.heartbeat(); // Native WebSocket must answer a masked wire-level pong.
    const pongDeadline = Date.now() + 1000;
    while (!peer.alive && Date.now() < pongDeadline) await delay(5);
    assert.ok(peer.alive, 'native RFC 6455 pong');
    const replay = new WebSocket(wsUrl, ['agyremote.v1', 'agyremote.ticket.' + ticket]);
    await once(replay, 'error');
    phone.send('ping', { padding: 'a'.repeat(70000) });
    assert.ok((await phone.next('pong')).serverTime);
    phone.send('subscribe', { conversationId: 'conv' });
    phone.send('ping', {});
    await phone.next('pong');
    appendFileSync(transcript, '{"id":"two","text":"second"}\n');
    const delta = await phone.next('transcript.delta');
    assert.equal(delta.items[0].id, 'two');
    assert.deepEqual(
      (await api('conversations/conv/transcript?afterEventId=one')).data.items,
      delta.items
    );
    assert.ok(!admin.inbox.some((m) => m.type === 'transcript.delta'));
    phone.send('unsubscribe', { conversationId: 'conv' });
    phone.send('ping', {});
    await phone.next('pong');
    appendFileSync(transcript, '{"id":"three","text":"third"}\n');
    const hook = {
      conversationId: 'conv',
      toolCall: { name: 'run_command', args: { command: 'npm test' } },
    };
    const pre = () => childJson(t, 'hooks/pre-tool-use.mjs', hook, path);
    for (const decision of ['allow', 'deny']) {
      const waiting = pre(),
        approval = await phone.next('approval.requested');
      phone.send('approval.decide', { id: approval.id, decision });
      assert.equal((await waiting).decision, decision);
      assert.equal((await phone.next('approval.resolved')).decision, decision);
    }
    const waiting = pre(),
      a = await phone.next('approval.requested');
    const decisions = await Promise.all(
      ['allow', 'deny'].map((decision) => api('approvals/' + a.id + '/decision', 'POST', { decision }))
    );
    assert.deepEqual(decisions.map((r) => r.status).sort(), [200, 409]);
    assert.equal(decisions.find((r) => r.status === 409).data.error.code, 'APPROVAL_ALREADY_RESOLVED');
    assert.equal(
      (await waiting).decision,
      decisions.find((r) => r.status === 200).data.approval.decision
    );
    assert.equal((await api('approvals?status=recent')).data.approvals.length, 3);
    const deferred = pre();
    await phone.next('approval.requested');
    assert.equal((await api('local/mode', 'PUT', { mode: 'desk' })).data.deferredCount, 1);
    assert.equal((await deferred).decision, 'ask');
    assert.equal((await pre()).decision, 'ask');
    await api('mode', 'PUT', { mode: 'remote' });
    assert.deepEqual(await childJson(t, 'hooks/post-tool-use.mjs', hook, path), {});
    assert.deepEqual(
      await childJson(
        t,
        'hooks/stop.mjs',
        { conversationId: 'conv', terminationReason: 'done', fullyIdle: true },
        path
      ),
      {}
    );
    assert.equal((await phone.next('task.stopped')).terminationReason, 'done');
    const mcp = childJson(
      t,
      'mcp/server.mjs',
      {
        jsonrpc: '2.0',
        id: 8,
        method: 'tools/call',
        params: {
          name: 'ask_remote_user',
          arguments: { question: 'Which?', options: ['A', 'B'] },
        },
      },
      path
    );
    const q = await phone.next('question.requested');
    phone.send('question.answer', { id: q.id, selectedOption: 'B' });
    assert.equal((await phone.next('question.answered')).id, q.id);
    assert.deepEqual(JSON.parse((await mcp).result.content[0].text), {
      status: 'answered',
      selectedOption: 'B',
      freeText: '',
    });
    assert.equal(
      (await api('questions/' + q.id + '/answer', 'POST', { selectedOption: 'A' })).status,
      409
    );
    assert.equal((await api('conversations', 'POST', { prompt: 'hi' })).data.conversationId, 'new');
    assert.equal((await api('conversations/conv/messages', 'POST', { text: 'hi' })).data.ok, true);
    assert.equal((await api('rules', 'PUT', { denyCommandPatterns: ['['] })).status, 400);
    assert.equal((await api('devices')).data.devices[0].online, true);
    const closed = once(phone.ws, 'close');
    assert.equal((await api('local/devices/' + paired.deviceId, 'DELETE')).data.revoked, true);
    assert.equal((await closed)[0].code, 1008);
    assert.equal((await api('status')).status, 401);
    assert.ok(!phone.inbox.some((m) => m.type === 'transcript.delta'));
    await bridge.close();
    assert.ok(!existsSync(path));
  }
);
