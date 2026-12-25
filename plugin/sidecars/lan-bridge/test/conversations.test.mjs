import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import {
  chmodSync,
  existsSync,
  mkdtempSync,
  mkdirSync,
  rmSync,
  readFileSync,
  writeFileSync,
  appendFileSync,
  renameSync,
  statSync,
} from 'node:fs';
import { createServer } from 'node:http';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { Conversations, agyEnvironment } from '../src/conversations.mjs';

function setup(t, opts = {}, id = 'conv') {
  const brainDir = mkdtempSync(join(tmpdir(), 'agy-brain-'));
  const dir = join(brainDir, id, '.system_generated', 'logs');
  mkdirSync(dir, { recursive: true });
  const events = [];
  const conversations = new Conversations({
    brainDir,
    emit: (type, payload) => events.push({ type, payload }),
    ...opts,
  });
  t.after(() => {
    conversations.close();
    rmSync(brainDir, { recursive: true, force: true });
  });
  return { path: join(dir, 'transcript.jsonl'), conversations, events };
}

function jsonl(...records) {
  return records.map((record) => JSON.stringify(record) + '\n').join('');
}

test('native user records expose clean text and seed only the default title', (t) => {
  const id = '14baeb07-f7f5-485a-a096-5726874f9d96';
  const { path, conversations, events } = setup(t, {}, id);
  const first = '检查 ' + 'x'.repeat(70) + '\n验证结果';
  const time = '2026-12-08T07:10:00.000Z';
  writeFileSync(
    path,
    jsonl(
      {
        source: 'USER_EXPLICIT',
        type: 'USER_INPUT',
        content: '<USER_REQUEST> \n </USER_REQUEST><ADDITIONAL_METADATA>hidden</ADDITIONAL_METADATA>',
      },
      {
        source: 'USER_EXPLICIT',
        created_at: time,
        content: '<SYSTEM_MESSAGE>hidden</SYSTEM_MESSAGE>' +
          `<USER_REQUEST> \n${first}\n </USER_REQUEST>` +
          '<ADDITIONAL_METADATA>hidden</ADDITIONAL_METADATA>' +
          '<USER_SETTINGS_CHANGE>hidden</USER_SETTINGS_CHANGE>',
      },
      { type: 'USER_INPUT', content: '  Plain user input  ' }
    )
  );
  conversations.scan();
  assert.deepEqual(conversations.transcript(id).map(({ role, kind, text }) => [role, kind, text]), [
    ['user', 'text', first],
    ['user', 'text', 'Plain user input'],
  ]);
  assert.equal(conversations.transcript(id)[0].timestamp, time);
  assert.equal(conversations.list()[0].title, first.slice(0, 60));
  assert.equal(conversations.list()[0].lastMessagePreview, 'Plain user input');

  conversations.observe(
    { conversationId: id, conversationTitle: '<USER_REQUEST> Desk title </USER_REQUEST>' },
    'running'
  );
  appendFileSync(
    path,
    jsonl({ type: 'USER_INPUT', content: '<USER_REQUEST>Later request</USER_REQUEST>' })
  );
  conversations.scan();
  assert.equal(conversations.list()[0].title, 'Desk title');
  assert.equal(conversations.list()[0].lastMessagePreview, 'Later request');
  assert.doesNotMatch(JSON.stringify(events), /<\/?USER_REQUEST>|hidden/);
});

test('native tool activity is concise, whitelisted, redacted and independently cursorable', (t) => {
  const { path, conversations, events } = setup(t);
  const prefix = jsonl(
    { source: 'SYSTEM', type: 'USER_INPUT', content: 'private system output' },
    { type: 'SYSTEM_MESSAGE', content: 'private system output' },
    { source: 'MODEL', type: 'GENERIC', content: 'private file dump'.repeat(5000) }
  );
  const offset = Buffer.byteLength(prefix);
  const call = (name, args, fields) => ({ name, args, ...fields });
  const command = 'TOKEN=private ' + 'x'.repeat(70);
  const time = '2026-12-08T07:10:12.000Z';
  const toolCalls = [
    call('read_file', { Path: JSON.stringify('/abs/source.swift') }),
    call('view_file', { AbsolutePath: 'other.swift' }),
    call('fast_read_slices', {
      Slices: JSON.stringify([{ Path: '/a/one.swift' }, { Path: '/b/two.swift' }]),
    }),
    call('fast_quick_outline', { Paths: JSON.stringify(['/one/a.swift', '/two/b.swift']) }),
    call('edit_file', {
      TargetFile: '/some/doc.swift',
      Target: 'private target',
      Replacement: 'private replacement',
    }),
    call('fast_apply_edits', {
      Edits: [{ Path: '/other/doc.swift', Replacement: 'private replacement' }],
    }),
    call('write_file', { Path: '/write/new.swift', Content: 'private file body' }),
    call('run_command', { CommandLine: JSON.stringify(command) }),
    call('fast_run_checks', { CommandLine: 'ignored' }, { toolSummary: '  Build\nprivate extra line' }),
    call('search_web', { Query: JSON.stringify('Bark help') }),
    call('grep_search', { Pattern: 'y'.repeat(200) }),
    call('find_by_name', { Pattern: '*.swift' }),
    call('fast_batch_search', {}, { toolSummary: 'Find tests' }),
    call('call_mcp_tool', { ToolName: JSON.stringify('ask_remote_user'), Arguments: 'private data' }),
    call('unknown_tool', { Content: 'private content' }),
    call('update_focus', {}),
    call('update_steps', {}),
    null,
  ];
  writeFileSync(
    path,
    prefix + jsonl({
      source: 'MODEL',
      type: 'PLANNER_RESPONSE',
      created_at: time,
      thinking: 'private reasoning',
      content: '   Finished.  \n',
      tool_calls: toolCalls,
    })
  );
  conversations.scan();
  const items = conversations.transcript('conv');
  assert.deepEqual(items.map((item) => item.text), [
    '已分析 source.swift',
    '已分析 other.swift',
    '已分析 one.swift, two.swift',
    '已分析 a.swift, b.swift',
    '已修改 doc.swift',
    '已修改 doc.swift',
    '已写入 new.swift',
    '执行命令: [REDACTED] ' + 'x'.repeat(49),
    '执行命令: Build',
    '已搜索: Bark help',
    '已搜索: ' + 'y'.repeat(135),
    '已搜索: *.swift',
    '已搜索: Find tests',
    '调用工具: ask_remote_user',
    '执行操作: unknown_tool',
    'Finished.',
  ]);
  assert.ok(items.every((item) => item.timestamp === time && item.text.length <= 140));
  for (const [idx, item] of items.slice(0, -1).entries()) {
    assert.equal(item.id, `evt_${offset}_tc_${idx}`);
    assert.equal(item.role, 'tool');
    assert.equal(item.kind, 'tool_call');
    assert.equal(typeof item.toolName, 'string');
  }
  assert.equal(items[13].toolName, 'call_mcp_tool');
  assert.deepEqual(items.at(-1), {
    id: `evt_${offset}_msg`,
    conversationId: 'conv',
    role: 'assistant',
    kind: 'text',
    text: 'Finished.',
    toolName: null,
    toolStatus: null,
    timestamp: time,
  });
  assert.deepEqual(conversations.transcript('conv', items[14].id, 1), items.slice(-1));
  assert.deepEqual(
    events.filter((event) => event.type === 'transcript.delta').map(({ payload }) => payload.items),
    [items]
  );
  assert.doesNotMatch(JSON.stringify(events), /private/);
});

