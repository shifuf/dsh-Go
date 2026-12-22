import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/phone_state.dart';
import '../common/app_dialog.dart';

extension PreviewTasks on PhoneStatus {
  bool canPreview(int taskId, {String? sessionId}) =>
      ready &&
      background.previewEnabled &&
      previewTasks.any((task) => task.id == taskId && (sessionId == null || (task.sessionId ?? task.ownerSessionId) == sessionId));

  bool get hasSlotMetadata =>
      background.parallelism != null ||
      task.backgroundSlot != null ||
      tasks.any((candidate) => candidate.backgroundSlot != null);

  Iterable<PhoneTaskStatus> get previewTasks {
    final modern = hasSlotMetadata;
    return (modern ? tasks : [task]).where(
      (candidate) => candidate.active && (candidate.id ?? 0) > 0 && (!modern || candidate.backgroundSlot == true),
    );
  }
}

Future<void> showPhonePreview(BuildContext context, int taskId, {String? sessionId}) async {
  if (ModalRoute.of(context)?.isCurrent == false) return;
  bool available(PhoneStatus status) => status.canPreview(taskId, sessionId: sessionId);
  if (!available(ProviderScope.containerOf(context, listen: false).read(phoneProvider).status)) return;
  await showAppDialog<void>(
    context: context,
    builder: (_) => Consumer(
      builder: (_, ref, _) => PhoneBackgroundPreviewDialog(
        channel: ref.read(phoneChannelProvider),
        taskId: taskId,
        enabled: ref.watch(phoneProvider.select((s) => available(s.status))),
      ),
    ),
  );
}

/// A fixed, visible dialog surface. It owns decoded images, bypassing ImageCache.
class PhoneBackgroundPreviewDialog extends StatefulWidget {
  const PhoneBackgroundPreviewDialog({required this.channel, required this.taskId, this.enabled = true, super.key});

  final PhoneChannel channel;
  final int taskId;
  final bool enabled;

  @override
  State<PhoneBackgroundPreviewDialog> createState() => _PhoneBackgroundPreviewDialogState();
}

class _PhoneBackgroundPreviewDialogState extends State<PhoneBackgroundPreviewDialog> {
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<PhonePreviewFrame?>? _subscription;
  Future<void> _transition = Future.value();
  bool _resumed = false;
  bool _routeCurrent = false;
  bool _visible = false;
  int _epoch = 0;
  int _imageRevision = 0;
  int _nativeGeneration = -1;
  int _nativeSequence = -1;
  String _state = 'waiting';
  ui.Image? _image;
  PhonePreviewFrame? _pending;
  bool _decoding = false;
  bool _takingOver = false;

