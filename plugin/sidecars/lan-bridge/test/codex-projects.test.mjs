import assert from 'node:assert/strict';
import test from 'node:test';
import { matchingProjects, startInProject } from '../src/codex-projects.mjs';

const project = (id, ...paths) => ({ id, name: id, roots: paths.map(path => ({ path })) });
const page = {data:[project('a','/work'),project('b','/work','/other'),project('nested','/work/sub')]};
const start = (choice, cwd='/work') => startInProject({cwd, choice, prompt:'hello', model:'m', effort:'high'});

test('目录按最长根匹配，兼容 Windows 与同名多根', () => {
  const roots = [{id:'one',roots:['C:/Work','C:/Work/Sub']},{id:'two',roots:['C:/Work/Sub']}];
  assert.equal(matchingProjects(roots,'C:/Workspace').length,0);
  assert.deepEqual(matchingProjects(roots,'c:\\WORK\\sub\\A'), roots);
  assert.equal(matchingProjects(roots,'C:/Work').length,1);
  const steps=start('auto','/work/sub/test');
  assert.equal(steps.next().value.method,'project/list');
  assert.equal(steps.next(page).value.params.projectId,'nested');
});

test('项目跨页，显式选择保留子目录与模型强度，首条消息只发一次', () => {
  const steps=start('id:b','/work/sub');
  steps.next();
  assert.equal(steps.next({data:[],nextCursor:'next'}).value.params.cursor,'next');
  assert.deepEqual(steps.next(page).value,{method:'thread/start',params:{cwd:'/work/sub',projectId:'b',model:'m'}});
  const thread={id:'thread_01',cwd:'/work/sub',projectId:'b'};
  const first=steps.next({thread}).value;
  assert.equal(first.method,'turn/start');
  assert.equal(first.params.effort,'high');
  assert.equal(first.params.input[0].text,'hello');
  const done=steps.next({turn:{id:'turn_01',status:'inProgress'}});
  assert.ok(done.done);
  assert.equal(done.value.project.name,'b');
});

test('项目失效、共用目录和桌面错误确认都不能投递', () => {
  for (const choice of ['auto','id:missing','id:nested','create']) {
    const steps=start(choice);
    steps.next();
    assert.throws(()=>steps.next(page));
  }
  for (const patch of [{projectId:'b'},{cwd:'/elsewhere'},{id:''}]) {
    const steps=start('id:a');
    steps.next();
    steps.next(page);
    assert.throws(()=>steps.next({thread:{id:'thread_01',cwd:'/work',projectId:'a',...patch}}));
  }
});

test('仅使用文件夹不创建项目，新建项目先核对返回的根目录', () => {
  const folder=start('folder').next().value;
  assert.equal(folder.method,'thread/start');
  assert.equal(folder.params.projectId,undefined);
  const steps=start('create','/other-folder');
  steps.next();
  const create=steps.next(page).value;
  assert.equal(create.method,'project/create');
  assert.equal(create.params.name,'other-folder');
  assert.equal(steps.next({project:project('new','/other-folder')}).value.params.projectId,'new');
  const stale=start('create','/other-folder');
  stale.next();
  assert.equal(stale.next(page).value.params.idempotencyKey,create.params.idempotencyKey);
  assert.throws(()=>stale.next({project:project('new','/wrong')}));
});
