import test from 'node:test';
import assert from 'node:assert/strict';
import { X509Certificate, createHash, createPrivateKey } from 'node:crypto';
import { createSecureContext } from 'node:tls';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { EventEmitter } from 'node:events';
import { loadTls } from '../src/tls.mjs';
import { advertise, addresses } from '../src/bonjour.mjs';

test('TLS opt-in creates a persistent certificate/key and reports SHA-256 of DER; accepts supplied PEM', (t) => {
  const dataDir = mkdtempSync(join(tmpdir(), 'agy-tls-'));
  t.after(() => rmSync(dataDir, { recursive: true, force: true }));
  const cfg = { dataDir, hostName: 'mac.local', lanAddresses: ['192.168.1.2'] };
  assert.equal(loadTls({ ...cfg, tls: false }), null);
  const tls = loadTls({ ...cfg, tls: true });
  createSecureContext(tls);
  const cert = new X509Certificate(tls.cert);
  assert.ok(cert.verify(cert.publicKey) && cert.checkPrivateKey(createPrivateKey(tls.key)));
  assert.equal(cert.checkHost(cfg.hostName), cfg.hostName);
  assert.equal(cert.checkIP('192.168.1.2'), '192.168.1.2');
  assert.equal(tls.fingerprint, createHash('sha256').update(cert.raw).digest('hex'));
  assert.equal(loadTls({ ...cfg, tls: true }).fingerprint, tls.fingerprint);
  const tlsCertPath = join(dataDir, 'supplied.pem'),
    tlsKeyPath = join(dataDir, 'key.pem');
  writeFileSync(tlsCertPath, tls.cert);
  writeFileSync(tlsKeyPath, tls.key);
  assert.equal(loadTls({ ...cfg, tlsCertPath, tlsKeyPath }).fingerprint, tls.fingerprint);
  assert.throws(() => loadTls({ ...cfg, tlsCertPath }));
});
test('Bonjour publishes discovery-only TXT and terminates registration at close', () => {
  const calls = [];
  const child = new EventEmitter();
  child.kill = () => calls.push('kill');
  const stop = advertise({ hostName: 'Mac', lanPort: 123, bridgeId: 'id' }, (file, args) => {
    calls.push({ file, args });
    return child;
  });
  assert.deepEqual(calls[0], {
    file: '/usr/bin/dns-sd',
    args: ['-R', 'Mac', '_agyremote._tcp', 'local.', '123', 'ver=1', 'host=Mac', 'id=id'],
  });
  stop();
  assert.equal(calls[1], 'kill');
  assert.deepEqual(
    addresses({
      en0: [{ family: 'IPv4', address: '10.1.2.3' }],
      utun: [{ family: 'IPv4', address: '100.111.1.1' }],
      lo: [{ internal: true, address: '127.0.0.1' }],
    }),
    { lanAddresses: ['10.1.2.3'], tailscaleAddresses: ['100.111.1.1'] }
  );
});
