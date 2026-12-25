import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import {
  appendFileSync, chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync,
  rmSync, symlinkSync, utimesSync, writeFileSync,
} from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { Readable } from 'node:stream';
import { setTimeout as delay } from 'node:timers/promises';
import { Conversations } from '../src/conversations.mjs';
import { Bridge } from '../src/server.mjs';
import { Codex, findCodexBin } from '../src/codex.mjs';

const raw = 'thread_1234';
const id = 'codex:' + raw;
const secret = 'sk-abcdefghijklmnop';
const timestamp = '2026-12-12T00:00:00.000Z';
const jsonl = (...rows) => rows.map((row) => JSON.stringify(row) + '\n').join('');
const meta = (name = raw, fields = {}) => ({ type: 'session_meta', payload: { id: name, ...fields } });
const event = (type, fields = {}) => ({ type: 'event_msg', timestamp, payload: { type, ...fields } });
const item = (type, fields) => event('item_completed', { item: { type, ...fields } });
const user = item('UserMessage', { id: 'u', content: [{ type: 'input_text', text: 'hello' }] });
const reply = item('AgentMessage', { content: [{ type: 'Text', text: 'reply' }] });
const start = event('task_started');
const done = event('task_complete');

function fixture(t) {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), 'codex-test-')));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const sessions = join(dir, 'sessions/2026/12/12');
  mkdirSync(sessions, { recursive: true });
  const index = join(dir, 'session_index.jsonl');
  const file = (name) => join(sessions, name + '.jsonl');
  const path = file(raw);
  const events = [];
  const options = { brainDir: dir, codexDir: dir, lsAddress: '', emit: (type, data) => events.push({ type, data }) };
  return { dir, index, file, path, options, events };
}

async function until(condition) {
  for (let i = 0; i < 250; i++) {
    if (condition()) return;
    await delay(20);
  }
  assert.fail('Timed out waiting for ' + condition);
}

function env(t, key, value) {
  const original = process.env[key];
  process.env[key] = value;
  t.after(() => {
    if (original === undefined) delete process.env[key];
    else process.env[key] = original;
  });
}

test('production defaults to CODEX_HOME, explicit brains stay isolated unless opted in', (t) => {
  const { dir, path, options } = fixture(t);
  env(t, 'CODEX_HOME', dir);
  env(t, 'HOME', dir);
  writeFileSync(path, jsonl(meta(), user));
  for (const [config, enabled] of [
    [{}, true], [{ brainDir: dir }, false], [{ brainDir: dir, codex: true }, true],
    [{ brainDir: dir, codexDir: dir }, true], [{ codex: false, codexDir: dir }, false],
  ]) {
    const c = new Conversations({ ...config, emit: options.emit });
    c.scan();
    assert.deepEqual(c.list().map((s) => s.id), enabled ? [id] : []);
    c.close();
  }
  const bridge = new Bridge({ dataDir: dir, brainDir: dir, tls: false });
  bridge.conversations.scan();
  assert.deepEqual(bridge.conversations.list(), []);
  return bridge.close();
});

test('binary precedence checks executable files and skips directories and non-executables', (t) => {
  const { dir } = fixture(t);
  const bins = ['explicit', 'env', 'codex'].map((name) => join(dir, name));
  for (const bin of bins) writeFileSync(bin, '', { mode: 0o700 });
  env(t, 'PATH', dir);
  env(t, 'AGY_REMOTE_CODEX_BIN', bins[1]);
  assert.equal(findCodexBin({ codexBin: bins[0] }), bins[0]);
  chmodSync(bins[0], 0o600);
  assert.equal(findCodexBin({ codexBin: bins[0] }), bins[1]);
  rmSync(bins[1]);
  assert.equal(findCodexBin({ codexBin: dir }), bins[2]);
});

test('merged providers, indexed titles, safe typed transcripts, pagination and partial UTF-8', (t) => {
  const { path, options, index, events } = fixture(t);
  writeFileSync(index, 'bad\n' + jsonl({ id: raw, thread_name: 'first' }, { id: raw, thread_name: 'Title ' + secret }));
  const prefix = jsonl(meta(raw, { cwd: '/old' }), { type: 'turn_context', payload: { cwd: '/new' } },
    { type: 'turn_context', payload: { cwd: '' } }, start, user,
    { type: 'response_item', payload: { role: 'assistant', content: 'hidden' } },
    item('Reasoning', { text: 'hidden' }), event('token_count'), item('DeveloperMessage'));
  writeFileSync(path, prefix + jsonl(
    item('CommandExecution', { status: 'completed', command: ['/bin/zsh', '-lc', 'echo ' + secret + '\nhidden'] }),
    item('CommandExecution', { command: 'hidden', parsed_cmd: [{ cmd: '/bin/sh -lc pwd' }] }),
    item('FileChange', { changes: { '/hidden/a.js': 'hidden', ['/hidden/' + secret]: {} } }),
    item('AgentMessage', { content: [{ type: 'Text', text: 'A' }, { type: 'text', text: 'B' },
      { type: 'output_text', text: secret }, { type: 'developer', text: 'hidden' }] }), done));
  const c = new Conversations(options);
  c.scan();
  c.observe({ conversationId: raw, lastUserInput: 'agy' }, 'idle');
  assert.equal(c.list().find((x) => x.id === raw).provider, 'antigravity');
  const s = c.list().find((x) => x.id === id);
  assert.equal(s.provider, 'codex');
  assert.equal(s.title, 'Title [REDACTED]');
  assert.equal(s.projectPath, '/new');
  assert.equal(s.runState, 'idle');
  assert.equal(s.lastMessagePreview, 'A\nB\n[REDACTED]');
  const items = c.transcript(id);
  assert.deepEqual(items[0], { id: 'u', conversationId: id, role: 'user', kind: 'text', text: 'hello',
    toolName: null, toolStatus: null, timestamp });
  assert.equal(items[1].id, 'cdx_' + Buffer.byteLength(prefix));
  assert.deepEqual(items.slice(1).map((i) => [i.role, i.kind, i.toolName, i.toolStatus, i.text]), [
    ['tool', 'tool_call', 'run_command', 'completed', '执行命令: echo [REDACTED]'],
    ['tool', 'tool_call', 'run_command', null, '执行命令: pwd'],
    ['tool', 'tool_call', 'edit_file', 'completed', '已修改 a.js, [REDACTED]'],
    ['assistant', 'text', null, null, 'A\nB\n[REDACTED]'],
  ]);
  assert.deepEqual(c.transcript(id, 'u', 2), items.slice(1, 3));
  assert.deepEqual(c.transcript(id, null, 2, items[3].id), items.slice(1, 3));
  assert.deepEqual(c.transcript(id, null, 2, items[0].id), []);
  assert.throws(() => c.transcript(id, null, 2, 'missing'), { status: 400 });
  assert.doesNotMatch(JSON.stringify(events), /hidden|sk-abc|task.stopped/);
  events.length = 0;
  const bytes = Buffer.from(jsonl(item('UserMessage', { content: [{ type: 'text', text: '汉' + secret }] })));
  const split = bytes.indexOf('汉') + 1;
  appendFileSync(path, bytes.subarray(0, split));
  c.scan();
  assert.equal(c.transcript(id).length, 5);
  appendFileSync(path, bytes.subarray(split));
  appendFileSync(index, jsonl({ id: raw, thread_name: 'renamed' }));
  c.scan();
  c.scan();
  assert.equal(c.list().find((x) => x.id === id).title, 'renamed');
  assert.equal(c.transcript(id).at(-1).text, '汉[REDACTED]');
  assert.equal(events.filter((e) => e.type === 'transcript.delta').length, 1);
});

