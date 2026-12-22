import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import {
  cpSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  readlinkSync,
  realpathSync,
  rmSync,
  statSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  formatCodexPreToolOutput,
  normalizeCodexHookInput,
} from '../../../hooks/codex-hook.mjs';

const repo = fileURLToPath(new URL('../../../../', import.meta.url));
const native = join(repo, 'plugins/codex');
const adapter = join(repo, 'plugin/hooks/codex-hook.mjs');
const pluginName = 'antigravity-lan-remote';
const toolInput = { session_id: 'session-a', cwd: '/work/project', tool_name: 'Bash', tool_input: { command: 'pwd' } };
const events = { SessionStart: 'session-start', PreToolUse: 'pre-tool-use', PostToolUse: 'post-tool-use', Stop: 'stop' };

function temp(t) {
  const path = realpathSync(mkdtempSync(join(tmpdir(), "agy codex plugin 'test'-")));
  t.after(() => rmSync(path, { recursive: true, force: true }));
  return path;
}

function write(path, data, mode) {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, typeof data === 'string' ? data : JSON.stringify(data), { mode });
  return path;
}

function read(path) {
  return readFileSync(path, 'utf8');
}

function readJson(path) {
  return JSON.parse(read(path));
}

function backups(path) {
  return readdirSync(dirname(path)).filter((name) => name.startsWith(basename(path) + '.bak.'))
    .sort().map((name) => join(dirname(path), name));
}

function run(bin, args, { env = {}, cwd, stdin } = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(bin, args, {
      cwd,
      env: { ...process.env, ...env },
      timeout: 12000,
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    let stdout = '';
    let stderr = '';
    child.stdout.setEncoding('utf8').on('data', (data) => { stdout += data; });
    child.stderr.setEncoding('utf8').on('data', (data) => { stderr += data; });
    child.once('error', reject);
    child.once('close', (code, signal) => {
      if (code !== 0) return reject(new Error(`${bin} exited ${code ?? signal}: ${stderr}`));
      resolve(stdout);
    });
    child.stdin.on('error', reject);
    child.stdin.end(stdin);
  });
}

async function hook(event, runtimePath, stdin = JSON.stringify(toolInput), options = {}) {
  return JSON.parse(await run(process.execPath, [adapter, event], {
    stdin,
    ...options,
    env: {
      AGY_REMOTE_RUNTIME_PATH: runtimePath,
      ANTIGRAVITY_EXECUTABLE_DATA_DIR: dirname(runtimePath),
      ...options.env,
    },
  }));
}

async function mockBridge(t, dir, reply) {
  const requests = [];
  const server = createServer(async (req, res) => {
    let body = '';
    for await (const chunk of req) body += chunk;
    requests.push({ path: req.url, method: req.method, secret: req.headers['x-bridge-ipc-secret'], body: JSON.parse(body) });
    reply(req.url, res);
  });
  t.after(() => {
    server.closeAllConnections();
    return new Promise((done) => server.close(done));
  });
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  const runtime = { ipcPort: server.address().port, ipcSecret: 'test-ipc-secret' };
  return { requests, runtimePath: write(join(dir, 'runtime.json'), runtime), runtime };
}

