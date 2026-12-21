import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Auth, isPrivate, isLoopback } from '../src/auth.mjs';

test('network ranges, exact local administrator and mapped addresses', () => {
  for (const ip of [
    '127.9.8.7',
    '10.255.0.1',
    '172.16.0.0',
    '172.31.255.255',
    '192.168.1.1',
    '100.64.0.0',
    '100.127.255.255',
    '::ffff:192.168.1.1',
    '::ffff:c0a8:101',
    '::1',
    'fc00::1',
    'fdff::1',
    'febf::2',
    'fe80::1%en0',
  ])
    assert.equal(isPrivate(ip), true, ip);
  for (const ip of [
    '172.15.255.255',
    '172.32.0.1',
    '100.63.255.1',
    '100.128.0.0',
    '::ffff:8.8.8.8',
    '2001:db8::1',
    'fec0::1',
    'fcinvalid',
    '10.300.0.1',
    '',
  ])
    assert.equal(isPrivate(ip), false, ip);
  for (const ip of ['::1', '127.0.0.1', '::ffff:127.0.0.1']) assert.ok(isLoopback(ip));
  assert.equal(isLoopback('127.0.0.2'), false);
});

test('pair session boundary, lockout, consumption, durable identity and revocation', (t) => {
  const dataDir = mkdtempSync(join(tmpdir(), 'agy-auth-'));
  t.after(() => rmSync(dataDir, { recursive: true, force: true }));
  let now = 10000;
  const auth = new Auth({ dataDir, now: () => now, pairTtlMs: 10 });
  const input = { deviceName: 'phone', deviceType: 'ios', devicePublicId: 'a' };
  const start = () => auth.startPairing('10.0.0.1', 1234, 'abcdef');
  const pair = (code) => auth.pair({ ...input, pairCode: code });
  const expired = { code: 'PAIR_CODE_EXPIRED', status: 400 };
  assert.throws(() => pair('000000'), expired);
  const first = start();
  assert.match(first.code, /^\d{6}$/);
  assert.equal(new URL(first.qrPayload).searchParams.get('tls'), 'abcdef');
  now += 10;
  assert.throws(() => pair(first.code), expired);
  const second = start();
  for (let i = 0; i < 4; i++) assert.throws(() => pair('wrong'), { code: 'PAIR_CODE_INVALID' });
  assert.throws(() => pair('wrong'), { code: 'PAIR_CODE_LOCKED', status: 429 });
  assert.throws(() => pair(second.code), { code: 'PAIR_CODE_LOCKED' });
  const active = start();
  const { deviceToken, deviceId, bridgeId } = pair(active.code);
  assert.match(deviceToken, /^[0-9a-f]{64}$/);
  assert.throws(() => pair(active.code), expired);
  const path = join(dataDir, 'devices.json');
  assert.equal(statSync(path).mode & 0o777, 0o600);
  assert.ok(!readFileSync(path, 'utf8').includes(deviceToken));
  const reload = new Auth({ dataDir, now: () => now });
  assert.equal(reload.bridgeId, bridgeId);
  assert.equal(reload.authenticate('Bearer ' + deviceToken).deviceId, deviceId);
  const ticket = () => reload.issueWsTicket({ deviceId, ttlMs: 5 }).ticket;
  const once = ticket();
  assert.equal(reload.consumeTicket(once).deviceId, deviceId);
  assert.throws(() => reload.consumeTicket(once), { status: 401 });
  const stale = ticket();
  now += 5;
  assert.throws(() => reload.consumeTicket(stale), { status: 401 });
  const revoked = ticket();
  reload.revoke(deviceId);
  assert.throws(() => reload.consumeTicket(revoked), { status: 401 });
  assert.throws(() => reload.authenticate('Bearer ' + deviceToken), { status: 401 });
});
