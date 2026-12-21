import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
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
  assert.equal((await queue.request(hook('write_file', { Path: '/project/a.txt' }))).decision, 'ask');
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
  ]) {
    const result = queue.request(request);
    const [approval] = queue.list('pending');
    assert.equal(approval?.riskLevel, 'high', JSON.stringify(request.toolCall));
    queue.decide(approval.id, { decision: 'ask' }, 'phone');
    assert.equal((await result).decision, 'ask');
  }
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
