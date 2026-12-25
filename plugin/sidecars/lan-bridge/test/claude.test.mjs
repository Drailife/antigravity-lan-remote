import { Conversations } from '../src/conversations.mjs';
import assert from 'node:assert/strict';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { ClaudeCode } from '../src/claude.mjs';
import { Approvals } from '../src/approvals.mjs';
import { ensureBridge, probeBridge, startAuxProxy } from '../src/daemon.mjs';
import { startBridge } from '../src/server.mjs';

function makeTempDir(prefix = 'agy-claude-test-') {
  return mkdtempSync(join(tmpdir(), prefix));
}

function writeJsonl(filePath, rows) {
  writeFileSync(filePath, rows.map((r) => JSON.stringify(r)).join('\n') + '\n', 'utf8');
}

function createFakeClaude(dir) {
  const scriptPath = join(dir, 'fake-claude.mjs');
  const script = `#!/usr/bin/env node
import { appendFileSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';

const args = process.argv.slice(2);
const idxSession = args.indexOf('--session-id');
const idxResume = args.indexOf('--resume');
const sessionId = idxSession >= 0 ? args[idxSession + 1] : (idxResume >= 0 ? args[idxResume + 1] : '11111111-2222-3333-4444-555555555555');
const chunks = [];
for await (const c of process.stdin) chunks.push(c);
const prompt = Buffer.concat(chunks).toString('utf8').trim();

process.stdout.write(JSON.stringify({ type: 'system', subtype: 'init', session_id: sessionId }) + '\\n');

if (prompt.includes('__HANG__')) {
  setTimeout(() => process.exit(0), 30000);
} else {
  const projDir = join(process.env.CLAUDE_CONFIG_DIR, 'projects', '-tmp-demo');
  mkdirSync(projDir, { recursive: true });
  const file = join(projDir, sessionId + '.jsonl');
  const now = new Date().toISOString();
  appendFileSync(file, JSON.stringify({
    type: 'user',
    uuid: 'u-' + Date.now(),
    sessionId,
    cwd: process.cwd(),
    isSidechain: false,
    timestamp: now,
    message: { role: 'user', content: prompt },
  }) + '\\n');
  appendFileSync(file, JSON.stringify({
    type: 'assistant',
    uuid: 'a-' + Date.now(),
    sessionId,
    cwd: process.cwd(),
    isSidechain: false,
    timestamp: now,
    message: { role: 'assistant', stop_reason: 'end_turn', content: [{ type: 'text', text: 'Echo: ' + prompt }] },
  }) + '\\n');
  process.stdout.write(JSON.stringify({ type: 'result', subtype: 'success', session_id: sessionId, result: 'Echo: ' + prompt }) + '\\n');
  process.exit(0);
}
`;
  writeFileSync(scriptPath, script, 'utf8');
  chmodSync(scriptPath, 0o755);
  return scriptPath;
}

