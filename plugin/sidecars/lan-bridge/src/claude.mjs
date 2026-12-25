import { spawn } from 'node:child_process';
import {
  accessSync,
  appendFileSync,
  closeSync,
  constants,
  lstatSync,
  openSync,
  readdirSync,
  readSync,
  realpathSync,
  rmSync,
  statSync,
  watch,
} from 'node:fs';
import { randomUUID } from 'node:crypto';
import { homedir } from 'node:os';
import { basename, delimiter, isAbsolute, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { redact } from './approvals.mjs';
import { BridgeError, invalid } from './auth.mjs';

const SESSION_ID_RE = /^[a-zA-Z0-9_-]{8,80}$/;
const ALLOWED_PERMISSION_MODES = new Set(['default', 'acceptEdits', 'plan', 'dontAsk']);
const MAX_PARSE_LINE_BYTES = 2 * 1024 * 1024;
const SKIP_LINE_RE = /"type"\s*:\s*"(?:api-request|api-request-blob|api-request-shape|file-history-snapshot|file-history-delta|cost-state|atis-latch|tools-used|attachment)"/;
const INTERNAL_TAG_RE = /^<(?:local-command-caveat|local-command-stdout|local-command-stderr|command-name|command-message|command-args|task-notification)\b/i;
const SYSTEM_REMINDER_RE = /<system-reminder\b[^>]*>[\s\S]*?<\/system-reminder\s*>/gi;

const isLocalAbsPath = (p) =>
  typeof p === 'string' &&
  ((p.startsWith('/') && !p.startsWith('//')) || /^[A-Za-z]:[\\/]/.test(p));

const string = (v) => (typeof v === 'string' ? v : '');
const firstLine = (text) => text.trim().split(/[\r\n\u2028\u2029]/, 1)[0].trimEnd();

export function unavailable(stderr = '') {
  return new BridgeError(503, 'CLAUDE_UNAVAILABLE', 'Claude Code CLI (claude) is not available on this host', {
    ...(stderr ? { stderr } : {}),
  });
}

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

export function findClaudeBin(options = {}) {
  if ('claudeBin' in options) {
    return options.claudeBin && executable(options.claudeBin) ? resolve(options.claudeBin) : null;
  }
  const paths = (process.env.PATH ?? '').split(delimiter).filter(Boolean);
  const names = process.platform === 'win32' ? ['claude.exe', 'claude.cmd', 'claude'] : ['claude'];
  const candidates = [
    process.env.AGY_REMOTE_CLAUDE_BIN,
    ...paths.flatMap((dir) => names.map((n) => join(dir, n))),
    ...(process.platform === 'win32'
      ? [
          join(homedir(), '.local', 'bin', 'claude.exe'),
          join(process.env.APPDATA ?? '', 'npm', 'claude.cmd'),
          join(process.env.LOCALAPPDATA ?? '', 'Programs', 'claude', 'claude.exe'),
        ]
      : [
          join(homedir(), '.local', 'bin', 'claude'),
          '/opt/homebrew/bin/claude',
          '/usr/local/bin/claude',
        ]),
  ];
  for (const candidate of candidates) {
    if (!candidate) continue;
    if (executable(candidate)) return resolve(candidate);
  }
  return null;
}

export function validateClaudeOptions({ model, cwd, permissionMode } = {}) {
  if (model !== undefined && model !== null && model !== '') {
    if (typeof model !== 'string' || !/^[a-zA-Z0-9._:/-]{1,80}$/.test(model) || model.startsWith('-')) {
      throw invalid('Invalid Claude model');
    }
  }
  if (cwd !== undefined && cwd !== null && cwd !== '' && !directory(cwd)) {
    throw invalid('Invalid working directory');
  }
  if (permissionMode !== undefined && permissionMode !== null && permissionMode !== '') {
    if (typeof permissionMode !== 'string' || !ALLOWED_PERMISSION_MODES.has(permissionMode)) {
      throw invalid('Invalid Claude permission mode');
    }
  }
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

function summarizeToolUse(name, input) {
  const args = input && typeof input === 'object' && !Array.isArray(input) ? input : {};
  const tool = string(name) || 'tool';
  const lower = tool.toLowerCase();
  if (lower === 'bash' || lower === 'shell' || lower.includes('command')) {
    const desc = string(args.description) || firstLine(string(args.command || args.cmd));
    return '执行命令: ' + redact(desc || tool).slice(0, 120);
  }
  const targetPath = string(args.file_path || args.filePath || args.path || args.notebook_path || args.target);
  if (targetPath) {
    if (lower === 'read' || lower.includes('read') || lower.includes('view')) {
      return '已分析 ' + redact(basename(targetPath));
    }
    if (lower === 'write') {
      return '已写入 ' + redact(basename(targetPath));
    }
    if (lower === 'edit' || lower === 'multiedit' || lower === 'notebookedit' || lower.includes('edit') || lower.includes('replace')) {
      return '已修改 ' + redact(basename(targetPath));
    }
    return `${tool}: ${redact(basename(targetPath))}`.slice(0, 120);
  }
  if (lower === 'grep' || lower === 'glob' || lower === 'websearch' || lower === 'webfetch') {
    const q = string(args.pattern || args.query || args.url);
    return q ? `已搜索: ${redact(firstLine(q)).slice(0, 100)}` : `已搜索: ${tool}`;
  }
  return `执行操作: ${redact(tool).slice(0, 100)}`;
}

function extractUserText(content) {
  let raw = '';
  if (typeof content === 'string') {
    raw = content;
  } else if (Array.isArray(content)) {
    const parts = [];
    for (const block of content) {
      if (!block || typeof block !== 'object') continue;
      if (block.type === 'text' && typeof block.text === 'string') {
        parts.push(block.text);
      }
    }
    raw = parts.join('\n');
  }
  const cleaned = raw.replace(SYSTEM_REMINDER_RE, '').trim();
  if (!cleaned || INTERNAL_TAG_RE.test(cleaned)) return '';
  return redact(cleaned).trim();
}

// Stream complete newline-terminated lines from byte offset while skipping giant API blobs before JSON.parse.
function readLines(filePath, size, tail, consume) {
  if (size <= tail.offset) return;
  const fd = openSync(filePath, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0));
  try {
    const buffer = Buffer.allocUnsafe(Math.min(size - tail.offset, 65536));
    let partial = [];
    let partialBytes = 0;
    let skipOversized = false;
    let position = tail.offset;
    while (position < size) {
      const n = readSync(fd, buffer, 0, Math.min(buffer.length, size - position), position);
      if (!n) break;
      const bytes = buffer.subarray(0, n);
      let start = 0;
      for (let end; (end = bytes.indexOf(10, start)) >= 0; start = end + 1) {
        const lineStartOffset = tail.offset;
        const nextOffset = position + end + 1;
        if (!skipOversized) {
          const part = bytes.subarray(start, end);
          const totalLen = partialBytes + part.length;
          if (totalLen > 0 && totalLen <= MAX_PARSE_LINE_BYTES) {
            const lineBuf = partial.length ? Buffer.concat([...partial, part]) : part;
            const text = lineBuf.toString('utf8');
            if (!SKIP_LINE_RE.test(text.slice(0, 200))) {
              try {
                consume(JSON.parse(text), lineStartOffset);
              } catch {
                /* Skip malformed JSONL line. */
              }
            }
          }
        }
        partial = [];
        partialBytes = 0;
        skipOversized = false;
        tail.offset = nextOffset;
      }
      if (start < n) {
        const rem = bytes.subarray(start);
        partialBytes += rem.length;
        if (partialBytes > MAX_PARSE_LINE_BYTES) {
          partial = [];
          skipOversized = true;
        } else if (!skipOversized) {
          partial.push(Buffer.from(rem));
        }
      }
      position += n;
    }
  } finally {
    closeSync(fd);
  }
}

function parseClaudeRow(row, tail, offset, mtime, stops) {
  if (!row || typeof row !== 'object') return;
  if (row.isSidechain === true) return;
  if (typeof row.cwd === 'string' && row.cwd.trim()) {
    tail.cwd = row.cwd.trim();
  }
  const ts = row.timestamp ? new Date(row.timestamp) : mtime;
  const timestamp = Number.isFinite(ts.getTime()) ? ts.toISOString() : mtime.toISOString();

  switch (row.type) {
    case 'custom-title': {
      const t = string(row.customTitle).trim();
      if (t) tail.title = redact(firstLine(t)).slice(0, 120);
      break;
    }
    case 'summary': {
      const t = string(row.summary).trim();
      if (t && !tail.title) tail.title = redact(firstLine(t)).slice(0, 120);
      break;
    }
    case 'user': {
      if (row.isMeta === true) break;
      const text = extractUserText(row.message?.content);
      if (!text) break;
      const images = extractImages(text);
      const itemId = string(row.uuid) ? 'clc_u_' + row.uuid : 'clc_u_' + offset;
      if (tail.seenIds.has(itemId)) break;
      tail.seenIds.add(itemId);
      tail.items.push({
        id: itemId,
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
      tail.state = 'running';
      break;
    }
    case 'assistant': {
      const msg = row.message;
      if (!msg || typeof msg !== 'object') break;
      const baseId = string(row.uuid) || String(offset);
      const content = msg.content;
      const textParts = [];
      let toolIdx = 0;

      if (typeof content === 'string') {
        if (content.trim()) textParts.push(content);
      } else if (Array.isArray(content)) {
        for (const block of content) {
          if (!block || typeof block !== 'object') continue;
          if (block.type === 'text' && typeof block.text === 'string' && block.text.trim()) {
            textParts.push(block.text);
          } else if (block.type === 'tool_use') {
            const tcId = `clc_tc_${block.id || `${baseId}_${toolIdx++}`}`;
            if (tail.seenIds.has(tcId)) continue;
            tail.seenIds.add(tcId);
            const name = string(block.name) || 'tool';
            tail.items.push({
              id: tcId,
              conversationId: tail.id,
              role: 'tool',
              kind: 'tool_call',
              text: summarizeToolUse(name, block.input),
              toolName: name,
              toolStatus: 'completed',
              timestamp,
            });
          }
        }
      }

      const combinedText = redact(textParts.join('\n')).trim();
      if (combinedText) {
        const isErr = row.isApiErrorMessage === true;
        const itemId = (isErr ? 'clc_err_' : 'clc_a_') + baseId;
        if (!tail.seenIds.has(itemId)) {
          tail.seenIds.add(itemId);
          const images = isErr ? [] : extractImages(combinedText);
          tail.items.push({
            id: itemId,
            conversationId: tail.id,
            role: isErr ? 'system' : 'assistant',
            kind: isErr ? 'error' : 'text',
            text: combinedText,
            toolName: null,
            toolStatus: null,
            timestamp,
            ...(images.length ? { images } : {}),
          });
          if (!isErr) tail.lastText = combinedText;
        }
      }

      const stopReason = msg.stop_reason;
      if (stopReason === 'tool_use') {
        tail.state = 'running';
      } else if (stopReason === 'end_turn' || stopReason === 'stop_sequence' || stopReason === 'max_tokens') {
        tail.state = 'idle';
        stops.push({
          terminationReason: 'completed',
          error: row.isApiErrorMessage ? combinedText.slice(0, 240) : null,
          summary: redact(combinedText || tail.lastText || '').slice(0, 240),
          timestampMs: Number.isFinite(ts.getTime()) ? ts.getTime() : mtime.getTime(),
        });
      }
      break;
    }
    case 'system': {
      if (row.subtype === 'stop_hook_summary') {
        tail.state = 'idle';
      } else if (row.subtype === 'api_error') {
        const errText = redact(
          string(row.error?.message || row.error || row.content || 'Claude API error')
        ).slice(0, 400);
        const itemId = 'clc_syserr_' + (string(row.uuid) || offset);
        if (errText && !tail.seenIds.has(itemId)) {
          tail.seenIds.add(itemId);
          tail.items.push({
            id: itemId,
            conversationId: tail.id,
            role: 'system',
            kind: 'error',
            text: errText,
            toolName: null,
            toolStatus: null,
            timestamp,
          });
        }
      }
      break;
    }
  }
}

export class ClaudeCode {
  constructor(options = {}) {
    this.dir = resolve(options.claudeDir ?? process.env.CLAUDE_CONFIG_DIR ?? join(homedir(), '.claude'));
    this.projectsDir = join(this.dir, 'projects');
    this.bin = findClaudeBin(options);
    this.defaultCwd = options.defaultCwd;
    this.maxSessions = options.maxSessions ?? 80;
    this.staleRunningMs = options.staleRunningMs ?? 300000;
    this.notifyFreshMs = options.notifyFreshMs ?? 120000;
    this.startTimeoutMs = options.startTimeoutMs ?? 12000;
    this.emit = options.emit ?? (() => {});
    this.archivedIds = options.archivedIds ?? new Set();
    this.tails = new Map();
    this.summaries = new Map();
    this.transcripts = new Map();
    this.activeRuns = new Map();
    this.sessionFiles = new Map(); // id -> absolute .jsonl path
    this.pendingCounts = new Map(); // id -> pendingApprovalCount
    this.initialScan = true;
    this.closed = false;
    this.timer = null;
    this.watcher = null;
    this.debounce = null;
  }

  start() {
    this.scan();
    this.initialScan = false;
    const changed = () => {
      if (this.closed || this.debounce) return;
      this.debounce = setTimeout(() => {
        this.debounce = null;
        this.scan();
      }, 60);
      this.debounce.unref?.();
    };
    try {
      if (directory(this.projectsDir)) {
        this.watcher = watch(this.projectsDir, { recursive: true }, changed);
        this.watcher.on('error', () => this.watcher?.close());
      }
    } catch {
      /* Polling also discovers files if projectsDir is created later. */
    }
    this.timer = setInterval(() => this.scan(), 1500);
    this.timer.unref();
  }

  close() {
    this.closed = true;
    clearInterval(this.timer);
    clearTimeout(this.debounce);
    this.watcher?.close();
    for (const run of this.activeRuns.values()) {
      try {
        run.child.kill('SIGTERM');
      } catch {}
    }
    this.activeRuns.clear();
  }

  setPending(id, count) {
    this.pendingCounts.set(id, count);
    if (this.summaries.has(id)) {
      const prev = this.summaries.get(id);
      this.update(id, {
        pendingApprovalCount: count,
        runState: count > 0 ? 'waiting_approval' : this.activeRuns.has(id) ? 'running' : prev.runState === 'waiting_approval' ? 'running' : prev.runState,
      });
    }
  }

  observe(hook, runState, preview) {
    const id = hook.conversationId;
    if (!id || !id.startsWith('claude:') || this.archivedIds.has(id)) return;
    const prev = this.summaries.get(id);
    return this.update(id, {
      runState,
      updatedAt: new Date().toISOString(),
      title: hook.conversationTitle || prev?.title || redact(firstLine(string(hook.lastUserInput))).slice(0, 60) || id.slice(7),
      projectPath: hook.cwd || prev?.projectPath || '',
      ...(preview ? { lastMessagePreview: redact(preview).slice(0, 240) } : {}),
    });
  }

  update(id, fields) {
    const prev = this.summaries.get(id);
    const pending = fields.pendingApprovalCount ?? this.pendingCounts.get(id) ?? prev?.pendingApprovalCount ?? 0;
    const next = {
      id,
      provider: 'claude',
      title: id.slice(7),
      projectPath: '',
      runState: 'idle',
      pendingApprovalCount: pending,
      lastMessagePreview: '',
      updatedAt: new Date().toISOString(),
      ...prev,
      ...fields,
      pendingApprovalCount: pending,
    };
    if (pending > 0) next.runState = 'waiting_approval';
    const changed =
      !prev ||
      prev.title !== next.title ||
      prev.projectPath !== next.projectPath ||
      prev.runState !== next.runState ||
      prev.pendingApprovalCount !== next.pendingApprovalCount ||
      prev.lastMessagePreview !== next.lastMessagePreview ||
      prev.updatedAt !== next.updatedAt;
    this.summaries.set(id, next);
    if (changed && !this.initialScan) this.emit('conversation.updated', next);
    return next;
  }

  scan() {
    if (this.closed || !directory(this.projectsDir)) return;
    const found = [];
    let projectDirs;
    try {
      projectDirs = readdirSync(this.projectsDir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const proj of projectDirs) {
      if (!proj.isDirectory() || proj.name.startsWith('.')) continue;
      const projPath = join(this.projectsDir, proj.name);
      let entries;
      try {
        entries = readdirSync(projPath, { withFileTypes: true });
      } catch {
        continue;
      }
      for (const entry of entries) {
        if (!entry.isFile() || !entry.name.endsWith('.jsonl')) continue;
        if (entry.name.startsWith('agent-')) continue;
        const rawId = entry.name.slice(0, -'.jsonl'.length);
        if (!SESSION_ID_RE.test(rawId)) continue;
        const file = join(projPath, entry.name);
        try {
          const st = lstatSync(file);
          if (!st.isFile() || st.size === 0) continue;
          found.push({ file, rawId, st });
        } catch {
          /* Rotated or removed. */
        }
      }
    }

    found.sort((a, b) => b.st.mtimeMs - a.st.mtimeMs);
    const top = found.slice(0, this.maxSessions);
    for (const item of top) {
      this.ingest(item.file, item.rawId, item.st);
    }
  }

  ingest(filePath, rawId, st) {
    const id = 'claude:' + rawId;
    if (this.archivedIds.has(id)) return;
    this.sessionFiles.set(id, filePath);
    let tail = this.tails.get(filePath);
    const isInitialFileLoad = !tail || st.size < tail.offset || st.ino !== tail.ino;
    if (isInitialFileLoad) {
      tail = {
        id,
        rawId,
        ino: st.ino,
        offset: 0,
        items: [],
        seenIds: new Set(),
        cwd: '',
        title: '',
        firstUser: undefined,
        lastText: undefined,
        state: undefined,
      };
      this.tails.set(filePath, tail);
    }
    const before = tail.items.length;
    const stops = [];
    if (st.size > tail.offset) {
      try {
        readLines(filePath, st.size, tail, (row, offset) => {
          parseClaudeRow(row, tail, offset, st.mtime, stops);
        });
      } catch {
        return;
      }
    }

    if (tail.items.length === 0 && !this.activeRuns.has(id)) return;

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
      // Never replay historical stops when reading a session file from offset 0 for the first time
      // (unless this bridge explicitly launched the active run), and only emit fresh stops.
      if (!isInitialFileLoad || this.activeRuns.has(id)) {
        const latestStop = stops[stops.length - 1];
        const freshCutoff = Date.now() - this.notifyFreshMs;
        if (latestStop.timestampMs >= freshCutoff) {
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

  createConversation(prompt, title, { cwd, model, permissionMode = 'acceptEdits' } = {}) {
    validateClaudeOptions({ cwd, model, permissionMode });
    if (title !== undefined && typeof title !== 'string') throw invalid('Invalid title');
    const work = resolve(cwd ?? (directory(this.defaultCwd) ? this.defaultCwd : homedir()));
    const rawId = randomUUID();
    const id = 'claude:' + rawId;
    const args = [
      '-p',
      '--output-format',
      'stream-json',
      '--verbose',
      '--session-id',
      rawId,
      '--permission-mode',
      permissionMode,
      ...(model ? ['--model', model] : []),
    ];
    return this.launch(args, work, prompt, {
      id,
      title: redact(title?.trim() || firstLine(prompt)).slice(0, 120),
      isNew: true,
    });
  }

  sendMessage(id, text, model, options = {}) {
    const rawId = id.slice('claude:'.length);
    if (!SESSION_ID_RE.test(rawId)) throw invalid('Invalid Claude session ID');
    const permissionMode = options.permissionMode ?? 'acceptEdits';
    validateClaudeOptions({ model, permissionMode });
    const session = this.summaries.get(id);
    if (!session) throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    if (this.activeRuns.has(id)) throw new BridgeError(409, 'CONVERSATION_BUSY', 'Conversation is busy');
    const cwd = directory(session.projectPath) ? session.projectPath : homedir();
    const args = [
      '-p',
      '--output-format',
      'stream-json',
      '--verbose',
      '--resume',
      rawId,
      '--permission-mode',
      permissionMode,
      ...(model ? ['--model', model] : []),
    ];
    return this.launch(args, cwd, text, { id, isNew: false });
  }

  cancel(id) {
    const run = this.activeRuns.get(id);
    if (!run || run.child.exitCode !== null || run.child.signalCode !== null || !run.child.kill('SIGTERM')) {
      throw new BridgeError(409, 'NOT_CANCELLABLE', 'Only active remote-started Claude tasks can be cancelled');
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
    this.emit('conversation.deleted', { conversationId: id, archived: true });
    return { ok: true, conversationId: id, archived: true };
  }

  renameConversation(id, title) {
    const rawId = id.slice('claude:'.length);
    if (!SESSION_ID_RE.test(rawId)) throw invalid('Invalid Claude session ID');
    const cleanTitle = typeof title === 'string' ? redact(title.replace(/\s+/g, ' ').trim()).slice(0, 120) : '';
    if (!cleanTitle) throw invalid('会话标题不能为空');
    if (!this.summaries.has(id)) {
      throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    }
    let syncedToDesktop = false;
    const file = this.sessionFiles.get(id);
    if (file) {
      try {
        const realRoot = realpathSync(this.projectsDir);
        const realFile = realpathSync(file);
        const rel = relative(realRoot, realFile);
        if (rel && !rel.startsWith('..') && !isAbsolute(rel)) {
          appendFileSync(
            realFile,
            JSON.stringify({ type: 'custom-title', customTitle: cleanTitle, sessionId: rawId }) + '\n',
            'utf8'
          );
          syncedToDesktop = true;
        }
      } catch (err) {
        throw new BridgeError(502, 'CLAUDE_RENAME_FAILED', redact(err.message || 'Rename failed').slice(0, 200));
      }
    }
    for (const tail of this.tails.values()) {
      if (tail.id === id) tail.title = cleanTitle;
    }
    this.update(id, { title: cleanTitle });
    return { ok: true, conversationId: id, title: cleanTitle, syncedToDesktop };
  }

  deleteConversation(id) {
    const rawId = id.slice('claude:'.length);
    if (!SESSION_ID_RE.test(rawId)) throw invalid('Invalid Claude session ID');
    if (!this.summaries.has(id)) {
      throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    }
    if (this.activeRuns.has(id)) {
      throw new BridgeError(409, 'CONVERSATION_BUSY', '请先停止正在运行的任务再删除');
    }
    const file = this.sessionFiles.get(id);
    if (file) {
      try {
        const realRoot = realpathSync(this.projectsDir);
        const realFile = realpathSync(file);
        const rel = relative(realRoot, realFile);
        if (rel && !rel.startsWith('..') && !isAbsolute(rel)) {
          rmSync(realFile, { force: true });
          const sideDir = realFile.slice(0, -'.jsonl'.length);
          if (directory(sideDir)) {
            const relDir = relative(realRoot, realpathSync(sideDir));
            if (relDir && !relDir.startsWith('..') && !isAbsolute(relDir)) {
              rmSync(sideDir, { recursive: true, force: true });
            }
          }
        }
      } catch {
        /* File may already be deleted. */
      }
    }
    for (const [filePath, tail] of this.tails.entries()) {
      if (tail.id === id) this.tails.delete(filePath);
    }
    this.sessionFiles.delete(id);
    this.summaries.delete(id);
    this.transcripts.delete(id);
    this.emit('conversation.deleted', { conversationId: id });
    return { ok: true, conversationId: id, deleted: true };
  }

  launch(args, cwd, prompt, { id, title, isNew = false } = {}) {
    if (!this.bin || this.closed) throw unavailable();
    const env = { ...process.env };
    if (this.dir !== resolve(join(homedir(), '.claude'))) {
      env.CLAUDE_CONFIG_DIR = this.dir;
    }
    const needsShell = process.platform === 'win32' && /\.(cmd|bat)$/i.test(this.bin);
    const child = spawn(this.bin, args, {
      cwd,
      env,
      stdio: ['pipe', 'pipe', 'pipe'],
      ...(needsShell ? { shell: true } : {}),
    });
    const run = { child, cancelled: false, stderr: '', resultError: '' };
    let convId = id;
    let settled = false;
    let buffer = '';

    const pushErrorBubble = (targetId, message) => {
      if (!targetId || !message) return;
      const errItem = {
        id: 'clc_err_' + Date.now() + '_' + Math.floor(Math.random() * 1000),
        conversationId: targetId,
        role: 'system',
        kind: 'error',
        toolName: null,
        toolStatus: null,
        text: message,
        timestamp: new Date().toISOString(),
      };
      const existing = this.transcripts.get(targetId) ?? [];
      this.transcripts.set(targetId, [...existing, errItem]);
      this.emit('transcript.delta', { conversationId: targetId, items: [errItem] });
    };

    const register = (nextId) => {
      convId = nextId;
      this.activeRuns.set(convId, run);
      return this.update(convId, {
        ...(title ? { title } : {}),
        projectPath: this.summaries.get(convId)?.projectPath || cwd,
        runState: 'running',
        lastMessagePreview: redact(prompt).slice(0, 240),
        updatedAt: new Date().toISOString(),
      });
    };

    let resolveStart;
    let rejectStart;
    const promise = new Promise((res, rej) => {
      resolveStart = res;
      rejectStart = rej;
    });

    const summary = register(convId);
    const startTimer = setTimeout(() => {
      if (!settled) {
        settled = true;
        resolveStart({ ok: true, conversationId: convId, provider: 'claude', conversation: summary });
      }
    }, isNew ? 250 : 150);
    startTimer.unref();

    child.stdout.on('data', (chunk) => {
      buffer += chunk.toString('utf8');
      const lines = buffer.split('\n');
      buffer = lines.pop() ?? '';
      for (const line of lines) {
        if (!line.trim()) continue;
        try {
          const msg = JSON.parse(line);
          if (typeof msg.session_id === 'string' && SESSION_ID_RE.test(msg.session_id)) {
            const actualId = 'claude:' + msg.session_id;
            if (actualId !== convId) {
              this.activeRuns.delete(convId);
              if (isNew && !this.sessionFiles.has(convId)) this.summaries.delete(convId);
              convId = actualId;
              register(convId);
            }
            if (!settled) {
              settled = true;
              clearTimeout(startTimer);
              resolveStart({
                ok: true,
                conversationId: convId,
                provider: 'claude',
                conversation: this.summaries.get(convId),
              });
            }
          }
          if (msg.type === 'result' && msg.is_error && typeof msg.result === 'string' && msg.result.trim()) {
            run.resultError = msg.result.trim();
          }
        } catch {
          /* Ignore non-JSON stdout lines. */
        }
      }
    });

    child.stderr.on('data', (chunk) => {
      if (run.stderr.length < 4000) run.stderr += chunk.toString('utf8');
    });

    child.once('error', (err) => {
      clearTimeout(startTimer);
      if (this.activeRuns.get(convId) === run) this.activeRuns.delete(convId);
      const msg = redact(err.message || 'Claude CLI launch failed').slice(0, 300);
      if (!settled) {
        settled = true;
        if (isNew) this.summaries.delete(convId);
        rejectStart(unavailable(msg));
      } else {
        this.update(convId, { runState: 'idle' });
        pushErrorBubble(convId, msg);
      }
    });

    child.once('close', (code, signal) => {
      clearTimeout(startTimer);
      if (this.activeRuns.get(convId) === run) this.activeRuns.delete(convId);
      this.scan();
      const current = this.summaries.get(convId);
      const rawErr = redact(
        run.resultError || run.stderr.trim() || `claude exited with code ${code ?? signal}`
      ).slice(0, 400);
      if (!settled) {
        settled = true;
        if (code === 0) {
          if (current) this.update(convId, { runState: 'idle' });
          resolveStart({ ok: true, conversationId: convId, provider: 'claude', conversation: this.summaries.get(convId) });
        } else {
          if (isNew && !this.sessionFiles.has(convId)) this.summaries.delete(convId);
          rejectStart(unavailable(rawErr));
        }
        return;
      }
      if (current && (current.runState === 'running' || current.runState === 'cancelling')) {
        this.update(convId, { runState: 'idle' });
      }
      if (code !== 0 && !run.cancelled) {
        pushErrorBubble(convId, rawErr);
        this.emit('task.stopped', {
          conversationId: convId,
          title: this.summaries.get(convId)?.title || convId,
          terminationReason: 'error',
          error: rawErr,
          summary: rawErr.slice(0, 240),
        });
      }
    });

    child.stdin.on('error', () => {});
    child.stdin.end(prompt);
    return promise;
  }
}
