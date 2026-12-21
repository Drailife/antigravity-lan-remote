import test from 'node:test';
import assert from 'node:assert/strict';
import {
  closeSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readFileSync,
  readdirSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { Notifications } from '../src/notifications.mjs';

const defaults = {
  bark: {
    enabled: false,
    serverUrl: 'https://api.day.app',
    deviceKey: '',
    group: 'Antigravity',
    sound: '',
    notifyOnApproval: true,
    notifyOnTaskStopped: true,
    notifyOnQuestion: true,
    notifyOnError: true,
  },
};
const invalid = { status: 400, code: 'INVALID_REQUEST' };

function setup(t, fetchImpl) {
  const dataDir = mkdtempSync(join(tmpdir(), 'agy-notifications-'));
  t.after(() => rmSync(dataDir, { recursive: true, force: true }));
  return {
    dataDir,
    path: join(dataDir, 'notifications.json'),
    notifications: new Notifications({ dataDir, fetchImpl }),
  };
}

test('Bark settings have the exact default schema and updates are atomic, private and reloadable', (t) => {
  const { dataDir, path, notifications } = setup(t);
  assert.deepEqual(notifications.config, defaults);
  const first = notifications.update({
    bark: {
      enabled: true,
      serverUrl: ' http://bark.example:8080/push/// ',
      deviceKey: ' My Key\n\t\u0000\u007f ',
      group: '  Team\nName\u0000  ',
      sound: ' bell\u0000 ',
      notifyOnApproval: false,
      notifyOnTaskStopped: false,
      notifyOnQuestion: false,
      notifyOnError: false,
      ignored: 'not in the schema',
    },
  });
  assert.deepEqual(first, {
    bark: {
      enabled: true,
      serverUrl: 'http://bark.example:8080/push',
      deviceKey: 'MyKey',
      group: 'TeamName',
      sound: 'bell',
      notifyOnApproval: false,
      notifyOnTaskStopped: false,
      notifyOnQuestion: false,
      notifyOnError: false,
    },
  });
  assert.equal(statSync(path).mode & 0o777, 0o600);

  const previous = openSync(path, 'r');
  try {
    const updated = notifications.update({ bark: { sound: '', notifyOnQuestion: true } });
    assert.deepEqual(JSON.parse(readFileSync(previous, 'utf8')), first);
    assert.equal(statSync(path).mode & 0o777, 0o600);
    assert.deepEqual(JSON.parse(readFileSync(path, 'utf8')), updated);
    assert.deepEqual(new Notifications({ dataDir }).config, updated);
    assert.deepEqual(updated, { bark: { ...first.bark, sound: '', notifyOnQuestion: true } });
    assert.deepEqual(notifications.update(updated), updated);
  } finally {
    closeSync(previous);
  }
  assert.deepEqual(readdirSync(dataDir), ['notifications.json']);
});

test('Bark URLs pasted into either setting replace the key and preserve custom base paths', (t) => {
  const { notifications } = setup(t);
  assert.deepEqual(
    notifications.update({ bark: { serverUrl: ' https://api.day.app/MyKey/ ' } }).bark,
    { ...defaults.bark, deviceKey: 'MyKey' }
  );
  assert.deepEqual(
    notifications.update({
      bark: {
        serverUrl: 'https://api.day.app',
        deviceKey: 'http://[::1]:8080/proxy//New%2FKey/?sound=bell#bark',
      },
    }).bark,
    { ...defaults.bark, serverUrl: 'http://[::1]:8080/proxy', deviceKey: 'New/Key' }
  );
  assert.deepEqual(
    notifications.update({
      bark: { serverUrl: 'https://bark.example/Updated/', deviceKey: '' },
    }).bark,
    { ...defaults.bark, serverUrl: 'https://bark.example', deviceKey: 'Updated' }
  );
  const cleared = notifications.update({ bark: { enabled: false, deviceKey: ' \n\u0000 ' } });
  assert.equal(cleared.bark.deviceKey, '');
});

test('invalid Bark updates preserve both the active settings and the last saved file', (t) => {
  const { path, notifications } = setup(t);
  assert.throws(() => notifications.update({ bark: { enabled: true } }), invalid);
  const previous = notifications.update({ bark: { enabled: true, deviceKey: 'valid' } });
  const saved = readFileSync(path, 'utf8');
  for (const bark of [
    null,
    [],
    { enabled: 'true' },
    { notifyOnError: 1 },
    { group: [] },
    { deviceKey: 1 },
    { deviceKey: ' \n\u0000 ' },
    { deviceKey: 'ftp://bark.example/Key' },
    { deviceKey: 'file:/tmp/key' },
    { deviceKey: 'javascript:alert(1)' },
    { deviceKey: 'https://bark.example/' },
    { deviceKey: 'https://bark.example/%notEncoded' },
    { serverUrl: '' },
    { serverUrl: 'bark.example' },
    { serverUrl: 'http://' },
    { serverUrl: 'https:///key' },
    { serverUrl: 'https://bad host' },
    { serverUrl: 'file:///tmp/key' },
    { serverUrl: 'javascript:alert(1)' },
    { serverUrl: 'https://user:password@bark.example' },
  ]) {
    assert.throws(() => notifications.update({ bark }), invalid, JSON.stringify(bark));
    assert.deepEqual(notifications.config, previous);
    assert.equal(readFileSync(path, 'utf8'), saved);
  }
});

test('failed Bark persistence retains the active config and removes its temporary file', (t) => {
  const { dataDir, path, notifications } = setup(t);
  const saved = notifications.update({ bark: { deviceKey: 'old' } });
  renameSync(path, path + '.old');
  mkdirSync(path);
  assert.throws(() => notifications.update({ bark: { deviceKey: 'new' } }));
  assert.deepEqual(notifications.config, saved);
  assert.deepEqual(readdirSync(dataDir).sort(), ['notifications.json', 'notifications.json.old']);
});

test('Bark delivery bounds settings and redacts and truncates the JSON payload before POST', async (t) => {
  const calls = [];
  const { notifications } = setup(t, async (url, options) => {
    calls.push({ url, options });
    return Response.json({ code: 200 });
  });
  const { bark } = notifications.update({
    bark: { deviceKey: 'x'.repeat(260), group: 'g'.repeat(70), sound: 's'.repeat(70) },
  });
  assert.equal(bark.deviceKey, 'x'.repeat(256));
  assert.equal(bark.group, 'g'.repeat(64));
  assert.equal(bark.sound, 's'.repeat(64));
  notifications.update({
    bark: { enabled: true, serverUrl: 'https://bark.example/push///', deviceKey: 'a/b?%#', group: '' },
  });

  const timeout = t.mock.method(AbortSignal, 'timeout');
  await notifications.sendPush({
    title: 'TOKEN=title-secret ' + 't'.repeat(150),
    body: 'Bearer body-secret ' + 'b'.repeat(250),
    level: 'timeSensitive',
  });
  const [{ url, options }] = calls;
  assert.equal(url, 'https://bark.example/push/a%2Fb%3F%25%23');
  assert.equal(options.method, 'POST');
  assert.equal(options.redirect, 'error');
  assert.equal(options.headers['content-type'], 'application/json; charset=utf-8');
  assert.ok(options.signal instanceof AbortSignal);
  assert.equal(timeout.mock.callCount(), 1);
  assert.deepEqual(timeout.mock.calls[0].arguments, [5000]);
  assert.deepEqual(JSON.parse(options.body), {
    title: '[REDACTED] ' + 't'.repeat(109),
    body: '[REDACTED] ' + 'b'.repeat(229),
    group: 'Antigravity',
    sound: 's'.repeat(64),
    level: 'timeSensitive',
  });
});

test('Bark delivery strips trailing slashes from a persisted server URL', async (t) => {
  const { dataDir, path } = setup(t);
  writeFileSync(
    path,
    JSON.stringify({
      bark: { ...defaults.bark, enabled: true, deviceKey: 'key', serverUrl: 'http://bark.example///' },
    }),
    { mode: 0o600 }
  );
  let destination;
  const notifications = new Notifications({
    dataDir,
    fetchImpl: async (url) => {
      destination = url;
      return new Response('OK');
    },
  });
  assert.deepEqual(await notifications.testPush('Studio Mac'), { ok: true });
  assert.equal(destination, 'http://bark.example/key');
});

test('test push requires a key, works while disabled, awaits delivery and omits empty sound', async (t) => {
  const response = Promise.withResolvers();
  const calls = [];
  const { notifications } = setup(t, (url, options) => {
    calls.push({ url, payload: JSON.parse(options.body) });
    return response.promise;
  });
  await assert.rejects(notifications.testPush('Studio Mac'), invalid);
  notifications.update({ bark: { deviceKey: 'key', group: 'Work' } });
  await notifications.sendPush({ title: 'Disabled', body: '', level: 'active' });
  assert.deepEqual(calls, []);
  let completed = false;
  const pending = notifications.testPush('Studio Mac').then((result) => {
    completed = true;
    return result;
  });
  await Promise.resolve();
  assert.equal(completed, false);
  assert.deepEqual(calls, [
    {
      url: 'https://api.day.app/key',
      payload: {
        title: 'Antigravity LAN Remote',
        body: 'Bark 离线推送测试成功（来自 Studio Mac）',
        group: 'Work',
        level: 'active',
      },
    },
  ]);
  response.resolve(new Response(null, { status: 204 }));
  assert.deepEqual(await pending, { ok: true });
});

test('test push distinguishes HTTP, Bark, network, and timeout failures and background pushes stay safe', async (t) => {
  const requests = [
    () => Response.json({ code: 200 }, { status: 503 }),
    () => Response.json({ code: 403, message: 'sensitive' }),
    () => Response.json({ code: '200' }),
    () => Response.json({}),
    () => Promise.reject(new TypeError('request contained a device key')),
    () => {
      throw Error('synchronous fetch failure');
    },
    () => Promise.reject(new DOMException('late', 'TimeoutError')),
    () => Promise.reject(Error('background delivery rejected')),
  ];
  const { notifications } = setup(t, (...args) => requests.shift()(...args));
  notifications.update({ bark: { enabled: true, deviceKey: 'key' } });
  const outcomes = [/503/, /403/, /Bark/, null, /request failed/i, /request failed/i, /timed out/i];
  for (const message of outcomes) {
    const result = await notifications.testPush('Studio Mac');
    if (message) {
      assert.equal(result.ok, false);
      assert.match(result.error, message);
      assert.doesNotMatch(result.error, /sensitive|device key/);
    } else assert.deepEqual(result, { ok: true });
  }
  await assert.doesNotReject(async () =>
    notifications.sendPush({ title: 'Background', body: 'Test', level: 'active' })
  );
  assert.equal(requests.length, 0);
});
