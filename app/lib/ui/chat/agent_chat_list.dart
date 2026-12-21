import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../plugins/native/native_state.dart';
import '../../state/agent_backend_state.dart';
import '../../state/app_notes.dart';
import '../../state/attachments.dart' show splitUploadedFiles;
import '../../state/chat_state.dart' show ChatState, CommandNotice, PendingPrompt, SendMode;
import '../../state/settings_state.dart';
import '../common/bleed.dart';
import '../features/feature_format.dart' show formatWhen;
import '../plugins/native/native_message_scope.dart';
import '../theme/theme.dart';
import 'agent/agent_cards.dart';
import 'agent/agent_images.dart';
import 'chat_list.dart' show ChatRowList, StatusBarTop, replyStampOf;
import 'chat_rows.dart';
import 'chat_rows_cache.dart';
import 'widgets/approval_card.dart';
import 'widgets/assistant_message.dart';
import 'widgets/attachments.dart' show HeldPicture, SentAttachments;
import 'widgets/change_card.dart';
import 'widgets/command_row.dart';
import 'widgets/message_stamp.dart';
import 'widgets/notice_row.dart';
import 'widgets/peer_message.dart';
import 'widgets/question_card.dart';
import 'widgets/tool_row.dart';
import 'widgets/turn_footnote.dart';
import 'widgets/user_bubble.dart';

/// An external agent's conversation drawn, scrolled and animated like a DSH
/// one: the same rows ([deriveRows]: tool groups, folded turns, footnotes,
/// change cards) in [ChatList]'s own list ([ChatRowList]), so a reply streams,
/// tool calls open and fold, the list follows the bottom and offers the way
/// back to it exactly as there.
class AgentChatList extends ConsumerStatefulWidget {
  const AgentChatList({
    super.key,
    required this.items,
    required this.turns,
    required this.running,
    this.transcript,
    this.approvals = const [],
    this.questions = const [],
    this.pending,
    this.onRespond,
    this.onAllowAlways,
    this.onAllowForSession,
    this.onAnswer,
    this.onDismissQuestion,
    this.onOpenSubagent,
    this.onQuote,
    this.onSecondLook,
    this.onOpenTurn,
    this.toTop,
    this.readOnly = false,
    this.scrollable = true,
    this.asSliver = false,
    this.topPadding = 0,
    this.bottomPadding = 0,
    this.scrolledUnder,
    this.sessionId,
    this.backend = 'dsh',
  });

  final List<ChatItem> items;
  final List<TurnTrace> turns;
  final bool running;

  /// Compactions, command output and images come from here.
  final AgentTranscript? transcript;
  final List<ApprovalRequest> approvals;
  final List<UserQuestionRequest> questions;
  final PendingPrompt? pending;
  final ApprovalResponder? onRespond;
  final ApprovalAllowAll? onAllowAlways;
  final ApprovalAllowForSession? onAllowForSession;
  final QuestionResponder? onAnswer;
  final Future<void> Function(UserQuestionRequest request)? onDismissQuestion;
  final SubagentOpener? onOpenSubagent;

  /// 「引用」 on a message: the passage above the composer, as DSH's.
  final ValueChanged<String>? onQuote;

  /// 「叫别的 Agent 看看」, for the last reply.
  final VoidCallback? onSecondLook;

  /// A turn's footnote tapped: where the turn's steps are (DSH opens its
  /// trajectory there).
  final VoidCallback? onOpenTurn;

  /// As [ChatList.toTop].
  final StatusBarTop? toTop;

  /// A subagent's lane: nothing to answer from here.
  final bool readOnly;

  /// False: a plain column for a page that scrolls itself.
  final bool scrollable;

  /// Whether a non-scrollable list is returned as a lazy sliver for its parent.
  final bool asSliver;

  /// Scrolling: the header's height, which the list runs on under (as
  /// [ChatList.topInset]); the first row starts 8 below it. Otherwise: the
  /// space above the rows.
  final double topPadding;

  /// Scrolling: how far the list reaches below the composer's top edge (as
  /// [ChatList.bottomInset], `ChatLayout.overlap` on a chat page). The list
  /// keeps its last line 8 above the composer and clear of a pet standing on
  /// it, and floats the jump-to-bottom button 12 above it. Otherwise: the
  /// space below the rows.
  final double bottomPadding;

  /// Set to how far content has scrolled under the header (0..1), as
  /// [ChatList.scrolledUnder].
  final ValueNotifier<double>? scrolledUnder;

  /// Canonical `ext:<backend>:<sessionId>` scope for native message menus and fences.
  final String? sessionId;

  /// Active external agent backend id (`claude`, `codex`, `acp:agy`, …).
  final String backend;

