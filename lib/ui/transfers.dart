import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';

String _size(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

String _duration(int seconds) {
  if (seconds < 60) return 'under a minute';
  if (seconds < 3600) return '${(seconds / 60).ceil()} min';
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  return m == 0 ? '$h h' : '$h h $m min';
}

/// Opens the detailed upload view.
Future<void> showTransfers(BuildContext context, DriveController drive) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 780),
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.92,
      child: TransfersSheet(drive: drive),
    ),
  );
}

/// A "files added" message with a button that opens the detailed view.
void announceQueued(BuildContext context, DriveController drive, int count) {
  if (count <= 0) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.hideCurrentSnackBar();
  messenger?.showSnackBar(SnackBar(
    duration: const Duration(seconds: 8),
    content: Text('$count ${count == 1 ? 'file' : 'files'} added to the upload queue'),
    action: SnackBarAction(
      label: 'View progress',
      onPressed: () => showTransfers(context, drive),
    ),
  ));
}

enum _Filter { all, active, waiting, done, failed }

class TransfersSheet extends StatefulWidget {
  const TransfersSheet({super.key, required this.drive});
  final DriveController drive;

  @override
  State<TransfersSheet> createState() => _TransfersSheetState();
}

class _TransfersSheetState extends State<TransfersSheet> {
  _Filter _filter = _Filter.all;
  Timer? _clock;
  final _samples = <(DateTime, double)>[];

  DriveController get d => widget.drive;

