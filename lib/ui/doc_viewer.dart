import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pdfrx/pdfrx.dart';

import '../drive/doc_kinds.dart';
import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import 'media_actions.dart';

/// Opens a document, a text file or a song inside the app. Returns false
/// when this kind of file has no viewer (the caller shows its own dialog).
bool openDocument(BuildContext context, DriveController drive, DriveEntry e) {
  final kind = docKindOf(e.name);
  if (kind == null) return false;
  final page = switch (kind) {
    DocKind.text => TextPage(drive: drive, entry: e),
    DocKind.pdf => PdfPage(drive: drive, entry: e),
    DocKind.audio => AudioPage(
        drive: drive,
        queue: [
          for (final x in drive.entriesIn(e.folder))
            if (docKindOf(x.name) == DocKind.audio) x,
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())),
        start: e,
      ),
  };
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  return true;
}

List<Widget> _actions(BuildContext context, DriveController d, DriveEntry e) => [
      IconButton(
        tooltip: 'Share a copy',
        icon: const Icon(Icons.ios_share),
        onPressed: () => shareCopy(context, d, e),
      ),
      IconButton(
        tooltip: 'Save a copy',
        icon: const Icon(Icons.download_outlined),
        onPressed: () => saveCopy(context, d, e),
      ),
      IconButton(
        tooltip: 'Open with another app',
        icon: const Icon(Icons.open_in_new),
        onPressed: () => openWithOtherApp(context, d, e),
      ),
    ];

/// Loads a file once and shows a spinner, or the problem, meanwhile.
class _FileLoader extends StatelessWidget {
  const _FileLoader({required this.future, required this.builder});
  final Future<File> future;
  final Widget Function(File file) builder;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File>(
      future: future,
      builder: (context, snap) {
        if (snap.hasData) return builder(snap.data!);
        if (snap.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text('Could not open this file.\n${snap.error}', textAlign: TextAlign.center),
            ),
          );
        }
        return const Center(child: CircularProgressIndicator());
      },
    );
  }
}

class TextPage extends StatefulWidget {
  const TextPage({super.key, required this.drive, required this.entry});
  final DriveController drive;
  final DriveEntry entry;

  @override
  State<TextPage> createState() => _TextPageState();
}

class _TextPageState extends State<TextPage> {
  late final Future<File> _file = widget.drive.previewFile(widget.entry);

  Future<({String text, bool cut})> _read(File f) async {
    final raf = await f.open();
    try {
      final bytes = await raf.read(1024 * 1024 + 1);
      return textPreview(bytes);
    } finally {
      await raf.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.entry.name, overflow: TextOverflow.ellipsis),
        actions: _actions(context, widget.drive, widget.entry),
      ),
      body: _FileLoader(
        future: _file,
        builder: (file) => FutureBuilder<({String text, bool cut})>(
          future: _read(file),
          builder: (context, snap) {
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            final r = snap.data!;
            return Scrollbar(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (r.cut)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text('Only the first 1 MB is shown. Save a copy to read all of it.'),
                    ),
                  SelectableText(r.text, style: const TextStyle(fontFamily: 'Consolas', height: 1.35)),
                ]),
              ),
            );
          },
        ),
      ),
    );
  }
}

class PdfPage extends StatefulWidget {
  const PdfPage({super.key, required this.drive, required this.entry});
  final DriveController drive;
  final DriveEntry entry;

  @override
  State<PdfPage> createState() => _PdfPageState();
}

class _PdfPageState extends State<PdfPage> {
  late final Future<File> _file = widget.drive.previewFile(widget.entry);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.entry.name, overflow: TextOverflow.ellipsis),
        actions: _actions(context, widget.drive, widget.entry),
      ),
      body: _FileLoader(
        future: _file,
        builder: (file) => PdfViewer.file(file.path),
      ),
    );
  }
}

String _clock(Duration d) {
  final h = d.inHours;
  final m = (d.inMinutes % 60).toString().padLeft(2, '0');
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '${d.inMinutes}:$s';
}

/// Plays songs from a folder, one after the other.
class AudioPage extends StatefulWidget {
  const AudioPage({super.key, required this.drive, required this.queue, required this.start});
  final DriveController drive;
  final List<DriveEntry> queue;
  final DriveEntry start;

