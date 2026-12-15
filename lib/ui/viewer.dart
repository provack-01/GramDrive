import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import 'theme.dart';

String _size(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// Opens a photo or video across the whole window, with the rest of the
/// folder one swipe or arrow key away.
Future<void> showMediaViewer(
  BuildContext context, {
  required DriveController drive,
  required List<DriveEntry> Function() entries,
  required int initialIndex,
  required void Function(DriveEntry) onSave,
  required void Function(DriveEntry) onDelete,
  required void Function(DriveEntry) onOpenExternally,
}) {
  return Navigator.of(context, rootNavigator: true).push(
    PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: reduceMotion(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      pageBuilder: (context, _, __) => MediaViewer(
        drive: drive,
        entries: entries,
        initialIndex: initialIndex,
        onSave: onSave,
        onDelete: onDelete,
        onOpenExternally: onOpenExternally,
      ),
      transitionsBuilder: (context, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

class MediaViewer extends StatefulWidget {
  const MediaViewer({
    super.key,
    required this.drive,
    required this.entries,
    required this.initialIndex,
    required this.onSave,
    required this.onDelete,
    required this.onOpenExternally,
  });
  final DriveController drive;
  final List<DriveEntry> Function() entries;
  final int initialIndex;
  final void Function(DriveEntry) onSave;
  final void Function(DriveEntry) onDelete;
  final void Function(DriveEntry) onOpenExternally;

  @override
  State<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends State<MediaViewer> {
  late final PageController _pages = PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;
  bool _chrome = true;
  bool _zoomed = false;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    // The picture gets the whole screen on a phone.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    widget.drive.addListener(_onDrive);
  }

  @override
  void dispose() {
    widget.drive.removeListener(_onDrive);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _pages.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// A file may be deleted while this is open: keep the position valid.
  void _onDrive() {
    if (!mounted) return;
    final list = widget.entries();
    if (list.isEmpty) {
      Navigator.of(context).maybePop();
      return;
    }
    if (_index >= list.length) _index = list.length - 1;
    setState(() {});
  }

  void _go(int delta) {
    final list = widget.entries();
    final next = (_index + delta).clamp(0, list.length - 1);
    if (next == _index) return;
    _pages.animateToPage(
      next,
      duration: reduceMotion(context)
          ? const Duration(milliseconds: 1)
          : const Duration(milliseconds: 240),
      curve: Curves.easeOut,
    );
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
    } else if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.pageDown) {
      _go(1);
    } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.pageUp) {
      _go(-1);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.entries();
    if (list.isEmpty) return const Scaffold(backgroundColor: Colors.black);
    final index = _index.clamp(0, list.length - 1);
    final current = list[index];
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _key,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(children: [
          Positioned.fill(
            child: PageView.builder(
              controller: _pages,
              itemCount: list.length,
              // Pinching must not turn the page.
              physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
              onPageChanged: (i) {
                setState(() {
                  _index = i;
                  _zoomed = false;
                });
                // Warm the neighbours so the next swipe is instant.
                final l = widget.entries();
                for (final n in [i - 1, i + 1]) {
                  if (n >= 0 && n < l.length) widget.drive.prefetchPreview(l[n]);
                }
              },
              itemBuilder: (context, i) => _ViewerPage(
                key: ValueKey(list[i].id),
                drive: widget.drive,
                entry: list[i],
                onTap: () => setState(() => _chrome = !_chrome),
                onZoomChanged: (z) {
                  if (z != _zoomed && i == _index) setState(() => _zoomed = z);
                },
                onPlay: () => widget.onOpenExternally(list[i]),
              ),
            ),
          ),
          // Arrows for a mouse.
          if (list.length > 1) ...[
            if (index > 0)
              _EdgeButton(
                alignment: Alignment.centerLeft,
                icon: Icons.chevron_left,
                tooltip: 'Previous',
                visible: _chrome,
                onPressed: () => _go(-1),
              ),
            if (index < list.length - 1)
              _EdgeButton(
                alignment: Alignment.centerRight,
                icon: Icons.chevron_right,
                tooltip: 'Next',
                visible: _chrome,
                onPressed: () => _go(1),
              ),
          ],
          // Top bar.
          AnimatedPositioned(
            duration: const Duration(milliseconds: 180),
            top: _chrome ? 0 : -120,
            left: 0,
            right: 0,
            child: _TopBar(
              entry: current,
              position: '${index + 1} of ${list.length}',
              onClose: () => Navigator.of(context).maybePop(),
              onSave: () => widget.onSave(current),
              onDelete: () => widget.onDelete(current),
              onInfo: () => _info(current),
              onOpen: categoryOf(current.name) == 'videos'
                  ? () => widget.onOpenExternally(current)
                  : null,
            ),
          ),
        ]),
      ),
    );
  }

  void _info(DriveEntry e) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(e.name, overflow: TextOverflow.ellipsis),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          _row('Size', _size(e.size)),
          _row('Added', e.uploadedAt.length >= 10 ? e.uploadedAt.substring(0, 10) : e.uploadedAt),
          _row('Folder', e.folder.isEmpty ? 'Top level' : e.folder),
          _row('Protection', e.encrypted ? 'Encrypted' : 'Not encrypted'),
          _row('Copies', e.mirrorMsgIds.isNotEmpty ? 'Vault and mirror' : 'Vault only'),
        ]),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        ],
      ),
    );
  }

  Widget _row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 92, child: Text(k, style: const TextStyle(fontWeight: FontWeight.w600))),
          Expanded(child: Text(v)),
        ]),
      );
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.entry,
    required this.position,
    required this.onClose,
    required this.onSave,
    required this.onDelete,
    required this.onInfo,
    this.onOpen,
  });
  final DriveEntry entry;
  final String position;
  final VoidCallback onClose, onSave, onDelete, onInfo;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 8, 16),
          child: Row(children: [
            IconButton(
              tooltip: 'Close',
              color: Colors.white,
              icon: const Icon(Icons.arrow_back),
              onPressed: onClose,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(entry.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                Text('$position  ·  ${_size(entry.size)}',
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ]),
            ),
            if (onOpen != null)
              IconButton(
                tooltip: 'Play',
                color: Colors.white,
                icon: const Icon(Icons.play_circle_outline),
                onPressed: onOpen,
              ),
            IconButton(
              tooltip: 'Details',
              color: Colors.white,
              icon: const Icon(Icons.info_outline),
              onPressed: onInfo,
            ),
            IconButton(
              tooltip: 'Save a copy',
              color: Colors.white,
              icon: const Icon(Icons.download_outlined),
              onPressed: onSave,
            ),
            IconButton(
              tooltip: 'Move to Trash',
              color: Colors.white,
              icon: const Icon(Icons.delete_outline),
              onPressed: onDelete,
            ),
          ]),
        ),
      ),
    );
  }
}

