import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Conversations } from '../src/conversations.mjs';

test('按引擎发现技能，同名技能互不覆盖，刷新时隔离缓存', t => {
  const home = mkdtempSync(join(tmpdir(), 'skills-'));
  const c = new Conversations({ brainDir: home, skillsHome: home });
  t.after(() => { c.close(); rmSync(home, { recursive: true, force: true }); });
  const add = (root, name, description = root) => {
    const dir = join(home, root, 'skills', name);
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, 'SKILL.md'), `---\nname: ${name}\ndescription: ${description}\n---\n`);
  };
  add('.gemini/config/plugins/collab', 'codex-swarm', '>-\n  多个智能体\n  并行执行');
  add('.gemini/config/plugins/off', 'disabled');
  writeFileSync(join(home, '.gemini/config/config.json'), '{"plugins":{"off":{"enabled":false}}}');
  add('.gemini/config', 'common');
  add('.codex', 'common');
  add('.agents', 'common');
  add('.agents', 'codex-only');
  const skills = provider => c.listSkills(false, provider).skills;
  assert.deepEqual(skills('deepseek'), []);
  assert.deepEqual(skills('antigravity').map(s => s.name), ['codex-swarm', 'common']);
  assert.equal(skills('antigravity')[0].description, '多个智能体 并行执行');
  assert.equal(skills('antigravity')[1].description, '.gemini/config');
  assert.equal(skills('codex').find(s => s.name === 'common').description, '.codex');
  assert.ok(skills('codex').every(s => s.provider === 'codex'));
  assert.deepEqual(skills('codex').map(s => s.name), ['codex-only', 'common']);
  assert.throws(() => skills('unrelated'));
  add('.dsh', 'remote-devbox');
  assert.deepEqual(skills('deepseek'), []);
  assert.deepEqual(c.listSkills(true,'deepseek').skills.map(s => s.name), ['remote-devbox']);
  assert.equal(c.listSkills().skills.filter(s => s.name === 'common').length, 1);
});