  @override
  void initState() {
    super.initState();
    _resumed = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(onStateChange: (state) {
      _resumed = state == AppLifecycleState.resumed;
      _syncVisibility();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // ModalRoute.of establishes a dependency on isCurrent; a covering route stops capture.
    _routeCurrent = ModalRoute.of(context)?.isCurrent == true;
    _syncVisibility();
  }

  @override
  void didUpdateWidget(PhoneBackgroundPreviewDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled) _syncVisibility();
  }

  void _clearImage() {
    _imageRevision++;
    _pending = null;
    final old = _image;
    _image = null;
    old?.dispose();
  }

  Future<void> _cancelSubscription() async {
    final old = _subscription;
    _subscription = null;
    try {
      await old?.cancel();
    } on MissingPluginException {
      // A detached native engine has no remaining consumer to remove.
    } on PlatformException {
      // Native task/engine retirement also clears its preview consumer.
    }
  }

  void _syncVisibility() {
    final visible = widget.enabled && _resumed && _routeCurrent;
    if (_visible == visible) return;
    _visible = visible;
    final epoch = ++_epoch;
    _clearImage();
    _nativeGeneration = -1;
    _nativeSequence = -1;
    setState(() => _state = 'waiting');
    // Wait for the old EventChannel cancel before listening again on the same channel.
    _transition = _transition.then((_) async {
      await _cancelSubscription();
      if (!mounted || !_visible || _epoch != epoch) return;
      _subscription = widget.channel.previewFrames(widget.taskId).listen(
        (frame) { if (mounted && _visible && _epoch == epoch) _receive(frame); },
        onError: (Object _) {
          if (!mounted || !_visible || _epoch != epoch) return;
          _clearImage();
          setState(() => _state = 'unavailable');
        },
      );
    });
  }

  void _receive(PhonePreviewFrame? frame) {
    if (frame == null) {
      _clearImage();
      setState(() => _state = 'unavailable');
      return;
    }
    if (frame.taskId != widget.taskId || frame.generation < _nativeGeneration ||
        frame.generation == _nativeGeneration && frame.sequence <= _nativeSequence) {
      return;
    }
    if (frame.generation != _nativeGeneration) {
      _clearImage();
      setState(() => _state = 'waiting');
    }
    _nativeGeneration = frame.generation;
    _nativeSequence = frame.sequence;
    if (frame.state != 'frame') {
      _clearImage();
      setState(() => _state = frame.state);
      return;
    }
    _pending = frame; // one latest pending frame; a slow decoder never accumulates a queue
    unawaited(_decodeLatest());
  }

  Future<void> _takeOver() async {
    if (_takingOver) return;
    setState(() => _takingOver = true);
    final reply = await widget.channel.takeOverBackgroundTask(widget.taskId);
    if (!mounted) return;
    if (reply['state'] == 'moved' && reply['foregroundConfirmed'] == true) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _takingOver = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.phonePreviewTakeOverFailed)));
  }

  Future<void> _decodeLatest() async {
    if (_decoding) return;
    _decoding = true;
    try {
      while (_pending != null) {
        final frame = _pending!;
        _pending = null;
        final epoch = _epoch;
        final revision = _imageRevision;
        ui.Codec? codec;
        ui.Image? decoded;
        try {
          codec = await ui.instantiateImageCodec(frame.imageBytes!, targetWidth: frame.width,
              targetHeight: frame.height, allowUpscaling: false);
          decoded = (await codec.getNextFrame()).image;
        } catch (_) {
          // No exception details or image bytes enter logs or diagnostics.
          if (mounted && _visible && _epoch == epoch && _imageRevision == revision && _pending == null) {
            _clearImage();
            setState(() => _state = 'unavailable');
          }
        } finally {
          codec?.dispose();
        }
        if (decoded == null) continue;
        if (!mounted || !_visible || _epoch != epoch || _imageRevision != revision) {
          decoded.dispose();
          continue;
        }
        final old = _image;
        setState(() { _image = decoded; _state = 'frame'; });
        old?.dispose();
      }
    } finally {
      _decoding = false;
    }
  }

  @override
  void dispose() {
    _visible = false;
    _epoch++;
    _clearImage();
    _lifecycle.dispose();
    _transition = _transition.then((_) => _cancelSubscription());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.phonePreviewTitle),
      content: SizedBox(
        width: 320,
        height: MediaQuery.sizeOf(context).height * 0.5,
        child: !widget.enabled
            ? Center(child: Text(l10n.phonePreviewOff, textAlign: TextAlign.center))
            : _image != null
            ? IgnorePointer(
                child: RawImage(image: _image, fit: BoxFit.contain, filterQuality: FilterQuality.low),
              )
            : Center(
                child: Text(switch (_state) {
                  'off' => l10n.phonePreviewOff,
                  'inUse' => l10n.phonePreviewInUse,
                  'unavailable' || 'protected' => l10n.phonePreviewUnavailable,
                  _ => l10n.phonePreviewWaiting,
                }, textAlign: TextAlign.center),
              ),
      ),
      actions: [
        TextButton(onPressed: _takingOver ? null : () => Navigator.of(context).pop(), child: Text(l10n.commonClose)),
        FilledButton(
          onPressed: _takingOver ? null : _takeOver,
          child: Text(_takingOver ? l10n.phonePreviewTakingOver : l10n.phonePreviewTakeOver),
        ),
      ],
    );
  }
}
