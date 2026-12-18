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
  const PhoneMonitorButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(
      phoneProvider.select(
        (s) => s.status.ready && (s.status.task.active || s.status.tasks.any((task) => task.active)),
      ),
    );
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
          final tasks = status.previewTasks;
          if (status.ready && status.background.previewEnabled && tasks.length == 1) {
            showPhonePreview(context, tasks.single.id!);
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