test('Codex rollout restores local Markdown images for users and assistants', (t) => {
  const { path, options, events } = fixture(t);
  const prompt = '看图 ![上传](/project/a.PNG) ![重复](file:///project/a.PNG) ![](/project/b.jpg)';
  const output = '![结果](file:///project/my%20image.jpeg) ![](/project/c.webp)\n![](/project/d.gif) ![](/project/e.heic) [主屏幕截图](/project/f.png)';
  const ignored = [
    '![](https://example.org/a.png)', '![](relative.jpg)', '![](/a.pdf)', '[doc](/a.pdf)',
    '![](file:///bad%ZZ.png)', '![](file://example.org/a.png)', '![](//example.org/a.png)',
    '![](/project/' + secret + '.png)', 'TOKEN="![](/private/key.png)"',
  ].join(' ');
  writeFileSync(path, jsonl(meta(),
    item('UserMessage', { content: [{ type: 'input_text', text: prompt }] }),
    item('AgentMessage', { content: [{ type: 'output_text', text: output }] }),
    item('AgentMessage', { content: [{ type: 'Text', text: ignored }] })));
  const c = new Conversations(options);
  c.scan();
  const items = c.transcript(id);
  assert.equal(items[0].text, prompt);
  assert.deepEqual(items[0].images, [
    { path: '/project/a.PNG', mimeType: 'image/png' },
    { path: '/project/b.jpg', mimeType: 'image/jpeg' },
  ]);
  assert.equal(items[1].text, output);
  assert.deepEqual(items[1].images, [
    { path: '/project/my image.jpeg', mimeType: 'image/jpeg' },
    { path: '/project/c.webp', mimeType: 'image/webp' },
    { path: '/project/d.gif', mimeType: 'image/gif' },
    { path: '/project/e.heic', mimeType: 'image/heic' },
    { path: '/project/f.png', mimeType: 'image/png' },
  ]);
  assert.ok(!Object.hasOwn(items[2], 'images'));
  assert.doesNotMatch(JSON.stringify(events), /sk-abc|private\/key/);
  assert.deepEqual(events.find((e) => e.type === 'transcript.delta').data.items, items);
});

test('filters private and empty rollouts before publishing any events, re-evaluates on append', (t) => {
  const { options, file, index, events } = fixture(t);
  writeFileSync(index, jsonl({ id: 'guardian', thread_name: 'Guardian review' }));
  writeFileSync(file('guardian'), jsonl(meta('guardian'), user));
  writeFileSync(file('subagent'), jsonl(meta('subagent', { source: 'subagent' }), user));
  writeFileSync(file('spawned'), jsonl(meta('spawned', {
    source: { subagent: { thread_spawn: { parent_thread_id: raw } } }, forked_from_id: raw,
  }), user, reply));
  writeFileSync(file('internal'), jsonl(meta('internal', { session_id: raw }), reply));
  writeFileSync(file('toolonly'), jsonl(meta('toolonly'), item('FileChange'), start));
  writeFileSync(file('empty'), '');
  const c = new Conversations(options);
  c.scan();
  assert.deepEqual(c.list(), []);
  assert.deepEqual(events, []);
  appendFileSync(file('internal'), jsonl(user));
  appendFileSync(file('toolonly'), jsonl(reply));
  c.scan();
  assert.deepEqual(c.list().map((s) => s.id).sort(), ['codex:internal', 'codex:toolonly']);
  appendFileSync(index, jsonl({ id: 'internal', thread_name: 'Guardian review' }));
  c.scan();
  assert.equal(c.list().length, 1);
  assert.throws(() => c.transcript('codex:internal'), { status: 404 });
});

test('recent file bound, stale startup guard, no symlink traversal or historical stops', (t) => {
  const { options, file, path, events } = fixture(t);
  const then = (minutes) => new Date(Date.now() - minutes * 60000);
  writeFileSync(file('oldest'), jsonl(meta('oldest'), user));
  utimesSync(file('oldest'), then(30), then(30));
  writeFileSync(file('old'), jsonl(meta('old'), user, start));
  utimesSync(file('old'), then(6), then(6));
  writeFileSync(path, jsonl(meta(undefined, { id: undefined, session_id: raw }), reply, done, start));
  symlinkSync(path, file('linked'));
  const c = new Conversations({ ...options, maxSessions: 2 });
  c.scan();
  assert.deepEqual(c.list().map((s) => [s.id, s.runState]), [[id, 'running'], ['codex:old', 'idle']]);
  assert.ok(!events.some((e) => e.type === 'task.stopped'));
  writeFileSync(file('latest'), jsonl(meta('latest'), user));
  c.scan();
  assert.equal(c.list().length, 2);
  assert.ok(!c.list().some((s) => s.id === 'codex:old'));
});

