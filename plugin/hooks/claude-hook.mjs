import { readFileSync, realpathSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { postIpc } from './pre-tool-use.mjs';

const APPROVAL_TIMEOUT_MS = 155000;
const NOTIFICATION_TIMEOUT_MS = 2000;

export function normalizeClaudeHookInput(eventName, rawInput) {
  const { session_id, cwd, tool_name, tool_input, error, last_assistant_message } = rawInput;
  const session = {
    provider: 'claude',
    conversationId: session_id ? 'claude:' + session_id : '',
    cwd: cwd ?? '',
  };
  const toolCall = { name: tool_name, args: tool_input ?? {} };
  const failure = error == null ? {} : { error };

  switch (eventName) {
    case 'pre-tool-use': {
      const permissionMode = typeof rawInput.permission_mode === 'string'
        ? rawInput.permission_mode.trim()
        : '';
      return {
        ...session,
        workspacePaths: cwd ? [cwd] : [],
        ...(permissionMode ? { permissionMode } : {}),
        toolCall,
      };
    }
    case 'post-tool-use':
      return { ...session, toolCall, ...failure };
    case 'stop':
      return {
        ...session,
        terminationReason: error == null ? 'completed' : 'error',
        ...(typeof last_assistant_message === 'string' ? { summary: last_assistant_message } : {}),
        ...failure,
        fullyIdle: true,
      };
    default:
      return session;
  }
}

export function formatClaudePreToolOutput(bridgeReply) {
  if (!['allow', 'deny', 'ask'].includes(bridgeReply?.decision) ||
      typeof bridgeReply.reason !== 'string') return {};
  return {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: bridgeReply.decision,
      permissionDecisionReason: bridgeReply.reason,
    },
  };
}

function isObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function readHookInput(eventName) {
  const input = JSON.parse(readFileSync(0, 'utf8'));
  if (!isObject(input) || typeof input.session_id !== 'string' || !input.session_id.trim() ||
      (input.cwd != null && typeof input.cwd !== 'string')) {
    throw new Error('Invalid Claude hook input');
  }
  if (eventName !== 'stop' &&
      (typeof input.tool_name !== 'string' || !input.tool_name.trim() ||
       (input.tool_input != null && !isObject(input.tool_input)))) {
    throw new Error('Invalid Claude tool input');
  }
  return input;
}

function approvalTimeout() {
  const timeout = Number(process.env.AGY_REMOTE_HOOK_TIMEOUT_MS || APPROVAL_TIMEOUT_MS);
  if (!Number.isSafeInteger(timeout) || timeout < 1) throw new Error('Invalid approval timeout');
  return Math.min(timeout, APPROVAL_TIMEOUT_MS);
}

async function ensureSessionBridge() {
  const { ensureBridge } = await import('../sidecars/lan-bridge/src/daemon.mjs');
  // The daemon polls with unref'ed timers. Keep this one-shot process alive during startup.
  const keepAlive = setTimeout(() => {}, 7000);
  try {
    await ensureBridge();
  } finally {
    clearTimeout(keepAlive);
  }
}

async function run(eventName) {
  const pre = eventName === 'pre-tool-use';
  let reply;
  try {
    if (eventName === 'session-start') {
      await ensureSessionBridge();
    } else if (pre || eventName === 'post-tool-use' || eventName === 'stop') {
      const payload = normalizeClaudeHookInput(eventName, readHookInput(eventName));
      const timeout = pre ? approvalTimeout() : NOTIFICATION_TIMEOUT_MS;
      reply = await postIpc('/internal/hooks/' + eventName, payload, timeout);
    }
  } catch {
    // Claude Code keeps control when the bridge or hook input is unavailable.
  }
  process.stdout.write(JSON.stringify(pre ? formatClaudePreToolOutput(reply) : {}) + '\n');
}

const isMain = import.meta.main ??
  (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href);
if (isMain) await run(process.argv[2]);