  @override
  ConsumerState<AgentChatList> createState() => _AgentChatListState();
}

class _AgentChatListState extends ConsumerState<AgentChatList> {
  final _rowCache = ChatRowsCache();

  List<ChatItem>? _source;
  bool _fluid = false;
  List<ChatItem> _history = const [];
  List<ChatItem> _visible = const [];
  List<CommandNotice> _commandRows = const [];
  List<TurnTrace> _turns = const [];

  Future<void> _noRespond(ApprovalRequest _, ApprovalDecision _) async {}

  /// The one message whose time line shows (a tap on it), as DSH's.
  final _stamp = ValueNotifier<String?>(null);

  void _toggleStamp(String id) => _stamp.value = _stamp.value == id ? null : id;

  @override
  void dispose() {
    _stamp.dispose();
    super.dispose();
  }

  List<CommandNotice> _commands() {
    final transcript = widget.transcript;
    if (transcript == null || (transcript.compactions.isEmpty && transcript.outputs.isEmpty)) return const [];
    return [
      for (final c in transcript.compactions)
        CommandNotice(
          id: 'compact-${c.seq}',
          name: 'compact',
          seq: c.seq,
          done: c.done,
          success: c.ok,
          text:
              c.error ??
              c.summary ??
              (c.preTokens != null && c.postTokens != null
                  ? context.l10n.agentCompactedTokens(c.preTokens!, c.postTokens!)
                  : null),
        ),
      for (final o in transcript.outputs)
        CommandNotice(
          id: 'out-${o.seq}',
          name: o.label.replaceFirst(RegExp(r'^/'), '').isEmpty ? '!' : o.label.replaceFirst(RegExp(r'^/'), ''),
          seq: o.seq,
          done: true,
          text: o.text,
        ),
    ];
  }

  /// What a DSH conversation would hold: a step that said nothing (only
  /// called tools) has no reply row, as DSH never makes one; neither has a
  /// reply that has not begun. On the fluid tier a reply that has not begun
  /// keeps its place, drawn as nothing (see [_row]), so its first words are
  /// revealed as they arrive instead of appearing in a lump.
  List<ChatItem> _shown(List<ChatItem> items, {required bool fluid}) {
    final previous = _source;
    final sameMode = _fluid == fluid;
    if (sameMode && identical(previous, items)) return _visible;
    _source = items;
    _fluid = fluid;
    bool visible(ChatItem item) =>
        item is! AssistantChatItem ||
        item.interrupted ||
        (fluid && item.streaming) ||
        item.text.trim().isNotEmpty ||
        item.reasoning.trim().isNotEmpty;

    final prefix = ChatRowsCache.livePrefixLength(items);
    if (prefix != null) {
      // Tool-only steps can leave empty replies in the durable prefix. Filter
      // them once, keeping that prefix shared as the draft grows.
      if (!sameMode || previous == null || ChatRowsCache.livePrefixLength(items, previous: previous) == null) {
        _history = List.unmodifiable(items.take(prefix).where(visible));
      }
      final drafts = List<ChatItem>.unmodifiable(items.skip(prefix).where(visible));
      return _visible = LiveChatItems.withTail(_history, drafts);
    }
    _history = const [];
    return _visible = items.every(visible) ? items : items.where(visible).toList(growable: false);
  }

