import { networkInterfaces } from 'node:os';
import { spawn } from 'node:child_process';
import { isPrivate } from './auth.mjs';

export function addresses(interfaces = networkInterfaces()) {
  const lanAddresses = [],
    tailscaleAddresses = [];
  for (const item of Object.values(interfaces).flat()) {
    if (!item || item.internal || item.family !== 'IPv4' || !isPrivate(item.address)) continue;
    (item.address.startsWith('100.') ? tailscaleAddresses : lanAddresses).push(item.address);
  }
  return { lanAddresses, tailscaleAddresses };
}
export function advertise({ hostName, lanPort, bridgeId }, start = spawn) {
  if (start === spawn && process.platform !== 'darwin') {
    return () => {};
  }
  const child = start(
    '/usr/bin/dns-sd',
    [
      '-R',
      hostName,
      '_agyremote._tcp',
      'local.',
      String(lanPort),
      'ver=1',
      'host=' + hostName,
      'id=' + bridgeId,
    ],
    { stdio: 'ignore' }
  );
  child.on('error', (err) => console.error('Bonjour registration unavailable:', err.message));
  return () => child.kill();
}
