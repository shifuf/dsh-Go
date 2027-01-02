import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/unified_conversation_state.dart';
import 'agent_chat_list.dart';

/// A target without a native session still shows the shared conversation.
class UnifiedHistory extends ConsumerWidget {
  const UnifiedHistory({super.key, required this.top, required this.bottom});
  final double top;
  final double bottom;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conversation = ref.watch(unifiedConversationProvider.select((s) => s.active));
    return AgentChatList(
      key: ValueKey(conversation?.id),
      items: conversation?.displayItems('dsh', null, const []) ?? const [],
      turns: const [],
      running: false,
      readOnly: true,
      topPadding: top,
      bottomPadding: bottom,
    );
  }
}

class ConversationError extends ConsumerWidget {
  const ConversationError({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final error = ref.watch(unifiedConversationProvider.select((s) => s.error));
    if (error == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
    );
  }
}