test('truncated Edits strings never leak code snippets into file activity summaries', (t) => {
  const { path, conversations } = setup(t);
  writeFileSync(
    path,
    jsonl({
      type: 'PLANNER_RESPONSE',
      created_at: '2026-12-09T12:00:00Z',
      tool_calls: [
        {
          name: 'edit_file',
          args: {
            Path: '"/Users/user/Project/src/ui/app.js"',
            Edits: '[{"Replacement":"const url = `${base}/${key}`\\n  if (x) { // truncated',
          },
        },
        {
          name: 'mcp_agy-fast_fast_apply_edits',
          args: {
            edits: JSON.stringify([{ path: '/repo/a.ts' }, { path: '/repo/b.ts' }]),
          },
        },
      ],
    })
  );
  conversations.scan();
  const texts = conversations.transcript('conv').map((i) => i.text);
  assert.deepEqual(texts, ['已修改 app.js', '已修改 a.ts, b.ts']);
});

test('latest transcript text wins over later tools, hooks, and service previews', async (t) => {
  const { path, conversations, events } = setup(t, {
    lsAddress: '127.0.0.1:9000',
    csrfToken: 'local',
    fetchImpl: async () => Response.json({
      conversation: { id: 'conv', title: 'conv', lastMessagePreview: '<USER_REQUEST> stale </USER_REQUEST>' },
    }),
  });
  const tool = {
    type: 'PLANNER_RESPONSE',
    created_at: 'invalid',
    content: '   ',
    tool_calls: [{ name: 'read_file', args: { Path: '/local/file.swift' } }],
  };
  writeFileSync(path, jsonl(tool));
  conversations.scan();
  assert.equal(conversations.list()[0].lastMessagePreview, '已分析 file.swift');
  assert.equal(
    conversations.transcript('conv')[0].timestamp,
    new Date(statSync(path).mtimeMs).toISOString()
  );

  appendFileSync(path, jsonl({ type: 'USER_INPUT', content: '<USER_REQUEST> First </USER_REQUEST>' }));
  conversations.scan();
  assert.equal(conversations.list()[0].lastMessagePreview, 'First');
  const final = 'Finished TOKEN=PrivateValue ' + 'x'.repeat(260);
  appendFileSync(path, jsonl({ type: 'PLANNER_RESPONSE', content: ' ' + final + ' ' }, tool));
  conversations.scan();
  const expected = ('Finished [REDACTED] ' + 'x'.repeat(260)).slice(0, 240);
  assert.equal(conversations.list()[0].lastMessagePreview, expected);

  conversations.observe(
    { conversationId: 'conv', lastUserInput: '<USER_REQUEST> Stale hook </USER_REQUEST>' },
    'idle'
  );
  await conversations.refresh('conv');
  assert.equal(conversations.list()[0].lastMessagePreview, expected);
  assert.equal(conversations.list()[0].title, 'First');
  const count = events.length;
  appendFileSync(
    path,
    jsonl({ type: 'GENERIC', content: 'ignored' }, { type: 'PLANNER_RESPONSE', thinking: 'ignored' })
  );
  conversations.scan();
  assert.equal(events.length, count);
});

