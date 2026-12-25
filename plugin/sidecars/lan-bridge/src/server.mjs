import http from 'node:http';
import https from 'node:https';
import { createHash, randomBytes } from 'node:crypto';
import { gzipSync } from 'node:zlib';
import { execFile } from 'node:child_process';
import { mkdirSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { homedir, hostname, tmpdir } from 'node:os';
import { basename, extname, join, relative, isAbsolute } from 'node:path';
import { promisify } from 'node:util';
import {
  Auth,
  BridgeError,
  invalid,
  isLoopback,
  isPrivate,
  readJson,
  sameSecret,
  saveJson,
} from './auth.mjs';
import { Approvals, redact } from './approvals.mjs';
import { Conversations } from './conversations.mjs';
import {
  MAX_IMAGE_FILE_BYTES,
  isImageExtension,
  isSensitiveFileName,
  listProjectDirectory,
  readProjectTextFile,
} from './files.mjs';
import { getGitCommitDetail, getGitLog } from './git.mjs';
import { Notifications } from './notifications.mjs';
import { Questions } from './questions.mjs';
import { addresses, advertise } from './bonjour.mjs';
import { loadTls } from './tls.mjs';
import { Peer, protocols, upgrade } from './ws-server.mjs';
import { dataDirectory, runtimeFile } from '../../../hooks/pre-tool-use.mjs';

const execFileAsync = promisify(execFile);
const thumbCacheDir = join(tmpdir(), 'agy-remote-thumbs');
const notFound = () => new BridgeError(404, 'NOT_FOUND', 'Unknown endpoint');
const forbidden = () =>
  new BridgeError(403, 'FORBIDDEN_NETWORK', 'Request is outside the permitted network or origin');
const unauthorized = () => new BridgeError(401, 'UNAUTHORIZED', 'Valid credentials are required');
const staticFiles = new Map([
  ['/', ['index.html', 'text/html']],
  ['/ui/index.html', ['index.html', 'text/html']],
  ['/ui/app.js', ['app.js', 'text/javascript']],
  ['/ui/qr.js', ['qr.js', 'text/javascript']],
  ['/ui/styles.css', ['styles.css', 'text/css']],
  ['/ui/styles/tokens.css', ['styles/tokens.css', 'text/css']],
  ['/ui/styles/components.css', ['styles/components.css', 'text/css']],
  ['/ui/js/api.js', ['js/api.js', 'text/javascript']],
  ['/ui/js/views.js', ['js/views.js', 'text/javascript']],
]);
const auxPluginOrigin = /^plugin:\/\/antigravity-lan-remote--lan-bridge(?:-[\w-]+)?$/i;
export function checkAccess(req, local, allowPublicNetwork) {
  const address = req.socket.remoteAddress;
  const loopbackHost = /^(?:127\.0\.0\.1|localhost|\[::1\])(?::\d+)?$/i.test(req.headers.host);
  if (!allowPublicNetwork && !isPrivate(address)) throw forbidden();
  if (local && (!isLoopback(address) || !loopbackHost)) throw forbidden();
  const origin = req.headers.origin;
  const trustedPluginOrigin =
    Boolean(origin) && isLoopback(address) && loopbackHost && auxPluginOrigin.test(origin);
  if (
    origin &&
    !trustedPluginOrigin &&
    origin !== (req.socket.encrypted ? 'https://' : 'http://') + req.headers.host
  )
    throw forbidden();
  if (local && !trustedPluginOrigin && req.headers['sec-fetch-site'] === 'cross-site') throw forbidden();
}
function json(res, status, body) {
  if (res.destroyed || res.writableEnded) return;
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
    'x-content-type-options': 'nosniff',
  });
  res.end(body === undefined ? undefined : JSON.stringify(body));
}
function errorBody(err) {
  return {
    error:
      err instanceof BridgeError
        ? { code: err.code, message: err.message, details: err.details }
        : { code: 'INTERNAL_ERROR', message: 'Bridge could not complete the request', details: {} },
  };
}
async function readObject(req, maxBytes = 1048576) {
  let n = 0;
  const parts = [];
  for await (const part of req) {
    n += part.length;
    if (n > maxBytes) throw invalid('Request body too large');
    parts.push(part);
  }
  let obj;
  try {
    obj = n ? JSON.parse(Buffer.concat(parts).toString()) : {};
  } catch {
    throw invalid('Expected JSON');
  }
  if (!obj || Array.isArray(obj) || typeof obj !== 'object') throw invalid('Expected a JSON object');
  return obj;
}
function historySince(req) {
  const value = Number(req.headers['x-conversation-since']);
  return Number.isSafeInteger(value) && value > 0 ? value : 0;
}

function inHistory(c, since) {
  return !since || c.runState !== 'idle' || c.pendingApprovalCount > 0 || Date.parse(c.updatedAt) >= since;
}

function limit(url, fallback) {
  const n = Number(url.searchParams.get('limit') ?? fallback);
  if (!Number.isSafeInteger(n) || n <= 0) throw invalid('Invalid limit');
  return n;
}