  @override
  void initState() {
    super.initState();
    // Once a second: note how many bytes are done, to work out the speed.
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final now = DateTime.now();
      _samples.add((now, d.queueDoneBytes));
      _samples.removeWhere((s) => now.difference(s.$1).inSeconds > 12);
      setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  /// Bytes per second over the last few seconds, or 0 when nothing moves.
  double get _speed {
    if (!d.running || _samples.length < 3) return 0;
    final first = _samples.first;
    final last = _samples.last;
    final seconds = last.$1.difference(first.$1).inMilliseconds / 1000;
    if (seconds < 2) return 0;
    final rate = (last.$2 - first.$2) / seconds;
    return rate > 0 ? rate : 0;
  }

  bool _isActive(UploadItem i) =>
      i.status == ItemStatus.uploading ||
      i.status == ItemStatus.mirroring ||
      i.status == ItemStatus.hashing;

  bool _matches(UploadItem i) => switch (_filter) {
        _Filter.all => true,
        _Filter.active => _isActive(i),
        _Filter.waiting => i.status == ItemStatus.queued || i.status == ItemStatus.paused,
        _Filter.done => i.status == ItemStatus.done,
        _Filter.failed => i.status == ItemStatus.failed,
      };

  String _word(UploadItem i) {
    if (i.status == ItemStatus.done) return i.detail.isEmpty ? 'Done' : i.detail;
    if (i.detail.isNotEmpty) return i.detail;
    return switch (i.status) {
      ItemStatus.queued => 'Waiting',
      ItemStatus.hashing => 'Checking the file',
      ItemStatus.uploading => 'Uploading',
      ItemStatus.mirroring => 'Copying to the mirror',
      ItemStatus.paused => 'Paused',
      ItemStatus.failed => 'Failed',
      ItemStatus.done => 'Done',
    };
  }

  Future<void> _confirmCancelAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancel all uploads?'),
        content: const Text(
            'Files already stored stay where they are. Everything waiting is removed from the queue.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep uploading'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Cancel all'),
          ),
        ],
      ),
    );
    if (ok == true) d.cancelAll();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: d,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final all = d.queue.where((i) => !i.cancelled).toList();
        final done = all.where((i) => i.status == ItemStatus.done).length;
        final failed = all.where((i) => i.status == ItemStatus.failed).length;
        final active = all.where(_isActive).length;
        final waiting = all
            .where((i) => i.status == ItemStatus.queued || i.status == ItemStatus.paused)
            .length;
        final total = d.queueTotalBytes;
        final sent = d.queueDoneBytes;
        final share = total == 0 ? 0.0 : (sent / total).clamp(0.0, 1.0);
        final speed = _speed;
        final remaining = total - sent;
        final eta = speed > 0 ? (remaining / speed).round() : null;
        final left = d.dailyCap - d.uploadedToday;
        final items = all.where(_matches).toList();

        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text('Uploads', style: Theme.of(context).textTheme.headlineSmall),
              ),
              IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ]),
            if (all.isEmpty)
              const Expanded(
                child: Center(
                  child: Text('Nothing is uploading. Added files appear here.'),
                ),
              )
            else ...[
              // ---- Overall ------------------------------------------------
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: scheme.primary.withValues(alpha: 0.25)),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(
                      child: Text(
                        done == all.length
                            ? 'All ${all.length} files are stored'
                            : d.running
                                ? 'Uploading ${done + active} of ${all.length}'
                                : d.holdReason.isNotEmpty
                                    ? 'Waiting, $done of ${all.length} stored'
                                    : 'Paused, $done of ${all.length} stored',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    Text('${(share * 100).round()}%',
                        style: Theme.of(context).textTheme.titleMedium),
                  ]),
                  if (d.holdReason.isNotEmpty && !d.running)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(d.holdReason, style: Theme.of(context).textTheme.bodySmall),
                    ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(value: share, minHeight: 10),
                  ),
                  const SizedBox(height: 12),
                  Wrap(spacing: 28, runSpacing: 8, children: [
                    _Stat('Sent', '${_size(sent.round())} of ${_size(total)}'),
                    _Stat('Speed', speed > 0 ? '${_size(speed.round())}/s' : 'Waiting…'),
                    _Stat('Time left', eta == null ? '—' : _duration(eta)),
                    _Stat('Allowance today', left > 0 ? '${_size(left)} left' : 'Used up'),
                  ]),
                ]),
              ),
              const SizedBox(height: 12),
              // ---- Controls ---------------------------------------------------
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (done != all.length)
                  d.running
                      ? FilledButton.tonalIcon(
                          onPressed: d.pause,
                          icon: const Icon(Icons.pause),
                          label: const Text('Pause'),
                        )
                      : FilledButton.icon(
                          onPressed: d.run,
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('Resume'),
                        ),
                if (failed > 0)
                  OutlinedButton.icon(
                    onPressed: d.retryFailed,
                    icon: const Icon(Icons.refresh),
                    label: Text('Retry $failed failed'),
                  ),
                if (done > 0)
                  OutlinedButton.icon(
                    onPressed: d.clearFinished,
                    icon: const Icon(Icons.done_all),
                    label: const Text('Clear finished'),
                  ),
                if (done != all.length)
                  TextButton(
                    onPressed: _confirmCancelAll,
                    child: const Text('Cancel all'),
                  ),
              ]),
              const SizedBox(height: 12),
              // ---- Filter -----------------------------------------------------
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  for (final (f, label, n) in [
                    (_Filter.all, 'All', all.length),
                    (_Filter.active, 'Active', active),
                    (_Filter.waiting, 'Waiting', waiting),
                    (_Filter.done, 'Done', done),
                    (_Filter.failed, 'Failed', failed),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text('$label  $n'),
                        selected: _filter == f,
                        onSelected: (_) => setState(() => _filter = f),
                      ),
                    ),
                ]),
              ),
              const SizedBox(height: 4),
              // ---- Files ------------------------------------------------------
              Expanded(
                child: items.isEmpty
                    ? const Center(child: Text('Nothing in this list.'))
                    : ListView.separated(
                        padding: const EdgeInsets.only(bottom: 24),
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const Divider(),
                        itemBuilder: (context, i) => _FileRow(item: items[i], word: _word(items[i]), drive: d),
                      ),
              ),
            ],
          ]),
        );
      },
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label,
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(color: scheme.onSurface.withValues(alpha: 0.7))),
      Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
    ]);
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({required this.item, required this.word, required this.drive});
  final UploadItem item;
  final String word;
  final DriveController drive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final working =
        item.status == ItemStatus.uploading || item.status == ItemStatus.mirroring;
    final failed = item.status == ItemStatus.failed;
    final done = item.status == ItemStatus.done;
    final icon = failed
        ? Icons.error_outline
        : done
            ? Icons.check_circle
            : item.status == ItemStatus.paused
                ? Icons.pause_circle_outline
                : working
                    ? Icons.cloud_upload_outlined
                    : Icons.schedule;
    final shown = done ? item.size : (item.size * item.progress).round();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon,
              color: failed
                  ? scheme.error
                  : done
                      ? const Color(0xFF34A853)
                      : scheme.primary),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(
              [
                if (working || item.progress > 0 && !done)
                  '${_size(shown)} of ${_size(item.size)}'
                else
                  _size(item.size),
                word,
                if (item.folder.isNotEmpty) 'to ${item.folder}',
                if (item.encrypt) 'encrypted',
              ].join('  ·  '),
              style: TextStyle(
                color: failed ? scheme.error : scheme.onSurface.withValues(alpha: 0.7),
                fontSize: 13,
              ),
            ),
            if (working || (item.progress > 0 && !done && !failed))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: item.progress > 0 ? item.progress : null,
                    minHeight: 6,
                  ),
                ),
              ),
          ]),
        ),
        if (failed)
          IconButton(
            tooltip: 'Try again',
            icon: const Icon(Icons.refresh),
            onPressed: () => drive.retryItem(item),
          ),
        if (!done)
          IconButton(
            tooltip: 'Remove from the queue',
            icon: const Icon(Icons.close),
            onPressed: () => drive.cancelItem(item),
          ),
      ]),
    );
  }
}
