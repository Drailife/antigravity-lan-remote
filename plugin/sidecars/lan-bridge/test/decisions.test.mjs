import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, utimesSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { Approvals } from '../src/approvals.mjs';
import { Questions } from '../src/questions.mjs';

function fixture(t, options = {}) {
  const dataDir = mkdtempSync(join(tmpdir(), 'agy-decide-'));
  t.after(() => rmSync(dataDir, { recursive: true, force: true }));
  const events = [];
  const config = {
    dataDir,
    hostConfigPath: join(dataDir, 'host-config.json'),
    online: () => 1,
    approvalTimeoutMs: 500,
    emit: (type, payload) => events.push({ type, payload }),
    ...options,
  };
  return { queue: new Approvals(config), config, events };
}
function hook(name, args = {}) {
  return {
    conversationId: 'conv',
    cwd: '/project',
    workspacePaths: ['/project'],
    toolCall: { name, args },
  };
}
const cmd = (command) => hook('run_command', { command });

test('deny, Turbo, and read-only rules precede offline/Desk ask fallback for mutating tools', async (t) => {
  const { queue } = fixture(t, { online: () => 0 });
  assert.equal((await queue.request(hook('read_file'))).decision, 'allow');
  assert.equal((await queue.request(hook('update_focus'))).decision, 'allow');
  assert.equal((await queue.request(cmd('npm test'))).decision, 'ask');
  assert.deepEqual(await queue.request(hook('write_file', { Path: '/project/a.txt' })), {
    decision: 'allow', reason: 'Workspace edit allowed while no remote client online',
  });
  const { queue: q } = fixture(t);
  assert.equal((await q.request(hook('read_file'))).decision, 'allow');
  assert.equal((await q.request(hook('update_focus'))).decision, 'allow');
  assert.equal((await q.request(cmd('git status'))).decision, 'allow');
  assert.equal((await q.request(cmd('rm -rf /'))).decision, 'deny');
  q.updateRules({ projectOverrides: { '/project': { denyCommandPatterns: ['^git'] } } });
  assert.equal((await q.request(cmd('git status'))).decision, 'deny');
  q.setMode('desk');
  assert.equal((await q.request(cmd('rm -rf /'))).decision, 'deny');
  assert.equal((await q.request(hook('update_focus'))).decision, 'allow');
  assert.equal((await q.request(cmd('npm test'))).decision, 'ask');
});
test('expanded read-only defaults allow Antigravity and defer to Claude and Codex rules', (t) => {
  const { queue } = fixture(t);
  for (const [provider, names, decision, reason] of [
    ['antigravity', [
      'view_file_outline', 'view_code_item', 'command_status', 'read_terminal', 'read_url_content',
      'manage_task', 'manage_subagents', 'invoke_subagent', 'define_subagent', 'send_message',
      'schedule', 'ask_question', 'search_marketplace', 'list_plugin_accounts', 'notify_user',
      'task_boundary', 'mcp_agy-fast_fast_batch_search', 'mcp_agy-fast_fast_quick_outline',
      'mcp_agy-fast_fast_read_slices',
    ], 'allow', 'Auto-allowed by LAN Remote rule'],
    ['claude', [
      'Agent', 'Task', 'TaskCreate', 'TaskUpdate', 'TaskOutput', 'TaskStop', 'TodoWrite', 'Skill',
      'ToolSearch', 'AskUserQuestion', 'EnterPlanMode', 'ExitPlanMode', 'ListMcpResourcesTool',
      'ReadMcpResourceTool',
    ], 'passthrough', 'Auto-passed by LAN Remote rule'],
    ['codex', ['Read', 'shell_command'], 'passthrough', 'Auto-passed by LAN Remote rule'],
  ]) {
    for (const name of names) {
      assert.deepEqual(queue.request({ ...hook(name, { command: 'git status' }), provider }),
        { decision, reason }, name);
    }
  }
  assert.deepEqual(queue.request({ ...cmd('git status'), provider: 'claude' }), {
    decision: 'passthrough', reason: 'Auto-passed by LAN Remote rule',
  });
  assert.deepEqual(queue.list(), []);
});

