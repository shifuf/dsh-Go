// Shared context is incremental per backend and never nests model-only notes.
import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/state/app_notes.dart';
import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/conversation_switch.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/unified_conversation_state.dart';
import 'package:dsh_app/ui/chat/agent_chat_list.dart';
import 'package:dsh_app/ui/chat/unified_history.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart' show testApp, usePhoneView;

class _Host extends ActiveHostController {
  @override
  HostRef build() => const HostRef.ssh('one');
  void move(HostRef host) => state = host;
}

class _CodexChoice extends AgentBackendChoiceController {
  @override
  String? build() => 'codex';
}

UserChatItem user(int seq, String text) =>
    UserChatItem(seq: seq, time: DateTime(2026), text: text, images: const [], files: const []);
AssistantChatItem reply(String id, String text) => AssistantChatItem(id: id, text: text, reasoning: '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  ProviderContainer container() => ProviderContainer(overrides: [activeHostProvider.overrideWith(_Host.new)]);

  test('round trip keeps all text, strips notes and includes intervening engine messages', () {
    final long = List.filled(15000, 'x').join();
    var c = const UnifiedConversation(id: 'same').capture('dsh', 'd1', [user(1, long), reply('a1', 'dsh answer')]);
    final first = c.withContext('codex', 'continue');
    expect(first, contains(long));
    expect(withoutAppNotes(first), 'continue');
    c = c.copyWith(seen: {'codex': c.messages.length}).capture('codex', 'c1', [
      user(1, first),
      reply('a1', 'codex answer'),
    ]);
    expect(c.messages.where((m) => m.role == 'user').last.text, 'continue');
    final toClaude = c.withContext('claude', 'next');
    expect(toClaude, contains('codex answer'));
    c = c.capture('claude', 'cl1', [user(1, toClaude), reply('a1', 'claude answer')]);
    final back = c.withContext('codex', 'return');
    expect(back, contains('claude answer'));
    expect(back, isNot(contains(long)));
    expect(back, isNot(contains('codex answer')));
    expect(RegExp('<dsh-note>').allMatches(back), hasLength(1));
    final shown = c.displayItems('codex', 'c1', [
      user(1, first),
      reply('a1', 'codex answer'),
      reply('a2', 'new answer'),
    ]);
    expect(shown.whereType<UserChatItem>().map((m) => m.text), [long, 'continue', 'next']);
    expect(shown.whereType<AssistantChatItem>().last.text, 'new answer');
  });

  test('frozen history preserves attachment descriptors and structured tool state', () {
    final item = UserChatItem(
      seq: 1,
      time: DateTime(2026),
      text: 'look at this',
      images: const [
        ImageAttachment(attachmentId: 'image-1', mediaType: 'image/png', bytes: 2048, name: 'diagram.png'),
      ],
      files: const [FileAttachment(attachmentId: 'file-1', name: 'notes.txt', bytes: 16)],
    );
    final conversation = const UnifiedConversation(id: 'attachments').capture('dsh', 'd1', [
      item,
      const ToolChatItem(
        callId: 'tool-1',
        name: 'Read',
        arguments: '{"file_path":"notes.txt"}',
        status: ToolStatus.succeeded,
        resultParts: [TextPart('file contents')],
      ),
    ]);
    final restored = UnifiedConversation.fromJson(
      jsonDecode(jsonEncode(conversation.toJson())) as Map<String, dynamic>,
    );
    final shown = restored.frozenItems();

    expect((shown.first as UserChatItem).text, contains('image attachment: diagram.png'));
    expect((shown.first as UserChatItem).text, contains('file attachment: notes.txt'));
    final tool = shown.last as ToolChatItem;
    expect(tool.name, 'Read');
    expect(tool.status, ToolStatus.succeeded);
    expect(tool.arguments, '{"file_path":"notes.txt"}');
    expect(tool.resultText, 'file contents');
    expect(restored.withContext('claude', 'continue'), contains('image/png'));
  });

  test('initialization, host isolation, mappings and active engine survive restart', () async {
    final c = container();
    final store = c.read(unifiedConversationProvider.notifier);
    final record = const UnifiedConversation(
      id: 'one',
      engine: 'codex',
      sessions: {
        'dsh': ConversationSession('native-dsh'),
        'codex': ConversationSession('native-codex', cwd: '/work'),
      },
    ).capture('dsh', 'native-dsh', [user(1, 'kept')]);
    await store.put(record);
    (c.read(activeHostProvider.notifier) as _Host).move(const HostRef.ssh('two'));
    c.read(unifiedConversationProvider);
    await store.ready;
    expect(c.read(unifiedConversationProvider).active, isNull);
    await store.put(const UnifiedConversation(id: 'two', engine: 'claude'));
    (c.read(activeHostProvider.notifier) as _Host).move(const HostRef.ssh('one'));
    c.read(unifiedConversationProvider);
    await store.ready;
    expect(c.read(unifiedConversationProvider).active!.sessions['codex']!.id, 'native-codex');
    c.dispose();
    final restarted = container();
    addTearDown(restarted.dispose);
    final restored = restarted.read(unifiedConversationProvider.notifier);
    await restored.ready;
    expect(restarted.read(unifiedConversationProvider).active!.messages.single.text, 'kept');
    expect(restarted.read(unifiedConversationProvider).active!.engine, 'codex');
  });

  test('a deferred selection cannot overwrite a newer saved conversation', () async {
    final c = container();
    addTearDown(c.dispose);
    final store = c.read(unifiedConversationProvider.notifier);
    await store.putDeferred(const UnifiedConversation(id: 'selected'));
    await store.put(const UnifiedConversation(id: 'saved', engine: 'codex'));
    await Future<void>.delayed(Duration.zero);

    final restarted = container();
    addTearDown(restarted.dispose);
    await restarted.read(unifiedConversationProvider.notifier).ready;
    expect(restarted.read(unifiedConversationProvider).active?.id, 'saved');
  });

  testWidgets('switching frozen histories remounts the agent sliver list', (tester) async {
    usePhoneView(tester);
    final c = container();
    addTearDown(c.dispose);
    final store = c.read(unifiedConversationProvider.notifier);
    UserChatItem prompt(String text) =>
        UserChatItem(seq: 1, time: DateTime(2026), text: text, images: const [], files: const []);
    await store.put(const UnifiedConversation(id: 'first').capture('dsh', 'first-session', [prompt('first history')]));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: testApp(const Scaffold(body: UnifiedHistory(top: 0, bottom: 0))),
      ),
    );
    await tester.pump();
    expect(find.text('first history'), findsOneWidget);
    expect((tester.widget<AgentChatList>(find.byType(AgentChatList)).key as ValueKey).value, 'first');

    await store.put(
      const UnifiedConversation(id: 'second').capture('dsh', 'second-session', [prompt('second history')]),
    );
    await tester.pump();
    expect(find.text('second history'), findsOneWidget);
    expect((tester.widget<AgentChatList>(find.byType(AgentChatList)).key as ValueKey).value, 'second');
    expect(tester.takeException(), isNull);
  });

  test('context reservation rolls back definite refusal and survives unknown delivery', () async {
    final c = container();
    final store = c.read(unifiedConversationProvider.notifier);
    await store.put(const UnifiedConversation(id: 'test').capture('dsh', 'd1', [user(1, 'all context')]));
    final attempt = await store.prepare('codex', 'go');
    expect(attempt.text, contains('all context'));
    await attempt.rollback!();
    final retry = await store.prepare('codex', 'go');
    expect(retry.text, contains('all context'));
    expect((await store.prepare('codex', 'another')).text, 'another');
    c.dispose();
    final restarted = container();
    addTearDown(restarted.dispose);
    expect(
      (await restarted.read(unifiedConversationProvider.notifier).prepare('codex', 'unknown was sent')).text,
      'unknown was sent',
    );
  });

  test('same request id retains exact injected payload after unknown delivery', () async {
    final c = container();
    addTearDown(c.dispose);
    final store = c.read(unifiedConversationProvider.notifier);
    await store.put(const UnifiedConversation(id: 'retry').capture('claude', 'cl', [reply('a', 'context')]));
    final first = await store.prepare('dsh', 'continue', requestId: 'stable-request');
    final retry = await store.prepare('dsh', 'continue', requestId: 'stable-request');
    expect(retry.text, first.text);
    expect((await store.prepare('dsh', 'different', requestId: 'another-request')).text, 'different');
  });

  test('native host selection restores containers without clearing the target', () async {
    final c = container();
    addTearDown(c.dispose);
    final store = c.read(unifiedConversationProvider.notifier);
    c.read(currentSessionProvider);
    await store.put(const UnifiedConversation(id: 'first-host', sessions: {'dsh': ConversationSession('d-one')}));
    final host = c.read(activeHostProvider.notifier) as _Host;
    host.move(const HostRef.ssh('two'));
    c.read(currentSessionProvider.notifier).select(null);
    await store.ready;
    await c.pump();
    expect(c.read(unifiedConversationProvider).active, isNull);
    await store.put(const UnifiedConversation(id: 'second-host', engine: 'codex'));
    host.move(const HostRef.ssh('one'));
    c.read(currentSessionProvider.notifier).select(null);
    await store.ready;
    await c.pump();
    expect(c.read(unifiedConversationProvider).active!.id, 'first-host');
    expect(c.read(currentSessionProvider), 'd-one');
  });

  test('choosing a DSH history row shows DSH while agent pause settles and keeps that selection', () async {
    final paused = Completer<bool>();
    final c = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        agentBackendChoiceProvider.overrideWith(_CodexChoice.new),
        activeAgentBackendProvider.overrideWith((ref) => ref.watch(agentBackendChoiceProvider)),
        conversationEngineSwitchProvider.overrideWith(
          (ref) =>
              (_, _) => paused.future,
        ),
      ],
    );
    addTearDown(c.dispose);
    final store = c.read(unifiedConversationProvider.notifier);
    await store.ready;
    await store.put(
      const UnifiedConversation(
        id: 'shared',
        engine: 'codex',
        sessions: {'dsh': ConversationSession('dsh-native'), 'codex': ConversationSession('codex-native')},
      ),
    );
    expect(c.read(activeAgentBackendProvider), 'codex');

    c.read(currentSessionProvider.notifier).select('another-dsh');
    expect(c.read(currentSessionProvider), 'another-dsh');
    expect(c.read(activeAgentBackendProvider), isNull);
    paused.complete(true);
    for (var i = 0; i < 20 && c.read(unifiedConversationProvider).active?.sessions['dsh']?.id != 'another-dsh'; i++) {
      await Future<void>.delayed(Duration.zero);
    }

    expect(c.read(activeAgentBackendProvider), isNull);
    expect(c.read(currentSessionProvider), 'another-dsh');
    expect(c.read(unifiedConversationProvider).active!.sessions['dsh']!.id, 'another-dsh');
  });

  test('a thrown engine switch restores the choice and reports failure', () async {
    final c = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_Host.new),
        agentBackendChoiceProvider.overrideWith(_CodexChoice.new),
        conversationEngineSwitchProvider.overrideWith(
          (ref) =>
              (_, _) async => throw StateError('conversation/switch-failed'),
        ),
      ],
    );
    addTearDown(c.dispose);

    final switched = await c.read(agentBackendChoiceProvider.notifier).selectWithResult(null);

    expect(switched, isFalse);
    expect(c.read(agentBackendChoiceProvider), 'codex');
    expect(c.read(unifiedConversationProvider).error, contains('conversation/switch-failed'));
  });

  test('frozen display rows keep identity through native stream updates', () {
    final c = const UnifiedConversation(id: 'long')
        .capture('claude', 'cl', [for (var i = 0; i < 1000; i++) reply('$i', 'history $i')]);
    final first = c.displayItems('dsh', 'd1', [reply('draft', 'a')]) as ConversationDisplayItems;
    final next = c.displayItems('dsh', 'd1', [reply('draft', 'ab')]) as ConversationDisplayItems;
    expect(identical(first.prefix, next.prefix), isTrue);
    expect(identical(first[999], next[999]), isTrue);
    expect((first.last as AssistantChatItem).text, 'a');
    expect((next.last as AssistantChatItem).text, 'ab');
    expect(next.length, 1001);
  });

  test('corrupt persistence reports failure and refuses to overwrite history', () async {
    SharedPreferences.setMockInitialValues({'unified_conversations.v1.ssh.one': 'broken json'});
    final c = container();
    addTearDown(c.dispose);
    final store = c.read(unifiedConversationProvider.notifier);
    await store.ready;
    expect(c.read(unifiedConversationProvider).error, contains('conversation/restore-failed'));
    await expectLater(store.put(const UnifiedConversation(id: 'lost')), throwsStateError);
    expect((await SharedPreferences.getInstance()).getString('unified_conversations.v1.ssh.one'), 'broken json');
  });
}
