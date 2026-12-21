import { randomUUID } from 'node:crypto';
import { statSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve, relative, isAbsolute } from 'node:path';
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
function outside(path, cwd, roots) {
  if (!path || !roots.length) return false;
  const target = resolve(cwd || roots[0], path);
  return roots.every((root) => {
    const rel = relative(resolve(root), target);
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
      for (const id of this.pending.keys())
        this.resolve(id, 'ask', 'Switched to Desk Mode', 'mac', 'deferred_to_mac');
    this.emit('mode.changed', { mode });
    return { mode, deferredCount };
  }
  request(hook, signal) {
    const toolName = hook.toolCall?.name;
    if (!toolName || typeof toolName !== 'string') {
      if (this.mode === 'desk') return { decision: 'ask', reason: 'Desk mode active' };
      if (this.requireOnlineClient && !this.online())
        return { decision: 'ask', reason: 'No remote client online' };
      throw invalid('Missing toolCall.name');
    }
    const args = hook.toolCall.args ?? {};
    const commandTool = ['run_command', 'execute_command', 'bash', 'shell', 'terminal'].includes(
      toolName
    );
    const command = args.CommandLine ?? args.command ?? '';
    const path = args.TargetFile ?? args.Path ?? args.path ?? args.target_file ?? args.file_path ?? '';
    if (typeof path !== 'string' || typeof command !== 'string')
      throw invalid('Expected text command or path');
    const target = command || path;
    const roots = (hook.workspacePaths ?? []).filter((p) => typeof p === 'string');
    const project = [hook.cwd, ...roots].find((p) => Object.hasOwn(this.rules.projectOverrides, p));
    const override = this.rules.projectOverrides[project] ?? {};
    const patterns = (key) => [...this.rules[key], ...(override[key] ?? [])];
    const matches = (pattern) => new RegExp(pattern).test(target);
    if (patterns('denyCommandPatterns').some(matches))
      return { decision: 'deny', reason: 'Blocked by LAN Remote policy' };
    if (override.respectHostTurboMode ?? this.rules.respectHostTurboMode) {
      const turbo = this.hostTurboState();
      if (turbo.allTools || (commandTool && turbo.commands)) {
        return {
          decision: 'allow',
          reason: 'Antigravity Turbo mode active',
        };
      }
    }
    const readOnly =
      (override.autoAllowReadOnly ?? this.rules.autoAllowReadOnly) &&
      (override.readOnlyTools ?? this.rules.readOnlyTools).includes(toolName);
    const allowed =
      commandTool &&
      command &&
      patterns('allowCommandPatterns').some(
        (p) => matches(p) && (!defaults.allowCommandPatterns.includes(p) || defaultReadOnly(command))
      );
    if (readOnly || allowed) return { decision: 'allow', reason: 'Auto-allowed by LAN Remote rule' };
    const writing = /write|edit|replace|patch|delete|create/i.test(toolName);
    const highRiskCommand = patterns('highRiskPatterns').some(matches);
    const high = highRiskCommand || (writing && outside(path, hook.cwd, roots));
    if ((override.autoApproveSafe ?? this.rules.autoApproveSafe) && !highRiskCommand) {
      return { decision: 'allow', reason: 'Auto-approved non-high-risk action' };
    }
    if (this.mode === 'desk') return { decision: 'ask', reason: 'Desk mode active' };
    if (this.requireOnlineClient && !this.online())
      return { decision: 'ask', reason: 'No remote client online' };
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
      const expire = () =>
        this.resolve(approval.id, 'ask', 'Approval timed out; deferred to Mac', null, 'expired');
      const abort = () =>
        this.resolve(approval.id, 'ask', 'Hook disconnected', null, 'deferred_to_mac');
      this.pending.set(approval.id, {
        approval,
        command: commandTool && command,
        finish,
        timer: setTimeout(expire, this.approvalTimeoutMs),
        cleanup: () => signal?.removeEventListener('abort', abort),
      });
      signal?.addEventListener('abort', abort, { once: true });
      this.emit('approval.requested', approval);
      if (signal?.aborted) abort();
    });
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
      this.resolve(id, 'ask', 'Approval timed out; deferred to Mac', null, 'expired');
      throw new BridgeError(409, 'APPROVAL_ALREADY_RESOLVED', 'Approval expired');
    }
    if (rememberRule === true && decision === 'allow') {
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
    const result = {
      ...entry.approval,
      status,
      decision,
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
