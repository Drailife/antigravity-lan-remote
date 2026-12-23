import http from 'node:http';
import https from 'node:https';
import net from 'node:net';
import tls from 'node:tls';
import { spawn } from 'node:child_process';
import {
  closeSync,
  existsSync,
  mkdirSync,
  openSync,
  readFileSync,
  rmSync,
  statSync,
  writeSync,
} from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { dataDirectory, runtimeFile } from '../../../hooks/pre-tool-use.mjs';

const LOCK_STALE_MS = 15000;

function readRuntime(path) {
  try {
    const data = JSON.parse(readFileSync(path, 'utf8'));
    if (!data || typeof data !== 'object') return null;
    if (!Number.isInteger(data.ipcPort) || data.ipcPort < 1 || typeof data.ipcSecret !== 'string' || !data.ipcSecret) {
      return null;
    }
    return data;
  } catch {
    return null;
  }
}

export async function probeBridge(path = runtimeFile(), timeoutMs = 600) {
  const runtime = readRuntime(path);
  if (!runtime) return { alive: false, runtime: null, info: null };
  const payload = Buffer.from('{}');
  return new Promise((resolve) => {
    let done = false;
    const finish = (value) => {
      if (done) return;
      done = true;
      resolve(value);
    };
    const req = http.request(
      {
        hostname: '127.0.0.1',
        port: runtime.ipcPort,
        path: '/internal/ping',
        method: 'POST',
        agent: false,
        headers: {
          'x-bridge-ipc-secret': runtime.ipcSecret,
          'content-type': 'application/json',
          'content-length': payload.length,
        },
      },
      (res) => {
        let data = '';
        res.setEncoding('utf8');
        res.on('data', (chunk) => {
          data += chunk;
          if (data.length > 65536) req.destroy();
        });
        res.on('end', () => {
          if (res.statusCode !== 200) return finish({ alive: false, runtime, info: null });
          try {
            const info = JSON.parse(data);
            finish({ alive: Boolean(info?.ok), runtime, info });
          } catch {
            finish({ alive: false, runtime, info: null });
          }
        });
      }
    );
    const timer = setTimeout(() => {
      req.destroy();
      finish({ alive: false, runtime, info: null });
    }, timeoutMs);
    timer.unref?.();
    req.on('error', () => {
      clearTimeout(timer);
      finish({ alive: false, runtime, info: null });
    });
    req.on('close', () => clearTimeout(timer));
    req.end(payload);
  });
}

function tryAcquireLock(lockPath) {
  mkdirSync(dirname(lockPath), { recursive: true, mode: 0o700 });
  const acquire = () => {
    const fd = openSync(lockPath, 'wx', 0o600);
    try {
      writeSync(fd, JSON.stringify({ pid: process.pid, at: Date.now() }) + '\n');
    } finally {
      closeSync(fd);
    }
    return true;
  };
  try {
    return acquire();
  } catch (err) {
    if (err?.code !== 'EEXIST') return false;
    try {
      const st = statSync(lockPath);
      if (Date.now() - st.mtimeMs > LOCK_STALE_MS) {
        rmSync(lockPath, { force: true });
        return acquire();
      }
    } catch {
      /* Lock was released concurrently. */
    }
    return false;
  }
}

function sleep(ms) {
  return new Promise((resolve) => {
    setTimeout(resolve, ms);
  });
}

export async function ensureBridge(options = {}) {
  const dataDir = options.dataDir ?? dataDirectory();
  const rtPath = options.runtimePath ?? runtimeFile(dataDir);
  const timeoutMs = options.timeoutMs ?? 4500;
  const bridgeScript =
    options.bridgeScript ?? fileURLToPath(new URL('./index.mjs', import.meta.url));
  const nodeBin = options.nodeBin ?? process.execPath;

  const initial = await probeBridge(rtPath);
  if (initial.alive) {
    return { ok: true, started: false, runtime: initial.runtime, info: initial.info };
  }

  const lockPath = join(dataDir, 'bridge-start.lock');
  const gotLock = tryAcquireLock(lockPath);
  try {
    if (gotLock) {
      const again = await probeBridge(rtPath);
      if (again.alive) {
        return { ok: true, started: false, runtime: again.runtime, info: again.info };
      }
      const env = {
        ...process.env,
        ...(options.env ?? {}),
        ANTIGRAVITY_EXECUTABLE_DATA_DIR: dataDir,
        AGY_REMOTE_RUNTIME_PATH: rtPath,
      };
      delete env.ANTIGRAVITY_SIDECAR_WEB_PORT;
      if (env.AGY_REMOTE_TLS === undefined && existsSync(join(dataDir, 'tls-identity.json'))) {
        env.AGY_REMOTE_TLS = '1';
      }
      const child = spawn(nodeBin, [bridgeScript], {
        detached: true,
        stdio: 'ignore',
        env,
      });
      child.unref();
    }

    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      await sleep(80);
      const probe = await probeBridge(rtPath, 400);
      if (probe.alive) {
        return { ok: true, started: gotLock, runtime: probe.runtime, info: probe.info };
      }
    }
    return { ok: false, started: gotLock, runtime: null, info: null };
  } finally {
    if (gotLock) {
      try {
        rmSync(lockPath, { force: true });
      } catch {}
    }
  }
}

