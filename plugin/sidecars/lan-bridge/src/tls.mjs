import { generateKeyPairSync, sign, X509Certificate, randomBytes, createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { isIPv4 } from 'node:net';
import { readJson, saveJson } from './auth.mjs';

// Node exposes key generation and signing but no X.509 certificate builder.
// Encode just the fixed X.509 fields used by this self-signed P-256 identity.
function der(tag, ...fields) {
  const body = Buffer.concat(fields);
  const length = [];
  if (body.length < 128) length.push(body.length);
  else {
    for (let n = body.length; n; n = Math.floor(n / 256)) length.unshift(n % 256);
    length.unshift(128 + length.length);
  }
  return Buffer.concat([Buffer.from([tag, ...length]), body]);
}
const seq = (...fields) => der(0x30, ...fields);
const oid = (hex) => der(6, Buffer.from(hex, 'hex'));
function utc(ms) {
  const s = new Date(ms).toISOString().slice(2, 19).replace(/[-T:]/g, '') + 'Z';
  return der(23, Buffer.from(s));
}
function identity(host, addresses) {
  const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const algorithm = seq(oid('2a8648ce3d040302')); // ecdsa-with-SHA256
  const name = seq(der(49, seq(oid('550403'), der(12, Buffer.from(host))))); // commonName
  const altNames = seq(
    der(130, Buffer.from('localhost')),
    der(130, Buffer.from(host)),
    ...['127.0.0.1', ...addresses]
      .filter(isIPv4)
      .map((ip) => der(135, Buffer.from(ip.split('.').map(Number))))
  );
  const extensions = der(163, seq(seq(oid('551d11'), der(4, altNames)))); // subjectAltName
  const serial = randomBytes(16);
  serial[0] = serial[0] & 0x7f || 1;
  const now = Date.now();
  const tbs = seq(
    der(160, der(2, Buffer.from([2]))),
    der(2, serial),
    algorithm,
    name,
    seq(utc(now - 60000), utc(now + 365 * 86400000)),
    name,
    publicKey.export({ format: 'der', type: 'spki' }),
    extensions
  );
  const cert = seq(tbs, algorithm, der(3, Buffer.from([0]), sign('sha256', tbs, privateKey)));
  const pem = new X509Certificate(cert).toString();
  return { cert: pem, key: privateKey.export({ format: 'pem', type: 'pkcs8' }) };
}
export function loadTls({
  dataDir,
  hostName,
  lanAddresses = [],
  tls,
  tlsCertPath = process.env.AGY_REMOTE_TLS_CERT_PATH,
  tlsKeyPath = process.env.AGY_REMOTE_TLS_KEY_PATH,
}) {
  let pair;
  if (tlsCertPath || tlsKeyPath) {
    if (!tlsCertPath || !tlsKeyPath) throw Error('Provide both TLS certificate and key paths');
    pair = { cert: readFileSync(tlsCertPath), key: readFileSync(tlsKeyPath) };
  } else {
    const identityPath = join(dataDir, 'tls-identity.json');
    const resolvedTls =
      tls !== undefined
        ? Boolean(tls)
        : process.env.AGY_REMOTE_TLS === '1'
          ? true
          : process.env.AGY_REMOTE_TLS === '0'
            ? false
            : existsSync(identityPath);
    if (!resolvedTls) return null;
    pair = readJson(identityPath, null);
    if (!pair) {
      pair = identity(hostName, lanAddresses);
      saveJson(identityPath, pair);
    }
  }
  return {
    ...pair,
    fingerprint: createHash('sha256').update(new X509Certificate(pair.cert).raw).digest('hex'),
  };
}
