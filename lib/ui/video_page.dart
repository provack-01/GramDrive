import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;
import 'package:window_manager/legacy.dart';

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import '../media/playback_store.dart';

String _clock(Duration d) {
  final h = d.inHours;
  final m = (d.inMinutes % 60).toString().padLeft(2, '0');
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '${d.inMinutes}:$s';
}

const _pip = MethodChannel('app.gramdrive/pip');

/// A video inside the viewer. It starts playing when its page comes into
/// view, remembers where you stopped, and streams from Telegram while it is
/// still downloading, so you do not wait for the whole file.
class VideoPage extends StatefulWidget {
  const VideoPage({
    super.key,
    required this.drive,
    required this.entry,
    required this.active,
    required this.chromeVisible,
    required this.onTap,
    required this.onHoldChrome,
    required this.onOpenExternally,
  });

  final DriveController drive;
  final DriveEntry entry;

  /// Only the page being looked at plays.
  final bool active;
  final bool chromeVisible;
  final VoidCallback onTap;

  /// True while the controls must stay on screen (paused, or dragging).
  final ValueChanged<bool> onHoldChrome;
  final VoidCallback onOpenExternally;

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> {
  mk.Player? _player;
  mkv.VideoController? _video;
  final _subs = <StreamSubscription<dynamic>>[];

  bool _opening = false;
  bool _hasPicture = false;
  bool _playing = false;
  bool _buffering = true;
  bool _muted = false;
  bool _fullscreen = false;
  bool _dragging = false;
  double _dragMs = 0;
  double _rate = 1;
  Duration _position = Duration.zero;
  Duration _total = Duration.zero;
  String? _error;
  String? _flash;
  Timer? _flashTimer;
  Duration _lastSaved = Duration.zero;
  bool _resumed = false;
  double _doubleTapX = 0;
  bool _usedTicket = false;
  bool _triedFullDownload = false;

  Uint8List? get _thumb => widget.drive.thumbOf(widget.entry);

  @override
  void initState() {
    super.initState();
    if (widget.active) _start();
  }

  @override
  void didUpdateWidget(VideoPage old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) {
      _start();
    } else if (!widget.active && old.active) {
      _stop();
    }
  }

  @override
  void dispose() {
    _flashTimer?.cancel();
    _stop(disposing: true);
    super.dispose();
  }

  Future<void> _start({bool allowTicket = true}) async {
    if (_player != null || _opening) return;
    _opening = true;
    final player = mk.Player();
    _player = player;
    _video = mkv.VideoController(player);
    _error = null;
    _hasPicture = false;
    _resumed = false;
    if (allowTicket) _triedFullDownload = false;
    _subs
      ..add(player.stream.playing.listen((v) {
        if (!mounted) return;
        setState(() => _playing = v);
        // Paused: keep the buttons in reach. Playing: they may fade away.
        widget.onHoldChrome(!v);
      }))
      ..add(player.stream.buffering.listen((v) {
        if (mounted) setState(() => _buffering = v);
      }))
      ..add(player.stream.width.listen((w) {
        if (mounted && (w ?? 0) > 0) setState(() => _hasPicture = true);
      }))
      ..add(player.stream.duration.listen((d) async {
        if (!mounted) return;
        setState(() => _total = d);
        if (d > Duration.zero && !_resumed) {
          _resumed = true;
          final saved = PlaybackStore.worthResuming(
              await PlaybackStore.instance.positionOf(widget.entry.id), d);
          if (saved != null && _player == player) {
            await player.seek(saved);
            _say('Continuing from ${_clock(saved)}');
          }
        }
      }))
      ..add(player.stream.position.listen((pos) {
        if (!mounted) return;
        if (!_dragging) setState(() => _position = pos);
        if ((pos - _lastSaved).abs() > const Duration(seconds: 5)) {
          _lastSaved = pos;
          PlaybackStore.instance.remember(widget.entry.id, pos);
        }
      }))
      ..add(player.stream.completed.listen((done) {
        if (!done) return;
        PlaybackStore.instance.forget(widget.entry.id);
        widget.onHoldChrome(true);
      }))
      ..add(player.stream.error.listen((e) {
        if (!mounted || e.isEmpty) return;
        // Streaming failed, often because the file's metadata sits near the
        // end (common with camera .mov files) and hasn't downloaded yet.
        // Fall back to a full download instead of leaving a dead end.
        if (_usedTicket && !_triedFullDownload) {
          _triedFullDownload = true;
          _stop();
          unawaited(_start(allowTicket: false));
          return;
        }
        setState(() => _error = e);
      }));
    try {
      final ticket = allowTicket ? await widget.drive.streamTicket?.call(widget.entry) : null;
      final mk.Media media;
      if (ticket != null) {
        _usedTicket = true;
        media = mk.Media(ticket.url, httpHeaders: ticket.headers);
      } else {
        // No local server, or the stream failed: save it first, then play.
        _usedTicket = false;
        final file = await widget.drive.previewFile(widget.entry);
        media = mk.Media(file.path);
      }
      if (_player != player) return;
      await player.open(media);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      _opening = false;
    }
  }