  @override
  State<AudioPage> createState() => _AudioPageState();
}

class _AudioPageState extends State<AudioPage> {
  mk.Player? _player;
  final _subs = <StreamSubscription<dynamic>>[];
  late int _index = widget.queue.indexWhere((e) => e.id == widget.start.id).clamp(0, widget.queue.length - 1);
  bool _playing = false;
  bool _loading = true;
  Duration _pos = Duration.zero, _total = Duration.zero;
  double _rate = 1;
  String? _error;

  DriveEntry get _current => widget.queue[_index];

  @override
  void initState() {
    super.initState();
    _play(_index);
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player?.dispose();
    super.dispose();
  }

  Future<void> _play(int i) async {
    _index = i;
    _error = null;
    _loading = true;
    if (mounted) setState(() {});
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    await _player?.dispose();
    final player = mk.Player();
    _player = player;
    _subs
      ..add(player.stream.playing.listen((v) {
        if (mounted) setState(() => _playing = v);
      }))
      ..add(player.stream.position.listen((v) {
        if (mounted) setState(() => _pos = v);
      }))
      ..add(player.stream.duration.listen((v) {
        if (mounted) setState(() {
          _total = v;
          if (v > Duration.zero) _loading = false;
        });
      }))
      ..add(player.stream.completed.listen((done) {
        if (done && _index < widget.queue.length - 1) _play(_index + 1);
      }))
      ..add(player.stream.error.listen((e) {
        if (mounted && e.isNotEmpty) setState(() => _error = e);
      }));
    try {
      final ticket = await widget.drive.streamTicket?.call(_current);
      final media = ticket != null
          ? mk.Media(ticket.url, httpHeaders: ticket.headers)
          : mk.Media((await widget.drive.previewFile(_current)).path);
      await player.open(media);
      await player.setRate(_rate);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final totalMs = _total.inMilliseconds.toDouble();
    final value = _pos.inMilliseconds.toDouble().clamp(0.0, totalMs <= 0 ? 1.0 : totalMs);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Music'),
        actions: _actions(context, widget.drive, _current),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(Icons.music_note, size: 96, color: scheme.primary),
              const SizedBox(height: 16),
              Text(_current.name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge),
              Text('${_index + 1} of ${widget.queue.length}',
                  style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 20),
              if (_error != null)
                Text('This song could not be played.\n$_error', textAlign: TextAlign.center)
              else ...[
                Slider(
                  value: value,
                  max: totalMs <= 0 ? 1 : totalMs,
                  onChanged: _loading ? null : (v) => _player?.seek(Duration(milliseconds: v.toInt())),
                ),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text(_clock(_pos)),
                  Text(_clock(_total)),
                ]),
              ],
              const SizedBox(height: 8),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                IconButton(
                  tooltip: 'Previous',
                  iconSize: 36,
                  icon: const Icon(Icons.skip_previous),
                  onPressed: _index > 0 ? () => _play(_index - 1) : null,
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  tooltip: _playing ? 'Pause' : 'Play',
                  iconSize: 44,
                  icon: _loading && _error == null
                      ? const SizedBox(width: 44, height: 44, child: Padding(padding: EdgeInsets.all(10), child: CircularProgressIndicator(strokeWidth: 3)))
                      : Icon(_playing ? Icons.pause : Icons.play_arrow),
                  onPressed: () => _player?.playOrPause(),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Next',
                  iconSize: 36,
                  icon: const Icon(Icons.skip_next),
                  onPressed: _index < widget.queue.length - 1 ? () => _play(_index + 1) : null,
                ),
              ]),
              const SizedBox(height: 12),
              SegmentedButton<double>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 0.75, label: Text('0.75x')),
                  ButtonSegment(value: 1.0, label: Text('1x')),
                  ButtonSegment(value: 1.25, label: Text('1.25x')),
                  ButtonSegment(value: 1.5, label: Text('1.5x')),
                  ButtonSegment(value: 2.0, label: Text('2x')),
                ],
                selected: {_rate},
                onSelectionChanged: (s) {
                  setState(() => _rate = s.first);
                  _player?.setRate(_rate);
                },
              ),
              const SizedBox(height: 8),
              Text('Playback stops when you leave this page.',
                  style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        ),
      ),
    );
  }
}