test('Claude and Codex host bypass precedes LAN allow rules and follows hard deny', (t) => {
  const { queue, config } = fixture(t);
  writeFileSync(config.hostConfigPath, JSON.stringify({
    userSettings: { permissionPreset: 'AGENT_PERMISSION_PRESET_TURBO' },
  }));
  queue.updateRules({ autoApproveSafe: true });
  const denied = { decision: 'deny', reason: 'Blocked by LAN Remote policy' };
  for (const [host, request, reason] of [
    [{ provider: 'claude', permissionMode: 'bypassPermissions' }, cmd('git status'),
      'Claude Code bypassPermissions mode active'],
    [{ provider: 'claude', permissionMode: 'dontAsk' }, cmd('npm test'),
      'Claude Code dontAsk mode active'],
    [{ provider: 'claude', permissionMode: 'acceptEdits' }, hook('NotebookEdit', { notebook_path: 'a.ipynb' }),
      'Claude Code acceptEdits mode active'],
    [{ provider: 'codex', permissionMode: 'bypassPermissions' }, cmd('npm test'),
      'Codex approval bypass active'],
    [{ provider: 'codex', approvalPolicy: 'never' }, cmd('npm test'), 'Codex approval bypass active'],
  ]) {
    assert.deepEqual(queue.request({ ...request, ...host }), { decision: 'passthrough', reason });
    assert.deepEqual(queue.request({ ...cmd('rm -rf /'), ...host }), denied);
  }
  queue.updateRules({ projectOverrides: { '/project': { denyCommandPatterns: ['^git'] } } });
  assert.deepEqual(queue.request({ ...cmd('git status'), provider: 'codex', approvalPolicy: 'never' }), denied);
  queue.setMode('desk');
  for (const provider of ['claude', 'codex']) {
    assert.deepEqual(queue.request({ ...cmd('npm test'), provider }), {
      decision: 'allow', reason: 'Auto-approved non-high-risk action',
    });
  }
  assert.deepEqual(queue.list(), []);
});

test('host permission bypass can be disabled globally or per project', async (t) => {
  const { queue } = fixture(t);
  const request = { ...cmd('npm test'), provider: 'codex', approvalPolicy: 'never' };
  queue.updateRules({ respectHostTurboMode: false });
  const globallyDisabled = queue.request(request);
  queue.decide(queue.list()[0].id, { decision: 'allow' }, 'phone');
  assert.equal((await globallyDisabled).decision, 'allow');

  queue.updateRules({ projectOverrides: { '/project': { respectHostTurboMode: true } } });
  assert.deepEqual(queue.request(request), { decision: 'passthrough', reason: 'Codex approval bypass active' });

  queue.updateRules({
    respectHostTurboMode: true,
    projectOverrides: { '/project': { respectHostTurboMode: false } },
  });
  const projectDisabled = queue.request({ ...request, provider: 'claude', permissionMode: 'dontAsk' });
  queue.decide(queue.list()[0].id, { decision: 'deny' }, 'phone');
  assert.equal((await projectDisabled).decision, 'deny');
});

test('acceptEdits only bypasses review for known, non-delete workspace targets', async (t) => {
  const { queue } = fixture(t);
  const host = { provider: 'claude', permissionMode: 'acceptEdits' };
  for (const request of [
    hook('Edit', { file_path: 'a.txt' }),
    hook('Write', { file_path: 'a.txt' }),
    hook('MultiEdit', { edits: [{ path: 'a.txt' }, { path: '/project/b.txt' }] }),
  ]) {
    assert.deepEqual(queue.request({ ...request, ...host }), {
      decision: 'passthrough', reason: 'Claude Code acceptEdits mode active',
    });
  }
  for (const request of [
    { ...cmd('npm test'), ...host },
    { ...hook('Edit', { file_path: '../elsewhere' }), ...host },
    { ...hook('Edit', { file_path: 'a.txt' }), ...host, workspacePaths: [] },
    { ...hook('delete_file', { path: 'a.txt' }), ...host },
    { ...cmd('npm test'), provider: 'claude', permissionMode: 'default' },
    { ...cmd('npm test'), provider: 'claude', permissionMode: ['dontAsk'] },
    { ...cmd('npm test'), provider: 'codex', approvalPolicy: 'on-request' },
    { ...cmd('npm test'), provider: 'codex', approvalPolicy: ['never'] },
  ]) {
    const result = queue.request(request);
    const [approval] = queue.list();
    assert.ok(approval, JSON.stringify(request));
    queue.decide(approval.id, { decision: 'ask' }, 'phone');
    assert.deepEqual(await result, { decision: 'ask', reason: 'Deferred to Mac' });
  }
});