test('legacy records retain their metadata and safe tool text while dropping raw payloads', (t) => {
  const { path, conversations } = setup(t);
  const timestamp = '2026-12-09T00:00:00Z';
  writeFileSync(
    path,
    jsonl(
      {
        eventId: 'legacy-user',
        message: {
          role: 'user',
          content: [
            { text: '<USER_REQUEST>  Legacy  </USER_REQUEST>' },
            { text: '<ADDITIONAL_METADATA>hidden</ADDITIONAL_METADATA>' },
          ],
        },
        timestamp,
      },
      { id: 'legacy-tool', toolCall: { name: 'build' }, text: 'Building', toolStatus: 'running' },
      {
        toolCall: { name: 'write_file', args: { Path: '/abs/a.swift', Content: 'hidden' } },
        text: 'hidden output',
      },
      {
        toolResult: { name: 'edit_file', args: { Path: '/abs/b.swift', Replacement: 'hidden' } },
        content: 'hidden diff',
      },
      { type: 'PLANNER_RESPONSE', content: '<USER_REQUEST>quoted tags</USER_REQUEST>' },
      { role: 'system', kind: 'status', text: 'legacy system event' }
    )
  );
  conversations.scan();
  const items = conversations.transcript('conv');
  assert.deepEqual(items.map(({ role, kind, text }) => [role, kind, text]), [
    ['user', 'text', 'Legacy'],
    ['tool', 'tool_call', 'Building'],
    ['tool', 'tool_call', '已写入 a.swift'],
    ['tool', 'tool_result', '已修改 b.swift'],
    ['assistant', 'text', 'quoted tags'],
    ['system', 'status', 'legacy system event'],
  ]);
  assert.equal(items[0].id, 'legacy-user');
  assert.equal(items[0].timestamp, '2026-12-09T00:00:00.000Z');
  assert.equal(items[1].id, 'legacy-tool');
  assert.equal(items[1].toolStatus, 'running');
  assert.equal(conversations.list()[0].lastMessagePreview, 'quoted tags');
});
test(
  'tail buffers split UTF-8, skips malformed lines and emits appended records exactly once without writing',
  { timeout: 4000 },
  async (t) => {
    const { path, conversations: c, events } = setup(t);
    const line = Buffer.from(JSON.stringify({ id: '2', role: 'user', content: '你好' }) + '\n');
    const split = line.indexOf(Buffer.from('你')) + 1;
    const initial = Buffer.concat([
      Buffer.from('bad json\n{"id":"1","role":"assistant","text":"first"}\n'),
      line.subarray(0, split),
    ]);
    writeFileSync(path, initial);
    const mtime = statSync(path).mtimeMs;
    c.start();
    assert.deepEqual(
      c.transcript('conv').map((i) => i.text),
      ['first']
    );
    assert.deepEqual(readFileSync(path), initial);
    assert.equal(statSync(path).mtimeMs, mtime);
    appendFileSync(path, line.subarray(split));
    while (
      !events.some((e) => e.type === 'transcript.delta' && e.payload.items.some((i) => i.id === '2'))
    )
      await delay(20);
    assert.deepEqual(
      c.transcript('conv', '1', 1).map((i) => i.text),
      ['你好']
    );
    assert.deepEqual(readFileSync(path), Buffer.concat([initial, line.subarray(split)]));
    c.scan();
    assert.equal(
      events.filter((e) => e.type === 'transcript.delta').flatMap((e) => e.payload.items).length,
      2
    );
    renameSync(path, path + '.old');
    writeFileSync(path, '{"text":"replacement"}\n');
    c.scan();
    assert.deepEqual(
      c.transcript('conv').map((i) => i.text),
      ['replacement']
    );
    assert.throws(() => c.transcript('../x'), { status: 404 });
  }
);
test('agentapi is called with separate literal arguments; reports stderr and projectId guidance', async (t) => {
  const calls = [];
  const { conversations: c } = setup(t, {
    exec: async (file, args) => {
      calls.push([file, args]);
      return { stdout: '{"conversationId":"new-id"}', stderr: '' };
    },
  });
  await c.sendMessage('conv', 'hello world');
  assert.equal((await c.createConversation('hello world', 'New title')).conversationId, 'new-id');
  assert.deepEqual(calls, [
    ['agentapi', ['send-message', '--as-user', 'conv', 'hello world']],
    ['agentapi', ['new-conversation', 'hello world']],
  ]);
  const { conversations: broken } = setup(t, {
    exec: async () => {
      throw Object.assign(Error('unavailable'), { stderr: 'missing project' });
    },
  });
  await assert.rejects(broken.createConversation('start'), {
    status: 503,
    code: 'AGENTAPI_UNAVAILABLE',
    message: /projectId/,
    details: { stderr: 'missing project' },
  });
  await assert.rejects(broken.sendMessage('conv', 'again'), {
    status: 503,
    code: 'AGENTAPI_UNAVAILABLE',
  });
});

