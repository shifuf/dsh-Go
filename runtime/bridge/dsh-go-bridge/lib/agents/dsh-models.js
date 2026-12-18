// Only DSH resolves the provider credential. Each agent receives a loopback
// credential scoped to the selected provider and the models it offered.
import { createHash, randomBytes } from 'node:crypto';
import { createServer } from 'node:http';
import { anthropic, modelInput, responses } from './dsh-wire.js';

export const isDshChannel = id => /^dsh_[0-9a-f]{32}$/.test(id);

export class DshModels {
  #ctx;
  #routes = new Map();
  #server;
  #listening;
  #disposePromise;

  constructor(ctx) { this.#ctx = ctx; }

  async list() {
    const llm = this.#ctx.get('llm');
    if (!llm) return [];
    const selected = this.#ctx.get('settings')?.describe({ redactSecrets: true }).find(entry => entry.ns === 'agent-default-model')?.value;
    const rows = await Promise.all(llm.listProviders().map(async provider => {
      const models = (await llm.listModels(provider.id).catch(() => [])).map(model => model.id);
      if (!models.length) return;
      if (selected?.provider === provider.id && models.includes(selected.model)) models.unshift(...models.splice(models.indexOf(selected.model), 1));
      const id = 'dsh_' + createHash('sha256').update(provider.id).digest('hex').slice(0, 32);
      return { id, name: 'DSH · ' + provider.name, dsh: provider.id, source: 'dsh', endpoints: {}, models, fits: ['codex', 'claude', 'acp:pi'] };
    }));
    return rows.filter(Boolean);
  }

  async connection(channel) {
    this.#listening ??= new Promise((resolve, reject) => {
      this.#server = createServer((req, res) => this.#handle(req, res));
      this.#server.once('error', reject).listen(0, '127.0.0.1', () => resolve('http://127.0.0.1:' + this.#server.address().port));
    });
    const url = await this.#listening;
    for (const [key, previous] of this.#routes) {
      if (previous.id === channel.id && JSON.stringify(previous.models) === JSON.stringify(channel.models)) return { url, key };
    }
    const key = randomBytes(32).toString('hex');
    this.#routes.set(key, channel);
    return { url, key };
  }

  async #handle(req, res) {
    const reply = (code, message) => res.writeHead(code, { 'Content-Type': 'application/json' }).end(JSON.stringify({ error: { message } }));
    const channel = this.#routes.get(req.headers['x-api-key'] ?? req.headers.authorization?.replace(/^Bearer /, ''));
    const path = req.url.split('?')[0];
    const codex = path === '/responses' || path === '/v1/responses';
    if (!channel || req.method !== 'POST' || (!codex && path !== '/v1/messages')) return reply(404, 'Not found');
    const controller = new AbortController();
    res.on('close', () => { if (!res.writableEnded) controller.abort(); });
    let output;
    try {
      let raw = '';
      req.setEncoding('utf8');
      for await (const chunk of req) {
        raw += chunk;
        if (raw.length > 16 * 1024 * 1024) return reply(413, 'Request too large');
      }
      const body = JSON.parse(raw);
      const model = body.model;
      if (!channel.models.includes(model)) return reply(400, 'Unknown DSH model');
      const names = new Map();
      const input = modelInput(body, codex, names);
      const send = (event, data) => res.write('event: ' + event + '\ndata: ' + JSON.stringify(data) + '\n\n');
      res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' });
      output = codex ? responses(model, send, names) : anthropic(model, send);
      let usage = { input_tokens: 0, output_tokens: 0 };
      const clientIdentity = codex ? 'codex' : 'claude';
      const clientUserAgent = codex ? 'Codex Desktop' : 'Claude Desktop';
      const stream = this.#ctx.get('llm').stream({ ...input, provider: channel.dsh, model, signal: controller.signal, clientIdentity, clientUserAgent });
      for await (const chunk of stream) {
        if (chunk.type === 'block-end' && ['text', 'tool-call'].includes(chunk.block.type)) output.block(chunk.block);
        if (chunk.type === 'usage') {
          const u = chunk.usage;
          usage = { input_tokens: u.inputTokens + (u.cacheReadTokens ?? 0) + (u.cacheWriteTokens ?? 0), output_tokens: u.outputTokens };
        }
        if (chunk.type === 'finish') {
          if (chunk.reason.failure) output.fail('DSH: ' + chunk.reason.failure.code);
          else output.finish(usage, chunk.reason.kind);
          return res.end();
        }
      }
      throw new Error('Incomplete stream');
    } catch {
      if (!output) return reply(400, 'Unsupported DSH agent request');
      output.fail('DSH model stream failed');
      res.end();
    }
  }

  dispose() {
    if (this.#disposePromise) return this.#disposePromise;
    this.#routes.clear();
    this.#disposePromise = new Promise(resolve => {
      if (!this.#server) return resolve();
      this.#server.close(resolve);
    });
    return this.#disposePromise;
  }
}
