import { request } from 'node:http';
import { randomBytes, createHash } from 'node:crypto';
import { Peer } from './ws-server.mjs';
import { BridgeError } from './auth.mjs';

// 只连接本机 Codex 控制套接字，不开放新的网络监听端口。
export function steer(socketPath, threadId, expectedTurnId, text) {
  return new Promise((resolve, reject) => {
    const key = randomBytes(16).toString('base64');
    const accept = createHash('sha1').update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
    const req = request({ socketPath, path: '/', agent: false, headers: {
      Host: 'localhost', Upgrade: 'websocket', Connection: 'Upgrade',
      'Sec-WebSocket-Version': '13', 'Sec-WebSocket-Key': key,
    }});
    let socket, finished = false;
    const timer = setTimeout(() => finish('引导请求超时，请先核对会话再重试'), 10000);
    function finish(error) {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      socket?.destroy();
      req.destroy();
      if (error) reject(new BridgeError(409, 'STEER_FAILED', error));
      else resolve({ ok: true, steered: true });
    }
    const offline = () => finish('无法连接 Codex 桌面服务，可改用排队发送');
    req.on('error', offline).on('response', offline);
    req.on('upgrade', (streamResponse, stream, head) => {
      socket = stream;
      if (streamResponse.headers['sec-websocket-accept'] !== accept) return offline();
      const peer = new Peer(stream, raw => {
        let msg;
        try { msg = JSON.parse(raw); } catch { return offline(); }
        if (msg.method || ![1, 2].includes(msg.id)) return;
        if (msg.error) return finish('Codex 未接受引导，请确认当前轮次仍在运行，或选择排队发送');
        if (msg.id === 1) {
          peer.send(JSON.stringify({ method: 'initialized' }));
          peer.send(JSON.stringify({ id: 2, method: 'turn/steer', params: {
            threadId, expectedTurnId, input: [{type: 'text', text, text_elements: []}],
          }}));
        } else if (msg.result?.turnId === expectedTurnId) finish();
        else finish('未确认引导结果，请检查当前会话');
      }, offline, true);
      peer.send(JSON.stringify({ id: 1, method: 'initialize', params: {
        clientInfo: {name:'lan_remote', version:'1.0.0'},
      }}));
      if (head.length) peer.receive(head);
    });
    req.end();
  });
}
