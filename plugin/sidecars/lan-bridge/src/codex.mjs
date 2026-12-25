import { execFile, spawn } from 'node:child_process';
import { promisify } from 'node:util';
import {
  accessSync, appendFileSync, closeSync, constants, lstatSync, openSync, readdirSync, readFileSync,
  readSync, statSync, watch,
} from 'node:fs';
import { homedir } from 'node:os';
import { basename, delimiter, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';
import { BridgeError, invalid, readJson, saveJson } from './auth.mjs';
import { openDesktopThread, projectSession } from './steer.mjs';
import { projectPathKey, listProjects, startInProject } from './codex-projects.mjs';
import { redact } from './approvals.mjs';

export function windowsCodexBins(root, arch = process.arch) {
  const target = arch === 'arm64' ? 'aarch64' : 'x86_64';
  const pkg = join(root, 'node_modules', '@openai', 'codex');
  const native = join('vendor', target + '-pc-windows-msvc', 'bin', 'codex.exe');
  return [join(root, 'codex.exe'), join(pkg, 'node_modules', '@openai', 'codex-win32-' + arch, native), join(pkg, native)];
}

export function findCodexBin({ codexBin } = {}) {
  const paths = (process.env.PATH ?? '').split(delimiter).filter(Boolean);
  const windows = process.platform === 'win32';
  const candidates = [
    codexBin,
    process.env.AGY_REMOTE_CODEX_BIN,
    ...paths.flatMap(dir => windows ? windowsCodexBins(dir) : [join(dir, 'codex')]),
    ...(process.platform === 'win32'
      ? [
          ...windowsCodexBins(join(process.env.APPDATA || join(homedir(), 'AppData', 'Roaming'), 'npm')),
          join(homedir(), '.codex', 'packages', 'app-server-daemon', 'current', 'bin', 'codex.exe'),
        ]
      : [
          '/opt/homebrew/bin/codex',
          '/usr/local/bin/codex',
          join(homedir(), '.codex/packages/app-server-daemon/current/bin/codex'),
        ]),
  ];
  for (const file of candidates) {
    if (!file || (windows && !/\.exe$/i.test(file))) continue;
    try {
      if (!statSync(file).isFile()) continue;
      if (process.platform !== 'win32') accessSync(file, constants.X_OK);
      return resolve(file);
    } catch { /* Try the next installation. */ }
  }
  return null;
}

function directory(path) {
  if (typeof path !== 'string' || !path.trim()) return false;
  try { return statSync(path).isDirectory(); } catch { return false; }
}

export function validateOptions({ sandbox = 'workspace-write', model, cwd }) {
  if (!['workspace-write', 'read-only'].includes(sandbox)) throw invalid('Invalid sandbox');
  if (model !== undefined && (typeof model !== 'string' || !/^[a-zA-Z0-9._:-]{1,80}$/.test(model)
      || model.startsWith('-'))) throw invalid('Invalid model');
  if (cwd !== undefined && !directory(cwd)) throw invalid('Invalid working directory');
}

export function unavailable(stderr = '') {
  return new BridgeError(503, 'CODEX_UNAVAILABLE', 'Codex unavailable', { stderr });
}

function parse(line) {
  try { return JSON.parse(line); } catch { return null; }
}

function discover(dir, files = []) {
  let entries;
  try {
    if (!lstatSync(dir).isDirectory()) return files;
    entries = readdirSync(dir, { withFileTypes: true });
  } catch { return files; }
  for (const entry of entries) {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) discover(path, files);
    else if (entry.isFile() && path.endsWith('.jsonl')) {
      try { files.push({ path, stat: lstatSync(path) }); } catch { /* Rotated. */ }
    }
  }
  return files;
}

// Keep byte offsets stable across split UTF-8 writes. Commit only complete lines.
function readLines(path, size, tail, consume) {
  if (size === tail.offset) return;
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const buffer = Buffer.allocUnsafe(Math.min(size - tail.offset, 65536));
    let partial = [];
    let position = tail.offset;
    while (position < size) {
      const n = readSync(fd, buffer, 0, Math.min(buffer.length, size - position), position);
      if (!n) break;
      const bytes = buffer.subarray(0, n);
      let start = 0;
      for (let end; (end = bytes.indexOf(10, start)) >= 0; start = end + 1) {
        const part = bytes.subarray(start, end);
        const line = partial.length ? Buffer.concat([...partial, part]) : part;
        partial = [];
        consume(parse(line.toString()), tail.offset);
        tail.offset = position + end + 1;
      }
      if (start < n) partial.push(Buffer.from(bytes.subarray(start)));
      position += n;
    }
  } finally { closeSync(fd); }
}

const execFileAsync = promisify(execFile);
const string = (value) => typeof value === 'string' ? value : '';
const firstLine = (text) => text.trim().split(/[\r\n\u2028\u2029]/, 1)[0].trimEnd();
const internalCollabPromptRe = /^(?:READ-ONLY\s+(?:TECHNICAL|ARCHITECTURE)\s+DISCUSSION|Perform a strict read-only code review|You are collaborating with Antigravity|Read docs\/[A-Z0-9_]+\.md\b)/i;
const workDirPrefixRe = /^\[工作目录:\s*((?:\/|[A-Za-z]:[\\/])[^\]\r\n]+)\]\s*/;
function extractWorkDirOverride(text) {
  if (typeof text !== 'string') return null;
  const m = workDirPrefixRe.exec(text.trimStart());
  return m ? m[1].trim() : null;
}
function stripWorkDirPrefix(text) {
  if (typeof text !== 'string') return '';
  return text.trimStart().replace(workDirPrefixRe, '').trimStart();
}

function extractImages(text) {
  if (!text.includes('](')) return [];
  const images = [];
  const seen = new Set();
  for (const [, uri] of text.matchAll(/!?\[[^\[\]\r\n]*\]\(([^)\r\n]+)\)/g)) {
    let path = uri.trim();
    if (path.startsWith('<') && path.endsWith('>')) path = path.slice(1, -1).trim();
    if (path.startsWith('file://')) {
      try { path = fileURLToPath(path); } catch { continue; }
    }
    const isLocalAbs = (path.startsWith('/') && !path.startsWith('//')) || /^[A-Za-z]:[\\/]/.test(path);
    if (!isLocalAbs || seen.has(path)) continue;
    const ext = /\.(png|jpe?g|webp|gif|heic)$/i.exec(path)?.[1].toLowerCase();
    if (!ext || path.includes('[REDACTED]') || redact(path) !== path) continue;
    seen.add(path);
    images.push({ path, mimeType: 'image/' + (ext === 'jpg' ? 'jpeg' : ext) });
  }
  return images;
}

function transcriptItem(item, conversationId, offset, timestamp) {
  if (!item) return;
  const base = {
    id: string(item.id) || 'cdx_' + offset, conversationId, toolName: null, toolStatus: null, timestamp,
  };
  switch (item.type) {
    case 'UserMessage':
    case 'AgentMessage': {
      const user = item.type === 'UserMessage';
      const types = user ? ['text', 'input_text'] : ['Text', 'text', 'output_text'];
      const content = Array.isArray(item.content) ? item.content : [];
      const rawText = content.filter((v) => types.includes(v?.type) && typeof v.text === 'string')
        .map((v) => v.text).join('\n');
      const text = redact(rawText);
      const images = extractImages(text);
      return { ...base, role: user ? 'user' : 'assistant', kind: 'text', text,
        ...(images.length ? { images } : {}) };
    }
    case 'CommandExecution': {
      const command = item.parsed_cmd?.[0]?.cmd || item.command;
      const cmd = Array.isArray(command) ? command.map(string).join(' ') : string(command);
      const text = firstLine(cmd.replace(/^\/bin\/(?:zsh|sh) -lc /, ''));
      return { ...base, role: 'tool', kind: 'tool_call', toolName: 'run_command',
        toolStatus: typeof item.status === 'string' ? item.status : null,
        text: '执行命令: ' + redact(text).slice(0, 120) };
    }
    case 'FileChange': {
      const names = Object.keys(item.changes ?? {}).map((path) => redact(basename(path)));
      return { ...base, role: 'tool', kind: 'tool_call', toolName: 'edit_file',
        toolStatus: 'completed', text: '已修改 ' + names.join(', ').slice(0, 120) };
    }
  }
}