  static bool _same<T>(List<T> a, List<T> b, [bool Function(T a, T b)? equal]) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!(equal?.call(a[i], b[i]) ?? identical(a[i], b[i]))) return false;
    }
    return true;
  }

  static bool _sameCommand(CommandNotice a, CommandNotice b) =>
      a.id == b.id &&
      a.name == b.name &&
      a.seq == b.seq &&
      a.done == b.done &&
      a.success == b.success &&
      a.text == b.text;

  static bool _sameTurn(TurnTrace a, TurnTrace b) =>
      identical(a, b) ||
      (a.turn == b.turn &&
          a.startSeq == b.startSeq &&
          a.start == b.start &&
          a.endSeq == b.endSeq &&
          a.end == b.end &&
          identical(a.endReason, b.endReason) &&
          _same(a.spans, b.spans));

  List<ChatRow> _rowsFor({required bool fold, required bool fluid}) {
    final commands = _commands();
    if (!_same(_commandRows, commands, _sameCommand)) _commandRows = commands;
    if (!_same(_turns, widget.turns, _sameTurn)) _turns = widget.turns;
    return _rowCache.update(
      ChatState(
        items: _shown(widget.items, fluid: fluid),
        approvals: widget.approvals,
        questions: widget.readOnly ? const [] : widget.questions,
        pending: [?widget.pending],
        running: widget.running,
        commands: _commandRows,
        turns: _turns,
      ),
      foldTurns: fold,
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rowsFor(
      fold: ref.watch(settingsProvider.select((s) => s.foldCompletedTurns)),
      fluid: AppMotion.fluid(context),
    );
    if (!widget.scrollable) {
      final list = ChatRowList(
        rows: rows,
        index: _rowCache.index,
        buildRow: _row,
        turns: _turns,
        scrollable: false,
        asSliver: widget.asSliver,
      );
      if (widget.asSliver) {
        return SliverPadding(
          padding: EdgeInsets.only(top: widget.topPadding, bottom: widget.bottomPadding),
          sliver: list,
        );
      }
      return Padding(
        padding: EdgeInsets.only(top: widget.topPadding, bottom: widget.bottomPadding),
        child: list,
      );
    }
    return ChatRowList(
      rows: rows,
      index: _rowCache.index,
      buildRow: _row,
      turns: _turns,
      waiting: widget.readOnly ? 0 : widget.approvals.length + widget.questions.length,
      topInset: widget.topPadding,
      bottomInset: widget.bottomPadding,
      scrolledUnder: widget.scrolledUnder,
      toTop: widget.toTop,
    );
  }

  /// A sent message's pictures, right-aligned above its bubble as DSH's.
  Widget? _sentAttachments(String key, List<String> files) {
    final images = widget.transcript?.imagesOf(key) ?? const [];
    if (images.isEmpty && files.isEmpty) return null;
    final session = ref.read(agentChatProvider).session?.key ?? '';
    return SentAttachments.held(
      files: [for (final path in files) FileAttachment(name: path.split(RegExp(r'[\\/]')).last)],
      <HeldPicture>[
        for (final image in images)
          (
            tag: 'agent-img-$session-${image.id}',
            name: image.name,
            width: image.width,
            height: image.height,
            watch: (ref) => ref.watch(agentImageProvider((session, image.id))),
            read: (container) => container.read(agentImageProvider((session, image.id)).future),
          ),
      ],
    );
  }

  /// [child] with the pictures of row [key] under it, in the same column
  /// before they come as after: a call whose result brings pictures keeps
  /// its state (open, easing into place).
  Widget _withImages(Widget child, String key) {
    final images = widget.transcript?.imagesOf(key) ?? const [];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        child,
        if (images.isNotEmpty) ...[const SizedBox(height: 8), AgentImageStrip(images: images)],
      ],
    );
  }

  // A draft patch keeps the other row objects. Keep their reply widgets with
  // them, but let images and the available actions update independently.
  final _replies =
      Expando<
        ({_AgentReplyScope scope, ValueChanged<String>? onQuote, VoidCallback? onSecondLook, VoidCallback? onOpenTurn})
      >();

  Widget _reply(AssistantRow row) {
    final item = row.item;
    final quote = widget.readOnly ? null : widget.onQuote;
    final secondLook =
        !widget.readOnly &&
            !widget.running &&
            widget.onSecondLook != null &&
            identical(widget.items.reversed.whereType<AssistantChatItem>().firstOrNull, item)
        ? widget.onSecondLook
        : null;
    final onOpenTurn = widget.onOpenTurn;
    final cached = _replies[row];
    if (cached != null &&
        cached.scope.sessionId == widget.sessionId &&
        cached.scope.backend == widget.backend &&
        cached.onQuote == quote &&
        cached.onSecondLook == secondLook &&
        cached.onOpenTurn == onOpenTurn) {
      return cached.scope;
    }
    final stamp = replyStampOf(item);
    final footnote = row.footnote;
    final scope = _AgentReplyScope(
      sessionId: widget.sessionId,
      messageId: item.id,
      backend: widget.backend,
      builder: (fenceKey) => AssistantMessage(
        key: fenceKey.isEmpty ? null : ValueKey('agent-reply|${item.id}|$fenceKey'),
        // A reply that has not begun ([_shown]): mounted with nothing to
        // show, so it reveals its first words, and no dots in between.
        item: item.streaming && item.text.trim().isEmpty && item.reasoning.trim().isEmpty
            ? AssistantChatItem(id: item.id, rowKey: item.rowKey, text: '', reasoning: '')
            : item,
        showActions: row.showActions,
        onQuote: quote,
        onSecondLook: secondLook,
        footnote: footnote == null ? null : TurnFootnote(trace: footnote, onTap: onOpenTurn),
        onTap: stamp == null ? null : () => _toggleStamp(item.key),
        stamp: stamp == null ? null : MessageStampLine(id: item.key, open: _stamp, label: stamp),
      ),
    );
    _replies[row] = (scope: scope, onQuote: quote, onSecondLook: secondLook, onOpenTurn: onOpenTurn);
    return scope;
  }

  /// The files sent with a message show as cards, not as the paths the agent reads.
  Widget _sent(UserChatItem item, String key) {
    final peer = parsePeerDelivery(item.requestId, item.text);
    if (peer != null) {
      return PeerMessages(delivery: peer, items: widget.items, attachments: _sentAttachments('u${item.seq}', const []));
    }
    final (:text, :files) = splitUploadedFiles(withoutAppNotes(item.text));
    return NativeMessageScope(
      sessionId: widget.sessionId,
      messageId: item.requestId ?? 'u${item.seq}',
      backend: widget.backend,
      child: UserBubble(
        item: item,
        text: text,
        attachments: _sentAttachments('u${item.seq}', files),
        onQuote: widget.readOnly ? null : widget.onQuote,
        onTap: () => _toggleStamp(key),
        stamp: MessageStampLine(id: key, open: _stamp, label: () => formatWhen(item.time), end: true),
      ),
    );
  }

  Widget _row(ChatRow row) {
    final respond = widget.readOnly ? _noRespond : (widget.onRespond ?? _noRespond);
    return switch (row) {
      UserRow(:final item, :final key) => _sent(item, key),
      // The same bubble the agent echoes, its pictures from this phone until then.
      PendingRow(:final prompt) => UserBubble(
        text: withoutAppNotes(prompt.text),
        attachments: prompt.attachments.isEmpty ? null : SentAttachments.pending(prompt.attachments),
        pendingLabel: switch (prompt.mode) {
          SendMode.steer => context.l10n.agentSendSteer,
          SendMode.queue => context.l10n.agentQueued,
          _ => context.l10n.chatSending,
        },
      ),
      final AssistantRow row => _withImages(_reply(row), row.item.rowKey ?? row.item.id),
      TurnFootnoteRow(:final trace) => Bleed(
        horizontal: 8,
        child: Align(
          alignment: Alignment.centerLeft,
          child: TurnFootnote(trace: trace, onTap: widget.onOpenTurn),
        ),
      ),
      ToolCallRow(:final item, :final card) => _withImages(
        ToolRow(
          item: item,
          card: card,
          onRespond: respond,
          onAllowAlways: widget.readOnly || !(item.pendingApproval?.offersAllowAlways ?? false)
              ? null
              : widget.onAllowAlways,
          onAllowForSession: widget.readOnly ? null : widget.onAllowForSession,
          onOpenSubagent: widget.onOpenSubagent,
        ),
        item.key,
      ),
      ToolGroupRow(:final tools, :final live) => ToolGroup(
        tools: tools,
        live: live,
        onRespond: respond,
        onAllowAlways: widget.readOnly ? null : widget.onAllowAlways,
        onAllowForSession: widget.readOnly ? null : widget.onAllowForSession,
        onOpenSubagent: widget.onOpenSubagent,
      ),
      final PeerTalkRow row => PeerTalk(row: row, self: ref.read(agentChatProvider).session?.backendId ?? ''),
      // The list draws the fold itself, with this for the rows inside.
      TurnProcessRow() => const SizedBox.shrink(),
      NoticeRowData(:final item) => NoticeRow(item: item),
      ChangeCardRow(:final files) => ChangeCard(files: files, sessionId: widget.sessionId, backend: widget.backend),
      ArtifactCardRow() => const SizedBox.shrink(),
      CommandNoticeRow(:final notice) => CommandRow(notice: notice),
      ApprovalRow(:final request) => ApprovalCard(
        request: request,
        onRespond: respond,
        onAllowAlways: widget.readOnly || !request.offersAllowAlways ? null : widget.onAllowAlways,
        onAllowForSession: widget.readOnly ? null : widget.onAllowForSession,
      ),
      QuestionRow(:final request) => agentQuestionCard(
        request: request,
        onAnswer: widget.onAnswer ?? (_, _) async {},
        onDismiss: widget.onDismissQuestion ?? (_) async {},
      ),
    };
  }
}

/// Provides [NativeMessageScope] around an external-agent reply and refreshes
/// its markdown tree once `message.fences` contributions load or toggle.
class _AgentReplyScope extends ConsumerWidget {
  const _AgentReplyScope({
    required this.sessionId,
    required this.messageId,
    required this.backend,
    required this.builder,
  });

  final String? sessionId;
  final String messageId;
  final String backend;
  final Widget Function(String fenceKey) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fenceKey = ref.watch(nativeBridgeProvider) == null
        ? ''
        : ref.watch(
            nativeMessageFencesProvider(backend)
                .select((fences) => fences.map((f) => '${f.package}/${f.id}').join(',')),
          );
    return NativeMessageScope(sessionId: sessionId, messageId: messageId, backend: backend, child: builder(fenceKey));
  }
}
