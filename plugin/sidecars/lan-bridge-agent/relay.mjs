#!/usr/bin/env node
import { fileURLToPath } from 'node:url';
import http from 'node:http';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);

const PORT = Number(process.env.LAN_RELAY_PORT || 18767);
const HOST = '127.0.0.1';
const DATA_DIR = path.join(os.homedir(), '.gemini', 'antigravity', 'sidecar_data', 'lan-bridge-agent');
const TOKEN_PATH = path.join(DATA_DIR, 'relay-token');
const STATUS_PATH = path.join(DATA_DIR, 'status.json');
const DEFAULT_AGENTAPI = path.join(
  os.homedir(),
  '.gemini',
  'antigravity',
  'bin',
  process.platform === 'win32' ? 'agentapi.exe' : 'agentapi'
);
// Windows 的 agentapi.bat 实际转到 language_server.exe agentapi。
// 直接以参数数组调用原生程序，避免命令解释器处理用户消息。
const windows = process.platform === 'win32';
const helper = path.join(process.env.LOCALAPPDATA || path.join(os.homedir(), 'AppData', 'Local'),
  'Programs', 'Antigravity', 'resources', 'bin', 'language_server.exe');
const configured = process.env.AGENTAPI_BIN;
const AGENTAPI_BIN = (configured && (!windows || /\.exe$/i.test(configured)) && configured)
  || (fs.existsSync(DEFAULT_AGENTAPI) ? DEFAULT_AGENTAPI
    : windows ? (fs.existsSync(helper) ? helper : 'agentapi.exe') : 'agentapi');
const prefix = windows && path.basename(AGENTAPI_BIN).toLowerCase() === 'language_server.exe' ? ['agentapi'] : [];
const projectPathCache = new Map();

fs.mkdirSync(DATA_DIR, { recursive: true, mode: 0o700 });

const RELAY_TOKEN = crypto.randomBytes(32).toString('hex');
fs.writeFileSync(TOKEN_PATH, `${RELAY_TOKEN}\n`, { mode: 0o600 });

function writeStatus(extra = {}) {
  const status = {
    startedAt: new Date().toISOString(),
    pid: process.pid,
    host: HOST,
    port: PORT,
    hasLsAddress: Boolean(process.env.ANTIGRAVITY_LS_ADDRESS),
    hasCsrfToken: Boolean(process.env.ANTIGRAVITY_CSRF_TOKEN),
    agentapiBin: AGENTAPI_BIN,
    agentapiExists: fs.existsSync(AGENTAPI_BIN),
    cwd: process.cwd(),
    ...extra,
  };
  fs.writeFileSync(STATUS_PATH, JSON.stringify(status, null, 2) + '\n', { mode: 0o600 });
  return status;
}

function isAuthorized(req) {
  const provided = String(req.headers['x-relay-token'] || '');
  if (!provided || provided.length !== RELAY_TOKEN.length) return false;
  return crypto.timingSafeEqual(Buffer.from(provided), Buffer.from(RELAY_TOKEN));
}

function sendJson(res, statusCode, body) {
  const payload = JSON.stringify(body);
  res.writeHead(statusCode, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(payload),
  });
  res.end(payload);
}

function readJsonBody(req, maxBytes = 256 * 1024) {
  return new Promise((resolve, reject) => {
    let total = 0;
    const chunks = [];
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > maxBytes) {
        reject(new Error('Body too large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      try {
        const raw = Buffer.concat(chunks).toString('utf8');
        resolve(raw ? JSON.parse(raw) : {});
      } catch {
        reject(new Error('Invalid JSON'));
      }
    });
    req.on('error', reject);
  });
}

async function runAgentApi(args, timeoutMs = 30000) {
  try {
    const { stdout, stderr } = await execFileAsync(AGENTAPI_BIN, [...prefix, ...args], {
      windowsHide: true,
      env: process.env,
      timeout: timeoutMs,
      maxBuffer: 1024 * 1024,
    });
    return { ok: true, code: 0, stdout: String(stdout || '').trim(), stderr: String(stderr || '').trim() };
  } catch (err) {
    return {
      ok: false,
      code: typeof err.code === 'number' ? err.code : 1,
      stdout: String(err.stdout || '').trim(),
      stderr: String(err.stderr || err.message || '').trim(),
      ...(args[0] === 'new-conversation' && err.syscall?.startsWith('spawn ') ? { delivery: 'not_sent' } : {}),
    };
  }
}

const VALID_ID_RE = /^[A-Za-z0-9_-]{8,128}$/;
const preconnectErrors = new Set(['ECONNREFUSED', 'ENOTFOUND', 'EAI_AGAIN', 'UND_ERR_CONNECT_TIMEOUT']);

