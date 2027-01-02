// The drawer's conversation list once it has loaded:
// DS Bot's row, 置顶, the folders (opening and closing in place), then the
// rest by day; or, under a status filter, just the matches. Loading, error
// and empty-host states stay with the drawer (sessions_drawer.dart).

import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../feel/feel.dart';
import '../../../l10n/l10n.dart';
import '../../../state/drawer_view_state.dart';
import '../../../state/read_list_identity.dart';
import '../../../state/session_attention_state.dart';
import '../../../state/session_created_state.dart';
import '../../../state/sessions_state.dart';
import '../../common/empty_view.dart';
import '../../common/fluid_bits.dart';
import '../../common/session_date.dart';
import '../../plugins/native/native_drawer_seams.dart' show NativeSessionBadgeSlot;
import '../../theme/app_icons.dart';
import '../../theme/motion.dart';
import '../sessions_drawer.dart' show sessionTitle;
import 'drawer_actions.dart';
import 'folder_header.dart';
import 'session_swipe.dart';
import 'session_tile.dart';

class DrawerConversationList extends ConsumerWidget {
  const DrawerConversationList({
    super.key,
    required this.onOpen,
    required this.onLongPress,
    this.onSwipe,
    this.onNewChat,
    this.onProjectChat,
    this.leading,
    this.now,
    this.readOnly = false,
  });

  /// Opens a conversation (and closes the drawer).
  final ValueChanged<String> onOpen;

  /// Closes the drawer after choosing a folder for a new conversation.
  final VoidCallback? onNewChat;
  final VoidCallback? onProjectChat;

  /// A conversation's actions.
  final void Function(SessionSummary session) onLongPress;
  final void Function(SessionSummary session, SessionSwipeAction action)? onSwipe;

  /// Above everything when nothing is filtered or chosen (DS Bot's row).
  final Widget? leading;

  /// Clock override for the day groups (tests).
  final DateTime? now;
  final bool readOnly;