function fixture(t) {
  const folder = temp(t);
  const checkout = join(folder, "checkout 'with $spaces");
  const userHome = join(folder, "user 'with $spaces");
  const installer = join(checkout, 'scripts/install-native-plugins.sh');
  write(installer, read(join(repo, 'scripts/install-native-plugins.sh')), 0o755);
  cpSync(native, join(checkout, 'plugins/codex'), { recursive: true });
  const claude = join(checkout, 'plugins/claude-code');
  const claudeHooks = Object.fromEntries(Object.entries(events).map(([event, arg]) => [event, [{
    hooks: [{ type: 'command', command: '${CLAUDE_PLUGIN_ROOT}/hooks/run-hook.sh', args: [arg] }],
  }]]));
  write(join(claude, 'hooks/hooks.json'), { hooks: claudeHooks });
  write(join(claude, 'hooks/run-hook.sh'),
    '#!/bin/sh\n[ -d "$AGY_REMOTE_BRIDGE_ROOT/hooks" ] || exit 1\nprintf "%s\\n" "$1"\n', 0o755);
  const bridge = join(checkout, 'plugin');
  for (const file of ['hooks/run-node.sh', 'hooks/codex-hook.mjs', 'hooks/pre-tool-use.mjs', 'mcp/run-mcp.sh']) {
    const source = join(repo, 'plugin', file);
    write(join(bridge, file), read(source), statSync(source).mode & 0o777);
  }
  const version = readJson(join(native, '.codex-plugin/plugin.json')).version;
  const cache = join(userHome, '.codex/plugins/cache/local-plugins', pluginName, version);
  return {
    bridge, userHome, cache,
    settings: join(userHome, '.claude/settings.json'),
    claudeLink: join(userHome, '.claude/plugins', pluginName),
    claudeMcp: join(userHome, '.claude.json'),
    codexConfig: join(userHome, '.codex/config.toml'),
    agyLink: join(userHome, '.gemini/config/plugins', pluginName),
    agyConfig: join(userHome, '.gemini/config/config.json'),
    install(...args) {
      return spawnSync(installer, ['--home', userHome, ...args], { cwd: folder, encoding: 'utf8', timeout: 12000 });
    },
  };
}

function succeeded(result) {
  assert.equal(result.error, undefined);
  assert.equal(result.status, 0, result.stderr);
  return result.stdout;
}

test('Codex plugin manifest, executable hooks, MCP entry, and skill agree', async (t) => {
  const dir = temp(t);
  const manifest = readJson(join(native, '.codex-plugin/plugin.json'));
  assert.equal(manifest.name, pluginName);
  assert.match(manifest.version, /^\d+\.\d+\.\d+$/);
  assert.equal(manifest.skills, './skills/');
  assert.ok(manifest.author.name && manifest.description);
  for (const key of ['displayName', 'shortDescription', 'longDescription', 'developerName', 'category']) {
    assert.equal(typeof manifest.interface[key], 'string', key);
  }
  assert.ok(manifest.interface.capabilities.length);
  assert.match(read(join(native, manifest.skills, 'lan-remote/SKILL.md')), /ask_remote_user/);
  const script = join(native, 'hooks/run-hook.sh');
  assert.equal(statSync(script).mode & 0o777, 0o755);
  const { hooks } = readJson(join(native, 'hooks/hooks.json'));
  assert.deepEqual(Object.keys(hooks), ['SessionStart', 'PostToolUse', 'Stop']);
  assert.equal(hooks.SessionStart[0].hooks[0].async, true);
  for (const event of Object.keys(hooks)) {
    const { type, command } = hooks[event][0].hooks[0];
    assert.equal(type, 'command');
    assert.equal(command, `"\${CLAUDE_PLUGIN_ROOT}/hooks/run-hook.sh" ${events[event]}`);
    if (event === 'SessionStart') continue;
    const output = await run('/bin/sh', ['-c', command], {
      cwd: dir, env: { CLAUDE_PLUGIN_ROOT: native, AGY_REMOTE_RUNTIME_PATH: join(dir, 'missing.json') },
      stdin: JSON.stringify(toolInput),
    });
    assert.deepEqual(JSON.parse(output), {});
  }

  const mcp = readJson(join(native, '.mcp.json')).mcpServers['lan-remote'];
  const output = await run(mcp.command, mcp.args, {
    cwd: join(native, mcp.cwd),
    stdin: '{"jsonrpc":"2.0","id":1,"method":"tools/list"}\n',
    env: { PATH: '/usr/bin:/bin', AGY_REMOTE_NODE_BIN: process.execPath },
  });
  assert.equal(JSON.parse(output).result.tools[0].name, 'ask_remote_user');
});