export function startAuxProxy({
  port,
  targetPort,
  targetTls = false,
  runtimePath = runtimeFile(),
  onTargetExit = () => {},
}) {
  const client = targetTls ? https : http;
  const targetOrigin = `${targetTls ? 'https' : 'http'}://127.0.0.1:${targetPort}`;
  const auxPluginOriginRe = /^plugin:\/\/antigravity-lan-remote--lan-bridge(?:-[\w-]+)?$/i;
  let boundPort = port;
  const isTrustedAuxOrigin = (origin) => {
    if (!origin) return true;
    return (
      origin === `http://127.0.0.1:${boundPort}` ||
      origin === `http://localhost:${boundPort}` ||
      auxPluginOriginRe.test(origin)
    );
  };
  const server = http.createServer((req, res) => {
    const incomingOrigin = req.headers.origin;
    if (incomingOrigin && !isTrustedAuxOrigin(incomingOrigin)) {
      res.writeHead(403, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ error: { code: 'FORBIDDEN_NETWORK', message: 'Forbidden origin' } }));
      return;
    }
    const headers = {
      ...req.headers,
      host: `127.0.0.1:${targetPort}`,
      ...(incomingOrigin ? { origin: targetOrigin } : {}),
    };
    const proxyReq = client.request(
      {
        hostname: '127.0.0.1',
        port: targetPort,
        path: req.url,
        method: req.method,
        headers,
        ...(targetTls ? { rejectUnauthorized: false } : {}),
      },
      (proxyRes) => {
        const resHeaders = { ...proxyRes.headers };
        if (incomingOrigin) {
          resHeaders['access-control-allow-origin'] = incomingOrigin;
          resHeaders.vary = 'Origin';
        }
        res.writeHead(proxyRes.statusCode ?? 502, resHeaders);
        proxyRes.pipe(res);
      }
    );
    proxyReq.on('error', () => {
      if (!res.headersSent) {
        res.writeHead(502, { 'content-type': 'application/json; charset=utf-8' });
        res.end(JSON.stringify({ error: { code: 'BRIDGE_UNREACHABLE', message: 'Primary LAN Remote Bridge unreachable' } }));
      } else {
        res.destroy();
      }
    });
    req.pipe(proxyReq);
  });

  server.on('upgrade', (req, socket, head) => {
    const incomingOrigin = req.headers.origin;
    if (incomingOrigin && !isTrustedAuxOrigin(incomingOrigin)) {
      socket.destroy();
      return;
    }
    const upstream = targetTls
      ? tls.connect({ host: '127.0.0.1', port: targetPort, rejectUnauthorized: false })
      : net.connect({ host: '127.0.0.1', port: targetPort });
    upstream.on('error', () => socket.destroy());
    socket.on('error', () => upstream.destroy());
    const onConnect = () => {
      const headerLines = [`${req.method} ${req.url} HTTP/1.1`];
      for (let i = 0; i < req.rawHeaders.length; i += 2) {
        const key = req.rawHeaders[i];
        const value = req.rawHeaders[i + 1];
        const lower = key.toLowerCase();
        if (lower === 'host') {
          headerLines.push(`Host: 127.0.0.1:${targetPort}`);
        } else if (lower === 'origin') {
          headerLines.push(`Origin: ${targetOrigin}`);
        } else {
          headerLines.push(`${key}: ${value}`);
        }
      }
      upstream.write(headerLines.join('\r\n') + '\r\n\r\n');
      if (head?.length) upstream.write(head);
      upstream.pipe(socket);
      socket.pipe(upstream);
    };
    if (targetTls) upstream.once('secureConnect', onConnect);
    else upstream.once('connect', onConnect);
  });

  let monitor = null;
  let closing = false;
  const close = () =>
    new Promise((resolve) => {
      if (closing) return resolve();
      closing = true;
      clearInterval(monitor);
      server.close(() => resolve());
      server.closeAllConnections?.();
    });

  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, '127.0.0.1', () => {
      server.off('error', reject);
      boundPort = server.address().port;
      monitor = setInterval(async () => {
        const probe = await probeBridge(runtimePath, 500);
        if (!probe.alive) {
          await close();
          onTargetExit();
        }
      }, 2500);
      monitor.unref?.();
      resolve({ server, port: server.address().port, close });
    });
  });
}