  void _stop({bool disposing = false}) {
    final player = _player;
    if (player == null) return;
    _player = null;
    _video = null;
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    final pos = player.state.position;
    if (pos > Duration.zero) {
      PlaybackStore.instance.remember(widget.entry.id, pos);
    }
    player.dispose();
    if (_fullscreen) {
      _fullscreen = false;
      if (_desktop) windowManager.setFullScreen(false);
    }
    widget.onHoldChrome(false);
    if (!disposing && mounted) {
      setState(() {
        _playing = false;
        _hasPicture = false;
        _position = Duration.zero;
      });
    }
  }

  bool get _desktop => Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  void _say(String text) {
    _flashTimer?.cancel();
    if (!mounted) return;
    setState(() => _flash = text);
    _flashTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _flash = null);
    });
  }

  void _seekBy(int seconds) {
    final p = _player;
    if (p == null) return;
    var to = p.state.position + Duration(seconds: seconds);
    if (to < Duration.zero) to = Duration.zero;
    if (_total > Duration.zero && to > _total) to = _total;
    p.seek(to);
    _say(seconds > 0 ? '+$seconds s' : '$seconds s');
  }

  void _toggleMute() {
    final p = _player;
    if (p == null) return;
    setState(() => _muted = !_muted);
    p.setVolume(_muted ? 0 : 100);
  }

  Future<void> _toggleFullscreen() async {
    if (!_desktop) return;
    _fullscreen = !_fullscreen;
    await windowManager.setFullScreen(_fullscreen);
    if (mounted) setState(() {});
  }

  Future<void> _enterPip() async {
    if (!Platform.isAndroid) return;
    try {
      await _pip.invokeMethod<void>('enter');
    } catch (_) {
      _say('Picture-in-picture is not available here');
    }
  }

  Future<void> _speedMenu() async {
    final p = _player;
    if (p == null) return;
    final picked = await showModalBottomSheet<double>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Playback speed')),
          for (final r in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
            ListTile(
              leading: Icon(r == _rate ? Icons.radio_button_checked : Icons.radio_button_off),
              title: Text(r == 1.0 ? 'Normal' : '${r}x'),
              onTap: () => Navigator.pop(context, r),
            ),
        ]),
      ),
    );
    if (picked == null) return;
    await p.setRate(picked);
    if (mounted) setState(() => _rate = picked);
  }

  String _trackName(dynamic t, int n) {
    if (t.id == 'auto') return 'Automatic';
    if (t.id == 'no') return 'Off';
    final parts = [
      if (t.title != null && t.title!.isNotEmpty) t.title!,
      if (t.language != null && t.language!.isNotEmpty) t.language!,
    ];
    return parts.isEmpty ? 'Track $n' : parts.join(' · ');
  }

  Future<void> _tracksMenu() async {
    final p = _player;
    if (p == null) return;
    final tracks = p.state.tracks;
    final subtitles = tracks.subtitle;
    final audio = tracks.audio;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
          child: ListView(shrinkWrap: true, children: [
            const ListTile(title: Text('Subtitles')),
            for (var i = 0; i < subtitles.length; i++)
              ListTile(
                dense: true,
                leading: Icon(subtitles[i].id == p.state.track.subtitle.id
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off),
                title: Text(_trackName(subtitles[i], i)),
                onTap: () {
                  p.setSubtitleTrack(subtitles[i]);
                  Navigator.pop(context);
                },
              ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.upload_file),
              title: const Text('Load a subtitle file…'),
              onTap: () async {
                Navigator.pop(context);
                final r = await FilePicker.pickFiles();
                final path = r.isEmpty ? null : r.first.path;
                if (path != null) {
                  await p.setSubtitleTrack(mk.SubtitleTrack.uri(path));
                  _say('Subtitles loaded');
                }
              },
            ),
            if (audio.length > 2) ...[
              const ListTile(title: Text('Sound')),
              for (var i = 0; i < audio.length; i++)
                ListTile(
                  dense: true,
                  leading: Icon(audio[i].id == p.state.track.audio.id
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off),
                  title: Text(_trackName(audio[i], i)),
                  onTap: () {
                    p.setAudioTrack(audio[i]);
                    Navigator.pop(context);
                  },
                ),
            ],
          ]),
        ),
      ),
    );
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || !widget.active) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.keyK) {
      _player?.playOrPause();
    } else if (key == LogicalKeyboardKey.keyJ) {
      _seekBy(-10);
    } else if (key == LogicalKeyboardKey.keyL) {
      _seekBy(10);
    } else if (key == LogicalKeyboardKey.keyM) {
      _toggleMute();
    } else if (key == LogicalKeyboardKey.keyF) {
      _toggleFullscreen();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final thumb = _thumb;
    final video = _video;
    return Focus(
      onKeyEvent: _key,
      child: LayoutBuilder(builder: (context, box) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onDoubleTapDown: (d) => _doubleTapX = d.localPosition.dx,
          onDoubleTap: () {
            final third = box.maxWidth / 3;
            if (_doubleTapX < third) {
              _seekBy(-10);
            } else if (_doubleTapX > 2 * third) {
              _seekBy(10);
            } else {
              _player?.playOrPause();
            }
          },
          child: Stack(fit: StackFit.expand, children: [
            if (video != null)
              mkv.Video(
                controller: video,
                controls: null,
                fill: Colors.black,
                wakelock: true,
              ),
            // The still picture covers the gap until the first frame.
            if (!_hasPicture && thumb != null)
              IgnorePointer(
                child: Image.memory(thumb, fit: BoxFit.contain, gaplessPlayback: true),
              ),
            if (_error != null)
              _problem()
            else if (_buffering || (video != null && !_hasPicture))
              const IgnorePointer(child: Center(child: CircularProgressIndicator())),
            if (_flash != null)
              Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                    child: Text(_flash!, style: const TextStyle(color: Colors.white, fontSize: 16)),
                  ),
                ),
              ),
            if (widget.active && _error == null) _controls(),
          ]),
        );
      }),
    );
  }

  Widget _problem() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline, color: Colors.white70, size: 40),
            const SizedBox(height: 12),
            Text(
              'This video could not be played here.\n$_error',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: widget.onOpenExternally,
              icon: const Icon(Icons.open_in_new),
              label: const Text('Open with another app'),
            ),
          ]),
        ),
      );

  Widget _controls() {
    final shown = widget.chromeVisible || !_playing;
    final totalMs = _total.inMilliseconds.toDouble();
    final value = (_dragging ? _dragMs : _position.inMilliseconds.toDouble())
        .clamp(0.0, totalMs <= 0 ? 1.0 : totalMs);
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 180),
      opacity: shown ? 1 : 0,
      child: IgnorePointer(
        ignoring: !shown,
        child: Stack(children: [
          Center(
            child: IconButton.filled(
              tooltip: _playing ? 'Pause' : 'Play',
              iconSize: 52,
              style: IconButton.styleFrom(backgroundColor: Colors.black54),
              icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
              onPressed: () => _player?.playOrPause(),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x00000000), Color(0xCC000000)],
                ),
              ),
              // Leaves room for the viewer's own action bar below.
              padding: const EdgeInsets.fromLTRB(12, 24, 12, 72),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  Text(_clock(Duration(milliseconds: value.toInt())),
                      style: const TextStyle(color: Colors.white, fontSize: 12)),
                  Expanded(
                    child: Slider(
                      value: value,
                      max: totalMs <= 0 ? 1 : totalMs,
                      onChangeStart: (_) {
                        _dragging = true;
                        widget.onHoldChrome(true);
                      },
                      onChanged: (v) => setState(() => _dragMs = v),
                      onChangeEnd: (v) async {
                        await _player?.seek(Duration(milliseconds: v.toInt()));
                        _dragging = false;
                        widget.onHoldChrome(!_playing);
                      },
                    ),
                  ),
                  Text(_clock(_total),
                      style: const TextStyle(color: Colors.white, fontSize: 12)),
                ]),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  IconButton(
                    tooltip: 'Back 10 seconds',
                    color: Colors.white,
                    icon: const Icon(Icons.replay_10),
                    onPressed: () => _seekBy(-10),
                  ),
                  IconButton(
                    tooltip: 'Forward 10 seconds',
                    color: Colors.white,
                    icon: const Icon(Icons.forward_10),
                    onPressed: () => _seekBy(10),
                  ),
                  TextButton(
                    onPressed: _speedMenu,
                    child: Text(_rate == 1 ? '1x' : '${_rate}x',
                        style: const TextStyle(color: Colors.white)),
                  ),
                  IconButton(
                    tooltip: 'Subtitles and sound',
                    color: Colors.white,
                    icon: const Icon(Icons.subtitles_outlined),
                    onPressed: _tracksMenu,
                  ),
                  IconButton(
                    tooltip: _muted ? 'Sound on' : 'Mute',
                    color: Colors.white,
                    icon: Icon(_muted ? Icons.volume_off : Icons.volume_up),
                    onPressed: _toggleMute,
                  ),
                  if (Platform.isAndroid)
                    IconButton(
                      tooltip: 'Picture in picture',
                      color: Colors.white,
                      icon: const Icon(Icons.picture_in_picture_alt_outlined),
                      onPressed: _enterPip,
                    ),
                  if (_desktop)
                    IconButton(
                      tooltip: _fullscreen ? 'Leave full screen' : 'Full screen',
                      color: Colors.white,
                      icon: Icon(_fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
                      onPressed: _toggleFullscreen,
                    ),
                ]),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
