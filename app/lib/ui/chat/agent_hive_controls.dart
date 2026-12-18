import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/agent_hive_state.dart';
import '../theme/app_icons.dart';

const hiveModelLabel = 'GPT-6.1 Sol Jihe · 自建 -国内服务器';

/// The Hive model is fixed for every lane; this control deliberately has no picker.
class HiveModelPill extends StatelessWidget {
  const HiveModelPill({super.key});

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: 36, maxWidth: 230),
    padding: const EdgeInsets.symmetric(horizontal: 12),
    decoration: ShapeDecoration(
      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.06),
      shape: const StadiumBorder(),
    ),
    alignment: Alignment.center,
    child: Text(
      hiveModelLabel,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.labelMedium,
    ),
  );
}

class ConversationAgentPill extends ConsumerWidget {
  const ConversationAgentPill({super.key, required this.sessionId, required this.onSelected, this.enabled = true});

  final String sessionId;
  final ValueChanged<ConversationAgent> onSelected;
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(conversationAgentProvider(sessionId));
    return PopupMenuButton<ConversationAgent>(
      enabled: enabled,
      tooltip: '切换当前 Agent',
      initialValue: selected,
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final agent in ConversationAgent.values)
          PopupMenuItem(value: agent, child: Text(agent.label)),
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: 36, maxWidth: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: ShapeDecoration(
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.06),
          shape: const StadiumBorder(),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(AppIcons.configure, size: 16, color: Theme.of(context).colorScheme.onSurface),
            const SizedBox(width: 5),
            Flexible(child: Text(selected.label, maxLines: 1, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 3),
            const Icon(Icons.arrow_drop_down, size: 18),
          ],
        ),
      ),
    );
  }
}