test('createConversation supports image attachments with or without text prompt', async (t) => {
  const calls = [];
  const { conversations: c } = setup(t, {
    exec: async (file, args) => {
      calls.push([file, args]);
      return { stdout: '{"conversationId":"img-conv-1"}', stderr: '' };
    },
  });
  const resWithText = await c.createConversation('请看看这张截图', '带图新建', {
    images: ['/tmp/shot1.jpg', 'relative/ignored.png', '/tmp/ignored.txt'],
  });
  assert.equal(resWithText.conversationId, 'img-conv-1');
  assert.match(calls[0][1][1], /请看看这张截图/);
  assert.match(calls[0][1][1], /!\[用户上传图片\]\(\/tmp\/shot1\.jpg\)/);
  assert.doesNotMatch(calls[0][1][1], /ignored/);

  const resImageOnly = await c.createConversation('', undefined, {
    images: ['/tmp/shot1.jpg', '/tmp/shot2.png'],
  });
  assert.equal(resImageOnly.conversationId, 'img-conv-1');
  assert.match(calls[1][1][1], /2 张图片/);
  assert.match(calls[1][1][1], /\/tmp\/shot2\.png/);
  assert.equal(c.list(10).find((item) => item.id === 'img-conv-1')?.title, '[图片×2]');
});
test('ConversationService list and detail merge metadata with pending approval counts', async (t) => {
  const calls = [];
  const { conversations: c } = setup(t, {
    lsAddress: '127.0.0.1:9000',
    csrfToken: 'local',
    fetchImpl: async (url, opts) => {
      calls.push([new URL(url).pathname, opts]);
      const detail = url.endsWith('/GetConversation');
      return Response.json(
        detail
          ? { conversation: { id: 'conv', title: 'Detailed' } }
          : { conversations: [{ id: 'conv', title: 'Listed', runState: 'running' }] }
      );
    },
  });
  await c.refresh();
  assert.equal(c.list()[0].title, 'Listed');
  c.observe({ conversationId: 'conv', cwd: '/work' }, 'running');
  c.setPending('conv', 1);
  await c.refresh('conv');
  assert.equal(c.list()[0].title, 'Detailed');
  assert.equal(c.list()[0].runState, 'waiting_approval');
  c.setPending('conv', 0);
  assert.equal(c.list()[0].runState, 'running');
  assert.deepEqual(
    calls.map((c) => c[0]),
    [
      '/product.v1.ConversationService/ListConversations',
      '/product.v1.ConversationService/GetConversation',
    ]
  );
  assert.ok(calls.every(([, opts]) => opts.headers['x-codeium-csrf-token'] === 'local'));
});

test('ERROR_MESSAGE and failed PLANNER_RESPONSE records are surfaced as error items', (t) => {
  const { path, conversations } = setup(t);
  writeFileSync(
    path,
    jsonl(
      { source: 'SYSTEM', type: 'USER_INPUT', content: 'private system output' },
      { source: 'SYSTEM', type: 'ERROR_MESSAGE', content: 'API error: stream reading error: unexpected EOF' },
      { type: 'PLANNER_RESPONSE', status: 'ERROR', content: 'quota exhausted for model' }
    )
  );
  conversations.scan();
  const items = conversations.transcript('conv');
  assert.equal(items.length, 2);
  assert.equal(items[0].kind, 'error');
  assert.match(items[0].text, /unexpected EOF/);
  assert.equal(items[1].kind, 'error');
  assert.match(items[1].text, /quota exhausted/);
});

test('桌面项目按 ID 同步，项目改名、移动和取消归属不改变工作目录', async (t) => {
  const { conversations: c, events } = setup(t, { lsAddress: '', csrfToken: '' });
  c.projectsDir = c.brainDir;
  const save = (name) => writeFileSync(join(c.projectsDir, 'p1.json'), JSON.stringify({ id: 'p1', name }));
  save('项目甲');
  const row = { id: 'conv', projectId: 'p1', projectPath: '/work' };
  c.callDesktopRelayGet = async () => ({ reachable: true, ok: true, data: { conversations: [row] } });
  const refresh = async () => {
    c.lastRelaySyncAt = 0;
    await c.refresh();
    return c.list()[0];
  };
  assert.equal((await refresh()).desktopProjectName, '项目甲');
  c.observe({ conversationId: 'conv', cwd: '/work/sub' }, 'running');
  assert.equal(c.list()[0].desktopProjectId, 'p1');
  save('改名后的项目');
  assert.equal((await refresh()).desktopProjectName, '改名后的项目');
  assert.equal(events.at(-1).payload.desktopProjectName, '改名后的项目');
  row.projectId = 'p2';
  writeFileSync(join(c.projectsDir, 'p2.json'), '{');
  assert.equal((await refresh()).desktopProjectId, 'p2');
  assert.equal(c.list()[0].desktopProjectName, undefined);
  row.projectId = '';
  assert.equal((await refresh()).desktopProjectName, '最近');
  assert.equal(c.list()[0].projectPath, '/work');
  assert.equal(c.list()[0].desktopProjectId, '');
});

test('ConversationService 读取嵌套项目元数据，缺字段时保留原归属', async (t) => {
  const { conversations: c } = setup(t, {
    lsAddress: 'localhost', csrfToken: 'test',
    fetchImpl: async url => Response.json(url.endsWith('/GetConversation')
      ? { conversation: { id: 'a', title: '更新' } }
      : { conversations: [
          { id: 'a', metadata: { projectId: 'p', projectName: '示例项目' } },
          { id: 'b', projectId: '../invalid' },
          { id: 'c', projectPath: '/legacy' },
        ] }),
  });
  await c.refresh();
  await c.refresh('a');
  assert.equal(c.summaries.get('a').desktopProjectId, 'p');
  assert.equal(c.summaries.get('a').desktopProjectName, '示例项目');
  assert.equal(c.summaries.get('b').desktopProjectId, undefined);
  assert.equal(c.summaries.get('c').desktopProjectId, undefined);
});

