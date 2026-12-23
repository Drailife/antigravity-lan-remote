import { startBridge } from './server.mjs';
import { probeBridge, startAuxProxy } from './daemon.mjs';

try {
  const existing = await probeBridge();
  if (existing.alive) {
    const auxPortRaw = process.env.ANTIGRAVITY_SIDECAR_WEB_PORT;
    const auxPort = auxPortRaw != null && auxPortRaw !== '' ? Number(auxPortRaw) : null;
    const targetPort = existing.info?.lanPort ?? existing.runtime?.lanPort;
    const targetTls = Boolean(existing.info?.tlsEnabled ?? existing.runtime?.tlsEnabled);
    if (auxPort && Number.isInteger(auxPort) && auxPort > 0 && auxPort !== targetPort && targetPort) {
      const proxy = await startAuxProxy({
        port: auxPort,
        targetPort,
        targetTls,
        onTargetExit: () => {
          process.exit(0);
        },
      });
      for (const signal of ['SIGINT', 'SIGTERM']) {
        process.once(signal, () => void proxy.close());
      }
    } else {
      console.error(
        `LAN Remote Bridge already running (pid ${existing.info?.pid ?? existing.runtime?.pid ?? 'unknown'}, port ${targetPort ?? 'unknown'}).`
      );
    }
  } else {
    const bridge = await startBridge();
    for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => void bridge.close());
  }
} catch (error) {
  console.error('LAN Remote Bridge could not start:', error.message);
  process.exitCode = 1;
}