test('ClaudeCode parses sessions, filters blobs/sidechains/meta, summarizes tools, and emits task.stopped', () => {
  const dir = makeTempDir();
  try {
    const sessionId = 'bd6bc3bc-aab6-42c9-b4d1-182719edbd65';
    const projDir = join(dir, 'projects', '-Users-test-demo');
    mkdirSync(projDir, { recursive: true });
    const file = join(projDir, `${sessionId}.jsonl`);
    const agentFile = join(projDir, 'agent-sub12345.jsonl');

    writeJsonl(agentFile, [
      { type: 'user', uuid: 'sub1', cwd: '/Users/test/demo', message: { role: 'user', content: 'subagent noise' } },
    ]);

    writeJsonl(file, [
      { type: 'api-request-blob', sessionId, message: { role: 'user', content: 'giant blob should be skipped' } },
      { type: 'user', uuid: 'm1', isMeta: true, isSidechain: false, cwd: '/Users/test/demo', message: { role: 'user', content: '<local-command-caveat>internal</local-command-caveat>' } },
      { type: 'user', uuid: 's1', isSidechain: true, cwd: '/Users/test/demo', message: { role: 'user', content: 'sidechain message' } },
      { type: 'user', uuid: 'u1', isSidechain: false, cwd: '/Users/test/demo', timestamp: '2026-12-20T10:00:00.000Z', message: { role: 'user', content: '帮我修复 auth.mjs 的 bug' } },
      { type: 'custom-title', sessionId, customTitle: '修复认证 Bug' },
      {
        type: 'assistant',
        uuid: 'a1',
        isSidechain: false,
        cwd: '/Users/test/demo',
        timestamp: '2026-12-20T10:00:05.000Z',
        message: {
          role: 'assistant',
          stop_reason: 'tool_use',
          content: [
            { type: 'thinking', thinking: 'secret thought' },
            { type: 'tool_use', id: 'tu1', name: 'Read', input: { file_path: '/Users/test/demo/src/auth.mjs' } },
            { type: 'tool_use', id: 'tu2', name: 'Edit', input: { file_path: '/Users/test/demo/src/auth.mjs', old_string: 'a', new_string: 'b' } },
            { type: 'tool_use', id: 'tu3', name: 'Bash', input: { description: 'Run unit tests', command: 'npm test' } },
          ],
        },
      },
      {
        type: 'user',
        uuid: 'u2',
        isSidechain: false,
        cwd: '/Users/test/demo',
        timestamp: '2026-12-20T10:00:06.000Z',
        message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'tu1', content: 'huge file contents...' }] },
      },
      {
        type: 'assistant',
        uuid: 'a2',
        isSidechain: false,
        cwd: '/Users/test/demo',
        timestamp: '2026-12-20T10:00:09.000Z',
        message: {
          role: 'assistant',
          stop_reason: 'end_turn',
          content: [{ type: 'text', text: '已经修复完成并通过测试。' }],
        },
      },
    ]);

    const events = [];
    const claude = new ClaudeCode({ claudeDir: dir, claudeBin: null, emit: (t, p) => events.push([t, p]) });
    claude.scan();
    claude.initialScan = false;

    const id = 'claude:' + sessionId;
    assert.equal(claude.summaries.size, 1);
    const summary = claude.summaries.get(id);
    assert.equal(summary.provider, 'claude');
    assert.equal(summary.title, '修复认证 Bug');
    assert.equal(summary.projectPath, '/Users/test/demo');
    assert.equal(summary.runState, 'idle');

    const items = claude.transcripts.get(id);
    assert.equal(items.length, 5);
    assert.equal(items[0].role, 'user');
    assert.equal(items[0].text, '帮我修复 auth.mjs 的 bug');
    assert.equal(items[1].text, '已分析 auth.mjs');
    assert.equal(items[2].text, '已修改 auth.mjs');
    assert.equal(items[3].text, '执行命令: Run unit tests');
    assert.equal(items[4].role, 'assistant');
    assert.equal(items[4].text, '已经修复完成并通过测试。');

    // Incremental append with fresh timestamp triggers transcript.delta and task.stopped
    const extra = JSON.stringify({
      type: 'assistant',
      uuid: 'a3',
      isSidechain: false,
      cwd: '/Users/test/demo',
      timestamp: new Date().toISOString(),
      message: { role: 'assistant', stop_reason: 'end_turn', content: [{ type: 'text', text: '补充验证完成' }] },
    });
    writeFileSync(file, extra + '\n', { flag: 'a' });
    claude.scan();

    assert.ok(events.some(([t, p]) => t === 'transcript.delta' && p.conversationId === id && p.items.length === 1));
    assert.ok(events.some(([t, p]) => t === 'task.stopped' && p.conversationId === id && p.summary.includes('补充验证完成')));

    // Newly discovered historical session file after startup MUST NOT replay old stops to Bark
    const oldSid = '11111111-2222-3333-4444-555555555555';
    const oldFile = join(projDir, `${oldSid}.jsonl`);
    const beforeStops = events.filter(([t]) => t === 'task.stopped').length;
    writeJsonl(oldFile, [
      { type: 'user', uuid: 'ou1', isSidechain: false, cwd: '/Users/test/demo', timestamp: '2026-10-01T10:00:00.000Z', message: { role: 'user', content: 'old question' } },
      { type: 'assistant', uuid: 'oa1', isSidechain: false, cwd: '/Users/test/demo', timestamp: '2026-10-01T10:01:00.000Z', message: { role: 'assistant', stop_reason: 'end_turn', content: [{ type: 'text', text: 'old answer 1' }] } },
      { type: 'assistant', uuid: 'oa2', isSidechain: false, cwd: '/Users/test/demo', timestamp: new Date().toISOString(), message: { role: 'assistant', stop_reason: 'end_turn', content: [{ type: 'text', text: 'old answer 2' }] } },
    ]);
    claude.scan();
    const afterStops = events.filter(([t]) => t === 'task.stopped').length;
    assert.equal(afterStops, beforeStops);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('ClaudeCode createConversation, sendMessage, cancel, security guards, and delete', async () => {
  const dir = makeTempDir();
  const workDir = makeTempDir('agy-claude-work-');
  try {
    const bin = createFakeClaude(dir);
    const claude = new ClaudeCode({ claudeDir: dir, claudeBin: bin, defaultCwd: workDir });
    claude.initialScan = false;

    assert.throws(
      () => claude.createConversation('hi', undefined, { permissionMode: 'bypassPermissions' }),
      /Invalid Claude permission mode/
    );

    const created = await claude.createConversation('你好 Claude', '测试会话', { cwd: workDir });
    assert.equal(created.ok, true);
    assert.equal(created.provider, 'claude');
    assert.ok(created.conversationId.startsWith('claude:'));

    // Wait briefly for fake claude process to finish and flush file
    for (let i = 0; i < 80 && claude.activeRuns.has(created.conversationId); i++) {
      await new Promise((r) => setTimeout(r, 50));
    }
    claude.scan();
    const items = claude.transcripts.get(created.conversationId) ?? [];
    assert.ok(items.some((i) => i.role === 'assistant' && i.text.includes('Echo: 你好 Claude')));

    // Follow-up message + cancel on hanging task
    const hang = await claude.sendMessage(created.conversationId, '__HANG__');
    assert.equal(hang.ok, true);
    assert.ok(claude.activeRuns.has(created.conversationId));
    const cancelled = claude.cancel(created.conversationId);
    assert.equal(cancelled.cancelled, true);

    for (let i = 0; i < 30 && claude.activeRuns.has(created.conversationId); i++) {
      await new Promise((r) => setTimeout(r, 40));
    }

    const fileBefore = claude.sessionFiles.get(created.conversationId);
    assert.ok(fileBefore && existsSync(fileBefore));
    const deleted = claude.deleteConversation(created.conversationId);
    assert.equal(deleted.deleted, true);
    assert.equal(existsSync(fileBefore), false);
    assert.equal(claude.summaries.has(created.conversationId), false);
    claude.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
    rmSync(workDir, { recursive: true, force: true });
  }
});

