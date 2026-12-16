import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../state/phone_state.dart';
import '../../phone/shell_permissions_page.dart';
import '../../theme/theme.dart';
import 'dock_pill.dart';

Widget? withRootPill(Widget? pill, {required bool visible, required bool compact}) {
  if (!visible) return pill;
  final terminal = RootPill(compact: compact);
  if (pill == null) return terminal;
  return Row(mainAxisSize: MainAxisSize.min, children: [terminal, const SizedBox(width: 6), pill]);
}

class RootPill extends ConsumerWidget {
  const RootPill({super.key, this.compact = false});

  /// 生成回复期间改用圆形图标：文字太长会把「完全权限」挤出屏幕。
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shell = ref.watch(phoneProvider.select((s) => s.status.shell));
    // 原版模式没有任何终端能力，胶囊只会碍事；要开启去 设置 → 终端权限。
    if (shell.mode != 'safe' && shell.mode != 'full') {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final (label, color, icon) = switch (shell.mode) {
      'safe' => ('终端 · 进阶', Colors.amber.shade700, Icons.shield_outlined),
      'full' => ('终端 · 高危', Colors.red.shade600, Icons.terminal),
      _ => ('启用终端', theme.colorScheme.onSurfaceVariant, Icons.terminal_outlined),
    };
    if (compact) {
      return Semantics(
        button: true,
        label: '$label，点击设置终端权限',
        onTap: () => _open(context),
        excludeSemantics: true,
        child: GlassSurface(
          tier: GlassTier.chrome,
          borderRadius: BorderRadius.circular(DockMetrics.radius),
          grouped: true,
          onTap: () => _open(context),
          child: SizedBox(
            width: DockMetrics.height,
            height: DockMetrics.height,
            child: Center(child: DockGlyph.icon(icon, color: color)),
          ),
        ),
      );
    }
    return Semantics(
      button: true,
      label: '$label，点击设置终端权限',
      onTap: () => _open(context),
      excludeSemantics: true,
      child: GlassSurface(
        tier: GlassTier.chrome,
        borderRadius: DockMetrics.shape,
        grouped: true,
        onTap: () => _open(context),
        child: DockRow(
          leading: DockGlyph.icon(icon, color: color),
          content: Text(label, style: DockText.title(context, color: color)),
        ),
      ),
    );
  }

  void _open(BuildContext context) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ShellPermissionsPage()));
  }
}