function ingest(tail, row, offset, mtime, stops, onRateLimits) {
  const p = row?.payload;
  if (!p) return;
  if (row.type === 'session_meta') {
    const raw = p.id ?? p.session_id;
    if (typeof raw !== 'string' || !raw) return;
    tail.id = 'codex:' + raw;
    tail.sessionId = p.session_id;
    // A spawned agent can also have forked_from_id. Only its source identifies it as a child.
    tail.source = p.source && typeof p.source === 'object' && Object.hasOwn(p.source, 'subagent')
      ? 'subagent' : p.source;
    tail.originator = p.originator;
    if (typeof p.forked_from_id === 'string' && p.forked_from_id !== raw) {
      tail.forkedFrom = p.forked_from_id;
      // 新版 Codex 的分支可能只有父线程引用，第一条追问前没有本地消息。
      tail.branchNotice = {
        id: 'cdx_branch_' + raw, conversationId: tail.id, role: 'system', kind: 'text',
        text: '分支会话已创建。上下文由 Codex 继承，完整历史请查看原会话。',
        timestamp: mtime.toISOString(),
      };
    }
    if (typeof p.cwd === 'string' && p.cwd.trim()) tail.cwd = p.cwd;
  } else if (row.type === 'turn_context') {
    if (typeof p.cwd === 'string' && p.cwd.trim()) tail.cwd = p.cwd;
  } else if (row.type === 'response_item' && tail.id && p.type === 'message' && (p.role === 'user' || p.role === 'assistant')) {
    const content = Array.isArray(p.content) ? p.content : [];
    const rawText = content
      .filter((v) => typeof v?.text === 'string' && ['input_text', 'output_text', 'text', 'Text'].includes(v?.type))
      .map((v) => v.text)
      .join('\n');
    const text = redact(rawText).trim();
    if (text && !text.startsWith('# AGENTS.md') && !text.startsWith('<environment_context>')) {
      const date = new Date(string(row.timestamp) || mtime);
      const timestamp = Number.isFinite(date.getTime()) ? date.toISOString() : mtime.toISOString();
      const images = extractImages(text);
      tail.fallbackItems ??= [];
      if (p.role === 'user' && !tail.overrideCwd) {
        const override = extractWorkDirOverride(text);
        if (override) tail.overrideCwd = override;
      }
      tail.fallbackItems.push({
        id: 'cdx_ri_' + offset,
        conversationId: tail.id,
        role: p.role,
        kind: 'text',
        text,
        toolName: null,
        toolStatus: null,
        timestamp,
        ...(images.length ? { images } : {}),
      });
    }
  } else if (row.type === 'event_msg' && tail.id) {
    if (p.type === 'token_count' && p.rate_limits && typeof p.rate_limits === 'object') {
      const date = new Date(string(row.timestamp) || mtime);
      const ts = Number.isFinite(date.getTime()) ? date.toISOString() : mtime.toISOString();
      onRateLimits?.(ts, p.rate_limits);
    }
    switch (p.type) {
      case 'task_started':
        tail.finalAnswer = undefined;
        tail.turnId = p.turn_id;
        tail.state = 'running';
        break;
      case 'task_complete':
      case 'turn_aborted': {
        const completedId = p.turn_id || tail.turnId;
        if (p.type === 'task_complete' && completedId && tail.finalAnswer?.turn === completedId) {
          tail.finalAnswer.item.forkTurnId = completedId;
          tail.completedAnswer = tail.finalAnswer.item;
        }
        tail.finalAnswer = undefined;
        tail.turnId = undefined;
        tail.state = 'idle';
        const aborted = p.type === 'turn_aborted';
        const date = new Date(string(row.timestamp) || mtime);
        stops.push({
          terminationReason: aborted ? 'aborted' : 'completed',
          error: aborted ? redact(string(p.reason) || 'Turn aborted') : null,
          summary: redact(string(p.last_agent_message) || tail.lastText || '').slice(0, 240),
          offset,
          timestampMs: Number.isFinite(date.getTime()) ? date.getTime() : mtime.getTime(),
        });
        break;
      }
      case 'error': {
        if (typeof p.message === 'string' && p.message.trim()) {
          const date = new Date(string(row.timestamp) || mtime);
          const timestamp = Number.isFinite(date.getTime()) ? date.toISOString() : mtime.toISOString();
          tail.items.push({
            id: 'cdx_err_' + offset,
            conversationId: tail.id,
            role: 'system',
            kind: 'error',
            text: redact(p.message.trim()).slice(0, 600),
            toolName: null,
            toolStatus: null,
            timestamp,
          });
        }
        break;
      }
      case 'item_completed': {
        const date = new Date(string(row.timestamp) || mtime);
        const timestamp = Number.isFinite(date.getTime()) ? date.toISOString() : mtime.toISOString();
        const item = transcriptItem(p.item, tail.id, offset, timestamp);
        if (!item) return;
        const turn = p.turn_id || tail.turnId;
        if (turn && item.role !== 'user') item.codexTurnId = turn;
        if (item.role === 'assistant' && p.item.phase !== 'commentary') {
          tail.finalAnswer = { item, turn };
        }
        tail.items.push(item);
        if (item.role === 'user') {
          if (!tail.overrideCwd) {
            const override = extractWorkDirOverride(item.text);
            if (override) tail.overrideCwd = override;
          }
          tail.firstUser ??= firstLine(stripWorkDirPrefix(item.text)) || firstLine(item.text);
        }
        if (item.kind === 'text') tail.lastText = item.text;
        break;
      }
    }
  }
}

function parseSafeState(dir) {
  try { return readJson(join(dir, '.codex-global-state.json'), {}) ?? {}; }
  catch { return {}; }
}

export function* forkAtAnswer(threadId, lastTurnId) {
  const { thread } = yield { method: 'thread/fork', params: { threadId, lastTurnId, excludeTurns: true } };
  if (!thread?.id || thread.id === threadId || !/^[a-zA-Z0-9_-]{8,80}$/.test(thread.id))
    throw invalid('未确认新分支，请刷新列表');
  const { data } = yield { method: 'thread/turns/list', params: {
    threadId: thread.id, limit: 1, itemsView: 'notLoaded',
  } };
  if (data?.[0]?.id !== lastTurnId)
    throw invalid('分支已创建，但无法确认最后一轮，请在桌面检查后再发送');
  return thread.id;
}

