import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Script } from 'node:vm';
import test from 'node:test';
import { startBridge } from '../src/server.mjs';

const asset = (path) => new URL(`../src/ui/${path}`, import.meta.url);
const read = (path) => readFileSync(asset(path), 'utf8');
const staticRoutes = [
  ['/', 'text/html; charset=utf-8'],
  ['/ui/index.html', 'text/html; charset=utf-8'],
  ['/ui/styles.css', 'text/css; charset=utf-8'],
  ['/ui/styles/tokens.css', 'text/css; charset=utf-8'],
  ['/ui/styles/components.css', 'text/css; charset=utf-8'],
  ['/ui/app.js', 'text/javascript; charset=utf-8'],
  ['/ui/qr.js', 'text/javascript; charset=utf-8'],
  ['/ui/js/api.js', 'text/javascript; charset=utf-8'],
  ['/ui/js/views.js', 'text/javascript; charset=utf-8'],
];

test('live Bridge serves all UI assets and isolates the local admin endpoints', { timeout: 15000 }, async (t) => {
  const dataDir = mkdtempSync(join(tmpdir(), 'agy-web-ui-'));
  let bridge;
  t.after(async () => {
    try {
      await bridge?.close();
    } finally {
      rmSync(dataDir, { recursive: true, force: true });
    }
  });

  const brainDir = join(dataDir, 'brain');
  const logDir = join(brainDir, 'conv', '.system_generated', 'logs');
  mkdirSync(logDir, { recursive: true });
  writeFileSync(join(logDir, 'transcript.jsonl'), '{"id":"one","role":"user","text":"web UI fixture"}\n');
  bridge = await startBridge({
    dataDir, brainDir, hostConfigPath: join(dataDir, 'config.json'),
    runtimePath: join(dataDir, 'runtime.json'), lsAddress: '', agyBin: false,
    bonjour: false, tls: false, lanHost: '127.0.0.1', lanPort: 0, webUiPort: 0,
    remoteProxyHost: '127.0.0.1', remoteProxyPort: 0, remoteProxySecret: 'test-proxy-secret',
  });
  const local = `http://127.0.0.1:${bridge.webUiPort}`;
  const remote = `http://127.0.0.1:${bridge.remoteProxyPort}`;
  const pairCode = bridge.auth.startPairing('127.0.0.1', bridge.lanPort).code;
  const device = bridge.auth.pair({
    pairCode, deviceType: 'web', deviceName: 'Test browser', devicePublicId: 'web-ui-fixture',
  });
  const remoteHeaders = {
    Authorization: `Bearer ${device.deviceToken}`,
    'X-Remote-Proxy-Secret': 'test-proxy-secret',
  };

  for (const [route, contentType] of staticRoutes) {
    await t.test(route, async () => {
      const response = await fetch(local + route);
      const body = await response.text();
      assert.equal(response.status, 200, route);
      assert.equal(response.headers.get('content-type'), contentType, route);
      assert.equal(response.headers.get('x-content-type-options'), 'nosniff', route);
      assert.ok(body.length, route);
    });
  }

  const control = await fetch(remote + '/api/v1/status', { headers: remoteHeaders });
  assert.equal(control.status, 200, 'the proxy accepts the fixture credentials');
  await control.json();

  const endpoints = [
    ['/usage', data => assert.ok(Array.isArray(data.groups))],
    ['/models', (data) => {
      assert.deepEqual(data.antigravity, [], 'agyBin is disabled in this fixture');
      for (const provider of ['codex', 'claude', 'deepseek']) {
        assert.ok(data[provider].some(({ id, label }) => id && label), provider);
      }
    }],
    ['/workspaces', (data) => assert.ok(Array.isArray(data.workspaces))],
    ['/conversations/conv/transcript', (data) => {
      assert.equal(data.conversationId, 'conv');
      assert.deepEqual(data.items.map(({ id, text }) => [id, text]), [['one', 'web UI fixture']]);
    }],
  ];
  for (const [suffix, verify] of endpoints) {
    const route = '/api/v1/local' + suffix;
    await t.test(route, async () => {
      const allowed = await fetch(local + route);
      const data = await allowed.json();
      assert.equal(allowed.status, 200, route);
      verify(data);
      const denied = await fetch(remote + route, { headers: remoteHeaders });
      const error = await denied.json();
      assert.equal(denied.status, 403, route);
      assert.equal(error.error.code, 'FORBIDDEN_NETWORK');
    });
  }
});

