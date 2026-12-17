import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';
import '../drive/restore_test.dart';

String _size(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// The restore test: get a few files back out of Telegram, from both copies,
/// and prove they are exactly what was stored.
class RestoreTestPage extends StatefulWidget {
  const RestoreTestPage({super.key, required this.drive});
  final DriveController drive;

  @override
  State<RestoreTestPage> createState() => _RestoreTestPageState();
}

class _RestoreTestPageState extends State<RestoreTestPage> {
  int _count = 5;
  bool _running = false;
  bool _stop = false;
  List<RestoreCheck> _checks = const [];

  DriveController get d => widget.drive;

  Future<void> _start() async {
    setState(() {
      _running = true;
      _stop = false;
      _checks = const [];
    });
    try {
      await d.runRestoreTest(
        count: _count,
        cancelled: () => _stop,
        onUpdate: (c) {
          if (mounted) setState(() => _checks = List.of(c));
        },
      );
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<String?> _ask(String title, String label, {bool secret = false}) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          obscureText: secret,
          autofocus: true,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Test it'),
          ),
        ],
      ),
    );
  }

  Future<void> _testKey({required bool recovery}) async {
    final text = await _ask(
      recovery ? 'Test my recovery key' : 'Test my passphrase',
      recovery ? 'Recovery key' : 'Passphrase',
      secret: !recovery,
    );
    if (text == null || text.trim().isEmpty) return;
    final ok = recovery
        ? await d.testRecoveryKey(text)
        : await d.testPassphrase(text);
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(ok
          ? (recovery
              ? 'That recovery key opens your files.'
              : 'That passphrase is right.')
          : 'That did not open your files. Check it and try again.'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final summary = summarizeRestore(_checks);
    final finished = _checks.isNotEmpty && _checks.every((c) => c.done);
    final doneCount = _checks.where((c) => c.done).length;
    final byFile = <String, List<RestoreCheck>>{};
    for (final c in _checks) {
      (byFile[c.entry.id + c.entry.name] ??= []).add(c);
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Restore test')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 48),
            children: [
              Text(
                'A backup is only proven when you get a file back out of it. '
                'GramDrive downloads a few of your files again, straight from '
                'Telegram, from the vault and from the mirror, rebuilds them '
                '(decrypting if needed) and checks each one against its '
                'fingerprint. Nothing is changed or deleted.',
                style: TextStyle(height: 1.45, color: scheme.onSurface.withValues(alpha: 0.8)),
              ),
              const SizedBox(height: 8),
              Text(
                'It always includes your oldest and newest file. Large files '
                'have one part checked. It downloads at most about 1.5 GB.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 20),
              Row(children: [
                const Text('How many files'),
                const SizedBox(width: 16),
                SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: 3, label: Text('3')),
                    ButtonSegment(value: 5, label: Text('5')),
                    ButtonSegment(value: 10, label: Text('10')),
                  ],
                  selected: {_count},
                  onSelectionChanged: _running ? null : (s) => setState(() => _count = s.first),
                ),
                const Spacer(),
                if (_running)
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _stop = true),
                    icon: const Icon(Icons.stop),
                    label: Text(_stop ? 'Stopping…' : 'Stop'),
                  )
                else
                  FilledButton.icon(
                    onPressed: _start,
                    icon: const Icon(Icons.restore),
                    label: Text(finished ? 'Test again' : 'Start the test'),
                  ),
              ]),
              if (_running) ...[
                const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: _checks.isEmpty ? null : doneCount / _checks.length,
                    minHeight: 6,
                  ),
                ),
                const SizedBox(height: 6),
                Text(_checks.isEmpty
                    ? 'Choosing files…'
                    : 'Restored $doneCount of ${_checks.length} copies'),
              ],
              if (finished && !_running) ...[
                const SizedBox(height: 20),
                _banner(context, summary),
              ],
              if (byFile.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Divider(),
                for (final group in byFile.values) _fileRow(context, group),
              ],
              if (d.hasEncryption) ...[
                const SizedBox(height: 28),
                Text('Your keys', style: Theme.of(context).textTheme.titleMedium),
                const Divider(),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const Icon(Icons.key_outlined),
                  title: const Text('Test my recovery key'),
                  subtitle: const Text(
                      'Type it in and see whether it really opens your '
                      'encrypted files. Nothing is changed.'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _testKey(recovery: true),
                ),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const Icon(Icons.password),
                  title: const Text('Test my passphrase'),
                  subtitle: const Text('Check you still remember it.'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _testKey(recovery: false),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _banner(BuildContext context, RestoreSummary s) {
    final scheme = Theme.of(context).colorScheme;
    final tone = s.failed > 0
        ? scheme.error
        : s.passed > 0
            ? const Color(0xFF34A853)
            : const Color(0xFFF2A100);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        Icon(s.failed > 0 ? Icons.error : s.passed > 0 ? Icons.verified : Icons.info, color: tone, size: 34),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.headline, style: Theme.of(context).textTheme.titleMedium),
            Text(
              '${s.passed} passed'
              '${s.failed > 0 ? ', ${s.failed} failed' : ''}'
              '${s.skipped > 0 ? ', ${s.skipped} skipped' : ''}.'
              '${s.failed > 0 ? ' Use "Verify backups" to repair what can be repaired.' : ''}',
              style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.8)),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _fileRow(BuildContext context, List<RestoreCheck> group) {
    final scheme = Theme.of(context).colorScheme;
    final e = group.first.entry;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(e.encrypted ? Icons.lock_outline : Icons.insert_drive_file_outlined, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          Text(_size(e.size), style: Theme.of(context).textTheme.bodySmall),
        ]),
        const SizedBox(height: 6),
        for (final c in group)
          Padding(
            padding: const EdgeInsets.only(left: 30, top: 2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _state(context, c),
              const SizedBox(width: 8),
              SizedBox(
                width: 64,
                child: Text(c.source == 'vault' ? 'Vault' : 'Mirror'),
              ),
              Expanded(
                child: Text(
                  c.done ? c.detail : 'Downloading…',
                  style: TextStyle(
                    fontSize: 13,
                    color: c.failed ? scheme.error : scheme.onSurface.withValues(alpha: 0.7),
                  ),
                ),
              ),
            ]),
          ),
      ]),
    );
  }

  Widget _state(BuildContext context, RestoreCheck c) {
    final scheme = Theme.of(context).colorScheme;
    if (!c.done) {
      return const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (c.passed) return const Icon(Icons.check_circle, size: 18, color: Color(0xFF34A853));
    if (c.failed) return Icon(Icons.cancel, size: 18, color: scheme.error);
    return Icon(Icons.remove_circle_outline, size: 18, color: scheme.outline);
  }
}
