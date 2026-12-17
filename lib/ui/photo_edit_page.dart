import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import '../media/photo_edit.dart';
import 'media_actions.dart';

/// Rotate, flip, crop and adjust a picture. The result is saved as a new
/// version of the file: the original stays in its history.
class PhotoEditPage extends StatefulWidget {
  const PhotoEditPage({super.key, required this.drive, required this.entry});
  final DriveController drive;
  final DriveEntry entry;

  @override
  State<PhotoEditPage> createState() => _PhotoEditPageState();
}

class _PhotoEditPageState extends State<PhotoEditPage> {
  EditParams _params = const EditParams();
  File? _original;
  Uint8List? _small;
  Uint8List? _shown;
  String? _error;
  bool _saving = false;
  Timer? _debounce;
  int _renderId = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final file = await widget.drive.previewFile(widget.entry);
      final bytes = await file.readAsBytes();
      final small = await compute(makeEditPreview, bytes);
      if (!mounted) return;
      setState(() {
        _original = file;
        _small = small;
      });
      _render();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  void _change(EditParams next) {
    setState(() => _params = next);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), _render);
  }

  Future<void> _render() async {
    final small = _small;
    if (small == null) return;
    final id = ++_renderId;
    final out = await compute(renderPreview, (small, _params));
    if (mounted && id == _renderId) setState(() => _shown = out);
  }

  Future<void> _save() async {
    final original = _original;
    if (original == null || _params.isIdentity || _saving) return;
    setState(() => _saving = true);
    try {
      final dir = await getApplicationSupportDirectory();
      final out = File(p.join(dir.path, 'edits', '${widget.entry.id}_${DateTime.now().millisecondsSinceEpoch}${p.extension(widget.entry.name)}'));
      await out.parent.create(recursive: true);
      await renderToFile(
        inPath: original.path,
        outPath: out.path,
        params: _params,
        name: widget.entry.name,
      );
      final e = widget.entry;
      widget.drive.enqueueItems([
        UploadItem(
          path: out.path,
          name: e.name,
          folder: e.folder,
          size: await out.length(),
          encrypt: e.encrypted && widget.drive.crypto != null,
          staged: true,
          takenAt: e.takenAt,
        ),
      ]);
      if (!mounted) return;
      Navigator.of(context).pop();
      toast(context, 'Saved as a new version. The original is kept in its versions.');
    } catch (err) {
      if (mounted) {
        setState(() => _saving = false);
        toast(context, 'Could not save: $err');
      }
    }
  }

  Widget _slider(String label, double value, double min, double max, EditParams Function(double) set) {
    return Row(children: [
      SizedBox(width: 92, child: Text(label)),
      Expanded(
        child: Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: _saving ? null : (v) => _change(set(v)),
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Edit photo'),
        actions: [
          TextButton(
            onPressed: _params.isIdentity || _saving ? null : () => _change(const EditParams()),
            child: const Text('Reset'),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed: _params.isIdentity || _saving || _original == null ? null : _save,
              child: _saving
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Save'),
            ),
          ),
        ],
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Could not open this picture.\n$_error', textAlign: TextAlign.center)))
          : Column(children: [
              Expanded(
                child: Container(
                  color: Colors.black,
                  width: double.infinity,
                  child: _shown == null
                      ? const Center(child: CircularProgressIndicator())
                      : Image.memory(_shown!, fit: BoxFit.contain, gaplessPlayback: true),
                ),
              ),
              Material(
                color: scheme.surface,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        IconButton(
                          tooltip: 'Turn left',
                          icon: const Icon(Icons.rotate_left),
                          onPressed: () => _change(_params.copyWith(quarterTurns: _params.quarterTurns + 3)),
                        ),
                        IconButton(
                          tooltip: 'Turn right',
                          icon: const Icon(Icons.rotate_right),
                          onPressed: () => _change(_params.copyWith(quarterTurns: _params.quarterTurns + 1)),
                        ),
                        IconButton(
                          tooltip: 'Flip left to right',
                          icon: const Icon(Icons.flip),
                          onPressed: () => _change(_params.copyWith(flipHorizontal: !_params.flipHorizontal)),
                        ),
                        IconButton(
                          tooltip: 'Flip top to bottom',
                          icon: const RotatedBox(quarterTurns: 1, child: Icon(Icons.flip)),
                          onPressed: () => _change(_params.copyWith(flipVertical: !_params.flipVertical)),
                        ),
                      ]),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(children: [
                          for (final c in CropShape.values)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(c.label),
                                selected: _params.crop == c,
                                onSelected: (_) => _change(_params.copyWith(crop: c)),
                              ),
                            ),
                        ]),
                      ),
                      _slider('Brightness', _params.brightness, 0.5, 1.5, (v) => _params.copyWith(brightness: v)),
                      _slider('Contrast', _params.contrast, 0.5, 1.5, (v) => _params.copyWith(contrast: v)),
                      _slider('Colour', _params.saturation, 0.0, 2.0, (v) => _params.copyWith(saturation: v)),
                    ]),
                  ),
                ),
              ),
            ]),
    );
  }
}