// Never resume a thread just to inspect it. A saved inProgress turn alone may
// belong to a previous daemon, so check the live thread status first.
function* desktopTurns(ids, single) {
  const states = new Map();
  let loaded;
  if (!single) {
    loaded = new Set();
    let cursor;
    const seen = new Set();
    do {
      const page = yield { method: 'thread/loaded/list', params: { cursor } };
      if (!Array.isArray(page?.data)) throw invalid('无法读取桌面线程列表');
      for (const raw of page.data) loaded.add(raw);
      cursor = page.nextCursor;
      if (cursor && seen.has(cursor)) throw invalid('线程分页异常');
      seen.add(cursor);
    } while (cursor);
  }
  for (const id of ids) {
    const threadId = id.slice(6);
    if (loaded && !loaded.has(threadId)) {
      states.set(id, null);
      continue;
    }
    const { thread } = yield { method: 'thread/read', params: { threadId, includeTurns: false } };
    if (thread?.id !== threadId) continue;
    if (['idle', 'notLoaded'].includes(thread.status?.type)) states.set(id, null);
    if (thread.status?.type !== 'active') continue;
    const { data } = yield { method: 'thread/turns/list', params: { threadId, limit: 1, itemsView: 'notLoaded' } };
    const turn = data?.[0];
    if (turn?.status === 'inProgress' && turn.id) states.set(id, turn.id);
  }
  return states;
}

function desktopBusy() {
  return new BridgeError(409, 'CONVERSATION_BUSY', '此会话仍在执行，消息未发送。请使用引导或等待任务完成。');
}

export class Codex {
  constructor(options) {
    this.dir = resolve(options.codexDir ?? process.env.CODEX_HOME ?? join(homedir(), '.codex'));
    this.sessions = join(this.dir, 'sessions');
    this.bin = findCodexBin(options);
    this.defaultCwd = options.defaultCwd;
    this.maxSessions = options.maxSessions ?? 40;
    this.staleRunningMs = options.staleRunningMs ?? 300000;
    this.notifyFreshMs = options.notifyFreshMs ?? 120000;
    this.startTimeoutMs = options.startTimeoutMs ?? 12000;
    this.emit = options.emit;
    this.initialScan = true;
    this.titles = new Map();
    this.tails = new Map();
    this.evictedOffsets = new Map();
    this.summaries = new Map();
    this.transcripts = new Map();
    this.desktopIds = new Set();
    this.localArchives = options.archivedIds;
    this.indexOnly = new Set();
    this.folderFile = options.dataDir && join(options.dataDir, 'codex-folder-threads.json');
    this.folderIds = new Set(this.folderFile ? readJson(this.folderFile, []) : []);
    this.opening = new Set();
    this.rateLimits = new Map();
    this.collabLogDir =
      options.collabLogDir !== undefined
        ? options.collabLogDir
        : (options.codexDir === undefined
            ? join(homedir(), '.gemini', 'antigravity', 'plugin_data', 'codex-collab', 'logs')
            : null);
    this.collabLogSeen = new Set();
    this.collabIds = new Set();
    this.activeRuns = new Map();
    this.children = new Set();
  }

  readCollabIds() {
    if (!this.collabLogDir) return;
    let entries;
    try {
      entries = readdirSync(this.collabLogDir, { withFileTypes: true });
    } catch {
      return;
    }
    const buf = Buffer.allocUnsafe(8192);
    for (const entry of entries) {
      if (!entry.isFile() || !entry.name.endsWith('.log') || this.collabLogSeen.has(entry.name)) continue;
      const fullPath = join(this.collabLogDir, entry.name);
      try {
        const fd = openSync(fullPath, constants.O_RDONLY | constants.O_NOFOLLOW);
        let head = '';
        try {
          const n = readSync(fd, buf, 0, buf.length, 0);
          head = buf.toString('utf8', 0, n);
        } finally {
          closeSync(fd);
        }
        const m = head.match(/"thread_id"\s*:\s*"([a-zA-Z0-9_-]{8,80})"/);
        if (m) {
          this.collabIds.add(m[1]);
          this.collabLogSeen.add(entry.name);
        } else if (head.length >= 2048) {
          // Only mark seen once enough bytes have been written; active logs may emit thread.started after a couple seconds.
          this.collabLogSeen.add(entry.name);
        }
      } catch { /* Ignore rotated or unreadable logs. */ }
    }
  }

  recordRateLimits(timestamp, rl) {
    const limitId = string(rl.limit_id) || 'codex';
    const prev = this.rateLimits.get(limitId);
    if (!prev || timestamp >= prev.timestamp) {
      this.rateLimits.set(limitId, { timestamp, rateLimits: rl });
    }
  }

  getQuotaGroups() {
    const groups = [];
    for (const [limitId, entry] of this.rateLimits.entries()) {
      const rl = entry.rateLimits;
      const plan = string(rl.plan_type);
      const baseName = string(rl.limit_name) || (limitId === 'codex' ? 'Codex' : `Codex (${limitId})`);
      const name = plan ? `${baseName} (${plan.charAt(0).toUpperCase() + plan.slice(1)})` : baseName;
      const buckets = [];
      const addWindow = (slot, key) => {
        if (!slot || typeof slot !== 'object' || typeof slot.used_percent !== 'number') return;
        const used = Math.max(0, Math.min(100, slot.used_percent));
        const remFrac = Math.max(0, Math.min(1, (100 - used) / 100));
        const remPct = Math.round(remFrac * 100);
        const mins = typeof slot.window_minutes === 'number' ? slot.window_minutes : 0;
        const win = mins === 300 ? '5h' : mins === 10080 ? 'weekly' : (mins >= 60 ? `${Math.round(mins / 60)}h` : key);
        const resetIso = typeof slot.resets_at === 'number' ? new Date(slot.resets_at * 1000).toISOString() : null;
        const winLabel = win === '5h' ? 'Five Hour Limit Remaining' : win === 'weekly' ? 'Weekly Limit Remaining' : `${win} Limit Remaining`;
        let desc = `已使用 ${Math.round(used)}%`;
        if (resetIso) {
          const d = new Date(resetIso);
          const pad = (n) => String(n).padStart(2, '0');
          desc += `，将于 ${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())} 刷新`;
        }
        buckets.push({
          id: `codex-${limitId}-${key}`,
          name: winLabel,
          window: win,
          remainingFraction: remFrac,
          remainingPercent: remPct,
          resetTime: resetIso,
          description: desc,
        });
      };
      addWindow(rl.primary, 'primary');
      addWindow(rl.secondary, 'secondary');
      if (!buckets.length) continue;
      const d = new Date(entry.timestamp);
      const pad = (n) => String(n).padStart(2, '0');
      const updatedLabel = Number.isFinite(d.getTime())
        ? `最近一次 Codex 会话上报于 ${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`
        : null;
      groups.push({ name, description: updatedLabel, buckets });
    }
    return groups;
  }

  start() {
    const changed = () => {
      this.debounce ??= setTimeout(() => {
        this.debounce = null;
        this.scan();
      }, 50);
    };
    try {
      this.watcher = watch(this.sessions, { recursive: true }, changed);
      this.watcher.on('error', () => this.watcher.close());
    } catch { /* Polling handles missing directories and platforms without recursive watch. */ }
    this.poll = setInterval(() => this.scan(), 1500).unref();
  }

  close() {
    this.closed = true;
    clearInterval(this.poll);
    clearTimeout(this.debounce);
    this.watcher?.close();
    for (const child of this.children) child.kill('SIGTERM');
  }

  readIndex() {
    const path = join(this.dir, 'session_index.jsonl');
    try {
      const st = lstatSync(path);
      if (!st.isFile()) return;
      const version = [st.ino, st.size, st.mtimeMs].join(':');
      if (version === this.indexVersion) return;
      const titles = new Map();
      for (const line of readFileSync(path, 'utf8').split('\n')) {
        const row = parse(line);
        if (row?.id && typeof row.thread_name === 'string') titles.set(row.id, redact(row.thread_name));
      }
      this.titles = titles;
      this.indexVersion = version;
    } catch (err) {
      if (err.code === 'ENOENT') {
        this.titles.clear();
        this.indexVersion = undefined;
      }
    }
  }