test('Codex normalization maps session aliases and only forwards the bridge IPC fields', () => {
  const tool = { name: 'Bash', args: { command: 'pwd' } };
  const base = { provider: 'codex', conversationId: 'codex:session-a', cwd: '/work/project' };
  assert.deepEqual(normalizeCodexHookInput('pre-tool-use', { ...toolInput, thread_id: 'different' }), {
    ...base, workspacePaths: ['/work/project'], toolCall: tool,
  });
  assert.deepEqual(normalizeCodexHookInput('post-tool-use', {
    ...toolInput, session_id: null, thread_id: 'session-a', error: { message: 'failed' }, tool_response: { private: true },
  }), { ...base, toolCall: tool, error: { message: 'failed' } });
  assert.deepEqual(normalizeCodexHookInput('stop', {
    session_id: ' ', conversation_id: 'session-a', last_assistant_message: 'Finished.',
  }), { ...base, cwd: '', terminationReason: 'completed', summary: 'Finished.', fullyIdle: true });
  assert.deepEqual(normalizeCodexHookInput('stop', {
    session_id: 'session-a', termination_reason: 'aborted', error: 'Interrupted',
  }), { ...base, cwd: '', terminationReason: 'aborted', error: 'Interrupted', fullyIdle: true });
  assert.deepEqual(normalizeCodexHookInput('pre-tool-use', {
    session_id: 'session-a', tool_name: 'Read', tool_input: null,
  }), { ...base, cwd: '', workspacePaths: [], toolCall: { name: 'Read', args: {} } });
  assert.deepEqual(normalizeCodexHookInput('post-tool-use', { ...toolInput, tool_input: 42 }).toolCall,
    { name: 'Bash', args: {} });
});

test('Codex PreToolUse normalizes optional permission fields and their aliases', () => {
  const base = normalizeCodexHookInput('pre-tool-use', toolInput);
  const expected = { ...base, permissionMode: 'bypassPermissions', approvalPolicy: 'never' };
  for (const fields of [
    { permission_mode: ' bypassPermissions ', approval_policy: 'never' },
    { permissionMode: 'bypassPermissions', approvalPolicy: ' never ' },
    { permission_mode: 'bypassPermissions', permissionMode: 'default', approval_policy: 'never', approvalPolicy: 'on-request' },
    { permission_mode: ' ', permissionMode: 'bypassPermissions', approval_policy: false, approvalPolicy: 'never' },
  ]) {
    assert.deepEqual(normalizeCodexHookInput('pre-tool-use', { ...toolInput, ...fields }), expected);
  }
  assert.deepEqual(normalizeCodexHookInput('pre-tool-use', {
    ...toolInput, permission_mode: ' ', permissionMode: 1, approval_policy: null, approvalPolicy: '',
  }), base);
  assert.deepEqual(normalizeCodexHookInput('post-tool-use', {
    ...toolInput, permission_mode: 'bypassPermissions', approval_policy: 'never',
  }), normalizeCodexHookInput('post-tool-use', toolInput));
});

test('PreToolUse emits Codex hook-specific output for allow and deny', () => {
  for (const permissionDecision of ['allow', 'deny']) {
    for (const [reason, permissionDecisionReason] of [['reply', 'reply'], [1, ''], [undefined, '']]) {
      assert.deepEqual(formatCodexPreToolOutput({ decision: permissionDecision, reason, other: true }), {
        hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision, permissionDecisionReason },
      });
    }
  }
  for (const reply of [
    undefined, null, [], {}, { decision: 'ALLOW' }, { decision: 'force_ask' },
    { decision: 'passthrough', reason: 'Desk mode active' }, { decision: 'ask', reason: 'Defer to Mac' },
  ]) {
    assert.deepEqual(formatCodexPreToolOutput(reply), {});
  }
});