  /// The list's padding: rows' edges on the drawer's 10 line.
  static const padding = EdgeInsets.fromLTRB(10, 4, 10, 16);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final blocks = ref.watch(drawerBlocksProvider(now));
    if (blocks == null) return const SizedBox.shrink();
    final selecting = !readOnly && ref.watch(drawerSelectionProvider.select((s) => s != null));
    final filter = ref.watch(drawerFilterProvider);
    final current = ref.watch(currentSessionProvider);
    final versions = ref.watch(drawerReplyVersionsProvider);
    String rowId(String id) => versions?.drawerGroupId(id) ?? id;
    final currentGroup = current == null || readOnly ? null : rowId(current);
    final sort = ref.watch(drawerViewProvider.select((v) => v.sort));
    final showTimes = !readOnly && ref.watch(drawerViewProvider.select((v) => v.showTimes));
    final created = showTimes && sort == DrawerSort.created ? ref.watch(sessionCreatedProvider) : null;
    final today = now ?? DateTime.now();
    if (!readOnly && sort == DrawerSort.created) {
      final ids = [
        for (final block in blocks)
          for (final s in block.items) s.sessionId,
      ];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) ref.read(sessionCreatedProvider.notifier).ensure(ids);
      });
    }
    final selectionNotifier = ref.read(drawerSelectionProvider.notifier);

    Widget tile(SessionSummary s, {bool inFolder = false, bool pinned = false, int depth = 0}) {
      final id = s.sessionId;
      final title = sessionTitle(s);
      return Consumer(
        key: ValueKey('session-${rowId(id)}'),
        builder: (context, ref, _) {
          final pending = readOnly ? null : ref.watch(pendingInteractionsProvider.select((items) => items[id]));
          final unread = !readOnly && ref.watch(unreadSessionIdsProvider.select((items) => items.contains(id)));
          final tile = SessionTile(
            title: title,
            time: showTimes ? searchDateLabel(created?[id] ?? s.updatedAt, today) : null,
            running: s.running,
            current: id == current || rowId(id) == currentGroup,
            pending: pending,
            unread: unread,
            pinned: pinned,
            indent: (inFolder ? SessionTile.folderIndent : 0) + projectIndent(depth),
            selecting: selecting,
            selected: ref.watch(drawerSelectionProvider.select((s) => s?.contains(id) ?? false)),
            badge: readOnly ? null : NativeSessionBadgeSlot(sessionId: id),
            onTap: selecting ? () => selectionNotifier.toggle(id) : () => onOpen(id),
            onLongPress: readOnly
                ? null
                : selecting
                ? () => selectionNotifier.toggle(id)
                : () => onLongPress(s),
          );
          final swipe = onSwipe;
          if (readOnly || selecting || swipe == null) return tile;
          return SessionSwipe(
            key: ValueKey((ref.watch(readListIdentityProvider), id)),
            session: s,
            onAction: (action) => swipe(s, action),
            child: tile,
          );
        },
      );
    }

    // Keep only builders for off-screen rows: preparing a title and a tile for
    // every conversation makes even a selection change scale with the history.
    final rows = <({Key key, WidgetBuilder builder})>[];
    void add(Key key, WidgetBuilder builder) => rows.add((key: key, builder: builder));
    void addSessions(List<SessionSummary> items) {
      for (final s in items) {
        add(ValueKey('session-${rowId(s.sessionId)}'), (_) => tile(s));
      }
    }

    final showLeading = leading != null && filter == DrawerFilter.all && !selecting;
    if (showLeading) {
      const key = ValueKey('leading');
      add(key, (_) => KeyedSubtree(key: key, child: leading!));
    }
    var foldersLabelled = false;
    for (final (index, block) in blocks.indexed) {
      switch (block) {
        case FilteredBlock(filter: final matching, :final items) when items.isEmpty:
          const key = ValueKey('filter-empty');
          add(key, (_) => _FilterEmpty(matching, key: key));
        case FilteredBlock(:final items):
          addSessions(items);
        case PinnedBlock(:final items):
          const key = ValueKey('pinned-label');
          add(
            key,
            (_) => DrawerPinnedHeader(
              key: key,
              block: block,
              onTap: () {
                Feel.tick();
                if (!block.collapsed) selectionNotifier.deselect(items);
                ref.read(drawerViewProvider.notifier).togglePinnedCollapsed();
              },
            ),
          );
          // Keep pinned rows lazy and keyed individually when moving into or out of the section.
          if (!block.collapsed) addSessions(items);
        case ProjectBlock(:final depth, :final workspace, :final items, :final collapsed, :final pinnedIds):
          if (workspace == null) {
            const key = ValueKey('project-unmatched');
            add(key, (_) => DrawerEyebrow(l10n.featuresOtherChats, key: key));
          } else {
            final key = ValueKey('project-header-${workspace.workspaceId}');
            add(
              key,
              (_) => DrawerProjectHeader(
                key: key,
                workspace: workspace,
                depth: depth,
                count: items.length,
                collapsed: collapsed,
                onNewChat: readOnly || selecting ? null : onProjectChat,
                onCollapse: () => selectionNotifier.deselect([
                  ...items,
                  for (final child
                      in blocks.skip(index + 1).takeWhile((next) => next is ProjectBlock && next.depth > depth))
                    ...child.items,
                ]),
              ),
            );
          }
          if (!collapsed) {
            for (final s in items) {
              add(
                ValueKey('session-${rowId(s.sessionId)}'),
                (_) => tile(s, inFolder: workspace != null, depth: depth, pinned: pinnedIds.contains(s.sessionId)),
              );
            }
          }
        case FolderBlock(:final folder, :final items, :final pinnedIds):
          if (!foldersLabelled) {
            foldersLabelled = true;
            const key = ValueKey('folders-label');
            add(key, (_) => DrawerEyebrow(l10n.shellFolders, key: key));
          }
          final headerKey = ValueKey('folder-${folder.id}');
          final summarize = !readOnly && folder.collapsed;
          add(
            headerKey,
            (_) => Consumer(
              key: headerKey,
              builder: (context, ref, _) {
                final attention = summarize
                    ? ref.watch(pendingInteractionsProvider.select((pending) => (
                        pending: items.any((s) => pending.containsKey(s.sessionId)),
                        running: items.any((s) => s.running && !pending.containsKey(s.sessionId)),
                      )))
                    : (pending: false, running: false);
                final unread = summarize
                    ? ref.watch(unreadSessionIdsProvider.select((ids) => items.where((s) => ids.contains(s.sessionId)).length))
                    : 0;
                return DrawerFolderHeader(
                  folder: folder,
                  count: items.length,
                  pending: attention.pending,
                  running: attention.running,
                  unread: unread,
                  onTap: () {
                    Feel.tick();
                    if (!folder.collapsed) selectionNotifier.deselect(items);
                    ref.read(drawerViewProvider.notifier).toggleCollapsed(folder.id);
                  },
                  onLongPress: () {
                    if (readOnly) return;
                    Feel.unlessFelt(() => folderActionsFlow(context, ref, folder, onNewChat: onNewChat), Haptic.press);
                  },
                );
              },
            ),
          );
          if (items.isEmpty) {
            final emptyKey = ValueKey('folder-empty-${folder.id}');
            add(emptyKey, (_) => DrawerFolderBody(key: emptyKey, open: !folder.collapsed, empty: true));
          } else if (!folder.collapsed) {
            for (final session in items) {
              final memberKey = ValueKey('folder-row-${rowId(session.sessionId)}');
              final bodyKey = ValueKey('folder-member-${rowId(session.sessionId)}');
              add(
                memberKey,
                (_) => KeyedSubtree(
                  key: memberKey,
                  child: DrawerFolderBody(
                    key: bodyKey,
                    open: !folder.collapsed,
                    childBuilder: (_) => tile(session, inFolder: true, pinned: pinnedIds.contains(session.sessionId)),
                  ),
                ),
              );
            }
          }
        case DayBlock(:final day, :final items):
          final key = ValueKey('day-${day.name}');
          add(key, (_) => DrawerEyebrow(sessionDayLabels[day]!, key: key));
          addSessions(items);
      }
    }
    // Preserve keyed row/folder state when pinning, sorting or hiding the
    // leading row changes indices. A new filter still starts at the top.
    final indices = {for (var i = 0; i < rows.length; i++) rows[i].key: i};
    return FluidFadeIn(
      key: ValueKey(filter),
      child: ListView.builder(
        physics: AppMotion.scrollPhysics(context),
        padding: padding,
        itemCount: rows.length,
        itemBuilder: (context, index) => rows[index].builder(context),
        findChildIndexCallback: (key) => indices[key],
      ),
    );
  }
}

/// A status filter with no matches.
class _FilterEmpty extends StatelessWidget {
  const _FilterEmpty(this.filter, {super.key});

  final DrawerFilter filter;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (icon, title) = switch (filter) {
      DrawerFilter.completed => (AppIcons.done, l10n.shellNoCompletedChats),
      DrawerFilter.running => (AppIcons.running, l10n.shellNoRunningChats),
      DrawerFilter.pending => (AppIcons.toConfirm, l10n.shellNoPendingChats),
      DrawerFilter.unread => (AppIcons.allRead, l10n.shellNoUnreadChats),
      DrawerFilter.untitled => (AppIcons.chat, l10n.shellNoMatchingChats),
      DrawerFilter.all => (AppIcons.chat, l10n.shellNoChatsYet),
    };
    return Padding(
      padding: const EdgeInsets.only(top: 56),
      child: EmptyView(compact: true, icon: icon, title: title),
    );
  }
}