  setPending(id, count) {
    if (!this.summaries.has(id)) return;
    const prev = this.summaries.get(id);
    this.update(id, {
      pendingApprovalCount: count,
      runState: count > 0 ? 'waiting_approval' : this.activeRuns.has(id) ? 'running' : prev.runState === 'waiting_approval' ? 'running' : prev.runState,
    });
  }

  observe(hook, runState, preview) {
    const id = hook.conversationId;
    if (!id || !id.startsWith('codex:')) return;
    const prev = this.summaries.get(id);
    return this.update(id, {
      runState,
      updatedAt: new Date().toISOString(),
      title: hook.conversationTitle || prev?.title || redact(firstLine(string(hook.lastUserInput))).slice(0, 60) || id.slice(6),
      projectPath: hook.cwd || prev?.projectPath || '',
      ...(preview ? { lastMessagePreview: redact(preview).slice(0, 240) } : {}),
    });
  }

  update(id, patch) {
    const prev = this.summaries.get(id);
    const summary = {
      id, provider: 'codex', pendingApprovalCount: 0, projectPath: '', lastMessagePreview: '',
      runState: 'idle', updatedAt: new Date().toISOString(), ...prev, ...patch,
    };
    summary.codexDesktop = this.desktopIds.has(id);
    const assignment = this.threadProjects?.get(id.slice(6));
    if (assignment) Object.assign(summary, assignment);
    else if (this.projectRows && summary.desktopProjectId === undefined)
      Object.assign(summary, desktopGroup(this.projectRows, id.slice(6), summary.projectPath || ''));
    if (summary.pendingApprovalCount > 0) summary.runState = 'waiting_approval';
    this.summaries.set(id, summary);
    if (JSON.stringify(prev) !== JSON.stringify(summary)) this.emit('conversation.updated', summary);
    return summary;
  }

  forget(id, excludedPath) {
    if (!id || this.activeRuns.has(id)) return;
    for (const [p, t] of this.tails) {
      if (p !== excludedPath && t.id === id && !t.filtered) return;
    }
    this.summaries.delete(id);
    this.transcripts.delete(id);
  }

  mergedItemsForId(id) {
    const matching = [];
    for (const t of this.tails.values()) {
      if (t.id !== id || t.filtered) continue;
      if (t.branchNotice) matching.push({mtimeMs: 0, list: [t.branchNotice]});
      const list = t.items.length ? t.items : (t.fallbackItems ?? []);
      if (list.length) matching.push({ mtimeMs: t.mtimeMs ?? 0, list });
    }
    matching.sort((a, b) => a.mtimeMs - b.mtimeMs);
    const seen = new Set();
    const merged = [];
    for (const { list } of matching) {
      for (const item of list) {
        if (seen.has(item.id)) continue;
        seen.add(item.id);
        merged.push(item);
      }
    }
    return merged;
  }

  refreshProjects() {
    if (this.refreshing) return this.refreshing;
    if (Date.now() < (this.nextProjectCheck ?? 0)) return;
    this.nextProjectCheck = Date.now() + 30000;
    this.refreshing = this.loadProjects().finally(() => { this.refreshing = null; });
    return this.refreshing;
  }

  async loadProjects() {
    const db = join(this.dir, 'state_5.sqlite');
    try {
      accessSync(db);
      const roots = JSON.parse(await readProjectRows(db, `
        SELECT p.id,p.name,r.path FROM projects p JOIN project_roots r ON p.id=r.project_id
        ORDER BY length(r.path) DESC,r.position,p.position,p.id`) || '[]');
      const sql = `SELECT t.id AS thread,t.cwd,t.source,t.archived,p.id,p.name,
        substr(t.name,1,240) AS label,substr(t.title,1,240) AS title,t.updated_at AS updated
        FROM threads t LEFT JOIN projects p ON t.project_id=p.id
        WHERE t.source IN ('vscode','cli','exec')`;
      const rows = JSON.parse(await readProjectRows(db, sql).catch(error => {
        if (!error.message.includes('no such column: t.name')) throw error;
        return readProjectRows(db, sql.replace('substr(t.name,1,240)', 'NULL'));
      }) || '[]');
      if (this.closed) return;
      const state = parseSafeState(this.dir);
      const ungrouped = new Set([...this.folderIds, ...(state['projectless-thread-ids'] ?? [])]);
      const legacy = state['app-server-project-id-by-legacy-project-id-by-host']?.['local:' + this.dir];
      this.projectRows = roots;
      this.threadProjects = new Map();
      this.archivedThreads = new Set();
      const previous = this.indexOnly;
      this.indexOnly = new Set();
      const live = new Set([...this.tails.values()].filter(t => !t.filtered).map(t => t.id));
      for (const row of rows) {
        const raw = row.thread;
        const id = 'codex:' + raw;
        if (row.archived || this.localArchives?.has(id)) {
          this.archivedThreads.add(raw);
          if (!this.activeRuns.has(id) && this.summaries.delete(id)) {
            this.transcripts.delete(id);
            this.emit('conversation.deleted', { conversationId: id, archived: true });
          }
          continue;
        }
        const old = state['thread-project-assignments']?.[raw]?.projectId;
        const assigned = row.id ? row : roots.find(r => r.id === (legacy?.[old] ?? old));
        const group = assigned ? { desktopProjectId: assigned.id, desktopProjectName: assigned.name }
          : desktopGroup(roots, raw, ungrouped.has(raw) ? '' : row.cwd || '');
        this.threadProjects.set(raw, group);
        // Migrated desktop threads can exist without a rollout file.
        if (row.source !== 'vscode' || live.has(id) || this.activeRuns.has(id) ||
            this.collabIds.has(raw) || (this.titles.get(raw) || row.label) === 'Guardian review' ||
            internalCollabPromptRe.test(row.title || '')) continue;
        this.indexOnly.add(id);
        this.desktopIds.add(id);
        const preview = redact(row.title || '');
        this.update(id, {
          title: this.titles.get(raw) || redact(row.label || '') || firstLine(preview).slice(0, 80) || raw,
          projectPath: row.cwd || '', lastMessagePreview: preview,
          updatedAt: new Date(row.updated * 1000).toISOString(),
        });
      }
      for (const id of previous) {
        if (!this.indexOnly.has(id) && !live.has(id) && !this.activeRuns.has(id) && this.summaries.delete(id)) {
          this.transcripts.delete(id);
          this.emit('conversation.deleted', { conversationId: id });
        }
      }
      for (const id of this.summaries.keys()) this.update(id, {});
    } catch { /* 旧版数据库或无 sqlite3 时保留目录分组 */ }
  }

