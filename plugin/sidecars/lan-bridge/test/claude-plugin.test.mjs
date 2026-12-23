import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import {
  cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, symlinkSync, unlinkSync,
  writeFileSync,
} from 'node:fs';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { formatClaudePreToolOutput, normalizeClaudeHookInput } from '../../../hooks/claude-hook.mjs';
import { startBridge } from '../src/server.mjs';

const repo = fileURLToPath(new URL('../../../../', import.meta.url));
const plugin = join(repo, 'plugins/claude-code');
const launcher = join(plugin, 'hooks/run-hook.sh');
const adapter = join(repo, 'plugin/hooks/claude-hook.mjs');
const antigravityHook = join(repo, 'plugin/hooks/pre-tool-use.mjs');
const permissionModes = ['bypassPermissions', 'acceptEdits', 'dontAsk'];
const input = {
  session_id: '11111111-2222-3333-4444-555555555555',
  cwd: '/workspace with spaces',
  tool_name: 'Bash',
  tool_input: { command: 'pwd', nested: { value: '文字' } },
};
const base = {
  provider: 'claude',
  conversationId: 'claude:' + input.session_id,
  cwd: input.cwd,
};
const toolCall = { name: input.tool_name, args: input.tool_input };

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'claude-plugin-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const home = join(dir, 'home');
  mkdirSync(home);
  return {
    dir,
    home,
    env: {
      HOME: home,
      PATH: dirname(process.execPath) + ':/usr/bin:/bin',
      AGY_REMOTE_RUNTIME_PATH: join(dir, 'runtime.json'),
      ANTIGRAVITY_EXECUTABLE_DATA_DIR: dir,
    },
  };
}

function invoke(file, args, { stdin = '', env, cwd } = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(file, args, { env, cwd, signal: AbortSignal.timeout(8000) });
    let stdout = '';
    let stderr = '';
    child.on('error', reject);
    child.stdout.setEncoding('utf8').on('data', (chunk) => { stdout += chunk; });
    child.stderr.setEncoding('utf8').on('data', (chunk) => { stderr += chunk; });
    child.stdin.on('error', (error) => {
      if (error.code !== 'EPIPE') reject(error);
    });
    child.once('close', (code, signal) => {
      if (code === 0) resolve(stdout);
      else reject(new Error(`Hook exited with ${code ?? signal}: ${stderr}`));
    });
    child.stdin.end(stdin);
  });
}

async function runHook(event, env, stdin = JSON.stringify(input)) {
  return JSON.parse(await invoke(process.execPath, [adapter, event], { env, stdin }));
}

async function mockBridge(t, env) {
  const requests = [];
  let status = 200;
  let body = '{"decision":"allow","reason":"Approved on phone"}';
  const server = http.createServer(async (req, res) => {
    let json = '';
    for await (const chunk of req.setEncoding('utf8')) json += chunk;
    requests.push({
      path: req.url,
      method: req.method,
      secret: req.headers['x-bridge-ipc-secret'],
      body: JSON.parse(json),
    });
    if (status !== null) res.writeHead(status).end(typeof body === 'function' ? body() : body);
    else if (body) res.writeHead(200).write(body);
  });
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  t.after(() => {
    server.closeAllConnections();
    return new Promise((resolve) => server.close(resolve));
  });
  writeFileSync(env.AGY_REMOTE_RUNTIME_PATH, JSON.stringify({
    ipcPort: server.address().port,
    ipcSecret: 'test-ipc-secret',
  }));
  return {
    requests,
    respond(code, response = '') {
      status = code;
      body = response;
    },
  };
}

