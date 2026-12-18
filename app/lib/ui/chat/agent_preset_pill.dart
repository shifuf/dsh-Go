import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/features_state.dart';
import '../common/app_sheet.dart';
import '../common/list_page_row.dart';
import '../common/sheet_title_bar.dart';
import '../features/feature_format.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'composer.dart';
import 'new_chat_options.dart' show defaultPreset, newChatPresets;

class ComposerAgentPresetPill extends ConsumerWidget {
  const ComposerAgentPresetPill({super.key, required this.selected, required this.onSelected, this.enabled = true});

  final String? selected;
  final ValueChanged<String> onSelected;
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final presets = newChatPresets(ref.watch(agentPresetsProvider).value);
    final fallback = defaultPreset(presets);
    if (fallback == null) return const SizedBox.shrink();
    AgentPresetInfo current = fallback;
    for (final preset in presets) {
      if (preset.id == selected && preset.broken == null) current = preset;
    }
    final name = agentPresetName(current);
    final label = name.length > 10 ? "${name.substring(0, 9)}…" : name;
    return Semantics(
      button: true,
      label: "${appL10n.featuresAgentPresets}: $name",
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey('composer-agent-preset'),
        borderRadius: AppShape.radiusLg,
        onTap: enabled
            ? () async {
                Composer.prepareFooterAction(context);
                final pick = await showAppSheet<String>(
                  context,
                  isScrollControlled: true,
                  builder: (sheet) => _AgentPresetSheet(presets: presets, selected: current.id),
                );
                if (pick != null && context.mounted && pick != selected) onSelected(pick);
              }
            : null,
        child: Container(
          constraints: const BoxConstraints(minHeight: 36, maxWidth: 136),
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
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AgentPresetSheet extends StatelessWidget {
  const _AgentPresetSheet({required this.presets, required this.selected});

  final List<AgentPresetInfo> presets;
  final String selected;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetTitleBar(context.l10n.viewNewChatPresetTitle),
          SheetGroup(
            margin: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12),
            children: [
              for (final preset in presets)
                ListPageRow(
                  icon: switch (preset.id) {
                    'standard' => AppIcons.presetStandard,
                    'minimal' => AppIcons.presetMinimal,
                    'ptc' => AppIcons.presetPtc,
                    'cordis' => AppIcons.presetCordis,
                    _ => AppIcons.configure,
                  },
                  title: agentPresetName(preset),
                  subtitle: preset.broken == null
                      ? agentPresetDescription(preset)
                      : context.l10n.viewNewChatUnavailable,
                  trailing: preset.id == selected
                      ? Icon(AppIcons.selected, size: 20, color: Theme.of(context).colorScheme.primary)
                      : const SizedBox(width: 20),
                  key: ValueKey('agent-preset-${preset.id}'),
                  onTap: preset.broken == null ? () => Navigator.of(context).pop(preset.id) : null,
                ),
            ],
          ),
        ],
      ),
    ),
  );
}
