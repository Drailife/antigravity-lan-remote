import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { randomBytes } from 'node:crypto';
import { Peer, upgrade } from '../src/ws-server.mjs';

class Wire extends EventEmitter {
  writes = [];
  write(bytes) {
    this.writes.push(Buffer.from(bytes));
    return true;
  }
  end(bytes) {
    if (bytes) this.write(bytes);
    this.emit('close');
  }
  destroy() {
    this.emit('close');
  }
}
function frame(op, payload, fin = true, masked = true) {
  const data = Buffer.from(payload);
  const n = data.length;
  const extra = n < 126 ? 0 : n <= 65535 ? 2 : 8;
  const header = Buffer.alloc(2 + extra);
  header[0] = (fin ? 128 : 0) + op;
  header[1] = (masked ? 128 : 0) + (extra === 8 ? 127 : extra === 2 ? 126 : n);
  if (extra === 2) header.writeUInt16BE(n, 2);
  if (extra === 8) header.writeBigUInt64BE(BigInt(n), 2);
  if (!masked) return Buffer.concat([header, data]);
  const mask = randomBytes(4);
  for (let i = 0; i < n; i++) data[i] ^= mask[i % 4];
  return Buffer.concat([header, mask, data]);
}
function fixture() {
  const wire = new Wire(),
    messages = [];
  const peer = new Peer(
    wire,
    (text) => messages.push(text),
    () => {}
  );
  return { wire, messages, peer };
}
test('masked fragmented text across TCP chunks and UTF-8 boundary, interleaved ping, 16/64-bit lengths', () => {
  const { wire, messages } = fixture();
  const multi = Buffer.from('你');
  const parts = [
    frame(1, Buffer.concat([Buffer.alloc(250, 97), multi.subarray(0, 1)]), false),
    frame(9, 'hi'),
    frame(0, Buffer.concat([multi.subarray(1), Buffer.alloc(65536, 98)])),
    frame(10, ''),
  ];
  const stream = Buffer.concat(parts);
  for (let i = 0; i < stream.length; i += 317) wire.emit('data', stream.subarray(i, i + 317));
  assert.deepEqual(messages, ['a'.repeat(250) + '你' + 'b'.repeat(65536)]);
  assert.deepEqual(wire.writes[0], Buffer.from([0x8a, 2, 104, 105]));
});
test('server writes unmasked extended lengths and echoes proper close code and reason', () => {
  const { peer, wire } = fixture();
  for (const n of [126, 65536]) {
    peer.send('a'.repeat(n));
    const data = wire.writes.at(-1);
    assert.equal(data[0], 0x81);
    assert.equal(data[1], n === 126 ? 126 : 127);
    assert.equal(n === 126 ? data.readUInt16BE(2) : Number(data.readBigUInt64BE(2)), n);
  }
  const close = Buffer.from([3, 232, 98, 121, 101]);
  wire.emit('data', frame(8, close));
  assert.deepEqual(wire.writes.at(-1), Buffer.concat([Buffer.from([136, 5]), close]));
});
test('unmasked messages, stray continuations, invalid UTF-8, bad control frames and oversize lengths close safely', () => {
  for (const [bytes, code] of [
    [frame(1, 'hello', true, false), 1002],
    [frame(0, 'oops'), 1002],
    [frame(9, 'x', false), 1002],
    [frame(8, Buffer.from([1])), 1002],
    [frame(1, Buffer.from([255])), 1007],
    [Buffer.from([129, 255, 0, 0, 0, 1, 0, 0, 0, 0]), 1009],
  ]) {
    const { wire, messages } = fixture();
    wire.emit('data', bytes);
    assert.equal(wire.writes.at(-1).readUInt16BE(2), code);
    assert.deepEqual(messages, []);
  }
});
test('upgrade validates RFC key/version and negotiates only the public protocol', () => {
  const req = {
    method: 'GET',
    headers: {
      connection: 'keep-alive, Upgrade',
      upgrade: 'websocket',
      'sec-websocket-version': '13',
      'sec-websocket-key': 'dGhlIHNhbXBsZSBub25jZQ==',
      'sec-websocket-protocol': 'agyremote.v1, agyremote.ticket.abc',
    },
  };
  const wire = new Wire();
  upgrade(req, wire);
  assert.match(wire.writes[0].toString(), /Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK\+xOo=/i);
  assert.match(wire.writes[0].toString(), /Sec-WebSocket-Protocol: agyremote.v1\r\n/i);
  assert.ok(!wire.writes[0].includes('ticket'));
  req.headers['sec-websocket-key'] = 'invalid';
  assert.throws(() => upgrade(req, new Wire()), { status: 400 });
});
