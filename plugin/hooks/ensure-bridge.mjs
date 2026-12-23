import { realpathSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { ensureBridge } from '../sidecars/lan-bridge/src/daemon.mjs';

export async function runEnsureBridge() {
  try {
    await ensureBridge();
  } catch {
    /* Never block agent session startup if bridge cannot start. */
  }
  process.stdout.write('{}\n');
}

const isMain =
  import.meta.main ??
  (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href);
if (isMain) await runEnsureBridge();
