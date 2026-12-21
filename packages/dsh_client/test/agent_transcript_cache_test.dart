import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'agent_transcript_test.dart' show call, result, turnEnd, turnStart, user;

typedef Event = Map<String, Object?>;

Event delta(String text, {String kind = 'text'}) => {
  'type': 'assistant.delta',
  'attemptId': 'live',
  'delta': {'kind': kind, 'text': text},
};

Event message(String text, {bool canonical = true}) => {
  'type': 'assistant.message',
  'attemptId': 'live',
  'seq': 20,
  'time': 20,
  'canonical': canonical,
  'blocks': [
    {'type': 'text', 'text': text},
  ],
};

void main() {
  test('5000 historical turns reuse snapshots on repeated reads and text deltas', () {
    final transcript = AgentTranscript()
      ..reset([
        for (var i = 1; i <= 5000; i++) ...[
          turnStart(i),
          user(i * 2, 'prompt $i', id: 'u$i'),
          {
            ...message('reply $i'),
            'attemptId': 'a$i',
            'seq': i * 2 + 1,
            'turn': i,
            'usage': {'input': 10, 'output': 2},
          },
          turnEnd('completed', i),
        ],
        turnStart(5001),
        delta('a'),
      ]);
    final items = transcript.items;
    final turns = transcript.turns;
    expect(items, hasLength(10001));
    expect(turns, hasLength(5001));
    for (var read = 0; read < 100; read++) {
      expect(identical(transcript.items, items), isTrue);
      expect(identical(transcript.turns, turns), isTrue);
    }
    transcript.apply([delta('b')]);
    final updated = transcript.items;
    expect(identical(updated, items), isFalse);
    expect((updated as LiveChatItems).sharesDurablePrefix(items as LiveChatItems), isTrue);
    expect(updated.durableLength, 10000);
    expect((updated.last as AssistantChatItem).text, 'ab');
    expect((items.last as AssistantChatItem).text, 'a');
    expect(identical(updated.first, items.first), isTrue);
    expect(identical(transcript.turns, turns), isTrue);
    expect(identical(transcript.items, updated), isTrue);

    transcript.apply([
      {
        'type': 'usage',
        'turn': 5001,
        'seq': 10002,
        'usage': {'input': 3, 'output': 1},
      },
    ]);
    final traces = transcript.turns;
    expect(identical(traces, turns), isFalse);
    expect(identical(traces.first, turns.first), isTrue);
    expect(identical(traces.last, turns.last), isFalse);
    expect(traces.last.usage.output, 1);
    expect(turns.last.spans, isEmpty);
    expect(identical(transcript.items, updated), isTrue);
  });

  test('reused mutable event batches are processed after their values change', () {
    final transcript = AgentTranscript()..reset([turnStart()]);
    final event = delta('first');
    final batch = [event];
    transcript.apply(batch);
    final before = transcript.items;
    final turns = transcript.turns;
    (event['delta']! as Event)['text'] = ' second';
    transcript.apply(batch);
    expect((transcript.items.single as AssistantChatItem).text, 'first second');
    expect((before.single as AssistantChatItem).text, 'first');
    expect(identical(transcript.turns, turns), isTrue);

    event
      ..clear()
      ..addAll(message('canonical'));
    transcript.apply(batch);
    final canonical = transcript.items;
    expect((canonical.single as AssistantChatItem).text, 'canonical');
    event['blocks'] = [
      {'type': 'text', 'text': 'replaced'},
    ];
    transcript.apply(batch);
    expect((transcript.items.single as AssistantChatItem).text, 'replaced');
    expect((canonical.single as AssistantChatItem).text, 'canonical');
  });

  test('streamed tools and message or closing usage refresh only changed turns', () {
    final transcript = AgentTranscript()..reset([turnStart()]);
    final empty = transcript.items;
    final initial = transcript.turns;
    transcript.apply([
      {
        'type': 'assistant.delta',
        'delta': {'kind': 'tool-args', 'callId': 'tool', 'name': 'Bash', 'partialJson': '{'},
      },
    ]);
    final streaming = transcript.items;
    expect(empty, isEmpty);
    expect((streaming.single as ToolChatItem).status, ToolStatus.streaming);
    expect(identical(transcript.turns, initial), isTrue);
    transcript.apply([
      call(2, 'tool', 'Bash', {'command': 'echo ok'}),
    ]);
    final called = transcript.turns;
    expect(called.single.spans.single.kind, TraceKind.tool);
    expect(initial.single.spans, isEmpty);
    expect(transcript.items.single.key, streaming.single.key);
    transcript.apply([
      {
        ...message('done'),
        'usage': {'input': 7, 'output': 3},
      },
    ]);
    expect(transcript.turns.single.usage.output, 3);
    expect(called.single.spans, hasLength(1));
    transcript.apply([turnEnd('completed'), turnStart(2)]);
    final previous = transcript.turns;
    transcript.apply([
      {
        ...turnEnd('completed', 2),
        'usage': {'input': 11, 'output': 5},
      },
    ]);
    expect(transcript.turns.last.usage.output, 5);
    expect(identical(transcript.turns.first, previous.first), isTrue);
    final closed = transcript.turns;
    transcript.apply([turnStart(2)]);
    expect(transcript.turns.last.spans, isEmpty);
    expect(transcript.turns.last.end, isNull);
    expect(closed.last.end, isNotNull);
  });

  test('tool output, approvals, results and late results invalidate affected snapshots', () {
    final transcript = AgentTranscript()
      ..reset([
        turnStart(),
        call(2, 'tool', 'Bash', {'command': 'echo ok'}),
      ]);
    final running = transcript.items;
    final open = transcript.turns;
    transcript.apply([
      {'type': 'tool.output', 'callId': 'tool', 'text': 'partial'},
    ]);
    expect((transcript.items.single as ToolChatItem).resultText, 'partial');
    expect((running.single as ToolChatItem).resultText, isEmpty);
    expect(identical(transcript.turns, open), isTrue);
    transcript.apply([
      {
        'type': 'permission.request',
        'request': {'requestId': 'permission', 'callId': 'tool', 'toolName': 'Bash'},
      },
    ]);
    final waiting = transcript.items.single as ToolChatItem;
    expect(waiting.status, ToolStatus.awaitingApproval);
    transcript.apply([
      {'type': 'permission.settled', 'requestId': 'permission', 'outcome': 'rejected'},
    ]);
    expect((transcript.items.single as ToolChatItem).status, ToolStatus.denied);
    expect(waiting.pendingApproval, isNotNull);
    transcript.apply([turnEnd('completed'), turnStart(2)]);
    final completed = transcript.turns;
    final batch = [result(3, 'tool', text: 'denied', error: true)];
    transcript.apply(batch);
    final failed = transcript.turns;
    expect(failed.first.spans.single.failed, isTrue);
    expect(completed.first.spans.single.end, isNull);
    expect(identical(failed.last, completed.last), isTrue);
    expect((transcript.items.single as ToolChatItem).status, ToolStatus.denied);
    batch.single['isError'] = false;
    batch.single['text'] = 'finished';
    transcript.apply(batch);
    expect(transcript.turns.first.spans.single.failed, isFalse);
    expect((transcript.items.single as ToolChatItem).resultText, 'finished');
    expect((transcript.items.single as ToolChatItem).status, ToolStatus.succeeded);
    expect(identical(transcript.turns, failed), isFalse);
  });

  test('reset replays changed history even with the same list and row keys', () {
    final history = [turnStart(), user(1, 'old'), message('old answer'), turnEnd('completed')];
    final transcript = AgentTranscript()..reset(history);
    final items = transcript.items;
    final turns = transcript.turns;
    history[1]['text'] = 'edited';
    history.insert(2, call(2, 'historical', 'Read', {'file_path': 'example.txt'}));
    transcript.reset(history);
    expect((transcript.items.first as UserChatItem).text, 'edited');
    expect(transcript.items, hasLength(3));
    expect(transcript.turns.single.spans.single.toolName, 'read');
    expect((items.first as UserChatItem).text, 'old');
    expect(turns.single.spans, isEmpty);
    transcript.apply([
      {'type': 'session.reset'},
    ]);
    expect(transcript.items, isEmpty);
    expect(transcript.turns, isEmpty);
    final empty = transcript.items;
    transcript.apply([delta('new')]);
    expect((transcript.items.single as AssistantChatItem).text, 'new');
    expect(empty, isEmpty);
    transcript.reset([]);
    expect(transcript.items, isEmpty);
    expect(transcript.turns, isEmpty);
  });

  test('side state stays live without rebuilding chat snapshots', () {
    final transcript = AgentTranscript()..reset([turnStart(), delta('visible')]);
    final items = transcript.items;
    final turns = transcript.turns;
    transcript.apply([
      {'type': 'compaction.start', 'trigger': 'manual'},
      {'type': 'task.start', 'taskId': 'task', 'description': 'work'},
      {
        'type': 'agent.message',
        'message': {'messageId': 'relay', 'text': 'hello', 'state': 'issued'},
      },
      {'type': 'subagent.start', 'agentId': 'agent', 'parentCallId': 'lane'},
    ]);
    final compaction = transcript.compactions.single;
    final task = transcript.tasks.single;
    final relay = transcript.relays.single;
    final lane = transcript.lanes['lane']!;
    final childItems = lane.transcript.items;
    transcript.apply([
      {'type': 'compaction.end', 'postTokens': 10, 'summary': 'summary'},
      user(5, 'updated summary', source: 'compaction'),
      {'type': 'task.output', 'taskId': 'task', 'text': 'progress'},
      {
        'type': 'agent.message',
        'message': {'messageId': 'relay', 'state': 'delivered'},
      },
      {'type': 'subagent.progress', 'agentId': 'agent', 'summary': 'working'},
      {...delta('child'), 'parentCallId': 'lane'},
      user(6, 'private input', source: 'injected'),
    ]);
    expect((compaction.done, compaction.summary, transcript.contextUsed), (true, 'updated summary', 10));
    expect(task.output, 'progress');
    expect(relay.state, 'delivered');
    expect(lane.summary, 'working');
    expect(childItems, isEmpty);
    expect((lane.transcript.items.single as AssistantChatItem).text, 'child');
    expect(identical(transcript.items, items), isTrue);
    expect(identical(transcript.turns, turns), isTrue);
  });

  test('row replacement, removal and turn bounds survive warm caches', () {
    final transcript = AgentTranscript()..reset([turnStart()]);
    final initial = transcript.turns;
    transcript.apply([user(1, 'opening')]);
    expect(transcript.turns.single.startSeq, greaterThan(initial.single.startSeq));
    transcript.apply([delta('draft'), delta('thinking', kind: 'reasoning')]);
    final draft = transcript.items;
    final key = draft.last.key;
    transcript.apply([message('committed')]);
    expect(transcript.items.last.key, key);
    expect((draft.last as AssistantChatItem).reasoning, 'thinking');
    final committed = transcript.items;
    transcript.apply([message('fallback', canonical: false)]);
    expect((transcript.items.last as AssistantChatItem).text, 'committed');
    expect((committed.last as AssistantChatItem).streaming, isFalse);
    transcript.apply([
      {...delta('discard'), 'attemptId': 'discard'},
    ]);
    final withDiscard = transcript.items;
    transcript.apply([
      {'type': 'assistant.attempt.end', 'attemptId': 'discard', 'outcome': 'failed'},
    ]);
    expect(transcript.items, hasLength(2));
    expect(withDiscard, hasLength(3));
    transcript.apply([call(3, 'hidden', 'Bash', {})]);
    final withTool = transcript.items;
    transcript.apply([call(3, 'hidden', 'TaskUpdate', {})]);
    expect(transcript.items, hasLength(2));
    expect(withTool, hasLength(3));
    transcript.apply([
      {'type': 'notice', 'level': 'warning', 'key': 'retry', 'text': 'first'},
    ]);
    final notices = transcript.items;
    transcript.apply([
      {'type': 'notice', 'level': 'warning', 'key': 'retry', 'text': 'second'},
    ]);
    expect((transcript.items.last as NoticeChatItem).text, 'second');
    expect((notices.last as NoticeChatItem).text, 'first');
    transcript.apply([
      {...delta('unfinished'), 'attemptId': 'unfinished'},
    ]);
    final openItems = transcript.items;
    final openTurns = transcript.turns;
    transcript.apply([turnEnd('interrupted')]);
    expect(transcript.turns.single.endReason?.kind, 'interrupted');
    expect(openTurns.single.end, isNull);
    expect((openItems.whereType<AssistantChatItem>().last).streaming, isTrue);
    expect((transcript.items.whereType<AssistantChatItem>().last).interrupted, isTrue);
    expect(identical(transcript.items, transcript.items), isTrue);
    expect(identical(transcript.turns, transcript.turns), isTrue);
  });
}
