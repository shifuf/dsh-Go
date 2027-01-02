import { spawn } from 'node:child_process';
import { randomBytes, randomUUID } from 'node:crypto';
import { existsSync } from 'node:fs';
import { mkdir, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const RELAY = '/opt/dsh-app/phone/relay.cjs';
const CONFIG = '/var/lib/dsh-app/phone/bridge.json';
const SCRIPT = fileURLToPath(new URL('./phone-relay-shim.js', import.meta.url));
const failure = message => new Error(message);

/** One native connection per external session; tool calls are never replayed. */
class NativePhone {
  #command;
  #child;
  #pending = new Map();
  #next = 0;
  #ready;
  #closed = false;
  constructor(command) { this.#command = command; }

  async request(method, params, timeout = 660_000, beforeSend) {
    if (this.#closed) throw failure('The native phone connection is closed.');
    if (!this.#ready) this.#ready = this.#connect();
    await this.#ready;
    if (this.#closed) throw failure('The native phone connection is closed.');
    beforeSend?.();
    return this.#send(method, params, timeout);
  }

  async #connect() {
    const { file, args } = this.#command;
    this.#child = spawn(file, args, { stdio: ['pipe', 'pipe', 'ignore'], windowsHide: true });
    const rejectAll = () => {
      this.#closed = true;
      for (const pending of this.#pending.values()) pending.reject(failure('The native phone connection ended; the result may be unknown.'));
      this.#pending.clear();
    };
    this.#child.once('error', rejectAll);
    this.#child.once('exit', rejectAll);
    this.#child.stdin.on('error', rejectAll);
    createInterface({ input: this.#child.stdout }).on('line', line => {
      let reply;
      try { reply = JSON.parse(line); } catch { return; }
      const pending = this.#pending.get(reply.id);
      if (!pending) return;
      this.#pending.delete(reply.id);
      if (reply.error) pending.reject(failure(reply.error.message ?? 'Phone request failed.'));
      else pending.resolve(reply.result);
    });
    const initialized = await this.#send('initialize', { protocolVersion: '2024-11-05', capabilities: {}, clientInfo: { name: 'dsh-go-agents', version: '1' } }, 10_000);
    if (initialized.capabilities?.experimental?.['dsh-go/phone-caller']?.runLifecycle !== 1) {
      throw failure('Update the Android app to enable isolated phone tools.');
    }
  }

  #send(method, params, timeout) {
    const id = ++this.#next;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.#pending.delete(id); reject(failure('Phone request timed out; the result may be unknown.')); }, timeout);
      const finish = done => value => { clearTimeout(timer); done(value); };
      this.#pending.set(id, { resolve: finish(resolve), reject: finish(reject) });
      this.#child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', id, method, params })}\n`);
    });
  }

  close() { this.#closed = true; this.#child?.stdin.end(); this.#child?.kill(); }
}

/** Host-owned credentials and caller attribution; models supply only tool arguments. */
export class PhoneServer {
  #dir;
  #command;
  #server;
  #listening;
  #callers = new Map();
  #logger;

  constructor(dataRoot, { command = { file: process.execPath, args: [RELAY, CONFIG] }, logger } = {}) {
    this.#dir = join(dataRoot, 'phone');
    this.#command = command;
    this.#logger = logger;
    this.#server = createServer((req, res) => void this.#handle(req, res));
  }

  static available() { return Boolean(process.env.DSH_GO_RUNTIME_ROOT?.trim()) && existsSync(RELAY) && existsSync(CONFIG); }

  async lendMcp(sessionKey) {
    const phone = await this.lend(sessionKey);
    return {
      servers: [phone.server], phoneSessionId: phone.sessionId,
      onTurnStart: phone.begin,
      onTurnEnd: (_key, completion) => phone.endRun(completion),
      onCancel: () => phone.endRun(),
      end: phone.close,
    };
  }

  async lend(sessionKey) {
    this.#listening ??= (async () => {
      await rm(this.#dir, { recursive: true, force: true });
      await mkdir(this.#dir, { recursive: true, mode: 0o700 });
      return new Promise((resolve, reject) => this.#server.once('error', reject).listen(0, '127.0.0.1', () => resolve(`http://127.0.0.1:${this.#server.address().port}/`)));
    })();
    const url = await this.#listening, token = randomBytes(24).toString('base64url');
    const file = join(this.#dir, `${randomUUID()}.json`);
    const caller = { sessionId: `external:${sessionKey}`, native: new NativePhone(this.#command), run: null, used: new Set(), endings: new Map(), sealing: new Map() };
    await writeFile(file, JSON.stringify({ url, token }), { mode: 0o600, flag: 'wx' });
    this.#callers.set(token, caller);
    const endRun = (completion = 'other') => {
      const runId = caller.run;
      caller.run = null;
      if (!runId || !caller.used.has(runId)) return;
      caller.endings.set(runId, completion);
      void this.#seal(caller, runId, completion).catch(error => this.#logger?.warn?.(`agents: phone cleanup failed (${error.message})`));
    };
    return {
      sessionId: caller.sessionId,
      server: { name: 'phone', command: process.execPath, args: [SCRIPT, file], trusted: true },
      begin: () => { endRun(); caller.run = randomUUID(); },
      endRun,
      close: async () => {
        this.#callers.delete(token);
        endRun();
        try { await Promise.all([...caller.endings].map(([run, completion]) => this.#seal(caller, run, completion))); }
        finally { caller.native.close(); await rm(file, { force: true }); }
      },
    };
  }

  #seal(caller, runId, completion) {
    let sealing = caller.sealing.get(runId);
    if (!sealing) {
      sealing = caller.native.request('dsh-go/phone-run-end', { v: 1, sessionId: caller.sessionId, runId, completion }, 10_000)
        .then(() => { caller.endings.delete(runId); caller.used.delete(runId); })
        .finally(() => caller.sealing.delete(runId));
      caller.sealing.set(runId, sealing);
    }
    return sealing;
  }

  async #handle(req, res) {
    const reply = (status, body) => res.writeHead(status, { 'content-type': 'application/json' }).end(JSON.stringify(body));
    const caller = this.#callers.get(req.headers.authorization?.replace(/^Bearer /, ''));
    if (req.method !== 'POST' || !req.headers.authorization?.startsWith('Bearer ') || !caller) return reply(404, { error: 'Phone session is closed.' });
    try {
      let body = '';
      for await (const chunk of req) if ((body += chunk).length > 512 * 1024) return reply(413, { error: 'Phone request is too large.' });
      const { method, params } = JSON.parse(body);
      if (!this.#callers.has(req.headers.authorization.slice(7))) return reply(404, { error: 'Phone session is closed.' });
      if (method === 'tools/list') return reply(200, { result: await caller.native.request(method, {}, 10_000) });
      if (method !== 'tools/call' || !caller.run) return reply(409, { error: 'Phone tools need an active agent turn.' });
      const run = caller.run;
      res.once('close', () => {
        if (res.writableEnded || caller.run !== run) return;
        caller.run = null;
        if (!caller.used.has(run)) return;
        caller.endings.set(run, 'other');
        void this.#seal(caller, run, 'other').catch(error => this.#logger?.warn?.(`agents: phone cleanup failed (${error.message})`));
      });
      const result = await caller.native.request(method, {
        name: params?.name, arguments: params?.arguments,
        _meta: { 'dsh-go/phone-caller': { v: 1, sessionId: caller.sessionId, runId: run, callId: randomUUID(), runLifecycle: 1 } },
      }, 660_000, () => {
        if (caller.run !== run || !this.#callers.has(req.headers.authorization.slice(7))) throw failure('This phone turn has ended.');
        caller.used.add(run);
      });
      if (caller.run !== run) return reply(409, { error: 'This phone turn has ended.' });
      reply(200, { result });
    } catch (error) { reply(502, { error: String(error.message) }); }
  }

  async close() {
    if (!this.#listening) return;
    await this.#listening;
    await new Promise(resolve => { this.#server.close(resolve); this.#server.closeAllConnections(); });
  }
}