test('live start, complete, abort and restart tailing after replacement', async (t) => {
  const { path, options, events } = fixture(t);
  writeFileSync(path, jsonl(meta(), user, done));
  const c = new Conversations(options);
  c.start();
  t.after(() => c.close());
  appendFileSync(path, jsonl(start));
  await until(() => c.list()[0]?.runState === 'running');
  appendFileSync(path, jsonl(reply, event('task_complete', { last_agent_message: 'ok ' + secret })));
  await until(() => c.list()[0]?.runState === 'idle');
  appendFileSync(path, jsonl(start, event('turn_aborted', { reason: 'why ' + secret })));
  c.scan();
  c.scan();
  const stops = events.filter((e) => e.type === 'task.stopped').map((e) => e.data);
  assert.equal(stops.length, 2);
  assert.deepEqual(stops[0], { conversationId: id, title: 'hello', terminationReason: 'completed',
    error: null, summary: 'ok [REDACTED]' });
  assert.equal(stops[1].terminationReason, 'aborted');
  assert.equal(stops[1].error, 'why [REDACTED]');
  assert.equal(c.list()[0].runState, 'idle');
  writeFileSync(path, jsonl(meta(), reply));
  c.scan();
  assert.deepEqual(c.transcript(id).map((i) => i.text), ['reply']);
});

// A real child waits for a signal or fixture file, so a response while it is
// alive proves the bridge didn't block waiting for the full Codex turn.
function harness(t, extra = {}) {
  const f = fixture(t);
  const { dir, path, options, events } = f;
  const bin = join(dir, 'mock-codex');
  const log = join(dir, 'invocations');
  const finish = join(dir, 'finish');
  const term = join(dir, 'terminated');
  writeFileSync(bin, `#!${process.execPath}
    const fs = require('node:fs');
    const args = process.argv.slice(2);
    const input = fs.readFileSync(0, 'utf8');
    const fail = () => { console.error("oops ${secret}"); process.exit(1); };
    process.on('SIGTERM', () => {
      fs.writeFileSync(${JSON.stringify(term)}, 'yes');
      setTimeout(() => process.exit(1), 80);
    });
    fs.appendFileSync(${JSON.stringify(log)}, JSON.stringify({
      input, args, cwd: process.cwd(), home: process.env.CODEX_HOME
    }) + '\\n');
    if (input === 'early') fail();
    if (input === 'already-active') {
      console.error('remote thread already has an active turn'); process.exit(1);
    }
    if (input === 'writer-lock') {
      setTimeout(() => { console.error('thread already has an active writer'); process.exit(1); }, 220);
      return;
    }
    if (args[1] !== 'resume') setTimeout(() => {
      console.log('not JSON');
      process.stdout.write('{"type":"thread.');
      setTimeout(() => console.log('started","thread_id":"${raw}"}'), 5);
    }, input === 'slow' ? 100 : 0);
    setInterval(() => {
      if (!fs.existsSync(${JSON.stringify(finish)})) return;
      if (input === 'crash') fail();
      if (input === 'final') fs.writeFileSync(${JSON.stringify(path)}, ${JSON.stringify(jsonl(meta(), user, start, reply, done))});
      process.exit(0);
    }, 10);
    setTimeout(() => process.exit(2), 6000);
  `, { mode: 0o700 });
  const bridge = new Bridge({ ...options, dataDir: dir, hostConfigPath: join(dir, 'host.json'),
    tls: false, remoteProxyPort: 0, remoteProxySecret: 'proxy', codexBin: bin, defaultCwd: dir, ...extra });
  t.after(() => bridge.close());
  const emit = bridge.emit.bind(bridge);
  bridge.emit = (type, data) => { events.push({ type, data }); emit(type, data); };
  const c = bridge.conversations;
  c.scan();
  const pairCode = bridge.auth.startPairing('localhost', 1234).code;
  const device = bridge.auth.pair({ pairCode, deviceType: 'ios', devicePublicId: 'id', deviceName: 'Phone' });
  const headers = { host: 'localhost', authorization: 'Bearer ' + device.deviceToken, 'x-remote-proxy-secret': 'proxy' };
  // Exercise both real HTTP listener callbacks without a loopback bind.
  const listeners = new Map();
  async function listen() {
    t.mock.method(http.Server.prototype, 'listen', function (port, address, ready) {
      this.address = () => ({ port, address });
      ready();
      return this;
    });
    for (const [kind, port] of [['lan', 18765], ['remote', 18766]]) {
      await bridge.listen('127.0.0.1', port, kind);
      const server = bridge.servers.find((s) => s.address().port === port);
      listeners.set(kind, server.listeners('request')[0]);
    }
  }
  async function request(route, body, kind = 'lan', auth = true) {
    const req = Readable.from(body === undefined ? [] : [Buffer.from(JSON.stringify(body))]);
    Object.assign(req, { url: '/api/v1/' + route, method: body === undefined ? 'GET' : 'POST',
      socket: { remoteAddress: '127.0.0.1' }, headers: auth ? headers : { ...headers, authorization: undefined } });
    const result = {};
    const res = { writeHead(status) { result.status = status; }, end(data) { result.data = JSON.parse(data); } };
    if (listeners.has(kind)) await listeners.get(kind)(req, res);
    else await bridge.handle(req, res, kind);
    return result;
  }
  const calls = () => existsSync(log) ? readFileSync(log, 'utf8').trim().split('\n').map(JSON.parse) : [];
  return { ...f, c, request, listen, calls, bin, term, finish, state: () => c.list()[0]?.runState };
}

