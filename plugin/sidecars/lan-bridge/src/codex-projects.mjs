import { createHash } from 'node:crypto';
import { basename, normalize } from 'node:path';
import { invalid } from './auth.mjs';

export function projectPathKey(input) {
  const path = input.replace(/^\\\\\?\\/, '');
  if (/^(?:[A-Za-z]:[\\/]|[\\/]{2})/.test(path))
    return path.replaceAll('\\', '/').replace(/\/+$/, '').toLowerCase();
  return path.replace(/\/+$/, '') || '/';
}

function contains(root, path) {
  return root === path || path.startsWith(root === '/' ? root : root + '/');
}

// 一个项目可能有多个根目录，同一个根目录也可能同时属于多个项目。
export function matchingProjects(projects, cwd) {
  const path = projectPathKey(cwd);
  const matches = projects.map(project => {
    const lengths = project.roots.map(projectPathKey).filter(r => contains(r, path)).map(r => r.length);
    return { project, length: Math.max(0, ...lengths) };
  });
  const best = Math.max(0, ...matches.map(m => m.length));
  return best ? matches.filter(m => m.length === best).map(m => m.project) : [];
}

function describe(p) {
  if (!p?.id || !Array.isArray(p.roots)) throw invalid('桌面项目数据无效');
  return { id: p.id, name: p.name || p.id, roots: p.roots.map(r => r.path).filter(Boolean) };
}

export function* listProjects() {
  const projects = [];
  const seen = new Set();
  let cursor;
  do {
    const page = yield { method: 'project/list', params: { limit: 100, cursor } };
    projects.push(...page.data.map(describe));
    cursor = page.nextCursor;
    if (cursor && seen.has(cursor)) throw invalid('桌面项目分页异常');
    seen.add(cursor);
  } while (cursor);
  return projects.filter(p => p.roots.length);
}

export function* startInProject({ cwd, choice, prompt, model, effort }) {
  let project;
  if (choice !== 'folder') {
    const projects = yield* listProjects();
    const matches = matchingProjects(projects, cwd);
    if (choice.startsWith('id:')) {
      project = projects.find(p => p.id === choice.slice(3));
      if (!project?.roots.some(r => contains(projectPathKey(r), projectPathKey(cwd))))
        throw invalid('桌面项目或目录已变化，请重新选择');
    } else if (choice === 'create') {
      const name = basename(cwd);
      if (!name) throw invalid('请选择具体文件夹');
      if (matches.length) throw invalid('已有匹配的桌面项目，请刷新后选择');
      const idempotencyKey = createHash('sha256').update('lan-remote:' + projectPathKey(cwd)).digest('hex');
      const created = yield { method: 'project/create', params: { idempotencyKey, name, roots: [{ path: cwd }] } };
      project = describe(created.project);
      if (!project.roots.some(r => projectPathKey(r) === projectPathKey(cwd)))
        throw invalid('新项目目录不匹配，请刷新项目列表');
    } else if (choice === 'auto') {
      if (matches.length > 1) throw invalid('多个桌面项目共用此目录，请选择具体项目');
      project = matches[0];
    } else throw invalid('无效的项目选项');
  }
  const { thread } = yield { method: 'thread/start', params: { cwd, projectId: project?.id, model } };
  if (!/^[a-zA-Z0-9_][a-zA-Z0-9_-]{7,79}$/.test(thread?.id ?? '') ||
      (thread.projectId ?? null) !== (project?.id ?? null) ||
      !thread.cwd || projectPathKey(normalize(thread.cwd)) !== projectPathKey(normalize(cwd)))
    throw invalid('桌面未确认项目或工作目录，消息未发送');
  const { turn } = yield { method: 'turn/start', params: {
    threadId: thread.id, model, effort, input: [{type: 'text', text: prompt, text_elements: []}],
  } };
  if (!turn?.id || turn.status === 'failed') throw invalid('桌面未确认首条消息，请刷新列表');
  return { thread, project, turn };
}