class _EdgeButton extends StatelessWidget {
  const _EdgeButton({
    required this.alignment,
    required this.icon,
    required this.tooltip,
    required this.visible,
    required this.onPressed,
  });
  final Alignment alignment;
  final IconData icon;
  final String tooltip;
  final bool visible;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    // Phones swipe; the arrows are for a mouse.
    if (MediaQuery.sizeOf(context).width < 700) return const SizedBox.shrink();
    return Align(
      alignment: alignment,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 180),
        opacity: visible ? 1 : 0,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: IconButton.filledTonal(
            tooltip: tooltip,
            iconSize: 32,
            icon: Icon(icon),
            onPressed: visible ? onPressed : null,
          ),
        ),
      ),
    );
  }
}

/// One photo or video, big. Pictures zoom by double-click or double-tap,
/// pinch, or Ctrl and the wheel.
class _ViewerPage extends StatefulWidget {
  const _ViewerPage({
    super.key,
    required this.drive,
    required this.entry,
    required this.onTap,
    required this.onZoomChanged,
    required this.onPlay,
  });
  final DriveController drive;
  final DriveEntry entry;
  final VoidCallback onTap;
  final ValueChanged<bool> onZoomChanged;
  final VoidCallback onPlay;

  @override
  State<_ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<_ViewerPage> {
  final _transform = TransformationController();
  Future<Uint8List>? _future;
  Offset _doubleTapAt = Offset.zero;

  bool get _video => categoryOf(widget.entry.name) == 'videos';

  @override
  void initState() {
    super.initState();
    if (!_video) _future = widget.drive.previewBytes(widget.entry);
    _transform.addListener(() {
      widget.onZoomChanged(_transform.value.getMaxScaleOnAxis() > 1.02);
    });
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _toggleZoom() {
    if (_transform.value.getMaxScaleOnAxis() > 1.02) {
      _transform.value = Matrix4.identity();
    } else {
      const scale = 2.5;
      final p = _doubleTapAt;
      _transform.value = Matrix4.identity()
        ..translateByDouble(-p.dx * (scale - 1), -p.dy * (scale - 1), 0, 1)
        ..scaleByDouble(scale, scale, 1, 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final thumb = widget.drive.thumbOf(widget.entry);
    if (_video) {
      return GestureDetector(
        onTap: widget.onTap,
        child: Stack(alignment: Alignment.center, fit: StackFit.expand, children: [
          if (thumb != null) Image.memory(thumb, fit: BoxFit.contain),
          Center(
            child: IconButton.filled(
              tooltip: 'Play',
              iconSize: 56,
              icon: const Icon(Icons.play_arrow),
              onPressed: widget.onPlay,
            ),
          ),
        ]),
      );
    }
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (context, snap) {
        if (snap.hasData) {
          return GestureDetector(
            onTap: widget.onTap,
            onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
            onDoubleTap: _toggleZoom,
            child: InteractiveViewer(
              transformationController: _transform,
              minScale: 1,
              maxScale: 8,
              child: SizedBox.expand(
                child: Image.memory(
                  snap.data!,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                ),
              ),
            ),
          );
        }
        if (snap.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                '${snap.error}',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70),
              ),
            ),
          );
        }
        // The small picture shows at once while the sharp one arrives.
        return GestureDetector(
          onTap: widget.onTap,
          child: Stack(alignment: Alignment.center, fit: StackFit.expand, children: [
            if (thumb != null) Image.memory(thumb, fit: BoxFit.contain),
            const Center(child: CircularProgressIndicator()),
          ]),
        );
      },
    );
  }
}
