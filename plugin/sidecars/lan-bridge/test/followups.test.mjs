import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once, EventEmitter } from 'node:events';
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setImmediate as settle } from 'node:timers/promises';
import { Peer, upgrade } from '../src/ws-server.mjs';
import { Conversations } from '../src/conversations.mjs';
import { openDesktopThread, steer } from '../src/steer.mjs';

test('本地 Codex 引导必须匹配当前轮次，支持较长中文消息', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'steer-'));
  const path = join(dir, 'test.sock');
  const server = createServer();
  t.after(() => { server.close(); rmSync(dir,{recursive:true,force:true}); });
  const text = '只调整布局'.repeat(50);
  server.on('upgrade', (req, socket) => {
    upgrade(req,socket);
    const peer = new Peer(socket, line => {
      const msg = JSON.parse(line);
      if (msg.method === 'initialized') return;
      if (msg.method === 'turn/steer') {
        assert.equal(msg.params.threadId,'demo');
        assert.equal(msg.params.input[0].text,text);
        assert.ok(['current','old'].includes(msg.params.expectedTurnId));
      } else assert.equal(msg.method,'initialize');
      peer.send(JSON.stringify({id:msg.id,result:{turnId:'current'}}));
    },()=>{});
  });
  server.listen(path);
  await once(server,'listening');
  assert.equal((await steer(path,'demo','current',text)).steered,true);
  await assert.rejects(steer(path,'demo','old',text),{code:'STEER_FAILED'});
});

test('Codex steer 在连接桌面之前拒绝过期或类型不匹配的轮次', async t => {
  const c = new Conversations({ brainDir: '', agyBin: false });
  t.after(() => c.close());
  const id = 'codex:desktop';
  const row = { runState: 'running', codexDesktop: true, codexTurnId: 'current' };
  c.codex = {
    summaries: new Map([[id, row]]), tails: new Map([['rollout', { id, turnId: 'current' }]]), close() {},
  };
  for (const rollOutOnly of [false, true]) {
    if (rollOutOnly) delete row.codexTurnId;
    for (const expectedTurnId of ['old', ['current']]) {
      await assert.rejects(c.sendMessage(id, '调整', { delivery: 'steer', expectedTurnId }), {
        status: 409, code: 'CONVERSATION_BUSY', message: /轮次已变更/,
      });
    }
  }
});

test('Codex steer 将已核实的轮次发给桌面，兼容未传轮次的客户端', { skip: process.platform === 'win32' }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'steer-'));
  mkdirSync(join(dir, 'app-server-control'));
  const path = join(dir, 'app-server-control', 'app-server-control.sock');
  const server = createServer();
  const c = new Conversations({ brainDir: '', agyBin: false });
  t.after(() => { c.close(); server.close(); rmSync(dir, { recursive: true, force: true }); });
  const id = 'codex:desktop';
  const row = { runState: 'running', codexDesktop: true, codexTurnId: 'current' };
  c.codex = { dir, summaries: new Map([[id, row]]), tails: new Map(), close() {} };
  const sent = [];
  server.on('upgrade', (req, socket) => {
    upgrade(req, socket);
    const peer = new Peer(socket, line => {
      const msg = JSON.parse(line);
      if (msg.method === 'initialized') return;
      if (msg.method === 'turn/steer') sent.push(msg.params.expectedTurnId);
      peer.send(JSON.stringify({ id: msg.id, result: { turnId: 'current' } }));
    }, () => {});
  });
  server.listen(path);
  await once(server, 'listening');

  const steerTurn = expectedTurnId => c.sendMessage(id, '调整', { delivery: 'steer', expectedTurnId });
  for (const expected of ['current', undefined, '']) assert.equal((await steerTurn(expected)).steered, true);

  delete row.codexTurnId;
  c.codex.tails.set('rollout', { id, turnId: 'current' });
  assert.equal((await steerTurn('current')).steered, true);
  assert.deepEqual(sent, ['current', 'current', 'current', 'current']);
});

