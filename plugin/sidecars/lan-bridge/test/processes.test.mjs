import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';

function setup(t) {
  const dir = mkdtempSync(join(tmpdir(), 'agy-proc-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const runtime = join(dir, 'runtime.json');
  function run(script, input = '{}') {
    const path = fileURLToPath(new URL('../../../' + script, import.meta.url));
    const start = performance.now();
    const p = spawnSync(process.execPath, [path], {
      input,
      encoding: 'utf8',
      timeout: 2000,
      env: { ...process.env, AGY_REMOTE_RUNTIME_PATH: runtime },
    });
    const ms = performance.now() - start;
    assert.equal(p.status, 0, p.stderr || p.error?.message);
    return {
      lines: p.stdout
        .trim()
        .split('\n')
        .map((s) => JSON.parse(s)),
      ms,
    };
  }
  return { runtime, run };
}
test('pre hook asks within 200ms on missing runtime and stopped sidecar; bad stdin exits zero', (t) => {
  const { runtime, run } = setup(t);
  for (const setup of [
    () => {},
    () =>
      writeFileSync(runtime, JSON.stringify({ ipcHost: '127.0.0.1', ipcPort: 1, ipcSecret: 'secret' })),
  ]) {
    setup();
    const { lines, ms } = run('hooks/pre-tool-use.mjs');
    assert.equal(lines[0].decision, 'ask');
    assert.equal(typeof lines[0].reason, 'string');
    assert.ok(ms < 200, 'elapsed ' + ms + ' ms');
    t.diagnostic('pre-tool-use fallback ' + ms.toFixed(1) + ' ms');
  }
  assert.equal(run('hooks/pre-tool-use.mjs', '{').lines[0].decision, 'ask');
  for (const hook of ['post-tool-use', 'stop'])
    assert.deepEqual(run('hooks/' + hook + '.mjs').lines, [{}]);
});
test('MCP initialize, notification, schema, unavailable answer and invalid arguments', (t) => {
  const { run } = setup(t);
  const request = (id, method, params) => JSON.stringify({ jsonrpc: '2.0', id, method, params });
  const input =
    [
      request(1, 'initialize', { protocolVersion: '2024-11-05' }),
      request(undefined, 'notifications/initialized'),
      request(2, 'tools/list'),
      request(3, 'tools/call', {
        name: 'ask_remote_user',
        arguments: { question: 'Pick', options: ['A'] },
      }),
      request(4, 'tools/call', { name: 'ask_remote_user', arguments: { question: 42 } }),
    ].join('\n') + '\n';
  const { lines } = run('mcp/server.mjs', input);
  assert.equal(lines.length, 4);
  const byId = new Map(lines.map((r) => [r.id, r]));
  assert.equal(byId.get(1).result.protocolVersion, '2024-11-05');
  const [tool] = byId.get(2).result.tools;
  assert.equal(tool.name, 'ask_remote_user');
  assert.deepEqual(tool.inputSchema.required, ['question', 'options']);
  assert.equal(JSON.parse(byId.get(3).result.content[0].text).status, 'unavailable');
  assert.equal(byId.get(4).error.code, -32602);
});

test('pre hook still produces an ask decision through a symlinked plugin installation', async (t) => {
  const { symlinkSync } = await import('node:fs');
  const dir = mkdtempSync(join(tmpdir(), 'agy-linked-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  symlinkSync(fileURLToPath(new URL('../../../', import.meta.url)), join(dir, 'plugin'), 'dir');
  const p = spawnSync(process.execPath, [join(dir, 'plugin/hooks/pre-tool-use.mjs')], {
    env: { ...process.env, AGY_REMOTE_RUNTIME_PATH: join(dir, 'missing') },
    encoding: 'utf8',
    input: '{}',
    timeout: 1000,
  });
  assert.equal(p.status, 0);
  assert.match(p.stdout, /"decision":"ask"/);
});
