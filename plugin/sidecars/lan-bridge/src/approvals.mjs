import { randomUUID } from 'node:crypto';
import { realpathSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, isAbsolute, join, relative, resolve } from 'node:path';
import { BridgeError, invalid, readJson, saveJson } from './auth.mjs';

const defaults = {
  autoAllowReadOnly: true,
  respectHostTurboMode: true,
  autoApproveSafe: false,
  readOnlyTools: [
    'read_file',
    'view_file',
    'list_dir',
    'find_by_name',
    'grep_search',
    'search_web',
    'update_focus',
    'update_steps',
    'list_resources',
    'read_resource',
    'view_file_outline',
    'view_code_item',
    'command_status',
    'read_terminal',
    'read_url_content',
    'manage_task',
    'manage_subagents',
    'invoke_subagent',
    'define_subagent',
    'send_message',
    'schedule',
    'ask_question',
    'search_marketplace',
    'list_plugin_accounts',
    'notify_user',
    'task_boundary',
    'mcp_agy-fast_fast_batch_search',
    'mcp_agy-fast_fast_quick_outline',
    'mcp_agy-fast_fast_read_slices',
    'Read',
    'Glob',
    'Grep',
    'LS',
    'WebSearch',
    'WebFetch',
    'TodoRead',
    'TaskGet',
    'TaskList',
    'Agent',
    'Task',
    'TaskCreate',
    'TaskUpdate',
    'TaskOutput',
    'TaskStop',
    'TodoWrite',
    'Skill',
    'ToolSearch',
    'AskUserQuestion',
    'EnterPlanMode',
    'ExitPlanMode',
    'ListMcpResourcesTool',
    'ReadMcpResourceTool',
  ],
  allowCommandPatterns: ['^git\\s+(status|diff|log|branch|show)\\b', '^(ls|pwd|whoami|date|which)\\b'],
  denyCommandPatterns: ['rm\\s+-rf\\s+/($|\\s)', ':\\(\\)\\{\\s*:\\|:\\&\\s*\\};:'],
  highRiskPatterns: [
    'rm\\s+-rf',
    'git\\s+push\\s+.*--force',
    '\\bsudo\\b',
    'chmod\\s+-R\\s+777',
    'mkfs\\b',
    'dd\\s+if=',
  ],
  projectOverrides: {},
};
const patternKeys = ['allowCommandPatterns', 'denyCommandPatterns', 'highRiskPatterns'];
const decisions = new Map([
  ['allow', 'approved'],
  ['deny', 'denied'],
  ['ask', 'deferred_to_mac'],
]);
const record = (v) => v && typeof v === 'object' && !Array.isArray(v);
function validate(rules, override = false) {
  if (!record(rules)) throw invalid('Expected rules object');
  for (const [key, value] of Object.entries(rules)) {
    if (patternKeys.includes(key)) {
      if (!Array.isArray(value) || value.length > 100) throw invalid('Expected at most 100 patterns');
      for (const p of value) {
        if (typeof p !== 'string' || p.length > 256) throw invalid('Invalid pattern length');
        try {
          new RegExp(p);
        } catch {
          throw invalid('Invalid regular expression in ' + key);
        }
      }
    } else if (key === 'readOnlyTools') {
      if (!Array.isArray(value) || !value.every((s) => typeof s === 'string'))
        throw invalid('Expected tool names');
    } else if (key === 'autoAllowReadOnly' || key === 'respectHostTurboMode' || key === 'autoApproveSafe') {
      if (typeof value !== 'boolean') throw invalid('Expected boolean');
    } else if (!override && key === 'projectOverrides' && record(value)) {
      for (const project of Object.values(value)) validate(project, true);
    } else throw invalid('Unexpected rule field: ' + key);
  }
}
const credential = '(?:TOKEN|API_KEY|SECRET|PASSWORD|PASSWD|PRIVATE_KEY|ACCESS_KEY)';
const assignment = new RegExp(credential + '\\s*=\\s*(?:"[^"]*"|\\x27[^\\x27]*\\x27|\\S+)', 'gi');
const secretKey = new RegExp(credential + '$', 'i');
export function redact(text) {
  return text
    .replace(assignment, '[REDACTED]')
    .replace(
      /Bearer\s+[A-Za-z0-9._-]+|sk-[A-Za-z0-9_-]{10,}|ghp_[A-Za-z0-9]{10,}|AIza[A-Za-z0-9_-]{10,}/gi,
      '[REDACTED]'
    );
}
function cleanArgs(value) {
  if (typeof value === 'string') return redact(value);
  if (Array.isArray(value)) return value.map(cleanArgs);
  if (!record(value)) return value;
  return Object.fromEntries(
    Object.entries(value).map(([k, v]) => [k, secretKey.test(k) ? '[REDACTED]' : cleanArgs(v)])
  );
}
// The shipped prefix patterns describe command families. Limit their automatic
// approval to ordinary read-only invocations. User-defined regexes stay explicit.
function defaultReadOnly(command) {
  if (!/^[a-zA-Z0-9_./ \t-]+$/.test(command)) return false;
  const [program, sub, ...args] = command.trim().split(/\s+/);
  if (program === 'date') return !sub;
  if (program !== 'git') return ['ls', 'pwd', 'whoami', 'which'].includes(program);
  if (!['status', 'diff', 'log', 'branch', 'show'].includes(sub)) return false;
  if (sub === 'branch')
    return args.every((a) => ['-a', '-r', '-v', '-vv', '--list', '--show-current'].includes(a));
  return args.every(
    (a) =>
      !a.startsWith('-') ||
      [
        '-s',
        '-b',
        '-sb',
        '--short',
        '--stat',
        '--cached',
        '--staged',
        '--oneline',
        '--',
        '--name-only',
      ].includes(a)
  );
}
function canonicalPath(inputPath) {
  let current = resolve(inputPath);
  const missing = [];
  while (true) {
    try {
      const real = realpathSync(current);
      return missing.length ? join(real, ...missing.reverse()) : real;
    } catch {
      const parent = dirname(current);
      if (parent === current) return resolve(inputPath);
      missing.push(basename(current));
      current = parent;
    }
  }
}
function outside(path, cwd, roots) {
  if (!path || !roots.length) return false;
  const target = canonicalPath(resolve(cwd || roots[0], path));
  return roots.every((root) => {
    const rel = relative(canonicalPath(root), target);
    return rel === '..' || rel.startsWith('../') || isAbsolute(rel);
  });
}

