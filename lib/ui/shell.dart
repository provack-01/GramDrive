import 'package:flutter_animate/flutter_animate.dart';
import 'package:material_ui/material_ui.dart';

import '../drive/delete_guard.dart';
import '../drive/drive_controller.dart';
import 'theme.dart';
import 'transfers.dart';

class ShellDestination {
  const ShellDestination(this.label, this.icon, this.selectedIcon, {this.title});
  final String label;
  final IconData icon;
  final IconData selectedIcon;

  /// A heading shown above the page. Null for pages with their own toolbar.
  final String? title;
}

/// The frame around every screen: a navigation rail on wide windows, a bar
/// at the bottom on narrow ones. Every page stays alive while hidden, so
/// switching sections never loses where you were.
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.drive,
    required this.destinations,
    required this.pages,
    this.index = 0,
    this.onIndexChanged,
  });

  final DriveController drive;
  final List<ShellDestination> destinations;
  final List<Widget> pages;
  final int index;
  final ValueChanged<int>? onIndexChanged;

  @override
  State<AppShell> createState() => AppShellState();
}

class AppShellState extends State<AppShell> with SingleTickerProviderStateMixin {
  late int _index = widget.index;
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: 1,
  );

  BulkTrash? _shownBulk;

  /// Shows "N files moved to the Trash: Undo" when a big batch goes there,
  /// whether from the app or from the drive in This PC.
  void _watchTrash() {
    final bulk = widget.drive.lastBulkTrash;
    if (bulk == null || identical(bulk, _shownBulk)) return;
    _shownBulk = bulk;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(
      duration: const Duration(seconds: 12),
      content: Text('${bulk.ids.length} files moved to the Trash'),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: widget.drive.undoBulkTrash,
      ),
    ));
  }

  @override
  void initState() {
    super.initState();
    widget.drive.addListener(_watchTrash);
  }

  @override
  void dispose() {
    widget.drive.removeListener(_watchTrash);
    _fade.dispose();
    super.dispose();
  }

  void select(int i) {
    if (i == _index) return;
    setState(() => _index = i);
    if (reduceMotion(context)) {
      _fade.value = 1;
    } else {
      _fade.forward(from: 0);
    }
    widget.onIndexChanged?.call(i);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 760;
      final content = _content(context, wide);
      if (wide) {
        return Scaffold(
          body: Row(children: [
            NavigationRail(
              selectedIndex: _index,
              onDestinationSelected: select,
              labelType: NavigationRailLabelType.all,
              leading: Padding(
                padding: const EdgeInsets.fromLTRB(0, 20, 0, 16),
                child: _Logo(color: scheme.primary),
              ),
              destinations: [
                for (final d in widget.destinations)
                  NavigationRailDestination(
                    icon: Icon(d.icon),
                    selectedIcon: Icon(d.selectedIcon),
                    label: Text(d.label),
                  ),
              ],
            ),
            VerticalDivider(width: 1, color: scheme.outlineVariant),
            Expanded(child: content),
          ]),
        );
      }
      return Scaffold(
        body: SafeArea(bottom: false, child: content),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _index,
          onDestinationSelected: select,
          destinations: [
            for (final d in widget.destinations)
              NavigationDestination(
                icon: Icon(d.icon),
                selectedIcon: Icon(d.selectedIcon),
                label: d.label,
              ),
          ],
        ),
      );
    });
  }

  Widget _content(BuildContext context, bool wide) {
    final destination = widget.destinations[_index];
    return Stack(children: [
      Column(children: [
        if (destination.title != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(destination.title!,
                  style: Theme.of(context).textTheme.headlineSmall),
            ),
          ),
        Expanded(
          child: FadeTransition(
            opacity: CurvedAnimation(parent: _fade, curve: Curves.easeOut),
            child: IndexedStack(index: _index, children: widget.pages),
          ),
        ),
      ]),
      Positioned(
        left: 16,
        right: 16,
        bottom: wide ? 20 : 88,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: UploadPill(
            drive: widget.drive,
            onTap: () => showTransfers(context, widget.drive),
          ),
        ),
      ),
    ]);
  }
}

class _Logo extends StatelessWidget {
  const _Logo({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(Icons.cloud_done_outlined, color: color),
      ),
    ]);
  }
}

/// A small floating summary of what is uploading, shown on every screen.
/// It appears while files are being sent and goes away when the queue is
/// empty. Tapping it opens the upload screen.
class UploadPill extends StatelessWidget {
  const UploadPill({super.key, required this.drive, required this.onTap});
  final DriveController drive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: drive,
      builder: (context, _) {
        final active = drive.queue
            .where((i) =>
                i.status != ItemStatus.done && !i.cancelled)
            .toList();
        if (active.isEmpty) return const SizedBox.shrink();
        final current = active.firstWhere(
          (i) => i.status == ItemStatus.uploading || i.status == ItemStatus.mirroring,
          orElse: () => active.first,
        );
        final scheme = Theme.of(context).colorScheme;
        final working = drive.running;
        final pill = Material(
          color: scheme.surfaceContainerHigh,
          elevation: 6,
          shadowColor: Colors.black54,
          borderRadius: BorderRadius.circular(28),
          child: InkWell(
            borderRadius: BorderRadius.circular(28),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460, minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      value: working && current.progress > 0 ? current.progress : null,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      working
                          ? 'Uploading ${active.length} '
                              '${active.length == 1 ? 'file' : 'files'}'
                              ' · ${current.name}'
                          : drive.holdReason.isNotEmpty
                              ? '${active.length} waiting · ${drive.holdReason}'
                              : '${active.length} waiting · tap to continue',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ]),
              ),
            ),
          ),
        );
        // Announced to screen readers when it changes; still when motion is reduced.
        return Semantics(
          liveRegion: true,
          child: reduceMotion(context)
              ? pill
              : pill.animate().fadeIn(duration: 200.ms).slideY(begin: 0.4, end: 0, duration: 220.ms),
        );
      },
    );
  }
}