const create = 'conversations';
const messages = create + '/' + id + '/messages';
const cancel = create + '/' + id + '/cancel';
const transcript = create + '/' + id + '/transcript';
const task = { provider: 'codex', prompt: 'start' };
const ok = { status: 200, data: { ok: true, conversationId: id, provider: 'codex' } };
function error(result, status, code) {
  assert.equal(result.status, status, JSON.stringify(result));
  assert.equal(result.data.error.code, code);
}

test('invalid create/resume options cannot reach a process or agentapi', async (t) => {
  const { request, bin, calls } = harness(t, { exec: () => assert.fail('unexpected agentapi') });
  for (const bad of [
    { provider: null }, { provider: 'other' }, { sandbox: null }, { sandbox: 'danger-full-access' },
    { sandbox: '--dangerously-bypass-approvals-and-sandbox' }, { model: 'x;ls' }, { model: 1 },
    { model: '' }, { model: 'a'.repeat(81) }, { model: '--dangerously-bypass-approvals-and-sandbox' },
    { cwd: null }, { cwd: '' }, { cwd: bin }, { cwd: bin + '-missing' }, { prompt: ' ' }, { prompt: 1 },
  ]) error(await request(create, { ...task, ...bad }), 400, 'INVALID_REQUEST');
  for (const name of ['short', 'a'.repeat(81), 'bad%2Fpath', '--dangerously-bypass-approvals-and-sandbox'])
    error(await request('conversations/codex:' + name + '/messages', { text: 'x' }), 400, 'INVALID_REQUEST');
  error(await request(messages, { text: 'x' }), 404, 'CONVERSATION_NOT_FOUND');
  error(await request(cancel, {}), 409, 'NOT_CANCELLABLE');
  error(await request('conversations/other/cancel', {}), 409, 'NOT_CANCELLABLE');
  assert.deepEqual(calls(), []);
});

test('read-only monitoring and unavailable binary errors', async (t) => {
  const { c, path, request } = harness(t);
  c.codex.bin = null;
  writeFileSync(path, jsonl(meta(), user, start));
  c.scan();
  assert.equal((await request('status')).data.codexAvailable, false);
  assert.equal((await request('local/overview')).data.codexAvailable, false);
  assert.equal((await request(transcript)).data.items[0].text, 'hello');
  error(await request(create, task), 503, 'CODEX_UNAVAILABLE');
  error(await request(messages, { text: 'more' }), 503, 'CODEX_UNAVAILABLE');
  error(await request(cancel, {}), 409, 'NOT_CANCELLABLE');
});

for (const kind of ['lan', 'remote']) {
  test(kind + ' authenticates create, list, transcript, concurrent resume and SIGTERM cancellation', async (t) => {
    const { request, listen, c, calls, path, finish, dir, state, term, events } = harness(t);
    await listen();
    const send = (route, body) => request(route, body, kind);
    for (const [route, body] of [[create, task], [create], [transcript], [messages, { text: 'x' }], [cancel, {}]])
      assert.equal((await request(route, body, kind, false)).status, 401);
    if (kind === 'remote') assert.equal((await send('local/' + cancel, {})).status, 403);
    assert.equal((await send('status')).data.codexAvailable, true);
    assert.equal((await request('local/overview')).data.codexAvailable, true);
    const prompt = 'hello ' + secret + '\n$(echo nope); --help';
    assert.deepEqual(await send(create, { ...task, prompt, model: 'a.1:b-c_d', cwd: dir, sandbox: 'read-only' }), ok);
    assert.deepEqual(calls(), [{ input: prompt, home: dir, cwd: dir, args: ['exec', '--json', '--color', 'never',
      '-s', 'read-only', '--skip-git-repo-check', '-C', dir, '-m', 'a.1:b-c_d', '-'] }]);
    const [summary] = (await send(create)).data.conversations;
    assert.equal(summary.id, id);
    assert.equal(summary.runState, 'running');
    assert.equal(summary.title, 'hello [REDACTED]');
    assert.equal(summary.pendingApprovalCount, 0);
    assert.doesNotMatch(JSON.stringify(events), /sk-abc/);
    error(await send(messages, { text: 'busy' }), 409, 'CONVERSATION_BUSY');
    writeFileSync(path, jsonl(meta(raw, { cwd: dir }), user));
    writeFileSync(finish, '');
    await until(() => state() === 'idle');
    rmSync(finish);
    assert.equal((await send(transcript.replace(':', '%3A'))).data.items[0].text, 'hello');
    for (const text of ['', ' ', null, 7]) error(await send(messages, { text }), 400, 'INVALID_REQUEST');
    const results = await Promise.all([send(messages, { text: 'more' }), send(messages, { text: 'more' })]);
    assert.deepEqual(results.find((r) => r.status === 200), ok);
    error(results.find((r) => r.status === 409), 409, 'CONVERSATION_BUSY');
    await until(() => calls().length === 2);
    assert.deepEqual(calls()[1], { input: 'more', cwd: dir, home: dir,
      args: ['exec', 'resume', '--all', '--json', '--skip-git-repo-check', raw, '-'] });
    assert.equal(state(), 'running');
    assert.deepEqual(await send(cancel, {}), { status: 200, data: { ok: true, conversationId: id, cancelled: true } });
    assert.equal(state(), 'cancelling');
    await until(() => existsSync(term) && state() === 'idle');
    assert.ok(!events.some((e) => e.type === 'task.stopped'));
    assert.equal(c.transcript(id).length, 1);
    error(await send(cancel, {}), 409, 'NOT_CANCELLABLE');
  });
}

test('timeout keeps process alive, registers late ID, and supports local admin cancellation', async (t) => {
  const { request, state, calls, c, dir } = harness(t, { startTimeoutMs: 10 });
  assert.deepEqual(await request(create, { ...task, title: 'explicit', prompt: 'slow' }),
    { status: 200, data: { ok: true, provider: 'codex', pending: true } });
  await until(() => state() === 'running');
  assert.equal(c.list()[0].title, 'explicit');
  assert.deepEqual(calls()[0].args, ['exec', '--json', '--color', 'never', '-s', 'workspace-write',
    '--skip-git-repo-check', '-C', dir, '-']);
  assert.equal((await request('local/' + cancel, {}, 'lan', false)).status, 200);
  await until(() => state() === 'idle');
});

