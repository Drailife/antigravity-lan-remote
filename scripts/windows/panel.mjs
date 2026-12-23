// 计划任务独占桥接端口，Antigravity 面板仅在本机转发，不再启动另一个服务。
import { setTimeout as sleep } from 'node:timers/promises';
import { probeBridge, startAuxProxy } from '../../plugin/sidecars/lan-bridge/src/daemon.mjs';
import { homedir } from 'node:os';
import { join } from 'node:path';

const port = Number(process.env.ANTIGRAVITY_SIDECAR_WEB_PORT);
if (!Number.isInteger(port) || port < 1 || port > 65535) throw Error('Invalid panel port');
const runtimePath = join(homedir(), '.gemini', 'antigravity', 'sidecar_data', 'antigravity-lan-remote', 'lan-bridge', 'data', 'runtime.json');
for (;;) {
  const { alive, info } = await probeBridge(runtimePath);
  if (!alive) {
    await sleep(2500);
    continue;
  }
  const proxy = await startAuxProxy({
    port, runtimePath, targetPort: info.lanPort, targetTls: info.tlsEnabled,
    onTargetExit: () => process.exit(0),
  });
  for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => void proxy.close());
  break;
}