  async loadHistory(id) {
    const raw = id.slice(6);
    if (!this.indexOnly.has(id) || !/^[a-zA-Z0-9_-]{8,80}$/.test(raw)) return;
    const db = join(this.dir, 'thread_history_1.sqlite');
    try {
      accessSync(db);
      const sql = (extra = '') => `SELECT rollout_ordinal AS n,created_at_ms AS ms,item_json AS item${extra}
        FROM thread_items WHERE thread_id='${raw}' AND item_type IN ('userMessage','agentMessage')
        ORDER BY rollout_ordinal`;
      const qualified = sql(`, thread_items.turn_id AS turnId,
        (SELECT t.turn_id FROM thread_turns t WHERE t.thread_id=thread_items.thread_id
          AND t.turn_id=thread_items.turn_id AND t.status='completed'
          AND t.final_agent_item_id=thread_items.item_id) AS forkTurnId`);
      const rows = JSON.parse(await readProjectRows(db, qualified).catch(() => readProjectRows(db, sql())) || '[]');
      if (!this.indexOnly.has(id) || !this.summaries.has(id)) return;
      const items = [];
      for (const row of rows) {
        const item = parse(row.item);
        if (!item) continue;
        const user = item.type === 'userMessage';
        const text = redact(user ? (item.content ?? []).map(c => string(c.text)).join('\n') : string(item.text)).trim();
        if (!text) continue;
        items.push({ id: 'cdx_history_' + row.n, conversationId: id, role: user ? 'user' : 'assistant',
          ...(!user && row.turnId ? { codexTurnId: row.turnId } : {}),
          ...(!user && row.forkTurnId ? { forkTurnId: row.forkTurnId } : {}),
          kind: 'text', text, timestamp: new Date(row.ms).toISOString() });
      }
      this.transcripts.set(id, items);
    } catch { /* 保留已有正文，兼容没有历史库的旧版桌面 */ }
  }

  scan() {
    this.readIndex();
    this.readCollabIds();
    const files = discover(this.sessions).sort((a, b) => b.stat.mtimeMs - a.stat.mtimeMs)
      .slice(0, this.maxSessions);
    const paths = new Set(files.map((f) => f.path));
    for (const [path, tail] of this.tails) {
      if (!paths.has(path)) {
        this.evictedOffsets.set(path, tail.offset);
        this.tails.delete(path);
        this.forget(tail.id, path);
      }
    }
    for (const { path, stat } of files) {
      try { this.readRollout(path, stat); } catch (err) {
        if (!err.code) throw err;
      }
    }
    this.initialScan = false;
    void this.refreshProjects();
  }

  readRollout(path, st) {
    let tail = this.tails.get(path);
    const isInitialFileLoad = !tail || tail.ino !== st.ino || tail.offset > st.size;
    let minStopOffset = 0;
    if (isInitialFileLoad) {
      if (tail) this.forget(tail.id, path);
      if (this.evictedOffsets.has(path)) {
        minStopOffset = this.evictedOffsets.get(path);
        this.evictedOffsets.delete(path);
      }
      tail = { ino: st.ino, offset: 0, mtimeMs: st.mtimeMs, filtered: false, items: [] };
      this.tails.set(path, tail);
    }
    tail.mtimeMs = st.mtimeMs;
    const before = tail.items.length;
    const stops = [];
    readLines(path, st.size, tail, (row, offset) =>
      ingest(tail, row, offset, st.mtime, stops, (ts, rl) => this.recordRateLimits(ts, rl))
    );
    const { id, sessionId, source, originator, firstUser } = tail;
    const effectiveItems = tail.items.length ? tail.items : (tail.fallbackItems ?? []);
    const lastText = tail.lastText ?? effectiveItems.findLast((i) => i.kind === 'text')?.text;
    const effectiveFirstUser = firstUser ?? firstLine(effectiveItems.find((i) => i.role === 'user')?.text ?? '');
    if (!id) return;
    const raw = id.slice(6);
    const title = this.titles.get(raw);
    const prev = this.summaries.get(id);
    const isDesktop = originator === 'Codex Desktop' || source === 'vscode';
    if (this.initialScan && !(isDesktop && tail.turnId && this.hasDaemonSocket()) && tail.state === 'running' && !this.activeRuns.has(id)
        && Date.now() - st.mtimeMs > this.staleRunningMs) tail.state = 'idle';
    const isInternalCollab =
      this.collabIds.has(raw) ||
      (originator === 'codex_exec' &&
        !this.activeRuns.has(id) &&
        internalCollabPromptRe.test(effectiveFirstUser));
    if (this.localArchives?.has(id) || this.archivedThreads?.has(raw) || source === 'subagent' || title === 'Guardian review' || isInternalCollab ||
        (sessionId && raw !== sessionId && firstUser === undefined) ||
        (lastText === undefined && !prev && !tail.forkedFrom)) {
      tail.filtered = true;
      if (source === 'subagent' || title === 'Guardian review' || isInternalCollab) tail.items.length = 0;
      this.forget(id, path);
      return;
    }
    if (this.indexOnly.delete(id)) this.transcripts.delete(id);
    tail.filtered = false;
    if (isDesktop) this.desktopIds.add(id);
    // Only new lifecycle records can override a state set by spawn/close.
    const lifecycleChanged = tail.state !== undefined;
    const state = prev?.runState === 'cancelling' && tail.state !== 'idle'
      ? 'cancelling' : tail.state ?? prev?.runState ?? 'idle';
    tail.state = undefined;
    const hadTranscript = this.transcripts.has(id);
    const added = tail.items.slice(hadTranscript ? before : 0);
    // Answer and completion can arrive in separate filesystem notifications.
    if (tail.completedAnswer && !added.includes(tail.completedAnswer)) added.unshift(tail.completedAnswer);
    tail.completedAnswer = undefined;
    const merged = this.mergedItemsForId(id);
    if (merged.length || !hadTranscript) this.transcripts.set(id, merged);
    const mtimeIso = st.mtime.toISOString();
    const nextUpdatedAt = !prev
      ? mtimeIso
      : (added.length || lifecycleChanged)
        ? (mtimeIso > prev.updatedAt ? mtimeIso : prev.updatedAt)
        : prev.updatedAt;
    const latestMergedText = merged.findLast((i) => i.kind === 'text')?.text ?? lastText;
    const cleanTitle = title ? (stripWorkDirPrefix(title) || title) : undefined;
    const cleanFirstUser = effectiveFirstUser ? (stripWorkDirPrefix(effectiveFirstUser) || effectiveFirstUser) : undefined;
    const summary = this.update(id, {
      title: cleanTitle || prev?.title || (tail.forkedFrom ? '分支 · ' + (this.titles.get(tail.forkedFrom) || cleanFirstUser || 'Codex') : '') || cleanFirstUser || firstLine(latestMergedText ?? '') || id,
      codexTurnId: isDesktop || this.desktopIds.has(id)
        ? (lifecycleChanged || !prev ? tail.turnId : prev.codexTurnId) : undefined,
      projectPath: tail.overrideCwd || tail.cwd || prev?.projectPath || '',
      lastMessagePreview: latestMergedText?.slice(0, 240) ?? prev?.lastMessagePreview ?? '',
      runState: state,
      updatedAt: nextUpdatedAt,
    });
    if (added.length) this.emit('transcript.delta', { conversationId: id, items: added });
    if (!this.initialScan && stops.length) {
      const freshCutoff = Date.now() - this.notifyFreshMs;
      const eligible = stops.filter(({ offset: stopOffset, timestampMs }) => {
        if (stopOffset < minStopOffset) return false;
        // On first read of an untracked file, ignore historical stops older than notifyFreshMs
        // unless this bridge explicitly launched the run.
        if (isInitialFileLoad && !this.activeRuns.has(id) && this.closingRunId !== id && timestampMs < freshCutoff)
          return false;
        return true;
      });
      const toEmit = isInitialFileLoad ? eligible.slice(-1) : eligible;
      for (const { offset: _stopOffset, timestampMs: _ts, ...stop } of toEmit) {
        this.emit('task.stopped', { conversationId: id, title: summary.title, ...stop });
      }
    }
  }

  hasDaemonSocket(platform = process.platform) {
    try {
      // Windows AF_UNIX 端点可被原生 CLI 使用，但 Node stat 可能返回 EACCES。
      if (platform === 'win32') return readdirSync(join(this.dir, 'app-server-control')).includes('app-server-control.sock');
      return statSync(join(this.dir, 'app-server-control', 'app-server-control.sock')).isSocket();
    } catch {
      return false;
    }
  }