test('normalizes Claude events to their distinct bridge payloads', () => {
  assert.deepEqual(normalizeClaudeHookInput('pre-tool-use', input), {
    ...base, workspacePaths: [input.cwd], toolCall,
  });
  assert.deepEqual(normalizeClaudeHookInput('pre-tool-use', { tool_name: 'Read', tool_input: null }), {
    provider: 'claude', conversationId: '', cwd: '', workspacePaths: [],
    toolCall: { name: 'Read', args: {} },
  });
  assert.deepEqual(normalizeClaudeHookInput('post-tool-use', { ...input, error: 'Tool failed' }), {
    ...base, toolCall, error: 'Tool failed',
  });
  assert.deepEqual(normalizeClaudeHookInput('stop', {
    ...input, last_assistant_message: 'All done', stop_hook_active: true,
  }), {
    ...base, terminationReason: 'completed', summary: 'All done', fullyIdle: true,
  });
  assert.deepEqual(normalizeClaudeHookInput('stop', { ...input, error: 'Disconnected' }), {
    ...base, terminationReason: 'error', error: 'Disconnected', fullyIdle: true,
  });
});

test('normalizes non-empty Claude permission modes for PreToolUse only', () => {
  const payload = { ...base, workspacePaths: [input.cwd], toolCall };
  for (const permissionMode of permissionModes) {
    assert.deepEqual(normalizeClaudeHookInput('pre-tool-use', {
      ...input, permission_mode: '  ' + permissionMode + '\t',
    }), { ...payload, permissionMode });
  }
  for (const permission_mode of [undefined, null, '', ' \t ', 42, {}, ['dontAsk']]) {
    assert.deepEqual(normalizeClaudeHookInput('pre-tool-use', { ...input, permission_mode }), payload);
  }
  assert.deepEqual(normalizeClaudeHookInput('post-tool-use', {
    ...input, permission_mode: 'bypassPermissions',
  }), { ...base, toolCall });
});

test('formats explicit Claude decisions and passes through all other bridge replies', () => {
  for (const decision of ['allow', 'deny', 'ask']) {
    assert.deepEqual(formatClaudePreToolOutput({ decision, reason: 'Bridge reason' }), {
      hookSpecificOutput: {
        hookEventName: 'PreToolUse', permissionDecision: decision, permissionDecisionReason: 'Bridge reason',
      },
    });
  }
  for (const reply of [undefined, null, [], {}, { decision: 'force_ask', reason: 'Unsupported' },
    { decision: 'ALLOW', reason: '' }, { decision: 'allow', reason: {} }, { decision: 'allow' },
    { decision: 'passthrough' }, { decision: 'passthrough', reason: 'Host permissions apply' }]) {
    assert.deepEqual(formatClaudePreToolOutput(reply), {});
  }
});

test('Claude launcher forwards native permission modes and passes through bridge replies', async (t) => {
  const { env, dir } = fixture(t);
  const bridge = await mockBridge(t, env);
  bridge.respond(200, '{"decision":"passthrough","reason":"Host permissions apply"}');
  for (const permissionMode of permissionModes) {
    const output = await invoke(launcher, ['pre-tool-use'], {
      env, cwd: dir, stdin: JSON.stringify({ ...input, permission_mode: permissionMode }),
    });
    assert.deepEqual(JSON.parse(output), {});
    assert.deepEqual(bridge.requests.pop(), {
      path: '/internal/hooks/pre-tool-use', method: 'POST', secret: 'test-ipc-secret',
      body: { ...base, workspacePaths: [input.cwd], permissionMode, toolCall },
    });
  }

  bridge.respond(200, '{"decision":"deny","reason":"Blocked by LAN Remote policy"}');
  const output = await invoke(launcher, ['pre-tool-use'], {
    env, cwd: dir, stdin: JSON.stringify({ ...input, permission_mode: 'bypassPermissions' }),
  });
  assert.deepEqual(JSON.parse(output), {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason: 'Blocked by LAN Remote policy',
    },
  });
  assert.equal(bridge.requests.pop().body.permissionMode, 'bypassPermissions');
});

