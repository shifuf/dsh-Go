import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/phone_state.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'background_preview.dart';
import 'dnd_mode_page.dart';
import 'phone_control_screen.dart';

class PhoneMonitorButton extends ConsumerWidget {
  const PhoneMonitorButton({required this.sessionId, super.key});

  final String? sessionId;

  bool _owns(PhoneTaskStatus task) => sessionId != null && (task.sessionId ?? task.ownerSessionId) == sessionId;

  bool _active(PhoneStatus status) {
    final tasks = status.taskProtocol == 1 ? status.tasks : [status.task];
    return status.ready && tasks.any((task) => task.active && _owns(task));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(phoneProvider.select((s) => _active(s.status)));
    final colors = Theme.of(context).colorScheme;
    final label = active ? context.l10n.phoneMonitorActive : context.l10n.phoneControlTitle;
    return Tooltip(
      message: label,
      child: GlassSurface(
        key: const ValueKey('chat-phone-monitor'),
        tier: GlassTier.chrome,
        style: DshThemeStyle.of(context).headerGlass(colors),
        circle: !active,
        grouped: true,
        onTap: () {
          final status = ref.read(phoneProvider).status;
          final tasks = status.previewTasks.where(_owns);
          if (_active(status) && status.previewAvailable && status.hasSlotMetadata && tasks.length == 1) {
            showPhonePreview(context, tasks.single.id!, sessionId: sessionId);
            return;
          }
          final settings = status.enabled && (!active || tasks.isNotEmpty)
              ? const PhoneDndPage()
              : const PhoneControlScreen();
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => settings));
        },
        child: SizedBox(
          width: active ? 122 : 44,
          height: 44,
          child: active
              ? Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      children: [
                        Icon(AppIcons.phoneControl, size: 17, color: colors.primary),
                        const SizedBox(width: 5),
                        Text(label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: colors.primary)),
                      ],
                    ),
                  ),
                )
              : Icon(AppIcons.phoneControl, size: 21, color: colors.onSurface),
        ),
      ),
    );
  }
}
