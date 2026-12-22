#!/usr/bin/env node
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
const AGENTAPI_BIN =
  process.env.AGENTAPI_BIN ||
  (fs.existsSync(DEFAULT_AGENTAPI)
    ? DEFAULT_AGENTAPI
    : process.platform === 'win32'
      ? 'agentapi.exe'
      : 'agentapi');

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
    const { stdout, stderr } = await execFileAsync(AGENTAPI_BIN, args, {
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
    };
  }
}

const VALID_ID_RE = /^[A-Za-z0-9_-]{8,128}$/;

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
      const args = ['new-conversation'];
      if (body.title) args.push(`--title=${String(body.title)}`);
      if (body.model) args.push(`--model=${String(body.model)}`);
      args.push('--', prompt);
      const result = await runAgentApi(args, 60000);
      return sendJson(res, result.ok ? 200 : 502, result);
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
