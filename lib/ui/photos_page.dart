import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import '../drive/memories.dart';
import '../drive/timeline.dart';
import 'album_dialogs.dart';
import 'media_actions.dart';
import 'sections.dart';
import 'theme.dart';
import 'viewer.dart';

enum _Section { timeline, starred, albums, archive }

/// Pictures and videos by date, your starred ones, and your albums.
class PhotosPage extends StatefulWidget {
  const PhotosPage({super.key, required this.drive});
  final DriveController drive;

  @override
  State<PhotosPage> createState() => _PhotosPageState();
}

class _PhotosPageState extends State<PhotosPage> {
  DriveController get d => widget.drive;

  _Section section = _Section.timeline;

  /// The album being looked at, if any.
  String? album;
  final selected = <String>{};
  final _scroll = ScrollController();

  // The scroll bar's bubble.
  bool _scrubbing = false;
  String _bubble = '';
  double _scrubY = 0;

  static const _gap = 2.0;
  static const _headerHeight = 48.0;
  static const _memoriesHeight = 196.0;
  static const _memoryWidth = 148.0;
  static const _shortMonths = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  @override
  void initState() {
    super.initState();
    // Both share one "already working" flag, so run them one after another
    // instead of together, or the second would just see itself as busy.
    WidgetsBinding.instance.addPostFrameCallback(
        (_) async => d.buildThumbnails().then((_) => d.buildVideoThumbnails()));
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  List<DriveEntry> _current() {
    final base = switch (section) {
      _Section.timeline => d.mediaEntries,
      _Section.starred => d.favorites,
      _Section.albums =>
        album == null ? const <DriveEntry>[] : d.inAlbum(album!),
      _Section.archive => d.archivedMedia,
    };
    return base.toList();
  }

  void _open(DriveEntry e, List<DriveEntry> flat, {List<DriveEntry>? only}) {
    if (selected.isNotEmpty) {
      _toggle(e);
      return;
    }
    final at = (only ?? flat).indexWhere((x) => x.id == e.id);
    showMediaViewer(
      context,
      drive: d,
      // Read again each time: a file may be starred or removed while open.
      entries: () => only != null
          ? [
              for (final x in only)
                if (x.trashedAt == null) x,
            ]
          : [for (final g in groupByDay(_current())) ...g.items],
      initialIndex: at < 0 ? 0 : at,
      onSave: (x) => saveCopy(context, d, x),
      onDelete: (x) => trashWithConfirm(context, d, {x.id}),
      onOpenExternally: (x) => openWithOtherApp(context, d, x),
    );
  }

  void _toggle(DriveEntry e) {
    HapticFeedback.selectionClick();
    setState(() {
      if (!selected.remove(e.id)) selected.add(e.id);
    });
  }

  void _toggleDay(DayGroup g) {
    setState(() {
      final all = g.items.every((e) => selected.contains(e.id));
      for (final e in g.items) {
        all ? selected.remove(e.id) : selected.add(e.id);
      }
    });
  }

  // ---- Layout maths, shared by the grid and the scroll bar ---------------

  ({int cols, double tile}) _grid(double width) {
    final max = width >= 700 ? 150.0 : 120.0;
    final cols = (width / (max + _gap)).ceil().clamp(1, 20);
    final tile = (width - _gap * (cols - 1)) / cols;
    return (cols: cols, tile: tile);
  }

  double _groupExtent(DayGroup g, double width) {
    final grid = _grid(width);
    final rows = (g.items.length / grid.cols).ceil();
    return _headerHeight + rows * grid.tile + (rows - 1) * _gap + 8;
  }

  // ---- Build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: d,
      builder: (context, _) {
        if (!d.isSetUp) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('Set up or recover the drive first.'),
            ),
          );
        }
        return PopScope(
          canPop: selected.isEmpty && album == null,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            setState(() {
              if (selected.isNotEmpty) {
                selected.clear();
              } else {
                album = null;
              }
            });
          },
          child: Column(
            children: [
              selected.isEmpty ? _header() : _selectionHeader(),
              Expanded(
                child: RefreshIndicator(onRefresh: _refresh, child: _body()),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Pulling down checks Telegram for anything new, the same as "Sync with
  /// Telegram" in Settings.
  Future<void> _refresh() async {
    final message = await d.syncIndex();
    if (mounted) toast(context, message);
  }

  Widget _header() {
    final title = switch (section) {
      _Section.timeline => 'Photos',
      _Section.starred => 'Starred',
      _Section.albums => album ?? 'Albums',
      _Section.archive => 'Archive',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: PageHeader(
            title,
            subtitle: switch (section) {
              _Section.timeline => 'Your pictures and videos, newest first.',
              _Section.starred => 'The ones you marked with a star.',
              _Section.albums =>
                album == null
                    ? 'Groups of your own. They only list files; nothing is moved.'
                    : null,
              _Section.archive => 'Kept safe, but hidden from the timeline.',
            },
            leading: album != null
                ? IconButton(
                    tooltip: 'Back to albums',
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () => setState(() => album = null),
                  )
                : null,
            trailing: album != null
                ? PopupMenuButton<String>(
                    tooltip: 'Album options',
                    onSelected: _albumMenu,
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'rename',
                        child: Text('Rename album'),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete album (keeps the files)'),
                      ),
                    ],
                  )
                : null,
          ),
        ),
        if (album == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: SegmentedButton<_Section>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: _Section.timeline,
                  icon: Icon(Icons.photo_library_outlined),
                  label: Text('Timeline'),
                ),
                ButtonSegment(
                  value: _Section.starred,
                  icon: Icon(Icons.star_border),
                  label: Text('Starred'),
                ),
                ButtonSegment(
                  value: _Section.albums,
                  icon: Icon(Icons.photo_album_outlined),
                  label: Text('Albums'),
                ),
                ButtonSegment(
                  value: _Section.archive,
                  icon: Icon(Icons.archive_outlined),
                  label: Text('Archive'),
                ),
              ],
              selected: {section},
              onSelectionChanged: (s) => setState(() {
                section = s.first;
                selected.clear();
              }),
            ),
          ),
      ],
    );
  }

  Future<void> _albumMenu(String action) async {
    final name = album!;
    if (action == 'rename') {
      final to = await askForText(
        context,
        title: 'Rename album',
        label: 'Album name',
        initial: name,
        action: 'Rename',
      );
      if (to == null || to.trim().isEmpty) return;
      await d.renameAlbum(name, to.trim());
      if (mounted) setState(() => album = to.trim());
    } else if (action == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Delete the album "$name"?'),
          content: const Text(
            'The pictures and videos stay in your drive. '
            'Only the album is removed.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete album'),
            ),
          ],
        ),
      );
      if (ok == true) {
        await d.deleteAlbum(name);
        if (mounted) setState(() => album = null);
      }
    }
  }

  Widget _selectionHeader() {
    final scheme = Theme.of(context).colorScheme;
    final all = d.state.entries.where((e) => selected.contains(e.id)).toList();
    final allStarred = all.isNotEmpty && all.every((e) => e.favorite);
    return Material(
      color: scheme.secondaryContainer,
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 56,
          child: Row(
            children: [
              IconButton(
                tooltip: 'Clear selection',
                icon: const Icon(Icons.close),
                onPressed: () => setState(selected.clear),
              ),
              Text(
                '${selected.length} selected',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Spacer(),
              IconButton(
                tooltip: allStarred ? 'Remove star' : 'Star',
                icon: Icon(allStarred ? Icons.star : Icons.star_border),
                onPressed: () async {
                  await d.setFavorite(selected, !allStarred);
                  if (mounted) setState(selected.clear);
                },
              ),
              IconButton(
                tooltip: 'Add to album',
                icon: const Icon(Icons.photo_album_outlined),
                onPressed: () async {
                  final name = await pickAlbum(context, d);
                  if (name == null) return;
                  await d.addToAlbum(selected, name);
                  if (!mounted) return;
                  toast(context, 'Added to "$name"');
                  setState(selected.clear);
                },
              ),
              if (section == _Section.albums && album != null)
                IconButton(
                  tooltip: 'Remove from this album',
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: () async {
                    await d.removeFromAlbum(selected, album!);
                    if (mounted) setState(selected.clear);
                  },
                ),
              IconButton(
                tooltip: section == _Section.archive
                    ? 'Bring back to the timeline'
                    : 'Archive',
                icon: Icon(
                  section == _Section.archive
                      ? Icons.unarchive_outlined
                      : Icons.archive_outlined,
                ),
                onPressed: () async {
                  await d.setArchived(selected, section != _Section.archive);
                  if (mounted) setState(selected.clear);
                },
              ),
              IconButton(
                tooltip: 'Move to Trash',
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  final ok = await trashWithConfirm(context, d, {...selected});
                  if (ok && mounted) setState(selected.clear);
                },
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (section == _Section.albums && album == null) return _albums();
    final items = _current();
    if (items.isEmpty) {
      return _empty(switch (section) {
        _Section.timeline => (
          'No pictures or videos yet',
          'Upload some and they show up here by date.',
        ),
        _Section.starred => (
          'Nothing starred',
          'Open a picture and tap the star to keep it close.',
        ),
        _Section.albums => (
          'This album is empty',
          'Select pictures anywhere and choose Add to album.',
        ),
        _Section.archive => (
          'Nothing archived',
          'Archive screenshots and clutter to keep them out of the timeline.',
        ),
      });
    }
    return _timeline(items);
  }

  Widget _empty((String, String) text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.photo_library_outlined,
            size: 48,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Text(text.$1, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(text.$2, textAlign: TextAlign.center),
        ],
      ),
    ),
  );

  // ---- Timeline -------------------------------------------------------------

  Widget _timeline(List<DriveEntry> items) {
    final groups = groupByDay(items);
    final flat = [for (final g in groups) ...g.items];
    final marks = monthMarks(groups);
    final now = DateTime.now();
    final memories = section == _Section.timeline && album == null
        ? memoriesFor(d.mediaEntries, now)
        : const <Memory>[];
    final stripHeight = memories.isEmpty ? 0.0 : _memoriesHeight;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth - 28; // room for the scroll bar
        final grid = _grid(width);
        final offsets = <double>[];
        var total = stripHeight;
        for (final g in groups) {
          offsets.add(total);
          total += _groupExtent(g, width);
        }
        return Stack(
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 28),
              child: CustomScrollView(
                controller: _scroll,
                cacheExtent: 600,
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  if (memories.isNotEmpty)
                    SliverToBoxAdapter(child: _memoriesStrip(memories)),
                  for (final g in groups) ...[
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: _headerHeight,
                        child: InkWell(
                          onTap: selected.isEmpty ? null : () => _toggleDay(g),
                          onLongPress: () => _toggleDay(g),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    dayLabel(g.day, now),
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleSmall
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                ),
                                Text(
                                  '${g.items.length}',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: grid.cols,
                        mainAxisSpacing: _gap,
                        crossAxisSpacing: _gap,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, i) => _tile(g.items[i], flat),
                        childCount: g.items.length,
                      ),
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 8)),
                  ],
                  const SliverToBoxAdapter(child: SizedBox(height: 96)),
                ],
              ),
            ),
            if (marks.length > 1)
              _scrollBar(box.maxHeight, marks, offsets, total),
          ],
        );
      },
    );
  }

  /// A thin bar at the edge: drag it to jump through the years.
  Widget _scrollBar(
    double height,
    List<MonthMark> marks,
    List<double> offsets,
    double total,
  ) {
    final scheme = Theme.of(context).colorScheme;
    void jump(double dy) {
      if (!_scroll.hasClients) return;
      final f = (dy / height).clamp(0.0, 1.0);
      final max = _scroll.position.maxScrollExtent;
      final target = (f * total).clamp(0.0, max);
      _scroll.jumpTo(target);
      var label = marks.first.label;
      for (final m in marks) {
        if (offsets[m.groupIndex] <= target + 1) label = m.label;
      }
      setState(() {
        _bubble = label;
        _scrubY = dy.clamp(0.0, height);
      });
    }

    return Positioned(
      right: 0,
      top: 0,
      bottom: 0,
      width: 28,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (d) {
          setState(() => _scrubbing = true);
          jump(d.localPosition.dy);
        },
        onVerticalDragUpdate: (d) => jump(d.localPosition.dy),
        onVerticalDragEnd: (_) => setState(() => _scrubbing = false),
        onTapDown: (d) => jump(d.localPosition.dy),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Center(
              child: Container(
                width: 4,
                margin: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(
                  color: scheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            if (_scrubbing)
              Positioned(
                right: 36,
                top: math.max(0, _scrubY - 18),
                child: Material(
                  color: scheme.inverseSurface,
                  borderRadius: BorderRadius.circular(18),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Text(
                      _bubble,
                      style: TextStyle(
                        color: scheme.onInverseSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            if (_scrubbing)
              Positioned(
                right: 6,
                top: math.max(0, _scrubY - 10),
                child: Container(
                  width: 16,
                  height: 20,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _tile(DriveEntry e, List<DriveEntry> flat) {
    final scheme = Theme.of(context).colorScheme;
    final thumb = d.thumbOf(e);
    final video = categoryOf(e.name) == 'videos';
    final isSelected = selected.contains(e.id);
    return Semantics(
      button: true,
      selected: isSelected,
      label:
          '${e.name}${video ? ', video' : ''}${e.favorite ? ', starred' : ''}',
      child: GestureDetector(
        onTap: () => _open(e, flat),
        onLongPress: () => _toggle(e),
        onSecondaryTap: () => _toggle(e),
        child: _HoverLift(
          scale: 1.04,
          borderRadius: BorderRadius.circular(6),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: scheme.surfaceContainerHighest),
              if (thumb != null)
                Image.memory(
                  thumb,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  cacheWidth: 400,
                )
              else
                Center(
                  child: Icon(
                    video ? Icons.videocam : Icons.image,
                    color: scheme.outline,
                  ),
                ),
              if (video)
                const Positioned(
                  right: 6,
                  bottom: 6,
                  child: Icon(
                    Icons.play_circle_fill,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
              if (e.favorite)
                const Positioned(
                  left: 6,
                  bottom: 6,
                  child: Icon(Icons.star, color: Color(0xFFFFC107), size: 18),
                ),
              if (isSelected)
                ColoredBox(
                  color: scheme.primary.withValues(alpha: 0.35),
                  child: const Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: EdgeInsets.all(6),
                      child: Icon(Icons.check_circle, color: Colors.white),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _monthYear(DateTime d) => '${_shortMonths[d.month - 1]} ${d.year}';

  /// "Dec 2025" for a memory clustered in one month, else "Dec 2024 – Jan 2025".
  String _memorySpan(Memory m) {
    final earliest = dayOf(m.items.last);
    final latest = dayOf(m.items.first);
    if (earliest.year == latest.year && earliest.month == latest.month) {
      return _monthYear(latest);
    }
    return '${_monthYear(earliest)} – ${_monthYear(latest)}';
  }

  Widget _memoriesStrip(List<Memory> memories) {
    return SizedBox(
      height: _memoriesHeight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            child: Text(
              'On this day',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final m in memories)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: _HoverLift(
                      child: _MemoryCard(
                        title: m.title,
                        subtitle: _memorySpan(m),
                        thumb: d.thumbOf(m.items.first),
                        width: _memoryWidth,
                        onTap: () =>
                            _open(m.items.first, m.items, only: m.items),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  // ---- Albums ---------------------------------------------------------------

  Widget _albums() {
    final names = d.albumList;
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.tonalIcon(
            icon: const Icon(Icons.add),
            label: const Text('New album'),
            onPressed: () async {
              final name = await askForText(
                context,
                title: 'New album',
                label: 'Album name',
                action: 'Create',
              );
              if (name != null && name.trim().isNotEmpty) {
                await d.createAlbum(name);
              }
            },
          ),
        ),
        const SizedBox(height: 12),
        if (names.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'No albums yet. Make one, then select pictures anywhere and '
              'choose Add to album.',
              style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.7)),
            ),
          )
        else
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [for (final n in names) _albumCard(n)],
          ),
      ],
    );
  }

  Widget _albumCard(String name) {
    final scheme = Theme.of(context).colorScheme;
    final items = d.inAlbum(name).toList()
      ..sort((a, b) => b.shownAt.compareTo(a.shownAt));
    final cover = items.isEmpty ? null : d.thumbOf(items.first);
    return SizedBox(
      width: 160,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => album = name),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _HoverLift(
              borderRadius: BorderRadius.circular(16),
              shadow: true,
              child: AspectRatio(
                aspectRatio: 1,
                child: ColoredBox(
                  color: scheme.surfaceContainerHighest,
                  child: cover != null
                      ? Image.memory(
                          cover,
                          fit: BoxFit.cover,
                          cacheWidth: 400,
                          gaplessPlayback: true,
                        )
                      : Icon(
                          Icons.photo_album_outlined,
                          size: 40,
                          color: scheme.outline,
                        ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            Text(
              '${items.length} item${items.length == 1 ? '' : 's'}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// A rounded, optionally shadowed card for "On this day": a cover photo,
/// a gradient for legibility, and the memory's title and date span.
class _MemoryCard extends StatelessWidget {
  const _MemoryCard({
    required this.title,
    required this.subtitle,
    required this.thumb,
    required this.width,
    required this.onTap,
  });
  final String title;
  final String subtitle;
  final Uint8List? thumb;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: width,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        elevation: 3,
        shadowColor: Colors.black.withValues(alpha: 0.4),
        child: InkWell(
          onTap: onTap,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: scheme.surfaceContainerHighest),
              if (thumb != null)
                Image.memory(
                  thumb!,
                  fit: BoxFit.cover,
                  cacheWidth: 300,
                  gaplessPlayback: true,
                ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Color(0xDD000000), Color(0x00000000)],
                    stops: [0.0, 0.65],
                  ),
                ),
              ),
              Positioned(
                left: 10,
                right: 10,
                bottom: 10,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.85),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Scales its child up slightly on mouse hover, a light desktop-native touch
/// for cards and tiles. Honours the system's reduce-motion setting.
class _HoverLift extends StatefulWidget {
  const _HoverLift({
    required this.child,
    this.scale = 1.03,
    this.borderRadius,
    this.shadow = false,
  });
  final Widget child;
  final double scale;
  final BorderRadius? borderRadius;
  final bool shadow;

  @override
  State<_HoverLift> createState() => _HoverLiftState();
}

class _HoverLiftState extends State<_HoverLift> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final radius = widget.borderRadius;
    Widget child = radius == null
        ? widget.child
        : ClipRRect(borderRadius: radius, child: widget.child);
    if (widget.shadow) {
      child = Container(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: _hover
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.25),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ]
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.12),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ],
        ),
        child: child,
      );
    }
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedScale(
        scale: _hover ? widget.scale : 1.0,
        duration: reduceMotion(context)
            ? Duration.zero
            : const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        child: child,
      ),
    );
  }
}