function attributes(tag) {
  const attrs = new Map();
  for (const [, key, double, single, bare] of tag.slice(tag.indexOf(' ') + 1, -1)
    .matchAll(/([\w:-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g)) {
    attrs.set(key, double ?? single ?? bare ?? '');
  }
  return attrs;
}

test('index declares the accessibility, dialog, and module contracts', () => {
  const html = read('index.html');
  const tags = (name) => [...html.matchAll(new RegExp(`<${name}\\b[^>]*>`, 'g'))]
    .map(([tag]) => attributes(tag.replace(/\s+/g, ' ')));
  const scheme = tags('meta').find((tag) => tag.get('name') === 'color-scheme');
  assert.equal(scheme?.get('content'), 'light dark');
  const scripts = tags('script');
  const qrIndex = scripts.findIndex((tag) => tag.get('src') === '/ui/qr.js' && tag.has('defer'));
  const apiIndex = scripts.findIndex((tag) => tag.get('src') === '/ui/js/api.js' && tag.has('defer'));
  const viewsIndex = scripts.findIndex((tag) => tag.get('src') === '/ui/js/views.js' && tag.has('defer'));
  const appIndex = scripts.findIndex((tag) => tag.get('src') === '/ui/app.js' && tag.has('defer'));
  assert.ok(qrIndex >= 0 && apiIndex > qrIndex && viewsIndex > apiIndex && appIndex > viewsIndex);
  assert.doesNotMatch(html, /type\s*=\s*["']module["']/i, 'Antigravity plugin:// Aux Pane requires classic defer scripts');

  const dialogs = tags('dialog');
  assert.deepEqual(dialogs.map((tag) => tag.get('id')).sort(),
    ['dialog-confirm-revoke', 'dialog-new-conv', 'dialog-pairing', 'dialog-transcript']);
  for (const tag of dialogs) {
    assert.equal(tag.get('closedby'), 'any', tag.get('id'));
    assert.ok(tag.get('aria-labelledby'), tag.get('id'));
  }
  for (const [, body] of html.matchAll(/<dialog\b[^>]*>([\s\S]*?)<\/dialog>/g)) {
    assert.match(body, /<button\b[^>]*\bdata-dialog-close\b/);
  }

  const divs = tags('div');
  const toast = divs.find((tag) => tag.get('id') === 'toast-region');
  assert.equal(toast?.get('role'), 'region');
  assert.equal(toast?.get('aria-label'), '系统通知');
  const announcer = divs.find((tag) => tag.get('id') === 'sr-announcer');
  assert.equal(announcer?.get('aria-live'), 'polite');
  assert.equal(announcer?.get('aria-atomic'), 'true');

  const inputs = tags('input');
  for (const id of [
    'rule-respect-turbo', 'rule-auto-readonly', 'rule-auto-safe', 'bark-enabled',
    'bark-on-stop', 'bark-on-approval', 'bark-on-question', 'bark-on-error',
  ]) {
    const input = inputs.find((tag) => tag.get('id') === id);
    assert.equal(input?.get('type'), 'checkbox', id);
    assert.ok(input?.has('switch'), id);
  }

  const tabs = tags('button').filter((tag) => tag.get('class')?.split(/\s+/).includes('nav-btn'));
  assert.deepEqual(tabs.map((tag) => tag.get('data-view')), ['inbox', 'sessions', 'devices', 'settings']);
  const sections = tags('section');
  for (const tab of tabs) {
    const view = tab.get('data-view');
    assert.equal(tab.get('aria-controls'), `view-${view}`);
    assert.equal(tab.get('aria-selected'), String(view === 'inbox'));
    const panel = sections.find((tag) => tag.get('id') === `view-${view}`);
    assert.equal(panel?.get('data-view'), view);
    assert.equal(panel.has('hidden'), view !== 'inbox');
  }
});

test('CSS uses layered theme tokens, responsive containers and accessibility fallbacks', () => {
  const entry = read('styles.css');
  const tokens = read('styles/tokens.css');
  const components = read('styles/components.css');
  const layerOrder = '@layer reset, tokens, base, layout, components, utilities;';
  assert.equal(entry.split(/\r?\n/, 1)[0], layerOrder);
  assert.equal(tokens.split(/\r?\n/, 1)[0], layerOrder);
  assert.match(components, /@layer\b/);
  assert.match(tokens, /color-scheme:\s*light dark/);
  assert.match(tokens, /@media\s*\(prefers-color-scheme:\s*dark\)/);
  assert.match(tokens, /@supports\s*\(color:\s*light-dark\(/);
  assert.match(entry + components, /@container\s+shell\b/);
  assert.match(components, /color-mix\(in oklab\b/);
  assert.match(components, /\.toast:where\(\s*:popover-open\s*,\s*\.is-open\s*\)/);
  assert.match(entry + tokens + components, /forced-colors:\s*active/);
  assert.match(entry + tokens + components, /prefers-reduced-motion:\s*reduce/);
  for (const css of [entry, tokens, components]) {
    assert.doesNotMatch(css, /\bin\s+oklch\b/i);
    assert.doesNotMatch(css, /(?:^|[};,{])\s*\*\s*(?=[,{])/);
  }
});

test('Pairing QR has a square SVG and a nonzero responsive width inside the centered grid', () => {
  const window = {};
  new Script(read('qr.js')).runInNewContext({ window, TextEncoder });
  const uri = 'agyremote://pair?host=192.0.2.34&port=18765&code=000000&fp=00000000-0000-0000-0000-000000000000&tls=' + 'a'.repeat(64);
  const svg = window.renderQrSvg(uri);
  assert.match(svg, /viewBox="0 0 ([1-9]\d*) \1"/);
  assert.match(svg, /<path d="M/);
  const styles = read('styles/components.css');
  assert.match(styles, /#qr-container:not\(:empty\)\s*\{[^}]*inline-size:\s*min\([1-9]\d*px,\s*100%\)/);
  assert.match(styles, /#qr-container svg\s*\{[^}]*\sinline-size:\s*100%;[^}]*block-size:\s*auto/);
});

test('API helpers preserve the provider, formatting, routing and Bark contracts', async (t) => {
  t.after(() => { delete globalThis.__agyRemote; });
  delete globalThis.__agyRemote;
  new Script(read('js/api.js'), { filename: 'js/api.js' }).runInThisContext();
  const { apiPrefix, buildBarkPayload, formatCountdown, formatPairingCode, formatRelativeTime, providerMeta } =
    globalThis.__agyRemote.api;
  t.mock.method(Date, 'now', () => Date.parse('2026-12-22T12:00:00Z'));
  assert.equal(formatPairingCode('012345'), '012 345');
  assert.equal(formatRelativeTime('2026-12-21T12:00:00Z'),
    new Intl.RelativeTimeFormat('zh-CN', { numeric: 'auto' }).format(-1, 'day'));
  assert.equal(typeof formatRelativeTime('invalid'), 'string');
  assert.deepEqual(formatCountdown('invalid'), { seconds: 0, ratio: 0 });
  assert.deepEqual(formatCountdown('2026-12-22T11:59:59Z'), { seconds: 0, ratio: 0 });
  assert.deepEqual(formatCountdown('2026-12-22T12:01:00Z'), { seconds: 60, ratio: 0.5 });
  assert.deepEqual(formatCountdown('2026-12-22T12:01:00Z', 120, '2026-12-22T12:00:00Z'),
    { seconds: 60, ratio: 1 });
  assert.deepEqual(formatCountdown('2026-12-22T12:10:00Z'), { seconds: 600, ratio: 1 });

  for (const [id, label, shortLabel, colorToken] of [
    ['antigravity', 'Antigravity', 'AGY', '--provider-agy'],
    ['codex', 'Codex', 'Codex', '--provider-codex'],
    ['claude', 'Claude Code', 'Claude', '--provider-claude'],
    ['deepseek', 'DeepSeek', 'DeepSeek', '--provider-deepseek'],
  ]) assert.deepEqual(providerMeta(id), { id, label, shortLabel, colorToken });
  assert.equal(apiPrefix({ isAdmin: true }), '/api/v1/local');
  assert.equal(apiPrefix({ isAdmin: false }), '/api/v1');

  const settings = { enabled: true, sound: 'bell', onStop: true, onApproval: false, onQuestion: true, onError: false };
  const expected = {
    enabled: true, serverUrl: 'https://api.day.app', deviceKey: 'my-key', group: 'Antigravity',
    sound: 'bell', notifyOnTaskStopped: true, notifyOnApproval: false, notifyOnQuestion: true,
    notifyOnError: false,
  };
  assert.deepEqual(buildBarkPayload({ ...settings, endpoint: ' my-key ' }), { bark: expected });
  assert.deepEqual(buildBarkPayload({ ...settings, endpoint: 'https://bark.example/relay/my-key', group: ' Work ' }),
    { bark: { ...expected, serverUrl: 'https://bark.example/relay', group: 'Work' } });
});

test('app.js, views.js, and api.js parse as classic scripts with no blocking alert calls', () => {
  for (const path of ['js/api.js', 'js/views.js', 'app.js']) {
    const source = read(path);
    assert.doesNotThrow(() => new Script(source, { filename: path }), path);
    execFileSync(process.execPath, ['--check', fileURLToPath(asset(path))], { stdio: 'pipe' });
    assert.doesNotMatch(source, /\balert\s*\(/);
  }
});

test('views assigns HTML only to the QR renderer output', () => {
  const views = read('js/views.js');
  const writes = [...views.matchAll(/(?:\.innerHTML|\[\s*['"]innerHTML['"]\s*\])\s*=/g)];
  assert.equal(writes.length, 1);
  const [assignment] = writes;
  const expression = views.slice(assignment.index + assignment[0].length);
  assert.match(expression, /^\s*window\.renderQrSvg(?:\?\.)?\([^;]+\)/);
  assert.match(views, /['"]qr-container['"]/);
  assert.doesNotMatch(views, /\binsertAdjacentHTML\s*\(/);
});

test('toast and light-dismiss fallbacks work without the corresponding native APIs', async (t) => {
  class TestElement extends EventTarget {
    attributes = new Map();
    classList = new Set();
    children = [];
    dataset = {};
    constructor() {
      super();
      this.classList.remove = this.classList.delete.bind(this.classList);
      this.classList.toggle = (name, force) => {
        if (force) this.classList.add(name);
        else this.classList.delete(name);
      };
    }
    append(...children) { this.children.push(...children); }
    replaceChildren(...children) { this.children = children; }
    remove() { this.removed = true; }
    setAttribute(name, value) { this.attributes.set(name, value); }
    contains(node) { return this.children.includes(node); }
  }
  class TestDialog extends TestElement {
    open = false;
    close() { this.open = false; }
    getBoundingClientRect() { return { left: 5, top: 5, right: 25, bottom: 25 }; }
  }
  const dialog = new TestDialog();
  const nodes = new Map();
  const doc = Object.assign(new EventTarget(), {
    createElement: () => new TestElement(),
    createTextNode: (message) => message,
    getElementById(id) {
      if (!nodes.has(id)) nodes.set(id, new TestElement());
      return nodes.get(id);
    },
    querySelector(selector) { return selector === 'dialog[open]' && dialog.open ? dialog : null; },
    querySelectorAll(selector) { return selector === 'dialog[closedby="any"]' ? [dialog] : []; },
  });
  const win = Object.assign(new EventTarget(), {
    location: { protocol: 'http:', hostname: '127.0.0.1' },
    matchMedia: () => ({ matches: false }),
  });
  for (const [key, value] of Object.entries({ document: doc, window: win, HTMLDialogElement: TestDialog })) {
    Object.defineProperty(globalThis, key, { configurable: true, value });
    t.after(() => { delete globalThis[key]; });
  }
  t.mock.method(globalThis, 'fetch', () => new Promise(() => {}));
  t.after(() => { delete globalThis.__agyRemote; });
  delete globalThis.__agyRemote;
  new Script(read('js/api.js'), { filename: 'js/api.js' }).runInThisContext();
  new Script(read('js/views.js'), { filename: 'js/views.js' }).runInThisContext();
  new Script(read('app.js'), { filename: 'app.js' }).runInThisContext();
  const { showToast, withViewTransition } = globalThis.__agyRemote.app;
  win.dispatchEvent(new Event('pagehide'));

  const timers = new Map();
  let timerId = 0;
  t.mock.method(globalThis, 'setTimeout', (callback, delay) => {
    timers.set(++timerId, { callback, delay });
    return timerId;
  });
  t.mock.method(globalThis, 'clearTimeout', (id) => timers.delete(id));
  const region = doc.getElementById('toast-region');
  const announcer = doc.getElementById('sr-announcer');
  showToast('first');
  const [toast] = region.children;
  assert.equal(toast.attributes.get('popover'), 'manual');
  assert.ok(toast.classList.has('is-open'));
  assert.deepEqual(announcer.children, ['first']);
  assert.equal([...timers.values()][0].delay, 4000);

  toast.dispatchEvent(new Event('mouseenter'));
  toast.dispatchEvent(new Event('focusin'));
  toast.dispatchEvent(new Event('mouseleave'));
  assert.equal(timers.size, 0, 'focus still pauses a toast after the pointer leaves');
  toast.dispatchEvent(new Event('focusout'));
  assert.equal(timers.size, 1);
  toast.children[1].dispatchEvent(new Event('click'));
  assert.ok(toast.removed);
  assert.ok(!toast.classList.has('is-open'));
  assert.equal(timers.size, 0);

  dialog.open = true;
  showToast('suppressed');
  assert.equal(region.children.length, 1);
  assert.deepEqual(announcer.children, ['first']);

  const pointer = (type, position) => {
    const event = Object.assign(new Event(type), { clientX: position, clientY: position });
    dialog.dispatchEvent(event);
  };
  pointer('pointerdown', 10);
  pointer('click', 30);
  assert.ok(dialog.open, 'a gesture that begins inside the dialog does not dismiss it');
  pointer('pointerdown', 30);
  pointer('click', 30);
  assert.ok(!dialog.open, 'a backdrop click dismisses the dialog');

  let announced;
  doc.ariaNotify = (message) => { announced = message; };
  doc.createElement = () => Object.assign(new TestElement(), {
    showPopover() { this.shown = true; },
    hidePopover() { this.shown = false; },
  });
  showToast('native');
  const nativeToast = region.children.at(-1);
  assert.ok(nativeToast.shown);
  assert.ok(!nativeToast.classList.has('is-open'));
  assert.equal(announced, 'native');
  const [{ callback }] = timers.values();
  callback();
  assert.ok(!nativeToast.shown);
  assert.ok(nativeToast.removed);

  assert.equal(withViewTransition(() => 'direct'), 'direct');
  doc.startViewTransition = (fn) => ['transition', fn()];
  assert.deepEqual(withViewTransition(() => 'update'), ['transition', 'update']);
  win.matchMedia = () => ({ matches: true });
  assert.equal(withViewTransition(() => 'reduced'), 'reduced');
});

test('网页项目分组优先使用桌面归属，兼容 Windows 路径与不同引擎的同名项目', t => {
  t.after(() => { delete globalThis.__agyRemote; });
  new Script(read('js/api.js')).runInThisContext();
  const { projectGroups, modelChoices } = globalThis.__agyRemote.api;
  const groups = projectGroups([
    {projectPath:'C:\\Work\\Example'}, {projectPath:'c:/work/example/'},
    {provider:'codex',desktopProjectId:'a',desktopProjectName:'Demo'},
    {provider:'antigravity',desktopProjectId:'a',desktopProjectName:'Demo'},
    {}, {desktopProjectId:'',projectPath:'/tmp'},
  ]);
  assert.deepEqual(groups.map(g=>g.name), ['最近','其他会话','Example','Demo','Demo']);
  assert.equal(groups[2].rows.length,2);
  const models = { codex:['cx:demo:low','cx:demo:low:fast'], deepseek:['deepseek-v4-pro'] };
  assert.deepEqual(modelChoices(models,'codex',true).map(m=>m.id), ['cx:demo:low']);
  assert.equal(modelChoices(models,'codex',false).length,2);
  assert.equal(modelChoices(models,'deepseek',true)[0].id,'deepseek-v4-pro');
});

test('模型按目录归并，强度与 Fast 只使用对应模式已声明的 ID', t => {
  t.after(() => { delete globalThis.__agyRemote; });
  new Script(read('js/api.js')).runInThisContext();
  const {modelChoices, modelFamilies} = globalThis.__agyRemote.api;
  const models = {codex:[
    {id:'cx:a:low',label:'A (Light)'}, 'cx:a:low:fast','cx:a:high','cx:b:max','plain',
  ], antigravity:['gemini-neon-low','gemini-neon-high','pro'],deepseek:['deepseek-low']};
  const families = (p, desktop=false) => modelFamilies(modelChoices(models,p,desktop),p);
  const cli = families('codex');
  assert.deepEqual(cli.map(x=>x.name),['A','b','plain']);
  assert.deepEqual(cli[0].levels.get('low'), {normal:'cx:a:low',fast:'cx:a:low:fast'});
  assert.equal(cli[0].levels.get('high').fast,undefined);
  assert.equal(families('codex',true)[0].levels.get('low').fast,undefined);
  assert.equal(families('antigravity')[0].levels.get('high').normal,'gemini-neon-high');
  assert.equal(families('deepseek')[0].name,'deepseek-low');
});

test('delayed submissions preserve edits and keep reply drafts within their conversation', async () => {
  const nodes = new Map();
  const get = id => {
    if (!nodes.has(id)) nodes.set(id, { value: '', open: true });
    return nodes.get(id);
  };
  let finish;
  const context = {
    document: { readyState: 'loading', addEventListener() {}, getElementById: get },
    window: { addEventListener() {} }, WebSocket: { OPEN: 1 },
    __agyRemote: { views: {}, api: {
      createInitialState: () => ({}), apiPrefix: () => '',
      apiFetch: () => new Promise(resolve => { finish = resolve; }),
    } },
  };
  new Script(read('app.js').replace('function init() {', `
    loadState = async () => {};
    showToast = () => {};
    loadModels = async () => {};
    refreshTranscript = async () => {};
    globalThis.controls = { state, clearTranscript, reply, createConversation, drafts };
    function init() {`)).runInNewContext(context);
  const { state, clearTranscript, reply, createConversation, drafts } = context.controls;
  const input = get('transcript-reply-input');
  state.activeTranscriptId = 'a';
  input.value = 'first';
  const sending = reply();
  input.value = 'next';
  clearTranscript();
  assert.equal(drafts.get('a'), 'next');
  state.activeTranscriptId = 'b';
  input.value = 'other';
  finish({});
  await sending;
  assert.equal(drafts.get('a'), 'next');
  assert.equal(input.value, 'other');
  const second = reply();
  clearTranscript();
  finish({});
  await second;
  assert.equal(drafts.has('b'), false);
  const prompt = get('new-conv-prompt');
  prompt.value = 'create';
  const creating = createConversation();
  prompt.value = 'keep this edit';
  finish({});
  await creating;
  assert.equal(prompt.value, 'keep this edit');
  assert.equal(get('dialog-new-conv').open, true);
});
