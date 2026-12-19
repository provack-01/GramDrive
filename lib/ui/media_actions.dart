import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../drive/delete_guard.dart';
import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import '../platform/android_folder_import.dart';
import 'delete_dialog.dart';

void toast(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}

/// Saves a copy of a file to a folder the owner picks.
Future<void> saveCopy(BuildContext context, DriveController d, DriveEntry e) async {
  if (!context.mounted) return;
  toast(context, 'Saving ${e.name}…');
  try {
    if (AndroidFolderImport.supported) {
      final saved = await AndroidFolderImport.pickFolderAndSave(d, e);
      if (saved != null && context.mounted) toast(context, 'Saved to $saved');
      return;
    }
    final dir = await FilePicker.getDirectoryPath();
    if (dir == null) return;
    final saved = await d.restore(e, dir);
    if (context.mounted) toast(context, 'Saved to $saved');
  } catch (err) {
    if (context.mounted) toast(context, 'Could not save: $err');
  }
}

/// Moves files to the Trash after asking (more firmly for many at once).
/// Returns true if they were moved.
Future<bool> trashWithConfirm(
  BuildContext context,
  DriveController d,
  Set<String> ids,
) async {
  final level = d.deleteLevel(ids, permanent: false);
  final bool ok;
  if (level != DeleteLevel.normal) {
    ok = await confirmBigDelete(
      context,
      level: level,
      permanent: false,
      count: ids.length,
      total: d.completeCount,
      bytes: d.bytesOf(ids),
    );
  } else {
    final label = '${ids.length} file${ids.length == 1 ? '' : 's'}';
    ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('Move $label to the Trash?'),
            content: const Text('You can put them back within 30 days.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Move to Trash'),
              ),
            ],
          ),
        ) ??
        false;
  }
  if (!ok) return false;
  try {
    await d.trashEntries(ids);
    return true;
  } catch (err) {
    if (context.mounted) toast(context, '$err');
    return false;
  }
}

/// Opens a file with another app (for a video the player cannot show).
Future<void> openWithOtherApp(
  BuildContext context,
  DriveController d,
  DriveEntry e,
) async {
  try {
    final file = await d.previewFile(e);
    if (Platform.isWindows) {
      await Process.start('cmd', ['/c', 'start', '', file.path]);
    } else if (Platform.isMacOS) {
      await Process.start('open', [file.path]);
    } else if (context.mounted) {
      toast(context, 'Saved in the preview cache: ${file.path}');
    }
  } catch (err) {
    if (context.mounted) toast(context, 'Could not open: $err');
  }
}

/// Hands a copy of a file to the system's share sheet (messages, mail, other
/// apps). It is a copy: nothing is made public and no link is created.
Future<void> shareCopy(BuildContext context, DriveController d, DriveEntry e) async {
  try {
    toast(context, 'Getting ${e.name}…');
    final file = await d.previewFile(e);
    if (!context.mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(ShareParams(
      files: [XFile(file.path, name: e.name)],
      sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    ));
  } catch (err) {
    if (context.mounted) toast(context, 'Could not share: $err');
  }
}
