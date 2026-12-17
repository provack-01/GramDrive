import 'package:material_ui/material_ui.dart';

/// A page title that lines up with the content below it.
class PageHeader extends StatelessWidget {
  const PageHeader(this.title, {super.key, this.subtitle, this.leading, this.trailing});
  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 24, 0, 16),
      child: Row(children: [
        if (leading != null) ...[leading!, const SizedBox(width: 4)],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: Theme.of(context).textTheme.headlineSmall),
            if (subtitle != null) ...[
              const SizedBox(height: 4),
              Text(subtitle!,
                  style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.7))),
            ],
          ]),
        ),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

/// A heading with a thin rule under it. Sections are separated by space
/// and rules, not by boxes, so the one thing that matters can stand out.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.trailing});
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 28),
      child: Column(children: [
        SizedBox(
          height: 44,
          child: Row(children: [
            Expanded(
              child: Text(title, style: Theme.of(context).textTheme.titleMedium),
            ),
            if (trailing != null) trailing!,
          ]),
        ),
        const Divider(),
      ]),
    );
  }
}

/// One row that does one thing: an icon, what it does in plain words, and a
/// line saying when to use it.
class ActionTile extends StatelessWidget {
  const ActionTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
    this.trailing,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      minVerticalPadding: 10,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: trailing ?? (onTap == null ? null : const Icon(Icons.chevron_right)),
      onTap: onTap,
    );
  }
}

/// A small coloured dot with a word, for states such as "Running".
class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.on, required this.label});
  final bool on;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = on ? const Color(0xFF34A853) : scheme.outline;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 8),
      Text(label),
    ]);
  }
}

enum Protection { full, oneCopy, locked, attention }

/// The one bold element on the upload page: is my data safe, right now?
class ProtectionSummary extends StatelessWidget {
  const ProtectionSummary({
    super.key,
    required this.level,
    required this.vaultName,
    required this.mirrorName,
    required this.encryption,
    required this.usedBytes,
    required this.capBytes,
    required this.sizeLabel,
  });

  final Protection level;
  final String vaultName;
  final String? mirrorName;
  final String encryption;
  final int usedBytes;
  final int capBytes;
  final String Function(int bytes) sizeLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, title, line, tone) = switch (level) {
      Protection.full => (
          Icons.verified_user,
          'Your files are protected',
          'Every file is stored in two separate accounts.',
          scheme.primary,
        ),
      Protection.oneCopy => (
          Icons.shield_outlined,
          'Your files are in one account',
          'Add a mirror account so a second copy exists.',
          const Color(0xFFF2A100),
        ),
      Protection.locked => (
          Icons.lock_outline,
          'Encryption is locked',
          'Unlock it to upload encrypted files and see their previews.',
          const Color(0xFFF2A100),
        ),
      Protection.attention => (
          Icons.error_outline,
          'Something needs attention',
          'Check the accounts below.',
          scheme.error,
        ),
    };
    final share = capBytes == 0 ? 0.0 : (usedBytes / capBytes).clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        color: tone.withValues(alpha: 0.10),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: tone.withValues(alpha: 0.18),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: tone, size: 28),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 2),
              Text(line,
                  style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75))),
            ]),
          ),
        ]),
        const SizedBox(height: 20),
        Wrap(spacing: 32, runSpacing: 12, children: [
          _Fact(label: 'Vault', value: vaultName),
          _Fact(label: 'Mirror', value: mirrorName ?? 'Not added yet'),
          _Fact(label: 'Encryption', value: encryption),
        ]),
        const SizedBox(height: 20),
        Row(children: [
          Expanded(
            child: Text('Uploaded today',
                style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75))),
          ),
          Text('${sizeLabel(usedBytes)} of ${sizeLabel(capBytes)}'),
        ]),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: share,
            minHeight: 8,
            backgroundColor: scheme.onSurface.withValues(alpha: 0.10),
          ),
        ),
      ]),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurface.withValues(alpha: 0.7),
              )),
      const SizedBox(height: 2),
      Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
    ]);
  }
}