  refreshDesktopTurns() {
    if (this.turnRefresh) return this.turnRefresh;
    if (this.closed || Date.now() < (this.nextTurnCheck ?? 0) || !this.hasDaemonSocket()) return;
    this.nextTurnCheck = Date.now() + 15000;
    this.turnRefresh = this.syncDesktopTurns().finally(() => { this.turnRefresh = null; });
    return this.turnRefresh;
  }

  async syncDesktopTurns(single) {
    const before = new Map();
    for (const id of single ? [single] : this.desktopIds) {
      const row = this.summaries.get(id);
      if (row && !this.activeRuns.has(id) && row.runState !== 'cancelling') before.set(id, row);
    }
    if (!before.size || this.closed) return;
    let states;
    try {
      states = await this.runProjectSession(desktopTurns(before.keys(), single), 5000);
    } catch { return; } // Old or offline daemon: keep the last known state.
    if (this.closed) return;
    for (const [id, turn] of states) {
      const row = this.summaries.get(id), prior = before.get(id);
      if (!row || this.activeRuns.has(id) || row.runState !== prior.runState ||
          row.codexTurnId !== prior.codexTurnId || row.updatedAt !== prior.updatedAt) continue;
      if (turn) this.update(id, { runState: 'running', codexTurnId: turn });
      else if (row.codexTurnId || (single && row.runState === 'running')) this.update(id, { runState: 'idle', codexTurnId: undefined });
    }
  }

  runProjectSession(steps, timeoutMs) {
    if (this.closed || !this.hasDaemonSocket()) throw unavailable();
    return projectSession(join(this.dir, 'app-server-control', 'app-server-control.sock'),
      process.platform === 'win32' ? this.bin : undefined, steps, timeoutMs);
  }

  listDesktopProjects() {
    return this.runProjectSession(listProjects());
  }

  async startDesktopProject(prompt, title, cwd, choice, model) {
    // 与桌面续聊共用模型白名单和 Fast 校验，桌面服务负责默认权限。
    modelArgs(this.dir, model, true);
    const [, slug, effort] = model?.startsWith('cx:') ? model.split(':') : [null, model];
    const { thread, project, turn } = await this.runProjectSession(
      startInProject({ cwd, choice, prompt, model: slug, effort }));
    const id = 'codex:' + thread.id;
    this.desktopIds.add(id);
    if (choice === 'folder') {
      this.folderIds.add(thread.id);
      if (this.folderFile) {
        try { saveJson(this.folderFile, [...this.folderIds]); } catch { /* 会话已创建 */ }
      }
    }
    const running = turn.status === 'inProgress';
    this.update(id, {
      title: redact(title || firstLine(prompt)), projectPath: cwd,
      desktopProjectId: project?.id ?? '', desktopProjectName: project?.name ?? '最近',
      lastMessagePreview: redact(prompt).slice(0, 240), updatedAt: new Date().toISOString(),
      ...(this.summaries.has(id) ? {} : { runState: running ? 'running' : 'idle', codexTurnId: running ? turn.id : undefined }),
    });
    return { ok: true, conversationId: id, provider: 'codex' };
  }

  createConversation(prompt, title, { cwd, model, sandbox = 'workspace-write', target, codexProject } = {}) {
    if (codexProject !== undefined && (!cwd || target !== 'desktop' || typeof codexProject !== 'string'))
      throw invalid('桌面项目需要指定工作目录');
    const work = resolve(cwd ?? (directory(this.defaultCwd) ? this.defaultCwd : homedir()));
    if (target === 'desktop' && !this.hasDaemonSocket())
      throw new BridgeError(503, 'CODEX_DESKTOP_UNAVAILABLE', '无法连接此电脑的 Codex 桌面服务；未切换为 CLI，请检查桌面服务或明确选择 CLI 新建会话');
    if (target === 'desktop') {
      if (cwd) return this.startDesktopProject(prompt, title, work, codexProject ?? 'auto', model);
      const args = [
        'exec', '--remote', 'unix://', '--json', '--color', 'never',
        ...modelArgs(this.dir, model, true), '-',
      ];
      return this.launch(args, work, prompt, {
        title: redact(title || firstLine(prompt)),
        markDesktop: true,
      });
    }
    const args = ['exec', '--json', '--color', 'never', '-s', sandbox, '--skip-git-repo-check',
      '-C', work, ...modelArgs(this.dir, model), '-'];
    return this.launch(args, work, prompt, { title: redact(title || firstLine(prompt)) });
  }

  async openDesktopSession(id, action, turnId) {
    const targeted = action === 'forkAt';
    if (targeted ? typeof turnId !== 'string' || !/^[a-zA-Z0-9_-]{1,128}$/.test(turnId) : turnId !== undefined)
      throw invalid('无效的分支轮次');
    if (!['resume', 'fork', 'forkAt'].includes(action) || !/^codex:[a-zA-Z0-9_][a-zA-Z0-9_-]{7,79}$/.test(id))
      throw invalid('无效的桌面会话请求');
    const source = this.summaries.get(id);
    if (!source || !this.desktopIds.has(id)) throw invalid('仅支持现有 Codex 桌面会话');
    if (this.closed || !this.hasDaemonSocket()) throw unavailable('无法连接 Codex 桌面服务');
    if (this.opening.has(id)) throw new BridgeError(409, 'CONVERSATION_BUSY', '正在打开会话');
    this.opening.add(id);
    try {
      if (targeted) {
        if (!this.transcripts.has(id)) await this.loadHistory(id);
        if (!this.transcripts.get(id)?.some(item => item.role === 'assistant' && item.forkTurnId === turnId))
          throw invalid('未找到这条已完成的回答，请刷新会话');
      }
      const raw = targeted ? await this.runProjectSession(forkAtAnswer(id.slice(6), turnId))
        : await openDesktopThread(join(this.dir, 'app-server-control', 'app-server-control.sock'),
        id.slice(6), action === 'fork', process.platform === 'win32' ? this.bin : undefined);
      if (action === 'resume') return this.summaries.get(id) ?? source;
      const key = 'codex:' + raw;
      this.desktopIds.add(key);
      return this.update(key, {
        title: '分支 · ' + source.title, projectPath: source.projectPath, updatedAt: new Date().toISOString(),
      });
    } finally {
      this.opening.delete(id);
    }
  }

  async sendMessage(id, text, model) {
    const raw = id.slice(6);
    if (!/^[a-zA-Z0-9_-]{8,80}$/.test(raw) || raw.startsWith('-')) throw invalid('Invalid session ID');
    if (model !== undefined && model !== null && model !== '') {
      if (typeof model !== 'string' || !/^[a-zA-Z0-9._:/-]{1,80}$/.test(model) || model.startsWith('-'))
        throw invalid('Invalid model');
    }
    const session = this.summaries.get(id);
    if (!session) throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    if (this.activeRuns.has(id)) throw new BridgeError(409, 'CONVERSATION_BUSY', 'Conversation is busy');
    const cwd = directory(session.projectPath) ? session.projectPath : homedir();
    // 同一守护进程可复用线程，其他桌面进程独占时由用户决定是否分支。
    if (this.desktopIds.has(id) && !this.hasDaemonSocket())
      throw new BridgeError(503, 'CODEX_DESKTOP_UNAVAILABLE', '无法连接此电脑的 Codex 桌面服务，消息未发送；请检查桌面服务连接');
    if (this.desktopIds.has(id) && this.bin && !this.closed) {
      await this.syncDesktopTurns(id);
      const current = this.summaries.get(id);
      if (this.closed || !current || !this.desktopIds.has(id)) throw unavailable();
      if (this.activeRuns.has(id) || current.runState !== 'idle' || current.codexTurnId) throw desktopBusy();
      const remoteArgs = [
        'exec', '--remote', 'unix://', '--json', '--color', 'never',
        ...modelArgs(this.dir, model, true), 'resume', raw, '-',
      ];
      return this.launch(remoteArgs, cwd, text, { id });
    }
    const args = ['exec', 'resume', '--all', '--json', '--skip-git-repo-check', ...modelArgs(this.dir, model), raw, '-'];
    return this.launch(args, cwd, text, { id });
  }

