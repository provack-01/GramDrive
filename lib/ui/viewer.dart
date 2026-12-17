import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import 'album_dialogs.dart';
import 'media_actions.dart';
import 'photo_edit_page.dart';
import '../media/photo_edit.dart';
import 'theme.dart';
import 'versions_dialog.dart';
import 'video_page.dart';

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
      // Not opaque, so the background can fade while a picture is dragged away.
      opaque: false,
      barrierColor: Colors.transparent,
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

  /// A video that is paused keeps its buttons on screen.
  bool _hold = false;
  Timer? _hideTimer;
  DateTime _lastHover = DateTime.fromMillisecondsSinceEpoch(0);
  double _dragY = 0;
  final _focus = FocusNode();
  Timer? _slides;

  /// How long the buttons stay before they fade away by themselves.
  static const _linger = Duration(seconds: 3);

  @override
  void initState() {
    super.initState();
    widget.drive.addListener(_onDrive);
    _applySystemBars();
    _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _slides?.cancel();
    widget.drive.removeListener(_onDrive);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _pages.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Like a gallery: the phone's own bars go away with the buttons.
  void _applySystemBars() {
    SystemChrome.setEnabledSystemUIMode(
      _chrome ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
    );
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!_chrome || _hold) return;
    _hideTimer = Timer(_linger, () {
      if (!mounted || _hold) return;
      setState(() => _chrome = false);
      _applySystemBars();
    });
  }

  void _showChrome() {
    if (!_chrome) {
      setState(() => _chrome = true);
      _applySystemBars();
    }
    _scheduleHide();
  }

  void _toggleChrome() {
    setState(() => _chrome = !_chrome);
    _applySystemBars();
    _scheduleHide();
  }

  void _setHold(bool hold) {
    if (_hold == hold) return;
    _hold = hold;
    if (hold) {
      _hideTimer?.cancel();
      if (!_chrome && mounted) {
        setState(() => _chrome = true);
        _applySystemBars();
      }
    } else {
      _scheduleHide();
    }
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
      _showChrome();
      return KeyEventResult.ignored;
    }
    _showChrome();
    return KeyEventResult.handled;
  }

  /// Moves on by itself every few seconds, with the buttons out of the way.
  /// Videos are skipped past quickly; a touch stops it.
  void _startSlideshow() {
    _slides?.cancel();
    setState(() => _chrome = false);
    _applySystemBars();
    _slides = Timer.periodic(const Duration(seconds: 4), (_) {
      final list = widget.entries();
      if (_index >= list.length - 1) {
        _stopSlideshow();
        return;
      }
      _go(1);
    });
    setState(() {});
  }

  void _stopSlideshow() {
    if (_slides == null) return;
    _slides!.cancel();
    _slides = null;
    if (mounted) setState(() {});
  }

  Future<void> _more(String action, DriveEntry e) async {
    switch (action) {
      case 'info':
        _info(e);
      case 'save':
        widget.onSave(e);
      case 'archive':
        await widget.drive.setArchived([e.id], !e.archived);
        if (mounted) {
          toast(context, e.archived ? 'Archived. It is hidden from the timeline.' : 'Brought back to the timeline.');
        }
      case 'slideshow':
        _startSlideshow();
      case 'edit':
        Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => PhotoEditPage(drive: widget.drive, entry: e),
        ));
      case 'offline':
        if (widget.drive.isChosenOffline(e)) {
          await widget.drive.removeOffline([e.id]);
          if (mounted) toast(context, 'Removed from this device. It is still in your drive.');
        } else {
          await widget.drive.keepOffline([e.id]);
          if (mounted) toast(context, 'Saving on this device…');
        }
    }
  }

  Future<void> _album(DriveEntry e) async {
    final name = await pickAlbum(context, widget.drive);
    if (name == null) return;
    await widget.drive.addToAlbum([e.id], name);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Added to "$name"')));
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.entries();
    if (list.isEmpty) return const Scaffold(backgroundColor: Colors.black);
    final index = _index.clamp(0, list.length - 1);
    final current = list[index];
    final fade = (1 - (_dragY.abs() / 360)).clamp(0.0, 1.0);
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _key,
      child: Scaffold(
        backgroundColor: Colors.black.withValues(alpha: fade),
        body: Listener(
          onPointerDown: (_) => _stopSlideshow(),
          child: MouseRegion(
          // A mouse that moves brings the buttons back, like a video player.
          onHover: (_) {
            final now = DateTime.now();
            if (now.difference(_lastHover) > const Duration(milliseconds: 300)) {
              _lastHover = now;
              _showChrome();
            }
          },
          child: Stack(children: [
            Positioned.fill(
              child: GestureDetector(
                // Drag a picture down (or up) to close it, as in a gallery.
                onVerticalDragUpdate: _zoomed
                    ? null
                    : (d) => setState(() => _dragY += d.delta.dy),
                onVerticalDragEnd: _zoomed
                    ? null
                    : (d) {
                        final fast = (d.primaryVelocity ?? 0).abs() > 900;
                        if (_dragY.abs() > 120 || fast) {
                          Navigator.of(context).maybePop();
                        } else {
                          setState(() => _dragY = 0);
                        }
                      },
                child: Transform.translate(
                  offset: Offset(0, _dragY),
                  child: PageView.builder(
                    controller: _pages,
                    itemCount: list.length,
                    // Pinching must not turn the page.
                    physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
                    onPageChanged: (i) {
                      setState(() {
                        _index = i;
                        _zoomed = false;
                        _hold = false;
                      });
                      _scheduleHide();
                      // Warm the neighbours so the next swipe is instant.
                      final l = widget.entries();
                      for (final n in [i - 1, i + 1]) {
                        if (n >= 0 && n < l.length) widget.drive.prefetchPreview(l[n]);
                      }
                    },
                    itemBuilder: (context, i) {
                      final e = list[i];
                      if (categoryOf(e.name) == 'videos') {
                        return VideoPage(
                          key: ValueKey(e.id),
                          drive: widget.drive,
                          entry: e,
                          active: i == _index,
                          chromeVisible: _chrome,
                          onTap: _toggleChrome,
                          onHoldChrome: (h) {
                            if (i == _index) _setHold(h);
                          },
                          onOpenExternally: () => widget.onOpenExternally(e),
                        );
                      }
                      return _ViewerPage(
                        key: ValueKey(e.id),
                        drive: widget.drive,
                        entry: e,
                        onTap: _toggleChrome,
                        onZoomChanged: (z) {
                          if (z != _zoomed && i == _index) {
                            setState(() => _zoomed = z);
                            if (z) _hideTimer?.cancel();
                          }
                        },
                      );
                    },
                  ),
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
              top: _chrome ? 0 : -140,
              left: 0,
              right: 0,
              child: _TopBar(
                entry: current,
                position: '${index + 1} of ${list.length}',
                onClose: () => Navigator.of(context).maybePop(),
              ),
            ),
            // Bottom actions.
            AnimatedPositioned(
              duration: const Duration(milliseconds: 180),
              bottom: _chrome ? 0 : -140,
              left: 0,
              right: 0,
              child: _BottomBar(
                favorite: current.favorite,
                onFavorite: () =>
                    widget.drive.setFavorite([current.id], !current.favorite),
                onAlbum: () => _album(current),
                onShare: () => shareCopy(context, widget.drive, current),
                onDelete: () => widget.onDelete(current),
                archived: current.archived,
                kept: widget.drive.isChosenOffline(current),
                canEdit: canEdit(current.name),
                onMore: (a) => _more(a, current),
              ),
            ),
          ]),
        ),
        ),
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
          if (e.takenAt != null && e.takenAt!.length >= 10)
            _row('Taken', e.takenAt!.substring(0, 10)),
          _row('Added', e.uploadedAt.length >= 10 ? e.uploadedAt.substring(0, 10) : e.uploadedAt),
          if (e.albums.isNotEmpty) _row('Albums', e.albums.join(', ')),
          _row('Folder', e.folder.isEmpty ? 'Top level' : e.folder),
          _row('Protection', e.encrypted ? 'Encrypted' : 'Not encrypted'),
          _row('Copies', e.mirrorMsgIds.isNotEmpty ? 'Vault and mirror' : 'Vault only'),
          _row('On this device',
              widget.drive.isKeptOffline(e) ? 'Yes, opens without the internet' : 'No'),
          _row('Versions', '${widget.drive.versionsOfEntry(e).length}'),
        ]),
        actions: [
          if (widget.drive.versionsOfEntry(e).length > 1)
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                showVersions(this.context, widget.drive, e, onSave: widget.onSave);
              },
              child: const Text('See versions'),
            ),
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
  });
  final DriveEntry entry;
  final String position;
  final VoidCallback onClose;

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
          padding: const EdgeInsets.fromLTRB(4, 4, 12, 20),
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
          ]),
        ),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  const _BottomBar({
    required this.favorite,
    required this.onFavorite,
    required this.onAlbum,
    required this.onShare,
    required this.onDelete,
    required this.archived,
    required this.kept,
    required this.canEdit,
    required this.onMore,
  });
  final bool favorite, archived, kept, canEdit;
  final VoidCallback onFavorite, onAlbum, onShare, onDelete;
  final ValueChanged<String> onMore;

  Widget _label(IconData icon, String label, {Color? color}) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, color: color ?? Colors.white),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(color: color ?? Colors.white70, fontSize: 11)),
        ]),
      );

  Widget _action(IconData icon, String label, VoidCallback onTap, {Color? color}) {
    return Expanded(
      child: Tooltip(
        message: label,
        child: InkResponse(onTap: onTap, radius: 36, child: _label(icon, label, color: color)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 24, 8, 4),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Row(children: [
                _action(
                  favorite ? Icons.star : Icons.star_border,
                  favorite ? 'Starred' : 'Star',
                  onFavorite,
                  color: favorite ? const Color(0xFFFFC107) : null,
                ),
                _action(Icons.photo_album_outlined, 'Album', onAlbum),
                _action(Icons.ios_share, 'Share', onShare),
                _action(Icons.delete_outline, 'Trash', onDelete),
                Expanded(
                  child: PopupMenuButton<String>(
                    tooltip: 'More',
                    onSelected: onMore,
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'info', child: Text('Details')),
                      const PopupMenuItem(value: 'save', child: Text('Save a copy')),
                      PopupMenuItem(
                        value: 'archive',
                        child: Text(archived ? 'Bring back to the timeline' : 'Archive (hide from timeline)'),
                      ),
                      if (canEdit) const PopupMenuItem(value: 'edit', child: Text('Edit photo')),
                      const PopupMenuItem(value: 'slideshow', child: Text('Slideshow')),
                      PopupMenuItem(
                        value: 'offline',
                        child: Text(kept ? 'Remove from this device' : 'Keep on this device'),
                      ),
                    ],
                    child: _label(Icons.more_horiz, 'More'),
                  ),
                ),
              ]),
            ),
          ),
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
  });
  final DriveController drive;
  final DriveEntry entry;
  final VoidCallback onTap;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<_ViewerPage> {
  final _transform = TransformationController();
  Future<Uint8List>? _future;
  Offset _doubleTapAt = Offset.zero;

  bool _zoomedHere = false;

  @override
  void initState() {
    super.initState();
    _future = widget.drive.previewBytes(widget.entry);
    _transform.addListener(() {
      final z = _transform.value.getMaxScaleOnAxis() > 1.02;
      if (z == _zoomedHere) return;
      // One finger only moves the picture once it is zoomed in. Until then
      // it belongs to the page swipe.
      setState(() => _zoomedHere = z);
      widget.onZoomChanged(z);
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
              panEnabled: _zoomedHere,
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
