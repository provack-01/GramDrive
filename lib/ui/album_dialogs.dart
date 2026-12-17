import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';

/// Asks for a short piece of text. Returns null if cancelled.
Future<String?> askForText(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String action = 'OK',
}) {
  final controller = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(labelText: label),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text),
          child: Text(action),
        ),
      ],
    ),
  );
}

/// Lets the owner choose an album, or make a new one. Returns its name.
Future<String?> pickAlbum(BuildContext context, DriveController drive) async {
  final names = drive.albumList;
  final choice = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: ListView(shrinkWrap: true, children: [
          const ListTile(
            title: Text('Add to album', style: TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text('Albums only list files. Nothing is copied or moved.'),
          ),
          ListTile(
            leading: const Icon(Icons.add),
            title: const Text('New album…'),
            onTap: () => Navigator.pop(context, '\u0000new'),
          ),
          for (final n in names)
            ListTile(
              leading: const Icon(Icons.photo_album_outlined),
              title: Text(n),
              onTap: () => Navigator.pop(context, n),
            ),
        ]),
      ),
    ),
  );
  if (choice == null) return null;
  if (choice != '\u0000new') return choice;
  if (!context.mounted) return null;
  final name = await askForText(context,
      title: 'New album', label: 'Album name', action: 'Create');
  final clean = name?.trim() ?? '';
  return clean.isEmpty ? null : clean;
}