test('只终止匹配的 Antigravity 子进程，停止不会产生异常消息', async t => {
  const { conversations: c, events } = setup(t, { agyBin: process.execPath });
  const args = ['-e', 'console.log(JSON.stringify({conversation_id:"agy-new"}));setInterval(()=>{},500)'];
  const result = await c.launchAgy(args, null, { prompt: 'test' });
  const id = result.conversationId;
  assert.equal(id, 'agy-new');
  assert.equal(c.summaries.get(id).agyStopMode, 'process');
  const first = c.agyRuns.get(id).child;
  await c.launchAgy(['-e', 'setInterval(()=>{},500)'], null, { id: 'other', prompt: 'resume' });
  const closed = new Promise(resolve => first.once('close', resolve));
  assert.equal(c.cancelConversation(id).cancelled, true);
  assert.equal(c.summaries.get(id).runState, 'cancelling');
  assert.throws(() => c.cancelConversation(id), { status: 409 });
  await closed;
  assert.equal(c.summaries.get(id).runState, 'idle');
  assert.equal(c.agyRuns.has(id), false);
  assert.equal(c.agyRuns.get('other').child.killed, false);
  assert.equal(events.some(e => e.type === 'transcript.delta'), false);
  const other = new Promise(resolve => c.agyRuns.get('other').child.once('close', resolve));
  c.cancelConversation('other');
  await other;
});

test('桌面 relay 离线时，从持久化缓存与项目目录推断 Antigravity 文件夹归属', async (t) => {
  const { path, conversations: c1 } = setup(t, { lsAddress: '', csrfToken: '' });
  const dir = c1.brainDir;
  const dataDir = join(dir, 'data');
  const projectsDir = join(dir, 'projects');
  mkdirSync(dataDir, { recursive: true });
  mkdirSync(projectsDir, { recursive: true });
  writeFileSync(
    join(projectsDir, 'proj-1.json'),
    JSON.stringify({
      id: 'proj-1',
      name: '远程控制',
      projectResources: { resources: [{ folderUri: 'file:///Users/demo/Projects/remote-ctrl' }] },
    })
  );
  writeFileSync(
    path,
    jsonl({
      type: 'USER_INPUT',
      content: '[agy-fast startup snapshot] Workspace: /Users/demo/Projects/remote-ctrl/app\nhello',
    })
  );

  // Offline scan infers project folder and matching desktop project from transcript + projectsDir
  const offline = new Conversations({ brainDir: dir, dataDir, projectsDir, lsAddress: '', csrfToken: '', codex: false, deepseek: false, claude: false, relay: false });
  offline.scan();
  const inferred = offline.list().find((row) => row.id === 'conv');
  assert.equal(inferred.projectPath, '/Users/demo/Projects/remote-ctrl/app');
  assert.equal(inferred.desktopProjectId, 'proj-1');
  assert.equal(inferred.desktopProjectName, '远程控制');

  // Synced desktop metadata is persisted across restarts even when relay is offline
  offline.callDesktopRelayGet = async () => ({
    reachable: true,
    ok: true,
    data: { conversations: [{ id: 'conv', title: '桌面标题', projectId: 'proj-1', projectPath: '/Users/demo/Projects/remote-ctrl' }] },
  });
  await offline.refresh();
  const restarted = new Conversations({ brainDir: dir, dataDir, projectsDir: null, lsAddress: '', csrfToken: '', codex: false, deepseek: false, claude: false, relay: false });
  restarted.scan();
  const restored = restarted.list().find((row) => row.id === 'conv');
  assert.equal(restored.title, '桌面标题');
  assert.equal(restored.desktopProjectId, 'proj-1');
  assert.equal(restored.desktopProjectName, '远程控制');
  assert.equal(restored.projectPath, '/Users/demo/Projects/remote-ctrl');
  offline.close();
  restarted.close();
  c1.close();
});

test('桌面端拒绝或已结束时不误报成功，不向空闲会话发送消息', async t => {
  const { conversations: c } = setup(t, { lsAddress: '', csrfToken: '' });
  c.observe({ conversationId: 'a' }, 'running');
  let state = 'RUN_STATE_RUNNING';
  c.callDesktopRelayGet = async () => ({ ok: true, data: { conversations: [{ id: 'a', runState: state }] } });
  let sends = 0;
  c.callDesktopRelay = async () => { sends++; return { ok:false }; };
  await assert.rejects(c.cancelConversation('a'), { status: 503 });
  assert.equal(c.summaries.get('a').runState, 'running');
  state = 'RUN_STATE_IDLE';
  await c.cancelConversation('a');
  assert.equal(c.summaries.get('a').runState, 'idle');
  assert.equal(sends, 1);
});

test('桌面状态同步纠正漏失的结束事件，慢请求不叠加且失败可重试', async t => {
  const { conversations: c } = setup(t);
  c.update('desktop-test', { runState: 'running' });
  let release;
  let calls = 0;
  c.refresh = async () => {
    calls++;
    await new Promise(resolve => { release = resolve; });
    c.update('desktop-test', { runState: 'idle' });
  };
  const pending = c.syncDesktopState();
  await c.syncDesktopState();
  assert.equal(calls, 1);
  assert.equal(c.summaries.get('desktop-test').runState, 'running');
  release();
  await pending;
  assert.equal(c.summaries.get('desktop-test').runState, 'idle');
  c.refresh = async () => { throw Error('offline'); };
  await c.syncDesktopState();
  c.refresh = async () => { calls++; };
  await c.syncDesktopState();
  assert.equal(calls, 2);
});

test('agy inherits only an enabled loopback HTTPS proxy on macOS', () => {
  const proxy = () => '  HTTPSEnable : 1\n  HTTPSProxy : 127.0.0.1\n  HTTPSPort : 7892\n';
  const env = { NO_PROXY: 'internal' };
  const result = agyEnvironment(env, 'darwin', proxy);
  assert.equal(result.HTTPS_PROXY, 'http://127.0.0.1:7892');
  assert.equal(result.NO_PROXY, 'internal,localhost,127.0.0.1,::1');
  assert.equal(agyEnvironment(result, 'darwin', proxy), result);
  assert.equal(agyEnvironment(env, 'win32', proxy), env);
  assert.equal(agyEnvironment(env, 'darwin', () => proxy().replace('127.0.0.1', 'remote')), env);
  assert.equal(agyEnvironment(env, 'darwin', () => proxy().replace('Enable : 1', 'Enable : 0')), env);
  assert.equal(env.HTTPS_PROXY, undefined);
});