test('Codex CLI posts authenticated IPC for all events and reuses a live bridge', async (t) => {
  const dir = temp(t);
  const bridge = await mockBridge(t, dir, (path, res) => {
    if (path === '/internal/ping') return res.end('{"ok":true}');
    if (path === '/internal/hooks/pre-tool-use') return res.end('{"decision":"deny","reason":"test rule"}');
    res.writeHead(204).end();
  });
  const stop = { conversation_id: 'session-a', cwd: '/work/project', last_assistant_message: 'Done.' };
  assert.deepEqual(await hook('session-start', bridge.runtimePath, ''), {});
  const pre = { ...toolInput, permission_mode: 'bypassPermissions', approval_policy: 'never' };
  assert.deepEqual(await hook('pre-tool-use', bridge.runtimePath, JSON.stringify(pre)), {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: 'test rule',
    },
  });
  assert.deepEqual(await hook('post-tool-use', bridge.runtimePath), {});
  assert.deepEqual(await hook('stop', bridge.runtimePath, JSON.stringify(stop)), {});
  for (const request of bridge.requests) {
    assert.equal(request.method, 'POST');
    assert.equal(request.secret, bridge.runtime.ipcSecret);
  }
  assert.deepEqual(bridge.requests.map(({ path, body }) => [path, body]), [
    ['/internal/ping', {}],
    ['/internal/hooks/pre-tool-use', {
      provider: 'codex', conversationId: 'codex:session-a', cwd: '/work/project',
      workspacePaths: ['/work/project'], permissionMode: 'bypassPermissions', approvalPolicy: 'never',
      toolCall: { name: 'Bash', args: { command: 'pwd' } },
    }],
    ['/internal/hooks/post-tool-use', {
      provider: 'codex', conversationId: 'codex:session-a', cwd: '/work/project',
      toolCall: { name: 'Bash', args: { command: 'pwd' } },
    }],
    ['/internal/hooks/stop', {
      provider: 'codex', conversationId: 'codex:session-a', cwd: '/work/project',
      terminationReason: 'completed', summary: 'Done.', fullyIdle: true,
    }],
  ]);
});

test('SessionStart polls a freshly started bridge and releases the startup lock', async (t) => {
  const dir = temp(t);
  const bridge = await mockBridge(t, dir, (_, res) => res.end('{"ok":true}'));
  const bootstrapRuntime = join(dir, 'startup-runtime.json');
  const hooks = join(dir, 'checkout/plugin/hooks');
  const copiedAdapter = write(join(hooks, 'codex-hook.mjs'), read(adapter));
  write(join(hooks, 'pre-tool-use.mjs'), read(join(repo, 'plugin/hooks/pre-tool-use.mjs')));
  const daemon = join(hooks, '../sidecars/lan-bridge/src');
  write(join(daemon, 'daemon.mjs'), read(join(repo, 'plugin/sidecars/lan-bridge/src/daemon.mjs')));
  write(join(daemon, 'index.mjs'), `
    import { writeFileSync } from 'node:fs';
    setTimeout(() => writeFileSync(process.env.AGY_REMOTE_RUNTIME_PATH, ${JSON.stringify(JSON.stringify(bridge.runtime))}), 100);
  `);
  const output = await run(process.execPath, [copiedAdapter, 'session-start'], {
    env: { AGY_REMOTE_RUNTIME_PATH: bootstrapRuntime, ANTIGRAVITY_EXECUTABLE_DATA_DIR: dir },
  });
  assert.deepEqual(JSON.parse(output), {});
  assert.equal(existsSync(bootstrapRuntime), true);
  assert.equal(existsSync(join(dir, 'bridge-start.lock')), false);
  assert.equal(bridge.requests.at(-1).path, '/internal/ping');
});