test('PreToolUse sends authenticated IPC and preserves a valid decision', async (t) => {
  const { env } = fixture(t);
  const bridge = await mockBridge(t, env);
  for (const decision of ['allow', 'deny', 'ask']) {
    const reply = { decision, reason: 'Test reason for ' + decision };
    bridge.respond(200, JSON.stringify(reply));
    assert.deepEqual(await runHook('pre-tool-use', env), formatClaudePreToolOutput(reply));
    assert.deepEqual(bridge.requests.pop(), {
      path: '/internal/hooks/pre-tool-use', method: 'POST', secret: 'test-ipc-secret',
      body: { ...base, workspacePaths: [input.cwd], toolCall },
    });
  }
});

test('PreToolUse rejects malformed or incomplete stdin before contacting the bridge', async (t) => {
  const { env } = fixture(t);
  const bridge = await mockBridge(t, env);
  for (const badInput of ['', '{', 'null', '[]', '{}',
    JSON.stringify({ ...input, session_id: 42 }),
    JSON.stringify({ ...input, tool_name: ' ' }),
    JSON.stringify({ ...input, tool_input: ['not an argument object'] }),
    JSON.stringify({ ...input, cwd: 42 })]) {
    assert.deepEqual(await runHook('pre-tool-use', env, badInput), {});
  }
  assert.deepEqual(bridge.requests, []);
});

test('PreToolUse passes through when the bridge runtime is missing or malformed', async (t) => {
  const { env } = fixture(t);
  assert.deepEqual(await runHook('pre-tool-use', env), {});
  writeFileSync(env.AGY_REMOTE_RUNTIME_PATH, '{"ipcPort":"invalid","ipcSecret":"secret"}');
  assert.deepEqual(await runHook('pre-tool-use', env), {});
});

test('PreToolUse passes through on HTTP errors, invalid replies and IPC timeouts', async (t) => {
  const { env } = fixture(t);
  const bridge = await mockBridge(t, env);
  assert.deepEqual(await runHook('pre-tool-use', { ...env, AGY_REMOTE_HOOK_TIMEOUT_MS: 'invalid' }), {});
  assert.deepEqual(bridge.requests, []);
  for (const [status, body] of [
    [401, '{"decision":"allow","reason":"Unauthenticated"}'],
    [200, 'not JSON'],
    [200, '{"decision":"unknown","reason":"Unexpected decision"}'],
    [204, ''],
    [null, ''],
    [null, '{"decision":"allow","reason":"Incomplete HTTP response"}'],
  ]) {
    bridge.respond(status, body);
    assert.deepEqual(await runHook('pre-tool-use', { ...env, AGY_REMOTE_HOOK_TIMEOUT_MS: '100' }), {});
    assert.equal(bridge.requests.pop().path, '/internal/hooks/pre-tool-use');
  }
});

test('Antigravity intercepts only the specified PreToolUse commands and mutations', () => {
  const { 'lan-remote-approval': hooks } = JSON.parse(readFileSync(join(repo, 'plugin/hooks.json'), 'utf8'));
  const expected = [
    'run_command', 'execute_command', 'send_command_input', 'bash', 'shell', 'shell_command',
    'terminal', 'write_file', 'edit_file', 'write_to_file', 'replace_file_content',
    'multi_replace_file_content', 'delete_file', 'apply_patch', 'run_workflow',
    'mcp_agy-fast_fast_apply_edits', 'mcp_agy-fast_fast_run_checks',
  ];
  assert.deepEqual(hooks.PreToolUse.map(({ matcher }) => matcher), [expected.join('|')]);
  assert.equal(hooks.PostToolUse[0].matcher, '*');
});