function remoteConfig(options, dataDir) {
  const env = options.remoteProxyPort === undefined ? process.env : {};
  let port = options.remoteProxyPort;
  let file;
  if (port === undefined && env.AGY_REMOTE_PROXY_PORT !== undefined) {
    const value = env.AGY_REMOTE_PROXY_PORT;
    port = value === '' ? null : /^\d+$/.test(value) ? Number(value) : NaN;
  } else if (port === undefined) {
    try {
      file = readJson(join(dataDir, 'remote-proxy.json'), null);
    } catch (error) {
      // JSON.parse errors may quote the secret in the startup log.
      if (error instanceof SyntaxError) throw new Error('Invalid JSON in remote-proxy.json');
      throw error;
    }
    if (file?.enabled === true) port = file.port;
  }
  if (port == null || port === '') port = null;
  else if (!Number.isSafeInteger(port) || port < 0 || port > 65535)
    throw new Error('Invalid remote proxy port: expected an integer from 0 to 65535');
  const host = (options.remoteProxyHost ?? env.AGY_REMOTE_PROXY_HOST ?? file?.host) || '127.0.0.1';
  const loopbackBind =
    host === 'localhost' ||
    isLoopback(host) ||
    (/^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(host) &&
      host.split('.').every((part) => Number(part) <= 255));
  if (port !== null && !loopbackBind)
    throw new Error('Invalid remote proxy host: remote listener must bind to loopback only');
  return {
    port,
    host,
    secret: options.remoteProxySecret ?? env.AGY_REMOTE_PROXY_SECRET ?? file?.secret,
    origin: options.remotePublicOrigin ?? env.AGY_REMOTE_PUBLIC_ORIGIN ?? file?.publicOrigin,
  };
}