test('Codex hook failures defer to native permissions and quietly drop other events', async (t) => {
  const dir = temp(t);
  const missing = join(dir, 'subdir/missing.json');
  const env = { AGY_REMOTE_RUNTIME_PATH: missing, ANTIGRAVITY_EXECUTABLE_DATA_DIR: write(join(dir, 'not-a-directory'), '') };
  assert.deepEqual(await hook('session-start', missing, '', { env }), {});
  assert.deepEqual(await hook('pre-tool-use', missing), {});
  assert.deepEqual(await hook('post-tool-use', missing), {});
  assert.deepEqual(await hook('stop', missing), {});
});

test('malformed hook input passes through without contacting the bridge', async (t) => {
  const dir = temp(t);
  const bridge = await mockBridge(t, dir, (_, res) => res.end('{"decision":"allow"}'));
  for (const input of ['{', 'null', '[]', '{}', JSON.stringify({ ...toolInput, tool_name: '' }),
    JSON.stringify({ ...toolInput, tool_input: 'invalid' })]) {
    assert.deepEqual(await hook('pre-tool-use', bridge.runtimePath, input), {});
  }
  assert.deepEqual(await hook('stop', bridge.runtimePath, '['), {});
  assert.equal(bridge.requests.length, 0);
});

test('IPC failures include malformed JSON, HTTP errors, invalid decisions, and timeout', async (t) => {
  const replies = [
    (res) => res.end('not json'),
    (res) => res.writeHead(401).end('{"decision":"allow"}'),
    (res) => res.end('{"decision":"ignore"}'),
    () => {},
    () => {},
  ];
  const { runtimePath, requests } = await mockBridge(t, temp(t), (_, res) => replies.shift()(res));
  for (let n = 0; n < 4; n++) {
    assert.deepEqual(await hook('pre-tool-use', runtimePath, JSON.stringify(toolInput), {
      env: { AGY_REMOTE_HOOK_TIMEOUT_MS: '80' },
    }), {});
  }
  assert.deepEqual(await hook('post-tool-use', runtimePath), {});
  assert.equal(requests.length, 5);
});

test('relocated launcher forwards passthrough and falls back when the bridge or runner is unavailable', async (t) => {
  const dir = temp(t);
  const relocated = join(dir, 'package/hooks/run-hook.sh');
  write(relocated, read(join(native, 'hooks/run-hook.sh')), 0o755);
  const env = { AGY_REMOTE_BRIDGE_ROOT: join(repo, 'plugin'), AGY_REMOTE_NODE_BIN: process.execPath };
  assert.deepEqual(JSON.parse(await run(relocated, ['pre-tool-use'], {
    cwd: dir, env: { ...env, AGY_REMOTE_RUNTIME_PATH: join(dir, 'missing.json') }, stdin: JSON.stringify(toolInput),
  })), {});
  const mockRoot = join(dir, 'mock-bridge');
  write(join(mockRoot, 'hooks/codex-hook.mjs'), '');
  const runner = write(join(mockRoot, 'hooks/run-node.sh'), '#!/bin/sh\nprintf "{} \\n"\n', 0o755);
  const options = { cwd: dir, env: { AGY_REMOTE_BRIDGE_ROOT: mockRoot } };
  assert.equal(await run(relocated, ['pre-tool-use'], options), '{} \n');
  write(runner, '#!/bin/sh\nprintf "{}\\n"\n');
  assert.equal(await run(relocated, ['pre-tool-use'], options), '{}\n');
  for (const script of ['#!/bin/sh\nexit 1\n', '#!/bin/sh\nexit 0\n']) {
    write(runner, script);
    assert.equal(await run(relocated, ['pre-tool-use'], options), '{}\n');
  }
  const missingBridge = {
    cwd: dir, env: { AGY_REMOTE_BRIDGE_ROOT: join(dir, 'missing-bridge'), HOME: dir },
  };
  assert.equal(await run(relocated, ['pre-tool-use'], missingBridge), '{}\n');
  assert.equal(await run(relocated, ['stop'], missingBridge), '{}\n');
});