test('Antigravity asks on IPC passthrough or bridge failure and preserves explicit decisions', async (t) => {
  const { env } = fixture(t);
  const run = async () => JSON.parse(await invoke(process.execPath, [antigravityHook], {
    env, stdin: JSON.stringify({ toolCall: { name: 'run_command', args: { command: 'pwd' } } }),
  }));
  const fallback = { decision: 'ask', reason: 'Bridge unavailable; deferred to Mac' };
  assert.deepEqual(await run(), fallback);
  const bridge = await mockBridge(t, env);
  for (const reply of [
    { decision: 'allow', reason: 'Approved' },
    { decision: 'deny', reason: 'Denied' },
    { decision: 'ask', reason: 'Review on Mac' },
  ]) {
    bridge.respond(200, JSON.stringify(reply));
    assert.deepEqual(await run(), reply);
  }
  for (const reason of [undefined, '', 'Bridge deferred']) {
    bridge.respond(200, JSON.stringify({ decision: 'passthrough', reason }));
    assert.deepEqual(await run(), { decision: 'ask', reason: reason || 'Deferred to Antigravity' });
  }
  bridge.respond(200, '{"decision":"unknown"}');
  assert.deepEqual(await run(), fallback);
  bridge.respond(500);
  assert.deepEqual(await run(), fallback);
});

test('PostToolUse and Stop send notifications and ignore failed or unavailable IPC', async (t) => {
  const { env } = fixture(t);
  const bridge = await mockBridge(t, env);
  bridge.respond(204);
  assert.deepEqual(await runHook('post-tool-use', env), {});
  assert.deepEqual(await runHook('stop', env, JSON.stringify({
    session_id: input.session_id, cwd: input.cwd, last_assistant_message: 'Finished',
  })), {});
  assert.deepEqual(bridge.requests.map(({ path, body }) => ({ path, body })), [
    { path: '/internal/hooks/post-tool-use', body: { ...base, toolCall } },
    { path: '/internal/hooks/stop', body: {
      ...base, terminationReason: 'completed', summary: 'Finished', fullyIdle: true,
    } },
  ]);
  bridge.respond(null);
  assert.deepEqual(await runHook('post-tool-use', { ...env, AGY_REMOTE_HOOK_TIMEOUT_MS: '30000' }), {});
  assert.equal(bridge.requests.pop().path, '/internal/hooks/post-tool-use');
  bridge.respond(500);
  assert.deepEqual(await runHook('stop', env), {});
  rmSync(env.AGY_REMOTE_RUNTIME_PATH);
  assert.deepEqual(await runHook('post-tool-use', env), {});
  assert.deepEqual(await runHook('stop', env, '{'), {});
});

test('SessionStart probes the shared daemon', async (t) => {
  const { env } = fixture(t);
  const bridge = await mockBridge(t, env);
  bridge.respond(200, '{"ok":true}');
  assert.deepEqual(await runHook('session-start', env, '{'), {});
  assert.deepEqual(bridge.requests, [{
    path: '/internal/ping', method: 'POST', secret: 'test-ipc-secret', body: {},
  }]);
});

test('SessionStart still succeeds when startup fails', async (t) => {
  const { env, dir } = fixture(t);
  const notDirectory = join(dir, 'data-file');
  writeFileSync(notDirectory, '');
  assert.deepEqual(await runHook('session-start', {
    ...env, AGY_REMOTE_RUNTIME_PATH: join(notDirectory, 'runtime.json'),
    ANTIGRAVITY_EXECUTABLE_DATA_DIR: notDirectory,
  }), {});
});

test('SessionStart stays alive while another plugin starts the shared daemon', async (t) => {
  const { env, dir } = fixture(t);
  const bridge = await mockBridge(t, env);
  bridge.respond(200, () => JSON.stringify({ ok: bridge.requests.length > 1 }));
  writeFileSync(join(dir, 'bridge-start.lock'), '{}');
  assert.deepEqual(await runHook('session-start', env), {});
  assert.deepEqual(bridge.requests.map(({ path }) => path), ['/internal/ping', '/internal/ping']);
});