  cancel(id) {
    const run = this.activeRuns.get(id);
    if (!run || run.child.exitCode !== null || run.child.signalCode !== null || !run.child.kill('SIGTERM'))
      throw new BridgeError(409, 'NOT_CANCELLABLE', 'Only active remote-started Codex tasks can be cancelled');
    run.cancelled = true;
    this.update(id, { runState: 'cancelling' });
    return { ok: true, conversationId: id, cancelled: true };
  }

  async deleteConversation(id) {
    const raw = id.slice(6);
    if (!/^[a-zA-Z0-9_-]{8,80}$/.test(raw) || raw.startsWith('-')) throw invalid('Invalid session ID');
    const session = this.summaries.get(id);
    if (!session) throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    if (this.activeRuns.has(id) || ['running', 'cancelling', 'waiting_approval'].includes(session.runState) ||
        (session.pendingApprovalCount ?? 0) > 0) {
      throw new BridgeError(409, 'CONVERSATION_BUSY', '请先停止正在运行的任务再删除');
    }
    if (!this.bin || this.closed) throw unavailable();
    const env = { ...process.env, CODEX_HOME: this.dir };
    let deleted = false;
    if (this.desktopIds.has(id) && this.hasDaemonSocket()) {
      try {
        await execFileAsync(this.bin, ['delete', '--force', '--remote', 'unix://', raw], { env, timeout: 15000 });
        deleted = true;
      } catch {
        /* Fallback to local delete if thread is not in daemon */
      }
    }
    if (!deleted) {
      try {
        await execFileAsync(this.bin, ['delete', '--force', raw], { env, timeout: 15000 });
      } catch (err) {
        const rawErr = redact(err.stderr || err.message || 'Delete failed').slice(0, 300);
        const friendly = /failed to delete session|active writer|busy|locked/i.test(rawErr)
          ? '删除失败：该会话当前正被 Mac 上的 Codex 桌面端窗口打开占用，请先在 Mac 端切换或关闭该会话，或改为「归档」隐藏。'
          : rawErr;
        throw new BridgeError(502, 'CODEX_DELETE_FAILED', friendly);
      }
    }
    for (const [p, t] of this.tails) {
      if (t.id === id) this.tails.delete(p);
    }
    this.desktopIds.delete(id);
    this.summaries.delete(id);
    this.transcripts.delete(id);
    this.emit('conversation.deleted', { conversationId: id });
    return { ok: true, conversationId: id, deleted: true };
  }

  async renameConversation(id, title) {
    const raw = id.slice(6);
    if (!/^[a-zA-Z0-9_-]{8,80}$/.test(raw) || raw.startsWith('-')) throw invalid('Invalid session ID');
    const cleanTitle = typeof title === 'string' ? redact(title.replace(/\s+/g, ' ').trim()).slice(0, 120) : '';
    if (!cleanTitle) throw invalid('会话标题不能为空');
    const session = this.summaries.get(id);
    if (!session) throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    let syncedToDesktop = false;
    if (this.hasDaemonSocket() && !this.closed) {
      try {
        await projectSession(
          join(this.dir, 'app-server-control', 'app-server-control.sock'),
          process.platform === 'win32' ? this.bin : null,
          (function* () {
            yield { method: 'thread/name/set', params: { threadId: raw, name: cleanTitle } };
          })(),
          15000
        );
        syncedToDesktop = true;
      } catch {
        /* Fallback to session_index.jsonl below */
      }
    }
    if (!syncedToDesktop) {
      try {
        const indexPath = join(this.dir, 'session_index.jsonl');
        appendFileSync(
          indexPath,
          JSON.stringify({ id: raw, thread_name: cleanTitle, updated_at: new Date().toISOString() }) + '\n',
          'utf8'
        );
        syncedToDesktop = true;
      } catch (err) {
        throw new BridgeError(502, 'CODEX_RENAME_FAILED', redact(err.message || 'Rename failed').slice(0, 200));
      }
    }
    this.titles.set(raw, cleanTitle);
    this.update(id, { title: cleanTitle });
    return { ok: true, conversationId: id, title: cleanTitle, syncedToDesktop };
  }

  async archiveConversation(id) {
    const raw = id.slice(6);
    if (!/^[a-zA-Z0-9_-]{8,80}$/.test(raw) || raw.startsWith('-')) throw invalid('Invalid session ID');
    const session = this.summaries.get(id);
    if (!session) throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    if (this.activeRuns.has(id) || ['running', 'cancelling', 'waiting_approval'].includes(session.runState) ||
        (session.pendingApprovalCount ?? 0) > 0) {
      throw new BridgeError(409, 'CONVERSATION_BUSY', '请先停止正在运行的任务再归档');
    }
    let archivedViaCli = false;
    if (this.bin && !this.closed) {
      const env = { ...process.env, CODEX_HOME: this.dir };
      if (this.desktopIds.has(id) && this.hasDaemonSocket()) {
        try {
          await execFileAsync(this.bin, ['archive', '--remote', 'unix://', raw], { env, timeout: 15000 });
          archivedViaCli = true;
        } catch {
          /* Try local archive or bridge-level hide below */
        }
      }
      if (!archivedViaCli) {
        try {
          await execFileAsync(this.bin, ['archive', raw], { env, timeout: 15000 });
          archivedViaCli = true;
        } catch {
          /* Bridge-level archive hide still succeeds cleanly */
        }
      }
    }
    for (const [p, t] of this.tails) {
      if (t.id === id) {
        t.filtered = true;
        this.tails.delete(p);
      }
    }
    this.desktopIds.delete(id);
    this.summaries.delete(id);
    this.transcripts.delete(id);
    this.emit('conversation.deleted', { conversationId: id, archived: true });
    return { ok: true, conversationId: id, archived: true, archivedViaCli };
  }