test('default install and uninstall merge config, retain backups, and are idempotent', async (t) => {
  const f = fixture(t);
  const userGroup = { matcher: 'Bash', hooks: [{ type: 'command', command: 'true' }] };
  const claude = { permissions: { deny: ['Read(secret)'] }, hooks: { PostToolUse: [userGroup] } };
  const claudeMcp = { projects: { '/other': {} }, mcpServers: { other: { command: 'other' } } };
  const codex = '# user settings\r\nmodel = "gpt-6"\r\n[plugins."other@local-plugins"]\r\nenabled = false';
  const agy = { sidecars: { 'other/bridge': { enabled: false } }, userSetting: true };
  const originals = [
    [f.settings, JSON.stringify(claude)],
    [f.claudeMcp, JSON.stringify(claudeMcp)],
    [f.codexConfig, codex],
    [f.agyConfig, JSON.stringify(agy)],
  ];
  for (const [path, original] of originals) write(path, original, 0o640);

  succeeded(f.install());
  for (const [path, original] of originals) {
    assert.equal(statSync(path).mode & 0o777, 0o640);
    assert.equal(backups(path).length, 1);
    assert.equal(read(backups(path)[0]), original);
  }
  assert.ok(lstatSync(f.claudeLink).isSymbolicLink());
  assert.equal(readlinkSync(f.agyLink), f.bridge);
  assert.ok(lstatSync(f.cache).isDirectory());
  assert.equal(read(join(f.cache, '.bridge-root')).trim(), f.bridge);
  assert.ok(read(f.codexConfig).startsWith(codex));
  assert.match(read(f.codexConfig), /\[plugins\."antigravity-lan-remote@local-plugins"\]\nenabled = true/);
  const settings = readJson(f.settings);
  assert.deepEqual(settings.permissions, claude.permissions);
  assert.deepEqual(settings.hooks.PostToolUse[0], userGroup);
  const { command, args } = settings.hooks.SessionStart[0].hooks[0];
  assert.equal(await run(command, args, { cwd: f.userHome }), 'session-start\n');
  assert.equal(readJson(f.claudeMcp).mcpServers['lan-remote'].args[0], join(f.bridge, 'mcp/run-mcp.sh'));
  assert.deepEqual(readJson(f.agyConfig).sidecars[`${pluginName}/lan-bridge`], { enabled: true });
  const runtime = join(f.userHome, 'missing.json');
  const launcher = join(f.cache, 'hooks/run-hook.sh');
  const result = await run(launcher, ['pre-tool-use'], {
    env: { AGY_REMOTE_BRIDGE_ROOT: '', AGY_REMOTE_RUNTIME_PATH: runtime, AGY_REMOTE_NODE_BIN: process.execPath },
    stdin: JSON.stringify(toolInput),
  });
  assert.deepEqual(JSON.parse(result), {});
  const called = join(f.userHome, 'node-entrypoint');
  const allowed = {
    hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow', permissionDecisionReason: '' },
  };
  const fakeNode = write(join(f.userHome, 'test-node'),
    '#!/bin/sh\nprintf "%s\\n" "$1" > "$TEST_NODE_ENTRYPOINT"\nprintf "%s\\n" "$TEST_NODE_OUTPUT"\n', 0o755);
  const installed = await run(launcher, ['pre-tool-use'], {
    env: {
      AGY_REMOTE_BRIDGE_ROOT: '', AGY_REMOTE_NODE_BIN: fakeNode,
      TEST_NODE_ENTRYPOINT: called, TEST_NODE_OUTPUT: JSON.stringify(allowed),
    },
    stdin: JSON.stringify(toolInput),
  });
  assert.deepEqual(JSON.parse(installed), allowed);
  assert.equal(read(called).trim(), join(f.bridge, 'hooks/codex-hook.mjs'));

  succeeded(f.install('--all'));
  for (const [path] of originals) assert.equal(backups(path).length, 1);
  succeeded(f.install('--all', '--uninstall'));
  for (const [path] of originals) assert.equal(backups(path).length, 2);
  assert.equal(existsSync(f.cache), false);
  assert.equal(existsSync(f.claudeLink), false);
  assert.equal(existsSync(f.agyLink), false);
  assert.equal(read(f.codexConfig), codex);
  assert.deepEqual(readJson(f.settings).hooks.PostToolUse, [userGroup]);
  assert.deepEqual(readJson(f.claudeMcp), claudeMcp);
  assert.deepEqual(readJson(f.agyConfig), agy);
  succeeded(f.install('--uninstall'));
  for (const [path] of originals) assert.equal(backups(path).length, 2);
});