test('native manifest registers four hooks and the shared MCP tools', async (t) => {
  const { env, dir } = fixture(t);
  const manifest = JSON.parse(readFileSync(join(plugin, '.claude-plugin/plugin.json'), 'utf8'));
  assert.equal(manifest.name, 'antigravity-lan-remote');
  assert.equal(manifest.displayName, 'LAN Remote Control');
  assert.equal(manifest.version, '0.2.0');
  assert.equal(manifest.hooks, './hooks/hooks.json');
  const { hooks } = JSON.parse(readFileSync(join(plugin, manifest.hooks), 'utf8'));
  assert.deepEqual(Object.keys(hooks).sort(), ['PostToolUse', 'PreToolUse', 'SessionStart', 'Stop']);
  const routes = {
    SessionStart: 'session-start', PreToolUse: 'pre-tool-use', PostToolUse: 'post-tool-use', Stop: 'stop',
  };
  for (const [name, route] of Object.entries(routes)) {
    const [registration] = hooks[name];
    const [hook] = registration.hooks;
    assert.equal(hook.type, 'command');
    assert.equal(hook.command, '${CLAUDE_PLUGIN_ROOT}/hooks/run-hook.sh');
    assert.deepEqual(hook.args, [route]);
    assert.equal(Boolean(hook.async), name !== 'PreToolUse');
    assert.equal(registration.hooks.length, 1);
    assert.equal(hooks[name].length, 1);
  }
  assert.equal(statSync(launcher).mode & 0o777, 0o755);
  const mcp = JSON.parse(readFileSync(join(plugin, '.mcp.json'), 'utf8'))['lan-remote'];
  const reply = await invoke(mcp.command.replace('${CLAUDE_PLUGIN_ROOT}', plugin), mcp.args, {
    env, cwd: dir, stdin: '{"jsonrpc":"2.0","id":1,"method":"tools/list"}\n',
  });
  assert.equal(JSON.parse(reply).result.tools[0].name, 'ask_remote_user');
  const toolNames = JSON.parse(reply).result.tools.map((t) => t.name);
  assert.ok(toolNames.includes('open_remote_panel'));
  assert.ok(toolNames.includes('set_remote_mode'));
});

test('MCP open_remote_panel and set_remote_mode control live bridge without opening browser in tests', async (t) => {
  const { dir } = fixture(t);
  const bridge = await startBridge({
    dataDir: dir,
    runtimePath: join(dir, 'runtime.json'),
    brainDir: join(dir, 'brain'),
    codex: false,
    deepseek: false,
    claude: false,
    lanPort: 0,
    bonjour: false,
    remoteProxyPort: null,
  });
  t.after(() => bridge.close());
  const mcp = JSON.parse(readFileSync(join(plugin, '.mcp.json'), 'utf8'))['lan-remote'];
  const stdin = [
    JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name: 'open_remote_panel', arguments: { openBrowser: false, startPairing: true } } }),
    JSON.stringify({ jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: 'set_remote_mode', arguments: { mode: 'desk' } } }),
  ].join('\n') + '\n';
  const raw = await invoke(mcp.command.replace('${CLAUDE_PLUGIN_ROOT}', plugin), mcp.args, {
    env: {
      PATH: '/usr/bin:/bin',
      AGY_REMOTE_NODE_BIN: process.execPath,
      ANTIGRAVITY_EXECUTABLE_DATA_DIR: dir,
      AGY_REMOTE_RUNTIME_PATH: join(dir, 'runtime.json'),
    },
    cwd: dir,
    stdin,
  });
  const replies = raw.trim().split('\n').map((line) => JSON.parse(line));
  const panelRes = replies.find((r) => r.id === 1).result.structuredContent;
  assert.equal(panelRes.ok, true);
  assert.equal(panelRes.url, `http://127.0.0.1:${bridge.lanPort}/`);
  assert.equal(panelRes.browserOpened, false);
  assert.match(panelRes.pairing.code, /^\d{6}$/);
  const modeRes = replies.find((r) => r.id === 2).result.structuredContent;
  assert.equal(modeRes.ok, true);
  assert.equal(modeRes.mode, 'desk');
  assert.equal(bridge.approvals.mode, 'desk');
});

