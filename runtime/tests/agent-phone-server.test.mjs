// Real HTTP, stdio and native-protocol fixture. Caller identities belong to the Host.
import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

const fixture = fileURLToPath(new URL('./fixtures/external-phone.mjs', import.meta.url));

async function setup(t, source, mode) {
  const { PhoneServer } = await import(`../${source}/lib/agents/phone-server.js`);
  const dir = mkdtempSync(join(tmpdir(), 'external-phone-'));
  const log = join(dir, 'calls.jsonl');
  writeFileSync(log, '');
  const server = new PhoneServer(dir, { command: { file: process.execPath, args: [fixture, log, mode ?? 'normal'] } });
  const leases = [];
  t.after(async () => {
    await Promise.all(leases.map(lease => lease.close()));
    await server.close();
    rmSync(dir, { recursive: true, force: true });
  });
  const lend = async key => { const lease = await server.lend(key); leases.push(lease); return lease; };
  const call = async (lease, method, params, signal) => {
    const config = JSON.parse(readFileSync(lease.server.args[1], 'utf8'));
    const response = await fetch(config.url, { method: 'POST', headers: { authorization: `Bearer ${config.token}` },
      body: JSON.stringify({ method, params }), signal });
    return { status: response.status, body: await response.json() };
  };
  const records = () => readFileSync(log, 'utf8').trim().split('\n').filter(Boolean).map(JSON.parse);
  return { lend, call, records };
}

for (const source of ['agent-host', 'bridge/dsh-go-bridge']) {
  test(`${source} phone sessions isolate identity, rotate runs and revoke credentials`, async t => {
    const f = await setup(t, source);
    const a = await f.lend('a'), b = await f.lend('b');
    assert.equal((await f.call(a, 'tools/list')).body.result.tools[0].name, 'screen');
    assert.equal((await f.call(a, 'tools/call', { name: 'screen' })).status, 409);
    a.begin(); b.begin();
    const invoke = lease => f.call(lease, 'tools/call', { name: 'screen', arguments: { synthetic: true },
      _meta: { 'dsh-go/phone-caller': { sessionId: 'forged', runId: 'forged' } } });
    const [one, two] = await Promise.all([invoke(a), invoke(b)]);
    const callerOf = response => JSON.parse(response.body.result.content[0].text)._meta['dsh-go/phone-caller'];
    const caller = callerOf(one), other = callerOf(two);
    assert.equal(caller.sessionId, a.sessionId);
    assert.notEqual(caller.sessionId, other.sessionId);
    assert.notEqual(caller.runId, other.runId);
    assert.equal(caller.runLifecycle, 1);
    assert.equal(one.body.result.content[1].type, 'image');
    a.endRun('completed'); a.begin();
    const next = callerOf(await invoke(a));
    assert.notEqual(caller.runId, next.runId);
    assert.notEqual(caller.callId, next.callId);
    const config = JSON.parse(readFileSync(a.server.args[1], 'utf8'));
    await a.close();
    assert.equal(existsSync(a.server.args[1]), false);
    assert.equal((await fetch(config.url, { method: 'POST', headers: { authorization: `Bearer ${config.token}` }, body: '{}' })).status, 404);
    const ends = f.records().filter(row => row.method === 'dsh-go/phone-run-end');
    assert.ok(ends.some(row => row.params.runId === caller.runId && row.params.completion === 'completed'));
  });

  test(`${source} an ended turn cannot dispatch after slow native initialization`, async t => {
    const f = await setup(t, source, 'slow');
    const lease = await f.lend('a'); lease.begin();
    const calling = f.call(lease, 'tools/call', { name: 'screen' });
    // tools/list shares initialization, so its response proves the call passed the await.
    setTimeout(() => lease.endRun(), 20);
    assert.equal((await calling).status, 502);
    assert.equal(f.records().some(row => row.method === 'tools/call'), false);
  });

  test(`${source} interrupt seals an in-flight call and drops its stale result`, async t => {
    const f = await setup(t, source);
    const lease = await f.lend('a'); lease.begin();
    await f.call(lease, 'tools/list');
    const calling = f.call(lease, 'tools/call', { name: 'screen', arguments: { wait: true } });
    const deadline = Date.now() + 3000;
    while (!f.records().some(row => row.method === 'tools/call')) {
      assert.ok(Date.now() < deadline);
      await new Promise(resolve => setTimeout(resolve, 5));
    }
    lease.endRun();
    assert.equal((await calling).status, 409);
    assert.equal(f.records().filter(row => row.method === 'tools/call').length, 1);
  });

  test(`${source} legacy native MCP is rejected before any phone operation`, async t => {
    const f = await setup(t, source, 'legacy');
    const lease = await f.lend('a'); lease.begin();
    assert.equal((await f.call(lease, 'tools/call', { name: 'screen' })).status, 502);
    assert.equal(f.records().some(row => row.method === 'tools/call'), false);
  });
}