test('missing agy catalog never fabricates model IDs and retains last success', async t => {
  const { conversations: c } = setup(t, { agyBin: false });
  assert.deepEqual((await c.fetchModels()).antigravity, []);
  const previous = [{ id: 'real-model', label: 'Real model' }];
  c.modelsCache.value.antigravity = previous;
  assert.deepEqual((await c.fetchModels(true)).antigravity, previous);
});

test('agy create and resume pass the explicit model without forcing auto permissions', async t => {
  const id = 'test-12345678';
  const { conversations: c } = setup(t, { agyBin: process.execPath }, id);
  c.sessionSource.set(id, 'cli');
  c.launchAgy = args => args;
  const options = { model: 'gemini-4-neon-high', target: 'cli' };
  for (const args of [await c.createConversation('hello', undefined, options), await c.sendMessage(id, 'again', options)]) {
    assert.deepEqual(args.slice(-2), ['--model', options.model]);
    assert.ok(!args.includes('--mode'));
  }
});

test('桌面新建失败时区分未送达与结果未知，且禁止转发给本地 CLI', async t => {
  const results = [
    [() => { throw new TypeError('fetch failed', { cause: { code: 'ECONNREFUSED' } }); }, 503],
    [() => Response.json({ ok: false, delivery: 'not_sent', error: 'Desktop unavailable' }, { status: 503 }), 503],
    [() => { throw new DOMException('Timeout', 'TimeoutError'); }, 502],
    [() => { throw new TypeError('fetch failed', { cause: { code: 'UND_ERR_SOCKET' } }); }, 502],
    [() => Response.json({ ok: false, delivery: 'unknown' }, { status: 502 }), 502],
    [() => new Response('not JSON'), 502],
    [() => Response.json({ ok: true, conversationId: ' ', stdout: '{"id":42}' }), 502],
    [() => Response.json({ ok: true, stdout: '{"conversation_id":"desktop123"}' }), 200],
  ];
  const calls = [];
  let respond;
  const { conversations: c } = setup(t, {
    agyBin: process.execPath, lsAddress: '', relayUrl: 'http://127.0.0.1:18767',
    fetchImpl: async (url, request) => { calls.push({ url, request }); return respond(); },
  });
  c.relayTokenPath = join(c.brainDir, 'relay-token');
  t.mock.method(c, 'launchAgy', () => assert.fail('禁止降级到 agy CLI'));
  t.mock.method(c, 'agent', () => assert.fail('禁止在 bridge 二次投递'));
  const create = () => c.createConversation('hello', 'Desktop', { target: 'desktop', model: 'gemini-pro' });
  await assert.rejects(create(), { status: 503, code: 'AGENTAPI_UNAVAILABLE', message: /未发送/ });
  assert.deepEqual(calls, []);
  writeFileSync(c.relayTokenPath, 'token');
  for (const [response, status] of results) {
    respond = response;
    if (status === 200) {
      assert.deepEqual(await create(), {
        ok: true, conversationId: 'desktop123', provider: 'antigravity', via: 'desktop-relay',
      });
      continue;
    }
    await assert.rejects(create(), {
      status,
      code: status === 503 ? 'AGENTAPI_UNAVAILABLE' : 'AGENTAPI_ERROR',
      message: status === 503 ? /未发送/ : /请.*核实/,
    });
    assert.equal(c.summaries.size, 0);
  }
  assert.equal(calls.length, results.length);
  for (const { url, request } of calls) {
    assert.equal(new URL(url).pathname, '/new-conversation');
    assert.equal(request.redirect, 'error');
    assert.deepEqual(JSON.parse(request.body), { prompt: 'hello', title: 'Desktop', model: 'gemini-pro' });
  }
  assert.equal(c.summaries.get('desktop123').agySource, 'desktop');
});

test('直接使用桌面 agentapi 新建时，未取得会话 ID 或进程超时均须核实', async t => {
  let ambiguousFailure = false;
  const { conversations: c } = setup(t, {
    exec: async () => {
      if (ambiguousFailure) throw Object.assign(new Error('timed out'), { killed: true, signal: 'SIGTERM' });
      return { stdout: 'request accepted' };
    },
  });
  for (const timedOut of [false, true]) {
    ambiguousFailure = timedOut;
    await assert.rejects(c.createConversation('hello', '', { target: 'desktop' }), {
      status: 502, code: 'AGENTAPI_ERROR', message: /请.*核实/,
    });
  }
});

