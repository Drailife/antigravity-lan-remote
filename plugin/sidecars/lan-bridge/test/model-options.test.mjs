import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { modelArgs, modelCatalog, desktopGroup } from '../src/codex.mjs';

test('模型目录仅展示可见组合，桌面不传速度', t => {
  const dir = mkdtempSync(join(tmpdir(), 'models-'));
  t.after(() => rmSync(dir, { recursive: true }));
  assert.deepEqual(modelCatalog(dir), []);
  writeFileSync(join(dir,'models_cache.json'), JSON.stringify({models:[
    {slug:'a', visibility:'list', supported_reasoning_levels:[{effort:'low'},{effort:'max'}], additional_speed_tiers:['fast']},
    {slug:'b', visibility:'hide'}
  ]}));
  assert.equal(modelCatalog(dir).length, 4);
  assert.equal(modelCatalog(dir)[0].label, 'a (Light)');
  assert.deepEqual(modelArgs(dir,'cx:a:max',true), ['-m','a','-c','model_reasoning_effort="max"']);
  assert.equal(modelArgs(dir,'cx:a:max:fast').at(-1),'service_tier="fast"');
  assert.throws(() => modelArgs(dir,'cx:a:max:fast',true));
  assert.throws(() => modelArgs(dir,'cx:a:unknown'));
  assert.deepEqual(modelArgs(dir,'old'), ['-m','old']);
});

test('显式项目优先，目录边界与无项目会话', () => {
  const rows = [{path:'/a',id:'one',name:'A'}, {thread:'t',id:'two',name:'B'}];
  assert.equal(desktopGroup(rows,'t','/a').desktopProjectId,'two');
  assert.equal(desktopGroup(rows,'x','/a/sub').desktopProjectId,'one');
  assert.equal(desktopGroup(rows,'x','/abc/wei').desktopProjectName,'最近');
});