test('early exit, fallback cwd, failed resume and missing executable clean up and redact', async (t) => {
  const { request, path, c, bin, calls, events } = harness(t, { defaultCwd: '/dev/null' });
  const early = await request(create, { ...task, prompt: 'early' });
  error(early, 503, 'CODEX_UNAVAILABLE');
  assert.match(JSON.stringify(early), /oops \[REDACTED\]/);
  assert.equal(calls()[0].cwd, realpathSync(homedir()));
  writeFileSync(path, jsonl(meta(raw, { cwd: bin }), reply));
  c.scan();
  error(await request(messages, { text: 'early' }), 503, 'CODEX_UNAVAILABLE');
  assert.equal(calls()[1].cwd, realpathSync(homedir()));
  assert.equal(c.list()[0].runState, 'idle');
  rmSync(bin);
  error(await request(messages, { text: 'x' }), 503, 'CODEX_UNAVAILABLE');
  error(await request(create, task), 503, 'CODEX_UNAVAILABLE');
  assert.doesNotMatch(JSON.stringify([early, events]), /sk-abc/);
});

for (const prompt of ['crash', 'final']) {
  test('close ingests final rollout or publishes one redacted crash: ' + prompt, async (t) => {
    const { request, c, finish, events, state } = harness(t);
    assert.deepEqual(await request(create, { ...task, prompt }), ok);
    writeFileSync(finish, '');
    await until(() => state() === 'idle');
    c.scan();
    const stops = events.filter((e) => e.type === 'task.stopped');
    assert.equal(stops.length, 1);
    const last = c.transcript(id).at(-1);
    if (prompt === 'crash') {
      assert.equal(last.role, 'system');
      assert.equal(last.kind, 'error');
      assert.match(last.text, /oops \[REDACTED\]/);
      assert.equal(stops[0].data.error, last.text);
    } else {
      assert.equal(last.text, 'reply');
      assert.equal(stops[0].data.summary, 'reply');
    }
    assert.doesNotMatch(JSON.stringify(events), /sk-abc/);
  });
}

test('an old hidden start stays idle on first message, a fresh start updates its list position', (t) => {
  const { path, options, events } = fixture(t);
  const old = new Date(Date.now() - 600000);
  writeFileSync(path, jsonl(meta(), start));
  utimesSync(path, old, old);
  const c = new Conversations(options);
  c.scan();
  assert.deepEqual(c.list(), []);
  appendFileSync(path, jsonl(user));
  utimesSync(path, old, old);
  c.scan();
  assert.equal(c.list()[0].runState, 'idle');
  appendFileSync(path, jsonl(start));
  c.scan();
  assert.equal(c.list()[0].runState, 'running');
  assert.ok(Date.parse(c.list()[0].updatedAt) > old.getTime());
  appendFileSync(path, jsonl(event('turn_aborted')));
  c.scan();
  assert.equal(events.find((e) => e.type === 'task.stopped').data.error, 'Turn aborted');
});

test('escaped Codex IDs never fall through to Antigravity, including invalid escapes', async (t) => {
  const agy = [];
  const { path, c, request } = harness(t, { exec: async (...args) => {
    agy.push(args);
    return { stdout: '{"conversationId":"agy"}' };
  } });
  writeFileSync(path, jsonl(meta(), user));
  c.scan();
  assert.equal((await request(transcript.replace('codex:', '%63odex%3A'))).status, 200);
  for (const prefix of ['%63odex%3A', 'codex%XX']) {
    const result = await request('conversations/' + prefix + 'bad/messages', { text: 'x' });
    error(result, 400, 'INVALID_REQUEST');
  }
  assert.equal(agy.length, 0);
  for (const body of [{ prompt: 'a' }, { prompt: 'b', provider: 'antigravity' }])
    assert.equal((await request(create, body)).data.conversationId, 'agy');
  assert.deepEqual(agy.map((args) => args[1]), [['new-conversation', 'a'], ['new-conversation', 'b']]);
});

test('malformed optional fields do not break scanning or the Swift wire types', (t) => {
  const { path, options } = fixture(t);
  writeFileSync(path, 'bad JSON\n' + jsonl(meta(), user, item('CommandExecution',
    { id: 7, command: ['pwd'], status: { value: 1 } }), event('turn_aborted', { reason: { toString: 0 } }), reply));
  const c = new Conversations(options);
  c.scan();
  const items = c.transcript(id);
  assert.equal(items.at(-1).text, 'reply');
  assert.equal(typeof items[1].id, 'string');
  assert.equal(items[1].toolStatus, null);
});

test('default limit is 40 and oversized command, basename, preview and stop text are bounded', (t) => {
  const { path, options, file, events } = fixture(t);
  for (let i = 0; i < 40; i++) {
    writeFileSync(file(i), jsonl(meta('history' + i), user));
    utimesSync(file(i), 1000 + i, 1000 + i);
  }
  const c = new Conversations(options);
  c.scan();
  const text = 'x'.repeat(500);
  writeFileSync(path, jsonl(meta(), start, user, item('CommandExecution', { command: text }),
    item('FileChange', { changes: { [text]: {} } }),
    item('AgentMessage', { content: [{ type: 'output_text', text }] }),
    { ...done, timestamp: new Date().toISOString() }));
  c.scan();
  assert.equal(c.list(Infinity).length, 40);
  assert.equal(c.list()[0].lastMessagePreview, text.slice(0, 240));
  assert.equal(c.transcript(id)[1].text, '执行命令: ' + text.slice(0, 120));
  assert.equal(c.transcript(id)[2].text, '已修改 ' + text.slice(0, 120));
  assert.equal(events.find((e) => e.type === 'task.stopped').data.summary, text.slice(0, 240));
});

