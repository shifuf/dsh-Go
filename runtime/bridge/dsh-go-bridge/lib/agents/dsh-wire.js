import { randomUUID } from 'node:crypto';
import { agentInput } from '../companion/auxiliary.js';

function text(content) {
  if (typeof content === 'string') return content;
  return content.map(part => {
    if (typeof part.text !== 'string') throw new Error('Expected text input');
    return part.text;
  }).join('');
}

// DSH has a flat tool list. Keep the reverse mapping local to this request.
function functionName(tool) {
  return tool.namespace ? tool.namespace + '__' + tool.name : tool.name;
}

function addTools(declarations, tools, names, namespace) {
  for (const tool of declarations) {
    if (tool.type === 'namespace') addTools(tool.tools, tools, names, tool.name);
    if (tool.type !== 'function') continue;
    const identity = namespace ? { namespace, name: tool.name } : { name: tool.name };
    const name = functionName(identity);
    names.set(name, identity);
    tools.set(name, { name, description: tool.description, input_schema: tool.parameters });
  }
}

export function modelInput(body, codex, names = new Map()) {
  if (!codex) return agentInput({ ...body, tools: body.tools ?? [], system: text(body.system ?? '') });
  const tools = new Map();
  addTools(body.tools ?? [], tools, names);
  const system = [body.instructions];
  const messages = [];
  for (const item of body.input) {
    if (item.type === 'reasoning') continue;
    if (item.type === 'additional_tools') {
      addTools(item.tools, tools, names);
      continue;
    }
    if (item.type === 'function_call') {
      messages.push({ role: 'assistant', content: [{ type: 'tool_use', id: item.call_id, name: functionName(item), input: JSON.parse(item.arguments) }] });
    } else if (item.type === 'function_call_output') {
      messages.push({ role: 'user', content: [{ type: 'tool_result', tool_use_id: item.call_id, content: text(item.output) }] });
    } else if (item.role === 'developer' || item.role === 'system') system.push(text(item.content));
    else if (item.role === 'assistant' || item.role === 'user') messages.push({ role: item.role, content: text(item.content) });
    else throw new Error('Unsupported Responses input');
  }
  return agentInput({ system: system.filter(Boolean).join('\n\n'), messages, tools: [...tools.values()] });
}

export function responses(model, send, names) {
  let sequence = 0;
  const response = { id: 'resp_' + randomUUID(), object: 'response', model, created_at: Math.floor(Date.now() / 1000), output: [] };
  const emit = (type, data) => send(type, { type, sequence_number: sequence++, ...data });
  emit('response.created', { response: { ...response, status: 'in_progress' } });
  return {
    block(block) {
      const output_index = response.output.length;
      const id = randomUUID();
      const fields = { output_index, item_id: id };
      const call = block.type === 'tool-call';
      const item = call ? { id, type: 'function_call', call_id: block.id, ...(names.get(block.name) ?? { name: block.name }), arguments: '' }
        : { id, type: 'message', role: 'assistant', content: [] };
      emit('response.output_item.added', { output_index, item: { ...item, status: 'in_progress' } });
      if (call) {
        item.arguments = block.arguments;
        emit('response.function_call_arguments.delta', { ...fields, delta: block.arguments });
        emit('response.function_call_arguments.done', { ...fields, arguments: block.arguments });
      } else {
        const part = { type: 'output_text', text: '', annotations: [] };
        const position = { ...fields, content_index: 0 };
        emit('response.content_part.added', { ...position, part });
        part.text = block.text;
        emit('response.output_text.delta', { ...position, delta: block.text });
        emit('response.output_text.done', { ...position, text: block.text });
        emit('response.content_part.done', { ...position, part });
        item.content.push(part);
      }
      item.status = 'completed';
      response.output.push(item);
      emit('response.output_item.done', { output_index, item });
    },
    finish(usage, reason) {
      const status = reason === 'max-tokens' ? 'incomplete' : 'completed';
      emit('response.' + status, { response: { ...response, status, usage: { ...usage, total_tokens: usage.input_tokens + usage.output_tokens } } });
    },
    fail(message) { emit('response.failed', { response: { ...response, status: 'failed', error: { code: 'server_error', message } } }); },
  };
}

export function anthropic(model, send) {
  const emit = (type, data) => send(type, { type, ...data });
  let index = 0;
  emit('message_start', { message: { id: 'msg_' + randomUUID(), type: 'message', role: 'assistant', model, content: [],
    stop_reason: null, stop_sequence: null, usage: { input_tokens: 0, output_tokens: 0 } } });
  return {
    block(block) {
      const tool = block.type === 'tool-call';
      const content_block = tool ? { type: 'tool_use', id: block.id, name: block.name, input: {} } : { type: 'text', text: '' };
      emit('content_block_start', { index, content_block });
      const delta = tool ? { type: 'input_json_delta', partial_json: block.arguments } : { type: 'text_delta', text: block.text };
      emit('content_block_delta', { index, delta });
      emit('content_block_stop', { index: index++ });
    },
    finish(usage, reason) {
      const stop_reason = reason === 'tool-calls' ? 'tool_use' : reason === 'max-tokens' ? 'max_tokens' : 'end_turn';
      emit('message_delta', { delta: { stop_reason, stop_sequence: null }, usage });
      emit('message_stop', {});
    },
    fail(message) { emit('error', { type: 'api_error', message }); },
  };
}
