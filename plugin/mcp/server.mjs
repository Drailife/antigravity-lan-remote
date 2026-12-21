import { createInterface } from 'node:readline';
import { postIpc } from '../hooks/pre-tool-use.mjs';
import { validateQuestion } from '../sidecars/lan-bridge/src/questions.mjs';

const tool = {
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
};
function rpcError(code, message) {
  return Object.assign(Error(message), { code });
}
async function dispatch({ method, params }) {
  switch (method) {
    case 'initialize': {
      const requested = params?.protocolVersion;
      const supported = ['2025-06-18', '2025-03-26', '2024-11-05'];
      return {
        protocolVersion: supported.includes(requested) ? requested : supported[0],
        capabilities: { tools: {} },
        serverInfo: { name: 'antigravity-lan-remote', version: '0.1.1' },
      };
    }
    case 'tools/list':
      return { tools: [tool] };
    case 'tools/call': {
      if (params?.name !== tool.name) throw rpcError(-32602, 'Unknown tool');
      const input = params.arguments;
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
const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
lines.on('line', (line) => {
  if (line.trim()) void handle(line);
});
