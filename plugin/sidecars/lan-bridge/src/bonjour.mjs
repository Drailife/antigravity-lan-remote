import { networkInterfaces } from 'node:os';
import { spawn } from 'node:child_process';
import { isPrivate } from './auth.mjs';

const VIRTUAL_IFACE_RE =
  /vethernet|vmware|vmnet|virtualbox|vbox|hyper-v|wsl|docker|bridge|tun|tap|clash|mihomo|sing-box|tailscale|zerotier|loopback/i;
const PREFERRED_IFACE_RE = /^(?:en0|en1|eth0|wlan|wi-fi|wifi|ethernet|以太网|无线局域网)/i;

function ifacePriority(name, address) {
  if (VIRTUAL_IFACE_RE.test(name)) return 3;
  if (address.endsWith('.1')) return 2; // Virtual host-only gateways often end in .1
  if (PREFERRED_IFACE_RE.test(name)) return 0;
  return 1;
}

export function addresses(interfaces = networkInterfaces()) {
  const lanCandidates = [],
    tailscaleAddresses = [];
  for (const [name, list] of Object.entries(interfaces)) {
    for (const item of list ?? []) {
      if (!item || item.internal || item.family !== 'IPv4' || !isPrivate(item.address)) continue;
      if (item.address.startsWith('100.')) {
        tailscaleAddresses.push(item.address);
      } else {
        lanCandidates.push({ address: item.address, priority: ifacePriority(name, item.address) });
      }
    }
  }
  lanCandidates.sort((a, b) => a.priority - b.priority);
  const lanAddresses = [...new Set(lanCandidates.map((c) => c.address))];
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