test('a duplicate thread.started cannot steal the first active process', async (t) => {
  const { request, state, c } = harness(t);
  assert.deepEqual(await request(create, task), ok);
  error(await request(create, task), 409, 'CONVERSATION_BUSY');
  await until(() => c.codex.children.size === 1);
  assert.equal(state(), 'running');
  assert.equal((await request(cancel, {})).status, 200);
  await until(() => state() === 'idle');
});

test('remote listener rejects non-loopback bind host; cancel rejects exited child; filtered subagent drops items', (t) => {
  const { dir, path, options, events } = fixture(t);
  assert.throws(() => new Bridge({ dataDir: dir, brainDir: dir, remoteProxyPort: 18766, remoteProxyHost: '0.0.0.0' }),
    /loopback/i);
  writeFileSync(path, jsonl(meta(raw, { source: 'subagent' }), user, reply));
  const c = new Conversations(options);
  c.scan();
  assert.equal(c.list().length, 0);
  assert.equal([...c.codex.tails.values()][0].items.length, 0);
  c.codex.activeRuns.set(id, { child: { exitCode: 1, signalCode: null, kill: () => false }, cancelled: false });
  assert.throws(() => c.codex.cancel(id), { status: 409, code: 'NOT_CANCELLABLE' });
  assert.equal(c.codex.activeRuns.get(id).cancelled, false);
  // Historical completion before eviction offset is not replayed when an evicted rollout re-enters.
  writeFileSync(path, jsonl(meta(raw), user, done));
  c.scan();
  const prevOffset = [...c.codex.tails.values()][0].offset;
  c.codex.evictedOffsets.set(path, prevOffset);
  c.codex.tails.clear();
  events.length = 0;
  writeFileSync(path, jsonl(meta(raw), user, done, start));
  c.scan();
  assert.ok(!events.some((e) => e.type === 'task.stopped'));
});

test('桌面连接缺失拒绝新建和续聊，CLI 仍可显式选择', async t => {
  const { dir } = fixture(t);
  const c = new Codex({ codexDir: dir, codexBin: false, emit: () => {} });
  t.after(() => c.close());
  const calls = [];
  c.launch = (...args) => { calls.push(args); return { ok: true }; };
  assert.throws(() => c.createConversation('你好', '', { target: 'desktop' }), { code: 'CODEX_DESKTOP_UNAVAILABLE' });
  c.summaries.set(id, { projectPath: dir });
  c.desktopIds.add(id);
  await assert.rejects(c.sendMessage(id, '继续'), { code: 'CODEX_DESKTOP_UNAVAILABLE' });
  assert.equal(calls.length, 0);
  c.createConversation('你好', '', { target: 'cli' });
  assert.equal(calls.length, 1);
  c.hasDaemonSocket = () => true;
  c.createConversation('你好', '', { target: 'desktop' });
  assert.ok(calls[1][0].includes('--remote'));
});

test('Windows 控制端点通过目录枚举发现，不以 Node stat 的 socket 类型判定', t => {
  const { dir } = fixture(t);
  const c = new Codex({ codexDir: dir, codexBin: false, emit: () => {} });
  t.after(() => c.close());
  assert.equal(c.hasDaemonSocket('win32'), false);
  mkdirSync(join(dir, 'app-server-control'));
  assert.equal(c.hasDaemonSocket('win32'), false);
  writeFileSync(join(dir, 'app-server-control', 'app-server-control.sock'), '');
  assert.equal(c.hasDaemonSocket('win32'), true);
  assert.equal(c.hasDaemonSocket('darwin'), false);
});

test('never-before-seen historical Codex rollout does not replay old task.stopped notifications', (t) => {
  const { options, file, events } = fixture(t);
  const c = new Conversations({ ...options, maxSessions: 2 });
  c.scan();
  events.length = 0;
  const oldTs = '2026-10-01T10:00:00.000Z';
  const oldPath = file('historic');
  writeFileSync(
    oldPath,
    jsonl(
      meta('historic'),
      { ...user, timestamp: oldTs },
      { ...done, timestamp: oldTs },
      { ...event('turn_aborted', { reason: 'old abort' }), timestamp: oldTs }
    )
  );
  c.scan();
  assert.equal(events.filter((e) => e.type === 'task.stopped').length, 0);
});

test('桌面恢复等待真实线程事件，迟到的写入锁错误不得返回发送成功', async t => {
  const { request, path, c, calls } = harness(t);
  writeFileSync(path, jsonl(meta(raw,{source:'vscode'}),user,done));
  c.scan();
  c.codex.hasDaemonSocket = () => true;
  c.codex.runProjectSession = async () => new Map([[id, null]]);
  const res = await request(messages,{text:'writer-lock'});
  error(res,409,'CODEX_WRITER_BUSY');
  assert.equal(calls().length,1);
  assert.equal(c.codex.activeRuns.size,0);
});

test('分支接口必须配对并显式选择，不能操作非桌面会话', async t => {
  const { request, path, c, calls } = harness(t);
  writeFileSync(path,jsonl(meta(),user,done));
  c.scan();
  const url = 'conversations/' + encodeURIComponent(id) + '/desktop-session';
  assert.equal((await request(url,{action:'fork'},'lan',false)).status,401);
  assert.equal((await request(url,{action:'fork'})).status,400);
  c.codex.desktopIds.add(id);
  assert.equal((await request(url,{action:'force'})).status,400);
  assert.equal(calls().length,0);
});

test('仅引用父线程的空分支重启扫描后仍可续聊', t => {
  const { c, path } = harness(t);
  writeFileSync(path,jsonl(meta(raw,{source:'vscode',forked_from_id:'parent_123'})));
  c.scan();
  assert.equal(c.codex.summaries.get(id).codexDesktop,true);
  assert.match(c.transcript(id)[0].text,/分支/);
  appendFileSync(path,jsonl(user,reply));
  c.scan();
  assert.equal(c.transcript(id).at(-1).text,'reply');
});

