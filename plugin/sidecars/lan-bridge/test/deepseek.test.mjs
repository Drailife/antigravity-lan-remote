import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { zstdCompressSync } from 'node:zlib';
import { DeepSeekHarness, readSessionFrames, dshLaunchCommand } from '../src/deepseek.mjs';

function makeTempDir() {
  return mkdtempSync(join(tmpdir(), 'agy-dsh-test-'));
}

function writeZstdFrames(filePath, frames) {
  const buffers = frames.map((lines) =>
    zstdCompressSync(Buffer.from(lines.map((o) => JSON.stringify(o)).join('\n') + '\n', 'utf8'))
  );
  writeFileSync(filePath, Buffer.concat(buffers));
}

test('DeepSeekHarness decodes concatenated multi-frame zstd sessions, titles, tools, and images', () => {
  const dir = makeTempDir();
  try {
    const sessionId = 'session-11111111-2222-3333-4444-555555555555';
    const sdir = join(dir, 'sessions', '--Users-test-demo--', sessionId);
    mkdirSync(sdir, { recursive: true });
    const file = join(sdir, 'session.v4.jsonl.zstd');

    writeZstdFrames(file, [
      [{ type: 'session', version: 4, id: sessionId, createdAt: 1797821100000, cwd: '/Users/test/demo', delegationDepth: 0 }],
      [
        { type: 'turn/start', seq: 1, time: 1797821101000, data: { turn: 1 } },
        {
          type: 'user/message',
          seq: 2,
          time: 1797821101100,
          data: { content: [{ type: 'text', text: '帮我检查一下日志' }], source: { kind: 'user' } },
        },
        {
          type: 'user/message',
          seq: 21,
          time: 1797821101150,
          data: { content: [{ type: 'text', text: '<system-reminder>\nCurrent working directory...\n</system-reminder>' }], source: { kind: 'system' } },
        },
        { type: 'session/title', seq: 3, time: 1797821101200, data: { title: '检查项目日志' } },
      ],
      [
        {
          type: 'tool/call',
          seq: 4,
          time: 1797821102000,
          data: { name: 'bash', arguments: JSON.stringify({ description: 'Inspect error log', command: 'tail -n 20 app.log' }) },
        },
        {
          type: 'assistant/message',
          seq: 5,
          time: 1797821103000,
          data: {
            message: {
              role: 'assistant',
              content: [
                { type: 'reasoning', text: 'internal thought should be omitted from bubble' },
                { type: 'text', text: '已经检查完毕，附图：[截图](</Users/test/.dsh/attachments/out.png>)' },
              ],
            },
          },
        },
        { type: 'turn/end', seq: 6, time: 1797821104000, data: { turn: 1, reason: { kind: 'completed' } } },
      ],
    ]);

    const { lines } = readSessionFrames(file, 0);
    assert.equal(lines.length, 8);

    const dsh = new DeepSeekHarness({ dshDir: dir, dshBin: null });
    dsh.scan();
    const id = 'dsh:' + sessionId;
    const summary = dsh.summaries.get(id);
    assert.ok(summary);
    assert.equal(summary.provider, 'deepseek');
    assert.equal(summary.title, '检查项目日志');
    assert.equal(summary.projectPath, '/Users/test/demo');
    assert.equal(summary.runState, 'idle');

    const items = dsh.transcripts.get(id);
    assert.equal(items.length, 3);
    assert.equal(items[0].role, 'user');
    assert.equal(items[0].text, '帮我检查一下日志');
    assert.equal(items[1].kind, 'tool_call');
    assert.match(items[1].text, /Inspect error log/);
    assert.equal(items[2].role, 'assistant');
    assert.equal(items[2].images?.length, 1);
    assert.equal(items[2].images[0].path, '/Users/test/.dsh/attachments/out.png');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('DeepSeekHarness filters subagent sessions and supports archive/delete', () => {
  const dir = makeTempDir();
  try {
    const mainId = 'session-aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
    const subId = 'session-99999999-8888-7777-6666-555555555555';
    const mainDir = join(dir, 'sessions', '--Users-test-proj--', mainId);
    const subDir = join(dir, 'sessions', '--Users-test-proj--', subId);
    mkdirSync(mainDir, { recursive: true });
    mkdirSync(subDir, { recursive: true });

    writeZstdFrames(join(mainDir, 'session.v4.jsonl.zstd'), [
      [
        { type: 'session', version: 4, id: mainId, createdAt: 1797821100000, cwd: '/Users/test/proj', delegationDepth: 0 },
        { type: 'user/message', seq: 1, time: 1797821101000, data: { content: [{ type: 'text', text: '主任务' }] } },
      ],
    ]);
    writeZstdFrames(join(subDir, 'session.v4.jsonl.zstd'), [
      [
        { type: 'session', version: 4, id: subId, createdAt: 1797821100000, cwd: '/Users/test/proj', delegationDepth: 1 },
        { type: 'user/message', seq: 1, time: 1797821101000, data: { content: [{ type: 'text', text: '子任务' }] } },
      ],
    ]);

    const events = [];
    const dsh = new DeepSeekHarness({ dshDir: dir, dshBin: null, emit: (t, p) => events.push([t, p]) });
    dsh.scan();
    assert.equal(dsh.summaries.size, 1);
    assert.ok(dsh.summaries.has('dsh:' + mainId));
    assert.ok(!dsh.summaries.has('dsh:' + subId));

    const del = dsh.deleteConversation('dsh:' + mainId);
    assert.equal(del.ok, true);
    assert.equal(dsh.summaries.size, 0);
    assert.equal(events.at(-1)[0], 'conversation.deleted');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('DeepSeekHarness spawns fake dsh CLI for createConversation and sendMessage', async () => {
  const dir = makeTempDir();
  try {
    const fakeBin = join(dir, 'fake-dsh.sh');
    const createdId = 'session-12345678-1234-1234-1234-1234567890ab';
    writeFileSync(
      fakeBin,
      `#!/bin/sh
echo '{"type":"session","sessionId":"${createdId}"}'
cat >/dev/null
exit 0
`
    );
    chmodSync(fakeBin, 0o755);

    const dsh = new DeepSeekHarness({ dshDir: dir, dshBin: fakeBin });
    const res = await dsh.createConversation('hello dsh', 'Hello', { cwd: dir });
    assert.equal(res.ok, true);
    assert.equal(res.conversationId, 'dsh:' + createdId);

    // Wait for child close to mark idle, then test sendMessage
    await new Promise((r) => setTimeout(r, 80));
    const sendRes = await dsh.sendMessage('dsh:' + createdId, 'follow up');
    assert.equal(sendRes.ok, true);
    assert.equal(sendRes.conversationId, 'dsh:' + createdId);
    dsh.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('Windows 桌面 CLI 保留带空格路径和特殊参数，不通过 shell', t => {
  const root = makeTempDir();
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const exe = join(root, 'DeepSeek Harness.exe');
  writeFileSync(exe, '');
  chmodSync(exe, 0o755);
  const bin = join(root, 'resources', 'runtime', 'cli', 'bin', 'dsh.cmd');
  const args = ['headless', '中文 & echo "hello" %PATH%'];
  const command = dshLaunchCommand(bin, args, 'win32');
  assert.equal(command.bin, exe);
  assert.equal(command.shell, false);
  assert.equal(command.env.ELECTRON_RUN_AS_NODE, '1');
  assert.deepEqual(command.args.slice(2), args);
  assert.equal(dshLaunchCommand('/usr/bin/dsh', args, 'darwin').bin, '/usr/bin/dsh');
});