  launch(args, cwd, prompt, { id, title, markDesktop = false }) {
    if (!this.bin || this.closed) throw unavailable();
    const env = { ...process.env, CODEX_HOME: this.dir };
    if (!args.includes('--remote') && env.AGY_REMOTE_CODEX_PROXY && !env.HTTPS_PROXY && !env.HTTP_PROXY && !env.ALL_PROXY) {
      env.HTTPS_PROXY = env.AGY_REMOTE_CODEX_PROXY;
      env.NO_PROXY ??= 'localhost,127.0.0.1,::1';
    }
    const child = spawn(this.bin, args, { cwd, stdio: ['pipe', 'pipe', 'pipe'], env });
    this.children.add(child);
    const run = { child, cancelled: false };
    const resume = Boolean(id);
    const desktopResume = resume && args.includes('--remote');
    const lines = createInterface({ input: child.stdout });
    let stderr = '';
    child.stderr.setEncoding('utf8');
    child.stderr.on('data', (chunk) => {
      if (stderr.length < 4096) stderr += chunk;
    });
    // A startup failure can close stdin before the prompt has drained.
    child.stdin.on('error', (err) => { if (!stderr) stderr = err.message; });
    child.on('error', (err) => { if (!stderr) stderr = err.message; });

    return new Promise((resolveStart, rejectStart) => {
      let settled = false;
      const doneResolve = (val) => {
        if (settled) return;
        settled = true;
        resolveStart(val);
      };
      const doneReject = (err) => {
        if (settled) return;
        settled = true;
        rejectStart(err);
      };
      const started = () => doneResolve({ ok: true, conversationId: id, provider: 'codex' });
      const timeout = setTimeout(() => {
        if (desktopResume) doneReject(new BridgeError(504, 'CODEX_RESUME_TIMEOUT', '未确认桌面发送结果，请刷新会话后再决定是否重发'));
        else if (resume) started();
        else doneResolve({ ok: true, provider: 'codex', pending: true });
      }, resume && !desktopResume ? 150 : this.startTimeoutMs);

      if (resume) {
        // 桌面恢复在握手后仍可能因写入锁失败，等到确认原线程再清空手机草稿。
        if (desktopResume) lines.on('line', line => {
          const msg = parse(line);
          if (msg?.type === 'thread.started' && msg.thread_id === id.slice(6)) {
            clearTimeout(timeout);
            started();
          }
        });
        this.activeRuns.set(id, run);
        this.update(id, { runState: 'running', updatedAt: new Date().toISOString() });
      } else {
        lines.on('line', (line) => {
          if (id || this.closed) return;
          const msg = parse(line);
          if (msg?.type !== 'thread.started' || typeof msg.thread_id !== 'string' || !msg.thread_id) return;
          clearTimeout(timeout);
          id = 'codex:' + msg.thread_id;
          if (markDesktop) this.desktopIds.add(id);
          if (this.activeRuns.has(id)) {
            child.kill('SIGTERM');
            doneReject(new BridgeError(409, 'CONVERSATION_BUSY', 'Conversation is busy'));
            return;
          }
          this.activeRuns.set(id, run);
          this.update(id, {
            title, projectPath: cwd, runState: 'running', lastMessagePreview: redact(prompt).slice(0, 240),
            updatedAt: new Date().toISOString(),
          });
          started();
        });
      }

      child.once('close', (code, signal) => {
        clearTimeout(timeout);
        this.children.delete(child);
        // Another client may have started a turn between the check and CLI launch.
        if (desktopResume && /already has an active turn/i.test(stderr)) {
          if (this.activeRuns.get(id) === run) {
            this.activeRuns.delete(id);
            void this.syncDesktopTurns(id);
          }
          doneReject(desktopBusy());
          return;
        }
        const locked = desktopResume && /already has an active writer/i.test(stderr);
        const error = locked ? '桌面独占此会话，请在右上角选择分支续聊' :
          redact(stderr.trim() || 'Codex exited: ' + (signal ?? code)).slice(0, 500);
        const failedBeforeStart = !id && settled && code !== 0 && !run.cancelled;
        if (locked) doneReject(new BridgeError(409, 'CODEX_WRITER_BUSY', error));
        else if (!id || code !== 0 && !run.cancelled) doneReject(unavailable(error));
        else started();
        if (failedBeforeStart && !this.closed) {
          this.emit('task.stopped', {
            conversationId: '',
            title: title || 'Codex',
            terminationReason: 'error',
            error,
            summary: redact(prompt).slice(0, 240),
          });
          return;
        }
        if (this.activeRuns.get(id) !== run) return;
        this.activeRuns.delete(id);
        if (this.closed) return;
        this.closingRunId = id;
        try {
          this.scan();
        } finally {
          this.closingRunId = null;
        }
        const summary = this.summaries.get(id);
        if (!['running', 'cancelling'].includes(summary?.runState)) return;
        const timestamp = new Date().toISOString();
        this.update(id, { runState: 'idle', updatedAt: timestamp });
        if (code !== 0 && !run.cancelled) {
          const items = this.transcripts.get(id) ?? [];
          const item = { id: 'cdx_error_' + timestamp, conversationId: id, role: 'system', kind: 'error',
            text: error, toolName: null, toolStatus: null, timestamp };
          items.push(item);
          this.transcripts.set(id, items);
          this.emit('transcript.delta', { conversationId: id, items: [item] });
          this.emit('task.stopped', { conversationId: id, title: summary.title,
            terminationReason: 'error', error, summary: summary.lastMessagePreview });
        }
      });
      child.stdin.end(prompt);
    });
  }
}

// 仅接受本机目录中明确声明的模型组合，旧客户端仍可传普通模型名。
export function modelCatalog(dir) {
  const levels = { low: 'Light', medium: 'Medium', high: 'High', xhigh: 'XHigh', max: 'Max', ultra: 'Ultra', persistent: 'Persistent' };
  try {
    const { models } = JSON.parse(readFileSync(join(dir, 'models_cache.json'), 'utf8'));
    return models.filter(m => m.visibility === 'list' && /^[\w.-]+$/.test(m.slug)).flatMap(m => {
      const options = [];
      for (const { effort } of m.supported_reasoning_levels ?? []) {
        if (!Object.hasOwn(levels, effort)) continue;
        for (const fast of m.additional_speed_tiers?.includes('fast') ? [false,true] : [false]) {
          const id = 'cx:' + m.slug + ':' + effort + (fast ? ':fast' : '');
          const label = (m.display_name || m.slug) + ' (' + levels[effort] + (fast ? ' · Fast)' : ')');
          options.push({ id, label });
        }
      }
      return options.length ? options : [{ id: m.slug, label: m.display_name || m.slug }];
    });
  } catch { return []; }
}

export function modelArgs(dir, model, remote = false) {
  if (!model) return [];
  if (!model.startsWith('cx:')) return ['-m', model];
  if (!modelCatalog(dir).some(o => o.id === model)) throw invalid('Unsupported Codex model settings');
  const [, slug, effort, fast] = model.split(':');
  if (remote && fast) throw invalid('Fast requires a CLI session');
  const args = ['-m', slug, '-c', 'model_reasoning_effort="' + effort + '"'];
  if (!remote) args.push('-c', 'service_tier="' + (fast || 'default') + '"');
  return args;
}

// 计划任务的 PATH 可能与交互终端不同。Windows 优先用 Node 内置只读 SQLite，隔离数据库锁等待。
export async function readProjectRows(db, sql, windows = process.platform === 'win32') {
  const options = { timeout: 3000, maxBuffer: 16 * 1024 * 1024, windowsHide: true };
  if (windows) {
    const script = "const {DatabaseSync}=require('node:sqlite');const db=new DatabaseSync(process.argv[1],{readOnly:true});process.stdout.write(JSON.stringify(db.prepare(process.argv[2]).all()));db.close()";
    try {
      return (await execFileAsync(process.execPath, ['-e', script, db, sql], options)).stdout;
    } catch { /* 兼容没有 node:sqlite 的旧版 Node */ }
  }
  return (await execFileAsync('sqlite3', ['-readonly','-json',db,sql], options)).stdout;
}

export function desktopGroup(rows, raw, cwd) {
  const folder = projectPathKey(cwd);
  const match = rows.find(r => r.thread === raw && r.id) ?? rows.find(r => {
    if (!cwd || !r.path) return false;
    const root = projectPathKey(r.path);
    return folder === root || folder.startsWith(root === '/' ? '/' : root + '/');
  });
  return { desktopProjectId: match?.id ?? '', desktopProjectName: match?.name ?? '最近' };
}
