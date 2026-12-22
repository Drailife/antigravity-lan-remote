import { createHash, randomBytes } from 'node:crypto';
import { isUtf8 } from 'node:buffer';
import { invalid } from './auth.mjs';

const LIMIT = 1024 * 1024;
export function protocols(req) {
  return (req.headers['sec-websocket-protocol'] ?? '').split(',').map((p) => p.trim());
}
export function upgrade(req, socket) {
  const h = req.headers,
    key = h['sec-websocket-key'];
  if (
    req.method !== 'GET' ||
    h.upgrade?.toLowerCase() !== 'websocket' ||
    !h.connection
      ?.toLowerCase()
      .split(',')
      .some((s) => s.trim() === 'upgrade') ||
    h['sec-websocket-version'] !== '13' ||
    !/^[a-zA-Z0-9+/]{22}==$/.test(key ?? '')
  )
    throw invalid('Invalid WebSocket handshake');
  const accept = createHash('sha1')
    .update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
    .digest('base64');
  const lines = [
    'HTTP/1.1 101 Switching Protocols',
    'Upgrade: websocket',
    'Connection: Upgrade',
    'Sec-WebSocket-Accept: ' + accept,
  ];
  if (protocols(req).includes('agyremote.v1')) lines.push('Sec-WebSocket-Protocol: agyremote.v1');
  socket.write(lines.join('\r\n') + '\r\n\r\n');
}
function frame(op, data, client) {
  const n = data.length;
  const head = Buffer.alloc(n < 126 ? 2 : n <= 65535 ? 4 : 10);
  head[0] = 0x80 | op;
  head[1] = n < 126 ? n : n <= 65535 ? 126 : 127;
  if (head.length === 4) head.writeUInt16BE(n, 2);
  if (head.length === 10) head.writeBigUInt64BE(BigInt(n), 2);
  if (!client) return Buffer.concat([head, data]);
  const mask = randomBytes(4);
  head[1] |= 128;
  const masked = Buffer.from(data);
  for (let i = 0; i < n; i++) masked[i] ^= mask[i % 4];
  return Buffer.concat([head, mask, masked]);
}
function validClose(code) {
  return (
    (code >= 1000 && code <= 1014 && ![1004, 1005, 1006].includes(code)) ||
    (code >= 3000 && code <= 4999)
  );
}
export class Peer {
  constructor(socket, onText, onClose, client = false) {
    this.client = client;
    Object.assign(this, { socket, onText, onClose, alive: true, closed: false });
    this.buffer = Buffer.alloc(0);
    this.parts = null;
    this.size = 0;
    socket.on('data', (data) => this.receive(data));
    socket.on('error', () => socket.destroy());
    socket.on('end', () => socket.end());
    socket.on('close', () => {
      this.closed = true;
      onClose();
    });
  }
  send(text) {
    if (this.closed) return;
    if (this.socket.writableLength > LIMIT * 4) return this.close(1013);
    this.socket.write(frame(1, Buffer.from(text), this.client));
  }
  heartbeat() {
    if (this.closed) return;
    if (!this.alive) return this.socket.destroy();
    this.alive = false;
    this.socket.write(frame(9, Buffer.alloc(0), this.client));
  }
  close(code = 1000) {
    const data = Buffer.alloc(2);
    data.writeUInt16BE(code);
    this.end(data);
  }
  end(data) {
    if (this.closed) return;
    this.closed = true;
    this.socket.end(frame(8, data, this.client));
    this.socket.setTimeout?.(1000, () => this.socket.destroy());
  }
  receive(chunk) {
    if (this.closed) return;
    this.buffer = this.buffer.length ? Buffer.concat([this.buffer, chunk]) : chunk;
    while (!this.closed && this.buffer.length >= 2) {
      const bytes = this.buffer;
      const fin = Boolean(bytes[0] & 128),
        op = bytes[0] & 15,
        short = bytes[1] & 127;
      if (
        bytes[0] & 112 ||
        Boolean(bytes[1] & 128) === this.client ||
        ![0, 1, 2, 8, 9, 10].includes(op) ||
        (op >= 8 && (!fin || short > 125))
      )
        return this.close(1002);
      if ((op === 0 && !this.parts) || ((op === 1 || op === 2) && this.parts)) return this.close(1002);
      if (op === 2) return this.close(1003);
      const offset = short === 126 ? 4 : short === 127 ? 10 : 2;
      if (bytes.length < offset) return;
      let n = short;
      if (short === 126) n = bytes.readUInt16BE(2);
      if (short === 127) {
        if (bytes[2] & 128) return this.close(1002);
        n = Number(bytes.readBigUInt64BE(2));
      }
      if ((short === 126 && n < 126) || (short === 127 && n <= 65535)) return this.close(1002);
      if (op < 8 && n + this.size > LIMIT) return this.close(1009);
      const start = offset + (this.client ? 0 : 4);
      if (bytes.length < start + n) return;
      const data = Buffer.from(bytes.subarray(start, start + n));
      if (!this.client) for (let i = 0; i < n; i++) data[i] ^= bytes[offset + (i % 4)];
      this.buffer = bytes.subarray(start + n);
      this.dispatch(op, fin, data);
    }
  }
  dispatch(op, fin, data) {
    if (op === 9) {
      this.socket.write(frame(10, data, this.client));
      return;
    }
    if (op === 10) {
      this.alive = true;
      return;
    }
    if (op === 8) {
      if (data.length === 1 || (data.length >= 2 && !validClose(data.readUInt16BE())))
        return this.close(1002);
      if (!isUtf8(data.subarray(2))) return this.close(1007);
      return this.end(data);
    }
    if (!fin || this.parts) {
      this.parts ??= [];
      this.parts.push(data);
      this.size += data.length;
      if (!fin) return;
      data = Buffer.concat(this.parts, this.size);
      this.parts = null;
      this.size = 0;
    }
    if (!isUtf8(data)) return this.close(1007);
    this.onText(data.toString());
  }
}
