import { once } from 'node:events';
import { join } from 'node:path';
import { BridgeError, invalid } from './auth.mjs';
import { steer } from './steer.mjs';

function busy(message) {
  return new BridgeError(409, 'CONVERSATION_BUSY', message);
}

export async function followup(c, id, text, model, mode) {
  if (!['restart', 'steer'].includes(mode)) throw invalid('不支持此发送方式，请更新客户端');
  const engine = id.startsWith('codex:') ? c.codex : id.startsWith('dsh:') ? c.deepseek : id.startsWith('claude:') ? c.claude : c;
  const row = engine?.summaries.get(id);
  if (!row || !['running', 'waiting_approval'].includes(row.runState)) throw busy('本轮已结束，请重新发送');
  if (mode === 'steer') {
    if (engine !== c.codex || !row.codexDesktop) throw busy('此会话不支持即时引导');
    const turn = [...engine.tails.values()].find(t => t.id === id && t.turnId);
    if (!turn) throw busy('尚未取得当前轮次，请稍后重试');
    const windows = process.platform === 'win32';
    if (windows && !engine.bin) throw busy('未找到 Codex 桌面连接工具');
    return steer(join(engine.dir, 'app-server-control', 'app-server-control.sock'), id.slice(6), turn.turnId, text, windows ? engine.bin : undefined);
  }

  // 仅在本次请求内等待旧进程退出，超时后不再投递。
  const runs = engine === c ? c.agyRuns : engine.activeRuns;
  const run = runs.get(id);
  if (!run || run.cancelled || row.codexDesktop) throw busy('仅支持停止当前桥接启动的独立任务');
  c.cancelConversation(id);
  try {
    await once(run.child, 'close', { signal: AbortSignal.timeout(5000) });
  } catch {
    throw busy('未确认进程退出，新消息未发送');
  }
  if (runs.has(id) || engine.summaries.get(id)?.runState !== 'idle') throw busy('会话未空闲，新消息未发送');
  return c.sendMessage(id, text, { model });
}
