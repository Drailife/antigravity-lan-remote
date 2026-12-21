(function () {
const renderQrSvg = window.renderQrSvg || (() => "");

const STORAGE_TOKEN_KEY = "agy_lan_remote_token";
const STORAGE_DEVICE_ID_KEY = "agy_lan_remote_device_id";
const isPluginPane = window.location.protocol === "plugin:";
const isLoopback = ["127.0.0.1", "localhost", "::1", "[::1]"].includes(window.location.hostname);

function storageGet(key) {
  try {
    return window.localStorage.getItem(key) || "";
  } catch {
    return "";
  }
}

function storageSet(key, value) {
  try {
    window.localStorage.setItem(key, value);
  } catch {}
}

function storageRemove(key) {
  try {
    window.localStorage.removeItem(key);
  } catch {}
}

const state = {
  isAdmin: isLoopback || isPluginPane,
  token: storageGet(STORAGE_TOKEN_KEY),
  deviceId: storageGet(STORAGE_DEVICE_ID_KEY),
  mode: "remote",
  hostName: "",
  port: window.location.port || "18765",
  webUiPort: "",
  lanAddresses: [],
  tailscaleAddresses: [],
  pairingSession: null,
  pendingApprovals: [],
  pendingQuestions: [],
  conversations: [],
  devices: [],
  rules: null,
  notifications: null,
  ws: null,
  reconnectTimer: null,
  pollTimer: null,
  countdownTimer: null,
};

const $ = (id) => document.getElementById(id);

function setConnDot(status, subtitle) {
  $("conn-dot").dataset.state = status;
  if (subtitle) $("host-subtitle").textContent = subtitle;
}

function escapeHtml(str) {
  return String(str ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

async function apiFetch(path, options = {}) {
  const headers = {
    "Content-Type": "application/json",
    "X-Client-Platform": "web",
    "X-Protocol-Version": "1",
    ...(options.headers || {}),
  };
  if (!state.isAdmin && state.token) {
    headers.Authorization = `Bearer ${state.token}`;
  }
  const res = await fetch(path, { ...options, headers });
  const text = await res.text();
  const data = text ? JSON.parse(text) : {};
  if (!res.ok) {
    const err = new Error(data?.error?.message || `HTTP ${res.status}`);
    err.code = data?.error?.code || "HTTP_ERROR";
    err.status = res.status;
    throw err;
  }
  return data;
}

function renderMode() {
  $("btn-mode-desk").classList.toggle("active", state.mode === "desk");
  $("btn-mode-remote").classList.toggle("active", state.mode === "remote");
}

function renderKpis() {
  $("kpi-pending").textContent = String(state.pendingApprovals.length);
  $("kpi-conversations").textContent = String(state.conversations.length);
  const onlineCount = state.devices.filter((d) => d.online).length;
  $("kpi-devices").textContent = `${onlineCount}/${state.devices.length}`;
  $("approvals-count-badge").textContent = String(state.pendingApprovals.length);
}

function renderApprovals() {
  const list = $("approvals-list");
  if (!state.pendingApprovals.length) {
    list.innerHTML = `<p class="empty">当前没有待审批的工具调用。</p>`;
    return;
  }
  const now = Date.now();
  list.innerHTML = state.pendingApprovals
    .map((apr) => {
      const remainSec = Math.max(0, Math.ceil((new Date(apr.expiresAt).getTime() - now) / 1000));
      const risk = apr.riskLevel || "medium";
      return `
        <div class="approval-item risk-${escapeHtml(risk)}" data-id="${escapeHtml(apr.id)}">
          <div class="approval-header">
            <strong>${escapeHtml(apr.toolName)}</strong>
            <div>
              <span class="badge badge-${escapeHtml(risk)}">${escapeHtml(risk.toUpperCase())}</span>
              <span class="badge">${remainSec}s</span>
            </div>
          </div>
          <p class="muted">${escapeHtml(apr.conversationTitle || apr.conversationId)} · ${escapeHtml(apr.cwd || "")}</p>
          <pre class="code-block">${escapeHtml(apr.summary || apr.redactedPreview || "")}</pre>
          <div class="approval-actions">
            <button class="btn btn-approve btn-sm" data-action="allow" data-id="${escapeHtml(apr.id)}">Approve</button>
            <button class="btn btn-deny btn-sm" data-action="deny" data-id="${escapeHtml(apr.id)}">Deny</button>
            <button class="btn btn-ghost btn-sm" data-action="ask" data-id="${escapeHtml(apr.id)}">回电脑审</button>
          </div>
        </div>`;
    })
    .join("");
}

function renderQuestions() {
  const card = $("questions-card");
  const list = $("questions-list");
  $("questions-count-badge").textContent = String(state.pendingQuestions.length);
  if (!state.pendingQuestions.length) {
    card.classList.add("hidden");
    list.innerHTML = "";
    return;
  }
  card.classList.remove("hidden");
  list.innerHTML = state.pendingQuestions
    .map((q) => {
      const opts = (q.options || [])
        .map(
          (opt) =>
            `<button class="btn btn-primary btn-sm" data-q-id="${escapeHtml(q.id)}" data-q-opt="${escapeHtml(opt)}">${escapeHtml(opt)}</button>`
        )
        .join("");
      return `
        <div class="approval-item">
          <strong>${escapeHtml(q.question)}</strong>
          <div class="approval-actions">${opts}</div>
        </div>`;
    })
    .join("");
}

function renderPairing() {
  const card = $("pairing-card");
  if (!state.isAdmin) {
    card.classList.add("hidden");
    return;
  }
  card.classList.remove("hidden");
  const box = $("pair-active-box");
  if (state.pairingSession && new Date(state.pairingSession.expiresAt).getTime() > Date.now()) {
    box.classList.remove("hidden");
    $("pair-code-display").textContent = state.pairingSession.code;
    $("pair-uri-display").textContent = state.pairingSession.qrPayload;
    $("qr-container").innerHTML = renderQrSvg(state.pairingSession.qrPayload);
    const remain = Math.max(0, Math.ceil((new Date(state.pairingSession.expiresAt).getTime() - Date.now()) / 1000));
    $("pair-countdown").textContent = `有效剩余 ${remain}s`;
  } else {
    box.classList.add("hidden");
  }

  const chips = [
    ...state.lanAddresses.map((ip) => `<span class="addr-chip">LAN: http://${escapeHtml(ip)}:${escapeHtml(state.port)}</span>`),
    ...state.tailscaleAddresses.map((ip) => `<span class="addr-chip">Tailscale: http://${escapeHtml(ip)}:${escapeHtml(state.port)}</span>`),
  ];
  $("network-addresses").innerHTML = chips.length ? chips.join("") : `<span class="muted">仅检测到本地回环地址</span>`;
}

function renderConversations() {
  const list = $("conversations-list");
  if (!state.conversations.length) {
    list.innerHTML = `<p class="empty">暂无会话记录。</p>`;
    return;
  }
  list.innerHTML = state.conversations
    .slice(0, 12)
    .map(
      (c) => `
      <div class="row-item">
        <div class="row-main">
          <span class="row-title">${escapeHtml(c.title || c.id)}</span>
          <span class="muted">${escapeHtml(c.lastMessagePreview || c.projectPath || "")}</span>
        </div>
        <span class="badge ${c.runState === "running" ? "badge-info" : c.runState === "waiting_approval" ? "badge-medium" : ""}">
          ${escapeHtml(c.runState || "idle")}
        </span>
      </div>`
    )
    .join("");
}

function renderDevices() {
  const list = $("devices-list");
  $("btn-unpair-self").classList.toggle("hidden", state.isAdmin || !state.token);
  if (!state.devices.length) {
    list.innerHTML = `<p class="empty">尚未配对任何设备。</p>`;
    return;
  }
  list.innerHTML = state.devices
    .map(
      (d) => `
      <div class="row-item">
        <div class="row-main">
          <span class="row-title">${escapeHtml(d.deviceName)} (${escapeHtml(d.deviceType)})</span>
          <span class="muted">${d.online ? "在线" : "离线"} · 最近活跃 ${escapeHtml(d.lastSeenAt || d.createdAt || "")}</span>
        </div>
        <button class="btn btn-ghost btn-sm" data-revoke-id="${escapeHtml(d.deviceId)}">撤销</button>
      </div>`
    )
    .join("");
}

function renderRules() {
  if (!state.rules) return;
  $("rule-respect-turbo").checked = state.rules.respectHostTurboMode !== false;
  $("rule-auto-readonly").checked = Boolean(state.rules.autoAllowReadOnly);
  $("rule-allow-patterns").value = (state.rules.allowCommandPatterns || []).join("\n");
  $("rule-deny-patterns").value = (state.rules.denyCommandPatterns || []).join("\n");
}

function renderBark() {
  const bark = state.notifications?.bark;
  if (!bark) return;
  $("bark-enabled").checked = Boolean(bark.enabled);
  const combined = bark.deviceKey
    ? `${(bark.serverUrl || "https://api.day.app").replace(/\/+$/, "")}/${bark.deviceKey}`
    : bark.serverUrl || "";
  if (document.activeElement !== $("bark-endpoint")) {
    $("bark-endpoint").value = combined;
  }
  if (document.activeElement !== $("bark-group")) {
    $("bark-group").value = bark.group || "Antigravity";
  }
  $("bark-on-stop").checked = bark.notifyOnTaskStopped !== false;
  $("bark-on-approval").checked = bark.notifyOnApproval !== false;
}

function renderAll() {
  $("host-title").textContent = state.hostName ? `LAN Remote · ${state.hostName}` : "Antigravity LAN Remote";
  renderMode();
  renderKpis();
  renderApprovals();
  renderQuestions();
  renderPairing();
  renderConversations();
  renderDevices();
  renderRules();
  renderBark();
}

async function loadState(options = {}) {
  const { skipWs = false } = options;
  if (state.isAdmin) {
    const overview = await apiFetch("/api/v1/local/overview");
    state.hostName = overview.hostName;
    state.port = overview.port;
    state.webUiPort = overview.webUiPort || overview.port;
    state.mode = overview.remoteMode;
    state.lanAddresses = overview.lanAddresses || [];
    state.tailscaleAddresses = overview.tailscaleAddresses || [];
    state.pairingSession = overview.pairingSession || null;
    state.pendingApprovals = overview.pendingApprovals || [];
    state.pendingQuestions = overview.pendingQuestions || [];
    state.conversations = overview.conversations || [];
    state.devices = overview.devices || [];
    state.rules = overview.rules || null;
    state.notifications = overview.notifications || state.notifications;
    $("lan-pair-gate").classList.add("hidden");
    $("dashboard").classList.remove("hidden");
    setConnDot("connected", `${state.mode === "remote" ? "离开模式（远程审批开启）" : "在桌模式（回电脑确认）"}`);
    renderAll();
    if (!skipWs && (!state.ws || state.ws.readyState > 1)) {
      connectWebSocket(overview.wsTicket);
    }
    return;
  }

  if (!state.token) {
    const health = await apiFetch("/api/v1/health");
    state.hostName = health.hostName;
    state.mode = health.remoteMode;
    $("host-title").textContent = `LAN Remote · ${state.hostName}`;
    setConnDot("connecting", "等待配对");
    $("lan-pair-gate").classList.remove("hidden");
    $("dashboard").classList.add("hidden");
    return;
  }

  try {
    const [status, approvals, convs, devices, rules, notifications, ticketResp] = await Promise.all([
      apiFetch("/api/v1/status"),
      apiFetch("/api/v1/approvals?status=pending"),
      apiFetch("/api/v1/conversations?limit=20"),
      apiFetch("/api/v1/devices"),
      apiFetch("/api/v1/rules"),
      apiFetch("/api/v1/notifications").catch(() => null),
      apiFetch("/api/v1/ws-ticket", { method: "POST", body: "{}" }),
    ]);
    state.hostName = status.hostName || state.hostName;
    state.mode = status.mode;
    state.pendingApprovals = approvals.approvals || [];
    state.conversations = convs.conversations || [];
    state.devices = devices.devices || [];
    state.rules = rules;
    state.notifications = notifications;
    $("lan-pair-gate").classList.add("hidden");
    $("dashboard").classList.remove("hidden");
    setConnDot("connected", `${state.mode === "remote" ? "离开模式（远程审批开启）" : "在桌模式（回电脑确认）"}`);
    renderAll();
    if (!skipWs) connectWebSocket(ticketResp.ticket);
  } catch (err) {
    if (err.status === 401) {
      storageRemove(STORAGE_TOKEN_KEY);
      state.token = "";
      return loadState();
    }
    setConnDot("disconnected", err.message);
  }
}

function startAuxPolling() {
  if (state.pollTimer) return;
  state.pollTimer = setInterval(() => {
    if (!state.isAdmin) return;
    loadState({ skipWs: true }).catch(() => {});
  }, 2500);
}

function stopAuxPolling() {
  if (!state.pollTimer) return;
  clearInterval(state.pollTimer);
  state.pollTimer = null;
}

function connectWebSocket(ticket) {
  if (state.ws) {
    try {
      state.ws.close();
    } catch {}
  }
  const proto = window.location.protocol === "https:" ? "wss:" : "ws:";
  const wsHost = isPluginPane ? `127.0.0.1:${state.webUiPort || state.port}` : window.location.host;
  let ws;
  try {
    if (state.isAdmin && ticket) {
      ws = new WebSocket(`${proto}//${wsHost}/ws?ticket=${encodeURIComponent(ticket)}`);
    } else if (ticket) {
      ws = new WebSocket(`${proto}//${wsHost}/ws`, ["agyremote.v1", `agyremote.ticket.${ticket}`]);
    } else {
      return;
    }
  } catch {
    if (isPluginPane) startAuxPolling();
    return;
  }

  state.ws = ws;
  if (!isPluginPane) setConnDot("connecting", "正在建立实时连接…");

  ws.addEventListener("open", () => {
    stopAuxPolling();
    setConnDot("connected", `${state.mode === "remote" ? "离开模式（远程审批开启）" : "在桌模式（回电脑确认）"}`);
  });

  ws.addEventListener("message", (event) => {
    let msg;
    try {
      msg = JSON.parse(event.data);
    } catch {
      return;
    }
    handleWsMessage(msg);
  });

  ws.addEventListener("close", () => {
    state.ws = null;
    if (isPluginPane) {
      startAuxPolling();
      setConnDot("connected", `${state.mode === "remote" ? "离开模式（本地同步中）" : "在桌模式（本地同步中）"}`);
      return;
    }
    setConnDot("disconnected", "连接已断开，3 秒后重连…");
    clearTimeout(state.reconnectTimer);
    state.reconnectTimer = setTimeout(() => {
      loadState().catch(() => {});
    }, 3000);
  });
}

function handleWsMessage(msg) {
  const { type, payload } = msg || {};
  if (type === "snapshot") {
    state.mode = payload.mode || state.mode;
    state.hostName = payload.hostName || state.hostName;
    state.pendingApprovals = payload.pendingApprovals || [];
    state.pendingQuestions = payload.pendingQuestions || [];
    state.conversations = payload.conversations || [];
    if (payload.connectedDevices) {
      // Refresh online flags
      const onlineIds = new Set(payload.connectedDevices.map((d) => d.deviceId));
      state.devices = state.devices.map((d) => ({ ...d, online: onlineIds.has(d.deviceId) }));
    }
    renderAll();
  } else if (type === "approval.requested") {
    state.pendingApprovals = [payload, ...state.pendingApprovals.filter((a) => a.id !== payload.id)];
    renderKpis();
    renderApprovals();
  } else if (type === "approval.resolved") {
    state.pendingApprovals = state.pendingApprovals.filter((a) => a.id !== payload.id);
    renderKpis();
    renderApprovals();
  } else if (type === "question.requested") {
    state.pendingQuestions = [payload, ...state.pendingQuestions.filter((q) => q.id !== payload.id)];
    renderQuestions();
  } else if (type === "question.answered") {
    state.pendingQuestions = state.pendingQuestions.filter((q) => q.id !== payload.id);
    renderQuestions();
  } else if (type === "conversation.updated") {
    const idx = state.conversations.findIndex((c) => c.id === payload.id);
    if (idx >= 0) state.conversations[idx] = payload;
    else state.conversations.unshift(payload);
    renderKpis();
    renderConversations();
  } else if (type === "mode.changed") {
    state.mode = payload.mode;
    renderMode();
    setConnDot("connected", `${state.mode === "remote" ? "离开模式（远程审批开启）" : "在桌模式（回电脑确认）"}`);
  }
}

// Event bindings
$("btn-mode-desk").addEventListener("click", () => switchMode("desk"));
$("btn-mode-remote").addEventListener("click", () => switchMode("remote"));

async function switchMode(mode) {
  const endpoint = state.isAdmin ? "/api/v1/local/mode" : "/api/v1/mode";
  await apiFetch(endpoint, { method: "PUT", body: JSON.stringify({ mode }) });
  state.mode = mode;
  renderMode();
}

$("btn-start-pair").addEventListener("click", async () => {
  state.pairingSession = await apiFetch("/api/v1/local/pairing/start", { method: "POST", body: "{}" });
  renderPairing();
});

$("btn-cancel-pair").addEventListener("click", async () => {
  await apiFetch("/api/v1/local/pairing/cancel", { method: "POST", body: "{}" });
  state.pairingSession = null;
  renderPairing();
});

$("lan-pair-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  $("lan-pair-error").classList.add("hidden");
  try {
    const code = $("lan-pair-code").value.trim();
    const deviceName = $("lan-device-name").value.trim() || "Mobile Web";
    const resp = await apiFetch("/api/v1/pair", {
      method: "POST",
      body: JSON.stringify({
        pairCode: code,
        deviceName,
        deviceType: "web",
        devicePublicId: crypto.randomUUID ? crypto.randomUUID() : `web-${Date.now()}`,
      }),
    });
    state.token = resp.deviceToken;
    state.deviceId = resp.deviceId;
    storageSet(STORAGE_TOKEN_KEY, resp.deviceToken);
    storageSet(STORAGE_DEVICE_ID_KEY, resp.deviceId);
    await loadState();
  } catch (err) {
    $("lan-pair-error").textContent = err.message;
    $("lan-pair-error").classList.remove("hidden");
  }
});

$("approvals-list").addEventListener("click", async (e) => {
  const btn = e.target.closest("button[data-action]");
  if (!btn) return;
  const id = btn.dataset.id;
  const decision = btn.dataset.action;
  btn.disabled = true;
  try {
    const endpoint = state.isAdmin
      ? `/api/v1/local/approvals/${encodeURIComponent(id)}/decision`
      : `/api/v1/approvals/${encodeURIComponent(id)}/decision`;
    await apiFetch(endpoint, {
      method: "POST",
      body: JSON.stringify({ decision, reason: `Decided in Web UI (${decision})` }),
    });
    state.pendingApprovals = state.pendingApprovals.filter((a) => a.id !== id);
    renderKpis();
    renderApprovals();
  } catch (err) {
    if (err.status === 409) {
      state.pendingApprovals = state.pendingApprovals.filter((a) => a.id !== id);
      renderKpis();
      renderApprovals();
    } else {
      alert(err.message);
      btn.disabled = false;
    }
  }
});

$("questions-list").addEventListener("click", async (e) => {
  const btn = e.target.closest("button[data-q-id]");
  if (!btn) return;
  const id = btn.dataset.qId;
  const selectedOption = btn.dataset.qOpt;
  const endpoint = state.isAdmin
    ? `/api/v1/local/questions/${encodeURIComponent(id)}/answer`
    : `/api/v1/questions/${encodeURIComponent(id)}/answer`;
  await apiFetch(endpoint, {
    method: "POST",
    body: JSON.stringify({ selectedOption, freeText: "" }),
  });
  state.pendingQuestions = state.pendingQuestions.filter((q) => q.id !== id);
  renderQuestions();
});

$("devices-list").addEventListener("click", async (e) => {
  const btn = e.target.closest("button[data-revoke-id]");
  if (!btn) return;
  const deviceId = btn.dataset.revokeId;
  const endpoint = state.isAdmin
    ? `/api/v1/local/devices/${encodeURIComponent(deviceId)}`
    : `/api/v1/devices/${encodeURIComponent(deviceId)}`;
  await apiFetch(endpoint, { method: "DELETE" });
  state.devices = state.devices.filter((d) => d.deviceId !== deviceId);
  renderKpis();
  renderDevices();
});

$("btn-unpair-self").addEventListener("click", () => {
  storageRemove(STORAGE_TOKEN_KEY);
  storageRemove(STORAGE_DEVICE_ID_KEY);
  state.token = "";
  state.deviceId = "";
  loadState().catch(() => {});
});

$("btn-refresh-convs").addEventListener("click", () => loadState().catch(() => {}));

$("new-conv-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const input = $("new-conv-prompt");
  const prompt = input.value.trim();
  if (!prompt) return;
  try {
    const endpoint = state.isAdmin ? "/api/v1/local/conversations" : "/api/v1/conversations";
    await apiFetch(endpoint, { method: "POST", body: JSON.stringify({ prompt }) });
    input.value = "";
    await loadState();
  } catch (err) {
    alert(err.message);
  }
});

function buildBarkPayload() {
  const raw = $("bark-endpoint").value.trim();
  let serverUrl = "https://api.day.app";
  let deviceKey = raw;
  try {
    if (/^https?:\/\//i.test(raw)) {
      const parsed = new URL(raw);
      const parts = parsed.pathname.split("/").filter(Boolean);
      serverUrl = parsed.origin;
      deviceKey = parts[0] || "";
    }
  } catch {}
  return {
    bark: {
      enabled: $("bark-enabled").checked,
      serverUrl,
      deviceKey,
      group: $("bark-group").value.trim() || "Antigravity",
      sound: state.notifications?.bark?.sound || "",
      notifyOnApproval: $("bark-on-approval").checked,
      notifyOnTaskStopped: $("bark-on-stop").checked,
      notifyOnQuestion: $("bark-on-approval").checked,
      notifyOnError: $("bark-on-stop").checked,
    },
  };
}

$("btn-save-bark").addEventListener("click", async () => {
  try {
    const endpoint = state.isAdmin ? "/api/v1/local/notifications" : "/api/v1/notifications";
    state.notifications = await apiFetch(endpoint, {
      method: "PUT",
      body: JSON.stringify(buildBarkPayload()),
    });
    renderBark();
    $("bark-status").textContent = "Bark 配置已保存。";
  } catch (err) {
    $("bark-status").textContent = `保存失败：${err.message}`;
  }
});

$("btn-test-bark").addEventListener("click", async () => {
  try {
    const saveEp = state.isAdmin ? "/api/v1/local/notifications" : "/api/v1/notifications";
    state.notifications = await apiFetch(saveEp, {
      method: "PUT",
      body: JSON.stringify(buildBarkPayload()),
    });
    const testEp = state.isAdmin ? "/api/v1/local/notifications/test" : "/api/v1/notifications/test";
    const res = await apiFetch(testEp, { method: "POST", body: "{}" });
    $("bark-status").textContent = res.ok ? "测试推送已发送，请查看手机 Bark 通知。" : `推送失败：${res.error || "未知错误"}`;
  } catch (err) {
    $("bark-status").textContent = `推送失败：${err.message}`;
  }
});

$("btn-save-rules").addEventListener("click", async () => {
  const payload = {
    respectHostTurboMode: $("rule-respect-turbo").checked,
    autoAllowReadOnly: $("rule-auto-readonly").checked,
    allowCommandPatterns: $("rule-allow-patterns")
      .value.split("\n")
      .map((s) => s.trim())
      .filter(Boolean),
    denyCommandPatterns: $("rule-deny-patterns")
      .value.split("\n")
      .map((s) => s.trim())
      .filter(Boolean),
  };
  try {
    const endpoint = state.isAdmin ? "/api/v1/local/rules" : "/api/v1/rules";
    state.rules = await apiFetch(endpoint, { method: "PUT", body: JSON.stringify(payload) });
    $("rules-status").textContent = "规则已保存。";
  } catch (err) {
    $("rules-status").textContent = `保存失败：${err.message}`;
  }
});

// Tick countdowns every second
state.countdownTimer = setInterval(() => {
  if (state.pendingApprovals.length) renderApprovals();
  if (state.pairingSession) renderPairing();
}, 1000);

loadState().catch((err) => setConnDot("disconnected", err.message));
})();
