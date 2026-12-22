import { readFileSync, realpathSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { postIpc } from './pre-tool-use.mjs';

const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const isText = (value) => typeof value === 'string' && value.trim().length > 0;

export function normalizeCodexHookInput(eventName, rawInput) {
  if (!isObject(rawInput)) throw new TypeError('Expected a Codex hook object');
  const id = [rawInput.session_id, rawInput.thread_id, rawInput.conversation_id].find(isText);
  if (!id) throw new TypeError('Missing Codex session identifier');
  const cwd = typeof rawInput.cwd === 'string' ? rawInput.cwd : '';
  const payload = { provider: 'codex', conversationId: 'codex:' + id, cwd };
  if (eventName === 'session-start') return payload;

  const error = rawInput.error;
  if (eventName === 'stop') {
    if (isText(error) || isObject(error)) payload.error = error;
    payload.terminationReason =
      [rawInput.termination_reason, rawInput.terminationReason].find(isText) ??
      (payload.error ? 'error' : 'completed');
    const summary = [rawInput.summary, rawInput.last_assistant_message].find(isText);
    if (summary) payload.summary = summary;
    payload.fullyIdle = true;
    return payload;
  }

  if (eventName !== 'pre-tool-use' && eventName !== 'post-tool-use') {
    throw new TypeError('Unknown Codex hook event');
  }
  if (!isText(rawInput.tool_name)) throw new TypeError('Missing Codex tool name');
  const args = rawInput.tool_input ?? {};
  if (eventName === 'pre-tool-use') {
    if (!isObject(args)) throw new TypeError('Expected Codex tool arguments to be an object');
    payload.workspacePaths = cwd ? [cwd] : [];
    const permissionMode = [rawInput.permission_mode, rawInput.permissionMode].find(isText);
    const approvalPolicy = [rawInput.approval_policy, rawInput.approvalPolicy].find(isText);
    if (permissionMode) payload.permissionMode = permissionMode.trim();
    if (approvalPolicy) payload.approvalPolicy = approvalPolicy.trim();
  } else if (isText(error) || isObject(error)) {
    payload.error = error;
  }
  payload.toolCall = { name: rawInput.tool_name, args: isObject(args) ? args : {} };
  return payload;
}

export function formatCodexPreToolOutput(bridgeReply) {
  const decision = bridgeReply?.decision;
  if (decision !== 'allow' && decision !== 'deny') return {};
  return {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: decision,
      permissionDecisionReason: typeof bridgeReply.reason === 'string' ? bridgeReply.reason : '',
    },
  };
}

async function runCodexHook(eventName) {
  if (eventName === 'session-start') {
    const { ensureBridge } = await import('../sidecars/lan-bridge/src/daemon.mjs');
    // ensureBridge polls with unref'ed timers. Keep this hook alive until it releases the startup lock.
    const keepAlive = setInterval(() => {}, 1000);
    try {
      await ensureBridge();
    } finally {
      clearInterval(keepAlive);
    }
    return {};
  }

  const payload = normalizeCodexHookInput(eventName, JSON.parse(readFileSync(0, 'utf8')));
  const pre = eventName === 'pre-tool-use';
  const timeout = pre ? Number(process.env.AGY_REMOTE_HOOK_TIMEOUT_MS || 155000) : 2000;
  const reply = await postIpc('/internal/hooks/' + eventName, payload, timeout);
  return pre ? formatCodexPreToolOutput(reply) : {};
}

const isMain = import.meta.main ??
  (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href);
if (isMain) {
  const event = process.argv[2];
  let result;
  try {
    result = await runCodexHook(event);
  } catch {
    result = event === 'pre-tool-use' ? formatCodexPreToolOutput() : {};
  }
  process.stdout.write(JSON.stringify(result) + '\n');
}
