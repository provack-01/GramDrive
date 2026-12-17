import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../platform/app_log.dart';
import '../platform/update_check.dart';
import '../telegram/account.dart';
import '../telegram/proxy.dart';
import '../telegram/proxy_service.dart';
import 'media_actions.dart';
import 'sections.dart';

/// Connection (proxy), updates and the log for bug reports.
class HelpCard extends StatefulWidget {
  const HelpCard({super.key, required this.accounts});
  final List<AccountController> accounts;

  @override
  State<HelpCard> createState() => _HelpCardState();
}

class _HelpCardState extends State<HelpCard> {
  ProxyConfig? _proxy;
  String _version = '';
  String _updateText = '';
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    ProxyService.load().then((p) {
      if (mounted) setState(() => _proxy = p);
    });
    PackageInfo.fromPlatform().then((i) {
      if (mounted) setState(() => _version = i.version);
    });
  }

  Future<void> _update() async {
    setState(() {
      _checking = true;
      _updateText = '';
    });
    try {
      final info = await checkForUpdate(_version);
      setState(() => _updateText = info.available
          ? 'Version ${info.version} is available: ${info.url ?? 'see GitHub'}'
          : 'You have the latest version ($_version).');
    } catch (e) {
      setState(() => _updateText = 'Could not check: $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _editProxy() async {
    final link = TextEditingController();
    final server = TextEditingController(text: _proxy?.server ?? '');
    final port = TextEditingController(text: _proxy == null ? '' : '${_proxy!.port}');
    final user = TextEditingController(text: _proxy?.username ?? '');
    final pass = TextEditingController(text: _proxy?.password ?? '');
    final secret = TextEditingController(text: _proxy?.secret ?? '');
    var kind = _proxy?.kind ?? ProxyKind.socks5;
    String? problem;
    final saved = await showDialog<ProxyConfig>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('Connect through a proxy'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Only needed where Telegram is blocked. Paste a proxy link, or fill in the details.'),
                const SizedBox(height: 8),
                TextField(
                  controller: link,
                  decoration: const InputDecoration(labelText: 'Proxy link (tg://… or t.me/…)'),
                  onChanged: (v) {
                    final c = parseProxyLink(v);
                    if (c == null) return;
                    setLocal(() {
                      kind = c.kind;
                      server.text = c.server;
                      port.text = '${c.port}';
                      user.text = c.username;
                      pass.text = c.password;
                      secret.text = c.secret;
                    });
                  },
                ),
                const SizedBox(height: 8),
                SegmentedButton<ProxyKind>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: ProxyKind.socks5, label: Text('SOCKS5')),
                    ButtonSegment(value: ProxyKind.http, label: Text('HTTP')),
                    ButtonSegment(value: ProxyKind.mtproto, label: Text('MTProto')),
                  ],
                  selected: {kind},
                  onSelectionChanged: (s) => setLocal(() => kind = s.first),
                ),
                TextField(controller: server, decoration: const InputDecoration(labelText: 'Address')),
                TextField(
                  controller: port,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Port'),
                ),
                if (kind == ProxyKind.mtproto)
                  TextField(controller: secret, decoration: const InputDecoration(labelText: 'Secret'))
                else ...[
                  TextField(controller: user, decoration: const InputDecoration(labelText: 'User name (if any)')),
                  TextField(controller: pass, obscureText: true, decoration: const InputDecoration(labelText: 'Password (if any)')),
                ],
                if (problem != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(problem!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final c = ProxyConfig(
                  kind: kind,
                  server: server.text.trim(),
                  port: int.tryParse(port.text.trim()) ?? 0,
                  username: user.text.trim(),
                  password: pass.text,
                  secret: secret.text.trim(),
                );
                final why = checkProxy(c);
                if (why != null) {
                  setLocal(() => problem = why);
                } else {
                  Navigator.pop(context, c);
                }
              },
              child: const Text('Use this proxy'),
            ),
          ],
        ),
      ),
    );
    for (final c in [link, server, port, user, pass, secret]) {
      c.dispose();
    }
    if (saved == null) return;
    await ProxyService.save(saved);
    final problemText = await ProxyService.apply(widget.accounts, saved);
    if (!mounted) return;
    setState(() => _proxy = saved);
    toast(context, problemText == null ? 'Using ${saved.label}.' : 'Saved, but: $problemText');
  }

  Future<void> _proxyOff() async {
    await ProxyService.save(null);
    await ProxyService.apply(widget.accounts, null);
    if (!mounted) return;
    setState(() => _proxy = null);
    toast(context, 'Connecting directly again.');
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionHeader('Connection and help'),
      ActionTile(
        icon: Icons.vpn_lock_outlined,
        title: 'Proxy',
        subtitle: _proxy == null
            ? 'Not used. Set one up if Telegram is blocked where you are.'
            : 'Using ${_proxy!.label}',
        onTap: _editProxy,
        trailing: _proxy == null ? null : TextButton(onPressed: _proxyOff, child: const Text('Turn off')),
      ),
      ActionTile(
        icon: Icons.system_update_alt,
        title: 'Check for updates',
        subtitle: _updateText.isNotEmpty
            ? _updateText
            : 'You have version ${_version.isEmpty ? '…' : _version}. Only asks GitHub when you press this.',
        onTap: _checking ? null : _update,
        trailing: _checking
            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : null,
      ),
      ActionTile(
        icon: Icons.bug_report_outlined,
        title: 'Copy the log for a bug report',
        subtitle: 'Keys, passwords, phone numbers, e-mail addresses and your user name are hidden first.',
        onTap: () async {
          final text = await AppLog.forReport();
          await Clipboard.setData(ClipboardData(text: text));
          if (mounted) toast(context, 'Copied. Paste it where you report the problem.');
        },
      ),
      if (Platform.isWindows || Platform.isMacOS)
        ActionTile(
          icon: Icons.folder_open,
          title: 'Open the log folder',
          subtitle: 'The log stays on this computer.',
          onTap: () async {
            final dir = await AppLog.folder();
            await Process.start(Platform.isWindows ? 'explorer' : 'open', [dir]);
          },
        ),
    ]);
  }
}
