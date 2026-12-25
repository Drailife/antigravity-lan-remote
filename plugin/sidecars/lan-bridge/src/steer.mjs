import { spawn } from 'node:child_process';
import { Duplex } from 'node:stream';
import { request } from 'node:http';
import { randomBytes, createHash } from 'node:crypto';
import { Peer } from './ws-server.mjs';
import { BridgeError } from './auth.mjs';

// 只连接本机 Codex 控制套接字，不开放新的网络监听端口。
export function steer(socketPath, threadId, expectedTurnId, text, proxyBin) {
  return control(socketPath, threadId, expectedTurnId, text, proxyBin, false);
}

export function interrupt(socketPath, threadId, expectedTurnId, proxyBin) {
  return control(socketPath, threadId, expectedTurnId, null, proxyBin, true);
}

export function openDesktopThread(socketPath, threadId, fork, proxyBin) {
  return control(socketPath, threadId, null, null, proxyBin, false, fork ? 'thread/fork' : 'thread/resume');
}

// 项目操作在同一个官方连接内依次执行，先核实新线程，再发送首条消息。
export function projectSession(socketPath, proxyBin, steps, timeoutMs) {
  return control(socketPath, null, null, null, proxyBin, false, null, steps, timeoutMs);
}

function control(socketPath, threadId, expectedTurnId, text, proxyBin, stopping, threadMethod, steps, sessionTimeout = 40000) {
  return new Promise((resolve, reject) => {
    const key = randomBytes(16).toString('base64');
    const accept = createHash('sha1').update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
    // Windows 的 Node 无法直接打开 AF_UNIX，通过官方 CLI 透明传输 WebSocket 字节。
    let child;
    const transport = proxyBin ? {
      createConnection() {
        child = spawn(proxyBin, ['app-server', 'proxy', '--sock', socketPath],
          { windowsHide: true, stdio: ['pipe', 'pipe', 'ignore'] });
        const pipe = Duplex.from({ readable: child.stdout, writable: child.stdin });
        child.on('error', err => pipe.destroy(err));
        return pipe;
      },
    } : { socketPath, agent: false };
    const req = request({ ...transport, path: '/', headers: {
      Host: 'localhost', Upgrade: 'websocket', Connection: 'Upgrade',
      'Sec-WebSocket-Version': '13', 'Sec-WebSocket-Key': key,
    }});
    let socket, finished = false;
    let poll;
    // Windows 桌面服务可能已创建分支，经过十多秒才通过 CLI 代理返回 ID。
    const timeoutMs = steps ? sessionTimeout : stopping ? 5000 : threadMethod && proxyBin ? 30000 : 10000;
    const timedOut = steps ? '桌面请求超时，请刷新列表确认结果后再重试'
      : threadMethod ? '连接超时，请先刷新会话列表确认结果'
      : stopping ? '未确认中断，请刷新会话，新消息未发送' : '引导请求超时，请先核对会话再重试';
    const failure = steps ? 'CODEX_PROJECT_FAILED' : threadMethod ? 'THREAD_OPEN_FAILED'
      : stopping ? 'INTERRUPT_FAILED' : 'STEER_FAILED';
    const timer = setTimeout(() => finish(timedOut), timeoutMs);
    function finish(error, value, code) {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      clearTimeout(poll);
      socket?.destroy();
      req.destroy();
      child?.kill();
      if (error) reject(new BridgeError(409, code ?? failure, error));
      else if (threadMethod || steps) resolve(value);
      else resolve(stopping ? { ok: true, cancelled: true } : { ok: true, steered: true });
    }
    const offline = () => finish('无法连接 Codex 桌面服务');
    req.on('error', offline).on('close', () => { if (!socket) offline(); }).on('response', offline);
    req.on('upgrade', (streamResponse, stream, head) => {
      socket = stream;
      if (streamResponse.headers['sec-websocket-accept'] !== accept) return offline();
      let requestId = 1;
      let pendingMethod = 'initialize';
      let interruptAccepted = false;
      const send = (method, params) => {
        pendingMethod = method;
        peer.send(JSON.stringify({ id: ++requestId, method, params }));
      };
      // 只读取最新一轮的状态，避免加载长对话正文。
      const latest = () => send('thread/turns/list', { threadId, limit: 1, itemsView: 'notLoaded' });
      const peer = new Peer(stream, raw => {
        let msg;
        try { msg = JSON.parse(raw); } catch { return offline(); }
        if (finished || msg.method || msg.id !== requestId) return;
        if (steps) {
          if (msg.error || !msg.result) {
            const reason = {
              'project/list': '无法读取 Codex 项目，请检查桌面服务版本',
              'project/create': '创建项目失败，请刷新桌面项目列表',
              'thread/fork': '无法从这条回答创建分支，请检查桌面版本和会话状态',
              'thread/turns/list': '分支可能已创建，请刷新列表核实最后一轮',
              'thread/start': '桌面未能在指定项目或目录新建会话',
              'thread/name/set': '重命名 Codex 会话失败，请检查桌面服务版本',
              'turn/start': '桌面未确认发送，请刷新会话后再试',
            };
            return finish(reason[pendingMethod] ?? 'Codex 桌面服务初始化失败');
          }
          if (msg.id === 1) peer.send(JSON.stringify({ method: 'initialized' }));
          try {
            const { done, value } = steps.next(msg.result);
            if (done) return finish(null, value);
            return send(value.method, value.params);
          } catch (err) {
            return finish(err instanceof BridgeError ? err.message : '无法确认桌面项目，请刷新后重试');
          }
        }
        if (threadMethod) {
          if (msg.error) {
            if (/already has an active writer/i.test(msg.error.message))
              return finish('桌面独占此会话，可选择分支续聊', null, 'CODEX_WRITER_BUSY');
            return finish('Codex 未能打开会话，请检查桌面服务和版本');
          }
          if (msg.id === 1) {
            peer.send(JSON.stringify({ method: 'initialized' }));
            return send(threadMethod, { threadId, excludeTurns: true });
          }
          const id = msg.result?.thread?.id;
          if (typeof id !== 'string' || !/^[a-zA-Z0-9_][a-zA-Z0-9_-]{7,79}$/.test(id) ||
              (threadMethod === 'thread/fork' ? id === threadId : id !== threadId))
            return finish('未确认目标会话，请刷新列表');
          return finish(null, id);
        }
        if (stopping) {
          if (msg.error || !msg.result) return finish('桌面未确认中断，请检查任务状态与 Codex 版本');
          if (msg.id === 1) {
            peer.send(JSON.stringify({ method: 'initialized' }));
            return latest();
          }
          if (pendingMethod === 'turn/interrupt') {
            interruptAccepted = true;
            return latest();
          }
          const turn = msg.result.data?.[0];
          if (turn?.id !== expectedTurnId) return finish('会话轮次已变更，新消息未发送');
          if (interruptAccepted && turn.status === 'interrupted') return finish();
          if (turn.status !== 'inProgress') return finish('本轮已结束，请检查会话后重新发送');
          if (!interruptAccepted) return send('turn/interrupt', { threadId, turnId: expectedTurnId });
          poll = setTimeout(latest, 150);
          return;
        }
        if (msg.error) return finish('Codex 未接受引导，请确认当前轮次仍在运行');
        if (msg.id === 1) {
          peer.send(JSON.stringify({ method: 'initialized' }));
          send('turn/steer', {
            threadId, expectedTurnId, input: [{type: 'text', text, text_elements: []}],
          });
        } else if (msg.result?.turnId === expectedTurnId) finish();
        else finish('未确认引导结果，请检查当前会话');
      }, offline, true);
      peer.send(JSON.stringify({ id: 1, method: 'initialize', params: {
        ...(steps ? { capabilities: { experimentalApi: true } } : {}),
        clientInfo: {name:'lan_remote', version:'1.0.0'},
      }}));
      if (head.length) peer.receive(head);
    });
    req.end();
  });
}