test('missing tool names use host fallback only in Desk mode or while offline', (t) => {
  let online = true;
  const { queue } = fixture(t, { online: () => online });
  for (const [provider, decision] of [
    [undefined, 'ask'], ['', 'ask'], [7, 'ask'], ['other', 'ask'],
    ['claude', 'passthrough'], ['codex', 'passthrough'],
  ]) {
    const request = { provider, toolCall: { name: 42 } };
    assert.throws(() => queue.request(request), { status: 400, message: 'Missing toolCall.name' });
    online = false;
    assert.deepEqual(queue.request(request), { decision, reason: 'No remote client online' });
    queue.setMode('desk');
    assert.deepEqual(queue.request(request), { decision, reason: 'Desk mode active' });
    queue.setMode('remote');
    online = true;
  }
});
test('rule updates reject invalid, excessive and overlong regexes, including overrides, atomically', (t) => {
  const { queue, config } = fixture(t);
  queue.updateRules({ allowCommandPatterns: ['^ok$'] });
  for (const patch of [
    { denyCommandPatterns: ['['] },
    { allowCommandPatterns: ['a'.repeat(257)] },
    { highRiskPatterns: Array(101).fill('x') },
    { projectOverrides: { '/x': { allowCommandPatterns: ['('] } } },
  ])
    assert.throws(() => queue.updateRules(patch), { status: 400, code: 'INVALID_REQUEST' });
  assert.deepEqual(new Approvals(config).rules, queue.rules);
  assert.deepEqual(queue.rules.allowCommandPatterns, ['^ok$']);
});
test('approval payload redacts nested credentials and truncates preview before broadcast', async (t) => {
  const { queue, events } = fixture(t);
  const secret = 'neverExposeMe123';
  const wait = queue.request(
    hook('run_command', {
      CommandLine:
        'sudo TOKEN="two words" API_KEY=' +
        secret +
        ' Bearer ' +
        secret +
        ' sk-' +
        secret +
        ' ghp_' +
        secret +
        ' AIza' +
        secret +
        ' ' +
        'x'.repeat(300),
      nested: { PASSWORD: secret },
    })
  );
  const a = events.find((e) => e.type === 'approval.requested').payload;
  assert.equal(a.riskLevel, 'high');
  assert.ok(!JSON.stringify(a).includes(secret));
  assert.ok(!JSON.stringify(a).includes('two words'));
  assert.ok(a.redactedPreview.length <= 240 && a.summary.includes('[REDACTED]'));
  assert.throws(() => queue.decide(a.id, { decision: 'other' }, 'phone'), { status: 400 });
  queue.decide(a.id, { decision: 'deny' }, 'phone');
  assert.equal((await wait).decision, 'deny');
  assert.throws(() => queue.decide(a.id, { decision: 'allow' }, 'watch'), { status: 409 });
});
test('default command allowlist cannot authorize compound commands, redirect writes or git branch changes', async (t) => {
  const { queue } = fixture(t);
  for (const command of [
    'ls && echo changed',
    'git status > output',
    'git branch -D topic',
    'git diff --output=file',
  ]) {
    const result = queue.request(cmd(command));
    const [a] = queue.list('pending');
    assert.ok(a, command);
    queue.decide(a.id, { decision: 'ask' }, 'phone');
    await result;
  }
});
test('autoApproveSafe allows ordinary actions but reviews risky commands and workspace escapes', async (t) => {
  const { queue } = fixture(t);
  queue.updateRules({ autoApproveSafe: true });
  assert.equal((await queue.request(hook('write_file', { TargetFile: '/project/a.txt' }))).decision, 'allow');
  assert.equal((await queue.request(cmd('npm test'))).decision, 'allow');

  for (const request of [
    cmd('rm -rf build'),
    hook('write_file', { TargetFile: '../project2/a.txt' }),
    hook('write_file', { Path: '/other/a.txt' }),
    hook('mcp_agy-fast_fast_apply_edits', { edits: [{ path: 'a.txt' }, { path: '../project2/b.txt' }] }),
  ]) {
    const result = queue.request(request);
    const [approval] = queue.list('pending');
    assert.equal(approval?.riskLevel, 'high', JSON.stringify(request.toolCall));
    queue.decide(approval.id, { decision: 'ask' }, 'phone');
    assert.equal((await result).decision, 'ask');
  }
});
test('Desk and offline allow only Antigravity workspace edits with known safe targets by default', (t) => {
  const { queue } = fixture(t, { online: () => false });
  const batch = (args) => hook('mcp_agy-fast_fast_apply_edits', args);
  for (const [mode, reason] of [['remote', 'No remote client online'], ['desk', 'Desk mode active']]) {
    queue.setMode(mode);
    for (const request of [
      { ...hook('edit_file', { path: 'a.txt' }), provider: 7 },
      hook('replace_file_content', { target_file: '/project/a.txt' }),
      { ...batch({ edits: [{ path: 'a.txt' }, { path: '/another-root/b.txt' }] }),
        workspacePaths: ['/project', '/another-root'] },
      batch({ path: 'a.txt', edits: [{ path: '/other/b.txt' }] }),
    ]) {
      assert.deepEqual(queue.request(request), {
        decision: 'allow', reason: 'Workspace edit allowed while ' + reason.toLowerCase(),
      });
    }
    for (const request of [
      cmd('npm test'),
      cmd('rm -rf build'),
      hook('write_file', { path: '/project/sudo/a.txt' }),
      hook('delete_file', { path: 'a.txt' }),
      { ...hook('write_file', { path: 'a.txt' }), provider: 'other' },
      { ...hook('write_file', { path: 'a.txt' }), workspacePaths: [] },
      batch({ path: '/project2/a.txt', edits: [{ path: 'b.txt' }] }),
      batch({ edits: [{ path: 'a.txt' }, { path: '/project2/b.txt' }] }),
      batch({ edits: [{ path: 'a.txt' }, { path: '../project2/b.txt' }] }),
      batch({ edits: [] }),
      batch({ edits: { path: 'a.txt' } }),
      ...[null, 'a.txt', {}, { path: 7 }, { path: '' }]
        .map((invalid) => batch({ edits: [{ path: 'a.txt' }, invalid] })),
    ]) {
      assert.deepEqual(queue.request(request), { decision: 'ask', reason }, JSON.stringify(request));
    }
  }
  queue.updateRules({ autoApproveSafe: true });
  assert.deepEqual(queue.request(hook('delete_file', { path: 'a.txt' })), {
    decision: 'allow', reason: 'Auto-approved non-high-risk action',
  });
});

