import { once } from 'node:events';
import { join } from 'node:path';
import { BridgeError, invalid } from './auth.mjs';
import { setTimeout as sleep } from 'node:timers/promises';
import { validateClaudeOptions } from './claude.mjs';
import { interrupt, steer } from './steer.mjs';

function busy(message) {
  return new BridgeError(409, 'CONVERSATION_BUSY', message);
}

const pendingStops = new WeakMap();

export async function stopDesktop(c, id, expectedTurnId, next) {
  const pending = pendingStops.get(c.codex) ?? new Set();
  if (!c.codex || pending.has(id)) throw busy('桌面连接不可用或已有停止请求');
  pendingStops.set(c.codex, pending);
  pending.add(id);
  try {
    return await interruptAndResume(c.codex, id, expectedTurnId, next);
  } finally {
    pending.delete(id);
  }
}

async function interruptAndResume(engine, id, expectedTurnId, next) {
  const row = engine?.summaries.get(id);
  if (!id.startsWith('codex:') || !row?.codexDesktop || !expectedTurnId ||
      row.codexTurnId !== expectedTurnId || !['running', 'waiting_approval'].includes(row.runState))
    throw busy('桌面轮次已变更，请刷新会话');
  if (!engine.bin || engine.closed) throw busy('桌面连接不可用');
  const old = engine.activeRuns.get(id);
  const result = await interrupt(join(engine.dir, 'app-server-control', 'app-server-control.sock'),
    id.slice(6), expectedTurnId, process.platform === 'win32' ? engine.bin : undefined);
  // The daemon confirmed this exact turn was interrupted. A rollout may lag behind it.
  if (old) old.cancelled = true;
  engine.scan();
  const stopped = engine.summaries.get(id);
  if (stopped?.codexTurnId === expectedTurnId) {
    for (const tail of engine.tails.values()) {
      if (tail.id === id && tail.turnId === expectedTurnId) tail.turnId = undefined;
    }
    engine.update(id, { runState: 'idle', codexTurnId: undefined });
  }
  if (!next) return { ...result, conversationId: id };
  // 等待旧的远程 CLI 退出。只允许在原线程空闲时发送一次。
  for (let i = 0; old && engine.activeRuns.get(id) === old && i < 20; i++) await sleep(100);
  engine.scan();
  const current = engine.summaries.get(id);
  if (engine.closed || engine.activeRuns.has(id) || !current?.codexDesktop ||
      current.codexTurnId || current.runState !== 'idle' || !engine.desktopIds.has(id))
    throw busy('已中断，但未确认会话空闲，新消息未发送');
  return engine.sendMessage(id, next.text, next.model);
}

export async function followup(c, id, text, model, mode, expectedTurnId, rawPreview, permissionMode) {
  if (mode === 'takeover') return stopDesktop(c, id, expectedTurnId, { text, model });
  if (!['restart', 'steer', 'append'].includes(mode)) throw invalid('不支持此发送方式，请更新客户端');
  const engine = id.startsWith('codex:') ? c.codex : id.startsWith('dsh:') ? c.deepseek : id.startsWith('claude:') ? c.claude : c;
  const row = engine?.summaries.get(id);
  if (mode === 'append') {
    if (engine !== c || c.agyRuns.has(id) || c.sessionSource.get(id) === 'cli')
      throw busy('此会话不支持运行中追加消息');
    if (!row) throw busy('会话不存在，请刷新后重试');
    if (row.runState === 'idle') return c.sendMessage(id, text, { model });
    if (!['running', 'waiting_approval'].includes(row.runState)) throw busy('当前状态暂不可追加，请稍后重试');
    return c.appendDesktopMessage(id, text, rawPreview || text, model);
  }
  if (!row || !['running', 'waiting_approval'].includes(row.runState)) throw busy('本轮已结束，请重新发送');
  if (mode === 'steer') {
    if (engine !== c.codex || !row.codexDesktop) throw busy('此会话不支持即时引导');
    const turn = row.codexTurnId ?? [...engine.tails.values()].find(t => t.id === id && t.turnId)?.turnId;
    if (!turn) throw busy('尚未取得当前轮次，请稍后重试');
    if (expectedTurnId != null && expectedTurnId !== '' && expectedTurnId !== turn)
      throw busy('桌面轮次已变更，请刷新会话');
    const windows = process.platform === 'win32';
    if (windows && !engine.bin) throw busy('未找到 Codex 桌面连接工具');
    return steer(join(engine.dir, 'app-server-control', 'app-server-control.sock'), id.slice(6), turn, text, windows ? engine.bin : undefined);
  }

  // 仅在本次请求内等待旧进程退出，超时后不再投递。
  const runs = engine === c ? c.agyRuns : engine.activeRuns;
  const run = runs.get(id);
  if (!run || run.cancelled || row.codexDesktop) throw busy('仅支持停止当前桥接启动的独立任务');
  if (id.startsWith('claude:')) validateClaudeOptions({ permissionMode });
  c.cancelConversation(id);
  try {
    await once(run.child, 'close', { signal: AbortSignal.timeout(5000) });
  } catch {
    throw busy('未确认进程退出，新消息未发送');
  }
  if (runs.has(id) || engine.summaries.get(id)?.runState !== 'idle') throw busy('会话未空闲，新消息未发送');
  return c.sendMessage(id, text, { model, permissionMode: permissionMode === '' ? undefined : permissionMode });
}