export class Bridge {
  constructor(options = {}) {
    this.options = options;
    this.dataDir = options.dataDir ?? dataDirectory();
    const remote = remoteConfig(options, this.dataDir);
    this.remoteProxyPort = remote.port;
    this.remoteProxyHost = remote.host;
    this.remoteProxySecret = remote.secret;
    this.remotePublicOrigin = remote.origin;
    this.path = options.runtimePath ?? runtimeFile(this.dataDir);
    this.hostName = options.hostName ?? hostname();
    this.auth = new Auth({ ...options, dataDir: this.dataDir, hostName: this.hostName });
    this.ipcSecret = randomBytes(32).toString('hex');
    this.network = addresses();
    this.tls = loadTls({ ...options, ...this.network, dataDir: this.dataDir, hostName: this.hostName });
    this.peers = new Set();
    this.servers = [];
    this.sequence = 0;
    this.recentStopNotifies = new Map();
    this.notifications = new Notifications({
      dataDir: this.dataDir,
      fetchImpl: options.notificationFetchImpl ?? options.fetchImpl,
    });
    const emit = (type, payload) => this.emit(type, payload);
    this.conversations = new Conversations({
      ...options,
      dataDir: this.dataDir,
      ...(options.maxSessions === undefined && options.codexDir === undefined ? { maxSessions: 120 } : {}),
      emit,
    });
    this.approvals = new Approvals({
      ...options,
      dataDir: this.dataDir,
      online: () => (this.canReachRemote('approval') ? 1 : 0),
      emit,
    });
    this.questions = new Questions({ emit });
  }
  online() {
    return new Set(
      [...this.peers].filter((p) => !p.closed && p.identity.deviceId).map((p) => p.identity.deviceId)
    );
  }
  canReachRemote(eventKind = 'approval') {
    if (this.online().size > 0) return true;
    if (!this.auth.devices.length) return false;
    const { bark } = this.notifications.config;
    if (!bark?.enabled) return false;
    return eventKind === 'question' ? Boolean(bark.notifyOnQuestion) : Boolean(bark.notifyOnApproval);
  }
  health() {
    return {
      bridgeId: this.auth.bridgeId,
      hostName: this.hostName,
      protocolVersion: 1,
      remoteMode: this.approvals.mode,
      pairingActive: Boolean(this.auth.active),
      tlsEnabled: Boolean(this.tls),
      tlsFingerprint: this.tls?.fingerprint ?? null,
    };
  }
  supportsDeepSeek(req, isLocalAdmin = false) {
    if (isLocalAdmin) return true;
    const raw = String(req?.headers?.['x-client-capabilities'] || '').toLowerCase();
    return raw.split(',').map((s) => s.trim()).includes('deepseek');
  }
  supportsClaude(req, isLocalAdmin = false) {
    if (isLocalAdmin) return true;
    const raw = String(req?.headers?.['x-client-capabilities'] || '').toLowerCase();
    return raw.split(',').map((s) => s.trim()).includes('claude');
  }
  snapshot({ includeDeepSeek = true, includeClaude = true, since = 0 } = {}) {
    const convs = this.conversations.list(Infinity).filter((c) => {
      if (!inHistory(c, since)) return false;
      if (!includeDeepSeek && c.provider === 'deepseek') return false;
      if (!includeClaude && c.provider === 'claude') return false;
      return true;
    });
    return {
      mode: this.approvals.mode,
      hostName: this.hostName,
      pendingApprovals: this.approvals.list(),
      conversations: convs,
      pendingQuestions: this.questions.list(),
      connectedDevices: this.auth.list(this.online()).filter((d) => d.online),
    };
  }
  envelope(type, payload) {
    return JSON.stringify({ type, seq: ++this.sequence, timestamp: new Date().toISOString(), payload });
  }
  emit(type, payload) {
    const approvalEvent = type === 'approval.requested' || type === 'approval.resolved';
    let wire = payload;
    if (type === 'approval.resolved') {
      const { id, status, decision, resolvedBy, resolvedAt } = payload;
      wire = { id, status, decision, resolvedBy, resolvedAt };
    }
    const isDeepSeekEvent =
      (type === 'conversation.updated' && payload?.provider === 'deepseek') ||
      ((type === 'transcript.delta' || type === 'task.stopped' || type === 'conversation.deleted') &&
        typeof payload?.conversationId === 'string' &&
        payload.conversationId.startsWith('dsh:'));
    const isClaudeEvent =
      (type === 'conversation.updated' && payload?.provider === 'claude') ||
      ((type === 'transcript.delta' || type === 'task.stopped' || type === 'conversation.deleted') &&
        typeof payload?.conversationId === 'string' &&
        payload.conversationId.startsWith('claude:'));
    const recipients = [];
    for (const peer of this.peers) {
      if (isDeepSeekEvent && !peer.supportsDeepSeek) continue;
      if (isClaudeEvent && !peer.supportsClaude) continue;
      if (type === 'transcript.delta' && !peer.subscriptions.has(payload.conversationId)) continue;
      recipients.push(peer);
    }
    if (recipients.length) {
      const message = this.envelope(type, wire);
      for (const peer of recipients) peer.send(message);
    }
    if (approvalEvent) {
      const id = payload.conversationId;
      const count = this.approvals.list().filter((a) => a.conversationId === id).length;
      this.conversations.setPending(id, count);
    }
    this.notify(type, payload);
  }
  notify(type, payload) {
    if (this.approvals.mode !== 'remote') return;
    const { bark } = this.notifications.config;
    if (!bark.enabled) return;
    if (type === 'approval.requested' && bark.notifyOnApproval) {
      this.notifications.sendPush({
        title: `[${payload.riskLevel.toUpperCase()}] 待审批 · ${payload.toolName}`,
        body: payload.redactedPreview,
        level: 'timeSensitive',
      });
    } else if (type === 'task.stopped') {
      const { conversationId, error, title, summary } = payload;
      if (error ? !bark.notifyOnError : !bark.notifyOnTaskStopped) return;
      const dedupeKey = `${conversationId || title}:${error ? 'err' : 'ok'}`;
      const now = Date.now();
      const last = this.recentStopNotifies.get(dedupeKey) ?? 0;
      if (now - last < 5000) return;
      this.recentStopNotifies.set(dedupeKey, now);
      if (this.recentStopNotifies.size > 100) {
        for (const [k, ts] of this.recentStopNotifies) {
          if (now - ts >= 5000) this.recentStopNotifies.delete(k);
        }
      }
      this.notifications.sendPush({
        title: (error ? '任务异常中断 · ' : '任务已完成 · ') + title,
        body: error || summary,
        level: error ? 'timeSensitive' : 'active',
      });
    } else if (type === 'question.requested' && bark.notifyOnQuestion) {
      this.notifications.sendPush({
        title: 'Agent 需要确认',
        body: payload.question,
        level: 'timeSensitive',
      });
    }
  }
  async internal(req, res, path) {
    if (!isLoopback(req.socket.remoteAddress)) throw forbidden();
    if (!sameSecret(req.headers['x-bridge-ipc-secret'], this.ipcSecret)) throw unauthorized();
    if (req.method !== 'POST') throw notFound();
    const input = await readObject(req);
    const abort = new AbortController();
    res.once('close', () => abort.abort());
    switch (path) {
      case '/internal/ping':
        return json(res, 200, {
          ok: true,
          pid: process.pid,
          bridgeId: this.auth.bridgeId,
          lanPort: this.lanPort,
          webUiPort: this.webUiPort ?? this.lanPort,
          remoteProxyPort: this.remoteProxyPort,
          tlsEnabled: Boolean(this.tls),
          startedAt: this.runtime?.startedAt ?? null,
        });
      case '/internal/hooks/pre-tool-use':
        this.conversations.observe(input, 'running');
        if (this.conversations.isStopping(input.conversationId))
          return json(res, 200, { decision: 'deny', reason: '用户已请求停止任务，请结束本轮，不再执行工具。' });
        return json(res, 200, await this.approvals.request(input, abort.signal));
      case '/internal/hooks/post-tool-use': {
        const error = typeof input.error === 'string' ? input.error : input.error?.message;
        const tool = input.toolCall?.name;
        this.conversations.observe(input, 'running', error || (tool ? tool + ' completed' : undefined));
        return json(res, 204);
      }
      case '/internal/hooks/stop': {
        this.conversations.scan();
        const c = this.conversations.observe(
          input,
          input.continuationActive || input.fullyIdle === false ? 'running' : 'idle'
        );
        this.emit('task.stopped', {
          conversationId: input.conversationId ?? '',
          title: c?.title ?? '',
          terminationReason: input.terminationReason ?? '',
          error: input.error
            ? redact(typeof input.error === 'string' ? input.error : JSON.stringify(input.error))
            : null,
          summary: redact(input.summary ?? c?.lastMessagePreview ?? ''),
        });
        return json(res, 204);
      }
      case '/internal/mcp/question':
        return json(
          res,
          200,
          await this.questions.request(
            input,
            this.approvals.mode,
            this.canReachRemote('question') ? 1 : 0,
            abort.signal
          )
        );
      default:
        throw notFound();
    }
  }
  checkRemote(req) {
    if (this.remoteProxySecret && !sameSecret(req.headers['x-remote-proxy-secret'], this.remoteProxySecret))
      throw forbidden();
    const origin = req.headers.origin;
    if (origin !== undefined && (!this.remotePublicOrigin || origin !== this.remotePublicOrigin))
      throw forbidden();
  }
  async handle(req, res, kind = 'lan') {
    try {
      const remote = kind === 'remote';
      if (remote) this.checkRemote(req);
      const url = new URL(req.url, 'http://localhost');
      // Older in-process hook callers pass true for IPC.
      if (kind === 'ipc' || kind === true) return await this.internal(req, res, url.pathname);
      const local = url.pathname.startsWith('/api/v1/local/');
      if (remote) {
        if (local || !url.pathname.startsWith('/api/v1/')) throw forbidden();
      } else checkAccess(req, local, this.options.allowPublicNetwork);
      const asset = staticFiles.get(url.pathname);
      if (req.method === 'GET' && asset) {
        const bytes = readFileSync(new URL('./ui/' + asset[0], import.meta.url));
        const headers = {
          'content-type': asset[1] + '; charset=utf-8',
          'cache-control': 'no-store',
          'x-content-type-options': 'nosniff',
        };
        if (req.headers.origin) {
          headers['access-control-allow-origin'] = req.headers.origin;
          headers.vary = 'Origin';
        }
        res.writeHead(200, headers);
        return res.end(bytes);
      }
      if (!url.pathname.startsWith('/api/v1/')) throw notFound();
      const path = url.pathname.slice(local ? '/api/v1/local/'.length : '/api/v1/'.length);
      const route = req.method + ' ' + path;
      const pair = !local && route === 'POST pair';
      if (remote && pair) throw forbidden();
      if (!local && route === 'GET health') {
        if (remote) this.auth.authenticate(req.headers.authorization);
        return json(res, 200, this.health());
      }
      const auth = () =>
        local
          ? { isLocalAdmin: true, deviceId: null }
          : this.auth.authenticate(req.headers.authorization);
      if (!pair) auth();
      const isMediaUpload = !local && route === 'POST media/upload';
      const body = ['POST', 'PUT'].includes(req.method)
        ? await readObject(req, isMediaUpload ? 12 * 1024 * 1024 : 1048576)
        : {};
      if (pair) return json(res, 200, this.auth.pair(body));
      // A device can be revoked while its request body is arriving.
      const actor = auth();
      actor.supportsDeepSeek = this.supportsDeepSeek(req, actor.isLocalAdmin);
      actor.historySince = historySince(req);
      actor.appleClient = ['ios', 'watchos'].includes(req.headers['x-client-platform']?.toLowerCase());
      actor.supportsClaude = this.supportsClaude(req, actor.isLocalAdmin);
      if (!local && route === 'GET media') {
        return await this.serveMedia(res, url.searchParams.get('path'), url.searchParams.get('variant'));
      }
      if (isMediaUpload) {
        return json(res, 200, this.saveUploadedMedia(body));
      }
      if (!local && route === 'GET files/read') {
        const extraRoots = (this.conversations.listWorkspaces().workspaces ?? []).map((w) => w.path);
        const fileData = readProjectTextFile(url.searchParams.get('path'), { extraRoots });
        const rawJson = Buffer.from(JSON.stringify(fileData), 'utf8');
        const acceptsGzip = /\bgzip\b/i.test(String(req.headers['accept-encoding'] || ''));
        if (acceptsGzip && rawJson.length > 1024) {
          const compressed = gzipSync(rawJson, { level: 6 });
          res.writeHead(200, {
            'content-type': 'application/json; charset=utf-8',
            'content-encoding': 'gzip',
            'content-length': compressed.length,
            'cache-control': 'no-store',
            'x-content-type-options': 'nosniff',
          });
          return res.end(compressed);
        }
        return json(res, 200, fileData);
      }
      const result = await this.api(route, url, body, actor);
      json(res, 200, result);
    } catch (err) {
      json(res, err instanceof BridgeError ? err.status : 500, errorBody(err));
    }
  }
  async serveMedia(res, rawPath, variant) {
    const isLocalAbs =
      typeof rawPath === 'string' &&
      ((rawPath.startsWith('/') && !rawPath.startsWith('//')) || /^[A-Za-z]:[\\/]/.test(rawPath));
    if (!isLocalAbs) {
      throw invalid('Invalid media path');
    }
    if (!isImageExtension(rawPath)) throw invalid('Unsupported media type');
    let resolved;
    try {
      resolved = realpathSync(rawPath);
    } catch {
      throw notFound();
    }
    const home = homedir();
    const extraRoots = (this.conversations.listWorkspaces().workspaces ?? []).map((w) => w.path);
    const allowedRoots = [
      join(home, '.gemini', 'antigravity', 'brain'),
      join(home, '.gemini', 'antigravity-cli', 'brain'),
      join(home, '.codex'),
      join(home, '.dsh'),
      join(home, '.claude'),
      join(home, 'Documents'),
      join(home, 'Desktop'),
      join(home, 'Downloads'),
      join(home, 'Projects'),
      join(home, 'Code'),
      tmpdir(),
      '/tmp',
      ...extraRoots,
    ];
    const inAllowedRoot = allowedRoots.some((root) => {
      try {
        const realRoot = realpathSync(root);
        const rel = relative(realRoot, resolved);
        return rel && !rel.startsWith('..') && !isAbsolute(rel);
      } catch {
        return false;
      }
    });
    if (!inAllowedRoot) throw forbidden();
    if (isSensitiveFileName(basename(resolved))) {
      throw new BridgeError(403, 'FORBIDDEN_PATH', 'Sensitive credential files cannot be viewed remotely');
    }
    if (!isImageExtension(resolved)) throw invalid('Unsupported media type');
    const ext = extname(resolved).slice(1).toLowerCase();
    let st;
    try {
      st = statSync(resolved);
    } catch {
      throw notFound();
    }
    if (!st.isFile()) throw invalid('Media file unavailable');
    if (st.size > MAX_IMAGE_FILE_BYTES) {
      throw new BridgeError(413, 'FILE_TOO_LARGE', '图片大小超过 10 MB 硬性限制，为节省流量不允许查看');
    }
    if (variant === 'thumb' && ext !== 'gif' && st.size > 150 * 1024 && process.platform === 'darwin') {
      try {
        mkdirSync(thumbCacheDir, { recursive: true, mode: 0o700 });
        const key = createHash('sha256')
          .update(`${resolved}:${st.size}:${st.mtimeMs}`)
          .digest('hex')
          .slice(0, 24);
        const thumbPath = join(thumbCacheDir, `${key}.jpg`);
        let thumbExists = false;
        try {
          thumbExists = statSync(thumbPath).isFile();
        } catch {}
        if (!thumbExists) {
          await execFileAsync(
            '/usr/bin/sips',
            ['-Z', '960', '-s', 'format', 'jpeg', '-s', 'formatOptions', '76', resolved, '--out', thumbPath],
            { timeout: 10000 }
          );
        }
        const thumbBytes = readFileSync(thumbPath);
        res.writeHead(200, {
          'content-type': 'image/jpeg',
          'content-length': thumbBytes.length,
          'cache-control': 'private, max-age=86400',
          'x-content-type-options': 'nosniff',
        });
        return res.end(thumbBytes);
      } catch {
        /* Fall back to original image if sips fails. */
      }
    }
    const mimeMap = {
      png: 'image/png',
      jpg: 'image/jpeg',
      jpeg: 'image/jpeg',
      webp: 'image/webp',
      gif: 'image/gif',
      heic: 'image/heic',
    };
    const bytes = readFileSync(resolved);
    res.writeHead(200, {
      'content-type': mimeMap[ext] || 'application/octet-stream',
      'content-length': bytes.length,
      'cache-control': 'private, max-age=3600',
      'x-content-type-options': 'nosniff',
    });
    res.end(bytes);
  }
  saveUploadedMedia(body) {
    const mimeMap = {
      'image/jpeg': 'jpg',
      'image/jpg': 'jpg',
      'image/png': 'png',
      'image/webp': 'webp',
      'image/gif': 'gif',
      'image/heic': 'heic',
    };
    const mimeType = typeof body.mimeType === 'string' ? body.mimeType.toLowerCase().trim() : 'image/jpeg';
    const ext = mimeMap[mimeType];
    if (!ext) throw invalid('Unsupported image mimeType');
    if (typeof body.dataBase64 !== 'string' || !body.dataBase64.trim()) {
      throw invalid('Expected dataBase64');
    }
    const bytes = Buffer.from(body.dataBase64, 'base64');
    if (!bytes.length || bytes.length > 8 * 1024 * 1024) {
      throw invalid('Image must be between 1 byte and 8 MB');
    }
    const convId = typeof body.conversationId === 'string' ? body.conversationId.trim() : '';
    const validConv =
      /^[A-Za-z0-9_-]{8,80}$/.test(convId) &&
      !convId.startsWith('codex:') &&
      !convId.startsWith('dsh:') &&
      !convId.startsWith('claude:');
    const brainRoot = join(homedir(), '.gemini', 'antigravity', 'brain');
    const dir = validConv
      ? join(brainRoot, convId, '.user_uploaded')
      : join(brainRoot, '_mobile_uploads');
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    const filename = `mobile_${Date.now()}_${randomBytes(4).toString('hex')}.${ext}`;
    const targetPath = join(dir, filename);
    writeFileSync(targetPath, bytes, { mode: 0o600 });
    return { ok: true, path: targetPath, mimeType, size: bytes.length };
  }
  async api(route, url, body, actor) {
    const admin = actor.isLocalAdmin;
    if (admin) {
      switch (route) {
        case 'GET overview':
          await this.conversations.refresh();
          return {
            ...this.health(),
            ...this.snapshot(),
            codexAvailable: this.conversations.codexAvailable,
          codexDesktopAvailable: this.conversations.codex?.hasDaemonSocket() ?? false,
            deepseekAvailable: this.conversations.deepseekAvailable,
            claudeAvailable: this.conversations.claudeAvailable,
            port: this.lanPort,
            remoteProxyPort: this.remoteProxyPort,
            webUiPort: this.webUiPort ?? this.lanPort,
            ...this.network,
            pairingSession: this.auth.active,
            devices: this.auth.list(this.online()),
            rules: this.approvals.rules,
            hostTurboMode: this.approvals.isHostTurboActive(),
            notifications: this.notifications.config,
            wsTicket: this.auth.issueWsTicket(actor).ticket,
          };
        case 'POST pairing/start':
          return this.auth.startPairing(
            this.network.lanAddresses[0] ?? this.network.tailscaleAddresses[0] ?? '127.0.0.1',
            this.lanPort,
            this.tls?.fingerprint
          );
        case 'POST pairing/cancel':
          this.auth.cancel();
          return { cancelled: true };
        case 'GET usage':
          return this.conversations.fetchUsage(url.searchParams.get('refresh') === '1');
        case 'GET models':
          return this.conversations.fetchModels(url.searchParams.get('refresh') === '1');
        case 'GET workspaces':
          return this.conversations.listWorkspaces();
      }
    }
    switch (route) {
      case 'GET codex-projects':
        if (!this.conversations.codex) throw new BridgeError(503, 'CODEX_UNAVAILABLE', 'Codex 不可用');
        return { projects: await this.conversations.codex.listDesktopProjects() };
      case 'POST ws-ticket':
        return this.auth.issueWsTicket({ ...actor, ttlMs: admin ? 30000 : 15000 });
      case 'PUT mode': {
        const result = this.approvals.setMode(body.mode, body.deferPending);
        if (body.mode === 'desk') this.questions.deferAll();
        return result;
      }
      case 'PUT rules':
        return this.approvals.updateRules(body);
      case 'GET notifications':
        return this.notifications.config;
      case 'PUT notifications':
        return this.notifications.update(body);
      case 'POST notifications/test':
        return this.notifications.testPush(this.hostName);
      case 'POST conversations':
        return this.conversations.createConversation(body.prompt, body.title, body);
    }
    const parts = route.split('/');
    let id = parts[1];
    if (id && parts[0].endsWith(' conversations')) {
      try {
        id = decodeURIComponent(id);
      } catch {
        throw invalid('Invalid conversation ID');
      }
      if (/[\/\0]/.test(id)) throw invalid('Invalid conversation ID');
    }
    if (id && parts.length === 2 && parts[0] === 'DELETE devices') {
      const result = this.auth.revoke(id);
      for (const peer of this.peers) if (peer.identity.deviceId === id) peer.close(1008);
      return result;
    }
    if (!admin && id && parts.length === 2 && parts[0] === 'DELETE conversations') {
      if (url.searchParams.get('confirm') !== 'true') {
        throw invalid('Deletion requires explicit confirmation (?confirm=true)');
      }
      return this.conversations.deleteConversation(id);
    }
    if (id && parts.length === 3) {
      if (parts[0] === 'POST approvals' && parts[2] === 'decision')
        return { approval: this.approvals.decide(id, body, actor.deviceId ?? 'mac') };
      if (parts[0] === 'POST questions' && parts[2] === 'answer')
        return { question: this.questions.answer(id, body) };
      if (parts[0] === 'POST conversations' && parts[2] === 'cancel') {
        // 立即释放被审批挂起的调用，避免桌面端等审批结束后才接收停止消息。
        const result = this.conversations.cancelConversation(id, body?.expectedTurnId);
        if (this.conversations.isStopping(id)) {
          for (const pending of this.approvals.list()) {
            if (pending.conversationId === id)
              this.approvals.resolve(pending.id, 'deny', '用户已请求停止任务', actor.deviceId ?? 'mac', 'denied');
          }
        }
        return result;
      }
      if (!admin && parts[0] === 'POST conversations' && parts[2] === 'archive')
        return this.conversations.archiveConversation(id);
      if (!admin && parts[0] === 'POST conversations' && parts[2] === 'rename')
        return this.conversations.renameConversation(id, body?.title);
      if (!admin && parts[0] === 'POST conversations' && parts[2] === 'desktop-session') {
        if (!this.conversations.codex) throw invalid('Codex 桌面服务不可用');
        return this.conversations.codex.openDesktopSession(id, body.action, body.turnId);
      }
      if (!admin && parts[0] === 'POST conversations' && parts[2] === 'followup') {
        if (!body.delivery) throw invalid('Missing delivery mode');
        return this.conversations.sendMessage(id, body.text, {
          model: body.model,
          images: body.images,
          delivery: body.delivery,
          expectedTurnId: body.expectedTurnId,
          permissionMode: body.permissionMode,
        });
      }
      if (parts[0] === 'POST conversations' && parts[2] === 'messages')
        return this.conversations.sendMessage(id, body.text, {
          model: body.model,
          images: body.images,
          permissionMode: body.permissionMode,
        });
      if (parts[0] === 'GET conversations' && parts[2] === 'transcript') {
        await this.conversations.refresh(id);
        return {
          conversationId: id,
          items: this.conversations.transcript(
            id,
            url.searchParams.get('afterEventId'),
            limit(url, 50),
            url.searchParams.get('beforeEventId')
          ),
        };
      }
    }
    if (admin) throw notFound();
    switch (route) {
      case 'GET devices':
        return { devices: this.auth.list(this.online()) };
      case 'GET status':
        return {
          codexAvailable: this.conversations.codexAvailable,
          codexDesktopAvailable: this.conversations.codex?.hasDaemonSocket() ?? false,
          deepseekAvailable: this.conversations.deepseekAvailable,
          claudeAvailable: this.conversations.claudeAvailable,
          mode: this.approvals.mode,
          hostName: this.hostName,
          bridgeId: this.auth.bridgeId,
          onlineDeviceCount: this.online().size,
          pendingApprovalCount: this.approvals.pending.size,
          hostTurboMode: this.approvals.isHostTurboActive(),
          activeConversationCount: this.conversations
            .list(Infinity)
            .filter((c) => c.runState !== 'idle').length,
        };
      case 'GET approvals':
        return { approvals: this.approvals.list(url.searchParams.get('status') ?? 'pending') };
      case 'GET rules':
        return this.approvals.rules;
      case 'GET conversations': {
        await this.conversations.refresh();
        const requested = limit(url, 160);
        // Installed Apple clients use 160 for a full refresh and replace the entire snapshot.
        const count = actor.appleClient && requested === 160 ? Infinity : requested;
        const list = this.conversations.list(Infinity).filter((c) => {
          if (!inHistory(c, actor.historySince)) return false;
          if (!actor.supportsDeepSeek && c.provider === 'deepseek') return false;
          if (!actor.supportsClaude && c.provider === 'claude') return false;
          return true;
        });
        return { conversations: list.slice(0, count) };
      }
      case 'GET usage':
        return this.conversations.fetchUsage(url.searchParams.get('refresh') === '1');
      case 'GET models':
        return this.conversations.fetchModels(url.searchParams.get('refresh') === '1');
      case 'GET workspaces':
        return this.conversations.listWorkspaces();
      case 'GET skills':
        return this.conversations.listSkills(url.searchParams.get('refresh') === '1', url.searchParams.get('provider'));
      case 'GET files/list': {
        const extraRoots = (this.conversations.listWorkspaces().workspaces ?? []).map((w) => w.path);
        return listProjectDirectory(url.searchParams.get('path'), { extraRoots });
      }
      case 'GET git/log': {
        const extraRoots = (this.conversations.listWorkspaces().workspaces ?? []).map((w) => w.path);
        const rawSkip = url.searchParams.get('skip');
        const skip = rawSkip == null ? 0 : Number(rawSkip);
        if (!Number.isSafeInteger(skip) || skip < 0) throw invalid('Invalid skip');
        return getGitLog(url.searchParams.get('path'), {
          extraRoots,
          limit: limit(url, 30),
          skip,
        });
      }
      case 'GET git/commit': {
        const extraRoots = (this.conversations.listWorkspaces().workspaces ?? []).map((w) => w.path);
        return getGitCommitDetail(url.searchParams.get('path'), url.searchParams.get('hash'), { extraRoots });
      }
      default:
        throw notFound();
    }
  }
  socketCommand(peer, text) {
    try {
      let msg;
      try {
        msg = JSON.parse(text);
      } catch {
        throw invalid('Expected JSON command');
      }
      const p = msg?.payload;
      if (!p || typeof p !== 'object' || Array.isArray(p)) throw invalid('Expected command payload');
      switch (msg.type) {
        case 'ping':
          return peer.send(this.envelope('pong', { serverTime: new Date().toISOString() }));
        case 'subscribe':
        case 'unsubscribe':
          if (typeof p.conversationId !== 'string' || !p.conversationId)
            throw invalid('Expected conversationId');
          if (msg.type === 'subscribe') peer.subscriptions.add(p.conversationId);
          else peer.subscriptions.delete(p.conversationId);
          return;
        case 'approval.decide':
          return this.approvals.decide(p.id, p, peer.identity.deviceId ?? 'mac');
        case 'question.answer':
          return this.questions.answer(p.id, p);
        default:
          throw invalid('Unknown command');
      }
    } catch (err) {
      peer.send(this.envelope('error', errorBody(err).error));
    }
  }
  connect(req, socket, head, kind = 'lan') {
    try {
      const remote = kind === 'remote';
      if (remote) this.checkRemote(req);
      const url = new URL(req.url, 'http://localhost');
      if (url.pathname !== '/ws') throw notFound();
      const query = url.searchParams.has('ticket');
      if (remote && query) throw forbidden();
      if (!remote) checkAccess(req, query, this.options.allowPublicNetwork);
      let actor;
      if (query) actor = this.auth.consumeTicket(url.searchParams.get('ticket'));
      else if (req.headers.authorization) actor = this.auth.authenticate(req.headers.authorization);
      else {
        const offers = protocols(req);
        const ticket = offers.find((p) => p.startsWith('agyremote.ticket.'));
        if (!ticket || !offers.includes('agyremote.v1')) throw unauthorized();
        actor = this.auth.consumeTicket(ticket.slice('agyremote.ticket.'.length));
      }
      if (remote && (actor.isLocalAdmin || !actor.deviceId)) throw forbidden();
      if (actor.isLocalAdmin) checkAccess(req, true, this.options.allowPublicNetwork);
      upgrade(req, socket);
      const peer = new Peer(
        socket,
        (text) => this.socketCommand(peer, text),
        () => this.peers.delete(peer)
      );
      peer.identity = actor;
      peer.supportsDeepSeek = this.supportsDeepSeek(req, actor.isLocalAdmin);
      peer.supportsClaude = this.supportsClaude(req, actor.isLocalAdmin);
      peer.subscriptions = new Set();
      this.peers.add(peer);
      peer.send(
        this.envelope(
          'snapshot',
          this.snapshot({
            since: historySince(req),
            includeDeepSeek: peer.supportsDeepSeek,
            includeClaude: peer.supportsClaude,
          })
        )
      );
      if (head.length) peer.receive(head);
    } catch (err) {
      const status = err instanceof BridgeError ? err.status : 500;
      const bytes = JSON.stringify(errorBody(err));
      socket.on('error', () => socket.destroy());
      socket.end(
        'HTTP/1.1 ' +
          status +
          ' ' +
          http.STATUS_CODES[status] +
          '\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: ' +
          Buffer.byteLength(bytes) +
          '\r\n\r\n' +
          bytes
      );
    }
  }
  async listen(host, port, kind) {
    const handler = (req, res) => this.handle(req, res, kind);
    const server =
      kind === 'lan' && this.tls ? https.createServer(this.tls, handler) : http.createServer(handler);
    if (kind !== 'ipc') server.on('upgrade', (req, socket, head) => this.connect(req, socket, head, kind));
    this.servers.push(server);
    return new Promise((resolve, reject) => {
      server.once('error', reject);
      server.listen(port, host, () => {
        server.off('error', reject);
        resolve(server.address().port);
      });
    });
  }
  async start() {
    const o = this.options;
    const ipcPort = await this.listen('127.0.0.1', o.ipcPort ?? 0, 'ipc');
    this.lanPort = await this.listen(
      o.lanHost ?? (process.env.AGY_REMOTE_LAN_HOST || '0.0.0.0'),
      Number(o.lanPort ?? (process.env.AGY_REMOTE_LAN_PORT || 18765)),
      'lan'
    );
    const aux = o.webUiPort ?? process.env.ANTIGRAVITY_SIDECAR_WEB_PORT;
    const webUiPort =
      aux != null && aux !== '' && Number(aux) !== this.lanPort
        ? await this.listen('127.0.0.1', Number(aux), 'aux')
        : this.lanPort;
    this.webUiPort = webUiPort;
    if (this.remoteProxyPort !== null)
      this.remoteProxyPort = await this.listen(this.remoteProxyHost, this.remoteProxyPort, 'remote');
    this.conversations.start();
    await this.conversations.refresh();
    this.runtime = {
      pid: process.pid,
      bridgeId: this.auth.bridgeId,
      hostName: this.hostName,
      ipcHost: '127.0.0.1',
      ipcPort,
      ipcSecret: this.ipcSecret,
      lanPort: this.lanPort,
      remoteProxyPort: this.remoteProxyPort,
      webUiPort,
      tlsEnabled: Boolean(this.tls),
      tlsFingerprint: this.tls?.fingerprint ?? null,
      startedAt: new Date().toISOString(),
    };
    saveJson(this.path, this.runtime);
    if (o.bonjour !== false && process.platform === 'darwin')
      this.stopBonjour = advertise(this.runtime);
    this.heartbeat = setInterval(() => {
      for (const peer of this.peers) peer.heartbeat();
    }, 30000);
    this.heartbeat.unref();
    return this;
  }
  async close() {
    if (this.closing) return this.closing;
    clearInterval(this.heartbeat);
    this.stopBonjour?.();
    this.conversations.close();
    this.approvals.setMode('desk');
    this.questions.deferAll();
    for (const peer of this.peers) peer.close(1001);
    if (this.runtime) {
      const current = readJson(this.path, null);
      if (current?.pid === process.pid && current.ipcSecret === this.ipcSecret)
        rmSync(this.path, { force: true });
    }
    this.closing = Promise.all(
      this.servers
        .filter((s) => s.listening)
        .map(
          (s) =>
            new Promise((resolve) => {
              s.close(resolve);
              s.closeAllConnections();
            })
        )
    );
    await this.closing;
  }
}
export async function startBridge(options) {
  const bridge = new Bridge(options);
  try {
    return await bridge.start();
  } catch (err) {
    await bridge.close();
    throw err;
  }
}
