import { createInterface } from 'node:readline';
import { realpathSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { postIpc } from '../hooks/pre-tool-use.mjs';
import { openRemotePanel, setRemoteMode } from '../hooks/panel.mjs';
import { validateQuestion } from '../sidecars/lan-bridge/src/questions.mjs';

const tools = [
  {
    name: 'ask_remote_user',
    description: 'Ask a paired remote user to choose an option or enter an answer.',
    inputSchema: {
      type: 'object',
      required: ['question', 'options'],
      properties: {
        question: { type: 'string' },
        options: { type: 'array', items: { type: 'string' } },
        allowFreeText: { type: 'boolean' },
        timeoutSec: { type: 'number', exclusiveMinimum: 0 },
      },
    },
  },
  {
    name: 'open_remote_panel',
    description:
      'Ensure the shared LAN Remote Bridge is running, open its local Web UI control panel in the browser, and return live connection status (and optional 6-digit pairing code).',
    inputSchema: {
      type: 'object',
      properties: {
        openBrowser: { type: 'boolean', description: 'Open the local control panel in the default browser (default true).' },
        startPairing: { type: 'boolean', description: 'Start a 6-digit pairing session and include the code/URI in the response (default false).' },
      },
    },
  },
  {
    name: 'set_remote_mode',
    description: 'Switch LAN Remote Bridge between "remote" (away mode: mobile approvals & Bark pushes) and "desk" (local Mac mode).',
    inputSchema: {
      type: 'object',
      required: ['mode'],
      properties: {
        mode: { type: 'string', enum: ['remote', 'desk'] },
        deferPending: { type: 'boolean' },
      },
    },
  },
];
function rpcError(code, message) {
  return Object.assign(Error(message), { code });
}
export async function dispatch({ method, params }) {
  switch (method) {
    case 'initialize': {
      const requested = params?.protocolVersion;
      const supported = ['2025-06-18', '2025-03-26', '2024-11-05'];
      return {
        protocolVersion: supported.includes(requested) ? requested : supported[0],
        capabilities: { tools: {} },
        serverInfo: { name: 'antigravity-lan-remote', version: '0.2.0' },
      };
    }
    case 'tools/list':
      return { tools };
    case 'tools/call': {
      const name = params?.name;
      const input = params?.arguments ?? {};
      if (name === 'ask_remote_user') {
        try {
          validateQuestion(input);
        } catch {
          throw rpcError(-32602, 'Invalid question arguments');
        }
        let answer;
        try {
          answer = await postIpc(
            '/internal/mcp/question',
            input,
            Math.min(2147483647, (input.timeoutSec ?? 120) * 1000 + 2000)
          );
        } catch {
          answer = {
            status: 'unavailable',
            message: 'LAN Remote Bridge is not running; ask user in desktop chat.',
          };
        }
        return { content: [{ type: 'text', text: JSON.stringify(answer) }], structuredContent: answer };
      }
      if (name === 'open_remote_panel') {
        if (!input || typeof input !== 'object' || Array.isArray(input)) {
          throw rpcError(-32602, 'Expected arguments object');
        }
        const openBrowser = input.openBrowser === undefined ? true : Boolean(input.openBrowser);
        const startPairing = input.startPairing === true;
        let result;
        try {
          result = await openRemotePanel({ openBrowser, startPairing });
        } catch (err) {
          result = { ok: false, status: 'unavailable', message: err.message };
        }
        return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
      }
      if (name === 'set_remote_mode') {
        const mode = input?.mode;
        if (mode !== 'remote' && mode !== 'desk') {
          throw rpcError(-32602, 'mode must be "remote" or "desk"');
        }
        const deferPending = input.deferPending === undefined ? true : Boolean(input.deferPending);
        let result;
        try {
          result = await setRemoteMode(mode, { deferPending });
        } catch (err) {
          result = { ok: false, status: 'unavailable', message: err.message };
        }
        return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
      }
      throw rpcError(-32602, 'Unknown tool');
    }
    default:
      throw rpcError(-32601, 'Method not found');
  }
}
async function handle(line) {
  let id = null,
    reply;
  try {
    let req;
    try {
      req = JSON.parse(line);
    } catch {
      throw rpcError(-32700, 'Parse error');
    }
    if (req?.jsonrpc !== '2.0' || typeof req.method !== 'string')
      throw rpcError(-32600, 'Invalid request');
    if (!Object.hasOwn(req, 'id')) return;
    id = req.id;
    reply = { result: await dispatch(req) };
  } catch (err) {
    reply = { error: { code: err.code ?? -32603, message: err.message } };
  }
  process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, ...reply }) + '\n');
}
const isMain =
  import.meta.main ??
  (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href);
if (isMain) {
  const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
  lines.on('line', (line) => {
    if (line.trim()) void handle(line);
  });
}