test('Claude launcher integrates end-to-end with live Bridge for bypassPermissions, hard deny, and Desk passthrough', async (t) => {
  const { dir, env } = fixture(t);
  const bridge = await startBridge({
    dataDir: dir,
    runtimePath: env.AGY_REMOTE_RUNTIME_PATH,
    brainDir: join(dir, 'brain'),
    codex: false,
    deepseek: false,
    claude: false,
    lanPort: 0,
    bonjour: false,
    remoteProxyPort: null,
  });
  t.after(() => bridge.close());

  // Simulate an online mobile device in Remote mode
  bridge.peers.add({
    identity: { deviceId: 'ios-test-device' },
    subscriptions: new Set(),
    send() {},
    close() {},
  });

  // 1. bypassPermissions passes through cleanly ({}) even while a mobile client is online
  const bypassOut = await invoke(launcher, ['pre-tool-use'], {
    env,
    cwd: dir,
    stdin: JSON.stringify({
      ...input,
      permission_mode: 'bypassPermissions',
      tool_name: 'Bash',
      tool_input: { command: 'npm test' },
    }),
  });
  assert.deepEqual(JSON.parse(bypassOut), {});
  assert.equal(bridge.approvals.list('pending').length, 0);

  // 2. Hard deny blacklist still blocks even when bypassPermissions is active
  const denyOut = await invoke(launcher, ['pre-tool-use'], {
    env,
    cwd: dir,
    stdin: JSON.stringify({
      ...input,
      permission_mode: 'bypassPermissions',
      tool_name: 'Bash',
      tool_input: { command: 'rm -rf /' },
    }),
  });
  assert.deepEqual(JSON.parse(denyOut), {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason: 'Blocked by LAN Remote policy',
    },
  });

  // 3. Desk mode in default permission_mode passes through cleanly ({}) without forcing a hook confirmation prompt
  bridge.approvals.setMode('desk');
  const deskOut = await invoke(launcher, ['pre-tool-use'], {
    env,
    cwd: dir,
    stdin: JSON.stringify({
      ...input,
      permission_mode: 'default',
      tool_name: 'Bash',
      tool_input: { command: 'npm test' },
    }),
  });
  assert.deepEqual(JSON.parse(deskOut), {});
});

test('launcher resolves symlinked plugin roots and copied installs with override, symlink or pointer', async (t) => {
  const { dir, home, env } = fixture(t);
  const copied = join(dir, 'copied plugin');
  cpSync(plugin, copied, { recursive: true });
  const linked = join(dir, 'linked plugin');
  symlinkSync(plugin, linked);
  const installedBridge = join(home, '.gemini/config/plugins/antigravity-lan-remote');
  mkdirSync(dirname(installedBridge), { recursive: true });

  const bridge = await mockBridge(t, env);
  const expected = {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'allow',
      permissionDecisionReason: 'Approved on phone',
    },
  };
  async function checkAdapter(root, extraEnv = {}) {
    const output = await invoke(join(root, 'hooks/run-hook.sh'), ['pre-tool-use'], {
      env: { ...env, ...extraEnv }, cwd: dir, stdin: JSON.stringify(input),
    });
    assert.deepEqual(JSON.parse(output), expected);
    assert.equal(bridge.requests.pop().path, '/internal/hooks/pre-tool-use');
  }
  await checkAdapter(linked);
  await checkAdapter(copied, { AGY_REMOTE_BRIDGE_ROOT: repo });
  await checkAdapter(copied, { AGY_REMOTE_BRIDGE_ROOT: join(repo, 'plugin') });
  symlinkSync(join(repo, 'plugin'), installedBridge);
  await checkAdapter(copied, { AGY_REMOTE_BRIDGE_ROOT: join(dir, 'wrong-root') });
  unlinkSync(installedBridge);
  writeFileSync(installedBridge, join(repo, 'plugin'));
  await checkAdapter(copied);
  const output = await invoke('/bin/sh', ['run-hook.sh', 'pre-tool-use'], {
    env, cwd: join(plugin, 'hooks'), stdin: JSON.stringify(input),
  });
  assert.deepEqual(JSON.parse(output), expected);
  assert.equal(bridge.requests.pop().path, '/internal/hooks/pre-tool-use');
});

