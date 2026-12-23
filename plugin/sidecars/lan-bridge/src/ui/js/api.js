(() => {
const providers = {
  antigravity: { id: 'antigravity', label: 'Antigravity', shortLabel: 'AGY', colorToken: '--provider-agy' },
  codex: { id: 'codex', label: 'Codex', shortLabel: 'Codex', colorToken: '--provider-codex' },
  claude: { id: 'claude', label: 'Claude Code', shortLabel: 'Claude', colorToken: '--provider-claude' },
  deepseek: { id: 'deepseek', label: 'DeepSeek', shortLabel: 'DeepSeek', colorToken: '--provider-deepseek' },
};

function projectGroups(rows) {
  const groups = new Map();
  for (const row of rows) {
    const path = row.projectPath?.trim() || '';
    const windows = /^(?:[a-z]:[\\/]|\\\\)/i.test(path);
    const folder = windows ? path.replaceAll('\\', '/').toLowerCase().replace(/\/+$/, '') : path;
    const id = row.desktopProjectId;
    const key = id === '' ? 'recent' : id != null ? providerMeta(row.provider).id + ':' + id :
      folder ? 'dir:' + folder : 'other';
    const name = key === 'recent' ? '最近' : key === 'other' ? '其他会话' :
      row.desktopProjectName || path.split(/[\\/]/).filter(Boolean).at(-1) || id;
    if (!groups.has(key)) groups.set(key, { key, name, rows: [] });
    groups.get(key).rows.push(row);
  }
  const rank = g => g.key === 'recent' ? 0 : g.key === 'other' ? 1 : 2;
  // 输入已按更新时间降序，普通项目沿用首条会话的顺序。
  return [...groups.values()].sort((a,b) => rank(a) - rank(b));
}

function modelChoices(models, provider, desktop) {
  return (models[provider] ?? []).map(item => typeof item === 'string' ? {id:item, label:item} : item)
    .filter(item => !(provider === 'codex' && desktop && item.id.endsWith(':fast')));
}

// 保留服务返回的原始 ID，选择器只组合目录中实际存在的选项。
function modelFamilies(options, provider) {
  const families = new Map();
  for (const {id, label} of options) {
    const match = provider === 'codex' ? /^cx:([^:]+):([^:]+)(:fast)?$/.exec(id) :
      provider === 'antigravity' ? /^(.+)-(low|medium|high|xhigh|max|ultra)$/.exec(id) : null;
    const key = match ? 'family:' + match[1] : id;
    const name = match ? (label && label !== id ? label : match[1]).replace(/\s*\((?:light|low|medium|high|xhigh|max|ultra|persistent)(?: · Fast)?\)$/i, '') : label || id;
    if (!families.has(key)) families.set(key, {name, levels: new Map()});
    const levels = families.get(key).levels;
    const level = match?.[2] || '';
    if (!levels.has(level)) levels.set(level, {});
    levels.get(level)[match?.[3] ? 'fast' : 'normal'] = id;
  }
  return [...families.values()];
}

function createInitialState() {
  const location = globalThis.window?.location;
  const isPluginPane = location?.protocol === 'plugin:';
  const isLoopback = ['127.0.0.1', 'localhost', '::1', '[::1]'].includes(location?.hostname);
  return {
    isAdmin: isPluginPane || isLoopback,
    isPluginPane,
    token: storageGet('agy_lan_remote_token'),
    deviceId: storageGet('agy_lan_remote_device_id'),
    activeView: 'inbox',
    providerFilter: 'all',
    searchQuery: '',
    grouped: true,
    collapsed: new Set(),
    newProvider: 'antigravity',
    target: 'desktop',
    newModel: '',
    replyModel: '',
    connState: 'connecting',
    connSubtitle: '连接中',
    mode: 'remote',
    hostName: '',
    port: location?.port || '18765',
    webUiPort: '',
    remoteProxyPort: null,
    tlsEnabled: false,
    tlsFingerprint: null,
    codexAvailable: false,
    claudeAvailable: false,
    deepseekAvailable: false,
    lanAddresses: [],
    tailscaleAddresses: [],
    pairingSession: null,
    pendingApprovals: [],
    pendingQuestions: [],
    conversations: [],
    devices: [],
    rules: null,
    notifications: null,
    models: { antigravity: [], codex: [], claude: [], deepseek: [] },
    workspaces: [],
    activeTranscriptId: null,
    transcriptItems: [],
    transcriptLoading: false,
    ws: null,
    reconnectTimer: null,
    pollTimer: null,
    countdownTimer: null,
  };
}

function storage() {
  return globalThis.window?.localStorage ?? globalThis.localStorage;
}

function storageGet(key) {
  try {
    return storage()?.getItem(key) ?? '';
  } catch {
    return '';
  }
}

function storageSet(key, val) {
  try {
    storage()?.setItem(key, val);
  } catch {
    // Storage may be unavailable in embedded or private browsing contexts.
  }
}

function storageRemove(key) {
  try {
    storage()?.removeItem(key);
  } catch {
    // Storage may be unavailable in embedded or private browsing contexts.
  }
}

function apiPrefix(state) {
  return state.isAdmin ? '/api/v1/local' : '/api/v1';
}

async function apiFetch(state, path, options = {}) {
  const headers = new Headers(options.headers);
  if (!headers.has('Content-Type')) headers.set('Content-Type', 'application/json');
  headers.set('X-Client-Platform', 'web');
  headers.set('X-Protocol-Version', '1');
  headers.set('X-Client-Capabilities', 'deepseek,claude');
  if (!state.isAdmin && state.token) headers.set('Authorization', `Bearer ${state.token}`);

  const response = await fetch(path, { ...options, headers });
  const body = await response.text();
  let data = {};
  if (body) {
    try {
      data = JSON.parse(body);
    } catch (error) {
      if (response.ok) throw error;
    }
  }
  if (!response.ok) {
    const error = new Error(data?.error?.message || `HTTP ${response.status}`);
    error.code = data?.error?.code || 'HTTP_ERROR';
    error.status = response.status;
    throw error;
  }
  return data;
}

function formatRelativeTime(isoString) {
  const timestamp = Date.parse(isoString);
  if (!Number.isFinite(timestamp)) return '';
  const seconds = (timestamp - Date.now()) / 1000;
  const units = [
    ['year', 31536000], ['month', 2592000], ['week', 604800],
    ['day', 86400], ['hour', 3600], ['minute', 60], ['second', 1],
  ];
  const [unit, size] = units.find(([, length]) => Math.abs(seconds) >= length) ?? units.at(-1);
  try {
    return new Intl.RelativeTimeFormat('zh-CN', { numeric: 'auto' }).format(Math.trunc(seconds / size) || 0, unit);
  } catch {
    return new Date(timestamp).toISOString();
  }
}

function formatCountdown(expiresAtIso, totalSeconds = 120, createdAtIso = null) {
  const expiresMs = Date.parse(expiresAtIso);
  if (!Number.isFinite(expiresMs)) return { seconds: 0, ratio: 0 };
  const createdMs = createdAtIso ? Date.parse(createdAtIso) : NaN;
  const durationSec = Number.isFinite(createdMs) && expiresMs > createdMs ? (expiresMs - createdMs) / 1000 : totalSeconds;
  const seconds = Math.max(0, Math.ceil((expiresMs - Date.now()) / 1000));
  const ratio = Math.max(0, Math.min(1, seconds / Math.max(1, durationSec)));
  return { seconds, ratio };
}

function formatPairingCode(code) {
  return String(code ?? '').replace(/^(\d{3})(\d{3})$/, '$1 $2');
}

function el(tag, attrs, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs ?? {})) {
    if (value == null) continue;
    if (key === 'className') {
      node.className = value;
    } else if (key === 'dataset') {
      Object.assign(node.dataset, value);
    } else if (key === 'textContent') {
      node.textContent = value;
    } else if (/^on[A-Z]/i.test(key)) {
      if (typeof value === 'function') node.addEventListener(key.slice(2).toLowerCase(), value);
    } else if (key.startsWith('aria')) {
      const name = key.startsWith('aria-') ? key : `aria-${key.slice(4).toLowerCase()}`;
      node.setAttribute(name, String(value));
    } else if (typeof value === 'boolean') {
      node.toggleAttribute(key, value);
    } else {
      node.setAttribute(key, value);
    }
  }
  for (const child of children.flat(Infinity)) {
    if (child != null && child !== false) node.append(child);
  }
  return node;
}

