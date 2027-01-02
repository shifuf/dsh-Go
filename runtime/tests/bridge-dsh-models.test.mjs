import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { DshModels } from '../bridge/dsh-go-bridge/lib/agents/dsh-models.js';
import { modelInput, responses } from '../bridge/dsh-go-bridge/lib/agents/dsh-wire.js';
import { AgentHub } from '../bridge/dsh-go-bridge/lib/agents/hub.js';
import * as vendor from '../bridge/dsh-go-bridge/lib/vendor/agent-backends/agent-backends.mjs';

function fixture(t) {
  const calls = [];
  const llm = {
    listProviders: () => [{ id: 'custom', name: 'Local' }, { id: 'empty', name: 'Empty' }],
    listModels: async id => id === 'custom' ? [{ id: 'slow' }, { id: 'fast' }] : [],
    async *stream(input) {
      calls.push(input);
      yield { type: 'block-end', block: { type: 'text', text: 'ready' } };
      yield { type: 'usage', usage: { inputTokens: 3, outputTokens: 2 } };
      yield { type: 'finish', reason: { kind: 'stop' } };
    },
  };
  const settings = { describe: () => [{ ns: 'agent-default-model', value: { provider: 'custom', model: 'fast' } }] };
  const models = new DshModels({ get: name => ({ llm, settings })[name] });
  t.after(() => models.dispose());
  return { models, calls };
}

test('DSH models are live, authenticated and scoped to the selected provider', async t => {
  const { models, calls } = fixture(t);
  const rows = await models.list();
  assert.equal(rows.length, 1);
  assert.deepEqual(rows[0].models, ['fast', 'slow']);
  const { url, key } = await models.connection(rows[0]);
  const post = (path, body, auth = key, userAgent = 'codex_cli_rs/0.177.4 (Linux; aarch64)') => fetch(url + path, {
    method: 'POST', headers: { authorization: 'Bearer ' + auth, 'user-agent': userAgent }, body: JSON.stringify(body),
  });
  assert.equal((await post('/responses', {}, 'wrong')).status, 404);
  assert.equal((await post('/responses', { model: 'other' })).status, 400);
  const result = await post('/responses', { model: 'slow', instructions: 'system', input: [
    { role: 'user', content: [{ type: 'input_text', text: 'hi' }] },
    { type: 'function_call', call_id: 'a', name: 'read', arguments: '{}' },
    { type: 'function_call_output', call_id: 'a', output: 'ok' },
  ] });
  const events = await result.text();
  assert.match(events, /response.completed/);
  assert.match(events, /ready/);
  assert.equal(calls[0].messages[2].toolCallId, 'a');
  assert.equal(calls[0].provider, 'custom');
  assert.equal(calls[0].model, 'slow');
  assert.equal(calls[0].clientIdentity, 'codex');
  assert.equal(calls[0].clientUserAgent, 'Codex Desktop');
  const second = await post('/v1/messages', { model: 'fast', messages: [{ role: 'user', content: 'hi' }] }, key, 'claude-cli/2.1.0 (external, sdk-cli)');
  assert.match(await second.text(), /message_stop/);
  assert.equal(calls[1].clientIdentity, 'claude');
  assert.equal(calls[1].clientUserAgent, 'Claude Desktop');
  assert.equal(calls.length, 2);
});

test('Codex app-server tool declarations precede developer text on Android', async t => {
  const { models, calls } = fixture(t);
  const [channel] = await models.list();
  const { url, key } = await models.connection(channel);
  const result = await fetch(url + '/responses', {
    method: 'POST', headers: { authorization: 'Bearer ' + key },
    body: JSON.stringify({ model: 'fast', input: [
      { type: 'additional_tools', role: 'developer', tools: [
        { type: 'namespace', name: 'files', tools: [
          { type: 'custom', name: 'patch', format: { type: 'text' } },
          { type: 'function', name: 'read', parameters: { type: 'object' } },
        ] },
      ] },
      { type: 'message', role: 'developer', content: [{ type: 'input_text', text: 'brief' }] },
      { type: 'message', role: 'user', content: [{ type: 'input_text', text: 'hi' }] },
    ] }),
  });
  assert.equal(result.status, 200);
  assert.match(await result.text(), /response\.completed/);
  assert.equal(calls[0].system, 'brief');
  assert.equal(calls[0].messages[0].content[0].text, 'hi');
  assert.deepEqual(calls[0].tools.map(tool => tool.name), ['files__read']);
});

test('namespace calls round-trip with their tool identity and call ID', () => {
  const names = new Map();
  const input = [{ type: 'additional_tools', role: 'developer', tools: [
    { type: 'namespace', name: 'fs', tools: [{ type: 'function', name: 'read', parameters: { type: 'object' } }] },
  ] }];
  const { tools } = modelInput({ input }, true, names);
  const completed = [];
  const writer = responses('fast', (event, payload) => {
    if (event === 'response.output_item.done') completed.push(payload.item);
  }, names);
  writer.block({ type: 'tool-call', id: 'abc', name: tools[0].name, arguments: '{}' });
  assert.equal(completed[0].namespace, 'fs');
  assert.equal(completed[0].name, 'read');
  const { messages } = modelInput({ input: [...input, ...completed, { type: 'function_call_output', call_id: 'abc', output: 'ok' }] }, true);
  assert.equal(messages[0].content[0].name, tools[0].name);
  assert.equal(messages[1].toolCallId, 'abc');
});

test('channel selection passes every DSH model into Codex without adopting loopback keys', async t => {
  const root = mkdtempSync(join(tmpdir(), 'dsh-models-'));
  const before = { DSH_HOME: process.env.DSH_HOME, PI_CODING_AGENT_DIR: process.env.PI_CODING_AGENT_DIR };
  process.env.DSH_HOME = root;
  process.env.PI_CODING_AGENT_DIR = join(root, 'pi');
  const { models } = fixture(t);
  const hub = new AgentHub({ dataRoot: root, dshModels: models });
  t.after(async () => {
    await hub.dispose();
    for (const [name, value] of Object.entries(before)) {
      if (value === undefined) delete process.env[name];
      else process.env[name] = value;
    }
    rmSync(root, { recursive: true, force: true });
  });
  const [channel] = (await hub.channels()).channels;
  const result = await hub.useChannel(channel.id, 'codex', true);
  assert.deepEqual(result.channel.uses, ['codex']);
  const store = vendor.fileCodexChannels(join(root, 'backends', 'codex'));
  assert.deepEqual(store.read().channels[0].models, { fast: 'fast', slow: 'slow' });
  const listing = await hub.channels();
  assert.equal(listing.channels.length, 1);
  const { gateway: { host, ...status }, ...rest } = listing;
  assert.equal(host, '127.0.0.1');
  assert.doesNotMatch(JSON.stringify({ ...rest, status }), /127\.0\.0\.1|keyTail/);
  await hub.useChannel(channel.id, 'codex', false);
  assert.equal(store.read().channels.length, 0);
});
