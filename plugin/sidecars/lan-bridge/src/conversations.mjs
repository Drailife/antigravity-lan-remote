import { accessSync, closeSync, constants, fstatSync, openSync, readFileSync, readSync, readdirSync, realpathSync, rmSync, statSync, watch } from 'node:fs';
import { basename, delimiter, join, sep } from 'node:path';
import { homedir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { execFile, execFileSync, spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { promisify } from 'node:util';
import { BridgeError, invalid, readJson, saveJson } from './auth.mjs';
import { redact } from './approvals.mjs';
import { Codex, modelCatalog, unavailable, validateOptions } from './codex.mjs';
import { followup, stopDesktop } from './followups.mjs';
import { DeepSeekHarness } from './deepseek.mjs';
import { ClaudeCode, unavailable as claudeUnavailable } from './claude.mjs';

const agentExec = promisify(execFile);
const preconnectErrors = new Set(['ECONNREFUSED', 'ENOTFOUND', 'EAI_AGAIN', 'UND_ERR_CONNECT_TIMEOUT']);

function desktopCreationUnknown() {
  return new BridgeError(502, 'AGENTAPI_ERROR', '桌面会话创建结果未知，请刷新桌面会话列表核实后再重试。');
}

function createdConversationId(output, responseId) {
  if (typeof responseId === 'string' && responseId.trim()) return responseId.trim();
  try {
    const result = JSON.parse(output);
    const id = result?.conversationId ?? result?.conversation_id ?? result?.id;
    if (typeof id === 'string' && id.trim()) return id.trim();
  } catch { /* agentapi may print plain text. */ }
  return output.match(/\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b/i)?.[0];
}

function requireNoPendingApproval(row, action) {
  if (row?.runState === 'waiting_approval' || (row?.pendingApprovalCount ?? 0) > 0) {
    throw new BridgeError(409, 'CONVERSATION_BUSY', `请先处理待审批请求再${action}`);
  }
}

// launchd does not export the macOS proxy settings to CLI subprocesses.
let proxySnapshot;
function systemProxy() {
  if (!proxySnapshot || Date.now() >= proxySnapshot.until) {
    let text = '';
    try {
      text = execFileSync('/usr/sbin/scutil', ['--proxy'], { encoding: 'utf8', timeout: 800 });
    } catch { /* Keep the original environment when System Configuration is unavailable. */ }
    proxySnapshot = { text, until: Date.now() + 15_000 };
  }
  return proxySnapshot.text;
}

export function agyEnvironment(env = process.env, platform = process.platform, readProxy = systemProxy) {
  if (platform !== 'darwin' || env.HTTPS_PROXY || env.https_proxy || env.ALL_PROXY || env.all_proxy) return env;
  const settings = Object.fromEntries([...readProxy().matchAll(/^\s*(HTTPS\w+)\s*:\s*(\S+)\s*$/gm)]
    .map(([, key, value]) => [key, value]));
  const port = Number(settings.HTTPSPort);
  if (settings.HTTPSEnable !== '1' || !['localhost', '127.0.0.1', '::1'].includes(settings.HTTPSProxy)
      || !Number.isInteger(port) || port < 1 || port > 65535) return env;
  const host = settings.HTTPSProxy === '::1' ? '[::1]' : settings.HTTPSProxy;
  const bypass = [env.NO_PROXY, env.no_proxy, 'localhost', '127.0.0.1', '::1'].filter(Boolean).join(',');
  return { ...env, HTTPS_PROXY: `http://${host}:${port}`, NO_PROXY: bypass, no_proxy: bypass };
}

const roles = ['user', 'assistant', 'tool', 'system'];
const kinds = ['text', 'tool_call', 'tool_result', 'error', 'status'];
const states = ['idle', 'running', 'cancelling', 'waiting_approval'];
const requestBlock = /<USER_REQUEST\b[^>]*>([\s\S]*?)<\/USER_REQUEST\s*>/i;
const requestTags = /<\/?USER_REQUEST\b[^>]*>/gi;
const userMetadata = /<(ADDITIONAL_METADATA|USER_SETTINGS_CHANGE|SYSTEM_MESSAGE)\b[^>]*>[\s\S]*?<\/\1\s*>/gi;
const fileActivities = new Map([
  ['read_file', '已分析'],
  ['view_file', '已分析'],
  ['fast_read_slices', '已分析'],
  ['fast_quick_outline', '已分析'],
  ['edit_file', '已修改'],
  ['fast_apply_edits', '已修改'],
  ['write_file', '已写入'],
]);
const fileArgs = /^(?:absolutePath|path|paths|file|filePath|filePaths|files|targetFile|targetPath)$/i;
const containerFileArgs = /^(?:slices|edits)$/i;
const commandTools = ['run_command', 'fast_run_checks', 'mcp_agy-fast_fast_run_checks'];
const searchTools = ['search_web', 'grep_search', 'find_by_name', 'fast_batch_search', 'mcp_agy-fast_fast_batch_search'];
const housekeepingTools = ['update_focus', 'update_steps'];

function contentText(value) {
  if (typeof value === 'string') return value;
  if (Array.isArray(value)) return value.map(contentText).filter(Boolean).join('\n');
  return typeof value?.text === 'string' ? value.text : '';
}
function cleanUserText(text) {
  if (typeof text !== 'string') return '';
  return (text.match(requestBlock)?.[1] ?? text.replace(userMetadata, ''))
    .replace(requestTags, '')
    .trim();
}
function unwrapArg(value) {
  if (typeof value === 'string' && /^["\[{]/.test(value.trimStart())) {
    try {
      return JSON.parse(value);
    } catch {
      // Legacy records can already contain plain strings.
    }
  }
  return value;
}
function fileNames(value, allowString = false) {
  const decoded = unwrapArg(value);
  if (typeof decoded === 'string') {
    if (!allowString) return [];
    const trimmed = decoded.trim();
    if (!trimmed || /[\r\n]/.test(trimmed) || /^[\[{]/.test(trimmed)) return [];
    return [basename(redact(trimmed))].filter(Boolean);
  }
  if (Array.isArray(decoded)) return decoded.flatMap((entry) => fileNames(entry, allowString));
  return Object.entries(decoded ?? {}).flatMap(([key, arg]) => {
    if (fileArgs.test(key)) return fileNames(arg, true);
    if (containerFileArgs.test(key)) return fileNames(arg, false);
    return [];
  });
}
function singleLine(value) {
  if (typeof value !== 'string') return '';
  return value.replace(requestTags, '').trim().split(/[\r\n\u2028\u2029]/, 1)[0].trimEnd();
}
function activityPrefix(name) {
  if (fileActivities.has(name)) return fileActivities.get(name);
  for (const [key, label] of fileActivities) {
    if (name.endsWith('_' + key)) return label;
  }
  return undefined;
}
function toolDetail({ name, args, toolSummary, tool_summary }) {
  const prefix = activityPrefix(name);
  if (prefix) {
    const files = new Set(fileNames(args, false));
    return files.size ? `${prefix} ${[...files].join(', ')}` : '';
  }

  const namedArgs = Object.fromEntries(
    Object.entries(unwrapArg(args) ?? {}).map(([key, value]) => [key.toLowerCase(), value])
  );
  const summary = singleLine(unwrapArg(toolSummary ?? tool_summary ?? namedArgs.toolsummary));
  if (commandTools.includes(name)) {
    const command = singleLine(unwrapArg(namedArgs.commandline ?? namedArgs.command));
    const detail = summary || redact(command).slice(0, 60);
    return detail ? `执行命令: ${detail}` : '';
  }
  if (searchTools.includes(name)) {
    const detail = summary || singleLine(unwrapArg(namedArgs.query ?? namedArgs.pattern));
    return detail ? `已搜索: ${detail}` : '';
  }
  if (name === 'call_mcp_tool') {
    const toolName = singleLine(unwrapArg(namedArgs.toolname));
    return toolName ? `调用工具: ${toolName}` : '';
  }
  return '';
}
function toolActivity(tool) {
  return redact(singleLine(toolDetail(tool) || `执行操作: ${tool.name || 'tool'}`)).slice(0, 140);
}
function hasToolPayload(value) {
  const decoded = unwrapArg(value);
  if (!decoded || typeof decoded !== 'object') return false;
  return Object.entries(decoded).some(
    ([key, arg]) => /^(?:content|target|replacement|diff)$/i.test(key) || hasToolPayload(arg)
  );
}
const isLocalAbsPath = (p) =>
  typeof p === 'string' &&
  ((p.startsWith('/') && !p.startsWith('//')) || /^[A-Za-z]:[\\/]/.test(p));
const imageExtRe = /\.(png|jpe?g|webp|gif|heic)$/i;
function mimeForImagePath(p) {
  const lower = p.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.heic')) return 'image/heic';
  return 'image/jpeg';
}
function extractImages(raw, text) {
  const seen = new Set();
  const images = [];
  const add = (uri, mimeType) => {
    if (typeof uri !== 'string') return;
    let p = uri.trim();
    if (p.startsWith('<') && p.endsWith('>')) p = p.slice(1, -1).trim();
    if (p.startsWith('file://')) {
      try { p = decodeURIComponent(new URL(p).pathname); } catch { return; }
    }
    if (!isLocalAbsPath(p) || !imageExtRe.test(p) || seen.has(p)) return;
    seen.add(p);
    images.push({ path: p, mimeType: mimeType || mimeForImagePath(p) });
  };
  if (Array.isArray(raw?.media)) {
    for (const m of raw.media) {
      if (m && typeof m.uri === 'string' && (!m.mime_type || String(m.mime_type).startsWith('image/'))) {
        add(m.uri, m.mime_type);
      }
    }
  }
  if (typeof text === 'string' && text.includes('](')) {
    const mdImgRe = /!?\[[^\]]*\]\(([^)\r\n]+)\)/g;
    for (const m of text.matchAll(mdImgRe)) add(m[1]);
  }
  return images;
}
function itemsFrom(line, conversationId, offset, mtime) {
  let raw;
  try {
    raw = JSON.parse(line);
  } catch {
    return [];
  }
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return [];
  const eventId = 'evt_' + offset;
  const ts = new Date(raw.created_at ?? raw.timestamp ?? raw.createdAt ?? mtime);
  const base = {
    id: eventId,
    conversationId,
    toolName: null,
    toolStatus: null,
    timestamp: Number.isFinite(ts.getTime()) ? ts.toISOString() : new Date(mtime).toISOString(),
  };
  if (raw.type === 'ERROR_MESSAGE') {
    const errText = redact(contentText(raw.content ?? raw.error ?? raw.message).replace(requestTags, '').trim());
    return errText ? [{ ...base, role: 'system', kind: 'error', text: errText }] : [];
  }
  if (raw.source === 'SYSTEM' || raw.type === 'SYSTEM_MESSAGE' || raw.type === 'GENERIC') return [];
  if (raw.type === 'USER_INPUT' || raw.source === 'USER_EXPLICIT') {
    const text = redact(cleanUserText(contentText(raw.content)));
    const images = extractImages(raw, text);
    if (!text && !images.length) return [];
    return [{ ...base, role: 'user', kind: 'text', text: text || '[图片]', ...(images.length ? { images } : {}) }];
  }
  if (raw.type === 'PLANNER_RESPONSE') {
    const items = [];
    if (Array.isArray(raw.tool_calls)) {
      for (const [i, tool] of raw.tool_calls.entries()) {
        const name = tool?.name;
        if (typeof name !== 'string' || !name || housekeepingTools.includes(name)) continue;
        items.push({
          ...base,
          id: `${eventId}_tc_${i}`,
          role: 'tool',
          kind: 'tool_call',
          text: toolActivity(tool),
          toolName: name,
        });
      }
    }
    const text = redact(contentText(raw.content).replace(requestTags, '').trim());
    const images = extractImages(raw, text);
    if (raw.status === 'ERROR' && text) {
      items.push({
        ...base,
        id: `${eventId}_err`,
        role: 'system',
        kind: 'error',
        text,
      });
    } else if (text || images.length) {
      items.push({
        ...base,
        id: `${eventId}_msg`,
        role: 'assistant',
        kind: 'text',
        text: text || '[图片]',
        ...(images.length ? { images } : {}),
      });
    }
    return items;
  }

  const msg = raw.message ?? raw;
  const role =
    [msg.role, raw.role, raw.type].find((r) => roles.includes(r)) ??
    (raw.toolCall || raw.toolResult ? 'tool' : 'system');
  const kind =
    [raw.kind, msg.kind, raw.type].find((k) => kinds.includes(k)) ??
    (raw.error ? 'error' : raw.toolCall ? 'tool_call' : raw.toolResult ? 'tool_result' : 'text');
  const toolName = raw.toolName ?? raw.toolCall?.name ?? raw.toolResult?.name ?? null;
  const value =
    msg.text ?? msg.content ?? raw.text ?? raw.content ?? raw.error ?? raw.summary ?? toolName;
  const args = raw.toolCall?.args ?? raw.toolResult?.args ?? raw.args;
  const text = contentText(value);
  const safeText =
    (kind === 'tool_call' || kind === 'tool_result') && hasToolPayload(args)
      ? toolActivity({ name: toolName, args })
      : redact(role === 'user' ? cleanUserText(text) : text.replace(requestTags, ''));
  return [
    {
      ...base,
      id: String(raw.id ?? raw.eventId ?? eventId),
      role,
      kind,
      text: safeText,
      toolName,
      toolStatus: raw.toolStatus ?? null,
    },
  ];
}

// 同一次刷新内每个项目只读取一次名称，项目 ID 与执行目录分别保存。
function projectMetadata(row, projectsDir, names) {
  const raw = row.projectId ?? row.metadata?.projectId;
  if (typeof raw !== 'string') return {};
  const id = raw.trim();
  if (!id) return { desktopProjectId: '', desktopProjectName: '最近' };
  if (!/^[a-zA-Z0-9_-]{1,128}$/.test(id)) return {};
  if (!names.has(id)) {
    let name;
    if (projectsDir) {
      try {
        const project = readJson(join(projectsDir, id + '.json'), null);
        if (project?.id === id && typeof project.name === 'string') name = project.name.trim();
      } catch { /* 配置可能正在写入，保留分组并在下次刷新重试。 */ }
    }
    names.set(id, name);
  }
  const supplied = row.projectName ?? row.metadata?.projectName;
  const name = (typeof supplied === 'string' && supplied.trim()) || names.get(id);
  return { desktopProjectId: id, desktopProjectName: name ? redact(name) : undefined };
}

function loadProjectRoots(projectsDir) {
  if (!projectsDir) return [];
  let files;
  try {
    files = readdirSync(projectsDir);
  } catch {
    return [];
  }
  const home = homedir().replace(/[\\/]+$/, '');
  const roots = [];
  for (const file of files) {
    if (!file.endsWith('.json')) continue;
    try {
      const project = readJson(join(projectsDir, file), null);
      if (!project?.id || typeof project.name !== 'string' || !project.name.trim()) continue;
      const resources = Array.isArray(project.projectResources?.resources) ? project.projectResources.resources : [];
      for (const r of resources) {
        const uri = r?.folderUri;
        if (typeof uri !== 'string' || !uri) continue;
        let folderPath = '';
        if (uri.startsWith('file://')) {
          try { folderPath = fileURLToPath(uri); } catch { continue; }
        } else if (isLocalAbsPath(uri)) {
          folderPath = uri;
        }
        const normalized = folderPath.replace(/[\\/]+$/, '');
        if (!normalized || normalized === home) continue;
        roots.push({ id: project.id, name: redact(project.name.trim()), root: normalized });
      }
    } catch { /* Ignore malformed or mid-write project files */ }
  }
  roots.sort((a, b) => b.root.length - a.root.length);
  return roots;
}

function inferProjectFromHead(headText, projectRoots, firstUser = '') {
  if (!headText && !firstUser) return null;
  const matchRoot = (candidate) => {
    const clean = candidate.replace(/[\\/]+$/, '');
    return projectRoots.find(
      (p) => clean === p.root || clean.startsWith(p.root + '/') || clean.startsWith(p.root + '\\')
    );
  };
  const resolveCandidate = (candidate) => {
    const ws = candidate.trim();
    if (!isLocalAbsPath(ws)) return null;
    const proj = matchRoot(ws);
    return proj
      ? { projectPath: ws, desktopProjectId: proj.id, desktopProjectName: proj.name }
      : { projectPath: ws };
  };

  // Prefer explicit [工作目录: ...] prefix from remote-created conversations
  if (firstUser) {
    const firstMatch = firstUser.match(/\[工作目录:\s*((?:\/|[A-Za-z]:[\\/])[^\]\r\n]+)\]/);
    if (firstMatch?.[1]) {
      const resolved = resolveCandidate(firstMatch[1]);
      if (resolved) return resolved;
    }
  }

  // Prefer explicit workspace snapshot path when present
  const wsMatch = headText.match(/\[agy-fast startup snapshot\] Workspace:\s*([^\r\n\\"]+)/);
  if (wsMatch?.[1]) {
    const resolved = resolveCandidate(wsMatch[1]);
    if (resolved) return resolved;
  }

  // Fallback: [工作目录: ...] directly in raw head sample
  const workDirMatch = headText.match(/\[工作目录:\s*((?:\/|[A-Za-z]:[\\/])[^\]\r\n"]+)\]/);
  if (workDirMatch?.[1]) {
    const resolved = resolveCandidate(workDirMatch[1].replace(/\\\\/g, '\\'));
    if (resolved) return resolved;
  }

  // Fallback: longest-prefix match against configured project roots (excluding bare $HOME)
  for (const proj of projectRoots) {
    let idx = headText.indexOf(proj.root);
    while (idx !== -1) {
      const nextCh = headText[idx + proj.root.length] ?? '';
      if (!nextCh || /[/\\"'`\s,;)\]}]/.test(nextCh)) {
        return { projectPath: proj.root, desktopProjectId: proj.id, desktopProjectName: proj.name };
      }
      idx = headText.indexOf(proj.root, idx + 1);
    }
  }
  return null;
}

export class Conversations {
  constructor(options) {
    const {
      brainDir = join(homedir(), '.gemini/antigravity/brain'),
      emit = () => {},
      exec = agentExec,
      lsAddress = process.env.ANTIGRAVITY_LS_ADDRESS,
      csrfToken = process.env.ANTIGRAVITY_CSRF_TOKEN,
      fetchImpl = fetch,
    } = options;
    this.archivedPath = options.dataDir ? join(options.dataDir, 'archived-conversations.json') : null;
    const savedArchived = this.archivedPath ? readJson(this.archivedPath, []) : [];
    this.archivedIds = new Set(Array.isArray(savedArchived) ? savedArchived.filter((s) => typeof s === 'string') : []);
    this.metadataCachePath = options.dataDir ? join(options.dataDir, 'agy-metadata-cache.json') : null;
    const savedMeta = this.metadataCachePath ? readJson(this.metadataCachePath, {}) : {};
    this.metadataCache =
      savedMeta && typeof savedMeta === 'object' && !Array.isArray(savedMeta) ? savedMeta : {};
    this.hiddenDesktopIds = new Set();
    this.subagentIds = new Set();
    this.projectsDir = options.projectsDir ?? (options.brainDir === undefined
      ? join(homedir(), '.gemini/config/projects') : null);
    this.lastRelaySyncAt = 0;
    // Production monitors CODEX_HOME and DSH_HOME by default. An explicitly scoped brain
    // must opt in with codexDir/codex: true or dshDir/deepseek: true to avoid reading host sessions.
    if (options.codex !== false &&
        (options.brainDir === undefined || options.codexDir != null || options.codex === true))
      this.codex = new Codex({ ...options, emit, archivedIds: this.archivedIds });
    if (options.deepseek !== false &&
        (options.brainDir === undefined || options.dshDir != null || options.deepseek === true))
      this.deepseek = new DeepSeekHarness({ ...options, emit, archivedIds: this.archivedIds });
    if (options.claude !== false &&
        (options.brainDir === undefined || options.claudeDir != null || options.claude === true))
      this.claude = new ClaudeCode({ ...options, emit, archivedIds: this.archivedIds });
    Object.assign(this, { brainDir, emit, exec, lsAddress, csrfToken, fetchImpl });
    this.summaries = new Map();
    this.tails = new Map();
    this.baseState = new Map();
    this.agyBin = this.findAgyBin(options);
    this.agyChildren = new Set();
    this.agyRuns = new Map();
    this.stopRequests = new Map();
    this.sessionSource = new Map();
    this.cliBrainDir =
      options.brainDir === undefined ? join(homedir(), '.gemini/antigravity-cli/brain') : null;
    this.relayUrl =
      options.relay === false
        ? null
        : (options.relayUrl ?? process.env.LAN_RELAY_URL ?? 'http://127.0.0.1:18767');
    this.relayTokenPath =
      options.relayTokenPath ??
      join(homedir(), '.gemini/antigravity/sidecar_data/lan-bridge-agent/relay-token');
    this.usageCache = null;
    this.modelsCache = null;
    this.skillsHome = options.skillsHome ?? homedir();
    this.skillsCache = new Map();
  }
  persistArchived() {
    if (!this.archivedPath) return;
    try {
      saveJson(this.archivedPath, [...this.archivedIds]);
    } catch { /* Ignore persistence errors in read-only test dirs */ }
  }
  persistMetadataCache() {
    if (!this.metadataCachePath) return;
    try {
      saveJson(this.metadataCachePath, this.metadataCache);
    } catch { /* Ignore persistence errors in read-only test dirs */ }
  }
  rememberMetadata(id, patch) {
    if (!id || id.startsWith('codex:') || id.startsWith('dsh:') || id.startsWith('claude:')) return;
    const prev = this.metadataCache[id] ?? {};
    const next = { ...prev };
    if (typeof patch.projectPath === 'string' && patch.projectPath) next.projectPath = patch.projectPath;
    if (typeof patch.desktopProjectId === 'string') {
      next.desktopProjectId = patch.desktopProjectId;
      if (typeof patch.desktopProjectName === 'string') next.desktopProjectName = patch.desktopProjectName;
      else if (patch.desktopProjectName === undefined && 'desktopProjectName' in patch) delete next.desktopProjectName;
    }
    if (typeof patch.title === 'string' && patch.title && patch.title !== id) next.title = patch.title;
    if (JSON.stringify(next) !== JSON.stringify(prev)) {
      this.metadataCache[id] = next;
      this.persistMetadataCache();
    }
  }
  findAgyBin(options) {
    if (options.agyBin === false) return null;
    if (typeof options.agyBin === 'string') return options.agyBin;
    const paths = (process.env.PATH ?? '').split(delimiter).filter(Boolean);
    const names = process.platform === 'win32' ? ['agy.exe'] : ['agy'];
    const candidates = [
      process.env.AGY_REMOTE_AGY_BIN,
      ...paths.flatMap((d) => names.map((n) => join(d, n))),
      ...(process.platform === 'win32'
        ? [
            join(process.env.LOCALAPPDATA || join(homedir(), 'AppData', 'Local'), 'agy', 'bin', 'agy.exe'),
            join(homedir(), '.local', 'bin', 'agy.exe'),
            join(process.env.LOCALAPPDATA || join(homedir(), 'AppData', 'Local'), 'Programs', 'Antigravity', 'bin', 'agy.exe'),
          ]
        : [
            join(homedir(), '.local/bin/agy'),
            '/opt/homebrew/bin/agy',
            '/usr/local/bin/agy',
          ]),
    ].filter(Boolean);
    for (const candidate of candidates) {
      try {
        if (process.platform === 'win32' && !/\.exe$/i.test(candidate)) continue;
        if (!statSync(candidate).isFile()) continue;
        if (process.platform !== 'win32') accessSync(candidate, constants.X_OK);
        return candidate;
      } catch {}
    }
    return null;
  }
  get codexAvailable() {
    return Boolean(this.codex?.bin);
  }
  get deepseekAvailable() {
    return Boolean(this.deepseek?.bin);
  }
  get claudeAvailable() {
    return Boolean(this.claude?.bin);
  }
  update(id, patch) {
    if (!id || id.startsWith('codex:') || id.startsWith('dsh:') || id.startsWith('claude:') || this.archivedIds?.has(id)) return;
    const prev = this.summaries.get(id);
    const next = {
      id,
      provider: 'antigravity',
      title: id,
      projectPath: '',
      runState: 'idle',
      pendingApprovalCount: 0,
      lastMessagePreview: '',
      updatedAt: new Date().toISOString(),
      ...prev,
      ...patch,
    };
    if (patch.runState) this.baseState.set(id, patch.runState);
    next.runState = next.pendingApprovalCount ? 'waiting_approval' : (this.baseState.get(id) ?? 'idle');
    if (patch.runState === 'idle') this.clearStop(id);
    const run = this.agyRuns.get(id);
    if (this.isStopping(id)) next.runState = 'cancelling';
    next.agySource = this.sessionSource.get(id);
    next.agyStopMode = run ? 'process' : this.sessionSource.get(id) === 'cli' ? undefined : 'request';
    const tail = this.tails.get(id);
    next.title = redact(cleanUserText(next.title)) || id;
    if (next.title === id) {
      const previousTitle = prev?.title === id ? undefined : prev?.title;
      next.title = previousTitle ?? tail?.firstUser?.slice(0, 60) ?? id;
    }
    next.lastMessagePreview = (
      tail?.lastText ?? tail?.lastTool ?? redact(cleanUserText(next.lastMessagePreview))
    ).slice(0, 240);
    this.summaries.set(id, next);
    if (!this.subagentIds.has(id) && JSON.stringify(next) !== JSON.stringify(prev)) this.emit('conversation.updated', next);
    return next;
  }
  observe(hook, runState, preview) {
    const id = hook.conversationId;
    if (!id) return;
    if (id.startsWith('claude:')) return this.claude?.observe(hook, runState, preview);
    if (id.startsWith('codex:')) return this.codex?.observe(hook, runState, preview);
    const summary = this.summaries.get(id);
    const patch = {
      runState,
      updatedAt: new Date().toISOString(),
      title:
        hook.conversationTitle ||
        summary?.title ||
        redact(cleanUserText(hook.lastUserInput)).slice(0, 60) ||
        id,
      projectPath: hook.workspacePaths?.[0] ?? hook.cwd ?? summary?.projectPath ?? '',
      lastMessagePreview: preview ?? hook.lastUserInput ?? summary?.lastMessagePreview ?? '',
    };
    this.rememberMetadata(id, patch);
    return this.update(id, patch);
  }
  setPending(id, count) {
    if (typeof id === 'string' && id.startsWith('claude:')) return this.claude?.setPending(id, count);
    if (typeof id === 'string' && id.startsWith('codex:')) return this.codex?.setPending(id, count);
    if (count === 0 && !this.summaries.has(id)) return;
    this.update(id, { pendingApprovalCount: count });
  }
  list(limit = 20) {
    return [
      ...this.summaries.values(),
      ...(this.codex?.summaries.values() ?? []),
      ...(this.deepseek?.summaries.values() ?? []),
      ...(this.claude?.summaries.values() ?? []),
    ]
      .filter((c) => !this.archivedIds.has(c.id) && !this.hiddenDesktopIds.has(c.id) && !this.subagentIds.has(c.id))
      .sort((a, b) => b.updatedAt.localeCompare(a.updatedAt))
      .slice(0, limit);
  }
  transcript(id, after, limit = 50, before) {
    const codex = id.startsWith('codex:');
    const dsh = id.startsWith('dsh:');
    const claude = id.startsWith('claude:');
    const sourceSummaries = codex
      ? this.codex?.summaries
      : dsh
        ? this.deepseek?.summaries
        : claude
          ? this.claude?.summaries
          : this.summaries;
    if (!sourceSummaries?.has(id))
      throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    const items = (codex
      ? this.codex.transcripts.get(id)
      : dsh
        ? this.deepseek.transcripts.get(id)
        : claude
          ? this.claude.transcripts.get(id)
          : this.tails.get(id)?.items) ?? [];
    if (before) {
      if (after) throw invalid('Choose one transcript cursor');
      const end = items.findIndex(item => item.id === before);
      if (end < 0) throw invalid('历史消息已变化，请重新打开会话');
      return items.slice(Math.max(0, end - limit), end);
    }
    const start = after
      ? items.findIndex((i) => i.id === after) + 1
      : Math.max(0, items.length - limit);
    return items.slice(start, start + limit);
  }
  start() {
    this.scan();
    this.codex?.start();
    this.deepseek?.start();
    this.claude?.start();
    void this.syncDesktopState();
    this.desktopPoll = setInterval(() => { void this.syncDesktopState(); }, 3000).unref();
    const changed = () => {
      if (this.debounce) return;
      this.debounce = setTimeout(() => {
        this.debounce = null;
        this.scanBrain();
      }, 30);
    };
    try {
      this.watcher = watch(this.brainDir, { recursive: true }, changed);
      this.watcher.on('error', () => this.watcher.close());
    } catch {
      /* Polling also discovers a brain directory created after startup. */
    }
    if (this.cliBrainDir) {
      try {
        this.cliWatcher = watch(this.cliBrainDir, { recursive: true }, changed);
        this.cliWatcher.on('error', () => this.cliWatcher.close());
      } catch {}
    }
    this.poll = setInterval(changed, 1000);
    this.poll.unref();
  }
  close() {
    this.codex?.close();
    this.deepseek?.close();
    this.claude?.close();
    for (const id of this.stopRequests.keys()) this.clearStop(id);
    for (const child of this.agyChildren) child.kill('SIGTERM');
    clearInterval(this.poll);
    clearInterval(this.desktopPoll);
    clearTimeout(this.debounce);
    this.watcher?.close();
    this.cliWatcher?.close();
  }
  scan() {
    this.codex?.scan();
    this.deepseek?.scan();
    this.claude?.scan();
    this.scanBrain();
  }
  scanBrain() {
    const projectRoots = loadProjectRoots(this.projectsDir);
    const dirs = [
      { dir: this.brainDir, source: 'desktop' },
      { dir: this.cliBrainDir, source: 'cli' },
    ].filter((d) => Boolean(d.dir));
    for (const { dir, source } of dirs) {
      let root, entries;
      try {
        root = realpathSync(dir);
        entries = readdirSync(root, { withFileTypes: true });
      } catch {
        continue;
      }
      // Read parent manifests before publishing any rows, regardless of directory order.
      for (const parent of entries) {
        if (!parent.isDirectory()) continue;
        const dir = join(root, parent.name, '.system_generated', 'subagents');
        try {
          if (realpathSync(dir) !== dir) continue;
          for (const file of readdirSync(dir, { withFileTypes: true })) {
            if (!file.isFile() || !/^[a-zA-Z0-9_-]+\.json$/.test(file.name)) continue;
            const child = file.name.slice(0, -5);
            if (child === parent.name || this.subagentIds.has(child)) continue;
            this.subagentIds.add(child);
            // The manifest may arrive after a hook or an earlier filesystem scan.
            if (this.summaries.has(child)) this.emit('conversation.deleted', { conversationId: child });
          }
        } catch (err) {
          if (!['ENOENT', 'EACCES', 'EPERM', 'ENOTDIR'].includes(err.code)) throw err;
        }
      }
      for (const entry of entries) {
        if (!entry.isDirectory() || entry.name.startsWith('codex:') || this.subagentIds.has(entry.name)) continue;
        const path = join(root, entry.name, '.system_generated', 'logs', 'transcript.jsonl');
        try {
          if (realpathSync(path) === path) {
            this.sessionSource.set(entry.name, source);
            this.readTail(path, entry.name, projectRoots);
          }
        } catch (err) {
          if (!['ENOENT', 'EACCES', 'EPERM', 'ENOTDIR'].includes(err.code)) throw err;
        }
      }
    }
  }
  readTail(path, id, projectRoots = []) {
    const fd = openSync(path, 'r');
    try {
      const st = fstatSync(fd);
      if (!st.isFile()) return;
      let tail = this.tails.get(id);
      let resetPreview = false;
      if (!tail || tail.ino !== st.ino || st.size < tail.offset) {
        resetPreview = Boolean(tail?.lastText || tail?.lastTool);
        tail = { ino: st.ino, offset: 0, partial: Buffer.alloc(0), items: [], headSample: '' };
        this.tails.set(id, tail);
      }
      const added = [];
      while (tail.offset < st.size) {
        const buf = Buffer.allocUnsafe(Math.min(st.size - tail.offset, 65536));
        const n = readSync(fd, buf, 0, buf.length, tail.offset);
        if (!n) break;
        if ((tail.headSample?.length ?? 0) < 65536) {
          tail.headSample = (tail.headSample ?? '') + buf.subarray(0, n).toString('utf8').slice(0, 65536 - (tail.headSample?.length ?? 0));
        }
        const base = tail.offset - tail.partial.length;
        const bytes = Buffer.concat([tail.partial, buf.subarray(0, n)]);
        tail.offset += n;
        let start = 0;
        for (let end; (end = bytes.indexOf(10, start)) !== -1; start = end + 1) {
          const items = itemsFrom(bytes.toString('utf8', start, end), id, base + start, st.mtimeMs);
          for (const item of items) {
            tail.items.push(item);
            added.push(item);
            const text = item.text.trim();
            if (text && item.kind === 'text' && (item.role === 'user' || item.role === 'assistant')) {
              tail.lastText = text;
              if (item.role === 'user') tail.firstUser ??= text;
            }
            if (text && item.role === 'tool') tail.lastTool = text;
          }
        }
        tail.partial = Buffer.from(bytes.subarray(start));
      }
      const prev = this.summaries.get(id);
      const metaPatch = {};
      const cached = this.metadataCache[id];
      if (cached) {
        if (!prev?.projectPath && cached.projectPath) metaPatch.projectPath = cached.projectPath;
        if (prev?.desktopProjectId === undefined && typeof cached.desktopProjectId === 'string') {
          metaPatch.desktopProjectId = cached.desktopProjectId;
          if (cached.desktopProjectName) metaPatch.desktopProjectName = cached.desktopProjectName;
        }
        if ((!prev || prev.title === id) && cached.title) metaPatch.title = cached.title;
      }
      const hasProject = Boolean(prev?.projectPath || metaPatch.projectPath || prev?.desktopProjectId !== undefined || metaPatch.desktopProjectId !== undefined);
      if (!hasProject && !tail.inferredProject && (tail.headSample || tail.firstUser)) {
        tail.inferredProject = true;
        const inferred = inferProjectFromHead(tail.headSample, projectRoots, tail.firstUser);
        if (inferred) Object.assign(metaPatch, inferred);
      }
      if (added.length || resetPreview || !prev || Object.keys(metaPatch).length) {
        this.update(id, {
          updatedAt: st.mtime.toISOString(),
          ...(resetPreview ? { lastMessagePreview: '' } : {}),
          ...metaPatch,
        });
        if (added.length) this.emit('transcript.delta', { conversationId: id, items: added });
      }
    } finally {
      closeSync(fd);
    }
  }
  async callDesktopRelayGet(pathname) {
    if (!this.relayUrl) return { reachable: false, ok: false, error: 'Relay disabled' };
    let token = '';
    try {
      token = readFileSync(this.relayTokenPath, 'utf8').trim();
    } catch {
      return { reachable: false, ok: false, error: 'Relay token missing' };
    }
    if (!token) return { reachable: false, ok: false, error: 'Relay token empty' };
    try {
      const response = await this.fetchImpl(this.relayUrl.replace(/\/$/, '') + pathname, {
        method: 'GET',
        headers: { 'x-relay-token': token },
        signal: AbortSignal.timeout(12000),
        redirect: 'error',
      });
      const data = await response.json().catch(() => ({}));
      if (response.ok && data.ok !== false) return { reachable: true, ok: true, data };
      return { reachable: true, ok: false, error: data.error || `Relay returned ${response.status}` };
    } catch (err) {
      return { reachable: false, ok: false, error: err?.message || 'Relay unreachable' };
    }
  }
  // 消息文件更新不代表桌面轮次结束，持续以官方状态纠正运行状态。
  async syncDesktopState() {
    if (this.desktopSyncPending) return;
    this.desktopSyncPending = true;
    try { await this.refresh(); }
    catch { /* 暂时离线时保留状态，下次轮询重试。 */ }
    finally { this.desktopSyncPending = false; }
  }
  async refresh(id) {
    if (!id || id.startsWith('codex:')) await this.codex?.refreshProjects();
    if (!id) await this.codex?.refreshDesktopTurns();
    if (id?.startsWith('codex:')) return this.codex?.loadHistory(id);
    if (id?.startsWith('dsh:') || id?.startsWith('claude:')) return;
    const projectNames = new Map();
    if (!this.lsAddress || !this.csrfToken) {
      // Sync official Desktop titles, workspace folders, run states, and hide subagents via Sidecar relay
      const now = Date.now();
      if (id && now - this.lastRelaySyncAt < 3000) return;
      if (!id && now - this.lastRelaySyncAt < 1500) return;
      this.lastRelaySyncAt = now;
      const relay = await this.callDesktopRelayGet('/list-conversations');
      if (!relay.reachable || !relay.ok || !Array.isArray(relay.data?.conversations)) return;
      const activeTopLevel = new Set();
      const mapRunState = (rs) => {
        if (rs === 'RUN_STATE_RUNNING') return 'running';
        if (rs === 'RUN_STATE_CANCELLING') return 'cancelling';
        if (rs === 'RUN_STATE_IDLE') return 'idle';
        return undefined;
      };
      for (const row of relay.data.conversations) {
        if (!row?.id || this.archivedIds.has(row.id)) continue;
        activeTopLevel.add(row.id);
        this.hiddenDesktopIds.delete(row.id);
        this.sessionSource.set(row.id, 'desktop');
        const patch = projectMetadata(row, this.projectsDir, projectNames);
        if (typeof row.title === 'string' && row.title.trim()) patch.title = redact(row.title.trim());
        if (typeof row.projectPath === 'string') patch.projectPath = row.projectPath;
        const mappedState = mapRunState(row.runState);
        if (mappedState) patch.runState = mappedState;
        if (typeof row.updateTime === 'string' && row.updateTime) {
          const prev = this.summaries.get(row.id);
          if (!prev || row.updateTime > prev.updatedAt) patch.updatedAt = row.updateTime;
        }
        this.rememberMetadata(row.id, patch);
        this.update(row.id, patch);
      }
      // Hide archived or subagent/child desktop brain dirs omitted by ListConversations
      if (relay.data.complete) {
        for (const [convId, source] of this.sessionSource.entries()) {
          if (source === 'desktop' && !activeTopLevel.has(convId)) {
            this.hiddenDesktopIds.add(convId);
          }
        }
      }
      return;
    }
    const base = this.lsAddress.includes('://') ? this.lsAddress : 'http://' + this.lsAddress;
    const method = id ? 'GetConversation' : 'ListConversations';
    try {
      const response = await this.fetchImpl(
        base.replace(/\/$/, '') + '/product.v1.ConversationService/' + method,
        {
          method: 'POST',
          headers: { 'content-type': 'application/json', 'x-codeium-csrf-token': this.csrfToken },
          body: JSON.stringify(id ? { conversationId: id } : {}),
          signal: AbortSignal.timeout(2000),
          redirect: 'error',
        }
      );
      if (!response.ok) return;
      const body = await response.json();
      for (const row of id ? [body.conversation ?? body] : (body.conversations ?? [])) {
        const key = row.id ?? row.conversationId ?? id;
        const patch = projectMetadata(row, this.projectsDir, projectNames);
        if (states.includes(row.runState)) patch.runState = row.runState;
        for (const field of ['title', 'updatedAt', 'projectPath', 'lastMessagePreview'])
          if (typeof row[field] === 'string') patch[field] = redact(row[field]);
        if (!patch.title && typeof row.summary === 'string') patch.title = redact(row.summary);
        this.rememberMetadata(key, patch);
        this.update(key, patch);
      }
    } catch {
      /* Official service is optional. Keep the hook and transcript index. */
    }
  }
  async agent(args) {
    let bin = 'agentapi';
    if (this.exec === agentExec) {
      const candidates = [
        process.env.AGY_REMOTE_AGENTAPI_BIN,
        join(homedir(), '.gemini/antigravity/bin/agentapi'),
      ].filter(Boolean);
      for (const candidate of candidates) {
        try {
          accessSync(candidate, constants.X_OK);
          bin = candidate;
          break;
        } catch {}
      }
    }
    try {
      const result = await this.exec(bin, args, { timeout: 30000, maxBuffer: 1024 * 1024 });
      if (result.code || result.exitCode)
        throw Object.assign(Error('agentapi failed'), { stderr: result.stderr });
      return String(result.stdout ?? '').trim();
    } catch (err) {
      const creating = args[0] === 'new-conversation';
      const stderr = redact(String(err.stderr || err.message));
      const rejectedAtStartup = err.syscall?.startsWith('spawn ') || /^missing project(?:id)?\b/i.test(stderr);
      if (creating && (err.killed || !rejectedAtStartup)) {
        throw desktopCreationUnknown();
      }
      const hint = creating ? ' Configure the Sidecar projectId on the Mac.' : '';
      throw new BridgeError(503, 'AGENTAPI_UNAVAILABLE', 'agentapi unavailable.' + hint, {
        stderr,
      });
    }
  }
  launchAgy(args, cwd, { id, title, prompt }) {
    if (!this.agyBin) return null;
    if (id && this.agyRuns.has(id)) throw new BridgeError(409, 'CONVERSATION_BUSY', '当前会话正在执行');
    let work = homedir();
    try {
      if (cwd && statSync(cwd).isDirectory()) work = cwd;
    } catch {}
    const child = spawn(this.agyBin, args, {
      cwd: work,
      stdio: ['ignore', 'pipe', 'pipe'],
      env: agyEnvironment(),
    });
    this.agyChildren.add(child);
    const run = { child, cancelled: false };
    const register = () => {
      this.agyRuns.set(id, run);
      this.sessionSource.set(id, 'cli');
    };
    let stderr = '';
    child.stderr.setEncoding('utf8');
    child.stderr.on('data', (chunk) => {
      if (stderr.length < 4096) stderr += chunk;
    });
    const rl = createInterface({ input: child.stdout });
    const isResume = Boolean(id);
    if (isResume) {
      register();
      this.observe({ conversationId: id, lastUserInput: prompt }, 'running');
    }
    return new Promise((resolveStart, rejectStart) => {
      let settled = false;
      const doneResolve = (v) => {
        if (settled) return;
        settled = true;
        resolveStart(v);
      };
      const doneReject = (e) => {
        if (settled) return;
        settled = true;
        rejectStart(e);
      };
      const timer = setTimeout(() => {
        if (isResume) doneResolve({ ok: true, conversationId: id, provider: 'antigravity' });
        else doneResolve({ ok: true, provider: 'antigravity', pending: true });
      }, isResume ? 250 : 10000);

      rl.on('line', (line) => {
        if (id) return;
        try {
          const obj = JSON.parse(line);
          const found = obj?.conversation_id ?? obj?.conversationId ?? obj?.session_id;
          if (typeof found === 'string' && found) {
            if (this.agyRuns.has(found)) {
              child.kill('SIGTERM');
              doneReject(new BridgeError(409, 'CONVERSATION_BUSY', '当前会话正在执行'));
              return;
            }
            id = found;
            register();
            clearTimeout(timer);
            this.observe({ conversationId: id, conversationTitle: title, lastUserInput: prompt, cwd: work }, 'running');
            doneResolve({ ok: true, conversationId: id, provider: 'antigravity' });
          }
        } catch {}
      });

      child.once('error', (err) => {
        clearTimeout(timer);
        this.agyChildren.delete(child);
        doneReject(new BridgeError(503, 'AGENTAPI_UNAVAILABLE', 'agy CLI unavailable: ' + redact(err.message)));
      });

      child.once('close', (code) => {
        clearTimeout(timer);
        this.agyChildren.delete(child);
        if (this.agyRuns.get(id) === run) this.agyRuns.delete(id);
        this.scanBrain();
        if (run.cancelled) {
          this.update(id, { runState: 'idle' });
          doneResolve({ ok: true, conversationId: id, provider: 'antigravity' });
          return;
        }
        if (code !== 0) {
          const rawErr = redact(stderr.trim() || `agy exited with code ${code}`).slice(0, 400);
          const msg = /trajectory not found/i.test(rawErr)
            ? '此会话属于桌面端独立会话，请点右上角 + 新建 Antigravity 会话即可在手机上连续对话。'
            : rawErr;
          doneReject(new BridgeError(503, 'AGENTAPI_UNAVAILABLE', msg));
          if (id) {
            this.update(id, { runState: 'idle' });
            const item = {
              id: 'agy_err_' + Date.now(),
              conversationId: id,
              role: 'system',
              kind: 'error',
              text: msg,
              toolName: null,
              toolStatus: null,
              timestamp: new Date().toISOString(),
            };
            const tail = this.tails.get(id);
            if (tail) tail.items.push(item);
            this.emit('transcript.delta', { conversationId: id, items: [item] });
          }
          return;
        }
        doneResolve({ ok: true, ...(id ? { conversationId: id } : {}), provider: 'antigravity' });
        if (id) this.update(id, { runState: 'idle' });
      });
    });
  }
  async callDesktopRelay(route, payload) {
    if (!this.relayUrl || !this.relayTokenPath) return { reachable: false };
    let token;
    try {
      token = readFileSync(this.relayTokenPath, 'utf8').trim();
    } catch {
      return { reachable: false };
    }
    if (!token) return { reachable: false };
    const creating = route === '/new-conversation';
    try {
      const res = await this.fetchImpl(`${this.relayUrl}${route}`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-relay-token': token,
        },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(60000),
        ...(creating ? { redirect: 'error' } : {}),
      });
      const data = await res.json().catch(() => ({}));
      if (res.ok && data?.ok) return { reachable: true, ok: true, data };
      const msg = redact(data?.stderr || data?.error || `Relay error (${res.status})`).slice(0, 400);
      return {
        reachable: true, ok: false, status: res.status, error: msg,
        ...(creating && (res.status === 401 || data?.delivery === 'not_sent') ? { delivery: 'not_sent' } : {}),
      };
    } catch (err) {
      // Only connection establishment failures prove the POST never reached the relay.
      if (creating && !preconnectErrors.has(err?.cause?.code ?? err?.code)) {
        return { reachable: false, delivery: 'unknown' };
      }
      return { reachable: false };
    }
  }
  async fetchUsage(refresh = false) {
    const now = Date.now();
    if (!refresh && this.usageCache && now - this.usageCache.at < 60_000) {
      return this.usageCache.value;
    }
    if (refresh) this.codex?.scan();
    const codexGroups = this.codex?.getQuotaGroups() ?? [];
    let agyGroups = [];
    let description = null;
    let agyError = null;
    if (this.agyBin) {
      try {
        const { stdout } = await agentExec(this.agyBin, ['usage', '--json'], {
          env: agyEnvironment(),
          timeout: 20_000,
          maxBuffer: 512 * 1024,
        });
        const cleaned = String(stdout || '').trim();
        const jsonStart = cleaned.indexOf('{');
        const parsed = JSON.parse(jsonStart >= 0 ? cleaned.slice(jsonStart) : cleaned);
        const data = parsed?.command?.data ?? {};
        description = data.description ? String(data.description) : null;
        agyGroups = Array.isArray(data.groups)
          ? data.groups.map((g) => ({
              name: String(g.name || ''),
              description: g.description ? String(g.description) : null,
              buckets: Array.isArray(g.buckets)
                ? g.buckets.map((b) => {
                    const frac = typeof b.remaining_fraction === 'number' ? Math.max(0, Math.min(1, b.remaining_fraction)) : 0;
                    return {
                      id: String(b.id || ''),
                      name: String(b.name || ''),
                      window: String(b.window || ''),
                      remainingFraction: frac,
                      remainingPercent: Math.round(frac * 100),
                      resetTime: b.reset_time ? String(b.reset_time) : null,
                      description: b.description ? String(b.description) : null,
                    };
                  })
                : [],
            }))
          : [];
      } catch (err) {
        agyError = redact(err.stderr || err.message || 'Failed to fetch usage').slice(0, 240);
      }
    } else {
      agyError = '主机未找到 agy CLI，请安装并登录后重启桥接服务。';
    }
    if (!agyGroups.length && !agyError) agyError = 'agy 未返回额度，请检查 CLI 登录状态。';
    const groups = [...agyGroups, ...codexGroups];
    const value = {
      available: groups.length > 0,
      fetchedAt: new Date().toISOString(),
      description,
      groups,
      ...(agyError ? { agyError } : {}),
      ...(groups.length === 0 && agyError ? { error: agyError } : {}),
    };
    if (groups.length > 0) this.usageCache = { at: now, value };
    return value;
  }
  async fetchModels(refresh = false) {
    const now = Date.now();
    if (!refresh && this.modelsCache && now < this.modelsCache.expiresAt) {
      return this.modelsCache.value;
    }
    const catalog = modelCatalog(this.codex?.dir);
    const codexModels = catalog.length ? catalog : [
      { id: 'gpt-6.3-astra', label: 'GPT-6.3 Astra' },
      { id: 'gpt-5.4', label: 'GPT-5.4' },
      { id: 'o3', label: 'o3' },
    ];
    let antigravity = [];
    if (this.agyBin) {
      try {
        const { stdout } = await agentExec(this.agyBin, ['models'], {
          env: agyEnvironment(),
          timeout: 20_000,
          maxBuffer: 256 * 1024,
        });
        const lines = String(stdout || '')
          .replace(/\x1b\[[0-9;?]*[a-zA-Z]/g, '')
          .replace(/\r[^\n]*\r/g, '\n')
          .replace(/\r/g, '\n')
          .split('\n');
        for (const raw of lines) {
          const line = raw.trim();
          const m = line.match(/^([a-z0-9][a-z0-9._-]{2,64})(?:\t+|\s{2,})(.+)$/);
          if (m) antigravity.push({ id: m[1], label: m[2].trim() });
        }
      } catch {
        /* Fallback below if agy models fails */
      }
    }
    const catalogFailed = !antigravity.length;
    if (catalogFailed) antigravity = this.modelsCache?.value.antigravity ?? [];
    const deepseekModels = [
      { id: 'deepseek-v4-pro', label: 'DeepSeek V4 Pro' },
      { id: 'deepseek-flash', label: 'DeepSeek V4.1 Flash' },
    ];
    const claudeModels = [
      { id: 'opus', label: 'Claude Opus' },
      { id: 'sonnet', label: 'Claude Sonnet' },
      { id: 'haiku', label: 'Claude Haiku' },
    ];
    const value = {
      fetchedAt: new Date().toISOString(),
      antigravity,
      codex: codexModels,
      deepseek: deepseekModels,
      claude: claudeModels,
    };
    this.modelsCache = { expiresAt: Date.now() + (catalogFailed ? 15_000 : 300_000), value };
    return value;
  }
  listWorkspaces() {
    const map = new Map();
    const record = (dirPath, updatedAt, countDelta = 0) => {
      if (!dirPath || typeof dirPath !== 'string') return;
      const trimmed = dirPath.trim().replace(/\/+$/, '') || '/';
      try {
        if (!statSync(trimmed).isDirectory()) return;
      } catch {
        return;
      }
      const prev = map.get(trimmed);
      const latest =
        prev?.lastUsedAt && updatedAt
          ? (updatedAt > prev.lastUsedAt ? updatedAt : prev.lastUsedAt)
          : (updatedAt || prev?.lastUsedAt || null);
      map.set(trimmed, {
        path: trimmed,
        name: basename(trimmed) || trimmed,
        lastUsedAt: latest,
        conversationCount: (prev?.conversationCount ?? 0) + countDelta,
      });
    };
    for (const s of [
      ...this.summaries.values(),
      ...(this.codex?.summaries.values() ?? []),
      ...(this.deepseek?.summaries.values() ?? []),
      ...(this.claude?.summaries.values() ?? []),
    ]) {
      if (s.projectPath && !this.subagentIds.has(s.id)) record(s.projectPath, s.updatedAt, 1);
    }
    for (const root of [join(homedir(), 'Documents', 'Gemini'), join(homedir(), 'Projects'), join(homedir(), 'Code')]) {
      try {
        if (!statSync(root).isDirectory()) continue;
        record(root, null, 0);
        for (const entry of readdirSync(root, { withFileTypes: true })) {
          if (entry.isDirectory() && !entry.name.startsWith('.')) {
            record(join(root, entry.name), null, 0);
          }
        }
      } catch {}
    }
    const workspaces = [...map.values()]
      .sort((a, b) => {
        if (a.lastUsedAt && b.lastUsedAt) return b.lastUsedAt.localeCompare(a.lastUsedAt);
        if (a.lastUsedAt) return -1;
        if (b.lastUsedAt) return 1;
        return a.name.localeCompare(b.name);
      })
      .slice(0, 30);
    return { workspaces };
  }
  listSkills(refresh = false, provider = null) {
    // 旧客户端没有引擎参数，保留原来的合并列表和名称去重顺序。
    if (provider === null) {
      const items = new Map();
      for (const engine of ['antigravity', 'codex']) {
        for (const skill of this.listSkills(refresh, engine).skills) {
          if (!items.has(skill.name)) items.set(skill.name, skill);
        }
      }
      return { fetchedAt: new Date().toISOString(), skills: [...items.values()] };
    }
    if (!['antigravity', 'codex', 'deepseek', 'claude'].includes(provider)) throw invalid('Invalid provider');
    const now = Date.now();
    const cached = this.skillsCache.get(provider);
    if (!refresh && cached && now - cached.at < 60_000) return cached.value;
    const home = this.skillsHome;
    const featuredOrder = [
      'codex-swarm',
      'codex-collab',
      'grill-me',
      'subagent-project-manager',
      'unified-coding-principles',
      'understand',
    ];
    const featuredSet = new Set(featuredOrder);
    const byName = new Map();

    const parseSkillFile = (skillFile, fallbackName, source) => {
      try {
        if (!statSync(skillFile).isFile()) return;
        const head = readFileSync(skillFile, 'utf8').slice(0, 1800);
        let name = fallbackName;
        let description = '';
        const fm = /^---\r?\n([\s\S]*?)\r?\n---/.exec(head);
        if (fm) {
          const body = fm[1];
          const nMatch = /^name:\s*["']?([^"'\r\n]+)["']?/m.exec(body);
          if (nMatch?.[1]?.trim()) name = nMatch[1].trim();
          const dMatch = /^description:\s*["']?([^\r\n]+)["']?/m.exec(body);
          if (dMatch?.[1]?.trim()) {
            description = dMatch[1].trim().replace(/^["']|["']$/g, '').slice(0, 140);
          }
        }
        if (!/^[\p{L}\p{N}_.:-]+$/u.test(name) || byName.has(name)) return;
        if (/^[>|][-+]?$/.test(description)) {
          const lines = fm?.[1].match(/^description:[^\n]*\n((?:[ \t]+[^\n]*(?:\n|$))+)/m);
          description = (lines?.[1] ?? '').trim().replace(/\s+/g, ' ').slice(0, 140);
        }
        byName.set(name, {
          provider,
          name,
          description,
          source,
          featured: featuredSet.has(name),
        });
      } catch {}
    };

    const scanSkillsDir = (dir, source) => {
      try {
        for (const entry of readdirSync(dir, { withFileTypes: true })) {
          if (entry.name.startsWith('.') || (!entry.isDirectory() && !entry.isSymbolicLink())) continue;
          parseSkillFile(join(dir, entry.name, 'SKILL.md'), entry.name, source);
        }
      } catch {}
    };

    if (provider === 'antigravity') {
      const config = join(home, '.gemini', 'config');
      const pluginsDir = join(config, 'plugins');
      try {
        const settings = readJson(join(config, 'config.json'), {})?.plugins;
        for (const plugin of readdirSync(pluginsDir, { withFileTypes: true })) {
          if (plugin.name.startsWith('.') || (!plugin.isDirectory() && !plugin.isSymbolicLink())) continue;
          if (settings?.[plugin.name]?.enabled === false) continue;
          scanSkillsDir(join(pluginsDir, plugin.name, 'skills'), plugin.name);
        }
      } catch { /* 插件目录不可用时仍可使用用户技能。 */ }
      scanSkillsDir(join(config, 'skills'), provider);
    } else if (provider === 'codex') {
      const root = this.codex?.dir ?? join(home, '.codex');
      scanSkillsDir(join(root, 'skills'), provider);
      scanSkillsDir(join(home, '.agents', 'skills'), provider);
    } else if (provider === 'claude') {
      scanSkillsDir(join(this.claude?.dir ?? join(home, '.claude'), 'skills'), provider);
    } else {
      scanSkillsDir(join(this.deepseek?.dir ?? join(home, '.dsh'), 'skills'), provider);
    }

    const skills = [...byName.values()].sort((a, b) => {
      const ai = featuredOrder.indexOf(a.name);
      const bi = featuredOrder.indexOf(b.name);
      if (ai !== -1 && bi !== -1) return ai - bi;
      if (ai !== -1) return -1;
      if (bi !== -1) return 1;
      return a.name.localeCompare(b.name);
    });

    const value = { fetchedAt: new Date().toISOString(), skills };
    this.skillsCache.set(provider, { at: now, value });
    return value;
  }
  async sendMessage(id, text, options = {}) {
    if (this.isStopping(id)) throw new BridgeError(409, 'CONVERSATION_BUSY', '正在等待任务停止');
    const rawText = typeof text === 'string' ? text.trim() : '';
    const rawImages = Array.isArray(options?.images) ? options.images : [];
    const validImages = rawImages
      .filter((p) => isLocalAbsPath(p) && imageExtRe.test(p))
      .slice(0, 6);
    if (!rawText && !validImages.length) throw invalid('Expected message text or images');
    const finalText = validImages.length
      ? [
          rawText,
          `[用户从手机上传了 ${validImages.length} 张图片，请使用 read_file 查看以下本地图片路径]\n${validImages.map((p) => `![用户上传图片](${p})`).join('\n')}`,
        ]
          .filter(Boolean)
          .join('\n\n')
      : rawText;
    const model = typeof options?.model === 'string' && options.model.trim() ? options.model.trim() : undefined;
    if (model && (!/^[a-zA-Z0-9._:/-]{1,80}$/.test(model) || model.startsWith('-'))) {
      throw invalid('Invalid model');
    }
    if (options.delivery !== undefined)
      return followup(this, id, finalText, model, options.delivery, options.expectedTurnId, rawText || '[图片]', options.permissionMode);
    if (id.startsWith('codex:')) {
      if (!this.codex) throw unavailable();
      return this.codex.sendMessage(id, finalText, model);
    }
    if (id.startsWith('dsh:')) {
      if (!this.deepseek) throw new BridgeError(503, 'DEEPSEEK_UNAVAILABLE', 'DeepSeek Harness is unavailable');
      return this.deepseek.sendMessage(id, finalText, model);
    }
    if (id.startsWith('claude:')) {
      if (!this.claude) throw claudeUnavailable();
      return this.claude.sendMessage(id, finalText, model, options);
    }
    const state = this.summaries.get(id)?.runState;
    if (state && state !== 'idle') throw new BridgeError(409, 'CONVERSATION_BUSY', '请在任务结束后手动发送');
    if (this.exec === agentExec && !process.env.ANTIGRAVITY_LS_ADDRESS) {
      if (!/^[a-zA-Z0-9_-]{8,80}$/.test(id) || id.startsWith('-')) throw invalid('Invalid conversation ID');
      const source = this.sessionSource.get(id);
      if (source !== 'cli') {
        // 从 Mac 发起的任务可能尚未同步到手机，发送前核对桌面实际状态。
        const list = await this.callDesktopRelayGet('/list-conversations');
        const desktop = list.data?.conversations?.find(item => item.id === id);
        if (source === 'desktop' && (!list.ok || !desktop?.runState))
          throw new BridgeError(503, 'AGENTAPI_UNAVAILABLE', '无法确认桌面会话状态，请刷新后重试');
        if (desktop && desktop.runState !== 'RUN_STATE_IDLE')
          throw new BridgeError(409, 'CONVERSATION_BUSY', '请在任务结束后手动发送');
        const relay = await this.callDesktopRelay('/send-message', {
          conversationId: id,
          message: finalText,
          asUser: true,
          ...(model ? { model } : {}),
        });
        if (relay.reachable) {
          if (relay.ok) {
            this.observe({ conversationId: id, lastUserInput: rawText || '[图片]' }, 'running');
            return { ok: true, conversationId: id, provider: 'antigravity', via: 'desktop-relay' };
          }
          throw new BridgeError(502, 'AGENTAPI_ERROR', relay.error);
        }
        if (source === 'desktop') {
          throw new BridgeError(
            503,
            'AGENTAPI_UNAVAILABLE',
            '桌面端 Sidecar 中继（LAN Remote Agent Relay）未运行，请在 Antigravity 的 Automations 页面开启它。'
          );
        }
      }
      if (this.agyBin) {
        const cwd = this.summaries.get(id)?.projectPath;
        return this.launchAgy(
          [
            '--conversation',
            id,
            '-p',
            finalText,
            '--output-format',
            'stream-json',
            ...(model ? ['--model', model] : []),
          ],
          cwd,
          { id, prompt: finalText }
        );
      }
    }
    const args = ['send-message', '--as-user', ...(model ? [`--model=${model}`] : []), id, finalText];
    await this.agent(args);
    return { ok: true, conversationId: id };
  }
  async appendDesktopMessage(id, finalText, rawPreview, model) {
    if (this.isStopping(id)) throw new BridgeError(409, 'CONVERSATION_BUSY', '正在等待任务停止');
    if (!/^[a-zA-Z0-9_-]{8,80}$/.test(id) || id.startsWith('-')) throw invalid('Invalid conversation ID');
    if (this.agyRuns.has(id) || this.sessionSource.get(id) === 'cli') {
      throw new BridgeError(409, 'CONVERSATION_BUSY', '此会话不支持运行中追加消息');
    }
    if (this.exec === agentExec && !process.env.ANTIGRAVITY_LS_ADDRESS) {
      const relay = await this.callDesktopRelay('/send-message', {
        conversationId: id,
        message: finalText,
        asUser: true,
        ...(model ? { model } : {}),
      });
      if (relay.reachable) {
        if (relay.ok) {
          this.observe({ conversationId: id, lastUserInput: rawPreview || '[图片]' }, 'running');
          return { ok: true, conversationId: id, provider: 'antigravity', via: 'desktop-relay', appended: true };
        }
        throw new BridgeError(502, 'AGENTAPI_ERROR', relay.error);
      }
      throw new BridgeError(
        503,
        'AGENTAPI_UNAVAILABLE',
        '桌面端 Sidecar 中继（LAN Remote Agent Relay）未运行，请在 Antigravity 的 Automations 页面开启它。'
      );
    }
    const args = ['send-message', '--as-user', ...(model ? [`--model=${model}`] : []), id, finalText];
    await this.agent(args);
    return { ok: true, conversationId: id, provider: 'antigravity', appended: true };
  }
  isStopping(id) {
    return this.stopRequests.has(id) || this.agyRuns.get(id)?.cancelled === true;
  }
  clearStop(id) {
    const request = this.stopRequests.get(id);
    if (!request) return;
    clearInterval(request.poll);
    clearTimeout(request.timeout);
    this.stopRequests.delete(id);
  }
  cancelConversation(id, expectedTurnId) {
    if (expectedTurnId !== undefined) return stopDesktop(this, id, expectedTurnId);
    if (typeof id === 'string' && id.startsWith('claude:')) {
      if (!this.claude) throw new BridgeError(409, 'NOT_CANCELLABLE', 'Only active remote-started Claude tasks can be cancelled');
      return this.claude.cancel(id);
    }
    if (typeof id !== 'string' || !id.trim()) throw invalid('Invalid conversation ID');
    if (id.startsWith('dsh:') && this.deepseek) return this.deepseek.cancel(id);
    if (id.startsWith('codex:') && this.codex) return this.codex.cancel(id);
    const summary = this.summaries.get(id);
    if (!summary || !['running', 'waiting_approval'].includes(summary.runState) || this.isStopping(id))
      throw new BridgeError(409, 'NOT_CANCELLABLE', '当前没有可停止的任务');
    const run = this.agyRuns.get(id);
    if (run) {
      const child = run.child;
      if (child.exitCode !== null || child.signalCode !== null || !child.kill('SIGTERM'))
        throw new BridgeError(409, 'NOT_CANCELLABLE', '进程已经结束');
      run.cancelled = true;
      this.update(id, {});
      return { ok: true, conversationId: id, cancelled: true };
    }
    if (this.sessionSource.get(id) === 'cli')
      throw new BridgeError(409, 'NOT_CANCELLABLE', '此 CLI 任务不由当前桥接进程管理');
    return this.requestDesktopStop(id);
  }
  async requestDesktopStop(id) {
    // 桌面端只能请求停止。等待 Stop 钩子或桌面状态确认，不能把消息送达当作已停止。
    const message = '用户已请求停止当前任务。请立即结束本轮，不再执行工具、不再继续工作，简短确认即可。';
    const request = {};
    request.timeout = setTimeout(() => {
      this.clearStop(id);
      this.update(id, {});
    }, 60000).unref();
    this.stopRequests.set(id, request);
    this.update(id, {});
    try {
      if (this.lsAddress && this.csrfToken) {
        await this.agent(['send-message', '--as-user', id, message]);
      } else {
        const list = await this.callDesktopRelayGet('/list-conversations');
        if (this.stopRequests.get(id) !== request) return { ok: true, conversationId: id, cancelled: false };
        const row = list.data?.conversations?.find(item => item.id === id);
        if (!list.ok || !row) throw new BridgeError(503, 'AGENTAPI_UNAVAILABLE', '无法确认桌面会话，请刷新后重试');
        if (row.runState === 'RUN_STATE_IDLE') this.update(id, { runState: 'idle' });
        if (this.stopRequests.get(id) !== request) return { ok: true, conversationId: id, cancelled: false };
        const result = await this.callDesktopRelay('/send-message', { conversationId: id, message, asUser: true });
        if (!result.ok) throw new BridgeError(503, 'AGENTAPI_UNAVAILABLE', result.error || '桌面端未收到停止请求');
      }
      if (this.stopRequests.get(id) === request) {
        request.poll = setInterval(() => { void this.refresh(id); }, 4000).unref();
      }
      return { ok: true, conversationId: id, requested: true };
    } catch (err) {
      if (this.stopRequests.get(id) === request) {
        this.clearStop(id);
        this.update(id, {});
      }
      throw err;
    }
  }
  async deleteConversation(id) {
    if (typeof id !== 'string' || !id.trim()) throw invalid('Invalid conversation ID');
    if (id.startsWith('codex:')) {
      if (!this.codex) throw unavailable();
      return this.codex.deleteConversation(id);
    }
    if (id.startsWith('dsh:')) {
      if (!this.deepseek) throw new BridgeError(503, 'DEEPSEEK_UNAVAILABLE', 'DeepSeek Harness is unavailable');
      requireNoPendingApproval(this.deepseek.summaries.get(id), '删除');
      return this.deepseek.deleteConversation(id);
    }
    if (id.startsWith('claude:')) {
      if (!this.claude) throw claudeUnavailable();
      requireNoPendingApproval(this.claude.summaries.get(id), '删除');
      return this.claude.deleteConversation(id);
    }
    if (!/^[a-zA-Z0-9_-]{8,80}$/.test(id) || id.startsWith('-')) throw invalid('Invalid conversation ID');
    const summary = this.summaries.get(id);
    if (!summary) throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    requireNoPendingApproval(summary, '删除');
    if (summary.runState === 'running' || summary.runState === 'cancelling') {
      throw new BridgeError(409, 'CONVERSATION_BUSY', '请先等待或停止正在运行的任务再删除');
    }
    const source = this.sessionSource.get(id);
    if (source === 'cli') {
      if (!this.agyBin) throw new BridgeError(503, 'AGENTAPI_UNAVAILABLE', 'agy CLI unavailable');
      try {
        await agentExec(this.agyBin, ['conversations', 'clean', '--yes', id], { env: agyEnvironment(), timeout: 20_000 });
      } catch (err) {
        const detail = String(err.stderr || err.stdout || err.message || '');
        const missingInCliDb = /\bconversation\b[^\n]*\bnot found\b/i.test(detail);
        if (!missingInCliDb) {
          throw new BridgeError(502, 'AGENTAPI_ERROR', redact(detail || 'Delete failed').slice(0, 300));
        }
      }
      if (this.cliBrainDir) {
        try {
          const root = realpathSync(this.cliBrainDir);
          const target = join(root, id);
          if (target.startsWith(`${root}${sep}`)) {
            rmSync(target, { recursive: true, force: true });
          }
        } catch (err) {
          if (err?.code !== 'ENOENT') {
            throw new BridgeError(502, 'AGENTAPI_ERROR', redact(err?.message || 'Failed to remove CLI brain directory').slice(0, 300));
          }
        }
      }
    } else {
      const relay = await this.callDesktopRelay('/delete-conversation', { conversationId: id });
      if (!relay.reachable) {
        throw new BridgeError(
          503,
          'AGENTAPI_UNAVAILABLE',
          '桌面端 Sidecar 中继（LAN Remote Agent Relay）未运行，无法删除桌面端会话。'
        );
      }
      if (!relay.ok) {
        throw new BridgeError(502, 'AGENTAPI_ERROR', relay.error || 'Delete failed');
      }
    }
    this.summaries.delete(id);
    this.tails.delete(id);
    this.baseState.delete(id);
    this.sessionSource.delete(id);
    this.archivedIds.delete(id);
    this.persistArchived();
    this.emit('conversation.deleted', { conversationId: id });
    return { ok: true, conversationId: id, deleted: true };
  }
  async archiveConversation(id) {
    if (typeof id !== 'string' || !id.trim()) throw invalid('Invalid conversation ID');
    if (id.startsWith('codex:')) {
      if (!this.codex) throw unavailable();
      const result = await this.codex.archiveConversation(id);
      this.archivedIds.add(id);
      this.persistArchived();
      return result;
    }
    if (id.startsWith('dsh:')) {
      if (!this.deepseek) throw new BridgeError(503, 'DEEPSEEK_UNAVAILABLE', 'DeepSeek Harness is unavailable');
      requireNoPendingApproval(this.deepseek.summaries.get(id), '归档');
      const result = this.deepseek.archiveConversation(id);
      this.archivedIds.add(id);
      this.persistArchived();
      return result;
    }
    if (id.startsWith('claude:')) {
      if (!this.claude) throw claudeUnavailable();
      requireNoPendingApproval(this.claude.summaries.get(id), '归档');
      const result = this.claude.archiveConversation(id);
      this.archivedIds.add(id);
      this.persistArchived();
      return result;
    }
    if (!/^[a-zA-Z0-9_-]{8,80}$/.test(id) || id.startsWith('-')) throw invalid('Invalid conversation ID');
    const summary = this.summaries.get(id);
    if (!summary) throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    requireNoPendingApproval(summary, '归档');
    if (summary.runState === 'running' || summary.runState === 'cancelling') {
      throw new BridgeError(409, 'CONVERSATION_BUSY', '请先等待或停止正在运行的任务再归档');
    }
    const source = this.sessionSource.get(id);
    let archivedOnDesktop = false;
    if (source !== 'cli') {
      const relay = await this.callDesktopRelay('/archive-conversation', { conversationId: id });
      if (relay.reachable && relay.ok) archivedOnDesktop = true;
    }
    this.archivedIds.add(id);
    this.persistArchived();
    this.summaries.delete(id);
    this.tails.delete(id);
    this.baseState.delete(id);
    this.emit('conversation.deleted', { conversationId: id, archived: true });
    return { ok: true, conversationId: id, archived: true, archivedOnDesktop };
  }
  async renameConversation(id, title) {
    if (typeof id !== 'string' || !id.trim()) throw invalid('Invalid conversation ID');
    const cleanTitle = typeof title === 'string' ? redact(title.replace(/\s+/g, ' ').trim()).slice(0, 120) : '';
    if (!cleanTitle) throw invalid('会话标题不能为空');
    if (id.startsWith('codex:')) {
      if (!this.codex) throw unavailable();
      return this.codex.renameConversation(id, cleanTitle);
    }
    if (id.startsWith('dsh:')) {
      if (!this.deepseek) throw new BridgeError(503, 'DEEPSEEK_UNAVAILABLE', 'DeepSeek Harness is unavailable');
      return this.deepseek.renameConversation(id, cleanTitle);
    }
    if (id.startsWith('claude:')) {
      if (!this.claude) throw claudeUnavailable();
      return this.claude.renameConversation(id, cleanTitle);
    }
    if (!/^[a-zA-Z0-9_-]{8,80}$/.test(id) || id.startsWith('-')) throw invalid('Invalid conversation ID');
    const summary = this.summaries.get(id);
    if (!summary) throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    const source = this.sessionSource.get(id);
    let syncedToDesktop = false;
    if (source !== 'cli') {
      const relay = await this.callDesktopRelay('/rename-conversation', { conversationId: id, title: cleanTitle });
      if (!relay.reachable) {
        throw new BridgeError(
          503,
          'AGENTAPI_UNAVAILABLE',
          '桌面端 Sidecar 中继（LAN Remote Agent Relay）未运行，无法同步重命名桌面端会话。'
        );
      }
      if (!relay.ok) {
        throw new BridgeError(502, 'AGENTAPI_ERROR', relay.error || 'Rename failed');
      }
      syncedToDesktop = true;
    }
    this.rememberMetadata(id, { title: cleanTitle });
    this.update(id, { title: cleanTitle });
    return { ok: true, conversationId: id, title: cleanTitle, syncedToDesktop };
  }
  async createConversation(prompt, title, options = {}) {
    const rawPrompt = typeof prompt === 'string' ? prompt.trim() : '';
    const rawImages = Array.isArray(options?.images) ? options.images : [];
    const validImages = rawImages
      .filter((p) => isLocalAbsPath(p) && imageExtRe.test(p))
      .slice(0, 6);
    if (!rawPrompt && !validImages.length) throw invalid('Expected a prompt');
    if (title !== undefined && typeof title !== 'string') throw invalid('Invalid title');
    const finalPrompt = validImages.length
      ? [
          rawPrompt,
          `[用户从手机上传了 ${validImages.length} 张图片，请使用 read_file 查看以下本地图片路径]\n${validImages.map((p) => `![用户上传图片](${p})`).join('\n')}`,
        ]
          .filter(Boolean)
          .join('\n\n')
      : rawPrompt;
    const fallbackTitle = !rawPrompt && validImages.length
      ? (validImages.length > 1 ? `[图片×${validImages.length}]` : '[图片]')
      : undefined;
    const effectiveTitle = (typeof title === 'string' && title.trim()) ? title : fallbackTitle;
    const previewInput = rawPrompt || fallbackTitle || '[图片]';
    const { provider = 'antigravity' } = options;
    if (!['antigravity', 'codex', 'deepseek', 'claude'].includes(provider)) throw invalid('Invalid provider');
    validateOptions(options);
    const model = typeof options.model === 'string' && options.model.trim() ? options.model.trim() : undefined;
    const target = typeof options.target === 'string' ? options.target : undefined;
    if (target && !['desktop', 'cli'].includes(target)) throw invalid('Invalid target');
    if (provider === 'codex') {
      if (!this.codex) throw unavailable();
      return this.codex.createConversation(finalPrompt, effectiveTitle, options);
    }
    if (provider === 'deepseek') {
      if (!this.deepseek) throw new BridgeError(503, 'DEEPSEEK_UNAVAILABLE', 'DeepSeek Harness is unavailable');
      return this.deepseek.createConversation(finalPrompt, effectiveTitle, options);
    }
    if (provider === 'claude') {
      if (!this.claude) throw claudeUnavailable();
      return this.claude.createConversation(finalPrompt, effectiveTitle, options);
    }
    if (this.exec === agentExec && !this.lsAddress) {
      if (target === 'desktop') {
        const relay = await this.callDesktopRelay('/new-conversation', {
          prompt: finalPrompt,
          ...(options.cwd ? { cwd: options.cwd } : {}),
          ...(effectiveTitle ? { title: effectiveTitle } : {}),
          ...(model ? { model } : {}),
        });
        if (relay.delivery === 'unknown') throw desktopCreationUnknown();
        if (!relay.reachable || relay.delivery === 'not_sent') {
          throw new BridgeError(
            503,
            'AGENTAPI_UNAVAILABLE',
            '桌面会话创建请求未发送。请检查 Antigravity 桌面端与 LAN Remote Agent Relay 后重试。'
          );
        }
        if (!relay.ok) throw desktopCreationUnknown();
        const id = createdConversationId(String(relay.data?.stdout || ''), relay.data?.conversationId);
        if (!id) throw desktopCreationUnknown();
        this.sessionSource.set(id, 'desktop');
        this.observe(
          { conversationId: id, conversationTitle: effectiveTitle, lastUserInput: previewInput, cwd: options.cwd },
          'running'
        );
        return { ok: true, conversationId: id, provider: 'antigravity', via: 'desktop-relay' };
      }
      if (this.agyBin) {
        return this.launchAgy(
          [
            '-p',
            finalPrompt,
            '--output-format',
            'stream-json',
            ...(model ? ['--model', model] : []),
          ],
          options.cwd,
          { title: effectiveTitle, prompt: previewInput }
        );
      }
    }
    const output = await this.agent([
      'new-conversation',
      ...(model ? [`--model=${model}`] : []),
      finalPrompt,
    ]);
    const id = createdConversationId(output);
    if (!id) throw desktopCreationUnknown();
    this.observe({ conversationId: id, conversationTitle: effectiveTitle, lastUserInput: previewInput }, 'running');
    return { ok: true, conversationId: id, output };
  }
}