test('桌面项目接口需要配对，新建后立刻使用真实项目，不另起 CLI', async t => {
  const {request, c, dir, calls} = harness(t);
  const project = { id:'root', name:'远程控制', roots:[{path:dir}] };
  c.codex.hasDaemonSocket = () => true;
  c.codex.runProjectSession = async steps => {
    assert.equal(steps.next().value.method, 'project/list');
    const first = steps.next({data:[project]});
    if (first.done) return first.value;
    assert.equal(first.value.params.projectId,'root');
    const thread={id:raw, cwd:dir, projectId:'root'};
    assert.equal(steps.next({thread}).value.method,'turn/start');
    return steps.next({turn:{id:'turn_1',status:'inProgress'}}).value;
  };
  assert.equal((await request('codex-projects',undefined,'lan',false)).status,401);
  const list = await request('codex-projects');
  assert.deepEqual(list.data.projects,[{...project,roots:[dir]}]);
  assert.deepEqual(await request(create,{...task,target:'desktop',cwd:dir,codexProject:'id:root'}),ok);
  assert.equal(c.codex.summaries.get(id).desktopProjectId,'root');
  assert.equal(c.codex.summaries.get(id).codexTurnId,'turn_1');
  assert.equal(calls().length,0);
});

test('Codex indexes migrated history, respects archives and groups by primary root unless assigned', async t => {
  const { dir, options, path } = fixture(t);
  const { execFileSync } = await import('node:child_process');
  const db = (name, sql) => execFileSync('sqlite3', [join(dir, name + '.sqlite'), sql]);
  db('state_5', `
    CREATE TABLE threads(id,cwd,source,archived,project_id,title,updated_at,name);
    CREATE TABLE projects(id,name,position);
    CREATE TABLE project_roots(project_id,path,position);
    INSERT INTO projects VALUES ('extra','Extra',0),('main','Main',1),('parent','Parent',2);
    INSERT INTO project_roots VALUES ('extra','/work/app',1),('main','/work/app',0),('parent','/work',0);
    INSERT INTO threads VALUES
      ('thread_1234','/work/app','vscode',0,NULL,'live',100,NULL),
      ('migrated01','/work/app/src','vscode',0,NULL,'preview',100,'old title'),
      ('assigned01','/work/app','vscode',0,'extra','manual',101,NULL),
      ('archived01','/work/app','vscode',1,NULL,'hidden',102,NULL),
      ('internal01','/work/app','subagent',0,NULL,'child',103,NULL),
      ('no_project','/work/app','vscode',0,NULL,'recent',104,NULL);
  `);
  db('thread_history_1', `
    CREATE TABLE thread_items(thread_id,rollout_ordinal,created_at_ms,item_json,item_type);
    INSERT INTO thread_items VALUES
      ('migrated01',1,1000,'{"type":"userMessage","content":[{"text":"hello"}]}','userMessage'),
      ('migrated01',2,2000,'{"type":"agentMessage","text":"answer"}','agentMessage');
  `);
  writeFileSync(join(dir,'.codex-global-state.json'), JSON.stringify({'projectless-thread-ids':['no_project']}));
  writeFileSync(path, jsonl(meta(raw, {source:'vscode',cwd:'/work/app'}),user,reply));
  const c = new Conversations(options);
  t.after(() => c.close());
  c.scan();
  await c.refresh('codex:migrated01');
  const rows = c.list().filter(x => x.provider === 'codex');
  assert.equal(rows.length,4);
  const byId = raw => rows.find(x => x.id === 'codex:' + raw);
  assert.equal(byId(raw).desktopProjectId,'main');
  assert.equal(byId('migrated01').desktopProjectId,'main');
  assert.equal(byId('migrated01').title,'old title');
  assert.equal(byId('assigned01').desktopProjectId,'extra');
  assert.equal(byId('no_project').desktopProjectId,'');
  assert.deepEqual(c.transcript('codex:migrated01').map(x=>x.text), ['hello','answer']);
  db('state_5', "UPDATE threads SET archived=1 WHERE id='migrated01'");
  c.codex.nextProjectCheck = 0;
  await c.codex.refreshProjects();
  assert.equal(c.codex.summaries.has('codex:migrated01'), false);
});

test('Apple full refresh and snapshot retain projects beyond the first 160 summaries', async () => {
  const rows = Array.from({length:185}, (_,n) => ({id:'codex:' + n,provider:'codex'}));
  const bridge = Object.create(Bridge.prototype);
  Object.assign(bridge, {
    conversations: { list: limit => rows.slice(0,limit), refresh: async () => {} },
    approvals:{list:()=>[]},questions:{list:()=>[]},auth:{list:()=>[]},online:()=>[],
  });
  const get = async limit => (await bridge.api('GET conversations',new URL('https://localhost/?limit='+limit),
    {},{appleClient:true})).conversations;
  assert.equal(bridge.snapshot().conversations.length,185);
  assert.equal((await get(160)).length,185);
  assert.equal((await get(10)).length,10);
});

test('History cutoff applies equally to snapshots and refreshes while retaining active tasks', async () => {
  const rows = ['old','boundary','running','pending'].map((id,i) => ({
    id, provider:'codex', updatedAt:new Date(i === 1 ? 2000 : 1000).toISOString(),
    runState:i === 2 ? 'running' : 'idle', pendingApprovalCount:i === 3 ? 1 : 0,
  }));
  const bridge = Object.create(Bridge.prototype);
  Object.assign(bridge, {
    conversations: { list: () => rows, refresh: async () => {} },
    approvals:{list:()=>[]},questions:{list:()=>[]},auth:{list:()=>[]},online:()=>[],
  });
  assert.deepEqual(bridge.snapshot({since:2000}).conversations,rows.slice(1));
  const result = await bridge.api('GET conversations',new URL('https://localhost/?limit=160'),
    {},{appleClient:true,historySince:2000});
  assert.deepEqual(result.conversations,rows.slice(1));
  assert.deepEqual(bridge.snapshot().conversations,rows);
});

