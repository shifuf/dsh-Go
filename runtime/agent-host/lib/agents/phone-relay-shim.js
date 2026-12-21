import { readFileSync } from 'node:fs';
import { createInterface } from 'node:readline';

const { url, token } = JSON.parse(readFileSync(process.argv[2], 'utf8'));
const send = reply => process.stdout.write(`${JSON.stringify({ jsonrpc: '2.0', ...reply })}\n`);
const calls = new Map();

async function forward(id, method, params) {
  const abort = new AbortController();
  calls.set(id, abort);
  let progress = 0;
  const timer = params?._meta?.progressToken === undefined ? null : setInterval(() => {
    send({ method: 'notifications/progress', params: { progressToken: params._meta.progressToken, progress: ++progress } });
  }, 30_000);
  try {
    const response = await fetch(url, { method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify({ method, params }), signal: abort.signal });
    const { result, error } = await response.json();
    if (!response.ok) throw new Error(error);
    send({ id, result });
  } catch (error) {
    if (abort.signal.aborted) return;
    send({ id, ...(method === 'tools/call' ? { result: { isError: true, content: [{ type: 'text', text: error.message }] } }
      : { error: { code: -32603, message: error.message } }) });
  } finally { clearInterval(timer); calls.delete(id); }
}

createInterface({ input: process.stdin }).on('line', line => {
  let message;
  try { message = JSON.parse(line); } catch { return; }
  const { id, method, params } = message;
  if (method === 'notifications/cancelled') { calls.get(params?.requestId)?.abort(); return; }
  if (id === undefined) return;
  if (method === 'initialize') send({ id, result: { protocolVersion: params.protocolVersion, capabilities: { tools: {}, experimental: { 'dsh-go/phone-caller': { v: 1, runLifecycle: 1 } } },
    serverInfo: { name: 'phone', version: '1' }, instructions: 'Android phone tools use this agent turn only. Follow native approval and background-screen rules. Never switch to the main screen when background control is unavailable.' } });
  else if (method === 'ping') send({ id, result: {} });
  else if (method === 'tools/list' || method === 'tools/call') void forward(id, method, params);
  else send({ id, error: { code: -32601, message: 'Method not found.' } });
}).on('close', () => { for (const abort of calls.values()) abort.abort(); });
