import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hosts_state.dart';
import 'unified_conversation.dart';
export 'unified_conversation.dart';

class UnifiedConversationState {
  const UnifiedConversationState({this.active, this.loaded = false, this.switching = false, this.error});
  final UnifiedConversation? active;
  final bool loaded;
  final bool switching;
  final String? error;
}

/// Container persistence is separate from disposable native transcript caches.
class UnifiedConversationStore extends Notifier<UnifiedConversationState> {
  Map<String, UnifiedConversation> _records = {};
  late Completer<void> _ready;
  String _key = '';
  int _generation = 0;
  Future<void> _writing = Future.value();
  Timer? _pendingSave;
  Future<void> get ready => _ready.future;

  @override
  UnifiedConversationState build() {
    final host = ref.watch(activeHostProvider);
    _key = 'unified_conversations.v1.${host.kind.name}.${host.id}';
    _records = {};
    _ready = Completer<void>();
    ref.onDispose(_cancelPendingSave);
    final generation = ++_generation;
    unawaited(_load(_key, generation, _ready));
    return const UnifiedConversationState();
  }

  Future<void> _load(String key, int generation, Completer<void> ready) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      final data = raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
      final records = <String, UnifiedConversation>{};
      for (final value in data?['records'] as List? ?? const []) {
        final conversation = UnifiedConversation.fromJson(value as Map<String, dynamic>);
        records[conversation.id] = conversation;
      }
      if (!ref.mounted || generation != _generation) return;
      _records = records;
      state = UnifiedConversationState(loaded: true, active: records[data?['active']]);
    } catch (error) {
      if (ref.mounted && generation == _generation) {
        state = UnifiedConversationState(loaded: true, error: 'conversation/restore-failed: $error');
      }
    } finally {
      ready.complete();
    }
  }

  UnifiedConversation fresh({String engine = 'dsh'}) =>
      UnifiedConversation(id: 'uc-${DateTime.now().microsecondsSinceEpoch}', engine: engine);

  void _cancelPendingSave() {
    _pendingSave?.cancel();
    _pendingSave = null;
  }

  Future<void> _persist(String key, String active, Map<String, UnifiedConversation> records) {
    final write = _writing.then((_) async {
      final raw = jsonEncode({'active': active, 'records': records.values.map((v) => v.toJson()).toList()});
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setString(key, raw)) throw StateError('conversation/save-failed');
    });
    // The caller reports each failure; later writes can still retry.
    _writing = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  Future<void> put(UnifiedConversation conversation) async {
    final generation = _generation;
    final key = _key;
    await ready;
    if (!ref.mounted || generation != _generation) throw StateError('conversation/host-changed');
    if (state.error?.startsWith('conversation/restore-failed') == true) throw StateError(state.error!);
    final records = {..._records, conversation.id: conversation};
    // This snapshot includes the selection. A delayed write must not replace it.
    _cancelPendingSave();
    try {
      await _persist(key, conversation.id, records);
      if (!ref.mounted || generation != _generation) throw StateError('conversation/host-changed');
      _records = records;
      state = UnifiedConversationState(loaded: true, active: conversation, switching: state.switching);
    } catch (error) {
      if (ref.mounted && generation == _generation) report(error);
      rethrow;
    }
  }

  /// Publish immediately, coalescing consecutive selections before encoding
  /// the whole shared transcript.
  Future<void> putDeferred(UnifiedConversation conversation) async {
    final generation = _generation;
    final key = _key;
    await ready;
    if (!ref.mounted || generation != _generation) throw StateError('conversation/host-changed');
    if (state.error?.startsWith('conversation/restore-failed') == true) throw StateError(state.error!);
    final records = {..._records, conversation.id: conversation};
    _records = records;
    state = UnifiedConversationState(loaded: true, active: conversation, switching: state.switching);
    _cancelPendingSave();
    _pendingSave = Timer(Duration.zero, () async {
      _pendingSave = null;
      try {
        await _persist(key, conversation.id, records);
      } catch (error) {
        if (ref.mounted && generation == _generation) report(error);
      }
    });
  }

  void report(Object error) => state = UnifiedConversationState(
    loaded: state.loaded,
    active: state.active,
    switching: state.switching,
    error: '$error',
  );
  void switching(bool value) => state = UnifiedConversationState(
    loaded: state.loaded,
    active: state.active,
    switching: value,
    error: state.error,
  );

  Future<void> activate(String engine, ConversationSession? session, {bool newChat = false}) async {
    await ready;
    final existing = session == null
        ? null
        : _records.values.where((v) => v.sessions[engine]?.id == session.id).firstOrNull;
    final next = newChat ? fresh(engine: engine) : existing ?? fresh(engine: engine);
    await putDeferred(next.copyWith(engine: engine, sessions: {...next.sessions, engine: ?session}));
  }

  Future<void> bind(String engine, ConversationSession session) async {
    await ready;
    final current = state.active ?? fresh(engine: engine);
    if (current.sessions[engine]?.id == session.id) return;
    await put(current.copyWith(sessions: {...current.sessions, engine: session}));
  }

  Future<ConversationDelivery> prepare(String engine, String text, {String? requestId}) async {
    await ready;
    final current = state.active;
    if (current == null || current.messages.isEmpty) return ConversationDelivery(text: text);
    final deliveryKey = requestId == null ? null : '$engine/$requestId';
    final previous = current.deliveries[deliveryKey];
    if (previous != null) return ConversationDelivery(text: previous);
    final body = current.withContext(engine, text);
    if (body == text) return ConversationDelivery(text: text);
    final before = current.seen[engine] ?? 0;
    final after = current.messages.length;
    // Persist before dispatch: a crash after dispatch must not inject twice.
    await put(
      current.copyWith(seen: {...current.seen, engine: after}, deliveries: {...current.deliveries, ?deliveryKey: body}),
    );
    return ConversationDelivery(
      text: body,
      rollback: () async {
        final now = state.active;
        if (now?.id == current.id && now!.seen[engine] == after) {
          final deliveries = {...now.deliveries}..remove(deliveryKey);
          await put(now.copyWith(seen: {...now.seen, engine: before}, deliveries: deliveries));
        }
      },
    );
  }
}

class ConversationDelivery {
  const ConversationDelivery({required this.text, this.rollback});
  final String text;
  final Future<void> Function()? rollback;
}

final unifiedConversationProvider = NotifierProvider<UnifiedConversationStore, UnifiedConversationState>(
  UnifiedConversationStore.new,
);