test('拒绝旧版队列指令，并支持运行中的 Antigravity 桌面会话 append 追加', async t => {
  const c = new Conversations({brainDir:'', agyBin:false});
  t.after(() => c.close());
  c.update('desktop1', {runState:'running'});
  const forwarded = [];
  c.callDesktopRelay = async (path, payload) => {
    forwarded.push({ path, payload });
    return { ok: true, reachable: true };
  };
  for (const delivery of ['queue', 'clear', 'steer', 'restart', undefined]) {
    await assert.rejects(c.sendMessage('desktop1','调整',{delivery}));
  }
  assert.equal(forwarded.length, 0);
  const appended = await c.sendMessage('desktop1', '补充需求', { delivery: 'append' });
  assert.equal(appended.ok, true);
  assert.equal(appended.appended, true);
  assert.equal(forwarded.length, 1);
  assert.equal(forwarded[0].path, '/send-message');
  assert.equal(forwarded[0].payload.conversationId, 'desktop1');
  assert.equal(forwarded[0].payload.message, '补充需求');
  assert.equal(forwarded[0].payload.asUser, true);
  c.sessionSource.set('cli12345', 'cli');
  c.update('cli12345', { runState: 'running' });
  await assert.rejects(c.sendMessage('cli12345', '补充', { delivery: 'append' }), { code: 'CONVERSATION_BUSY' });
  c.update('desktop1',{runState:'idle'});
  await assert.rejects(c.sendMessage('desktop1','调整',{delivery:'queue'}));
});

test('停止后继续仅在进程退出时直发一次，停止失败不会延迟发送', async t => {
  const c = new Conversations({brainDir:'', agyBin:false});
  t.after(() => c.close());
  const send = c.sendMessage.bind(c);
  const sent = [];
  c.sendMessage = async (id, text) => sent.push(text);
  for (const ok of [false, true]) {
    c.update('a',{runState:'running'});
    const child = Object.assign(new EventEmitter(), {exitCode:null,signalCode:null,kill:()=>ok});
    c.agyRuns.set('a',{child});
    const result = send('a','调整',{delivery:'restart'});
    if (!ok) await assert.rejects(result);
    await settle();
    assert.deepEqual(sent,[]);
    c.agyRuns.delete('a');
    c.update('a',{runState:'idle'});
    child.emit('close');
    if (ok) await result;
  }
  assert.deepEqual(sent,['调整']);
});

test('桌面状态尚未同步时拒绝忙碌会话，确认空闲后允许手动发送', async t => {
  const c = new Conversations({brainDir:'', agyBin:false});
  t.after(() => c.close());
  const id = 'desktop1';
  c.sessionSource.set(id,'desktop');
  c.update(id,{runState:'idle'});
  let sent = 0;
  c.callDesktopRelay = async () => { sent++; return {ok:true,reachable:true}; };
  let runState = 'RUN_STATE_RUNNING';
  c.callDesktopRelayGet = async () => ({ok:true,data:{conversations:[{id,runState}]}});
  await assert.rejects(c.sendMessage(id,'调整'),{code:'CONVERSATION_BUSY'});
  assert.equal(sent,0);
  runState = 'RUN_STATE_IDLE';
  await c.sendMessage(id,'调整');
  assert.equal(sent,1);
});

test('官方代理传输握手和引导，进程启动失败时拒绝发送', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'proxy-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const path = join(dir, 'test.sock');
  await assert.rejects(steer(path, 'test', 'turn', 'hello', join(dir, 'missing')), {code:'STEER_FAILED'});
  if (process.platform === 'win32') return;
  const bin = join(dir, 'codex');
  const { writeFileSync } = await import('node:fs');
  writeFileSync(bin, `#!/usr/bin/env node
    if (process.argv.slice(2,5).join(' ') !== 'app-server proxy --sock') process.exit(1);
    const socket = require('node:net').connect(process.argv[5]);
    process.stdin.pipe(socket).pipe(process.stdout);
  `, {mode:0o700});
  const server = createServer();
  t.after(() => server.close());
  server.on('upgrade', (req, socket) => {
    upgrade(req, socket);
    const peer = new Peer(socket, line => {
      const msg = JSON.parse(line);
      if (msg.method === 'thread/fork' || msg.method === 'thread/resume') {
        const id = msg.method === 'thread/fork' ? 'thread_branch' : msg.params.threadId;
        return peer.send(JSON.stringify({id:msg.id, result:{thread:{id}}}));
      }
      if (msg.id) peer.send(JSON.stringify({id:msg.id, result:{turnId:msg.params.expectedTurnId}}));
    }, () => {});
  });
  server.listen(path);
  await once(server, 'listening');
  const timer = t.mock.method(globalThis, 'setTimeout');
  assert.equal((await steer(path, 'test', 'turn', 'hello', bin)).steered, true);
  assert.equal(timer.mock.calls[0].arguments[1], 10000);
  for (const fork of [true, false]) {
    timer.mock.resetCalls();
    const id = await openDesktopThread(path, 'thread_original', fork, bin);
    assert.equal(id, fork ? 'thread_branch' : 'thread_original');
    assert.equal(timer.mock.calls[0].arguments[1], 30000);
  }
});

