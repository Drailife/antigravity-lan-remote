import { join } from 'node:path';
import { invalid, readJson, saveJson } from './auth.mjs';
import { redact } from './approvals.mjs';

const defaults = {
  enabled: false,
  serverUrl: 'https://api.day.app',
  deviceKey: '',
  group: 'Antigravity',
  sound: '',
  notifyOnApproval: true,
  notifyOnTaskStopped: true,
  notifyOnQuestion: true,
  notifyOnError: true,
};

function stripTrailingSlashes(text) {
  return text.replace(/\/+$/, '');
}

function parseServer(text) {
  const raw = text.trim();
  const url = /^https?:\/\/[^/\\?#\s]/i.test(raw) ? URL.parse(raw) : null;
  if (!url?.hostname || url.username || url.password)
    throw invalid('Expected a valid HTTP or HTTPS Bark URL');
  return url;
}

function splitUrl(url) {
  const path = stripTrailingSlashes(url.pathname);
  const slash = path.lastIndexOf('/');
  if (slash < 0) throw invalid('Expected a device key in the Bark URL');
  let deviceKey;
  try {
    deviceKey = decodeURIComponent(path.slice(slash + 1));
  } catch {
    throw invalid('Invalid device key in the Bark URL');
  }
  return { serverUrl: url.origin + stripTrailingSlashes(path.slice(0, slash)), deviceKey };
}

function endpoint(bark, update) {
  const server = parseServer(bark.serverUrl);
  const key = bark.deviceKey.trim();
  const isUrl = /^(?:(?:https?|file|javascript|data):|[a-z][a-z\d+.-]*:\/\/)/i.test(key);
  if (Object.hasOwn(update, 'deviceKey') && isUrl)
    return splitUrl(parseServer(key));
  const path = stripTrailingSlashes(server.pathname);
  if (Object.hasOwn(update, 'serverUrl') && path && !update.deviceKey?.trim())
    return splitUrl(server);
  return { serverUrl: server.origin + path, deviceKey: key };
}

function cleanLabel(text) {
  return text.replace(/\p{Cc}/gu, '').trim().slice(0, 64);
}

export class Notifications {
  constructor({ dataDir, fetchImpl = globalThis.fetch }) {
    this.path = join(dataDir, 'notifications.json');
    this.fetchImpl = fetchImpl;
    this.config = readJson(this.path, { bark: { ...defaults } });
  }

  update({ bark: update }) {
    if (!update || typeof update !== 'object' || Array.isArray(update))
      throw invalid('Expected Bark settings');
    const bark = { ...this.config.bark };
    for (const [name, fallback] of Object.entries(defaults)) {
      if (!Object.hasOwn(update, name)) continue;
      if (typeof update[name] !== typeof fallback)
        throw invalid('Invalid Bark setting: ' + name);
      bark[name] = update[name];
    }
    Object.assign(bark, endpoint(bark, update));
    bark.deviceKey = bark.deviceKey.replace(/[\s\p{Cc}]/gu, '').slice(0, 256).toWellFormed();
    bark.group = cleanLabel(bark.group);
    bark.sound = cleanLabel(bark.sound);
    if (bark.enabled && !bark.deviceKey) throw invalid('A Bark device key is required');
    const config = { bark };
    saveJson(this.path, config);
    this.config = config;
    return config;
  }

  async sendPush(message) {
    if (this.config.bark.enabled) return this.#push(message);
  }

  async testPush(hostName) {
    if (!this.config.bark.deviceKey) throw invalid('A Bark device key is required');
    return this.#push({
      title: 'Antigravity LAN Remote',
      body: 'Bark 离线推送测试成功（来自 ' + hostName + '）',
      level: 'active',
    });
  }

  async #push(message) {
    const { serverUrl, deviceKey, group, sound } = this.config.bark;
    const signal = AbortSignal.timeout(5000);
    try {
      const { title, body, level } = message;
      const response = await this.fetchImpl(
        stripTrailingSlashes(serverUrl) + '/' + encodeURIComponent(deviceKey),
        {
          method: 'POST',
          headers: { 'content-type': 'application/json; charset=utf-8' },
          body: JSON.stringify({
            title: redact(title).slice(0, 120),
            body: redact(body).slice(0, 240),
            group: group || defaults.group,
            ...(sound ? { sound } : {}),
            level,
          }),
          signal,
          redirect: 'error',
        }
      );
      if (!response.ok) {
        void response.body?.cancel().catch(() => {});
        return { ok: false, error: 'Bark returned HTTP ' + response.status };
      }
      let result;
      try {
        result = await response.json?.();
      } catch (err) {
        if (!(err instanceof SyntaxError)) throw err;
      }
      if (result?.code !== undefined && result.code !== 200) {
        const code = Number.isInteger(result.code) ? ' (code ' + result.code + ')' : '';
        return { ok: false, error: 'Bark rejected the notification' + code };
      }
      return { ok: true };
    } catch (err) {
      return {
        ok: false,
        error: signal.aborted || err?.name === 'TimeoutError'
          ? 'Bark request timed out'
          : 'Bark request failed',
      };
    }
  }
}