test('Approvals does not apply Antigravity Turbo mode to Claude Code hooks and recognizes Bash/Read', async () => {
  const dir = makeTempDir();
  try {
    const cfgPath = join(dir, 'config.json');
    writeFileSync(
      cfgPath,
      JSON.stringify({ userSettings: { permissionPreset: 'AGENT_PERMISSION_PRESET_TURBO' } }),
      'utf8'
    );
    const approvals = new Approvals({
      dataDir: dir,
      online: () => 0,
      emit: () => {},
      hostConfigPath: cfgPath,
    });

    // Antigravity hook honors host Turbo mode
    const agyRes = await approvals.request({
      provider: 'antigravity',
      toolCall: { name: 'run_command', args: { CommandLine: 'npm install' } },
    });
    assert.equal(agyRes.decision, 'allow');

    // Claude Code hook does NOT inherit Antigravity Turbo mode for mutating Bash commands
    const claudeBashOffline = await approvals.request({
      provider: 'claude',
      toolCall: { name: 'Bash', args: { command: 'npm install' } },
    });
    assert.equal(claudeBashOffline.decision, 'passthrough');

    // Claude Code read-only tool Read passes through without prompting
    const claudeRead = await approvals.request({
      provider: 'claude',
      toolCall: { name: 'Read', args: { file_path: '/tmp/a.txt' } },
    });
    assert.equal(claudeRead.decision, 'passthrough');

    // With an online mobile client, Claude Bash (default mode) still enters remote approval instead of inheriting Antigravity Turbo
    const onlineApprovals = new Approvals({
      dataDir: dir,
      online: () => 1,
      emit: () => {},
      hostConfigPath: cfgPath,
    });
    const claudeOnlinePending = onlineApprovals.request({
      provider: 'claude',
      permissionMode: 'default',
      toolCall: { name: 'Bash', args: { command: 'npm install' } },
    });
    const [pending] = onlineApprovals.list('pending');
    assert.ok(pending);
    onlineApprovals.decide(pending.id, { decision: 'deny' }, 'phone');
    assert.equal((await claudeOnlinePending).decision, 'deny');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('Bridge exposes claudeAvailable, gates claude by X-Client-Capabilities, and supports ping/ensureBridge/auxProxy', async () => {
  const dir = makeTempDir();
  const brainDir = join(dir, 'brain');
  const claudeDir = join(dir, 'claude');
  mkdirSync(brainDir, { recursive: true });
  mkdirSync(join(claudeDir, 'projects', '-tmp-proj'), { recursive: true });
  const sid = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
  writeJsonl(join(claudeDir, 'projects', '-tmp-proj', `${sid}.jsonl`), [
    { type: 'user', uuid: 'u1', cwd: '/tmp', message: { role: 'user', content: 'hello from claude' } },
    { type: 'assistant', uuid: 'a1', cwd: '/tmp', message: { role: 'assistant', stop_reason: 'end_turn', content: [{ type: 'text', text: 'hi there' }] } },
  ]);
  const bin = createFakeClaude(dir);
  const runtimePath = join(dir, 'runtime.json');
  const bridge = await startBridge({
    dataDir: dir,
    runtimePath,
    brainDir,
    claudeDir,
    claudeBin: bin,
    codex: false,
    deepseek: false,
    lanPort: 0,
    bonjour: false,
    remoteProxyPort: null,
  });
  let proxy;
  try {
    const probe = await probeBridge(runtimePath);
    assert.equal(probe.alive, true);
    assert.equal(probe.info.lanPort, bridge.lanPort);

    const ensured = await ensureBridge({ dataDir: dir, runtimePath });
    assert.equal(ensured.ok, true);
    assert.equal(ensured.started, false);

    // Pair a test device
    const startPair = bridge.auth.startPairing('127.0.0.1', bridge.lanPort, null);
    const paired = bridge.auth.pair({
      pairCode: startPair.code,
      deviceName: 'Test iPhone',
      deviceType: 'ios',
      devicePublicId: 'ios-test-device-1',
    });

    const getJson = (port, path, headers = {}) =>
      new Promise((resolve, reject) => {
        http.get({ hostname: '127.0.0.1', port, path, headers }, (res) => {
          let data = '';
          res.on('data', (c) => (data += c));
          res.on('end', () => resolve({ status: res.statusCode, body: JSON.parse(data) }));
        }).on('error', reject);
      });

    const authHeaders = { authorization: `Bearer ${paired.deviceToken}` };
    const statusRes = await getJson(bridge.lanPort, '/api/v1/status', authHeaders);
    assert.equal(statusRes.status, 200);
    assert.equal(statusRes.body.claudeAvailable, true);

    const legacyConvs = await getJson(bridge.lanPort, '/api/v1/conversations', authHeaders);
    assert.equal(legacyConvs.body.conversations.some((c) => c.provider === 'claude'), false);

    const modernConvs = await getJson(bridge.lanPort, '/api/v1/conversations', {
      ...authHeaders,
      'x-client-capabilities': 'deepseek,claude',
    });
    assert.equal(modernConvs.body.conversations.some((c) => c.id === 'claude:' + sid), true);

    // Verify Aux Proxy forwards to running primary bridge
    proxy = await startAuxProxy({
      port: 0,
      targetPort: bridge.lanPort,
      targetTls: false,
      runtimePath,
    });
    const proxyHealth = await getJson(proxy.port, '/api/v1/health');
    assert.equal(proxyHealth.status, 200);
    assert.equal(proxyHealth.body.bridgeId, bridge.auth.bridgeId);
  } finally {
    await proxy?.close();
    await bridge.close();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('未安装 Claude 时独立报错，技能不串入其他引擎且 Codex 仍可发送', async t => {
  const dir = makeTempDir();
  const claudeDir = join(dir, 'claude');
  const c = new Conversations({ brainDir: dir, skillsHome: dir, claudeDir, claudeBin: false,
    codexDir: join(dir, 'codex'), emit() {} });
  t.after(() => { c.close(); rmSync(dir, { recursive: true, force: true }); });
  const skill = join(claudeDir, 'skills', 'only-claude');
  mkdirSync(skill, { recursive: true });
  writeFileSync(join(skill, 'SKILL.md'), '---\nname: only-claude\n---\n');
  assert.deepEqual(c.listSkills(true, 'claude').skills.map(s => s.name), ['only-claude']);
  assert.deepEqual(c.listSkills(true, 'codex').skills, []);
  assert.equal(c.claudeAvailable, false);
  await assert.rejects(c.createConversation('test', '', { provider: 'claude' }), { code: 'CLAUDE_UNAVAILABLE', status: 503 });
  c.codex.createConversation = prompt => ({ ok: true, prompt });
  assert.deepEqual(await c.createConversation('hello', '', { provider: 'codex' }), { ok: true, prompt: 'hello' });
});

test('Claude 停止后继续使用原会话，拒绝排队与即时引导', async t => {
  const dir = makeTempDir();
  const c = new Conversations({ brainDir: dir, claudeDir: dir, claudeBin: createFakeClaude(dir), emit() {} });
  t.after(() => { c.close(); rmSync(dir, { recursive: true, force: true }); });
  const { conversationId: id } = await c.createConversation('__HANG__', '', {
    provider: 'claude', cwd: dir, permissionMode: 'plan',
  });
  for (const delivery of ['queue', 'steer']) await assert.rejects(c.sendMessage(id, 'blocked', { delivery }));
  const old = c.claude.activeRuns.get(id);
  await assert.rejects(c.sendMessage(id, 'blocked', { delivery: 'restart', permissionMode: 'bypassPermissions' }), {
    status: 400, code: 'INVALID_REQUEST', message: /Claude permission mode/,
  });
  assert.equal(c.claude.activeRuns.get(id), old);
  assert.equal(old.child.signalCode, null);
  assert.equal(c.claude.summaries.get(id).runState, 'running');

  const launch = t.mock.method(c.claude, 'launch');
  const next = await c.sendMessage(id, 'resume-test', { delivery: 'restart', model: 'sonnet', permissionMode: 'plan' });
  assert.equal(next.conversationId, id);
  assert.equal(launch.mock.callCount(), 1);
  const [args] = launch.mock.calls[0].arguments;
  assert.equal(args[args.indexOf('--permission-mode') + 1], 'plan');
  assert.equal(args[args.indexOf('--model') + 1], 'sonnet');
  const run = c.claude.activeRuns.get(id);
  if (run) await new Promise(resolve => run.child.once('close', resolve));
  assert.equal(c.claude.summaries.get(id).runState, 'idle');
  assert.equal(c.claude.transcripts.get(id).filter(m => m.text === 'Echo: resume-test').length, 1);
});
