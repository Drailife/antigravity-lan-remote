import test from 'node:test';
import assert from 'node:assert/strict';
import { desktopGroup, readProjectRows, windowsCodexBins } from '../src/codex.mjs';
import { Conversations } from '../src/conversations.mjs';

test('Windows 原生 Codex 路径覆盖 npm 内嵌包且不启动批处理', () => {
  const files = windowsCodexBins('npm', 'x64').map(p => p.replaceAll('\\', '/'));
  assert.ok(files.every(p => p.endsWith('/codex.exe')));
  assert.ok(files.includes('npm/node_modules/@openai/codex/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/bin/codex.exe'));
});

test('Windows 盘符、扩展路径、大小写、分隔符、根目录边界和明确项目归属', () => {
  const rows = [{path:'C:/Work/测试/',id:'a'}, {thread:'x',id:'b'}];
  const cwd = String.raw`\\?\c:\WORK\测试\demo`;
  assert.equal(desktopGroup(rows,'x',cwd).desktopProjectId, 'b');
  assert.equal(desktopGroup(rows,'y',cwd).desktopProjectId, 'a');
  assert.equal(desktopGroup(rows,'y','C:/Work/测试2').desktopProjectId, '');
  assert.equal(desktopGroup([{path:'/Work',id:'a'}],'y','/work').desktopProjectId, '');
});

test('SQLite 查询支持中文与空格', async () => {
  assert.deepEqual(JSON.parse(await readProjectRows(':memory:',"SELECT '甲 乙' AS name",true)), [{name:'甲 乙'}]);
});

test('缺少 agy 时保留 Codex 数据和独立错误', async t => {
  const c = new Conversations({brainDir:'',agyBin:false});
  const usage = await c.fetchUsage();
  assert.match(usage.error,/agy CLI/);
  c.codex = { getQuotaGroups:()=>[{name:'Codex'}], close(){} };
  t.after(()=>c.close());
  const mixed = await c.fetchUsage();
  assert.equal(mixed.available,true);
  assert.equal(mixed.error,undefined);
  assert.equal(mixed.agyError,usage.error);
});

import { createServer } from 'node:http';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';

test('中继鉴权后从桌面服务读取项目与运行状态，分页时不隐藏未返回会话', {timeout: 10000}, async t => {
  const home = mkdtempSync(join(tmpdir(),'relay-test-'));
  const service = createServer((req,res) => {
    assert.equal(req.url,'/product.v1.ConversationService/ListConversations');
    assert.equal(req.headers['x-antigravity-csrf-token'],'test');
    res.end(JSON.stringify({nextPageToken:'next',conversations:[
      {id:'sample01',metadata:{projectId:'p'},annotations:{title:'测试'},state:{runState:'RUN_STATE_IDLE'}}
    ]}));
  });
  const reserve = createServer();
  for (const s of [service,reserve]) {
    s.listen(0,'127.0.0.1');
    await once(s,'listening');
  }
  const port = reserve.address().port;
  await new Promise(resolve=>reserve.close(resolve));
  const relay = fileURLToPath(new URL('../../lan-bridge-agent/relay.mjs',import.meta.url));
  const child = spawn(process.execPath,[relay],{env:{
    ...process.env,HOME:home,USERPROFILE:home,LAN_RELAY_PORT:String(port),
    AGENTAPI_BIN:join(home,'absent.exe'),ANTIGRAVITY_CSRF_TOKEN:'test',
    ANTIGRAVITY_LS_ADDRESS:'127.0.0.1:'+service.address().port
  }});
  t.after(async ()=>{
    service.close();
    if (child.exitCode === null && child.signalCode === null) {
      const exit = once(child,'exit');
      child.kill();
      await exit;
    }
    rmSync(home,{recursive:true,force:true});
  });
  await once(child.stdout,'data');
  const url = 'http://127.0.0.1:'+port+'/list-conversations';
  assert.equal((await fetch(url)).status,401);
  const token = readFileSync(join(home,'.gemini/antigravity/sidecar_data/lan-bridge-agent/relay-token'),'utf8').trim();
  const body = await (await fetch(url,{headers:{'x-relay-token':token}})).json();
  assert.equal(body.complete,false);
  assert.equal(body.conversations[0].projectId,'p');
  assert.equal(body.conversations[0].runState,'RUN_STATE_IDLE');
});
