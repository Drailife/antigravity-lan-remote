(() => {
const {
  apiFetch, apiPrefix, buildBarkPayload, createInitialState, el, formatCountdown,
  storageGet, storageRemove, storageSet,
} = globalThis.__agyRemote.api;
const {
  renderAll, renderApprovals, renderBarkForm, renderDevices, renderEngines, renderKpis,
  renderNavigation, renderPicker, renderNewConvOptions, renderPairingDialog, renderQuestions,
  renderRulesForm, renderSessions, renderShellHeader, renderTranscriptDialog,
} = globalThis.__agyRemote.views;

const state = createInitialState();
const $ = (id) => document.getElementById(id);
const tokenKey = 'agy_lan_remote_token';
const deviceKey = 'agy_lan_remote_device_id';
const fields = {
  rules: ['rule-respect-turbo', 'rule-auto-readonly', 'rule-auto-safe', 'rule-allow-patterns', 'rule-deny-patterns'],
  bark: ['bark-enabled', 'bark-endpoint', 'bark-group', 'bark-on-stop', 'bark-on-approval', 'bark-on-question', 'bark-on-error'],
};
const dirtyForms = new Set();
let loading;
let heartbeat;
let stopped = false;
let revision = 0;
let transcriptRequest;
let transcriptGeneration = 0;
let newDialogGeneration = 0;
const drafts = new Map();
let revokeDeviceId;

function withViewTransition(fn) {
  if (!document.startViewTransition || window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
    return fn();
  }
  return document.startViewTransition(fn);
}

function installDialogLightDismissFallback() {
  if ('closedBy' in HTMLDialogElement.prototype) return;
  const outside = (dialog, event) => {
    const rect = dialog.getBoundingClientRect();
    return event.clientX < rect.left || event.clientX > rect.right ||
      event.clientY < rect.top || event.clientY > rect.bottom;
  };
  for (const dialog of document.querySelectorAll('dialog[closedby="any"]')) {
    let backdropPress = false;
    dialog.addEventListener('pointerdown', (event) => {
      backdropPress = event.target === dialog && outside(dialog, event);
    });
    dialog.addEventListener('click', (event) => {
      if (backdropPress && event.target === dialog && outside(dialog, event)) dialog.close();
      backdropPress = false;
    });
  }
}

function announce(message) {
  if (typeof document.ariaNotify === 'function') document.ariaNotify(message);
  else $('sr-announcer').replaceChildren(document.createTextNode(message));
}

function showToast(message, { tone = 'info', durationMs = 4000 } = {}) {
  if (document.querySelector('dialog[open]')) return;
  const dismiss = el('button', { type: 'button', className: 'toast-close', 'aria-label': '关闭通知' }, '×');
  const toast = el('div', { className: 'toast', dataset: { tone } }, message, dismiss);
  toast.setAttribute('popover', 'manual');
  let timer;
  let startedAt;
  let remaining = durationMs;
  let hovered = false;
  let focused = false;
  function close() {
    clearTimeout(timer);
    toast.hidePopover?.();
    toast.classList.remove('is-open');
    toast.remove();
  }
  function updateTimer() {
    if (timer !== undefined) {
      clearTimeout(timer);
      remaining -= performance.now() - startedAt;
      timer = undefined;
    }
    if (!hovered && !focused) {
      startedAt = performance.now();
      timer = setTimeout(close, Math.max(0, remaining));
    }
  }
  dismiss.addEventListener('click', close);
  toast.addEventListener('mouseenter', () => { hovered = true; updateTimer(); });
  toast.addEventListener('mouseleave', () => { hovered = false; updateTimer(); });
  toast.addEventListener('focusin', () => { focused = true; updateTimer(); });
  toast.addEventListener('focusout', (event) => {
    focused = toast.contains(event.relatedTarget);
    updateTimer();
  });
  $('toast-region').append(toast);
  if (typeof toast.showPopover === 'function') toast.showPopover?.();
  else toast.classList.add('is-open');
  announce(message);
  updateTimer();
}

function request(path, method = 'GET', body) {
  return apiFetch(state, apiPrefix(state) + path, {
    method,
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
}

function setConnection(connState, connSubtitle) {
  Object.assign(state, { connState, connSubtitle });
  renderShellHeader(state);
}

function connected(local = false) {
  const mode = state.mode === 'remote' ? '离开模式' : '在桌模式';
  const detail = state.mode === 'remote' ? '远程审批开启' : '回电脑确认';
  setConnection('connected', `${mode}（${local ? '本地同步中' : detail}）`);
}

function preserveQuestionDrafts(render) {
  const questionInputs = () => $('questions-list').querySelectorAll('form[data-question-form] input[name="freeText"]');
  const drafts = new Map([...questionInputs()].map((input) =>
    [input.form.dataset.questionForm, {
      text: input.value, focused: document.activeElement === input,
      start: input.selectionStart, end: input.selectionEnd,
    }]));
  render();
  for (const input of questionInputs()) {
    const draft = drafts.get(input.form.dataset.questionForm);
    if (!draft) continue;
    input.value = draft.text;
    if (draft.focused) {
      input.focus({ preventScroll: true });
      input.setSelectionRange(draft.start, draft.end);
    }
  }
}

function renderSnapshot() {
  // A background update must not replace settings that are being edited.
  preserveQuestionDrafts(() => renderAll({
    ...state,
    rules: dirtyForms.has('rules') ? null : state.rules,
    notifications: dirtyForms.has('bark') ? null : state.notifications,
  }));
}

const validProviderFilters = new Set(['all', 'antigravity', 'codex', 'claude', 'deepseek']);

function saveView() {
  if (!state.viewKey) return;
  storageSet(state.viewKey, JSON.stringify({
    grouped: state.grouped,
    collapsed: [...state.collapsed],
    providerFilter: state.providerFilter,
  }));
}

function updateHost(data) {
  const key = 'lan-view:' + data.bridgeId;
  if (data.bridgeId && state.viewKey !== key) {
    state.viewKey = key;
    let saved;
    try { saved = JSON.parse(storageGet(key)); } catch {}
    state.grouped = saved?.grouped !== false;
    state.collapsed = new Set(Array.isArray(saved?.collapsed) ? saved.collapsed : []);
    state.providerFilter = validProviderFilters.has(saved?.providerFilter) ? saved.providerFilter : 'all';
  }
  for (const key of ['hostName', 'port', 'webUiPort', 'remoteProxyPort', 'tlsEnabled', 'tlsFingerprint',
    'codexAvailable', 'claudeAvailable', 'deepseekAvailable', 'lanAddresses', 'tailscaleAddresses']) {
    if (data[key] !== undefined) state[key] = data[key];
  }
  state.mode = data.mode ?? data.remoteMode ?? state.mode;
}

async function fetchState(skipWs) {
  const token = state.token;
  const before = revision;
  const needsSocket = !skipWs && (!state.ws || state.ws.readyState > 1) && !state.pollTimer;
  try {
    let ticket;
    if (state.isAdmin) {
      const overview = await request('/overview');
      if (stopped) return;
      updateHost(overview);
      Object.assign(state, {
        pairingSession: overview.pairingSession ?? null,
        devices: overview.devices ?? [],
        rules: overview.rules ?? null,
        notifications: overview.notifications ?? null,
      });
      if (before === revision) {
        state.pendingApprovals = overview.pendingApprovals ?? [];
        state.pendingQuestions = overview.pendingQuestions ?? [];
        state.conversations = overview.conversations ?? [];
      }
      ticket = overview.wsTicket;
    } else if (!token) {
      const health = await request('/health');
      if (state.token || stopped) return;
      updateHost(health);
      setConnection('connecting', '等待配对');
      return;
    } else {
      const [status, approvals, conversations, devices, rules, notifications, ticketResponse] = await Promise.all([
        request('/status'), request('/approvals?status=pending'), request('/conversations'),
        request('/devices'), request('/rules'), request('/notifications'),
        needsSocket ? request('/ws-ticket', 'POST', {}) : null,
      ]);
      if (token !== state.token || stopped) return;
      updateHost(status);
      Object.assign(state, { devices: devices.devices ?? [], rules, notifications });
      if (before === revision) {
        state.pendingApprovals = approvals.approvals ?? [];
        state.conversations = conversations.conversations ?? [];
      }
      ticket = ticketResponse?.ticket;
    }
    connected(Boolean(state.pollTimer));
    renderSnapshot();
    if (needsSocket) connectWebSocket(ticket);
  } catch (error) {
    if (stopped || token !== state.token) return;
    if (!state.isAdmin && token && error.status === 401) {
      clearPairing();
      return fetchState(true);
    }
    setConnection('disconnected', error.message);
    if (!state.ws && !state.pollTimer && (state.isAdmin || state.token)) scheduleReconnect();
    throw error;
  }
}

function loadState({ skipWs = false } = {}) {
  if (!loading) loading = fetchState(skipWs).finally(() => { loading = null; });
  return loading;
}

function startAuxPolling() {
  if (state.pollTimer || stopped) return;
  state.pollTimer = setInterval(async () => {
    try {
      await loadState({ skipWs: true });
      await refreshTranscript();
    } catch {
      // The next poll retries after a temporary loss of the Aux Pane bridge.
    }
  }, 2500);
}

function stopAuxPolling() {
  clearInterval(state.pollTimer);
  state.pollTimer = null;
}

function scheduleReconnect() {
  if (stopped || state.reconnectTimer) return;
  state.reconnectTimer = setTimeout(() => {
    state.reconnectTimer = null;
    loadState().catch(() => {});
  }, 3000);
}

function disconnectWebSocket() {
  clearTimeout(state.reconnectTimer);
  state.reconnectTimer = null;
  clearInterval(heartbeat);
  const socket = state.ws;
  state.ws = null;
  socket?.close();
}

function clearPairing() {
  disconnectWebSocket();
  stopAuxPolling();
  clearTranscript();
  drafts.clear();
  newDialogGeneration++;
  $('new-conv-form').reset();
  $('dialog-new-conv').close();
  if ($('dialog-transcript').open) $('dialog-transcript').close();
  storageRemove(tokenKey);
  storageRemove(deviceKey);
  dirtyForms.clear();
  Object.assign(state, {
    token: '', deviceId: '', pendingApprovals: [], pendingQuestions: [], conversations: [],
    devices: [], rules: null, notifications: null,
  });
  renderShellHeader(state);
}

function socketCommand(type, payload = {}) {
  if (state.ws?.readyState === WebSocket.OPEN) state.ws.send(JSON.stringify({ type, payload }));
}

function connectWebSocket(ticket) {
  if (state.ws && state.ws.readyState <= 1) return;
  const fallback = () => {
    if (state.isPluginPane) {
      startAuxPolling();
      connected(true);
    } else {
      setConnection('disconnected', '连接已断开，3 秒后重连…');
      scheduleReconnect();
    }
  };
  if (!ticket) return fallback();
  const scheme = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
  const host = state.isPluginPane
    ? `127.0.0.1:${state.webUiPort || state.port}` : window.location.host;
  const url = `${scheme}//${host}/ws`;
  let socket;
  try {
    socket = state.isAdmin
      ? new WebSocket(`${url}?ticket=${encodeURIComponent(ticket)}`)
      : new WebSocket(url, ['agyremote.v1', `agyremote.ticket.${ticket}`]);
  } catch {
    fallback();
    return;
  }
  state.ws = socket;
  if (!state.isPluginPane) setConnection('connecting', '正在建立实时连接…');
  socket.addEventListener('open', () => {
    if (socket !== state.ws) return;
    stopAuxPolling();
    connected();
    clearInterval(heartbeat);
    heartbeat = setInterval(() => socketCommand('ping'), 15000);
    if (state.activeTranscriptId) {
      socketCommand('subscribe', { conversationId: state.activeTranscriptId });
      refreshTranscript().catch(() => {});
    }
  });
  socket.addEventListener('message', ({ data }) => {
    if (socket !== state.ws) return;
    let message;
    try { message = JSON.parse(data); } catch { return; }
    handleWsMessage(message);
  });
  socket.addEventListener('close', () => {
    if (socket !== state.ws) return;
    state.ws = null;
    clearInterval(heartbeat);
    fallback();
  });
}

function renderInbox() {
  renderKpis(state);
  renderNavigation(state);
  renderApprovals(state);
  preserveQuestionDrafts(() => renderQuestions(state));
}

function renderConversations() {
  renderKpis(state);
  renderNavigation(state);
  renderSessions(state);
  renderEngines(state);
  if (state.activeTranscriptId) renderTranscriptDialog(state);
}

function handleWsMessage(message) {
  const { type, payload } = message ?? {};
  if (!payload || type === 'pong') return;
  revision++;
  switch (type) {
    case 'snapshot': {
      updateHost(payload);
      state.pendingApprovals = payload.pendingApprovals ?? [];
      state.pendingQuestions = payload.pendingQuestions ?? [];
      state.conversations = payload.conversations ?? [];
      if (payload.connectedDevices) {
        const online = new Map(payload.connectedDevices.map((device) => [device.deviceId, device]));
        state.devices = state.devices.map((device) => ({
          ...device, ...online.get(device.deviceId), online: online.has(device.deviceId),
        }));
      }
      connected();
      renderSnapshot();
      break;
    }
    case 'approval.requested':
      state.pendingApprovals = [payload, ...state.pendingApprovals.filter(({ id }) => id !== payload.id)];
      renderInbox();
      break;
    case 'approval.resolved':
      removePending('pendingApprovals', payload.id);
      break;
    case 'question.requested':
      state.pendingQuestions = [payload, ...state.pendingQuestions.filter(({ id }) => id !== payload.id)];
      renderInbox();
      break;
    case 'question.answered':
      removePending('pendingQuestions', payload.id);
      break;
    case 'conversation.updated': {
      const index = state.conversations.findIndex(({ id }) => id === payload.id);
      if (index === -1) state.conversations.unshift(payload);
      else state.conversations[index] = payload;
      renderConversations();
      break;
    }
    case 'conversation.deleted':
      state.conversations = state.conversations.filter(({ id }) => id !== payload.conversationId);
      if (state.activeTranscriptId === payload.conversationId) $('dialog-transcript').close();
      renderConversations();
      break;
    case 'transcript.delta':
      if (payload.conversationId === state.activeTranscriptId) {
        mergeTranscript(state.transcriptItems, payload.items);
        renderTranscriptDialog(state);
      }
      break;
    case 'mode.changed':
      state.mode = payload.mode;
      connected();
      break;
  }
}

function removePending(collection, id) {
  const remaining = state[collection].filter((item) => item.id !== id);
  if (remaining.length === state[collection].length) return;
  state[collection] = remaining;
  renderInbox();
}

function conversationPath(id, action) {
  return `/conversations/${encodeURIComponent(id)}/${action}`;
}

function clearTranscript() {
  const id = state.activeTranscriptId;
  if (id) {
    socketCommand('unsubscribe', { conversationId: id });
    const input = $('transcript-reply-input');
    if (input.value) drafts.set(id, input.value);
    else drafts.delete(id);
    input.value = '';
  }
  transcriptGeneration++;
  transcriptRequest = null;
  Object.assign(state, { activeTranscriptId: null, transcriptItems: [], transcriptLoading: false });
}

function mergeTranscript(...lists) {
  const items = new Map(lists.flat().map((item) => [item.id, item]));
  state.transcriptItems = [...items.values()];
}

function refreshTranscript() {
  const id = state.activeTranscriptId;
  if (!id || transcriptRequest) return transcriptRequest;
  const generation = transcriptGeneration;
  const previous = state.transcriptItems;
  transcriptRequest = request(conversationPath(id, 'transcript')).then(({ items }) => {
    if (generation !== transcriptGeneration) return;
    // Keep items received live while the HTTP snapshot was in flight.
    const oldItems = new Set(previous);
    const liveItems = state.transcriptItems.filter((item) => !oldItems.has(item));
    mergeTranscript(items, liveItems);
  }).finally(() => {
    if (generation !== transcriptGeneration) return;
    transcriptRequest = null;
    state.transcriptLoading = false;
    renderTranscriptDialog(state);
  });
  return transcriptRequest;
}

function openDialog(id) {
  const dialog = $(id);
  if (!dialog.open) dialog.showModal();
}

function displayError(message, container) {
  if (container) {
    $(container).textContent = message;
    $(container).hidden = !message;
  } else if (document.querySelector('dialog[open]')) announce(message);
  else showToast(message, { tone: 'error' });
}

async function openTranscript(id) {
  clearTranscript();
  $('transcript-reply-input').value = drafts.get(id) ?? '';
  state.activeTranscriptId = id;
  displayError('', 'reply-error');
  state.replyModel = '';
  void loadModels(true);
  state.transcriptLoading = true;
  renderTranscriptDialog(state);
  openDialog('dialog-transcript');
  socketCommand('subscribe', { conversationId: id });
  try {
    await refreshTranscript();
  } catch (error) {
    if (id === state.activeTranscriptId && $('dialog-transcript').open) {
      $('transcript-messages').replaceChildren(el('p', { className: 'transcript-error', role: 'status' }, error.message));
    }
  }
}

function selectView(view, provider = state.providerFilter) {
  if (view === 'sessions') void loadUsage();
  const providerChanged = provider !== state.providerFilter;
  withViewTransition(() => {
    state.activeView = view;
    state.providerFilter = provider;
    if (providerChanged) saveView();
    renderNavigation(state);
    renderSessions(state);
  });
}

async function switchMode(mode) {
  await request('/mode', 'PUT', { mode });
  state.mode = mode;
  connected(Boolean(state.pollTimer));
}

async function startPairing() {
  if (!state.isAdmin) return;
  if (!state.pairingSession || !formatCountdown(state.pairingSession.expiresAt).seconds) {
    state.pairingSession = await request('/pairing/start', 'POST', {});
  }
  renderPairingDialog(state);
  openDialog('dialog-pairing');
}

async function cancelPairing() {
  await request('/pairing/cancel', 'POST', {});
  state.pairingSession = null;
  $('dialog-pairing').close();
  renderPairingDialog(state);
}

async function pair() {
  const response = await request('/pair', 'POST', {
    pairCode: $('lan-pair-code').value.trim(),
    deviceName: $('lan-device-name').value.trim() || 'Mobile Web',
    deviceType: 'web',
    devicePublicId: globalThis.crypto?.randomUUID?.() ?? `web-${Date.now()}`,
  });
  state.token = response.deviceToken;
  state.deviceId = response.deviceId;
  storageSet(tokenKey, state.token);
  storageSet(deviceKey, state.deviceId);
  await loading?.catch(() => {});
  await loadState();
}

async function decideApproval(id, decision) {
  try {
    await request(`/approvals/${encodeURIComponent(id)}/decision`, 'POST', {
      decision, reason: `Decided in Web UI (${decision})`,
    });
  } catch (error) {
    if (error.status !== 409) throw error;
  }
  revision++;
  removePending('pendingApprovals', id);
}

async function answerQuestion(id, answer) {
  try {
    await request(`/questions/${encodeURIComponent(id)}/answer`, 'POST', answer);
  } catch (error) {
    if (error.status !== 409) throw error;
  }
  revision++;
  removePending('pendingQuestions', id);
}

let usageRequest;
async function loadUsage(force = false) {
  if (usageRequest || (!force && Date.now() - (state.usageAt || 0) < 60000)) return;
  const brief = $('quota-brief');
  const lines = $('quota-lines');
  brief.textContent = '查询中…';
  try {
    usageRequest = request('/usage' + (force ? '?refresh=1' : ''));
    const data = await usageRequest;
    const groups = data.groups || [];
    const codex = g => g.buckets.some(b => b.id?.startsWith('codex-'));
    const cx = groups.find(codex);
    const period = b => ({weekly:'每周','5h':'5 小时'})[b.window] || b.window || b.name;
    const reset = b => {
      const date = new Date(b.resetTime);
      return b.resetTime && Number.isFinite(date.getTime()) ?
        date.toLocaleString('zh-CN',{month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit'}) + ' 重置' :
        b.description || '重置时间未知';
    };
    const cards = [];
    lines.replaceChildren();
    for (const g of groups) {
      const name = g.name.replace(/ models$/i,'').replace('Claude and GPT','Claude / GPT');
      const buckets = [...g.buckets].sort((a,b)=>Number(a.window==='weekly')-Number(b.window==='weekly'));
      if (!buckets.length) continue;
      const title = codex(g) ? name : 'AGY · ' + name;
      cards.push(el('span',{className:'quota-group',dataset:{engine:codex(g)?'codex':'agy'}},
        el('strong',{},title), buckets.map(b => el('span',{className:'quota-meter',title:reset(b)},
          el('span',{},period(b)), el('progress',{max:100,value:b.remainingPercent,ariaLabel:title+' '+period(b)}),
          el('b',{},b.remainingPercent+'%'), el('small',{},reset(b))))));
      if (g.description) lines.append(el('p',{},title+' · '+g.description));
    }
    brief.replaceChildren(...(cards.length ? cards : ['暂无数据']));
    if (!cx) lines.append(el('p',{},'Codex 暂无会话上报的额度数据'));
    if (data.agyError) lines.append(el('p',{},'AGY · '+data.agyError));
    lines.append(el('p',{className:'muted'},'DeepSeek 和 Claude Code 暂未接入额度查询。'));
    state.usageAt = Date.now();
  } catch (err) {
    brief.textContent = '查询失败，点击查看';
    lines.textContent = err.message;
  } finally { usageRequest = null; }
}

let modelRequest;
async function loadModels(reply = false) {
  const render = () => reply ? renderPicker(state,true) : renderNewConvOptions(state);
  state.modelsLoading = true;
  render();
  try {
    modelRequest ??= request('/models').finally(()=>{modelRequest=null;});
    Object.assign(state.models, await modelRequest);
  } catch (err) {
    displayError('模型加载失败：'+err.message, reply ? 'reply-error' : 'new-conv-error');
  } finally {
    state.modelsLoading = false;
    render();
  }
}

async function openNewConversation() {
  newDialogGeneration++;
  displayError('', 'new-conv-error');
  if (!$('new-conv-prompt').value.trim()) {
    state.newProvider = state.providerFilter === 'all' ? 'antigravity' : state.providerFilter;
    state.newModel = '';
    state.target = 'desktop';
  }
  openDialog('dialog-new-conv');
  void loadModels();
  try {
    state.workspaces = (await request('/workspaces')).workspaces ?? [];
    $('workspace-datalist').replaceChildren(...state.workspaces.map(item =>
      el('option', {value:typeof item === 'string' ? item : item.path},item.label || item.name)));
  } catch (err) { displayError(err.message,'new-conv-error'); }
}

async function createConversation() {
  const generation = newDialogGeneration;
  const dialog = $('dialog-new-conv');
  const snapshot = () => JSON.stringify([state.newProvider, state.target, state.newModel,
    ...['prompt', 'title', 'cwd'].map(field => $('new-conv-' + field).value)]);
  const original = snapshot();
  const prompt = $('new-conv-prompt').value.trim();
  if (!prompt) throw new Error('请输入任务内容。');
  const result = await request('/conversations', 'POST', {
    provider: state.newProvider,
    target: ['codex','antigravity'].includes(state.newProvider) ? state.target : 'cli',
    model: state.newModel || undefined,
    cwd: $('new-conv-cwd').value.trim() || undefined,
    title: $('new-conv-title').value.trim() || undefined,
    prompt,
  });
  if (generation !== newDialogGeneration || !dialog.open || original !== snapshot()) {
    showToast('任务已发起。');
    return loadState();
  }
  $('new-conv-form').reset();
  dialog.close();
  state.searchQuery = '';
  selectView('sessions', state.newProvider);
  showToast('任务已发起。');
  await loadState();
  if (generation === newDialogGeneration && state.activeView === 'sessions' && result.conversationId && state.conversations.some(c=>c.id===result.conversationId) && !document.querySelector('dialog[open]'))
    await openTranscript(result.conversationId);
}

async function reply() {
  const input = $('transcript-reply-input');
  const submitted = input.value;
  const text = submitted.trim();
  const id = state.activeTranscriptId;
  if (!text || !id) return;
  await request(conversationPath(id, 'messages'), 'POST', { text, model:state.replyModel || undefined });
  if (drafts.get(id) === submitted) drafts.delete(id);
  if (id !== state.activeTranscriptId) return;
  if (input.value === submitted) input.value = '';
  await refreshTranscript();
}

async function cancelConversation(id) {
  if (!id) return;
  await request(conversationPath(id, 'cancel'), 'POST', {});
  await loadState();
}

function confirmRevoke(button) {
  revokeDeviceId = button.dataset.revokeDeviceId;
  $('revoke-device-name').textContent = button.dataset.revokeDeviceName;
  openDialog('dialog-confirm-revoke');
}

async function revokeDevice() {
  const id = revokeDeviceId;
  if (!id) return;
  await request(`/devices/${encodeURIComponent(id)}`, 'DELETE');
  $('dialog-confirm-revoke').close();
  if (!state.isAdmin && id === state.deviceId) {
    clearPairing();
    await loadState();
    return;
  }
  state.devices = state.devices.filter(({ deviceId }) => deviceId !== id);
  renderDevices(state);
  renderKpis(state);
  renderNavigation(state);
  showToast('设备授权已撤销。');
}

async function copyText(text, label) {
  if (navigator.clipboard?.writeText) await navigator.clipboard.writeText(text);
  else {
    const input = el('textarea', { value: text });
    const dialog = document.querySelector('dialog[open]');
    (dialog || document.body).append(input);
    input.select();
    try {
      if (!document.execCommand('copy')) throw new Error('无法复制，请手动复制。');
    } finally {
      input.remove();
    }
  }
  if (document.querySelector('dialog[open]')) announce(`已复制${label}。`);
  else showToast(`已复制${label}。`);
}

async function saveRules() {
  const patterns = (id) => $(id).value.split('\n').map((line) => line.trim()).filter(Boolean);
  const allowCommandPatterns = patterns('rule-allow-patterns');
  const denyCommandPatterns = patterns('rule-deny-patterns');
  for (const pattern of [...allowCommandPatterns, ...denyCommandPatterns]) {
    try { new RegExp(pattern); } catch { throw new Error(`无效的正则表达式：${pattern}`); }
  }
  state.rules = await request('/rules', 'PUT', {
    respectHostTurboMode: $('rule-respect-turbo').checked,
    autoAllowReadOnly: $('rule-auto-readonly').checked,
    autoApproveSafe: $('rule-auto-safe').checked,
    allowCommandPatterns,
    denyCommandPatterns,
  });
  dirtyForms.delete('rules');
  renderRulesForm(state);
  displayError('规则已保存。', 'rules-status');
}

async function saveBark(test = false) {
  state.notifications = await request('/notifications', 'PUT', buildBarkPayload({
    enabled: $('bark-enabled').checked,
    endpoint: $('bark-endpoint').value,
    group: $('bark-group').value,
    sound: state.notifications?.bark?.sound ?? '',
    onStop: $('bark-on-stop').checked,
    onApproval: $('bark-on-approval').checked,
    onQuestion: $('bark-on-question').checked,
    onError: $('bark-on-error').checked,
  }));
  dirtyForms.delete('bark');
  renderBarkForm(state);
  if (test) {
    const result = await request('/notifications/test', 'POST', {});
    if (!result.ok) throw new Error(result.error || '推送失败。');
  }
  displayError(test ? '测试推送已发送，请查看手机 Bark 通知。' : 'Bark 配置已保存。', 'bark-status');
}

async function run(control, action, errorContainer) {
  const generation = transcriptGeneration;
  const newGeneration = newDialogGeneration;
  if (control?.disabled) return;
  if (control) control.disabled = true;
  if (errorContainer) displayError('', errorContainer);
  try {
    await action();
  } catch (error) {
    if (action === reply && generation !== transcriptGeneration) return;
    if (action === createConversation && newGeneration !== newDialogGeneration) return;
    displayError(error.message, errorContainer);
  } finally {
    if (control) control.disabled = false;
  }
}

const buttonActions = {
  'btn-mode-desk': () => switchMode('desk'),
  'btn-mode-remote': () => switchMode('remote'),
  'btn-refresh-all': () => { if (state.activeView === 'sessions') void loadUsage(true); return loadState(); },
  'btn-open-pair-dialog': startPairing,
  'btn-quick-pair': startPairing,
  'btn-start-pair': startPairing,
  'btn-cancel-pair': cancelPairing,
  'btn-unpair-self': async () => {
    clearPairing();
    await loading?.catch(() => {});
    await loadState();
  },
  'btn-open-new-conv': openNewConversation,
  'btn-quick-new-conv': openNewConversation,
  'btn-transcript-cancel': () => cancelConversation(state.activeTranscriptId),
  'btn-confirm-revoke': revokeDevice,
  'btn-save-rules': saveRules,
  'btn-save-bark': () => saveBark(),
  'btn-test-bark': () => saveBark(true),
};
const buttonErrors = {
  'btn-save-rules': 'rules-status',
  'btn-save-bark': 'bark-status',
  'btn-test-bark': 'bark-status',
};
const formActions = {
  'lan-pair-form': [pair, 'lan-pair-error'],
  'new-conv-form': [createConversation, 'new-conv-error'],
  'transcript-reply-form': [reply, 'reply-error'],
};

function bindUi() {
  installDialogLightDismissFallback();
  $('dialog-transcript').addEventListener('close', () => {
    if (!$('dialog-transcript').open) clearTranscript();
  });
  $('dialog-confirm-revoke').addEventListener('close', () => {
    if (!$('dialog-confirm-revoke').open) revokeDeviceId = null;
  });
  document.addEventListener('click', (event) => {
    const button = event.target.closest('button');
    if (!button || button.disabled) return;
    const data = button.dataset;
    if (button.matches('button[data-dialog-close]')) {
      event.preventDefault();
      button.closest('dialog').close();
    } else if (data.newProvider || data.newTarget) {
      if (data.newProvider && data.newProvider !== state.newProvider) {
        state.newProvider = data.newProvider;
        state.newModel = '';
      }
      if (data.newTarget) {
        state.target = data.newTarget;
        if (state.target === 'desktop' && state.newProvider === 'codex')
          state.newModel = state.newModel.replace(/:fast$/, '');
      }
      renderNewConvOptions(state);
    } else if (button.id === 'refresh-quota') void loadUsage(true);
    else if (['view-project','view-time','toggle-projects'].includes(button.id) || data.projectKey) {
      if (button.id === 'toggle-projects') {
        const keys = [...$('sessions-list').querySelectorAll('[data-project-key]')].map(b=>b.dataset.projectKey);
        const expand = keys.every(k=>state.collapsed.has(k));
        for (const k of keys) expand ? state.collapsed.delete(k) : state.collapsed.add(k);
      } else if (data.projectKey) {
        if (!state.collapsed.delete(data.projectKey)) state.collapsed.add(data.projectKey);
      } else state.grouped = button.id === 'view-project';
      saveView();
      renderSessions(state);
    } else if (button.matches('button.nav-btn[data-view]')) selectView(data.view);
    else if (button.matches('#engines-list button.engine-row[data-jump-provider]')) selectView('sessions', data.jumpProvider);
    else if (button.matches('#provider-filters button.filter-pill[data-provider]')) {
      state.providerFilter = data.provider;
      saveView();
      renderSessions(state);
      const replacement = [...$('provider-filters').querySelectorAll('button.filter-pill[data-provider]')]
        .find((pill) => pill.dataset.provider === data.provider);
      replacement?.focus();
    } else if (button.matches('#sessions-list button.session-main[data-conv-id]')) run(null, () => openTranscript(data.convId));
    else if (data.cancelConv) run(button, () => cancelConversation(data.cancelConv));
    else if (data.approvalId && data.approvalAction) run(button, () => decideApproval(data.approvalId, data.approvalAction));
    else if (data.questionId && data.questionOption !== undefined) {
      run(button, () => answerQuestion(data.questionId, { selectedOption: data.questionOption }));
    } else if (data.revokeDeviceId) confirmRevoke(button);
    else if (data.copyText !== undefined) run(null, () => copyText(data.copyText, data.copyLabel ?? ''));
    else if (Object.hasOwn(buttonActions, button.id)) run(button, buttonActions[button.id], buttonErrors[button.id]);
  });
  document.addEventListener('submit', (event) => {
    const form = event.target;
    if (Object.hasOwn(formActions, form.id)) {
      event.preventDefault();
      run(event.submitter, ...formActions[form.id]);
    } else if (form.matches('form[data-question-form]')) {
      event.preventDefault();
      const freeText = new FormData(form).get('freeText')?.trim();
      if (freeText) run(event.submitter, () => answerQuestion(form.dataset.questionForm, { freeText }));
    }
  });
  document.addEventListener('keydown', (event) => {
    const tab = event.target.closest('button.nav-btn[data-view]');
    const keys = ['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Home', 'End'];
    if (!tab || !keys.includes(event.key)) return;
    const tabs = [...document.querySelectorAll('button.nav-btn[data-view]')];
    const index = tabs.indexOf(tab);
    const step = ['ArrowLeft', 'ArrowUp'].includes(event.key) ? -1 : 1;
    const next = event.key === 'Home' ? tabs[0] : event.key === 'End' ? tabs.at(-1)
      : tabs[(index + step + tabs.length) % tabs.length];
    event.preventDefault();
    next.focus();
    selectView(next.dataset.view);
  });
  $('sessions-search').addEventListener('input', (event) => {
    state.searchQuery = event.target.value;
    renderSessions(state);
  });
  for (const [form, ids] of Object.entries(fields)) {
    for (const id of ids) $(id).addEventListener('input', () => dirtyForms.add(form));
  }
}

function start() {
  stopped = false;
  clearInterval(state.countdownTimer);
  renderShellHeader(state);
  state.countdownTimer = setInterval(() => {
    if (state.pendingApprovals.length) renderApprovals(state);
    if (state.pairingSession && $('dialog-pairing').open) renderPairingDialog(state);
  }, 1000);
  loadState().catch(() => {});
}

function init() {
  bindUi();
  start();
}

globalThis.__agyRemote = Object.assign(globalThis.__agyRemote || {}, {
  app: {
    showToast,
    withViewTransition,
    installDialogLightDismissFallback,
  },
});

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', init, { once: true });
} else {
  init();
}
window.addEventListener('pagehide', () => {
  stopped = true;
  disconnectWebSocket();
  stopAuxPolling();
  clearInterval(state.countdownTimer);
  state.countdownTimer = null;
});
window.addEventListener('pageshow', (event) => { if (event.persisted || stopped) start(); });
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'visible' && stopped) start();
});
})();