function clearAndAppend(container, ...nodes) {
  container.replaceChildren(...nodes.flat(Infinity).filter((node) => node != null && node !== false));
}

function providerMeta(provider) {
  return { ...(Object.hasOwn(providers, provider) ? providers[provider] : providers.antigravity) };
}

function buildBarkPayload({ enabled, endpoint, group, sound, onStop, onApproval, onQuestion, onError }) {
  const raw = (endpoint ?? '').trim();
  let serverUrl = 'https://api.day.app';
  let deviceKey = raw;
  if (/^https?:\/\//i.test(raw)) {
    try {
      const parsed = new URL(raw);
      if (parsed.username || parsed.password) throw new Error('Invalid Bark URL');
      const path = parsed.pathname.replace(/\/+$/, '');
      const slash = path.lastIndexOf('/');
      deviceKey = decodeURIComponent(path.slice(slash + 1));
      serverUrl = parsed.origin + path.slice(0, Math.max(0, slash));
    } catch {
      deviceKey = '';
    }
  }
  return {
    bark: {
      enabled: Boolean(enabled),
      serverUrl,
      deviceKey,
      group: (group ?? '').trim() || 'Antigravity',
      sound: sound ?? '',
      notifyOnTaskStopped: Boolean(onStop),
      notifyOnApproval: Boolean(onApproval),
      notifyOnQuestion: Boolean(onQuestion),
      notifyOnError: Boolean(onError),
    },
  };
}

globalThis.__agyRemote = Object.assign(globalThis.__agyRemote || {}, {
  api: {
    createInitialState, projectGroups, modelChoices, modelFamilies,
    storageGet,
    storageSet,
    storageRemove,
    apiPrefix,
    apiFetch,
    formatRelativeTime,
    formatCountdown,
    formatPairingCode,
    el,
    clearAndAppend,
    providerMeta,
    buildBarkPayload,
  },
});
})();
