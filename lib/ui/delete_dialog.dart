import 'package:material_ui/material_ui.dart';

import '../drive/delete_guard.dart';

String _size(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// Asks before removing many files. It says exactly how many and how big,
/// and for a very large permanent delete the person has to type DELETE.
Future<bool> confirmBigDelete(
  BuildContext context, {
  required DeleteLevel level,
  required bool permanent,
  required int count,
  required int total,
  required int bytes,
}) async {
  final share = total == 0 ? 0 : (count * 100 / total).round();
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => _BigDeleteDialog(
      level: level,
      permanent: permanent,
      count: count,
      share: share,
      total: total,
      bytes: bytes,
    ),
  );
  return result ?? false;
}

class _BigDeleteDialog extends StatefulWidget {
  const _BigDeleteDialog({
    required this.level,
    required this.permanent,
    required this.count,
    required this.share,
    required this.total,
    required this.bytes,
  });
  final DeleteLevel level;
  final bool permanent;
  final int count, share, total, bytes;

  @override
  State<_BigDeleteDialog> createState() => _BigDeleteDialogState();
}

class _BigDeleteDialogState extends State<_BigDeleteDialog> {
  final _typed = TextEditingController();

  bool get _mustType => widget.level == DeleteLevel.typed;
  bool get _allowed => !_mustType || _typed.text.trim().toUpperCase() == 'DELETE';

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final what = '${widget.count} of your ${widget.total} files '
        '(${widget.share}%, ${_size(widget.bytes)})';
    return AlertDialog(
      icon: Icon(Icons.warning_amber_rounded,
          color: widget.permanent ? scheme.error : const Color(0xFFF2A100), size: 36),
      title: Text(widget.permanent
          ? 'Delete $what for good?'
          : 'Move $what to the Trash?'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.permanent
              ? 'They are removed from the vault, the mirror and the index. '
                  'This cannot be undone.'
              : 'You can put them back from the Trash within 30 days.'),
          if (_mustType) ...[
            const SizedBox(height: 16),
            const Text('To go ahead, type DELETE:'),
            const SizedBox(height: 8),
            TextField(
              controller: _typed,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(hintText: 'DELETE'),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ]),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Keep my files'),
        ),
        FilledButton(
          style: widget.permanent
              ? FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError)
              : null,
          onPressed: _allowed ? () => Navigator.pop(context, true) : null,
          child: Text(widget.permanent ? 'Delete forever' : 'Move to Trash'),
        ),
      ],
    );
  }
}
