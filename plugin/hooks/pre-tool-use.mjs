import { request } from 'node:http';
import { readFileSync, realpathSync } from 'node:fs';
import { join } from 'node:path';
import { homedir } from 'node:os';
import { pathToFileURL } from 'node:url';

export function dataDirectory() {
  return (
    process.env.ANTIGRAVITY_EXECUTABLE_DATA_DIR ||
    join(homedir(), '.gemini/antigravity/sidecar_data/antigravity-lan-remote/lan-bridge/data')
  );
}
export function runtimeFile(dataDir = dataDirectory()) {
  return process.env.AGY_REMOTE_RUNTIME_PATH || join(dataDir, 'runtime.json');
}
export async function postIpc(path, body, timeout) {
  const { ipcPort, ipcSecret } = JSON.parse(readFileSync(runtimeFile(), 'utf8'));
  if (!Number.isInteger(ipcPort) || ipcPort < 1 || !ipcSecret) throw Error('Invalid bridge runtime');
  const bytes = Buffer.from(JSON.stringify(body));
  return new Promise((resolve, reject) => {
    const req = request(
      {
        hostname: '127.0.0.1',
        port: ipcPort,
        path,
        method: 'POST',
        agent: false,
        headers: {
          'x-bridge-ipc-secret': ipcSecret,
          'content-type': 'application/json',
          'content-length': bytes.length,
        },
      },
      (res) => {
        let data = '';
        res.setEncoding('utf8');
        res.on('error', reject);
        res.on('data', (chunk) => {
          data += chunk;
          if (data.length > 1048576) req.destroy(Error('Oversized response'));
        });
        res.on('end', () => {
          try {
            if (res.statusCode < 200 || res.statusCode >= 300)
              throw Error('Bridge IPC returned HTTP ' + res.statusCode);
            resolve(res.statusCode === 204 ? {} : JSON.parse(data));
          } catch (error) {
            reject(error);
          }
        });
      }
    );
    const timer = setTimeout(() => req.destroy(Error('Bridge timed out')), timeout);
    req.on('error', reject);
    req.on('close', () => clearTimeout(timer));
    req.end(bytes);
  });
}
export async function runHook(name) {
  const pre = name === 'pre-tool-use';
  let result = {};
  try {
    const input = JSON.parse(readFileSync(0, 'utf8'));
    const timeout = pre ? Number(process.env.AGY_REMOTE_HOOK_TIMEOUT_MS || 155000) : 2000;
    const reply = await postIpc('/internal/hooks/' + name, input, timeout);
    if (pre) {
      if (!['ask', 'allow', 'deny', 'passthrough'].includes(reply?.decision))
        throw Error('Invalid bridge decision');
      if (reply.decision === 'passthrough') {
        result = { decision: 'ask', reason: reply.reason || 'Deferred to Antigravity' };
      } else {
        result = {
          decision: reply.decision,
          ...(typeof reply.reason === 'string' ? { reason: reply.reason } : {}),
        };
      }
    }
  } catch {
    if (pre) result = { decision: 'ask', reason: 'Bridge unavailable; deferred to Mac' };
  }
  process.stdout.write(JSON.stringify(result) + '\n');
}
const isMain =
  import.meta.main ??
  (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href);
if (isMain) await runHook('pre-tool-use');