function desktopCreationUnknown(res) {
  return sendJson(res, 502, {
    ok: false, delivery: 'unknown',
    error: 'Desktop conversation creation could not be confirmed. Check the desktop conversation list before retrying.',
  });
}

function agentApiConversationId(output) {
  try {
    const result = JSON.parse(output);
    const id = result?.conversationId ?? result?.conversation_id ?? result?.id;
    if (typeof id === 'string' && id.trim()) return id.trim();
  } catch { /* agentapi may print plain text. */ }
  return output.match(/\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b/i)?.[0];
}

function normalizeProjectPath(p) {
  if (typeof p !== 'string') return '';
  const trimmed = p.trim();
  if (!trimmed) return '';
  const resolved = path.resolve(trimmed).replace(/[\\/]+$/, '');
  return windows ? resolved.toLowerCase() : resolved;
}

function findProjectIdForPath(targetPath) {
  const target = normalizeProjectPath(targetPath);
  if (!target) return '';
  for (const [pid, cachedPath] of projectPathCache.entries()) {
    if (pid && cachedPath && normalizeProjectPath(cachedPath) === target) {
      return pid;
    }
  }
  return '';
}

async function fetchDesktopConversations() {
  const lsAddress = process.env.ANTIGRAVITY_LS_ADDRESS;
  const csrfToken = process.env.ANTIGRAVITY_CSRF_TOKEN;
  if (!lsAddress || !csrfToken) {
    return { ok: false, status: 503, error: 'Desktop language server credentials unavailable' };
  }
  const resp = await fetch(`http://${lsAddress}/product.v1.ConversationService/ListConversations`, {
    redirect: 'error',
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'connect-protocol-version': '1',
      'x-antigravity-csrf-token': csrfToken,
    },
    body: JSON.stringify({ pageSize: 100, includeArchived: false }),
    signal: AbortSignal.timeout(10000),
  });
  if (!resp.ok) {
    const text = await resp.text().catch(() => '');
    return { ok: false, status: 502, error: text || `LS returned ${resp.status}` };
  }
  const data = await resp.json();
  const rawConvs = Array.isArray(data.conversations) ? data.conversations : [];
  // Resolve unique uncached projectIds once via official agentapi get-conversation-metadata
  const uncachedByProject = new Map();
  for (const c of rawConvs) {
    const pid = c.metadata?.projectId;
    if (pid && !projectPathCache.has(pid) && !uncachedByProject.has(pid) && VALID_ID_RE.test(c.id || '')) {
      uncachedByProject.set(pid, c.id);
    }
  }
  await Promise.all(
    [...uncachedByProject.entries()].map(async ([pid, sampleId]) => {
      const metaRes = await runAgentApi(['get-conversation-metadata', sampleId], 8000);
      if (!metaRes.ok || !metaRes.stdout) return;
      try {
        const parsed = JSON.parse(metaRes.stdout);
        const meta = parsed?.response?.conversationMetadata?.metadata;
        const uri =
          meta?.workspaces?.[0]?.workspaceFolderAbsoluteUri ||
          meta?.workspaceUris?.[0] ||
          '';
        if (uri.startsWith('file://')) {
          projectPathCache.set(pid, fileURLToPath(uri));
        } else if (uri) {
          projectPathCache.set(pid, uri);
        } else {
          projectPathCache.set(pid, '');
        }
      } catch {}
    })
  );
  return { ok: true, data, rawConvs };
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url || '/', `http://${HOST}:${PORT}`);

  if (req.method === 'GET' && url.pathname === '/health') {
    return sendJson(res, 200, {
      ok: true,
      pid: process.pid,
      hasLsAddress: Boolean(process.env.ANTIGRAVITY_LS_ADDRESS),
      hasCsrfToken: Boolean(process.env.ANTIGRAVITY_CSRF_TOKEN),
      agentapiExists: fs.existsSync(AGENTAPI_BIN),
    });
  }

  if (!isAuthorized(req)) {
    return sendJson(res, 401, { ok: false, error: 'Unauthorized' });
  }

  try {
    if (req.method === 'GET' && url.pathname === '/list-conversations') {
      const listed = await fetchDesktopConversations();
      if (!listed.ok) {
        return sendJson(res, listed.status, { ok: false, error: listed.error });
      }
      const { data, rawConvs } = listed;
      const conversations = rawConvs.map((c) => {
        const pid = c.metadata?.projectId || '';
        return {
          id: c.id,
          title: c.annotations?.title || c.state?.summary || '',
          summary: c.state?.summary || '',
          projectId: pid,
          ...(projectPathCache.get(pid) ? { projectPath: projectPathCache.get(pid) } : {}),
          runState: c.state?.runState || '',
          updateTime: c.state?.updateTime || '',
        };
      });
      return sendJson(res, 200, {
        ok: true,
        complete: Array.isArray(data.conversations) && !data.nextPageToken,
        conversations,
      });
    }

    if (req.method === 'GET' && url.pathname.startsWith('/metadata/')) {
      const id = decodeURIComponent(url.pathname.slice('/metadata/'.length));
      if (!VALID_ID_RE.test(id)) {
        return sendJson(res, 400, { ok: false, error: 'Invalid conversationId' });
      }
      const result = await runAgentApi(['get-conversation-metadata', id]);
      return sendJson(res, result.ok ? 200 : 502, result);
    }

    if (req.method === 'POST' && url.pathname === '/send-message') {
      const body = await readJsonBody(req);
      const conversationId = String(body.conversationId || '').trim();
      const message = String(body.message || '');
      const asUser = body.asUser !== false;
      if (!VALID_ID_RE.test(conversationId)) {
        return sendJson(res, 400, { ok: false, error: 'Invalid conversationId' });
      }
      if (!message.trim()) {
        return sendJson(res, 400, { ok: false, error: 'Empty message' });
      }
      const args = ['send-message'];
      if (asUser) args.push('--as-user');
      if (body.title) args.push(`--title=${String(body.title)}`);
      if (body.model && asUser) args.push(`--model=${String(body.model)}`);
      args.push(conversationId, message);
      const result = await runAgentApi(args, 60000);
      return sendJson(res, result.ok ? 200 : 502, result);
    }

    if (req.method === 'POST' && url.pathname === '/new-conversation') {
      const body = await readJsonBody(req);
      const prompt = String(body.prompt || '');
      if (!prompt.trim()) {
        return sendJson(res, 400, { ok: false, error: 'Empty prompt' });
      }
      const requestedCwd = typeof body.cwd === 'string' ? body.cwd.trim() : '';
      let projectId = typeof body.projectId === 'string' ? body.projectId.trim() : '';
      if (!projectId && requestedCwd) {
        projectId = findProjectIdForPath(requestedCwd);
        if (!projectId) {
          await fetchDesktopConversations().catch(() => {});
          projectId = findProjectIdForPath(requestedCwd);
        }
      }

      const lsAddress = process.env.ANTIGRAVITY_LS_ADDRESS;
      const csrfToken = process.env.ANTIGRAVITY_CSRF_TOKEN;
      if (projectId && lsAddress && csrfToken) {
        try {
          const createBody = {
            projectId,
            ...(body.title ? { title: String(body.title) } : {}),
            ...(body.model ? { model: String(body.model) } : {}),
            prompt: [{ text: prompt }],
          };
          const resp = await fetch(`http://${lsAddress}/product.v1.ConversationService/CreateConversation`, {
            redirect: 'error',
            method: 'POST',
            headers: {
              'content-type': 'application/json',
              'connect-protocol-version': '1',
              'x-antigravity-csrf-token': csrfToken,
            },
            body: JSON.stringify(createBody),
            signal: AbortSignal.timeout(30000),
          });
          if (resp.ok) {
            const created = await resp.json();
            const conv = created?.conversation || created;
            const conversationId = typeof conv?.id === 'string' ? conv.id.trim() : '';
            if (!conversationId) return desktopCreationUnknown(res);
            return sendJson(res, 200, {
              ok: true,
              code: 0,
              conversationId,
              projectId,
              stdout: JSON.stringify({ conversationId }),
              via: 'create-conversation',
            });
          }
          // An explicit unsupported method is a rejection before creation.
          if (resp.status !== 405 && resp.status !== 501) return desktopCreationUnknown(res);
        } catch (err) {
          // A timeout or dropped connection after sending the POST may conceal a creation.
          if (!preconnectErrors.has(err?.cause?.code ?? err?.code)) return desktopCreationUnknown(res);
        }
      }

      const fallbackPrompt = requestedCwd && !prompt.startsWith('[工作目录:')
        ? `[工作目录: ${requestedCwd}]\n\n${prompt}`
        : prompt;
      const args = ['new-conversation'];
      if (body.title) args.push(`--title=${String(body.title)}`);
      if (body.model) args.push(`--model=${String(body.model)}`);
      args.push('--', fallbackPrompt);
      const result = await runAgentApi(args, 60000);
      if (result.delivery === 'not_sent') return sendJson(res, 503, result);
      const conversationId = result.ok && agentApiConversationId(result.stdout);
      if (!conversationId) return desktopCreationUnknown(res);
      return sendJson(res, 200, { ...result, conversationId });
    }

    if (req.method === 'POST' && url.pathname === '/delete-conversation') {
      const body = await readJsonBody(req);
      const conversationId = String(body.conversationId || '').trim();
      if (!VALID_ID_RE.test(conversationId)) {
        return sendJson(res, 400, { ok: false, error: 'Invalid conversationId' });
      }
      const lsAddress = process.env.ANTIGRAVITY_LS_ADDRESS;
      const csrfToken = process.env.ANTIGRAVITY_CSRF_TOKEN;
      if (!lsAddress || !csrfToken) {
        return sendJson(res, 503, { ok: false, error: 'Desktop language server credentials unavailable' });
      }
      const resp = await fetch(`http://${lsAddress}/product.v1.ConversationService/DeleteConversation`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'connect-protocol-version': '1',
          'x-antigravity-csrf-token': csrfToken,
        },
        body: JSON.stringify({ conversationId }),
        signal: AbortSignal.timeout(15000),
      });
      const text = await resp.text().catch(() => '');
      if (!resp.ok) {
        return sendJson(res, 502, { ok: false, error: text || `LS returned ${resp.status}` });
      }
      return sendJson(res, 200, { ok: true, conversationId });
    }

    if (req.method === 'POST' && url.pathname === '/archive-conversation') {
      const body = await readJsonBody(req);
      const conversationId = String(body.conversationId || '').trim();
      if (!VALID_ID_RE.test(conversationId)) {
        return sendJson(res, 400, { ok: false, error: 'Invalid conversationId' });
      }
      const lsAddress = process.env.ANTIGRAVITY_LS_ADDRESS;
      const csrfToken = process.env.ANTIGRAVITY_CSRF_TOKEN;
      if (!lsAddress || !csrfToken) {
        return sendJson(res, 503, { ok: false, error: 'Desktop language server credentials unavailable' });
      }
      const resp = await fetch(`http://${lsAddress}/product.v1.ConversationService/UpdateConversation`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'connect-protocol-version': '1',
          'x-antigravity-csrf-token': csrfToken,
        },
        body: JSON.stringify({ conversationId, annotations: { archived: true } }),
        signal: AbortSignal.timeout(15000),
      });
      const text = await resp.text().catch(() => '');
      if (!resp.ok) {
        return sendJson(res, 502, { ok: false, error: text || `LS returned ${resp.status}` });
      }
      return sendJson(res, 200, { ok: true, conversationId, archived: true });
    }

    if (req.method === 'POST' && url.pathname === '/rename-conversation') {
      const body = await readJsonBody(req);
      const conversationId = String(body.conversationId || '').trim();
      const title = String(body.title || '').trim();
      if (!VALID_ID_RE.test(conversationId)) {
        return sendJson(res, 400, { ok: false, error: 'Invalid conversationId' });
      }
      if (!title || title.length > 120) {
        return sendJson(res, 400, { ok: false, error: 'Invalid title' });
      }
      const lsAddress = process.env.ANTIGRAVITY_LS_ADDRESS;
      const csrfToken = process.env.ANTIGRAVITY_CSRF_TOKEN;
      if (!lsAddress || !csrfToken) {
        return sendJson(res, 503, { ok: false, error: 'Desktop language server credentials unavailable' });
      }
      const resp = await fetch(`http://${lsAddress}/product.v1.ConversationService/UpdateConversation`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'connect-protocol-version': '1',
          'x-antigravity-csrf-token': csrfToken,
        },
        body: JSON.stringify({ conversationId, annotations: { title } }),
        signal: AbortSignal.timeout(15000),
      });
      const text = await resp.text().catch(() => '');
      if (!resp.ok) {
        return sendJson(res, 502, { ok: false, error: text || `LS returned ${resp.status}` });
      }
      return sendJson(res, 200, { ok: true, conversationId, title });
    }

    return sendJson(res, 404, { ok: false, error: 'Not found' });
  } catch (err) {
    return sendJson(res, 400, { ok: false, error: err.message || 'Bad request' });
  }
});

server.listen(PORT, HOST, () => {
  const status = writeStatus({ state: 'listening' });
  console.log(
    `[lan-bridge-agent] listening on http://${HOST}:${PORT} (ls=${status.hasLsAddress}, csrf=${status.hasCsrfToken})`
  );
});

server.on('error', (err) => {
  writeStatus({ state: 'error', error: err.message });
  console.error('[lan-bridge-agent] server error:', err.message);
  process.exit(1);
});

for (const sig of ['SIGINT', 'SIGTERM']) {
  process.on(sig, () => {
    writeStatus({ state: 'stopped', signal: sig });
    server.close(() => process.exit(0));
  });
}
