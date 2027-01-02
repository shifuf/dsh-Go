import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart' show agentBackendsConnectionProvider;
import '../../state/agent_install_state.dart';
import '../../state/agent_settings_state.dart';
import '../common/list_page_row.dart';
import '../theme/app_icons.dart';
import 'agent_sign_in_page.dart' show AgentRowSpinner;
import 'agent_settings_page.dart' show installAgentWithNotice;

class AgentUpdateCard extends ConsumerStatefulWidget {
  const AgentUpdateCard({required this.backend, super.key});

  final AgentBackendInfo backend;

  @override
  ConsumerState<AgentUpdateCard> createState() => _AgentUpdateCardState();
}

class _AgentUpdateCardState extends ConsumerState<AgentUpdateCard> {
  bool _checking = false;
  AgentUpdateInfo? _update;
  Object? _error;
  Object? _connection;

  Future<void> _check() async {
    final connection = ref.read(agentBackendsConnectionProvider);
    if (connection == null || _checking) return;
    setState(() { _checking = true; _error = null; _connection = connection; _update = null; });
    final channel = connection.client.openAgentChannel();
    try {
      final update = await channel.checkBackendUpdate(widget.backend.id);
      if (mounted && identical(connection, ref.read(agentBackendsConnectionProvider))) {
        setState(() => _update = update);
      }
    } catch (error) {
      if (mounted && identical(connection, ref.read(agentBackendsConnectionProvider))) {
        setState(() => _error = error);
      }
    } finally {
      await channel.dispose();
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final backend = widget.backend, l10n = context.l10n;
    final connection = ref.watch(agentBackendsConnectionProvider);
    final update = identical(_connection, connection) ? _update : null;
    final error = identical(_connection, connection) ? _error : null;
    final progress = ref.watch(agentInstallsProvider)[backend.id];
    final installing = progress != null;
    final canCheck = const {'claude', 'codex', 'acp:pi', 'acp:dsh'}.contains(backend.id);
    return ListPageCard(children: [
      ListPageRow(icon: AppIcons.info, title: l10n.commonVersion, value: backend.version ?? '—'),
      if (canCheck)
        ListPageRow(
          icon: AppIcons.refresh,
          title: l10n.updateCheck,
          subtitle: error != null
              ? (agentOpUnsupported(error) ? l10n.agentSettingsUpdateUnsupported(backend.label) : '$error')
              : update == null ? null : update.available ? l10n.updateTileNewVersion(update.latest) : l10n.updateUpToDate,
          trailing: _checking ? const AgentRowSpinner() : null,
          chevron: false,
          onTap: _checking || installing ? null : () => unawaited(_check()),
        ),
      if (installing || update?.available == true || backend.stale)
        ListPageRow(
          icon: AppIcons.download,
          title: installing ? l10n.agentSettingsUpdating : l10n.agentSettingsUpdate,
          subtitle: installing && progress.isNotEmpty
              ? progress
              : update?.available == true ? l10n.updateTileNewVersion(update!.latest) : l10n.agentSettingsUpdateHint,
          trailing: installing ? const AgentRowSpinner() : null,
          chevron: false,
          onTap: installing || _checking ? null : () async {
            await installAgentWithNotice(context, ref, backend, version: update?.available == true ? update!.latest : null);
            if (mounted) setState(() => _update = null);
          },
        ),
    ]);
  }
}