test('桌面接管校验轮次、等待中断完成、拒绝重复请求和并发换轮', async t => {
  const { followup } = await import('../src/followups.mjs');
  const dir = mkdtempSync(join(tmpdir(), 'take-'));
  const { mkdirSync } = await import('node:fs');
  mkdirSync(join(dir, 'app-server-control'));
  const path = join(dir, 'app-server-control', 'app-server-control.sock');
  const server = createServer();
  t.after(() => { server.close(); rmSync(dir,{recursive:true,force:true}); });
  const id = 'codex:desktop';
  let turn = 'current', status = 'interrupted', interrupts = 0, sends = 0;
  server.on('upgrade', (req, socket) => {
    upgrade(req,socket);
    let polls = 0;
    const peer = new Peer(socket, line => {
      const msg = JSON.parse(line);
      if (msg.method === 'initialized') return;
      let result = {};
      if (msg.method === 'thread/turns/list') {
        assert.equal(msg.params.itemsView, 'notLoaded');
        result = {data:[{id:turn,status:++polls < 3 ? 'inProgress' : status}]};
      } else if (msg.method === 'turn/interrupt') {
        assert.deepEqual(msg.params,{threadId:'desktop',turnId:'current'});
        interrupts++;
      } else assert.equal(msg.method,'initialize');
      peer.send(JSON.stringify({id:msg.id,result}));
    },()=>{});
  });
  server.listen(path);
  await once(server,'listening');
  const row = {codexDesktop:true,runState:'running',codexTurnId:'current'};
  const codex = {
    dir, bin:'codex', summaries:new Map([[id,row]]), activeRuns:new Map(), desktopIds:new Set([id]),
    scan(){ this.summaries.set(id,{codexDesktop:true,runState:'idle'}); },
    sendMessage(key,text){ assert.equal(key,id); assert.equal(text,'next'); sends++; return {ok:true}; },
  };
  const take = expected => followup({codex},id,'next',undefined,'takeover',expected);
  await assert.rejects(take(undefined),{code:'CONVERSATION_BUSY'});
  turn = 'different';
  await assert.rejects(take('current'),{code:'INTERRUPT_FAILED'});
  assert.equal(interrupts,0);
  turn = 'current';
  status = 'completed';
  await assert.rejects(take('current'),{code:'INTERRUPT_FAILED'});
  assert.equal(sends,0);
  status = 'interrupted';
  const first = take('current');
  await assert.rejects(take('current'),{code:'CONVERSATION_BUSY'});
  assert.deepEqual(await first,{ok:true});
  assert.equal(interrupts,2);
  assert.equal(sends,1);
});

test('连接原线程遇到独占不自动分支，显式 fork 必须返回不同 ID', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'fork-'));
  const path = join(dir, 'test.sock');
  const server = createServer();
  t.after(() => { server.close(); rmSync(dir,{recursive:true,force:true}); });
  let forks = 0;
  server.on('upgrade', (req,socket) => {
    upgrade(req,socket);
    const peer = new Peer(socket, line => {
      const {method,params,id} = JSON.parse(line);
      if (method === 'initialized') return;
      if (method === 'initialize') return peer.send(JSON.stringify({id,result:{}}));
      assert.deepEqual(params,{threadId:'thread_123',excludeTurns:true});
      if (method === 'thread/resume')
        return peer.send(JSON.stringify({id,error:{message:'thread already has an active writer'}}));
      assert.equal(method,'thread/fork');
      const target = ++forks === 1 ? 'thread_123' : 'thread_456';
      peer.send(JSON.stringify({id,result:{thread:{id:target}}}));
    },()=>{});
  });
  server.listen(path);
  await once(server,'listening');
  await assert.rejects(openDesktopThread(path,'thread_123',false),{code:'CODEX_WRITER_BUSY'});
  assert.equal(forks,0);
  await assert.rejects(openDesktopThread(path,'thread_123',true),{code:'THREAD_OPEN_FAILED'});
  assert.equal(await openDesktopThread(path,'thread_123',true),'thread_456');
});
