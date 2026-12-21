import { closeSync, fstatSync, openSync, readSync, readdirSync, realpathSync, watch } from 'node:fs';
import { basename, join } from 'node:path';
import { homedir } from 'node:os';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { BridgeError, invalid } from './auth.mjs';
import { redact } from './approvals.mjs';

const agentExec = promisify(execFile);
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
function itemsFrom(line, conversationId, offset, mtime) {
  let raw;
  try {
    raw = JSON.parse(line);
  } catch {
    return [];
  }
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return [];
  if (raw.source === 'SYSTEM' || raw.type === 'SYSTEM_MESSAGE' || raw.type === 'GENERIC') return [];
  const eventId = 'evt_' + offset;
  const ts = new Date(raw.created_at ?? raw.timestamp ?? raw.createdAt ?? mtime);
  const base = {
    id: eventId,
    conversationId,
    toolName: null,
    toolStatus: null,
    timestamp: Number.isFinite(ts.getTime()) ? ts.toISOString() : new Date(mtime).toISOString(),
  };
  if (raw.type === 'USER_INPUT' || raw.source === 'USER_EXPLICIT') {
    const text = redact(cleanUserText(contentText(raw.content)));
    return text ? [{ ...base, role: 'user', kind: 'text', text }] : [];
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
    if (text) items.push({ ...base, id: `${eventId}_msg`, role: 'assistant', kind: 'text', text });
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

export class Conversations {
  constructor({
    brainDir = join(homedir(), '.gemini/antigravity/brain'),
    emit,
    exec = agentExec,
    lsAddress = process.env.ANTIGRAVITY_LS_ADDRESS,
    csrfToken = process.env.ANTIGRAVITY_CSRF_TOKEN,
    fetchImpl = fetch,
  }) {
    Object.assign(this, { brainDir, emit, exec, lsAddress, csrfToken, fetchImpl });
    this.summaries = new Map();
    this.tails = new Map();
    this.baseState = new Map();
  }
  update(id, patch) {
    if (!id) return;
    const prev = this.summaries.get(id);
    const next = {
      id,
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
    if (JSON.stringify(next) !== JSON.stringify(prev)) this.emit('conversation.updated', next);
    return next;
  }
  observe(hook, runState, preview) {
    const id = hook.conversationId;
    if (!id) return;
    const summary = this.summaries.get(id);
    return this.update(id, {
      runState,
      updatedAt: new Date().toISOString(),
      title:
        hook.conversationTitle ||
        summary?.title ||
        redact(cleanUserText(hook.lastUserInput)).slice(0, 60) ||
        id,
      projectPath: hook.workspacePaths?.[0] ?? hook.cwd ?? summary?.projectPath ?? '',
      lastMessagePreview: preview ?? hook.lastUserInput ?? summary?.lastMessagePreview ?? '',
    });
  }
  setPending(id, count) {
    this.update(id, { pendingApprovalCount: count });
  }
  list(limit = 20) {
    return [...this.summaries.values()]
      .sort((a, b) => b.updatedAt.localeCompare(a.updatedAt))
      .slice(0, limit);
  }
  transcript(id, after, limit = 50) {
    if (!this.summaries.has(id))
      throw new BridgeError(404, 'CONVERSATION_NOT_FOUND', 'Unknown conversation');
    const items = this.tails.get(id)?.items ?? [];
    const start = after
      ? items.findIndex((i) => i.id === after) + 1
      : Math.max(0, items.length - limit);
    return items.slice(start, start + limit);
  }
  start() {
    this.scan();
    const changed = () => {
      if (this.debounce) return;
      this.debounce = setTimeout(() => {
        this.debounce = null;
        this.scan();
      }, 30);
    };
    try {
      this.watcher = watch(this.brainDir, { recursive: true }, changed);
      this.watcher.on('error', () => this.watcher.close());
    } catch {
      /* Polling also discovers a brain directory created after startup. */
    }
    this.poll = setInterval(changed, 1000);
    this.poll.unref();
  }
  close() {
    clearInterval(this.poll);
    clearTimeout(this.debounce);
    this.watcher?.close();
  }
  scan() {
    let root, entries;
    try {
      root = realpathSync(this.brainDir);
      entries = readdirSync(root, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      if (!entry.isDirectory()) continue;
      const path = join(root, entry.name, '.system_generated', 'logs', 'transcript.jsonl');
      try {
        if (realpathSync(path) === path) this.readTail(path, entry.name);
      } catch (err) {
        if (!['ENOENT', 'EACCES', 'EPERM', 'ENOTDIR'].includes(err.code)) throw err;
      }
    }
  }
  readTail(path, id) {
    const fd = openSync(path, 'r');
    try {
      const st = fstatSync(fd);
      if (!st.isFile()) return;
      let tail = this.tails.get(id);
      let resetPreview = false;
      if (!tail || tail.ino !== st.ino || st.size < tail.offset) {
        resetPreview = Boolean(tail?.lastText || tail?.lastTool);
        tail = { ino: st.ino, offset: 0, partial: Buffer.alloc(0), items: [] };
        this.tails.set(id, tail);
      }
      const added = [];
      while (tail.offset < st.size) {
        const buf = Buffer.allocUnsafe(Math.min(st.size - tail.offset, 65536));
        const n = readSync(fd, buf, 0, buf.length, tail.offset);
        if (!n) break;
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
      if (added.length || resetPreview || !this.summaries.has(id)) {
        this.update(id, {
          updatedAt: st.mtime.toISOString(),
          ...(resetPreview ? { lastMessagePreview: '' } : {}),
        });
        if (added.length) this.emit('transcript.delta', { conversationId: id, items: added });
      }
    } finally {
      closeSync(fd);
    }
  }
  async refresh(id) {
    if (!this.lsAddress || !this.csrfToken) return;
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
        const patch = {};
        if (states.includes(row.runState)) patch.runState = row.runState;
        for (const field of ['title', 'updatedAt', 'projectPath', 'lastMessagePreview'])
          if (typeof row[field] === 'string') patch[field] = redact(row[field]);
        if (!patch.title && typeof row.summary === 'string') patch.title = redact(row.summary);
        this.update(key, patch);
      }
    } catch {
      /* Official service is optional. Keep the hook and transcript index. */
    }
  }
  async agent(args) {
    try {
      const result = await this.exec('agentapi', args, { timeout: 30000, maxBuffer: 1024 * 1024 });
      if (result.code || result.exitCode)
        throw Object.assign(Error('agentapi failed'), { stderr: result.stderr });
      return String(result.stdout ?? '').trim();
    } catch (err) {
      const hint = args[0] === 'new-conversation' ? ' Configure the Sidecar projectId on the Mac.' : '';
      throw new BridgeError(503, 'AGENTAPI_UNAVAILABLE', 'agentapi unavailable.' + hint, {
        stderr: redact(String(err.stderr || err.message)),
      });
    }
  }
  async sendMessage(id, text) {
    if (typeof text !== 'string' || !text.trim()) throw invalid('Expected message text');
    await this.agent(['send-message', id, text]);
    return { ok: true, conversationId: id };
  }
  async createConversation(prompt, title) {
    if (typeof prompt !== 'string' || !prompt.trim()) throw invalid('Expected a prompt');
    const output = await this.agent(['new-conversation', prompt]);
    let id;
    try {
      const parsed = JSON.parse(output);
      id = parsed.conversationId ?? parsed.id;
    } catch {
      /* CLI may print plain text. */
    }
    if (!id) id = output.match(/\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b/i)?.[0];
    if (id)
      this.observe({ conversationId: id, conversationTitle: title, lastUserInput: prompt }, 'running');
    return { ok: true, ...(id ? { conversationId: id } : {}), output };
  }
}
