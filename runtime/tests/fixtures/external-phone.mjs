import { appendFileSync } from 'node:fs';
import { createInterface } from 'node:readline';

const [log, mode] = process.argv.slice(2);
const reply = (id, result) => process.stdout.write(`${JSON.stringify({ jsonrpc: '2.0', id, result })}\n`);
const pending = new Map();
createInterface({ input: process.stdin }).on('line', line => {
  const { id, method, params } = JSON.parse(line);
  appendFileSync(log, `${JSON.stringify({ method, params })}\n`);
  if (method === 'initialize') {
    const result = { capabilities: { experimental: { 'dsh-go/phone-caller': { runLifecycle: mode === 'legacy' ? 0 : 1 } } } };
    if (mode === 'slow') setTimeout(() => reply(id, result), 100);
    else reply(id, result);
  } else if (method === 'tools/list') reply(id, { tools: [{ name: 'screen', description: 'Synthetic screen', inputSchema: { type: 'object' } }] });
  else if (method === 'tools/call') {
    if (params.arguments?.wait) pending.set(params._meta['dsh-go/phone-caller'].runId, id);
    else reply(id, { content: [{ type: 'text', text: JSON.stringify(params) }, { type: 'image', data: 'AA==', mimeType: 'image/png' }] });
  } else if (method === 'dsh-go/phone-run-end') {
    const waiting = pending.get(params.runId);
    if (waiting !== undefined) { reply(waiting, { content: [{ type: 'text', text: 'stopped' }] }); pending.delete(params.runId); }
    reply(id, {});
  }
});
