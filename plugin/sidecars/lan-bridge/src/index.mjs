import { startBridge } from './server.mjs';

try {
  const bridge = await startBridge();
  for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => void bridge.close());
} catch (error) {
  console.error('LAN Remote Bridge could not start:', error.message);
  process.exitCode = 1;
}
