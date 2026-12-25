import test from 'node:test';
import assert from 'node:assert/strict';
import { Readable } from 'node:stream';
import { EventEmitter, once } from 'node:events';
import { appendFileSync, mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { setImmediate as nextTurn } from 'node:timers/promises';
import { Bridge, checkAccess } from '../src/server.mjs';

test('network checks trust the socket address, restrict local administration host, and reject cross-origin writes', () => {
  const req = (ip, host, extra = {}) => ({
    socket: { remoteAddress: ip },
    headers: { host, ...extra },
  });
  const local = req('::ffff:127.0.0.1', '127.0.0.1:8080', { origin: 'http://127.0.0.1:8080' });
  checkAccess(local, true, false);
  checkAccess(
    req('127.0.0.1', '127.0.0.1:52236', {
      origin: 'plugin://antigravity-lan-remote--lan-bridge-52236',
      'sec-fetch-site': 'cross-site',
    }),
    true,
    false
  );
  const forbidden = { status: 403, code: 'FORBIDDEN_NETWORK' };
  for (const unsafe of [
    req('10.1.2.3', 'localhost', { 'x-forwarded-for': '127.0.0.1' }),
    req('127.0.0.1', 'untrusted.example'),
    req('127.0.0.1', 'localhost', { origin: 'http://untrusted.example' }),
    req('127.0.0.1', '127.0.0.1:52236', { origin: 'plugin://other-plugin--panel-52236' }),
    req('10.1.2.3', '10.1.2.3:18765', { origin: 'plugin://antigravity-lan-remote--lan-bridge-52236' }),
    req('127.0.0.2', 'localhost'),
  ])
    assert.throws(() => checkAccess(unsafe, true, false), forbidden);
  assert.throws(() => checkAccess(req('8.8.8.8', 'localhost'), false, false), forbidden);
  checkAccess(req('8.8.8.8', 'lan'), false, true);
  assert.throws(() => checkAccess(req('8.8.8.8', 'localhost'), true, true), forbidden);
});

function harness(t, options = {}) {
  const dataDir = mkdtempSync(join(tmpdir(), 'agy-router-'));
  const bridge = new Bridge({
    dataDir,
    brainDir: dataDir,
    hostConfigPath: join(dataDir, 'host-config.json'),
    bonjour: false,
    lsAddress: '',
    ...options,
  });
  bridge.lanPort = 1234;
  t.after(async () => {
    await bridge.close();
    rmSync(dataDir, { recursive: true, force: true });
  });
  async function request(
    url,
    { method = 'GET', body, headers = {}, ip = '127.0.0.1', internal = false } = {}
  ) {
    const req = Readable.from(body === undefined ? [] : [Buffer.from(body)]);
    Object.assign(req, {
      method,
      url,
      headers: { host: '127.0.0.1:1234', ...headers },
      socket: { remoteAddress: ip },
    });
    const res = new EventEmitter();
    let status, data;
    res.writeHead = (code) => {
      status = code;
    };
    res.end = (bytes) => {
      data = bytes ? JSON.parse(bytes) : undefined;
      res.emit('close');
    };
    await bridge.handle(req, res, internal);
    return { status, data };
  }
  function postIPC(path, input) {
    return request('/internal/' + path, {
      method: 'POST',
      internal: true,
      headers: { 'x-bridge-ipc-secret': bridge.ipcSecret },
      body: JSON.stringify(input),
    });
  }
  return { request, postIPC, bridge, dataDir };
}
test('HTTP and IPC routers enforce credentials before dispatch, return error envelopes, and consume pairing sessions', async (t) => {
  const { request, bridge } = harness(t);
  const overview = await request('/api/v1/local/overview');
  for (const key of [
    'wsTicket',
    'remoteMode',
    'port',
    'hostName',
    'lanAddresses',
    'tailscaleAddresses',
    'pairingSession',
    'rules',
    'notifications',
    'devices',
    'conversations',
    'pendingApprovals',
    'pendingQuestions',
  ])
    assert.ok(Object.hasOwn(overview.data, key), key);
  const remote = { ip: '10.0.0.2' };
  assert.equal((await request('/api/v1/local/overview', remote)).status, 403);
  const unauthorized = await request('/api/v1/approvals/missing/decision', {
    ...remote,
    method: 'POST',
    body: '{}',
  });
  assert.equal(unauthorized.status, 401);
  assert.deepEqual(unauthorized.data.error.details, {});
  assert.equal((await request('/api/v1/health', { ip: '203.0.113.4' })).status, 403);
  assert.equal((await request('/internal/hooks/stop', { method: 'POST', body: '{}' })).status, 404);
  const ipc = { method: 'POST', internal: true, headers: { 'x-bridge-ipc-secret': bridge.ipcSecret } };
  assert.equal((await request('/internal/hooks/stop', { ...ipc, headers: {} })).status, 401);
  assert.equal((await request('/internal/hooks/stop', { ...ipc, ...remote })).status, 403);
  assert.equal((await request('/internal/hooks/pre-tool-use', { ...ipc, body: '{' })).status, 400);
  assert.equal(
    (await request('/internal/hooks/pre-tool-use', { ...ipc, body: '{}' })).data.decision,
    'ask'
  );
  for (const kind of ['cancel', 'consume']) {
    const session = await request('/api/v1/local/pairing/start', { method: 'POST' });
    const pair = () =>
      request('/api/v1/pair', {
        ...remote,
        method: 'POST',
        body: JSON.stringify({
          pairCode: session.data.code,
          deviceType: 'web',
          devicePublicId: 'browser',
          deviceName: 'Web',
        }),
      });
    if (kind === 'cancel') await request('/api/v1/local/pairing/cancel', { method: 'POST' });
    else {
      const { data } = await pair();
      const headers = { authorization: 'Bearer ' + data.deviceToken };
      assert.equal((await request('/api/v1/status', { headers })).data.mode, 'remote');
      assert.equal((await request('/api/v1/devices', { headers })).data.devices[0].online, false);
      assert.equal(
        (await request('/api/v1/conversations/unknown/transcript', { headers })).status,
        404
      );
      assert.equal(
        (await request('/api/v1/questions/unknown/answer', { headers, method: 'POST', body: '{}' }))
          .status,
        404
      );
      assert.equal(
        (await request('/api/v1/approvals/unknown/decision', { headers, method: 'POST', body: '{}' }))
          .status,
        404
      );
      await request('/api/v1/devices/' + data.deviceId, { headers, method: 'DELETE' });
      assert.equal((await request('/api/v1/status', { headers })).status, 401);
    }
    assert.equal((await pair()).data.error.code, 'PAIR_CODE_EXPIRED');
  }
});

test('PreToolUse IPC returns host-specific decisions when offline, at Desk, and online', { timeout: 4000 }, async (t) => {
  const { bridge, request, postIPC } = harness(t);
  const hook = (toolName, args, host = {}) => postIPC('hooks/pre-tool-use', {
    conversationId: 'conv', cwd: '/project', workspacePaths: ['/project'],
    toolCall: { name: toolName, args }, ...host,
  });
  const reply = (decision, reason) => ({ status: 200, data: { decision, reason } });
  for (const [mode, reason] of [['remote', 'No remote client online'], ['desk', 'Desk mode active']]) {
    assert.equal((await request('/api/v1/local/mode', {
      method: 'PUT', body: JSON.stringify({ mode }),
    })).status, 200);
    for (const provider of ['claude', 'codex']) {
      assert.deepEqual(await hook('Bash', { command: 'npm test' }, { provider }), reply('passthrough', reason));
    }
    const batch = 'mcp_agy-fast_fast_apply_edits';
    assert.deepEqual(await hook(batch, { edits: [{ path: 'a.txt' }, { path: 'b.txt' }] }),
      reply('allow', 'Workspace edit allowed while ' + reason.toLowerCase()));
    assert.deepEqual(await hook(batch, { edits: [{ path: 'a.txt' }, { path: '../other/b.txt' }] }),
      reply('ask', reason));
  }

  await request('/api/v1/local/mode', { method: 'PUT', body: JSON.stringify({ mode: 'remote' }) });
  bridge.peers.add({ identity: { deviceId: 'online-device' }, send() {}, close() {} });
  assert.equal(bridge.online().size, 1);
  const cases = [
    [{ provider: 'claude', permissionMode: 'bypassPermissions' }, 'Claude Code bypassPermissions mode active'],
    [{ provider: 'codex', approvalPolicy: 'never' }, 'Codex approval bypass active'],
  ];
  for (const [host, reason] of cases) {
    assert.deepEqual(await hook('Bash', { command: 'npm test' }, host), reply('passthrough', reason));
    assert.deepEqual(await hook('Bash', { command: 'rm -rf /' }, host),
      reply('deny', 'Blocked by LAN Remote policy'));
  }
  assert.deepEqual(bridge.approvals.list(), []);
});

test('Remote mode queues approvals and questions when WebSocket is offline if Bark push is enabled for paired devices', { timeout: 4000 }, async (t) => {
  const pushes = [];
  const { bridge, request, postIPC } = harness(t, {
    hostName: 'Test Mac',
    approvalTimeoutMs: 2000,
    notificationFetchImpl: async (url, options) => {
      pushes.push({ url, payload: JSON.parse(options.body) });
      return Response.json({ code: 200 });
    },
  });
  const ip = '10.0.0.2';
  const { data: pairing } = await request('/api/v1/local/pairing/start', { method: 'POST' });
  const { data: paired } = await request('/api/v1/pair', {
    ip,
    method: 'POST',
    body: JSON.stringify({
      pairCode: pairing.code,
      deviceName: 'Phone',
      deviceType: 'ios',
      devicePublicId: 'bark-offline-test',
    }),
  });
  const authHeader = { ip, headers: { authorization: 'Bearer ' + paired.deviceToken } };
  assert.equal(bridge.online().size, 0);

  // Enable Bark for approvals & questions.
  assert.equal((await request('/api/v1/local/notifications', {
    method: 'PUT',
    body: JSON.stringify({
      bark: { enabled: true, deviceKey: 'test-key', notifyOnApproval: true, notifyOnQuestion: true },
    }),
  })).status, 200);
  assert.equal((await request('/api/v1/local/mode', {
    method: 'PUT',
    body: JSON.stringify({ mode: 'remote' }),
  })).status, 200);

  // Approval should wait for phone & send Bark push even with 0 active WS peers.
  const hookPromise = postIPC('hooks/pre-tool-use', {
    conversationId: 'conv-bark',
    cwd: '/project',
    workspacePaths: ['/project'],
    toolCall: { name: 'run_command', args: { command: 'ssh host ls' } },
  });
  await new Promise((r) => setTimeout(r, 40));
  const pending = bridge.approvals.list();
  assert.equal(pending.length, 1);
  assert.equal(pushes.length, 1);

  // Phone wakes up and approves via REST API.
  const decide = await request(`/api/v1/approvals/${pending[0].id}/decision`, {
    ...authHeader,
    method: 'POST',
    body: JSON.stringify({ decision: 'allow' }),
  });
  assert.equal(decide.status, 200);
  const hookRes = await hookPromise;
  assert.equal(hookRes.data.decision, 'allow');

  // Desk mode still defers immediately even when Bark is enabled.
  assert.equal((await request('/api/v1/local/mode', {
    method: 'PUT',
    body: JSON.stringify({ mode: 'desk' }),
  })).status, 200);
  const deskRes = await postIPC('hooks/pre-tool-use', {
    conversationId: 'conv-bark',
    cwd: '/project',
    workspacePaths: ['/project'],
    toolCall: { name: 'run_command', args: { command: 'ssh host ls' } },
  });
  assert.deepEqual(deskRes, { status: 200, data: { decision: 'ask', reason: 'Desk mode active' } });
});

test('notification routes share settings and enforce bearer or loopback access', async (t) => {
  const calls = [];
  const { request } = harness(t, {
    hostName: 'Test Mac',
    fetchImpl: async () => assert.fail('notificationFetchImpl should take precedence'),
    notificationFetchImpl: async (url, options) => {
      calls.push({ url, payload: JSON.parse(options.body) });
      return calls.length === 1 ? Response.json({ code: 200 }) : Response.json({ code: 500 });
    },
  });
  const local = '/api/v1/local/notifications';
  const lan = '/api/v1/notifications';
  const ip = '10.0.0.2';
  const { data: pairing } = await request('/api/v1/local/pairing/start', { method: 'POST' });
  const { data: paired } = await request('/api/v1/pair', {
    ip,
    method: 'POST',
    body: JSON.stringify({
      pairCode: pairing.code,
      deviceName: 'Phone',
      deviceType: 'ios',
      devicePublicId: 'notification-test',
    }),
  });
  const remote = { ip, headers: { authorization: 'Bearer ' + paired.deviceToken } };
  for (const [path, method] of [['', 'GET'], ['', 'PUT'], ['/test', 'POST']]) {
    assert.equal((await request(lan + path, { ip, method })).status, 401);
    assert.equal((await request(local + path, { ...remote, method })).status, 403);
    const headers = { origin: 'https://untrusted.example' };
    assert.equal((await request(local + path, { headers, method })).status, 403);
  }
  const defaults = await request(lan, remote);
  assert.equal(defaults.status, 200);
  assert.equal(defaults.data.bark.enabled, false);
  assert.deepEqual(await request(local), defaults);
  for (const [path, options] of [[local, {}], [lan, remote]]) {
    const testResult = await request(path + '/test', { ...options, method: 'POST' });
    assert.equal(testResult.status, 400);
    assert.equal(testResult.data.error.code, 'INVALID_REQUEST');
    const update = await request(path, {
      ...options,
      method: 'PUT',
      body: JSON.stringify({ bark: { enabled: true } }),
    });
    assert.equal(update.status, 400);
    assert.equal(update.data.error.code, 'INVALID_REQUEST');
  }
  assert.equal(calls.length, 0);
  const configure = await request(local, {
    method: 'PUT',
    body: JSON.stringify({ bark: { serverUrl: 'https://bark.example/TestKey/', enabled: true } }),
  });
  assert.equal(configure.status, 200);
  assert.equal(configure.data.bark.deviceKey, 'TestKey');
  assert.deepEqual((await request(lan, remote)).data, configure.data);
  const change = await request(lan, {
    ...remote,
    method: 'PUT',
    body: JSON.stringify({ bark: { enabled: false, group: 'Projects' } }),
  });
  assert.equal(change.status, 200);
  assert.equal(change.data.bark.group, 'Projects');
  assert.deepEqual((await request(local)).data, change.data);
  assert.deepEqual((await request('/api/v1/local/overview')).data.notifications, change.data);
  assert.deepEqual(await request(local + '/test', { method: 'POST' }), {
    status: 200,
    data: { ok: true },
  });
  const failure = await request(lan + '/test', { ...remote, method: 'POST' });
  assert.equal(failure.status, 200);
  assert.equal(failure.data.ok, false);
  assert.match(failure.data.error, /500/);
  const expectedPush = {
    url: 'https://bark.example/TestKey',
    payload: {
      title: 'Antigravity LAN Remote',
      body: 'Bark 离线推送测试成功（来自 Test Mac）',
      group: 'Projects',
      level: 'active',
    },
  };
  assert.deepEqual(calls, [expectedPush, expectedPush]);
});

test('Stop scans the fresh transcript and returns while a Bark request is pending', { timeout: 4000 }, async (t) => {
  const push = Promise.withResolvers();
  const fetchStarted = Promise.withResolvers();
  t.after(() => push.resolve(Response.json({ code: 200 })));
  const { request, postIPC, bridge, dataDir } = harness(t, {
    fetchImpl: (url, options) => {
      fetchStarted.resolve({ url, payload: JSON.parse(options.body) });
      return push.promise;
    },
  });
  const messages = [];
  bridge.peers.add({
    identity: { deviceId: null },
    subscriptions: new Set(['conv']),
    send: (text) => messages.push(JSON.parse(text)),
    close() {},
  });
  const logDir = join(dataDir, 'conv', '.system_generated', 'logs');
  const path = join(logDir, 'transcript.jsonl');
  mkdirSync(logDir, { recursive: true });
  const append = (record) => appendFileSync(path, JSON.stringify(record) + '\n');
  append({ type: 'USER_INPUT', content: '<USER_REQUEST>Run tests</USER_REQUEST>' });
  bridge.conversations.scan();
  const settings = await request('/api/v1/local/notifications', {
    method: 'PUT',
    body: JSON.stringify({ bark: { enabled: true, deviceKey: 'Key' } }),
  });
  assert.equal(settings.status, 200);
  append({ type: 'PLANNER_RESPONSE', source: 'MODEL', content: '  All tests passed.  ' });
  append({ type: 'GENERIC', source: 'MODEL', content: 'Private tool output' });
  assert.equal((await postIPC('hooks/stop', {
    conversationId: 'conv',
    lastUserInput: '<USER_REQUEST>Run tests</USER_REQUEST>',
    fullyIdle: true,
    terminationReason: 'completed',
  })).status, 204);
  const stopped = messages.findIndex(({ type }) => type === 'task.stopped');
  const fresh = messages.findIndex(({ type, payload }) =>
    type === 'transcript.delta' && payload.items.some(({ text }) => text === 'All tests passed.')
  );
  assert.ok(fresh >= 0 && fresh < stopped);
  assert.deepEqual(messages[stopped].payload, {
    conversationId: 'conv',
    title: 'Run tests',
    terminationReason: 'completed',
    error: null,
    summary: 'All tests passed.',
  });
  assert.deepEqual(await fetchStarted.promise, {
    url: 'https://api.day.app/Key',
    payload: {
      title: '任务已完成 · Run tests',
      body: 'All tests passed.',
      group: 'Antigravity',
      level: 'active',
    },
  });
  push.reject(new Error('Bark network failure'));
  await nextTurn();
  assert.equal(bridge.conversations.list()[0].runState, 'idle');
});

test('Desk mode suppresses automatic Bark pushes while remote mode and explicit test push still deliver', async (t) => {
  const calls = [];
  const { request, postIPC } = harness(t, {
    fetchImpl: async (url, options) => {
      calls.push({ url, payload: JSON.parse(options.body) });
      return Response.json({ code: 200 });
    },
  });
  await request('/api/v1/local/notifications', {
    method: 'PUT',
    body: JSON.stringify({ bark: { enabled: true, deviceKey: 'DeskKey' } }),
  });
  await request('/api/v1/local/mode', {
    method: 'PUT',
    body: JSON.stringify({ mode: 'desk' }),
  });
  assert.equal(
    (await postIPC('hooks/stop', { conversationId: 'conv', summary: 'Done at desk', fullyIdle: true })).status,
    204
  );
  assert.equal(
    (await postIPC('hooks/stop', { conversationId: 'conv', error: 'Boom at desk', fullyIdle: true })).status,
    204
  );
  await nextTurn();
  assert.equal(calls.length, 0);

  // Explicit test push still works in desk mode
  assert.equal((await request('/api/v1/local/notifications/test', { method: 'POST' })).data.ok, true);
  assert.equal(calls.length, 1);

  // Switching back to remote mode resumes automatic Bark pushes
  await request('/api/v1/local/mode', {
    method: 'PUT',
    body: JSON.stringify({ mode: 'remote' }),
  });
  assert.equal(
    (await postIPC('hooks/stop', { conversationId: 'conv', summary: 'Done away', fullyIdle: true })).status,
    204
  );
  await nextTurn();
  assert.equal(calls.length, 2);
  assert.equal(calls[1].payload.body, 'Done away');
});

test('Bark event toggles gate pending approvals, questions, completed tasks and failed tasks independently', { timeout: 5000 }, async (t) => {
  const calls = [];
  const { request, postIPC, bridge } = harness(t, {
    notificationFetchImpl: async (_, options) => {
      calls.push(JSON.parse(options.body));
      throw new Error('Bark is offline');
    },
  });
  const messages = new EventEmitter();
  bridge.peers.add({
    identity: { deviceId: 'online-device' },
    subscriptions: new Set(),
    send: (text) => {
      const { type, payload } = JSON.parse(text);
      messages.emit(type, payload);
    },
    close() {},
  });
  async function approve() {
    const pending = once(messages, 'approval.requested');
    const hook = postIPC('hooks/pre-tool-use', {
      conversationId: 'conv',
      toolCall: { name: 'run_command', args: { CommandLine: 'TOKEN=secret npm test' } },
    });
    const [{ id }] = await pending;
    const decision = await request('/api/v1/local/approvals/' + id + '/decision', {
      method: 'POST',
      body: JSON.stringify({ decision: 'deny' }),
    });
    assert.equal(decision.status, 200);
    assert.equal((await hook).data.decision, 'deny');
  }
  async function answer() {
    const pending = once(messages, 'question.requested');
    const hook = postIPC('mcp/question', {
      conversationId: 'conv',
      question: 'Use TOKEN=secret option?',
      options: ['Yes', 'No'],
    });
    const [{ id }] = await pending;
    const decision = await request('/api/v1/local/questions/' + id + '/answer', {
      method: 'POST',
      body: JSON.stringify({ selectedOption: 'Yes' }),
    });
    assert.equal(decision.status, 200);
    assert.equal((await hook).data.status, 'answered');
  }
  async function stop(error) {
    assert.equal((await postIPC('hooks/stop', {
      conversationId: 'conv',
      conversationTitle: 'Build',
      summary: 'Build complete',
      error,
    })).status, 204);
  }
  const input = { deviceKey: 'Key', group: 'Alerts' };
  async function configure(bark) {
    const result = await request('/api/v1/local/notifications', {
      method: 'PUT',
      body: JSON.stringify({ bark: { ...input, ...bark } }),
    });
    assert.equal(result.status, 200);
  }
  async function triggerEvents() {
    await approve();
    await answer();
    await stop();
    await stop('Failed with TOKEN=secret');
    await nextTurn();
  }
  const allOff = {
    notifyOnApproval: false,
    notifyOnQuestion: false,
    notifyOnTaskStopped: false,
    notifyOnError: false,
  };
  await configure({ enabled: false });
  await triggerEvents();
  assert.deepEqual(calls, []);

  const cases = [
    ['notifyOnApproval', '[MEDIUM] 待审批 · run_command', '[REDACTED] npm test', 'timeSensitive'],
    ['notifyOnQuestion', 'Agent 需要确认', 'Use [REDACTED] option?', 'timeSensitive'],
    ['notifyOnTaskStopped', '任务已完成 · Build', 'Build complete', 'active'],
    ['notifyOnError', '任务异常中断 · Build', 'Failed with [REDACTED]', 'timeSensitive'],
  ];
  for (const [toggle, title, body, level] of cases) {
    await configure({ enabled: true, ...allOff, [toggle]: true });
    await triggerEvents();
    assert.deepEqual(calls.splice(0), [{ title, body, group: 'Alerts', level }], toggle);
  }
});

test('PostToolUse exposes a redacted error summary and Stop preserves active continuations', async (t) => {
  const { request, bridge } = harness(t);
  const input = {
    conversationId: 'conv',
    lastUserInput: 'Run tests',
    toolCall: { name: 'build' },
    error: 'Failed: TOKEN=verySecret',
  };
  const post = (route, body) =>
    request('/internal/hooks/' + route, {
      internal: true,
      method: 'POST',
      headers: { 'x-bridge-ipc-secret': bridge.ipcSecret },
      body: JSON.stringify(body),
    });
  assert.equal((await post('post-tool-use', input)).status, 204);
  const c = bridge.conversations.list()[0];
  assert.match(c.lastMessagePreview, /Failed: \[REDACTED\]/);
  assert.equal((await post('stop', { conversationId: 'conv', continuationActive: true })).status, 204);
  assert.equal(bridge.conversations.list()[0].runState, 'running');
  const logDir = join(bridge.conversations.brainDir, 'conv', '.system_generated', 'logs');
  mkdirSync(logDir, { recursive: true });
  appendFileSync(
    join(logDir, 'transcript.jsonl'),
    '{"role":"assistant","text":"Recovered and finished"}\n'
  );
  await post('stop', { conversationId: 'conv', fullyIdle: true });
  assert.equal(bridge.conversations.list()[0].runState, 'idle');
  assert.equal(bridge.conversations.list()[0].lastMessagePreview, 'Recovered and finished');
});

test('native bearer and browser ticket upgrades, loopback isolation, parallel HTTP decisions and immediate multi-socket revocation', async (t) => {
  const { bridge, request } = harness(t);
  const start = await request('/api/v1/local/pairing/start', { method: 'POST' });
  const { data: paired } = await request('/api/v1/pair', {
    method: 'POST',
    body: JSON.stringify({
      pairCode: start.data.code,
      deviceName: 'watch',
      deviceType: 'watchos',
      devicePublicId: 'w',
    }),
  });
  const headers = { authorization: 'Bearer ' + paired.deviceToken };
  function connect(url, credentials) {
    const wire = new EventEmitter();
    wire.writes = [];
    wire.write = (value) => {
      wire.writes.push(Buffer.from(value));
      return true;
    };
    wire.end = (value) => {
      if (value) wire.write(value);
      wire.emit('close');
    };
    wire.destroy = () => wire.emit('close');
    bridge.connect(
      {
        method: 'GET',
        url,
        socket: { remoteAddress: '10.0.0.2' },
        headers: {
          host: '10.0.0.1',
          upgrade: 'websocket',
          connection: 'upgrade',
          'sec-websocket-version': '13',
          'sec-websocket-key': 'dGhlIHNhbXBsZSBub25jZQ==',
          ...credentials,
        },
      },
      wire,
      Buffer.alloc(0)
    );
    return wire;
  }
  const ticket = (await request('/api/v1/ws-ticket', { method: 'POST', headers })).data.ticket;
  assert.match(connect('/ws?ticket=' + ticket, {}).writes[0].toString(), /403 Forbidden/);
  const native = connect('/ws', headers);
  const offer = { 'sec-websocket-protocol': 'agyremote.v1, agyremote.ticket.' + ticket };
  const browser = connect('/ws', offer);
  assert.match(native.writes[0].toString(), /101 Switching Protocols/);
  assert.match(browser.writes[0].toString(), /Sec-WebSocket-Protocol: agyremote.v1\r/);
  assert.match(connect('/ws', offer).writes[0].toString(), /401 Unauthorized/);
  assert.equal((await request('/api/v1/status', { headers })).data.onlineDeviceCount, 1);
  const claude = bridge.approvals.request({ provider: 'claude', toolCall: { name: 'build' } });
  const [claudeApproval] = bridge.approvals.list();
  const claudeDecision = '/api/v1/approvals/' + claudeApproval.id + '/decision';
  assert.equal((await request(claudeDecision, {
    headers, method: 'POST', body: JSON.stringify({ decision: 'passthrough' }),
  })).status, 400);
  assert.equal((await request(claudeDecision, {
    headers, method: 'POST', body: JSON.stringify({ decision: 'ask' }),
  })).status, 200);
  assert.deepEqual(await claude, { decision: 'ask', reason: 'Deferred to Mac' });
  const waiting = bridge.approvals.request({ conversationId: 'conv', toolCall: { name: 'build' } });
  const [{ id }] = (await request('/api/v1/approvals?status=pending', { headers })).data.approvals;
  const decisions = await Promise.all(
    ['allow', 'deny'].map((decision) =>
      request('/api/v1/approvals/' + id + '/decision', {
        method: 'POST',
        headers,
        body: JSON.stringify({ decision }),
      })
    )
  );
  assert.deepEqual(decisions.map((r) => r.status).sort(), [200, 409]);
  assert.equal(
    (await waiting).decision,
    decisions.find((r) => r.status === 200).data.approval.decision
  );
  await request('/api/v1/local/devices/' + paired.deviceId, { method: 'DELETE' });
  for (const socket of [native, browser])
    assert.deepEqual(socket.writes.at(-1), Buffer.from([136, 2, 3, 240]));
  assert.equal(bridge.online().size, 0);
  assert.match(connect('/ws', headers).writes[0].toString(), /401 Unauthorized/);
});

test('Antigravity 请求停止仅拒绝当前会话工具，收到 Stop 才回到空闲', async t => {
  const { bridge, postIPC, request } = harness(t);
  const c = bridge.conversations;
  c.callDesktopRelayGet = async () => ({ ok:true, data:{ conversations:[{id:'a',runState:'RUN_STATE_RUNNING'}] } });
  c.callDesktopRelay = async (route, body) => {
    assert.equal(route, '/send-message');
    assert.equal(body.conversationId, 'a');
    assert.match(body.message, /停止/);
    return { ok:true };
  };
  const hook = conversationId => postIPC('hooks/pre-tool-use', { conversationId, toolCall:{ name:'read_file' } });
  bridge.approvals.setMode('remote');
  bridge.approvals.requireOnlineClient = false;
  bridge.approvals.hostTurboState = () => ({});
  const pending = postIPC('hooks/pre-tool-use', { conversationId: 'a', toolCall: { name: 'write_file' } });
  await nextTurn();
  assert.equal(c.summaries.get('a').runState, 'waiting_approval');
  const cancel = () => request('/api/v1/local/conversations/a/cancel', { method:'POST',body:'{}' });
  assert.equal((await cancel()).data.requested, true);
  assert.equal((await pending).data.decision, 'deny');
  assert.equal((await cancel()).status, 409);
  assert.equal((await hook('a')).data.decision, 'deny');
  assert.equal((await hook('b')).data.decision, 'allow');
  assert.equal(c.summaries.get('a').runState, 'cancelling');
  await postIPC('hooks/stop', {conversationId:'a',fullyIdle:true});
  assert.equal(c.summaries.get('a').runState, 'idle');
  assert.equal((await hook('a')).data.decision, 'allow');
});
