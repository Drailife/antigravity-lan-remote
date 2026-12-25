import http from 'node:http';
import https from 'node:https';
import { spawn } from 'node:child_process';
import { realpathSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { ensureBridge, probeBridge } from '../sidecars/lan-bridge/src/daemon.mjs';

const LOCAL_URL_RE = /^https?:\/\/127\.0\.0\.1:\d{1,5}\/?$/;

function localApi(runtime, method, path, body) {
  const port = runtime?.webUiPort ?? runtime?.lanPort;
  if (!Number.isInteger(port) || port < 1) {
    return Promise.reject(new Error('LAN Remote Bridge port unavailable'));
  }
  const useTls = Boolean(runtime.tlsEnabled) && port === runtime.lanPort;
  const client = useTls ? https : http;
  const payload = body === undefined ? null : Buffer.from(JSON.stringify(body));
  return new Promise((resolve, reject) => {
    const req = client.request(
      {
        hostname: '127.0.0.1',
        port,
        path,
        method,
        agent: false,
        headers: {
          host: `127.0.0.1:${port}`,
          ...(payload
            ? {
                'content-type': 'application/json',
                'content-length': payload.length,
              }
            : {}),
        },
        ...(useTls ? { rejectUnauthorized: false } : {}),
      },
      (res) => {
        let raw = '';
        res.setEncoding('utf8');
        res.on('data', (chunk) => {
          raw += chunk;
          if (raw.length > 2 * 1024 * 1024) req.destroy(new Error('Oversized local bridge response'));
        });
        res.on('end', () => {
          try {
            const parsed = raw ? JSON.parse(raw) : {};
            if (res.statusCode < 200 || res.statusCode >= 300) {
              reject(new Error(parsed?.error?.message || `Bridge returned HTTP ${res.statusCode}`));
            } else {
              resolve(parsed);
            }
          } catch (err) {
            reject(err);
          }
        });
      }
    );
    const timer = setTimeout(() => req.destroy(new Error('Local bridge request timed out')), 4000);
    req.on('error', (err) => {
      clearTimeout(timer);
      reject(err);
    });
    req.on('close', () => clearTimeout(timer));
    if (payload) req.end(payload);
    else req.end();
  });
}

export function panelUrlFor(runtime) {
  const port = runtime?.webUiPort ?? runtime?.lanPort;
  if (!Number.isInteger(port) || port < 1) return null;
  const scheme = runtime?.tlsEnabled && port === runtime?.lanPort ? 'https' : 'http';
  return `${scheme}://127.0.0.1:${port}/`;
}

export function openLocalUrl(url) {
  if (typeof url !== 'string' || !LOCAL_URL_RE.test(url)) {
    return { opened: false, error: 'Refused to open non-local URL' };
  }
  try {
    let cmd;
    let args;
    if (process.platform === 'darwin') {
      cmd = '/usr/bin/open';
      args = [url];
    } else if (process.platform === 'win32') {
      cmd = 'cmd.exe';
      args = ['/c', 'start', '', url];
    } else {
      cmd = 'xdg-open';
      args = [url];
    }
    const child = spawn(cmd, args, { detached: true, stdio: 'ignore' });
    child.unref();
    return { opened: true };
  } catch (err) {
    return { opened: false, error: err.message };
  }
}

export async function openRemotePanel({
  openBrowser = true,
  startPairing = false,
  ensure = true,
  runtimePath,
  dataDir,
} = {}) {
  const state = ensure
    ? await ensureBridge({ ...(runtimePath ? { runtimePath } : {}), ...(dataDir ? { dataDir } : {}) })
    : await probeBridge(runtimePath);
  const runtime = state?.runtime;
  if (!runtime || (ensure ? !state.ok : !state.alive)) {
    return {
      ok: false,
      status: 'unavailable',
      message: 'LAN Remote Bridge is not running and could not be started automatically.',
    };
  }
  const url = panelUrlFor(runtime);
  const overview = await localApi(runtime, 'GET', '/api/v1/local/overview');
  const pairingRequested = startPairing === true;
  const pairing = pairingRequested
    ? await localApi(runtime, 'POST', '/api/v1/local/pairing/start', {})
    : overview.pairingSession;
  const browser = openBrowser && url ? openLocalUrl(url) : { opened: false };
  const counts = {};
  for (const c of overview.conversations ?? []) {
    const p = c.provider || 'antigravity';
    counts[p] = (counts[p] ?? 0) + 1;
  }
  return {
    ok: true,
    url,
    browserOpened: Boolean(browser.opened),
    ...(browser.error ? { browserError: browser.error } : {}),
    hostName: overview.hostName ?? runtime.hostName,
    mode: overview.mode,
    tlsEnabled: Boolean(overview.tlsEnabled),
    tlsFingerprint: overview.tlsFingerprint ?? null,
    onlineDevices: (overview.connectedDevices ?? []).length,
    totalDevices: (overview.devices ?? []).length,
    pendingApprovals: (overview.pendingApprovals ?? []).length,
    providers: {
      codex: Boolean(overview.codexAvailable),
      claude: Boolean(overview.claudeAvailable),
      deepseek: Boolean(overview.deepseekAvailable),
    },
    conversationsByProvider: counts,
    pairingActive: Boolean(pairing),
    expiresAt: pairing?.expiresAt ?? null,
    ...(pairingRequested && pairing
      ? { pairing: { code: pairing.code, expiresAt: pairing.expiresAt, qrPayload: pairing.qrPayload } }
      : {}),
  };
}

export async function setRemoteMode(mode, { deferPending = true, runtimePath, dataDir } = {}) {
  if (!['remote', 'desk'].includes(mode)) {
    throw new Error('Expected mode to be "remote" or "desk"');
  }
  const ensured = await ensureBridge({
    ...(runtimePath ? { runtimePath } : {}),
    ...(dataDir ? { dataDir } : {}),
  });
  if (!ensured.ok || !ensured.runtime) {
    return { ok: false, status: 'unavailable', message: 'LAN Remote Bridge is not running.' };
  }
  const res = await localApi(ensured.runtime, 'PUT', '/api/v1/local/mode', { mode, deferPending });
  return { ok: true, ...res, url: panelUrlFor(ensured.runtime) };
}

async function runCli() {
  const action = (process.argv[2] || 'open').toLowerCase();
  const jsonFlag = process.argv.includes('--json');
  let result;
  if (action === 'open') {
    result = await openRemotePanel({ openBrowser: !process.argv.includes('--no-browser'), startPairing: false });
  } else if (action === 'status') {
    result = await openRemotePanel({ openBrowser: false, startPairing: false });
  } else if (action === 'pair') {
    result = await openRemotePanel({ openBrowser: !process.argv.includes('--no-browser'), startPairing: true });
  } else if (action === 'remote' || action === 'desk') {
    result = await setRemoteMode(action);
  } else {
    process.stderr.write('Usage: panel.mjs [open|status|pair|remote|desk] [--no-browser] [--json]\n');
    process.exitCode = 2;
    return;
  }
  if (jsonFlag) {
    process.stdout.write(JSON.stringify(result, null, 2) + '\n');
    return;
  }
  if (!result.ok) {
    process.stderr.write((result.message || 'LAN Remote Bridge unavailable') + '\n');
    process.exitCode = 1;
    return;
  }
  if (action === 'remote' || action === 'desk') {
    process.stdout.write(`LAN Remote mode set to: ${result.mode} (panel: ${result.url})\n`);
    return;
  }
  const lines = [
    `LAN Remote Panel: ${result.url}${result.browserOpened ? ' (opened in browser)' : ''}`,
    `Mode: ${result.mode} | Devices: ${result.onlineDevices}/${result.totalDevices} online | Pending approvals: ${result.pendingApprovals}`,
    `TLS: ${result.tlsEnabled ? `enabled (${String(result.tlsFingerprint || '').slice(0, 16)}...)` : 'disabled'}`,
    `Engines: antigravity=${result.conversationsByProvider.antigravity ?? 0}, codex=${result.conversationsByProvider.codex ?? 0}, claude=${result.conversationsByProvider.claude ?? 0}, deepseek=${result.conversationsByProvider.deepseek ?? 0}`,
  ];
  if (result.pairing?.code) {
    lines.push(`Pairing code: ${result.pairing.code} (expires ${result.pairing.expiresAt})`);
    lines.push(`Pairing URI: ${result.pairing.qrPayload}`);
  }
  process.stdout.write(lines.join('\n') + '\n');
}

const isMain =
  import.meta.main ??
  (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href);
if (isMain) await runCli();
