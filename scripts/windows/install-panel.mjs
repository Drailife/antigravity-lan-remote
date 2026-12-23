// 只安装面板，不改动计划任务、桌面中继、配对目录或其他插件。
import { readFileSync, writeFileSync, existsSync, mkdirSync, renameSync, copyFileSync, lstatSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomUUID } from 'node:crypto';

const args = process.argv.slice(2);
if (args.length && !(args.length === 2 && args[0] === '--home' && args[1])) throw Error('Usage: node install-panel.mjs [--home DIR]');
const dir = join(args[1] || homedir(), '.gemini', 'config');
const file = join(dir, 'config.json');
const name = 'antigravity-lan-remote';
const key = name + '/lan-bridge';
const root = join(dir, 'plugins', name);
const side = join(root, 'sidecars', 'lan-bridge');
const src = new URL('../../plugin/', import.meta.url);
const manifest = JSON.parse(readFileSync(new URL('sidecars/lan-bridge/sidecar.json', src)));
manifest.command = process.execPath;
manifest.args = [fileURLToPath(new URL('panel.mjs', import.meta.url))];
const read = () => existsSync(file) ? readFileSync(file, 'utf8') : null;
const before = read();
const config = JSON.parse(before?.replace(/^\uFEFF/, '') ?? '{}');
const record = value => value && typeof value === 'object' && !Array.isArray(value);
if (!record(config)) throw Error('Expected a config object');
for (const [section, id] of [['plugins', name], ['sidecars', key]]) {
  config[section] ??= {};
  if (!record(config[section])) throw Error('Invalid ' + section);
  const entry = config[section][id] ??= {};
  if (!record(entry)) throw Error('Invalid ' + id);
  entry.enabled = true;
}
const marker = join(root, '.lan-remote-panel');
if (lstatSync(root, {throwIfNoEntry:false}) && (lstatSync(root).isSymbolicLink() || !existsSync(marker))) {
  throw Error('Existing plugin preserved. Check ' + root);
}
mkdirSync(side, { recursive:true });
writeFileSync(marker, '1\n');
copyFileSync(new URL('plugin.json', src), join(root, 'plugin.json'));
const json = data => JSON.stringify(data, null, 2) + '\n';
writeFileSync(join(side, 'sidecar.json'), json(manifest));
if (before !== json(config)) {
  const suffix = randomUUID();
  if (before !== null) writeFileSync(file + '.bak.' + suffix, before, {flag:'wx',mode:0o600});
  const tmp = file + '.tmp.' + suffix;
  writeFileSync(tmp, json(config), {flag:'wx', mode:0o600});
  if (read() !== before) throw Error('Config changed during installation, retry');
  renameSync(tmp, file);
}
console.log('LAN Remote Pairing & Status enabled');