test('dry-run and provider selection never touch other plugin homes', (t) => {
  const f = fixture(t);
  assert.match(succeeded(f.install('--all', '--dry-run')), /\[dry-run\].*Install Codex/);
  assert.equal(existsSync(f.userHome), false);
  succeeded(f.install('--codex'));
  const original = read(f.codexConfig);
  assert.equal(existsSync(f.settings), false);
  assert.equal(existsSync(f.agyConfig), false);
  assert.equal(backups(f.codexConfig).length, 0);
  succeeded(f.install('--codex', '--uninstall', '--dry-run'));
  assert.equal(read(f.codexConfig), original);
  assert.equal(existsSync(f.cache), true);
  assert.equal(backups(f.codexConfig).length, 0);
  assert.notEqual(f.install('--unknown').status, 0);
  assert.notEqual(f.install('--home').status, 0);
});

test('uninstall preserves preexisting Antigravity links and sidecar settings', (t) => {
  const f = fixture(t);
  const sidecar = `${pluginName}/lan-bridge`;
  const original = JSON.stringify({ sidecars: { [sidecar]: { enabled: false, projectId: 'user-project' } } });
  write(f.agyConfig, original);
  mkdirSync(dirname(f.agyLink), { recursive: true });
  const foreign = join(f.userHome, 'an-existing-plugin');
  symlinkSync(foreign, f.agyLink);
  assert.match(succeeded(f.install('--antigravity')), /Preserving existing/);
  succeeded(f.install('--antigravity', '--uninstall'));
  assert.equal(readlinkSync(f.agyLink), foreign);
  unlinkSync(f.agyLink);
  symlinkSync(f.bridge, f.agyLink);
  succeeded(f.install('--antigravity'));
  succeeded(f.install('--antigravity', '--uninstall'));
  assert.equal(readlinkSync(f.agyLink), f.bridge);
  assert.equal(read(f.agyConfig), original);
  assert.equal(backups(f.agyConfig).length, 0);
});

test('installer preserves Claude MCP collisions, existing Codex enablement, and user-edited cache', (t) => {
  const f = fixture(t);
  const codex = '[plugins]\n"antigravity-lan-remote@local-plugins".enabled = false\n';
  const claude = { mcpServers: { 'lan-remote': { command: 'user-managed-server' } } };
  write(f.codexConfig, codex);
  write(f.claudeMcp, claude);
  succeeded(f.install('--codex', '--claude'));
  mkdirSync(join(f.cache, 'user-added-directory'));
  succeeded(f.install('--claude', '--codex', '--uninstall'));
  assert.equal(read(f.codexConfig), codex);
  assert.deepEqual(readJson(f.claudeMcp), claude);
  assert.equal(existsSync(join(f.cache, 'user-added-directory')), true);
  assert.equal(backups(f.codexConfig).length, 0);
  assert.equal(backups(f.claudeMcp).length, 0);
});

test('a foreign Codex version cannot be enabled by installing this version', (t) => {
  const f = fixture(t);
  const foreign = write(join(dirname(f.cache), 'local', 'owner.txt'), 'user plugin');
  assert.match(succeeded(f.install('--codex')), /Preserving existing Codex installations/);
  assert.equal(read(foreign), 'user plugin');
  assert.equal(existsSync(f.cache), false);
  assert.equal(existsSync(f.codexConfig), false);
});