export class Approvals {
  constructor({
    dataDir,
    online,
    emit,
    approvalTimeoutMs = 120000,
    requireOnlineClient = true,
    hostConfigPath = process.env.ANTIGRAVITY_CONFIG_PATH ?? join(homedir(), '.gemini/config/config.json'),
  }) {
    Object.assign(this, { online, emit, approvalTimeoutMs, requireOnlineClient, hostConfigPath });
    this.path = join(dataDir, 'rules.json');
    this.rules = { ...defaults, ...readJson(this.path, {}) };
    validate(this.rules);
    this.mode = 'remote';
    this.pending = new Map();
    this.recent = [];
    this.hostConfigCache = { mtimeMs: -1, state: { allTools: false, commands: false } };
    this.regexCache = new Map();
  }
  compilePattern(pattern) {
    let re = this.regexCache.get(pattern);
    if (!re) {
      re = new RegExp(pattern);
      if (this.regexCache.size > 512) this.regexCache.clear();
      this.regexCache.set(pattern, re);
    }
    return re;
  }
  hostTurboState() {
    if (!this.hostConfigPath) return { allTools: false, commands: false };
    let mtimeMs;
    try {
      mtimeMs = statSync(this.hostConfigPath).mtimeMs;
    } catch {
      this.hostConfigCache = { mtimeMs: -1, state: { allTools: false, commands: false } };
      return this.hostConfigCache.state;
    }
    if (this.hostConfigCache.mtimeMs === mtimeMs) return this.hostConfigCache.state;
    const cfg = readJson(this.hostConfigPath, {});
    const settings = record(cfg?.userSettings) ? cfg.userSettings : {};
    const preset = typeof settings.permissionPreset === 'string' ? settings.permissionPreset : '';
    const autoExec =
      typeof settings.autoExecutionPolicy === 'string' ? settings.autoExecutionPolicy : '';
    const state = {
      allTools: preset === 'AGENT_PERMISSION_PRESET_TURBO' || /_TURBO$/i.test(preset),
      commands: /_(?:EAGER|TURBO)$/i.test(autoExec),
    };
    this.hostConfigCache = { mtimeMs, state };
    return state;
  }
  isHostTurboActive() {
    const state = this.hostTurboState();
    return state.allTools || state.commands;
  }
  updateRules(patch) {
    validate(patch);
    const next = { ...this.rules, ...patch };
    saveJson(this.path, next);
    this.rules = next;
    this.regexCache.clear();
    return next;
  }
  list(status = 'pending') {
    if (status === 'recent') return this.recent;
    const pending = Array.from(this.pending.values(), (entry) => entry.approval);
    if (status === 'all') return [...pending, ...this.recent];
    if (status !== 'pending') throw invalid('Unknown approval status');
    return pending;
  }
  setMode(mode, deferPending = true) {
    if (!['desk', 'remote'].includes(mode) || typeof deferPending !== 'boolean')
      throw invalid('Invalid mode');
    this.mode = mode;
    const deferredCount = mode === 'desk' && deferPending ? this.pending.size : 0;
    if (deferredCount)
      for (const [id, entry] of this.pending)
        this.resolve(id, entry.fallbackDecision, 'Switched to Desk Mode', 'mac', 'deferred_to_mac');
    this.emit('mode.changed', { mode });
    return { mode, deferredCount };
  }
  request(hook, signal) {
    const provider = typeof hook.provider === 'string' && hook.provider ? hook.provider : 'antigravity';
    const supportsPassthrough = provider === 'claude' || provider === 'codex';
    const fallbackDecision = supportsPassthrough ? 'passthrough' : 'ask';
    const toolName = hook.toolCall?.name;
    if (!toolName || typeof toolName !== 'string') {
      if (this.mode === 'desk') return { decision: fallbackDecision, reason: 'Desk mode active' };
      if (this.requireOnlineClient && !this.online())
        return { decision: fallbackDecision, reason: 'No remote client online' };
      throw invalid('Missing toolCall.name');
    }
    const args = hook.toolCall.args ?? {};
    const commandTool = ['run_command', 'execute_command', 'bash', 'Bash', 'shell', 'shell_command', 'exec', 'terminal'].includes(
      toolName
    );
    const command = args.CommandLine ?? args.command ?? '';
    const path =
      args.TargetFile ?? args.Path ?? args.path ?? args.target_file ?? args.file_path ?? args.notebook_path ?? '';
    if (typeof path !== 'string' || typeof command !== 'string')
      throw invalid('Expected text command or path');
    let targetPaths = [];
    if (path) {
      targetPaths = [path];
    } else if (
      Array.isArray(args.edits) &&
      args.edits.every((edit) => typeof edit?.path === 'string' && edit.path.length > 0)
    ) {
      targetPaths = args.edits.map((edit) => edit.path);
    }
    const target = command || path || targetPaths.join(', ');
    const matchTargets = [command, ...targetPaths].filter(Boolean);
    const roots = (hook.workspacePaths ?? []).filter((p) => typeof p === 'string');
    const project = [hook.cwd, ...roots].find((p) => Object.hasOwn(this.rules.projectOverrides, p));
    const override = this.rules.projectOverrides[project] ?? {};
    const patterns = (key) => [...this.rules[key], ...(override[key] ?? [])];
    const matches = (pattern) => {
      const re = this.compilePattern(pattern);
      return matchTargets.some((value) => re.test(value));
    };
    if (patterns('denyCommandPatterns').some(matches))
      return { decision: 'deny', reason: 'Blocked by LAN Remote policy' };

    const writing = /write|edit|replace|patch|delete|create|notebookedit/i.test(toolName);
    const isDelete = /delete/i.test(toolName);
    const highRiskCommand = patterns('highRiskPatterns').some(matches);
    const isWorkspaceEscape = writing && targetPaths.some((p) => outside(p, hook.cwd, roots));
    const isSafeInWorkspaceEdit =
      writing &&
      !isDelete &&
      !commandTool &&
      !highRiskCommand &&
      targetPaths.length > 0 &&
      roots.length > 0 &&
      !isWorkspaceEscape;
    const high = highRiskCommand || isWorkspaceEscape;

    if (override.respectHostTurboMode ?? this.rules.respectHostTurboMode) {
      if (provider === 'antigravity') {
        const turbo = this.hostTurboState();
        if (turbo.allTools || (commandTool && turbo.commands)) {
          return { decision: 'allow', reason: 'Antigravity Turbo mode active' };
        }
      } else if (provider === 'claude') {
        const pm = typeof hook.permissionMode === 'string' ? hook.permissionMode : '';
        if (pm === 'bypassPermissions')
          return { decision: 'passthrough', reason: 'Claude Code bypassPermissions mode active' };
        if (pm === 'dontAsk')
          return { decision: 'passthrough', reason: 'Claude Code dontAsk mode active' };
        if (pm === 'acceptEdits' && isSafeInWorkspaceEdit)
          return { decision: 'passthrough', reason: 'Claude Code acceptEdits mode active' };
      } else if (provider === 'codex') {
        const pm = typeof hook.permissionMode === 'string' ? hook.permissionMode : '';
        const ap = typeof hook.approvalPolicy === 'string' ? hook.approvalPolicy : '';
        if (pm === 'bypassPermissions' || ap === 'never')
          return { decision: 'passthrough', reason: 'Codex approval bypass active' };
      }
    }
    const readOnly =
      (override.autoAllowReadOnly ?? this.rules.autoAllowReadOnly) &&
      (override.readOnlyTools ?? this.rules.readOnlyTools).includes(toolName);
    const allowed =
      commandTool &&
      command &&
      patterns('allowCommandPatterns').some(
        (p) => this.compilePattern(p).test(command) && (!defaults.allowCommandPatterns.includes(p) || defaultReadOnly(command))
      );
    if (readOnly || allowed) {
      if (supportsPassthrough) return { decision: 'passthrough', reason: 'Auto-passed by LAN Remote rule' };
      return { decision: 'allow', reason: 'Auto-allowed by LAN Remote rule' };
    }
    if ((override.autoApproveSafe ?? this.rules.autoApproveSafe) && !high) {
      return { decision: 'allow', reason: 'Auto-approved non-high-risk action' };
    }
    if (this.mode === 'desk' || (this.requireOnlineClient && !this.online())) {
      const reason = this.mode === 'desk' ? 'Desk mode active' : 'No remote client online';
      if (provider === 'antigravity' && isSafeInWorkspaceEdit)
        return { decision: 'allow', reason: 'Workspace edit allowed while ' + reason.toLowerCase() };
      return { decision: fallbackDecision, reason };
    }
    const safeArgs = cleanArgs(args);
    const preview = redact(target || toolName + ' ' + JSON.stringify(safeArgs)).slice(0, 240);
    const now = Date.now();
    const approval = {
      id: 'apr_' + randomUUID(),
      conversationId: hook.conversationId ?? '',
      conversationTitle: redact(
        hook.conversationTitle ?? hook.lastUserInput ?? hook.conversationId ?? ''
      ),
      stepIdx: hook.stepIdx ?? 0,
      toolName,
      riskLevel: high ? 'high' : commandTool || writing ? 'medium' : 'low',
      summary: preview,
      redactedPreview: preview,
      cwd: redact(hook.cwd ?? ''),
      args: safeArgs,
      status: 'pending',
      createdAt: new Date(now).toISOString(),
      expiresAt: new Date(now + this.approvalTimeoutMs).toISOString(),
      resolvedAt: null,
      resolvedBy: null,
      decision: null,
    };
    return new Promise((finish) => {
      const expire = () => this.expire(approval.id, entry);
      const abort = () =>
        this.resolve(approval.id, entry.fallbackDecision, 'Hook disconnected', null, 'deferred_to_mac');
      const entry = {
        approval,
        command: commandTool && command,
        fallbackDecision,
        finish,
        timer: setTimeout(expire, this.approvalTimeoutMs),
        cleanup: () => signal?.removeEventListener('abort', abort),
      };
      this.pending.set(approval.id, entry);
      signal?.addEventListener('abort', abort, { once: true });
      this.emit('approval.requested', approval);
      if (signal?.aborted) abort();
    });
  }
  expire(id, entry) {
    this.resolve(id, entry.fallbackDecision, 'Approval timed out; deferred to Mac', null, 'expired');
  }
  decide(id, { decision, reason, rememberRule }, by) {
    const entry = this.pending.get(id);
    if (!entry) {
      if (this.recent.some((a) => a.id === id))
        throw new BridgeError(409, 'APPROVAL_ALREADY_RESOLVED', 'Approval already resolved');
      throw new BridgeError(404, 'APPROVAL_NOT_FOUND', 'Unknown approval');
    }
    if (!decisions.has(decision) || (reason != null && typeof reason !== 'string'))
      throw invalid('Invalid approval decision');
    if (Date.now() >= Date.parse(entry.approval.expiresAt)) {
      this.expire(id, entry);
      throw new BridgeError(409, 'APPROVAL_ALREADY_RESOLVED', 'Approval expired');
    }
    if (rememberRule === true && decision === 'allow') {
      if (entry.command && redact(entry.command) !== entry.command) {
        throw invalid('包含敏感信息的命令不支持保存为自动规则，请使用单次批准');
      }
      const key = entry.command ? 'allowCommandPatterns' : 'readOnlyTools';
      const value = entry.command
        ? '^' +
          (typeof RegExp.escape === 'function'
            ? RegExp.escape(entry.command)
            : entry.command
                .replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
                .replace(/\n/g, '\\n')
                .replace(/\r/g, '\\r')
                .replace(/\u2028/g, '\\u2028')
                .replace(/\u2029/g, '\\u2029')) +
          '$'
        : entry.approval.toolName;
      this.updateRules({ [key]: [...new Set([...this.rules[key], value])] });
    }
    return this.resolve(
      id,
      decision,
      reason || { allow: 'Approved', deny: 'Denied', ask: 'Deferred to Mac' }[decision],
      by,
      decisions.get(decision)
    );
  }
  resolve(id, decision, reason, resolvedBy, status) {
    const entry = this.pending.get(id);
    if (!entry) return;
    this.pending.delete(id);
    clearTimeout(entry.timer);
    entry.cleanup();
    const publicDecision = decision === 'passthrough' ? 'ask' : decision;
    const result = {
      ...entry.approval,
      status,
      decision: publicDecision,
      resolvedBy,
      resolvedAt: new Date().toISOString(),
    };
    this.recent.unshift(result);
    if (this.recent.length > 50) this.recent.pop();
    entry.finish({ decision, reason });
    this.emit('approval.resolved', result);
    return result;
  }
}