test('pending approvals retain provider fallback for timeout, late decisions, abort, and Desk release', async (t) => {
  const { queue } = fixture(t, { approvalTimeoutMs: 100 });
  t.mock.timers.enable({ apis: ['Date', 'setTimeout'], now: 1000 });
  const hosts = [['antigravity', 'ask'], ['claude', 'passthrough'], ['codex', 'passthrough']];
  const timeoutReason = 'Approval timed out; deferred to Mac';
  for (const [provider, decision] of hosts) {
    const request = { ...hook('edit_file', { path: 'a.txt' }), provider };
    const timer = queue.request(request);
    t.mock.timers.tick(100);
    assert.deepEqual(await timer, { decision, reason: timeoutReason });
    assert.equal(queue.list('recent')[0].status, 'expired');

    const late = queue.request(request);
    t.mock.timers.setTime(Date.now() + 100);
    assert.throws(() => queue.decide(queue.list()[0].id, { decision: 'allow' }, 'phone'), { status: 409 });
    assert.deepEqual(await late, { decision, reason: timeoutReason });
    assert.equal(queue.list('recent')[0].status, 'expired');

    const controller = new AbortController();
    const abort = queue.request(request, controller.signal);
    controller.abort();
    const aborted = { decision, reason: 'Hook disconnected' };
    assert.deepEqual(await abort, aborted);
    assert.deepEqual(await queue.request(request, controller.signal), aborted);
    assert.equal(queue.list('recent')[0].status, 'deferred_to_mac');
  }

  const pending = hosts.map(([provider]) => queue.request({ ...cmd('npm test'), provider }));
  assert.deepEqual(queue.setMode('desk', false), { mode: 'desk', deferredCount: 0 });
  assert.equal(queue.list().length, hosts.length);
  assert.deepEqual(queue.setMode('desk'), { mode: 'desk', deferredCount: hosts.length });
  assert.deepEqual(await Promise.all(pending), hosts.map(([, decision]) => ({
    decision, reason: 'Switched to Desk Mode',
  })));
  assert.deepEqual(queue.list(), []);
  for (const approval of queue.list('recent').slice(0, hosts.length)) {
    assert.equal(approval.status, 'deferred_to_mac');
    assert.equal(approval.resolvedBy, 'mac');
    assert.equal(approval.decision, 'ask');
  }
});