test('按回答分支只接受本会话已完成的轮次，并校验新分支末轮', async t => {
  const { options, path } = fixture(t);
  const c = new Conversations(options);
  t.after(() => c.close());
  const answer = (id,phase) => item('AgentMessage',{id,phase,content:[{type:'Text',text:id}]});
  writeFileSync(path,jsonl(meta(raw,{source:'vscode'}),event('task_started',{turn_id:'first'}),
    answer('progress','commentary'),answer('final','final_answer')));
  c.scan();
  assert.equal(c.transcript(id)[1].forkTurnId,undefined);
  appendFileSync(path,jsonl(event('task_complete',{turn_id:'first'}),event('task_started',{turn_id:'next'}),
    answer('unfinished','final_answer'),event('turn_aborted',{turn_id:'next'})));
  c.scan();
  assert.deepEqual(c.transcript(id).map(x=>x.codexTurnId),['first','first','next']);
  assert.deepEqual(c.transcript(id).map(x=>x.forkTurnId),[undefined,'first',undefined]);
  c.codex.hasDaemonSocket = () => true;
  let last = 'next';
  c.codex.runProjectSession = steps => {
    assert.deepEqual(steps.next().value,{method:'thread/fork',params:{threadId:raw,lastTurnId:'first',excludeTurns:true}});
    const check = steps.next({thread:{id:'branch_1234'}}).value;
    assert.equal(check.params.threadId,'branch_1234');
    return steps.next({data:[{id:last}]}).value;
  };
  await assert.rejects(c.codex.openDesktopSession(id,'forkAt','next'));
  await assert.rejects(c.codex.openDesktopSession(id,'forkAt','first'));
  last = 'first';
  assert.equal((await c.codex.openDesktopSession(id,'forkAt','first')).id,'codex:branch_1234');
});

test('重启后恢复超过五分钟无日志的桌面轮次，防止重复启动并识别结束', async t => {
  const { options, path, events } = fixture(t);
  const c = new Codex({ ...options, codexBin: process.execPath });
  t.after(() => c.close());
  writeFileSync(path, jsonl(meta(raw, { source: 'vscode' }), user, event('task_started', { turn_id: 'old' })));
  const past = new Date(Date.now() - 7200000);
  utimesSync(path, past, past);
  c.hasDaemonSocket = () => true;
  let active = true;
  c.runProjectSession = async steps => {
    let current = steps.next();
    while (!current.done) {
      const { method, params } = current.value;
      if (method === 'thread/loaded/list') current = steps.next({ data: [raw] });
      else if (method === 'thread/read') {
        assert.equal(params.threadId, raw);
        assert.equal(params.includeTurns, false);
        current = steps.next({ thread: { id: raw, status: { type: active ? 'active' : 'idle' } } });
      } else {
        assert.equal(method, 'thread/turns/list');
        assert.equal(params.itemsView, 'notLoaded');
        current = steps.next({ data: [{ id: 'live', status: 'inProgress' }] });
      }
    }
    return current.value;
  };
  c.scan();
  assert.equal(c.summaries.get(id).runState, 'running');
  await c.refreshDesktopTurns();
  c.scan();
  assert.equal(c.summaries.get(id).codexTurnId, 'live');
  c.update(id, { runState: 'idle', codexTurnId: undefined });
  c.launch = () => assert.fail('不能重复执行');
  await assert.rejects(c.sendMessage(id, '继续'), { code: 'CONVERSATION_BUSY' });
  assert.equal(c.summaries.get(id).runState, 'running');
  active = false;
  await c.syncDesktopTurns(id);
  c.scan();
  assert.equal(c.summaries.get(id).runState, 'idle');
  assert.equal(c.summaries.get(id).codexTurnId, undefined);
  assert.ok(!events.some(e => e.type === 'task.stopped'));
});

test('Codex 删除与归档拒绝等待审批或有待审批记录的会话', async t => {
  const { options, events } = fixture(t);
  const c = new Codex(options);
  t.after(() => c.close());
  for (const fields of [
    { runState: 'waiting_approval' },
    { runState: 'idle', pendingApprovalCount: 1 },
  ]) {
    const row = { id, ...fields };
    c.summaries.set(id, row);
    await assert.rejects(c.deleteConversation(id), { status: 409, code: 'CONVERSATION_BUSY' });
    await assert.rejects(c.archiveConversation(id), { status: 409, code: 'CONVERSATION_BUSY' });
    assert.equal(c.summaries.get(id), row);
  }
  assert.deepEqual(events, []);
});

test('桌面轮次查询失败或延迟时不会覆盖已收到的结束事件', async t => {
  const { options, path } = fixture(t);
  const c = new Codex(options);
  t.after(() => c.close());
  writeFileSync(path, jsonl(meta(raw, {source:'vscode'}), user, event('task_started',{turn_id:'first'})));
  c.scan();
  c.runProjectSession = async () => { throw Error('offline'); };
  await c.syncDesktopTurns(id);
  assert.equal(c.summaries.get(id).runState, 'running');
  c.runProjectSession = async () => {
    appendFileSync(path,jsonl(done));
    c.scan();
    return new Map([[id,'first']]);
  };
  await c.syncDesktopTurns(id);
  assert.equal(c.summaries.get(id).runState,'idle');
});

test('发送前后发生轮次竞争时保留正在执行状态，不误报任务失败', async t => {
  const { request, path, c, events } = harness(t);
  writeFileSync(path, jsonl(meta(raw,{source:'vscode'}),user,done));
  c.scan();
  c.codex.hasDaemonSocket = () => true;
  let checks = 0;
  c.codex.runProjectSession = async () => new Map([[id, ++checks === 1 ? null : 'live']]);
  const res = await request(messages,{text:'already-active'});
  error(res,409,'CONVERSATION_BUSY');
  assert.equal(c.codex.summaries.get(id).runState,'running');
  assert.equal(c.codex.summaries.get(id).codexTurnId,'live');
  assert.ok(!events.some(e => e.type === 'task.stopped'));
});