test('桌面 relay 仅在创建请求未送达时尝试 agentapi', {
  timeout: 10000, skip: process.platform === 'win32',
}, async t => {
  const home = mkdtempSync(join(tmpdir(), 'agy-relay-'));
  const agentapi = join(home, 'agentapi');
  const launches = join(home, 'launches');
  writeFileSync(agentapi, String.raw`#!/bin/sh
printf '%s\n' "$1" >> "$TEST_LAUNCH_LOG"
case "$*" in
  *no-id*) printf 'request accepted\n';;
  *) printf '{"conversationId":"agentapi123"}\n';;
esac
`, { mode: 0o700 });
  let reply;
  let desktopCalls = 0;
  const service = createServer(async (req, res) => {
    for await (const _ of req) { /* Ensure the service received the request body. */ }
    assert.equal(req.url, '/product.v1.ConversationService/CreateConversation');
    desktopCalls++;
    res.setHeader('Connection', 'close');
    reply(res);
  });
  const reserve = createServer();
  let child;
  let stopped;
  t.after(async () => {
    reserve.close();
    service.close();
    service.closeAllConnections();
    if (child) {
      child.kill();
      await stopped;
    }
    rmSync(home, { recursive: true, force: true });
  });
  for (const server of [service, reserve]) {
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
  }
  const port = reserve.address().port;
  const lsPort = service.address().port;
  await new Promise(resolve => reserve.close(resolve));
  const preload = 'const timeout = AbortSignal.timeout; AbortSignal.timeout = ms => timeout(ms === 30000 ? 500 : ms)';
  const relay = fileURLToPath(new URL('../../lan-bridge-agent/relay.mjs', import.meta.url));
  child = spawn(process.execPath, ['--import', 'data:text/javascript,' + encodeURIComponent(preload), relay], {
    env: { ...process.env, HOME: home, LAN_RELAY_PORT: String(port), AGENTAPI_BIN: agentapi,
      ANTIGRAVITY_LS_ADDRESS: '127.0.0.1:' + lsPort, ANTIGRAVITY_CSRF_TOKEN: 'test', TEST_LAUNCH_LOG: launches },
  });
  stopped = once(child, 'exit');
  assert.equal(await Promise.race([once(child.stdout, 'data').then(() => true), stopped.then(() => false)]), true);
  const token = readFileSync(join(home, '.gemini/antigravity/sidecar_data/lan-bridge-agent/relay-token'), 'utf8').trim();
  const send = async (prompt = 'hello') => {
    const response = await fetch(`http://127.0.0.1:${port}/new-conversation`, {
      method: 'POST', headers: { 'x-relay-token': token }, signal: AbortSignal.timeout(5000),
      body: JSON.stringify({ prompt, projectId: 'p' }),
    });
    return { status: response.status, data: await response.json() };
  };
  for (const respond of [
    res => res.end('{}'),
    res => res.end('{'),
    res => res.writeHead(500).end(),
    res => res.writeHead(503).end(),
    res => res.destroy(),
    () => {}, // The service reads the request, then exceeds the client deadline.
  ]) {
    reply = respond;
    const { status, data } = await send();
    assert.equal(status, 502);
    assert.equal(data.delivery, 'unknown');
    assert.equal(existsSync(launches), false);
  }
  reply = res => res.end('{"conversation":{"id":"desktop123"}}');
  assert.equal((await send()).data.conversationId, 'desktop123');
  assert.equal(desktopCalls, 7);
  assert.equal(existsSync(launches), false);

  reply = res => res.writeHead(501).end();
  assert.equal((await send()).data.conversationId, 'agentapi123');
  await new Promise(resolve => { service.close(resolve); service.closeAllConnections(); });
  assert.equal((await send()).data.conversationId, 'agentapi123');
  const { status, data } = await send('no-id');
  assert.equal(status, 502);
  assert.equal(data.delivery, 'unknown');
  assert.deepEqual(readFileSync(launches, 'utf8').trim().split('\n'), Array(3).fill('new-conversation'));
  rmSync(agentapi);
  const unavailable = await send();
  assert.equal(unavailable.status, 503);
  assert.equal(unavailable.data.delivery, 'not_sent');
});

test('删除与归档拒绝等待审批或有待审批记录的会话', async t => {
  const { conversations: c, events } = setup(t);
  c.callDesktopRelay = async () => assert.fail('审批期间不能删除或归档桌面会话');
  const provider = () => ({
    summaries: new Map(), close() {},
    deleteConversation() { assert.fail('审批期间不能删除会话'); },
    archiveConversation() { assert.fail('审批期间不能归档会话'); },
  });
  c.claude = provider();
  c.deepseek = provider();
  for (const [id, summaries] of [
    ['desktop123', c.summaries], ['claude:session123', c.claude.summaries], ['dsh:session123', c.deepseek.summaries],
  ]) {
    for (const fields of [
      { runState: 'waiting_approval' }, { runState: 'idle', pendingApprovalCount: 1 },
    ]) {
      const row = { id, ...fields };
      summaries.set(id, row);
      await assert.rejects(c.deleteConversation(id), { status: 409, code: 'CONVERSATION_BUSY' });
      await assert.rejects(c.archiveConversation(id), { status: 409, code: 'CONVERSATION_BUSY' });
      assert.equal(summaries.get(id), row);
    }
  }
  assert.deepEqual(events, []);
});

test('删除后迟到的审批清零不会重建摘要，新出现的审批仍可建立摘要', async t => {
  const { conversations: c, events } = setup(t);
  const id = 'desktop123';
  c.callDesktopRelay = async () => ({ reachable: true, ok: true });
  c.update(id, { runState: 'idle' });
  await c.deleteConversation(id);
  const eventCount = events.length;
  c.setPending(id, 0);
  assert.equal(c.summaries.has(id), false);
  assert.equal(events.length, eventCount);
  c.setPending('desktop456', 1);
  assert.equal(c.summaries.get('desktop456').runState, 'waiting_approval');
});