test('batch edits enforce deny/high-risk rules and symlinks cannot escape workspace containment', async (t) => {
  const { queue, events } = fixture(t, { online: () => false });
  queue.updateRules({ denyCommandPatterns: ['\\.env$'] });
  assert.deepEqual(
    queue.request(hook('mcp_agy-fast_fast_apply_edits', { edits: [{ path: '/project/a.txt' }, { path: '/project/.env' }] })),
    { decision: 'deny', reason: 'Blocked by LAN Remote policy' }
  );
  assert.deepEqual(
    queue.request(hook('mcp_agy-fast_fast_apply_edits', { edits: [{ path: '/project/a.txt' }, { path: '/project/sudo/b.txt' }] })),
    { decision: 'ask', reason: 'No remote client online' }
  );

  const sandbox = mkdtempSync(join(tmpdir(), 'agy-symlink-'));
  t.after(() => rmSync(sandbox, { recursive: true, force: true }));
  const workspace = join(sandbox, 'workspace');
  const outsideDir = join(sandbox, 'outside');
  mkdirSync(workspace);
  mkdirSync(outsideDir);
  symlinkSync(outsideDir, join(workspace, 'escape-link'));
  assert.deepEqual(
    queue.request({
      conversationId: 'conv',
      cwd: workspace,
      workspacePaths: [workspace],
      toolCall: { name: 'write_file', args: { Path: join(workspace, 'escape-link', 'secret.txt') } },
    }),
    { decision: 'ask', reason: 'No remote client online' }
  );

  // Verify public approval.resolved events never expose internal 'passthrough' to mobile clients
  const { queue: liveQueue, events: liveEvents } = fixture(t, { approvalTimeoutMs: 10 });
  const pending = liveQueue.request({ ...cmd('npm test'), provider: 'claude' });
  assert.equal((await pending).decision, 'passthrough');
  const resolved = liveEvents.find((e) => e.type === 'approval.resolved')?.payload;
  assert.equal(resolved?.decision, 'ask');
  assert.equal(liveQueue.list('recent')[0]?.decision, 'ask');
  assert.equal(events.length, 0);
});
test('workspace escape is high risk, mode switch releases all waiters, timeout asks', async (t) => {
  const { queue } = fixture(t, { approvalTimeoutMs: 15 });
  const first = queue.request(hook('write_file', { TargetFile: '../project2/file' }));
  const second = queue.request(cmd('npm test'));
  assert.deepEqual(
    queue
      .list('pending')
      .map((a) => a.riskLevel)
      .sort(),
    ['high', 'medium']
  );
  assert.equal(queue.setMode('desk', false).deferredCount, 0);
  assert.equal(queue.setMode('desk').deferredCount, 2);
  for (const r of await Promise.all([first, second]))
    assert.deepEqual(r, { decision: 'ask', reason: 'Switched to Desk Mode' });
  queue.setMode('remote');
  assert.equal((await queue.request(hook('custom'))).decision, 'ask');
  assert.equal(queue.list('recent')[0].status, 'expired');
});
test('remember exact escaped command and tool across restart; history bounded to 50', async (t) => {
  const { queue, config } = fixture(t);
  for (const h of [cmd('build a.b[1]'), cmd('echo hello\n'), hook('inspect_work')]) {
    const result = queue.request(h);
    queue.decide(queue.list('pending')[0].id, { decision: 'allow', rememberRule: true }, 'phone');
    await result;
    assert.equal((await new Approvals(config).request(h)).decision, 'allow');
  }
  assert.ok(queue.rules.allowCommandPatterns.every((pattern) => !/[\r\n]/.test(pattern)));
  for (let i = 0; i < 51; i++) {
    const result = queue.request(cmd('build axb1'));
    queue.decide(queue.list('pending')[0].id, { decision: 'deny' }, 'watch');
    await result;
  }
  assert.equal(queue.list('recent').length, 50);
});
test('remembering a command with a credential leaves rules unchanged and allows single approval', async (t) => {
  const { queue } = fixture(t);
  const rulesPath = queue.path;
  queue.updateRules({ allowCommandPatterns: ['^build$'] });
  const before = readFileSync(rulesPath, 'utf8');
  const result = queue.request(cmd('API_KEY=test-value npm test'));
  const [{ id }] = queue.list('pending');

  assert.throws(() => queue.decide(id, { decision: 'allow', rememberRule: true }, 'phone'), {
    status: 400,
    message: /敏感信息.*单次批准/,
  });
  assert.equal(queue.list('pending')[0]?.id, id);
  assert.deepEqual(queue.rules.allowCommandPatterns, ['^build$']);
  assert.equal(readFileSync(rulesPath, 'utf8'), before);

  queue.decide(id, { decision: 'allow', rememberRule: false }, 'phone');
  assert.equal((await result).decision, 'allow');
  assert.equal(readFileSync(rulesPath, 'utf8'), before);
});
test('questions defer offline or at desk, validate answers, resolve once, and time out', async () => {
  const q = new Questions({ emit: () => {} });
  const body = { question: 'Which?', options: ['a', 'b'] };
  for (const [mode, online] of [
    ['desk', 1],
    ['remote', 0],
  ])
    assert.deepEqual(await q.request(body, mode, online), {
      status: 'deferred_to_mac',
      selectedOption: null,
      freeText: '',
    });
  const wait = q.request(body, 'remote', 1);
  const [{ id }] = q.list();
  assert.throws(() => q.answer(id, { selectedOption: 'c' }), { status: 400 });
  assert.throws(() => q.answer(id, { freeText: 'other' }), { status: 400 });
  q.answer(id, { selectedOption: 'a' });
  assert.deepEqual(await wait, { status: 'answered', selectedOption: 'a', freeText: '' });
  assert.throws(() => q.answer(id, { selectedOption: 'b' }), {
    code: 'QUESTION_ALREADY_ANSWERED',
    status: 409,
  });
  const free = q.request({ ...body, allowFreeText: true }, 'remote', 1);
  q.answer(q.list()[0].id, { freeText: 'custom' });
  assert.equal((await free).freeText, 'custom');
  assert.equal((await q.request({ ...body, timeoutSec: 0.01 }, 'remote', 1)).status, 'timeout');
});