test('Codex uninstall preserves TOML added after the managed plugin block', (t) => {
  const f = fixture(t);
  const original = 'model = "gpt-6"';
  write(f.codexConfig, original);
  succeeded(f.install('--codex'));
  const later = '\n\n[mcp_servers.user]\ncommand = "/bin/true"\n';
  const beforeUninstall = read(f.codexConfig) + later;
  write(f.codexConfig, beforeUninstall);
  succeeded(f.install('--codex', '--uninstall'));
  assert.equal(read(f.codexConfig), original + later);
  assert.equal(read(backups(f.codexConfig).at(-1)), beforeUninstall);
});

test('invalid config and conflicting TOML abort before applying any selected changes', (t) => {
  const f = fixture(t);
  for (const malformed of ['[broken', 'plugins = {}\n']) {
    write(f.codexConfig, malformed);
    const result = f.install('--all');
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /Cannot safely merge Codex TOML/);
    assert.equal(read(f.codexConfig), malformed);
    assert.equal(existsSync(f.claudeLink), false);
    assert.equal(existsSync(f.agyLink), false);
    assert.equal(existsSync(f.cache), false);
    assert.equal(backups(f.codexConfig).length, 0);
  }
  const badJson = '{"mcpServers":{},"mcpServers":{"preexisting":{}}}';
  write(f.claudeMcp, badJson);
  const result = f.install('--claude');
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /Duplicate JSON key/);
  assert.equal(read(f.claudeMcp), badJson);
  assert.equal(existsSync(f.claudeLink), false);
});

test('installer preserves an existing configuration symlink and its target', (t) => {
  const f = fixture(t);
  const userConfig = write(join(f.userHome, 'my-codex.toml'), 'model = "gpt-6"\n');
  mkdirSync(dirname(f.codexConfig), { recursive: true });
  symlinkSync(userConfig, f.codexConfig);
  const result = f.install('--codex');
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /Expected a regular configuration file/);
  assert.equal(readlinkSync(f.codexConfig), userConfig);
  assert.equal(read(userConfig), 'model = "gpt-6"\n');
  assert.equal(existsSync(f.cache), false);
});

test('Codex uninstall preserves TOML boundary after trailing comment without newline and removes enablement even with modified cache', (t) => {
  const f = fixture(t);
  const original = 'model = "gpt-6"\n# trailing comment without newline';
  write(f.codexConfig, original);
  succeeded(f.install('--codex'));
  const later = '[mcp_servers.user]\ncommand = "/bin/true"\n';
  write(f.codexConfig, read(f.codexConfig) + later);
  // Simulate macOS Finder creating .DS_Store inside the plugin cache
  write(join(f.cache, '.DS_Store'), 'finder');
  succeeded(f.install('--codex', '--uninstall'));
  const after = read(f.codexConfig);
  assert.equal(after, `${original}\n${later}`);
  assert.equal(existsSync(join(f.cache, '.DS_Store')), true);
});

test('Claude uninstall preserves preexisting identical symlink, hooks, and MCP config not owned by installer', (t) => {
  const f = fixture(t);
  const claudeSource = join(dirname(f.bridge), 'plugins', 'claude-code');
  mkdirSync(dirname(f.claudeLink), { recursive: true });
  symlinkSync(claudeSource, f.claudeLink);
  const preexistingMcp = {
    mcpServers: {
      'lan-remote': { type: 'stdio', command: '/bin/sh', args: [join(f.bridge, 'mcp', 'run-mcp.sh')] },
    },
  };
  write(f.claudeMcp, preexistingMcp);
  succeeded(f.install('--claude'));
  succeeded(f.install('--claude', '--uninstall'));
  assert.equal(readlinkSync(f.claudeLink), claudeSource);
  assert.deepEqual(readJson(f.claudeMcp), preexistingMcp);
});
