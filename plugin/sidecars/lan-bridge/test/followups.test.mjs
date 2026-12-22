import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setImmediate as settle } from 'node:timers/promises';
import { Peer, upgrade } from '../src/ws-server.mjs';
import { Conversations } from '../src/conversations.mjs';
import { steer } from '../src/steer.mjs';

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

test('队列按会话串行投递，不重复发送，失败不自动重试', async t => {
  const c = new Conversations({brainDir:'',agyBin:false});
  t.after(()=>c.close());
  c.update('a',{runState:'running'});
  const sent=[];
  for(const msg of ['一','二']) await c.sendMessage('a',msg,{delivery:'queue'});
  const send = c.sendMessage.bind(c);
  c.sendMessage = async (id,msg) => {
    sent.push(msg);
    if(msg==='二') throw new Error('offline');
    c.update(id,{runState:'running'});
  };
  c.followups.tick();
  assert.equal(sent.length,0);
  c.update('a',{runState:'idle'});
  c.followups.tick(); c.followups.tick(); await settle();
  assert.deepEqual(sent,['一']);
  assert.equal(c.summaries.get('a').queuedCount,1);
  c.update('a',{runState:'idle'});
  c.followups.tick(); await settle(); c.followups.tick();
  assert.deepEqual(sent,['一','二']);
  assert.equal(c.summaries.get('a').queueFailed,true);
  await send('a','',{delivery:'clear'});
  assert.equal(c.summaries.get('a').queuedCount,0);
});

test('桌面追加只走中继，独立任务先退出再继续', async t => {
  const c = new Conversations({brainDir:'',agyBin:false});
  t.after(()=>c.close());
  c.update('a',{runState:'running'});
  c.callDesktopRelay = async (route,payload) => {
    assert.equal(route,'/send-message');
    assert.equal(payload.message,'调整');
    return {ok:true};
  };
  assert.ok((await c.sendMessage('a','调整',{delivery:'steer'})).forwarded);
  await assert.rejects(c.sendMessage('a','调整',{delivery:'restart'}));
  let killed=false;
  c.agyRuns.set('a',{child:{exitCode:null,signalCode:null,kill(){killed=true;return true;}}});
  await c.sendMessage('a','调整',{delivery:'restart'});
  assert.ok(killed);
  let calls=0;
  c.sendMessage=async()=>{calls++};
  c.followups.tick();
  assert.equal(calls,0);
  c.agyRuns.delete('a');
  c.update('a',{runState:'idle'});
  c.followups.tick(); await settle();
  assert.equal(calls,1);
});
