import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'agent_backend_state.dart' show AgentChatController, agentChatProvider;
import 'chat_state.dart';
import 'hosts_state.dart';
import 'sessions_state.dart';
import 'unified_conversation_state.dart';

final conversationEngineSwitchProvider = Provider<Future<bool> Function(String?, String)>(
  (ref) =>
      (backend, source) => switchConversationEngine(ref, backend, source: source),
);

/// Only commits a new engine after the old native round is confirmed idle.
Future<bool> switchConversationEngine(Ref ref, String? backend, {required String source}) async {
  final store = ref.read(unifiedConversationProvider.notifier);
  final agentController = source == 'dsh' ? null : ref.read(agentChatProvider.notifier);
  if (ref.read(unifiedConversationProvider).switching) return false;
  store.switching(true);
  final host = ref.read(activeHostProvider);
  var valid = true;
  bool owned() => valid && ref.mounted && ref.read(activeHostProvider) == host;
  try {
    return await _switchConversation(ref, store, host, source, backend, agentController, owned).timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        valid = false;
        throw StateError('conversation/switch-timeout');
      },
    );
  } catch (error) {
    if (owned()) store.report(error);
    if (owned() && source != 'dsh') {
      try {
        await ref.read(agentChatProvider.notifier).resumeAfterEngineSwitch();
      } catch (resumeError) {
        store.report(StateError('$error; conversation/resume-unconfirmed: $resumeError'));
      }
    }
    return false;
  } finally {
    if (ref.mounted && ref.read(activeHostProvider) == host) store.switching(false);
  }
}

Future<bool> _switchConversation(
  Ref ref,
  UnifiedConversationStore store,
  HostRef host,
  String source,
  String? backend,
  AgentChatController? agentController,
  bool Function() owned,
) async {
  await store.ready;
  if (!owned()) return false;
  final target = backend ?? 'dsh';
  if (source == target) return true;
  var conversation = ref.read(unifiedConversationProvider).active ?? store.fresh(engine: source);
  if (source == 'dsh') {
    final id = ref.read(currentSessionProvider);
    if (id != null) {
      final controller = ref.read(chatProvider(id).notifier);
      if (!await controller.pauseForEngineSwitch()) throw StateError('conversation/pause-failed');
      await controller.readConversationHistory();
      if (!owned()) return false;
      final view = ref.read(chatProvider(id));
      conversation = conversation
          .copyWith(
            sessions: {
              ...conversation.sessions,
              source: ConversationSession(id, title: view.title ?? ''),
            },
          )
          .capture(source, id, view.items);
    }
  } else {
    final controller = agentController!;
    await controller.pauseForEngineSwitch();
    if (!owned()) return false;
    final view = ref.read(agentChatProvider);
    final id = view.sessionId;
    if (id != null) {
      conversation = conversation
          .copyWith(
            sessions: {
              ...conversation.sessions,
              source: ConversationSession(id, cwd: view.cwd ?? '', title: view.title ?? ''),
            },
          )
          .capture(source, id, view.items);
    }
  }
  if (!owned()) return false;
  await store.putDeferred(conversation.copyWith(engine: target));
  if (!owned()) return false;
  if (source != 'dsh') agentController?.retireAfterEngineSwitch();
  return true;
}