test('copied launcher can use the shared ensure-bridge entrypoint for SessionStart', async (t) => {
  const { dir, home, env } = fixture(t);
  const copied = join(dir, 'copied plugin');
  cpSync(plugin, copied, { recursive: true });
  const pluginsDir = join(home, '.gemini/config/plugins');
  const sharedHooks = join(pluginsDir, 'shared-bridge/hooks');
  mkdirSync(sharedHooks, { recursive: true });
  writeFileSync(join(pluginsDir, 'antigravity-lan-remote'), 'shared-bridge\n');
  const marker = join(dir, 'ensure.ran');
  writeFileSync(join(sharedHooks, 'ensure-bridge.mjs'), `
    import { writeFileSync } from 'node:fs';
    writeFileSync(process.env.ENSURE_MARKER, '');
    console.log('{}');
  `);
  const output = await invoke(join(copied, 'hooks/run-hook.sh'), ['session-start'], {
    env: { ...env, ENSURE_MARKER: marker }, cwd: dir,
  });
  assert.deepEqual(JSON.parse(output), {});
  assert.equal(statSync(marker).size, 0);
});

test('launcher resolves Node from overrides, Homebrew, Volta, nvm and fnm with reduced PATH', async (t) => {
  const { env, dir, home } = fixture(t);
  const nodeInstallations = [
    ['AGY_REMOTE_NODE_BIN', join(dir, 'explicit node'), ''],
    ['HOMEBREW_PREFIX', join(dir, 'homebrew'), 'bin/node'],
    ['VOLTA_HOME', join(dir, 'volta'), 'bin/node'],
    ['NVM_DIR', join(dir, 'nvm'), 'versions/node/v24.1.0/bin/node'],
    ['FNM_DIR', join(home, 'Library/Application Support/fnm'), 'node-versions/v24.1.0/installation/bin/node'],
  ];
  for (const [variable, root, suffix] of nodeInstallations) {
    const node = suffix ? join(root, suffix) : root;
    mkdirSync(dirname(node), { recursive: true });
    const marker = join(dir, variable + '.ran');
    writeFileSync(node, '#!/bin/sh\n: > "$NODE_MARKER"\nexec "$TEST_NODE" "$@"\n', { mode: 0o755 });
    const output = await invoke(launcher, ['pre-tool-use'], {
      env: { ...env, PATH: '/usr/bin:/bin', [variable]: root, NODE_MARKER: marker, TEST_NODE: process.execPath },
      cwd: dir, stdin: JSON.stringify(input),
    });
    assert.deepEqual(JSON.parse(output), {}, variable);
    assert.equal(statSync(marker).size, 0, variable);
    rmSync(node);
  }
});

test('launcher passes through from a copied plugin without the bridge and when Node fails', async (t) => {
  const { dir, env } = fixture(t);
  const copied = join(dir, 'copied-plugin');
  cpSync(plugin, copied, { recursive: true });
  const missingBridge = join(copied, 'hooks/run-hook.sh');
  const failedNode = { ...env, AGY_REMOTE_NODE_BIN: '/bin/false' };
  for (const [file, variables] of [[missingBridge, env], [launcher, failedNode]]) {
    const run = async (event) => JSON.parse(await invoke(file, [event], { env: variables, cwd: dir }));
    for (const event of ['pre-tool-use', 'session-start', 'post-tool-use', 'stop']) {
      assert.deepEqual(await run(event), {});
    }
  }
  await assert.rejects(invoke(missingBridge, ['mcp'], { env, cwd: dir }),
    /Hook exited with 1: LAN Remote MCP could not start/);
});

test('launcher passes through when no Node installation is available', {
  skip: ['/opt/homebrew/bin/node', '/usr/local/bin/node'].some((file) => existsSync(file)),
}, async (t) => {
  const { dir, env } = fixture(t);
  const output = await invoke(launcher, ['pre-tool-use'], {
    env: { ...env, PATH: join(dir, 'empty-path') }, cwd: dir,
  });
  assert.equal(output, '{}\n');
});
