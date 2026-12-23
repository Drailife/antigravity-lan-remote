(() => {
const { projectGroups, modelChoices, modelFamilies, clearAndAppend, el, formatCountdown, formatPairingCode, formatRelativeTime, providerMeta } =
  globalThis.__agyRemote.api;

const byId = (id) => document.getElementById(id);
const text = (id, value) => {
  const node = byId(id);
  if (node) clearAndAppend(node, String(value ?? ''));
};
const hidden = (id, value) => {
  const node = byId(id);
  if (node) node.hidden = value;
};
const button = (label, className, dataset) => el('button', { type: 'button', className, dataset }, label);
const empty = (label) => el('p', { className: 'empty-state' }, label);

const views = {
  inbox: ['收件箱与实时状态', '待审批工具调用、MCP 问答与四引擎运行概览'],
  sessions: ['多引擎会话', '统一查看、搜索并追问 Antigravity、Codex、Claude Code 与 DeepSeek 任务'],
  devices: ['设备与网络安全', '管理局域网 HTTPS 加密指纹、配对二维码与已授权设备'],
  settings: ['审批策略与通知', '配置自动放行规则、命令正则白名单与 Bark 离线推送'],
};
const providers = ['antigravity', 'codex', 'claude', 'deepseek'];
const engineOrder = ['antigravity', 'claude', 'codex', 'deepseek'];
const approvalRows = new WeakMap();
const providerIcons = { antigravity: '◈', codex: '⌘', claude: '✳', deepseek: '≈' };
const risks = {
  low: ['✓', '低风险'],
  medium: ['!', '中风险'],
  high: ['⚠', '高风险'],
};
const providerOf = (conversation) => providerMeta(conversation.provider).id;
const canCancel = (conversation) => conversation.runState === 'running' && providerOf(conversation) !== 'antigravity';
const pendingCount = (state) => state.pendingApprovals.length + state.pendingQuestions.length;
const copy = (value, label, caption = '复制') =>
  button(caption, 'btn btn-ghost btn-sm', { copyText: value, copyLabel: label });

function providerBadge(provider, short = true) {
  const meta = providerMeta(provider);
  return el('span', {
    className: 'provider-badge', dataset: { provider: meta.id }, ariaLabel: meta.label,
    style: `--provider-color: var(${meta.colorToken})`,
  },
    el('span', { ariaHidden: true }, providerIcons[meta.id]), short ? meta.shortLabel : meta.label);
}

function runStateBadge(runState) {
  if (runState === 'running') {
    return el('span', { className: 'run-state badge-ok', dataset: { state: 'running' } },
      el('span', { className: 'spinner', ariaHidden: true }), '运行中');
  }
  if (runState === 'waiting_approval') {
    return el('span', { className: 'run-state badge-warn', dataset: { state: 'waiting_approval' } }, '待审批');
  }
  return el('span', { className: 'badge run-state', dataset: { state: 'idle' } }, '空闲');
}

function renderShellHeader(state) {
  const title = state.hostName ? `LAN Remote · ${state.hostName}` : 'Antigravity LAN Remote';
  text('host-title', title);
  text('gate-host-name', state.hostName || 'Antigravity LAN Remote');
  text('host-subtitle', state.connSubtitle);
  const dot = byId('conn-dot');
  if (dot) dot.dataset.state = state.connState;
  const badge = byId('tls-badge');
  if (badge) {
    badge.hidden = false;
    badge.dataset.state = state.tlsEnabled ? 'secure' : 'insecure';
    text('tls-badge', state.tlsEnabled ? 'HTTPS' : 'HTTP 明文');
  }

  for (const mode of ['desk', 'remote']) {
    const control = byId(`btn-mode-${mode}`);
    control?.setAttribute('aria-pressed', String(state.mode === mode));
    control?.classList.toggle('active', state.mode === mode);
  }
  for (const id of ['btn-open-pair-dialog', 'btn-quick-pair']) hidden(id, !state.isAdmin);
  hidden('btn-unpair-self', state.isAdmin || !state.token);
  const needsPairing = !state.isAdmin && !state.token;
  hidden('lan-pair-gate', !needsPairing);
  const workspace = document.querySelector('.workspace-frame');
  if (workspace) workspace.hidden = needsPairing;
}

function renderNavigation(state) {
  const [title, subtitle] = views[state.activeView];
  text('stage-title', title);
  text('stage-subtitle', subtitle);
  for (const nav of document.querySelectorAll('button.nav-btn[data-view]')) {
    const selected = nav.dataset.view === state.activeView;
    nav.setAttribute('aria-selected', String(selected));
    nav.tabIndex = selected ? 0 : -1;
  }
  for (const view of Object.keys(views)) hidden(`view-${view}`, view !== state.activeView);
  text('nav-badge-inbox', pendingCount(state));
  hidden('nav-badge-inbox', pendingCount(state) === 0);
  text('nav-badge-sessions', state.conversations.length);
  hidden('nav-badge-sessions', state.conversations.length === 0);
  text('nav-badge-devices', state.devices.length);
  hidden('nav-badge-devices', state.devices.length === 0);
  hidden('btn-open-new-conv', state.activeView !== 'sessions');
}

function renderKpis(state) {
  const running = state.conversations.filter(({ runState }) => runState === 'running').length;
  const online = state.devices.filter(({ online }) => online).length;
  text('kpi-pending', pendingCount(state));
  byId('kpi-pending')?.classList.toggle('has-pending', pendingCount(state) > 0);
  text('kpi-sessions', `${running}/${state.conversations.length}`);
  text('kpi-devices', `${online}/${state.devices.length}`);
}

function renderApprovals(state) {
  text('approvals-count-badge', state.pendingApprovals.length);
  const list = byId('approvals-list');
  if (!list) return;
  const previous = approvalRows.get(list);
  const rows = state.pendingApprovals.map((approval, index) => {
    const { seconds, ratio } = formatCountdown(approval.expiresAt, 120, approval.createdAt);
    const existing = previous?.[index];
    if (existing?.approval === approval) {
      existing.progress.value = ratio;
      clearAndAppend(existing.remaining, `${seconds}s`);
      return existing;
    }
    const risk = Object.hasOwn(risks, approval.riskLevel) ? approval.riskLevel : 'medium';
    const [icon, label] = risks[risk];
    const metadata = [approval.conversationTitle || approval.conversationId, approval.cwd].filter(Boolean);
    const action = (type, label, tone) => button(label, `btn btn-${tone} btn-sm`, {
      approvalAction: type, approvalId: approval.id,
    });
    const progress = el('progress', { className: 'countdown-bar', max: 1, value: ratio, ariaLabel: '审批剩余时间' });
    const remaining = el('span', { className: 'countdown-pill' }, `${seconds}s`);
    const node = el('article', { className: 'approval-item' },
      el('div', { className: 'card-head approval-header' },
        el('strong', null, approval.toolName),
        el('span', { className: `risk-badge risk-${risk}` }, el('span', { ariaHidden: true }, icon), label)),
      el('div', { className: 'actions approval-countdown' }, progress, remaining),
      metadata.length ? el('p', { className: 'muted' }, metadata.join(' · ')) : null,
      el('pre', { className: 'code-block' }, approval.summary || approval.redactedPreview || ''),
      el('div', { className: 'actions approval-actions' },
        action('allow', '允许 Approve', 'approve'),
        action('deny', '拒绝 Deny', 'deny'),
        action('ask', '回电脑审', 'ghost')));
    return { approval, node, progress, remaining };
  });
  if (!previous || rows.length !== previous.length || rows.some((row, index) => row !== previous[index])) {
    clearAndAppend(list, rows.length ? rows.map(({ node }) => node) : empty('当前没有待审批的工具调用。'));
    approvalRows.set(list, rows);
  }
}

function renderQuestions(state) {
  const list = byId('questions-list');
  text('questions-count-badge', state.pendingQuestions.length);
  hidden('questions-section', !state.pendingQuestions.length);
  if (!list) return;
  clearAndAppend(list, state.pendingQuestions.map((question) => el('article', { className: 'question-item' },
    el('strong', null, question.question),
    el('div', { className: 'actions question-actions' }, (question.options ?? []).map((option) =>
      button(option, 'btn btn-primary btn-sm', { questionId: question.id, questionOption: option }))),
    question.allowFreeText ? el('form', { className: 'actions question-form', dataset: { questionForm: question.id } },
      el('input', { name: 'freeText', required: true, ariaLabel: '自定义回答' }),
      el('button', { className: 'btn btn-primary btn-sm', type: 'submit' }, '发送')) : null)));
}

function renderEngines(state) {
  const list = byId('engines-list');
  if (!list) return;
  clearAndAppend(list, engineOrder.map((id) => {
    const available = id === 'antigravity' || state[`${id}Available`];
    const count = state.conversations.filter((conversation) => providerOf(conversation) === id).length;
    return el('button', { type: 'button', className: 'engine-row', dataset: { jumpProvider: id } },
      providerBadge(id, false),
      el('span', { className: `badge ${available ? 'badge-ok' : ''}` }, available ? '已就绪' : '未检测到'),
      el('span', { className: 'muted' }, `${count} 个会话`));
  }));
}

function renderSessions(state) {
  const filters = byId('provider-filters');
  if (filters) {
    clearAndAppend(filters, ['all', ...providers].map((id) => {
      const active = state.providerFilter === id;
      const count = id === 'all' ? state.conversations.length :
        state.conversations.filter((conversation) => providerOf(conversation) === id).length;
      return el('button', {
        type: 'button', className: `filter-pill${active ? ' active' : ''}`, dataset: { provider: id }, ariaPressed: active,
      }, id === 'all' ? '全部' : providerMeta(id).shortLabel, el('span', { className: 'badge' }, String(count)));
    }));
  }
  const search = byId('sessions-search');
  if (search && search.value !== state.searchQuery) search.value = state.searchQuery;
  const list = byId('sessions-list');
  if (!list) return;
  const query = state.searchQuery.trim().toLowerCase();
  const rows = state.conversations.filter((conversation) => {
    if (state.providerFilter !== 'all' && state.providerFilter !== providerOf(conversation)) return false;
    return [conversation.title, conversation.desktopProjectName, conversation.projectPath, conversation.lastMessagePreview]
      .some((value) => (value ?? '').toLowerCase().includes(query));
  }).sort((a,b) => Date.parse(b.updatedAt) - Date.parse(a.updatedAt) || a.id.localeCompare(b.id));
  function sessionRow(conversation) {
    const project = conversation.desktopProjectName || conversation.projectPath?.split(/[\\/]/).filter(Boolean).at(-1);
    const main = el('button', { type: 'button', className: 'session-main', dataset: { convId: conversation.id } },
      providerBadge(providerOf(conversation)),
      el('span', { className: 'session-details' },
        el('span', { className: 'session-title' }, conversation.title || conversation.id),
        conversation.lastMessagePreview ? el('span', { className: 'session-preview' }, conversation.lastMessagePreview) : null),
      el('span', { className: 'session-meta' },
        project ? el('span', { className: 'chip project-chip', title: conversation.projectPath }, project) : null,
        el('span', { className: 'muted' }, formatRelativeTime(conversation.updatedAt))),
      runStateBadge(conversation.runState));
    return el('div', { className: 'session-row' }, main,
      canCancel(conversation) ? button('停止', 'btn btn-ghost btn-sm', { cancelConv: conversation.id }) : null);
  }
  byId('view-project')?.setAttribute('aria-pressed', String(state.grouped));
  byId('view-time')?.setAttribute('aria-pressed', String(!state.grouped));
  const groups = state.grouped ? projectGroups(rows) : [];
  const toggle = byId('toggle-projects');
  if (toggle) {
    toggle.hidden = !groups.length || Boolean(query);
    const expand = groups.every(g => state.collapsed.has(g.key));
    toggle.title = expand ? '全部展开' : '全部折叠';
    toggle.setAttribute('aria-label', toggle.title);
    toggle.querySelector('path').setAttribute('d', expand ? 'm7 9 5-5 5 5M7 15l5 5 5-5' : 'm7 4 5 5 5-5M7 20l5-5 5 5');
  }
  const nodes = !state.grouped ? rows.map(sessionRow) : groups.map(({ key, name, rows }) => {
    const expanded = Boolean(query) || !state.collapsed.has(key);
    const running = rows.filter(r => r.runState === 'running').length;
    const pending = rows.reduce((n,r) => n + (r.pendingApprovalCount || Number(r.runState === 'waiting_approval')), 0);
    return el('section', { className:'project-block' },
      el('button', {type:'button', className:'project-head', dataset:{ projectKey:key }, ariaExpanded:expanded, disabled:Boolean(query) },
        expanded ? '▾' : '▸', el('strong', {title:rows[0].projectPath}, name),
        el('span',{className:'badge'}, String(rows.length)),
        running ? el('span',{className:'badge badge-ok'}, running+' 运行中') : null,
        pending ? el('span',{className:'badge badge-warn'}, pending+' 待审批') : null),
      expanded ? rows.map(sessionRow) : null);
  });
  clearAndAppend(list, nodes.length ? nodes : empty('暂无会话记录。'));
}

function deviceIcon(deviceType) {
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.75');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  svg.setAttribute('aria-hidden', 'true');
  const shape = (tag, attrs) => {
    const node = document.createElementNS(ns, tag);
    for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, v);
    svg.append(node);
  };
  if (deviceType === 'ios') {
    shape('rect', { x: '6', y: '2', width: '12', height: '20', rx: '2.5' });
    shape('line', { x1: '10', y1: '18', x2: '14', y2: '18' });
  } else if (deviceType === 'watchos') {
    shape('rect', { x: '6', y: '6', width: '12', height: '12', rx: '3' });
    shape('path', { d: 'M9 6V3h6v3M9 18v3h6v-3' });
  } else if (deviceType === 'web') {
    shape('rect', { x: '3', y: '4', width: '18', height: '16', rx: '2' });
    shape('line', { x1: '3', y1: '9', x2: '21', y2: '9' });
  } else {
    shape('circle', { cx: '12', cy: '12', r: '8' });
    shape('circle', { cx: '12', cy: '12', r: '2' });
  }
  return svg;
}

function renderDevices(state) {
  const list = byId('devices-list');
  if (!list) return;
  const types = { ios: 'iOS', watchos: 'Apple Watch', web: 'Web' };
  const rows = state.devices.map((device) => {
    const type = Object.hasOwn(types, device.deviceType) ? types[device.deviceType] : device.deviceType;
    const lastSeen = formatRelativeTime(device.lastSeenAt || device.createdAt);
    const name = device.deviceName || device.deviceId;
    return el('div', { className: 'device-row' },
      el('span', { className: 'device-icon', ariaHidden: true }, deviceIcon(device.deviceType)),
      el('div', { className: 'device-main' },
        el('strong', null, name),
        el('span', { className: 'muted' }, [type, lastSeen].filter(Boolean).join(' · '))),
      el('span', { className: `badge ${device.online ? 'badge-ok' : ''}` },
        el('span', { ariaHidden: true }, device.online ? '●' : '○'), device.online ? '在线' : '离线'),
      button('撤销', 'btn btn-ghost btn-sm', { revokeDeviceId: device.deviceId, revokeDeviceName: name }));
  });
  clearAndAppend(list, rows.length ? rows : empty('尚未配对任何设备。'));
}

function renderNetwork(state) {
  hidden('network-card', !state.isAdmin);
  const info = byId('network-info');
  if (!info) return;
  if (!state.isAdmin) {
    clearAndAppend(info);
    return;
  }
  const scheme = state.tlsEnabled ? 'https' : 'http';
  const address = (ip, label) => {
    const host = ip.includes(':') && !ip.startsWith('[') ? `[${ip}]` : ip;
    const url = `${scheme}://${host}:${state.port}`;
    return el('div', { className: 'network-row' }, el('span', { className: 'addr-chip' }, `${label}: ${url}`), copy(url, label));
  };
  const fingerprint = state.tlsFingerprint;
  const addresses = [
    ...state.lanAddresses.map((ip) => address(ip, 'LAN')),
    ...state.tailscaleAddresses.map((ip) => address(ip, 'Tailscale')),
  ];
  clearAndAppend(info,
    el('span', { className: `badge ${state.tlsEnabled ? 'badge-ok' : 'badge-warn'}` },
      state.tlsEnabled ? 'HTTPS 证书指纹锁定' : 'HTTP 明文'),
    fingerprint ? el('div', { className: 'network-row' },
      el('code', null, `SHA-256 ${fingerprint.length > 24 ? `${fingerprint.slice(0, 24)}…` : fingerprint}`),
      copy(fingerprint, 'SHA-256 指纹')) : null,
    addresses.length ? addresses : empty('仅检测到本地回环地址'),
    state.remoteProxyPort ? el('div', { className: 'network-row' },
      el('span', { className: 'addr-chip' }, `Remote VPS Tunnel · 127.0.0.1:${state.remoteProxyPort}`),
      el('span', { className: 'badge badge-ok' }, '已启用')) : null);
}

function renderPairingDialog(state) {
  const session = state.pairingSession;
  const { seconds } = formatCountdown(session?.expiresAt);
  const uri = state.isAdmin && seconds > 0 ? session.qrPayload : '';
  const container = byId('qr-container');
  if (container) {
    if (!uri) {
      clearAndAppend(container);
      delete container.dataset.qrUri;
    } else if (container.dataset.qrUri !== uri && typeof window.renderQrSvg === 'function') {
      container.innerHTML = window.renderQrSvg(uri);
      container.dataset.qrUri = uri;
    }
  }
  text('pair-code-display', uri ? formatPairingCode(session.code) : '');
  text('pair-countdown', uri ? `有效剩余 ${seconds}s` : session ? '配对已过期' : '');
  text('pair-uri-display', uri);
  const control = byId('btn-copy-pair-uri');
  if (control) {
    control.disabled = !uri;
    control.dataset.copyText = uri;
    control.dataset.copyLabel = '配对链接';
  }
}

function formValue(id, value) {
  const field = byId(id);
  if (!field || document.activeElement === field) return;
  if (field.type === 'checkbox') field.checked = value;
  else field.value = value;
}

function renderRulesForm(state) {
  const { rules } = state;
  if (!rules) return;
  formValue('rule-respect-turbo', rules.respectHostTurboMode !== false);
  formValue('rule-auto-readonly', Boolean(rules.autoAllowReadOnly));
  formValue('rule-auto-safe', Boolean(rules.autoApproveSafe));
  formValue('rule-allow-patterns', (rules.allowCommandPatterns ?? []).join('\n'));
  formValue('rule-deny-patterns', (rules.denyCommandPatterns ?? []).join('\n'));
}

function renderBarkForm(state) {
  const bark = state.notifications?.bark;
  if (!bark) return;
  const server = (bark.serverUrl || 'https://api.day.app').replace(/\/+$/, '');
  formValue('bark-enabled', Boolean(bark.enabled));
  formValue('bark-endpoint', bark.deviceKey ? `${server}/${encodeURIComponent(bark.deviceKey)}` : '');
  formValue('bark-group', bark.group || 'Antigravity');
  formValue('bark-on-stop', bark.notifyOnTaskStopped !== false);
  formValue('bark-on-approval', bark.notifyOnApproval !== false);
  formValue('bark-on-question', bark.notifyOnQuestion !== false);
  formValue('bark-on-error', bark.notifyOnError !== false);
}

function renderPicker(state, reply = false) {
  const host = byId(reply ? 'reply-picker' : 'new-picker');
  if (!host) return;
  const row = state.conversations.find(r => r.id === state.activeTranscriptId);
  const provider = reply ? providerOf(row || {}) : state.newProvider;
  const key = reply ? 'replyModel' : 'newModel';
  const options = modelChoices(state.models, provider, reply ? row?.codexDesktop !== false : state.target === 'desktop');
  const fallback = reply ? '沿用会话模型' : '跟随电脑设置';
  const families = modelFamilies(options, provider);
  const current = families.find(f => [...f.levels.values()].some(v => v.normal === state[key] || v.fast === state[key]));
  const levels = current ? [...current.levels] : [];
  const [level, variants] = levels.find(([,v]) => v.normal === state[key] || v.fast === state[key]) || [];
  const fast = Boolean(variants?.fast && variants.fast === state[key]);
  function choose(id) {
    state[key] = id;
    renderPicker(state, reply);
  }
  function selectFamily(family) {
    const v = family.levels.get(level) || family.levels.get('medium') || family.levels.values().next().value;
    choose((fast && v.fast) || v.normal || v.fast);
  }
  const option = (name, selected, onClick) =>
    el('button', {type:'button', className:'btn btn-sm', ariaPressed:selected, onClick}, name);
  const details = el('details', {className:'model-picker'},
    el('summary', {}, el('span',{className:'muted'},'模型'), el('strong',{},current?.name || fallback),
      state.modelsLoading ? '加载中…' : null),
    el('div', {className:'model-choices'}, option(fallback, !current, ()=>choose('')),
      families.map(f => option(f.name, f===current, ()=>selectFamily(f)))));
  const labels = {low:provider === 'codex' ? 'Light' : 'Low',medium:'Medium',high:'High',xhigh:'XHigh',max:'Max',ultra:'Ultra',persistent:'Persistent'};
  const strength = level && el('div', {className:'effort', role:'group',ariaLabel:'推理强度'},
    el('span',{className:'muted'},'强度'), el('div',{},levels.map(([name,v]) =>
      option(labels[name] || name, name === level, ()=>choose((fast && v.fast) || v.normal || v.fast)))));
  const speed = variants?.normal && variants.fast && el('label',{className:'speed-row'},
    el('strong',{},'Fast'), el('span',{className:'muted'},'消耗更多额度'),
    el('input',{type:'checkbox',switch:true,role:'switch',checked:fast,ariaLabel:'Fast',onChange:()=>choose(fast ? variants.normal : variants.fast)}));
  clearAndAppend(host, details, strength || null, speed);

}

function renderNewConvOptions(state) {
  const provider = state.newProvider;
  const engines = byId('new-engines');
  if (!engines) return;
  clearAndAppend(engines, providers.map(id => el('button', { type:'button',className:'filter-pill',
    ariaPressed:id===provider, dataset:{newProvider:id} },providerMeta(id).shortLabel)));
  const targets = byId('new-targets');
  targets.hidden = !['antigravity','codex'].includes(provider);
  clearAndAppend(targets, ['desktop','cli'].map(id => el('button', {type:'button', className:'btn btn-sm seg-btn',
    ariaPressed:id===state.target,dataset:{newTarget:id}}, id==='desktop'?'桌面':'CLI')));
  const hint = provider !== 'antigravity' && !state[provider+'Available'] ? '尚未检测到该引擎，仍可尝试发送。' : '';
  text('new-hint', hint);
  hidden('new-hint', !hint);
  renderPicker(state);

}

// 消息数组在合并时整体替换。其他状态刷新时保留选区与滚动位置。
const renderedMessages = new WeakMap();
function renderTranscriptDialog(state) {
  const conversation = state.conversations.find(({ id }) => id === state.activeTranscriptId);
  const provider = byId('transcript-provider');
  if (provider) {
    provider.hidden = !conversation;
    if (conversation) {
      const meta = providerMeta(providerOf(conversation));
      provider.dataset.provider = meta.id;
      provider.style.setProperty('--provider-color', `var(${meta.colorToken})`);
      clearAndAppend(provider, el('span', { ariaHidden: true }, providerIcons[meta.id]), meta.label);
    } else {
      delete provider.dataset.provider;
      clearAndAppend(provider);
    }
  }
  text('transcript-title', conversation?.title || state.activeTranscriptId || '');
  text('transcript-meta', conversation?.projectPath);
  const runState = byId('transcript-state');
  if (runState) clearAndAppend(runState, conversation ? runStateBadge(conversation.runState) : null);
  hidden('btn-transcript-cancel', !conversation || !canCancel(conversation));
  const list = byId('transcript-messages');
  if (!list) return;
  if (state.transcriptLoading || !state.transcriptItems.length) {
    renderedMessages.delete(list);
    clearAndAppend(list, state.activeTranscriptId ? empty(state.transcriptLoading ? '正在加载会话…' : '暂无消息。') : null);
    return;
  }
  if (renderedMessages.get(list) === state.transcriptItems) return;
  const follow = list.scrollHeight - list.scrollTop - list.clientHeight <= 24;
  const scrollTop = list.scrollTop;
  clearAndAppend(list, state.transcriptItems.map((item) => {
    if (item.kind === 'error') return el('p', { className: 'transcript-bubble', dataset: { role: 'error' } }, item.text);
    if (item.kind === 'tool_call' || item.kind === 'tool_result') {
      return el('p', { className: 'transcript-bubble', dataset: { role: 'tool' }, title: item.text }, item.text || item.toolName);
    }
    const role = ['user', 'assistant'].includes(item.role) ? item.role : 'system';
    return el('p', { className: `transcript-bubble transcript-${role}`, dataset: { role } }, item.text);
  }));
  renderedMessages.set(list, state.transcriptItems);
  list.scrollTop = follow ? list.scrollHeight : scrollTop;
}

function renderAll(state) {
  renderShellHeader(state);
  renderNavigation(state);
  renderKpis(state);
  renderApprovals(state);
  renderQuestions(state);
  renderEngines(state);
  renderSessions(state);
  renderDevices(state);
  renderNetwork(state);
  renderPairingDialog(state);
  renderRulesForm(state);
  renderBarkForm(state);
  renderTranscriptDialog(state);
}

globalThis.__agyRemote = Object.assign(globalThis.__agyRemote || {}, {
  views: {
    renderShellHeader,
    renderNavigation,
    renderKpis,
    renderApprovals,
    renderQuestions,
    renderEngines,
    renderSessions,
    renderDevices,
    renderNetwork,
    renderPairingDialog,
    renderRulesForm,
    renderBarkForm,
    renderNewConvOptions, renderPicker,
    renderTranscriptDialog,
    renderAll,
  },
});
})();
