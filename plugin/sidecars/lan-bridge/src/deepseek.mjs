import { spawn } from 'node:child_process';
import {
  accessSync,
  appendFileSync,
  constants,
  openSync,
  readSync,
  readdirSync,
  realpathSync,
  rmSync,
  statSync,
  closeSync,
  writeFileSync,
} from 'node:fs';
import { randomUUID } from 'node:crypto';
import { homedir, tmpdir } from 'node:os';
import { basename, delimiter, isAbsolute, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { zstdDecompressSync } from 'node:zlib';
import { redact } from './approvals.mjs';
import { BridgeError, invalid } from './auth.mjs';

const ZSTD_MAGIC = Buffer.from([0x28, 0xb5, 0x2f, 0xfd]);
const SESSION_ID_RE = /^session-[a-zA-Z0-9_-]{8,80}$/;
const BUNDLED_DSH_MAC =
  '/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh';
const isLocalAbsPath = (p) =>
  typeof p === 'string' &&
  ((p.startsWith('/') && !p.startsWith('//')) || /^[A-Za-z]:[\\/]/.test(p));

const unavailable = () =>
  new BridgeError(503, 'DEEPSEEK_UNAVAILABLE', 'DeepSeek Harness CLI (dsh) is not available on this host');
const string = (v) => (typeof v === 'string' ? v : '');
const firstLine = (text) => text.trim().split(/[\r\n\u2028\u2029]/, 1)[0].trimEnd();

function executable(path) {
  try {
    if (!statSync(path).isFile()) return false;
    if (process.platform !== 'win32') accessSync(path, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function directory(path) {
  try {
    return Boolean(path) && statSync(path).isDirectory();
  } catch {
    return false;
  }
}

export function findDshBin(options = {}) {
  if ('dshBin' in options) {
    return options.dshBin && executable(options.dshBin) ? options.dshBin : null;
  }
  const env = process.env.DSH_BIN;
  if (env) return executable(env) ? env : null;
  const dirs = (process.env.PATH ?? '').split(delimiter).filter(Boolean);
  const names = process.platform === 'win32' ? ['dsh.cmd', 'dsh.exe', 'dsh'] : ['dsh'];
  for (const dir of dirs) {
    for (const name of names) {
      const candidate = join(dir, name);
      if (executable(candidate)) return candidate;
    }
  }
  if (process.platform === 'win32') {
    const winCandidates = [
      join(process.env.LOCALAPPDATA ?? '', 'Programs', 'DeepSeek Harness', 'resources', 'runtime', 'cli', 'bin', 'dsh.cmd'),
      join(process.env.ProgramFiles ?? 'C:\\Program Files', 'DeepSeek Harness', 'resources', 'runtime', 'cli', 'bin', 'dsh.cmd'),
    ];
    for (const c of winCandidates) {
      if (executable(c)) return c;
    }
  } else if (executable(BUNDLED_DSH_MAC)) {
    return BUNDLED_DSH_MAC;
  }
  return null;
}

// 官方桌面启动器使用 Electron 的 Node 模式，直接传参数以保留空格和特殊字符。
export function dshLaunchCommand(bin, args, platform = process.platform) {
  if (platform === 'win32' && basename(bin).toLowerCase() === 'dsh.cmd') {
    const root = resolve(bin, '..', '..', '..', '..', '..');
    const exe = join(root, 'DeepSeek Harness.exe');
    if (executable(exe)) return {
      bin: exe,
      args: ['--expose-internals', join(root, 'resources', 'app.asar', 'dsh', 'node_modules', '@deepseek-ai', 'dsh-desktop-host', 'lib', 'cli.js'), ...args],
      env: { ELECTRON_RUN_AS_NODE: '1' },
      shell: false,
    };
  }
  return { bin, args, env: {}, shell: platform === 'win32' && /\.(cmd|bat)$/i.test(bin) };
}

function extractImages(text) {
  if (!text || !text.includes('](')) return [];
  const images = [];
  const seen = new Set();
  for (const [, uri] of text.matchAll(/!?\[[^\[\]\r\n]*\]\(([^)\r\n]+)\)/g)) {
    let p = uri.trim();
    if (p.startsWith('<') && p.endsWith('>')) p = p.slice(1, -1).trim();
    if (p.startsWith('file://')) {
      try {
        p = fileURLToPath(p);
      } catch {
        continue;
      }
    }
    if (!isLocalAbsPath(p) || seen.has(p)) continue;
    const ext = /\.(png|jpe?g|webp|gif|heic)$/i.exec(p)?.[1].toLowerCase();
    if (!ext || p.includes('[REDACTED]') || redact(p) !== p) continue;
    seen.add(p);
    images.push({
      path: p,
      mimeType: ext === 'jpg' ? 'image/jpeg' : `image/${ext}`,
    });
  }
  return images;
}

/**
 * Incrementally decompresses concatenated Zstandard frames (or plain UTF-8 JSONL)
 * starting at `fromOffset`. Returns `{ lines, nextOffset }`.
 */
export function readSessionFrames(filePath, fromOffset = 0, isZstd = filePath.endsWith('.zstd')) {
  const st = statSync(filePath);
  if (st.size <= fromOffset) return { lines: [], nextOffset: fromOffset };
  const len = st.size - fromOffset;
  const buf = Buffer.allocUnsafe(len);
  const fd = openSync(filePath, 'r');
  let bytesRead = 0;
  try {
    while (bytesRead < len) {
      const n = readSync(fd, buf, bytesRead, len - bytesRead, fromOffset + bytesRead);
      if (n <= 0) break;
      bytesRead += n;
    }
  } finally {
    closeSync(fd);
  }
  const chunk = buf.subarray(0, bytesRead);
  if (!isZstd) {
    const lastNl = chunk.lastIndexOf(0x0a);
    if (lastNl === -1) return { lines: [], nextOffset: fromOffset };
    const text = chunk.subarray(0, lastNl).toString('utf8');
    return {
      lines: text.split('\n').filter((l) => l.trim()),
      nextOffset: fromOffset + lastNl + 1,
    };
  }

  // Locate candidate Zstd frame boundaries via magic bytes (28 B5 2F FD).
  const starts = [];
  let searchPos = 0;
  while (searchPos <= chunk.length - 4) {
    const found = chunk.indexOf(ZSTD_MAGIC, searchPos);
    if (found === -1) break;
    starts.push(found);
    searchPos = found + 4;
  }
  if (!starts.length) return { lines: [], nextOffset: fromOffset };

  const lines = [];
  let consumed = 0;
  let i = 0;
  while (i < starts.length) {
    const frameStart = starts[i];
    let decoded = false;
    // Try ending at each subsequent magic candidate (handles rare magic-byte collisions inside compressed data).
    for (let j = i + 1; j <= starts.length; j++) {
      const frameEnd = j < starts.length ? starts[j] : chunk.length;
      try {
        const text = zstdDecompressSync(chunk.subarray(frameStart, frameEnd)).toString('utf8');
        for (const l of text.split('\n')) {
          if (l.trim()) lines.push(l);
        }
        consumed = frameEnd;
        i = j;
        decoded = true;
        break;
      } catch {
        // Keep expanding slice in case magic appeared inside payload or frame is still flushing.
      }
    }
    if (!decoded) {
      // Trailing incomplete frame still being written; retry on next poll.
      break;
    }
  }
  return { lines, nextOffset: fromOffset + consumed };
}

function summarizeToolCall(name, rawArgs) {
  let args = {};
  if (typeof rawArgs === 'string') {
    try {
      args = JSON.parse(rawArgs);
    } catch {
      args = {};
    }
  } else if (rawArgs && typeof rawArgs === 'object') {
    args = rawArgs;
  }
  const lower = String(name || 'tool').toLowerCase();
  if (lower === 'bash' || lower === 'shell' || lower.includes('command')) {
    const desc = string(args.description) || firstLine(string(args.command || args.cmd));
    return '执行命令: ' + redact(desc || lower).slice(0, 120);
  }
  const targetPath = string(args.path || args.file_path || args.filePath || args.target);
  if (targetPath) {
    const label = lower.includes('read') || lower.includes('view')
      ? '读取文件'
      : lower.includes('edit') || lower.includes('write') || lower.includes('replace')
        ? '编辑文件'
        : name;
    return `${label}: ${redact(basename(targetPath))}`;
  }
  return redact(String(name || 'tool')).slice(0, 100);
}

function extractTextFromContent(content) {
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return '';
  return content
    .filter((block) => block && block.type === 'text' && typeof block.text === 'string')
    .map((block) => block.text)
    .join('\n');
}

function parseDshRow(row, tail, mtime, stops) {
  if (!row || typeof row !== 'object') return;
  const tsMs = typeof row.time === 'number' ? row.time : typeof row.createdAt === 'number' ? row.createdAt : null;
  const date = tsMs ? new Date(tsMs) : mtime;
  const timestamp = Number.isFinite(date.getTime()) ? date.toISOString() : mtime.toISOString();
  const seq = typeof row.seq === 'number' ? row.seq : tail.items.length;

  switch (row.type) {
    case 'session': {
      if (typeof row.id === 'string' && row.id) tail.rawId = row.id;
      if (typeof row.cwd === 'string' && row.cwd.trim()) tail.cwd = row.cwd.trim();
      if (typeof row.delegationDepth === 'number') tail.delegationDepth = row.delegationDepth;
      break;
    }
    case 'session/title': {
      const t = string(row.data?.title).trim();
      if (t) tail.title = redact(firstLine(t)).slice(0, 120);
      break;
    }
    case 'turn/start': {
      tail.state = 'running';
      break;
    }
    case 'turn/end': {
      tail.state = 'idle';
      const kind = row.data?.reason?.kind;
      const aborted = kind === 'aborted' || kind === 'error';
      stops.push({
        terminationReason: aborted ? 'aborted' : 'completed',
        error: kind === 'error' ? redact(string(row.data?.reason?.message || 'Turn failed')) : null,
        summary: redact(tail.lastText || '').slice(0, 240),
        seq,
        timestampMs: Number.isFinite(date.getTime()) ? date.getTime() : mtime.getTime(),
      });
      break;
    }
    case 'user/message': {
      const sourceKind = row.data?.source?.kind;
      if (sourceKind && sourceKind !== 'user') break;
      const rawText = extractTextFromContent(row.data?.content)
        .replace(/<system-reminder\b[^>]*>[\s\S]*?<\/system-reminder\s*>/gi, '')
        .trim();
      const text = redact(rawText).trim();
      if (!text) break;
      const images = extractImages(text);
      tail.items.push({
        id: 'dsh_u_' + seq,
        conversationId: tail.id,
        role: 'user',
        kind: 'text',
        text,
        toolName: null,
        toolStatus: null,
        timestamp,
        ...(images.length ? { images } : {}),
      });
      tail.firstUser ??= firstLine(text);
      tail.lastText = text;
      break;
    }
    case 'assistant/message': {
      const rawText = extractTextFromContent(row.data?.message?.content);
      const text = redact(rawText).trim();
      if (!text) break;
      const images = extractImages(text);
      tail.items.push({
        id: 'dsh_a_' + seq,
        conversationId: tail.id,
        role: 'assistant',
        kind: 'text',
        text,
        toolName: null,
        toolStatus: null,
        timestamp,
        ...(images.length ? { images } : {}),
      });
      tail.lastText = text;
      break;
    }
    case 'tool/call': {
      const name = string(row.data?.name) || 'tool';
      tail.items.push({
        id: 'dsh_tc_' + seq,
        conversationId: tail.id,
        role: 'tool',
        kind: 'tool_call',
        toolName: name,
        toolStatus: null,
        text: summarizeToolCall(name, row.data?.arguments),
        timestamp,
      });
      break;
    }
    case 'error': {
      const msg = string(row.data?.message || row.message).trim();
      if (!msg) break;
      tail.items.push({
        id: 'dsh_err_' + seq,
        conversationId: tail.id,
        role: 'system',
        kind: 'error',
        toolName: null,
        toolStatus: null,
        text: redact(msg).slice(0, 600),
        timestamp,
      });
      break;
    }
  }
}

export class DeepSeekHarness {
  constructor(options = {}) {
    this.dir = resolve(options.dshDir ?? process.env.DSH_HOME ?? join(homedir(), '.dsh'));
    this.sessions = join(this.dir, 'sessions');
    this.bin = findDshBin(options);
    this.defaultCwd = options.defaultCwd;
    this.maxSessions = options.maxSessions ?? 80;
    this.staleRunningMs = options.staleRunningMs ?? 300000;
    this.notifyFreshMs = options.notifyFreshMs ?? 120000;
    this.startTimeoutMs = options.startTimeoutMs ?? 15000;
    this.emit = options.emit ?? (() => {});
    this.archivedIds = options.archivedIds ?? new Set();
    this.tails = new Map();
    this.summaries = new Map();
    this.transcripts = new Map();
    this.activeRuns = new Map();
    this.sessionDirs = new Map(); // id -> absolute session dir path
    this.initialScan = true;
    this.closed = false;
    this.timer = null;
  }

  start() {
    this.scan();
    this.initialScan = false;
    this.timer = setInterval(() => this.scan(), 1500);
    this.timer.unref();
  }

  close() {
    this.closed = true;
    clearInterval(this.timer);
    for (const run of this.activeRuns.values()) {
      try {
        run.child.kill('SIGTERM');
      } catch {}
    }
    this.activeRuns.clear();
  }

  update(id, fields) {
    const prev = this.summaries.get(id);
    const next = {
      id,
      provider: 'deepseek',
      title: id,
      projectPath: '',
      runState: 'idle',
      pendingApprovalCount: 0,
      lastMessagePreview: '',
      updatedAt: new Date().toISOString(),
      ...prev,
      ...fields,
    };
    const changed =
      !prev ||
      prev.title !== next.title ||
      prev.projectPath !== next.projectPath ||
      prev.runState !== next.runState ||
      prev.lastMessagePreview !== next.lastMessagePreview ||
      prev.updatedAt !== next.updatedAt;
    this.summaries.set(id, next);
    if (changed && !this.initialScan) this.emit('conversation.updated', next);
    return next;
  }

  scan() {
    if (this.closed || !directory(this.sessions)) return;
    const found = [];
    let projectDirs;
    try {
      projectDirs = readdirSync(this.sessions, { withFileTypes: true });
    } catch {
      return;
    }
    for (const proj of projectDirs) {
      if (!proj.isDirectory()) continue;
      const projPath = join(this.sessions, proj.name);
      let sessionEntries;
      try {
        sessionEntries = readdirSync(projPath, { withFileTypes: true });
      } catch {
        continue;
      }
      for (const entry of sessionEntries) {
        if (!entry.isDirectory() || !entry.name.startsWith('session-')) continue;
        const sdir = join(projPath, entry.name);
        let file = join(sdir, 'session.v4.jsonl.zstd');
        let st;
        try {
          st = statSync(file);
        } catch {
          file = join(sdir, 'session.jsonl');
          try {
            st = statSync(file);
          } catch {
            continue;
          }
        }
        if (!st.isFile() || st.size === 0) continue;
        found.push({ file, sdir, rawId: entry.name, st });
      }
    }

    found.sort((a, b) => b.st.mtimeMs - a.st.mtimeMs);
    const top = found.slice(0, this.maxSessions);
    for (const item of top) {
      this.ingest(item.file, item.sdir, item.rawId, item.st);
    }
  }

  ingest(filePath, sdir, rawId, st) {
    const id = 'dsh:' + rawId;
    if (this.archivedIds.has(id)) return;
    this.sessionDirs.set(id, sdir);
    let tail = this.tails.get(filePath);
    const isInitialFileLoad = !tail || st.size < tail.offset || st.ino !== tail.ino;
    if (isInitialFileLoad) {
      tail = {
        id,
        rawId,
        ino: st.ino,
        offset: 0,
        items: [],
        cwd: '',
        title: '',
        firstUser: undefined,
        lastText: undefined,
        delegationDepth: 0,
        state: undefined,
      };
      this.tails.set(filePath, tail);
    }
    const before = tail.items.length;
    const stops = [];
    if (st.size > tail.offset) {
      try {
        const { lines, nextOffset } = readSessionFrames(filePath, tail.offset);
        tail.offset = nextOffset;
        for (const line of lines) {
          try {
            parseDshRow(JSON.parse(line), tail, st.mtime, stops);
          } catch {
            /* skip malformed line */
          }
        }
      } catch {
        return;
      }
    }

    // Filter subagent sessions and empty sessions
    if (tail.delegationDepth > 0 || (tail.items.length === 0 && !this.activeRuns.has(id))) {
      return;
    }

    const prev = this.summaries.get(id);
    const hadTranscript = this.transcripts.has(id);
    const added = tail.items.slice(hadTranscript ? before : 0);
    this.transcripts.set(id, [...tail.items]);

    const lifecycleChanged = tail.state !== undefined;
    let state;
    if (this.activeRuns.has(id)) {
      state = prev?.runState === 'cancelling' ? 'cancelling' : 'running';
    } else if (tail.state === 'running' && Date.now() - st.mtimeMs > this.staleRunningMs) {
      state = 'idle';
    } else {
      state = tail.state ?? prev?.runState ?? 'idle';
    }
    tail.state = undefined;

    const mtimeIso = st.mtime.toISOString();
    const nextUpdatedAt = !prev
      ? mtimeIso
      : added.length || lifecycleChanged
        ? mtimeIso > prev.updatedAt
          ? mtimeIso
          : prev.updatedAt
        : prev.updatedAt;

    const latestText = tail.items.findLast((i) => i.kind === 'text')?.text ?? tail.lastText ?? '';
    const summary = this.update(id, {
      title: tail.title || prev?.title || tail.firstUser || firstLine(latestText) || rawId,
      projectPath: tail.cwd || prev?.projectPath || '',
      lastMessagePreview: latestText.slice(0, 240) || prev?.lastMessagePreview || '',
      runState: state,
      updatedAt: nextUpdatedAt,
    });
    if (added.length && !this.initialScan) {
      this.emit('transcript.delta', { conversationId: id, items: added });
    }
    if (!this.initialScan && stops.length) {
      if (!isInitialFileLoad || this.activeRuns.has(id)) {
        const latestStop = stops[stops.length - 1];
        if (latestStop.timestampMs >= Date.now() - this.notifyFreshMs) {
          this.emit('task.stopped', {
            conversationId: id,
            title: summary.title,
            terminationReason: latestStop.terminationReason,
            error: latestStop.error,
            summary: latestStop.summary,
          });
        }
      }
    }
  }

  createPatchFile(model) {
    if (model !== undefined && model !== null && model !== '') {
      if (typeof model !== 'string' || !/^[a-zA-Z0-9._-]{1,64}$/.test(model) || model.startsWith('-')) {
        throw invalid('Invalid DeepSeek model');
      }
    }
    const lines = ['- id: credentials', '  disabled: false'];
    if (model) {
      lines.push(
        '- id: agent-default-model',
        '  config:',
        '    provider: deepseek-official',
        `    model: ${model}`
      );
    }
    const patchPath = join(tmpdir(), `agy-dsh-patch-${randomUUID()}.yml`);
    writeFileSync(patchPath, lines.join('\n') + '\n', { mode: 0o600 });
    return patchPath;
  }

  createConversation(prompt, title, { cwd, model } = {}) {
    const work = resolve(cwd ?? (directory(this.defaultCwd) ? this.defaultCwd : homedir()));
    const patchPath = this.createPatchFile(model);
    const args = ['--profile', 'headless', '--patch', patchPath, '--json', '-'];
    return this.launch(args, work, prompt, { title: redact(title || firstLine(prompt)), patchPath });
  }

  sendMessage(id, text, model) {
    const raw = id.slice(4);
    if (!SESSION_ID_RE.test(raw)) throw invalid('Invalid DeepSeek session ID');
    const session = this.summaries.get(id);
    if (!session) throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    if (this.activeRuns.has(id)) throw new BridgeError(409, 'CONVERSATION_BUSY', 'Conversation is busy');
    const cwd = directory(session.projectPath) ? session.projectPath : homedir();
    const patchPath = this.createPatchFile(model);
    const args = ['--profile', 'headless', '--patch', patchPath, '--json', '--session-id', raw, '-'];
    return this.launch(args, cwd, text, { id, patchPath });
  }

  cancel(id) {
    const run = this.activeRuns.get(id);
    if (!run || run.child.exitCode !== null || run.child.signalCode !== null || !run.child.kill('SIGTERM')) {
      throw new BridgeError(409, 'NOT_CANCELLABLE', 'Only active remote-started DeepSeek tasks can be cancelled');
    }
    run.cancelled = true;
    this.update(id, { runState: 'cancelling' });
    return { ok: true, conversationId: id, cancelled: true };
  }

  archiveConversation(id) {
    if (!this.summaries.has(id)) {
      throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    }
    if (this.activeRuns.has(id)) {
      throw new BridgeError(409, 'CONVERSATION_BUSY', '请先停止正在运行的任务再归档');
    }
    this.archivedIds.add(id);
    this.summaries.delete(id);
    this.transcripts.delete(id);
    this.emit('conversation.deleted', { conversationId: id });
    return { ok: true, conversationId: id, archived: true };
  }

  renameConversation(id, title) {
    const raw = id.slice(4);
    if (!SESSION_ID_RE.test(raw)) throw invalid('Invalid DeepSeek session ID');
    const cleanTitle = typeof title === 'string' ? redact(title.replace(/\s+/g, ' ').trim()).slice(0, 120) : '';
    if (!cleanTitle) throw invalid('会话标题不能为空');
    if (!this.summaries.has(id)) {
      throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    }
    let syncedToDesktop = false;
    for (const [filePath, tail] of this.tails.entries()) {
      if (tail.id !== id) continue;
      tail.title = cleanTitle;
      try {
        const realRoot = realpathSync(this.sessions);
        const realFile = realpathSync(filePath);
        const rel = relative(realRoot, realFile);
        if (rel && !rel.startsWith('..') && !isAbsolute(rel) && realFile.endsWith('.jsonl')) {
          appendFileSync(
            realFile,
            JSON.stringify({ type: 'session/title', data: { title: cleanTitle } }) + '\n',
            'utf8'
          );
          syncedToDesktop = true;
        }
      } catch {
        /* Keep in-memory title update if file is compressed or read-only */
      }
    }
    this.update(id, { title: cleanTitle });
    return { ok: true, conversationId: id, title: cleanTitle, syncedToDesktop };
  }

  deleteConversation(id) {
    const raw = id.slice(4);
    if (!SESSION_ID_RE.test(raw)) throw invalid('Invalid DeepSeek session ID');
    if (!this.summaries.has(id)) {
      throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    }
    if (this.activeRuns.has(id)) {
      throw new BridgeError(409, 'CONVERSATION_BUSY', '请先停止正在运行的任务再删除');
    }
    const sdir = this.sessionDirs.get(id);
    if (sdir && directory(sdir)) {
      const realRoot = realpathSync(this.sessions);
      const realDir = realpathSync(sdir);
      const rel = relative(realRoot, realDir);
      if (rel && !rel.startsWith('..') && !isAbsolute(rel)) {
        rmSync(realDir, { recursive: true, force: true });
      }
    }
    for (const [filePath, tail] of this.tails.entries()) {
      if (tail.id === id) this.tails.delete(filePath);
    }
    this.sessionDirs.delete(id);
    this.summaries.delete(id);
    this.transcripts.delete(id);
    this.emit('conversation.deleted', { conversationId: id });
    return { ok: true, conversationId: id };
  }

  launch(args, cwd, prompt, { id: knownId, title, patchPath } = {}) {
    if (!this.bin || this.closed) {
      if (patchPath) rmSync(patchPath, { force: true });
      throw unavailable();
    }
    const cleanupPatch = () => {
      if (patchPath) {
        try {
          rmSync(patchPath, { force: true });
        } catch {}
      }
    };
    const env = { ...process.env, DSH_HOME: this.dir };
    const existingIds = knownId ? null : new Set(this.summaries.keys());
    const command = dshLaunchCommand(this.bin, args);
    const child = spawn(command.bin, command.args, { cwd, env: { ...env, ...command.env }, stdio: ['pipe', 'pipe', 'pipe'], shell: command.shell });
    const run = { child, cancelled: false, stderr: '', jsonError: '' };
    let id = knownId;
    let settled = false;
    let buffer = '';

    const formatDshError = (rawErr) => {
      const clean = redact(String(rawErr || '').trim()).slice(0, 400);
      if (/agent preset|one-shot runner does not compose/i.test(clean)) {
        return `该会话是在 电脑桌面端 DeepSeek Harness（standard 预设）创建的，官方 dsh headless 命令行暂不支持跨预设续聊。你可以在手机上查看它的完整记录，或新建一个 DeepSeek 会话即可自由多轮追问。`;
      }
      if (/session\.lock|lock|already held|busy|in use/i.test(clean)) {
        return `该 DeepSeek 会话正被 电脑桌面端占用锁定（${clean.slice(0, 120)}）。请在桌面端切换到其他会话后重试，或在手机端新建会话。`;
      }
      if (/EPERM|Operation not permitted/i.test(clean)) {
        return `macOS 目录权限受限（${clean.slice(0, 120)}），请尝试在非受保护目录新建会话或检查系统隐私权限。`;
      }
      return clean || 'DeepSeek 执行失败';
    };

    const pushErrorBubble = (convId, message) => {
      if (!convId || !message) return;
      const errItem = {
        id: 'dsh_err_' + Date.now() + '_' + Math.floor(Math.random() * 1000),
        conversationId: convId,
        role: 'system',
        kind: 'error',
        toolName: null,
        toolStatus: null,
        text: message,
        timestamp: new Date().toISOString(),
      };
      const existing = this.transcripts.get(convId) ?? [];
      this.transcripts.set(convId, [...existing, errItem]);
      this.emit('transcript.delta', { conversationId: convId, items: [errItem] });
    };

    const register = (nextId, resolveStart) => {
      if (id && id !== nextId) return;
      id = nextId;
      if (!this.activeRuns.has(id)) this.activeRuns.set(id, run);
      const summary = this.update(id, {
        ...(title ? { title } : {}),
        projectPath: this.summaries.get(id)?.projectPath || cwd,
        runState: 'running',
        updatedAt: new Date().toISOString(),
      });
      if (!settled) {
        settled = true;
        clearTimeout(startTimer);
        clearInterval(discoverTimer);
        resolveStart({ ok: true, conversationId: id, conversation: summary });
      }
    };

    let resolveStart;
    let rejectStart;
    const promise = new Promise((res, rej) => {
      resolveStart = res;
      rejectStart = rej;
    });

    const startTimer = setTimeout(() => {
      if (!settled) {
        settled = true;
        clearInterval(discoverTimer);
        resolveStart({ ok: true, conversationId: id || null, pending: true });
      }
    }, this.startTimeoutMs);
    startTimer.unref();

    // Poll session directory while starting a brand-new conversation to pick up session-<uuid> ASAP.
    const discoverTimer = !knownId
      ? setInterval(() => {
          if (settled || this.closed) return;
          this.scan();
          for (const key of this.summaries.keys()) {
            if (!existingIds.has(key)) {
              register(key, resolveStart);
              return;
            }
          }
        }, 400)
      : null;
    discoverTimer?.unref();

    if (knownId) {
      register(knownId, resolveStart);
    }

    child.stdout.on('data', (chunk) => {
      buffer += chunk.toString('utf8');
      const lines = buffer.split('\n');
      buffer = lines.pop() ?? '';
      for (const line of lines) {
        if (!line.trim()) continue;
        try {
          const msg = JSON.parse(line);
          const foundId =
            msg.sessionId ||
            msg.session_id ||
            msg.data?.sessionId ||
            msg.data?.session_id ||
            (typeof msg.id === 'string' && SESSION_ID_RE.test(msg.id) ? msg.id : null) ||
            (typeof msg.data?.id === 'string' && SESSION_ID_RE.test(msg.data.id) ? msg.data.id : null);
          if (typeof foundId === 'string' && SESSION_ID_RE.test(foundId)) {
            register('dsh:' + foundId, resolveStart);
          }
          const errMsg = msg.reason?.error?.message || msg.error?.message;
          if (typeof errMsg === 'string' && errMsg.trim()) {
            run.jsonError = errMsg.trim();
          }
        } catch {
          const match = /session-[a-zA-Z0-9_-]{8,80}/.exec(line);
          if (match) register('dsh:' + match[0], resolveStart);
        }
      }
    });

    child.stderr.on('data', (chunk) => {
      if (run.stderr.length < 2000) run.stderr += chunk.toString('utf8');
    });

    child.on('error', (err) => {
      clearTimeout(startTimer);
      clearInterval(discoverTimer);
      cleanupPatch();
      if (id && this.activeRuns.get(id) === run) {
        this.activeRuns.delete(id);
        this.update(id, { runState: 'idle' });
      }
      const friendly = formatDshError(err.message);
      if (!settled) {
        settled = true;
        rejectStart(new BridgeError(502, 'DEEPSEEK_LAUNCH_FAILED', friendly));
      } else if (id) {
        pushErrorBubble(id, friendly);
      }
    });

    child.on('close', (code, signal) => {
      clearTimeout(startTimer);
      clearInterval(discoverTimer);
      cleanupPatch();
      if (id && this.activeRuns.get(id) === run) {
        this.activeRuns.delete(id);
      }
      this.scan();
      if (!id && existingIds) {
        for (const key of this.summaries.keys()) {
          if (!existingIds.has(key)) {
            id = key;
            break;
          }
        }
      }
      if (id) {
        this.update(id, { runState: 'idle' });
      }
      const rawErr = run.jsonError || run.stderr.trim() || `dsh exited with code ${code ?? signal}`;
      if (!settled) {
        settled = true;
        if (code === 0 || id) {
          resolveStart({
            ok: true,
            conversationId: id || null,
            conversation: id ? this.summaries.get(id) : undefined,
          });
          if (code !== 0 && !run.cancelled && id) {
            pushErrorBubble(id, formatDshError(rawErr));
          }
        } else {
          rejectStart(new BridgeError(502, 'DEEPSEEK_EXIT_ERROR', formatDshError(rawErr)));
        }
      } else if (code !== 0 && !run.cancelled && id) {
        const friendly = formatDshError(rawErr);
        pushErrorBubble(id, friendly);
        this.emit('task.stopped', {
          conversationId: id,
          title: this.summaries.get(id)?.title || id,
          terminationReason: 'error',
          error: friendly,
          summary: friendly,
        });
      }
    });

    child.stdin.on('error', () => {});
    child.stdin.end(prompt);
    return promise;
  }
}