test('default allow rule requires the whole executable or git subcommand name', async (t) => {
  const { queue } = fixture(t);
  for (const command of ['ls-custom', 'git status-custom']) {
    const wait = queue.request(cmd(command));
    const approval = queue.list()[0];
    assert.ok(approval, command + ' requires review');
    queue.decide(approval.id, { decision: 'ask' }, 'phone');
    await wait;
  }
});

test('desk transition still releases every hook if one deadline passed before the timer fired', async (t) => {
  const { queue } = fixture(t, { approvalTimeoutMs: 100 });
  t.mock.timers.enable({ apis: ['Date'], now: 1000 });
  const first = queue.request(cmd('build one'));
  t.mock.timers.setTime(1050);
  const second = queue.request(cmd('build two'));
  t.mock.timers.setTime(1100);
  queue.setMode('desk');
  assert.deepEqual(
    (await Promise.all([first, second])).map((r) => r.decision),
    ['ask', 'ask']
  );
  assert.equal(queue.list().length, 0);
});

test('host Turbo mode delegates to Antigravity without prompting mobile, while preserving hard deny and toggle control', async (t) => {
  const { queue, config, events } = fixture(t);
  const hostPath = config.hostConfigPath;
  const writeHost = (userSettings, mtimeSec) => {
    writeFileSync(hostPath, JSON.stringify({ userSettings }));
    utimesSync(hostPath, mtimeSec, mtimeSec);
  };

  // 1. Full Turbo preset auto-allows commands, writes, and update_focus even in Desk mode or offline
  writeHost({ permissionPreset: 'AGENT_PERMISSION_PRESET_TURBO' }, 1_700_000_010);
  assert.equal(queue.isHostTurboActive(), true);
  assert.equal((await queue.request(cmd('npm test'))).decision, 'allow');
  assert.equal((await queue.request(hook('update_focus'))).decision, 'allow');
  assert.equal((await queue.request(hook('write_file', { Path: '/project/a.txt' }))).decision, 'allow');
  queue.setMode('desk');
  assert.equal((await queue.request(cmd('npm test'))).decision, 'allow');
  assert.equal((await queue.request(hook('update_focus'))).decision, 'allow');
  queue.setMode('remote');
  assert.equal(events.filter((e) => e.type === 'approval.requested').length, 0);

  // 2. Hard deny blacklist still wins even in Turbo mode
  assert.equal((await queue.request(cmd('rm -rf /'))).decision, 'deny');

  // 3. Disabling respectHostTurboMode restores mobile approval prompts
  queue.updateRules({ respectHostTurboMode: false });
  const forcedWait = queue.request(cmd('npm test'));
  assert.equal(queue.list().length, 1);
  queue.decide(queue.list()[0].id, { decision: 'allow' }, 'phone');
  assert.equal((await forcedWait).decision, 'allow');

  // 4. Re-enabling with command-only EAGER policy auto-allows commands but still prompts non-command writes
  queue.updateRules({ respectHostTurboMode: true });
  writeHost(
    { permissionPreset: 'AGENT_PERMISSION_PRESET_STANDARD', autoExecutionPolicy: 'CASCADE_COMMANDS_AUTO_EXECUTION_EAGER' },
    1_700_000_020
  );
  assert.equal((await queue.request(cmd('npm test'))).decision, 'allow');
  const writeWait = queue.request(hook('write_file', { Path: '/project/b.txt' }));
  assert.equal(queue.list().length, 1);
  queue.decide(queue.list()[0].id, { decision: 'allow' }, 'phone');
  assert.equal((await writeWait).decision, 'allow');

  // 5. Turning Turbo off in host config immediately resumes normal mobile approvals via mtime reload
  writeHost(
    { permissionPreset: 'AGENT_PERMISSION_PRESET_STANDARD', autoExecutionPolicy: 'CASCADE_COMMANDS_AUTO_EXECUTION_OFF' },
    1_700_000_030
  );
  assert.equal(queue.isHostTurboActive(), false);
  const normalWait = queue.request(cmd('npm test'));
  assert.equal(queue.list().length, 1);
  queue.decide(queue.list()[0].id, { decision: 'deny' }, 'watch');
  assert.equal((await normalWait).decision, 'deny');
});