test('parent manifests hide subagents during scan and after late discovery without deleting logs', t => {
  const { conversations: c, path, events } = setup(t, {}, 'child');
  writeFileSync(path, jsonl({ role: 'user', content: 'child prompt' }));
  c.scanBrain();
  assert.equal(c.list()[0].agySource, 'desktop');
  const dir = join(c.brainDir, 'parent', '.system_generated', 'subagents');
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, 'child.json'), '{}');
  c.scanBrain();
  assert.ok(events.some(e => e.type === 'conversation.deleted' && e.payload.conversationId === 'child'));
  c.update('child', { title: 'late hook' });
  assert.deepEqual(c.list(), []);
  assert.match(readFileSync(path, 'utf8'), /child prompt/);
  const cli = new Conversations({ brainDir: join(c.brainDir, 'absent'), emit: () => {} });
  t.after(() => cli.close());
  cli.cliBrainDir = c.brainDir;
  cli.scanBrain();
  assert.deepEqual(cli.list(), []);
  cli.sessionSource.set('parent', 'cli');
  cli.update('parent', { title: 'hi' });
  assert.equal(cli.list()[0].agySource, 'cli');
});

test('infers projectPath from [工作目录: ...] prefix when desktop has no active workspace', (t) => {
  const { path, conversations: c } = setup(t, { lsAddress: '', csrfToken: '' }, 'workdir-conv-1');
  writeFileSync(
    path,
    jsonl({
      type: 'USER_INPUT',
      content: '[工作目录: /Users/demo/Documents/Gemini/远程控制]\n\nhi',
    })
  );
  c.scan();
  const row = c.list().find((item) => item.id === 'workdir-conv-1');
  assert.equal(row?.projectPath, '/Users/demo/Documents/Gemini/远程控制');
});

test('renameConversation syncs Antigravity desktop title via relay and validates input', async (t) => {
  const { conversations: c, events } = setup(t, { lsAddress: '', csrfToken: '' }, 'rename-conv-1');
  c.sessionSource.set('rename-conv-1', 'desktop');
  c.update('rename-conv-1', { title: '旧标题' });
  let relayPayload = null;
  c.callDesktopRelay = async (route, payload) => {
    relayPayload = { route, payload };
    return { reachable: true, ok: true, data: { ok: true } };
  };
  await assert.rejects(c.renameConversation('rename-conv-1', '   '), { status: 400 });
  const res = await c.renameConversation('rename-conv-1', '  新会话标题  ');
  assert.equal(res.ok, true);
  assert.equal(res.title, '新会话标题');
  assert.equal(res.syncedToDesktop, true);
  assert.deepEqual(relayPayload, {
    route: '/rename-conversation',
    payload: { conversationId: 'rename-conv-1', title: '新会话标题' },
  });
  assert.equal(c.summaries.get('rename-conv-1').title, '新会话标题');
  assert.ok(events.some((e) => e.type === 'conversation.updated' && e.payload.title === '新会话标题'));
});

test('deleteConversation cleans CLI brain dir and tolerates missing CLI db entry', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'agy-cli-delete-'));
  const cliBrainDir = join(root, 'cli-brain');
  const fakeAgy = join(root, 'fake-agy.mjs');
  const modeFile = join(root, 'mode.txt');
  writeFileSync(
    fakeAgy,
    `#!${process.execPath}\n` +
      `import { readFileSync } from 'node:fs';\n` +
      `const mode = readFileSync(${JSON.stringify(modeFile)}, 'utf8').trim();\n` +
      `const id = process.argv[process.argv.length - 1];\n` +
      `if (mode === 'not_found') { console.error('Error: conversation "' + id + '" not found'); process.exit(1); }\n` +
      `if (mode === 'fail') { console.error('Error: database is locked'); process.exit(1); }\n` +
      `process.exit(0);\n`
  );
  chmodSync(fakeAgy, 0o755);

  const seedCliConv = (id) => {
    const logsDir = join(cliBrainDir, id, '.system_generated', 'logs');
    mkdirSync(logsDir, { recursive: true });
    writeFileSync(join(logsDir, 'transcript.jsonl'), jsonl({ role: 'user', content: 'hi' }));
  };

  const idOk = '11111111-1111-1111-1111-111111111111';
  const idMissing = '22222222-2222-2222-2222-222222222222';
  const idFail = '33333333-3333-3333-3333-333333333333';
  seedCliConv(idOk);
  seedCliConv(idMissing);
  seedCliConv(idFail);

  const events = [];
  const c = new Conversations({
    brainDir: join(root, 'desktop-brain'),
    agyBin: fakeAgy,
    emit: (type, payload) => events.push({ type, payload }),
  });
  c.cliBrainDir = cliBrainDir;
  t.after(() => {
    c.close();
    rmSync(root, { recursive: true, force: true });
  });

  c.scanBrain();
  assert.equal(c.list().length, 3);

  writeFileSync(modeFile, 'ok');
  const r1 = await c.deleteConversation(idOk);
  assert.equal(r1.deleted, true);
  assert.equal(existsSync(join(cliBrainDir, idOk)), false);

  writeFileSync(modeFile, 'not_found');
  const r2 = await c.deleteConversation(idMissing);
  assert.equal(r2.deleted, true);
  assert.equal(existsSync(join(cliBrainDir, idMissing)), false);

  writeFileSync(modeFile, 'fail');
  await assert.rejects(c.deleteConversation(idFail), { status: 502, code: 'AGENTAPI_ERROR' });
  assert.equal(existsSync(join(cliBrainDir, idFail)), true);

  c.scanBrain();
  assert.deepEqual(c.list().map((item) => item.id), [idFail]);
  assert.ok(events.some((e) => e.type === 'conversation.deleted' && e.payload.conversationId === idOk));
  assert.ok(events.some((e) => e.type === 'conversation.deleted' && e.payload.conversationId === idMissing));
});
