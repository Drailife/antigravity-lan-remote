import { createHash, randomBytes, randomInt, randomUUID, timingSafeEqual } from 'node:crypto';
import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { hostname } from 'node:os';
import { isIP } from 'node:net';

export class BridgeError extends Error {
  constructor(status, code, message, details = {}) {
    super(message);
    Object.assign(this, { status, code, details });
  }
}
export function invalid(message) {
  return new BridgeError(400, 'INVALID_REQUEST', message);
}
function unauthorized() {
  return new BridgeError(401, 'UNAUTHORIZED', 'Valid credentials are required');
}
export function readJson(path, fallback) {
  try {
    return JSON.parse(readFileSync(path, 'utf8'));
  } catch (error) {
    if (error.code === 'ENOENT') return fallback;
    throw error;
  }
}
export function saveJson(path, value) {
  mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  const temp = path + '.' + randomUUID();
  try {
    writeFileSync(temp, JSON.stringify(value), { mode: 0o600, flag: 'wx' });
    renameSync(temp, path);
  } finally {
    rmSync(temp, { force: true });
  }
}
function normalize(address) {
  if (isIP(address) !== 6) return address;
  const ip = new URL('http://[' + address.split('%')[0] + ']').hostname.slice(1, -1);
  const mapped = /^::ffff:([0-9a-f]+):([0-9a-f]+)$/.exec(ip);
  if (!mapped) return ip;
  const [high, low] = mapped.slice(1).map((n) => parseInt(n, 16));
  return [high >> 8, high & 255, low >> 8, low & 255].join('.');
}
export function isLoopback(address) {
  return ['127.0.0.1', '::1'].includes(normalize(address));
}
export function isPrivate(address) {
  const ip = normalize(address);
  if (isIP(ip) === 6) return ip === '::1' || /^(f[cd]|fe[89ab])/.test(ip);
  if (isIP(ip) !== 4) return false;
  const [a, b] = ip.split('.').map(Number);
  return (
    a === 127 ||
    a === 10 ||
    (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && b === 168) ||
    (a === 100 && b >= 64 && b <= 127)
  );
}
const digest = (text) => createHash('sha256').update(text).digest();
export function sameSecret(a, b) {
  return typeof a === 'string' && typeof b === 'string' && timingSafeEqual(digest(a), digest(b));
}
export class Auth {
  constructor({ dataDir, now = Date.now, pairTtlMs = 120000, hostName = hostname() }) {
    Object.assign(this, { now, pairTtlMs, hostName });
    this.path = join(dataDir, 'devices.json');
    const stored = readJson(this.path, null);
    this.bridgeId = stored?.bridgeId ?? randomUUID();
    this.devices = stored?.devices ?? [];
    if (!stored) this.persist(this.devices);
    this.tickets = new Map();
  }
  persist(devices) {
    saveJson(this.path, { bridgeId: this.bridgeId, devices });
    this.devices = devices;
  }
  startPairing(host, port, tls) {
    const code = randomInt(1000000).toString().padStart(6, '0');
    const params = new URLSearchParams({ host, port, code, fp: this.bridgeId });
    if (tls) params.set('tls', tls);
    this.failures = 0;
    this.session = {
      code,
      expiresAt: new Date(this.now() + this.pairTtlMs).toISOString(),
      qrPayload: 'agyremote://pair?' + params,
    };
    return this.session;
  }
  get active() {
    return this.session && Date.parse(this.session.expiresAt) > this.now() && this.failures < 5
      ? this.session
      : null;
  }
  cancel() {
    this.session = null;
  }
  pair({ pairCode, deviceName, deviceType, devicePublicId }) {
    if (!this.session || this.now() >= Date.parse(this.session.expiresAt))
      throw new BridgeError(400, 'PAIR_CODE_EXPIRED', 'Start a new pairing session on the Mac');
    if (this.failures < 5 && !sameSecret(this.session.code, pairCode)) this.failures++;
    if (this.failures >= 5) throw new BridgeError(429, 'PAIR_CODE_LOCKED', 'Too many attempts');
    if (!sameSecret(this.session.code, pairCode))
      throw new BridgeError(400, 'PAIR_CODE_INVALID', 'Incorrect pairing code');
    if (
      ![deviceName, devicePublicId].every((s) => typeof s === 'string' && s.trim()) ||
      !['ios', 'watchos', 'web'].includes(deviceType)
    )
      throw invalid('Provide deviceName, devicePublicId and deviceType');
    const deviceToken = randomBytes(32).toString('hex');
    const deviceId = randomUUID();
    const createdAt = new Date(this.now()).toISOString();
    this.persist([
      ...this.devices,
      {
        deviceId,
        deviceName,
        devicePublicId,
        deviceType,
        createdAt,
        lastSeenAt: createdAt,
        tokenHash: digest(deviceToken).toString('hex'),
      },
    ]);
    this.cancel();
    return { deviceId, deviceToken, bridgeId: this.bridgeId, hostName: this.hostName };
  }
  authenticate(header) {
    const token = /^Bearer ([0-9a-f]{64})$/i.exec(header ?? '')?.[1];
    const hash = token && digest(token);
    const device =
      hash && this.devices.find((d) => timingSafeEqual(hash, Buffer.from(d.tokenHash, 'hex')));
    if (!device) throw unauthorized();
    device.lastSeenAt = new Date(this.now()).toISOString();
    return { deviceId: device.deviceId, isLocalAdmin: false };
  }
  list(online) {
    return this.devices.map(({ tokenHash, ...d }) => ({ ...d, online: online.has(d.deviceId) }));
  }
  revoke(deviceId) {
    this.persist(this.devices.filter((d) => d.deviceId !== deviceId));
    for (const [key, t] of this.tickets) if (t.deviceId === deviceId) this.tickets.delete(key);
    return { deviceId, revoked: true };
  }
  issueWsTicket({ deviceId = null, isLocalAdmin = false, ttlMs = 30000 }) {
    const now = this.now();
    for (const [key, t] of this.tickets) if (t.until <= now) this.tickets.delete(key);
    const ticket = randomBytes(24).toString('hex');
    const until = now + ttlMs;
    this.tickets.set(ticket, { deviceId, isLocalAdmin, until });
    return { ticket, expiresAt: new Date(until).toISOString() };
  }
  consumeTicket(ticket) {
    const value = this.tickets.get(ticket);
    this.tickets.delete(ticket);
    if (!value || value.until <= this.now()) throw unauthorized();
    return { deviceId: value.deviceId, isLocalAdmin: value.isLocalAdmin };
  }
}
