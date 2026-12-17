import 'package:material_ui/material_ui.dart';

import '../drive/checkup.dart';
import '../drive/drive_controller.dart';
import 'restore_test_page.dart';

/// "Check my drive": one screen that says whether your files are safe, and
/// puts a button next to anything that can be fixed.
class CheckupPage extends StatefulWidget {
  const CheckupPage({super.key, required this.drive});
  final DriveController drive;

  @override
  State<CheckupPage> createState() => _CheckupPageState();
}

class _CheckupPageState extends State<CheckupPage> {
  List<CheckItem>? _items;
  bool _loading = true;
  String? _error;
  String? _fixing;
  String? _message;

  DriveController get d => widget.drive;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    try {
      final facts = await d.gatherCheckFacts();
      if (!mounted) return;
      setState(() {
        _items = evaluateCheckup(facts);
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _fix(CheckItem item) async {
    // The restore test is a screen of its own: open it, then look again.
    if (item.fixId == 'restore-test') {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => RestoreTestPage(drive: d)),
      );
      if (mounted) await _run(quiet: true);
      return;
    }
    setState(() {
      _fixing = item.id;
      _message = null;
    });
    final result = await d.applyCheckFix(item.fixId!);
    if (!mounted) return;
    setState(() {
      _fixing = null;
      _message = result;
    });
    await _run(quiet: true);
  }

  Color _tone(BuildContext context, CheckStatus s) => switch (s) {
        CheckStatus.ok => const Color(0xFF34A853),
        CheckStatus.warning => const Color(0xFFF2A100),
        CheckStatus.problem => Theme.of(context).colorScheme.error,
        CheckStatus.info => Theme.of(context).colorScheme.primary,
      };

  IconData _icon(CheckStatus s) => switch (s) {
        CheckStatus.ok => Icons.check_circle,
        CheckStatus.warning => Icons.warning_amber_rounded,
        CheckStatus.problem => Icons.error,
        CheckStatus.info => Icons.info_outline,
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Check my drive'),
        actions: [
          IconButton(
            tooltip: 'Check again',
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _run,
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: _body(context, scheme),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, ColorScheme scheme) {
    if (_loading) {
      return Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
        const CircularProgressIndicator(),
        const SizedBox(height: 20),
        Text('Looking at your channels and accounts…',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text('This takes a few seconds and changes nothing.',
            style: Theme.of(context).textTheme.bodySmall),
      ]);
    }
    if (_error != null || _items == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.cloud_off, size: 40, color: scheme.error),
            const SizedBox(height: 12),
            Text(_error ?? 'The check could not run.', textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: _run, child: const Text('Try again')),
          ]),
        ),
      );
    }
    final items = _items!;
    final problems = items.where((i) => i.status == CheckStatus.problem).length;
    final warnings = items.where((i) => i.status == CheckStatus.warning).length;
    final tone = problems > 0
        ? scheme.error
        : warnings > 0
            ? const Color(0xFFF2A100)
            : const Color(0xFF34A853);
    final headline = problems > 0
        ? '$problems ${problems == 1 ? 'problem needs' : 'problems need'} fixing'
        : warnings > 0
            ? '$warnings ${warnings == 1 ? 'thing is' : 'things are'} worth a look'
            : 'Everything looks good';
    final sub = problems + warnings == 0
        ? 'Your channels, copies and accounts all passed.'
        : 'Fix what you can with the buttons below.';
    const groups = ['Storage', 'Copies', 'Security', 'Housekeeping'];

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 48),
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: tone.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: tone.withValues(alpha: 0.35)),
          ),
          child: Row(children: [
            Icon(problems + warnings == 0 ? Icons.verified_user : Icons.health_and_safety,
                color: tone, size: 40),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(headline, style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 2),
                Text(sub, style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75))),
              ]),
            ),
          ]),
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(children: [
              Icon(Icons.info_outline, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(child: Text(_message!)),
            ]),
          ),
        for (final group in groups)
          if (items.any((i) => i.group == group)) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 24, 4, 4),
              child: Text(group, style: Theme.of(context).textTheme.titleMedium),
            ),
            const Divider(),
            for (final item in items.where((i) => i.group == group))
              _row(context, item),
          ],
      ],
    );
  }

  Widget _row(BuildContext context, CheckItem item) {
    final scheme = Theme.of(context).colorScheme;
    final busy = _fixing == item.id;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(_icon(item.status), color: _tone(context, item.status)),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(item.title, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(item.detail,
                style: TextStyle(height: 1.4, color: scheme.onSurface.withValues(alpha: 0.75))),
          ]),
        ),
        if (item.fixId != null) ...[
          const SizedBox(width: 12),
          item.needsAttention || item.status == CheckStatus.info
              ? FilledButton.tonal(
                  onPressed: _fixing == null ? () => _fix(item) : null,
                  child: busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(item.fixLabel ?? 'Fix'),
                )
              : TextButton(
                  onPressed: _fixing == null ? () => _fix(item) : null,
                  child: busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(item.fixLabel ?? 'Run'),
                ),
        ],
      ]),
    );
  }
}
