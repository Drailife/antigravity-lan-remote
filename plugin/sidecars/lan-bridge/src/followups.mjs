import { join } from 'node:path';
import { BridgeError, invalid } from './auth.mjs';
import { steer } from './steer.mjs';

function busy(message) {
  return new BridgeError(409, 'CONVERSATION_BUSY', message);
}

// 队列保存在桥接进程中，手机切到后台仍能投递。停止或关闭桥接时不再发送。
export class Followups {
  constructor(conversations) {
    this.c = conversations;
    this.queues = new Map();
  }
  engine(id) {
    return id.startsWith('codex:') ? this.c.codex : id.startsWith('dsh:') ? this.c.deepseek : this.c;
  }
  active(id) {
    return this.engine(id)?.activeRuns?.has(id) || this.c.agyRuns.has(id);
  }
  publish(id) {
    const q = this.queues.get(id);
    const engine = this.engine(id);
    if (engine?.summaries.has(id)) engine.update(id, { queuedCount: q?.items.length ?? 0, queueFailed: !!q?.failed });
  }
  clear(id) {
    if (this.queues.delete(id)) this.publish(id);
  }
  async submit(id, message, mode) {
    const engine = this.engine(id);
    const row = engine?.summaries.get(id);
    if (!row) throw busy('未找到会话');
    if (mode === 'clear') {
      this.clear(id);
      return { ok: true };
    }
    if (!['queue','restart','steer'].includes(mode)) throw invalid('Invalid delivery mode');
    if (row.runState === 'cancelling' || this.c.isStopping(id)) throw busy('正在停止任务');
    const running = this.active(id) || ['running','waiting_approval'].includes(row.runState);
    if (mode === 'steer') {
      if (!running) throw busy('本轮已结束，请重新发送');
      if (engine === this.c.codex && row.codexDesktop) {
        const turn = [...engine.tails.values()].find(t => t.id === id && t.turnId);
        if (!turn) throw busy('尚未取得当前轮次，请稍后重试或排队');
        return steer(join(engine.dir, 'app-server-control', 'app-server-control.sock'), id.slice(6), turn.turnId, message.text);
      }
      if (engine === this.c && row.agyStopMode === 'request') {
        const result = await this.c.callDesktopRelay('/send-message', { conversationId:id, message:message.text, asUser:true });
        if (!result.ok) throw busy('桌面端未确认收到追加消息');
        return { ok:true, forwarded:true };
      }
      throw busy('此会话不支持即时引导，请选择排队');
    }
    let q = this.queues.get(id);
    if (q?.failed) throw busy('队列发送失败，请先清除队列');
    if (mode === 'restart') {
      if (q || !this.active(id) || row.codexDesktop) throw busy('仅支持停止当前桥接启动且无排队消息的独立任务');
      await this.c.cancelConversation(id);
    }
    if (!q) {
      q = { items: [] };
      this.queues.set(id, q);
    }
    if (q.items.length >= 10) throw busy('当前会话最多排队 10 条');
    q.items.push(message);
    this.publish(id);
    return { ok:true, queued:true };
  }
  tick() {
    for (const [id,q] of this.queues) {
      if (q.sending || q.failed || this.active(id)) continue;
      const engine = this.engine(id);
      const row = engine?.summaries.get(id);
      if (!row || this.c.hiddenDesktopIds.has(id) || this.c.archivedIds.has(id)) {
        this.clear(id);
        continue;
      }
      if (row.runState !== 'idle') {
        if (engine === this.c && row.agyStopMode === 'request') void this.c.refresh(id).catch(() => {});
        continue;
      }
      q.sending = true;
      const item = q.items[0];
      this.c.sendMessage(id, item.text, {model:item.model}).then(() => {
        q.items.shift();
      }).catch(() => { q.failed = true; }).finally(() => {
        if (this.queues.get(id) !== q) return;
        q.sending = false;
        if (!q.items.length) this.clear(id);
        else this.publish(id);
      });
    }
  }
}
