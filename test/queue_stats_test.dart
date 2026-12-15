import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_controller.dart';
import 'package:gramdrive/telegram/account.dart';

UploadItem item(String name, int size, ItemStatus status, double progress) =>
    UploadItem(path: '/x/$name', name: name, folder: '', size: size)
      ..status = status
      ..progress = progress;

void main() {
  late DriveController d;
  setUp(() {
    d = DriveController(
      vault: AccountController(id: 'vault', label: 'Vault'),
      mirror: AccountController(id: 'mirror', label: 'Mirror'),
    );
  });

  test('overall progress counts finished files fully and others by progress', () {
    d.queue.addAll([
      item('done.jpg', 1000, ItemStatus.done, 0),
      item('half.mp4', 2000, ItemStatus.uploading, 0.5),
      item('wait.png', 1000, ItemStatus.queued, 0),
    ]);
    expect(d.queueTotalBytes, 4000);
    expect(d.queueDoneBytes, 2000); // 1000 done + 1000 of the second
  });

  test('cancelled files are left out of the totals', () {
    d.queue.addAll([
      item('a.jpg', 1000, ItemStatus.queued, 0),
      item('b.jpg', 3000, ItemStatus.queued, 0)..cancelled = true,
    ]);
    expect(d.queueTotalBytes, 1000);
  });

  test('retrying puts only failed files back in the queue', () {
    final failed = item('bad.mp4', 500, ItemStatus.failed, 0.4)..detail = 'Timed out';
    final ok = item('ok.jpg', 500, ItemStatus.done, 1);
    d.queue.addAll([failed, ok]);
    d.retryFailed();
    expect(failed.status, ItemStatus.queued);
    expect(failed.progress, 0);
    expect(failed.detail, '');
    expect(ok.status, ItemStatus.done);
  });

  test('cancelling everything empties what has not been stored', () {
    d.queue.addAll([
      item('done.jpg', 10, ItemStatus.done, 1),
      item('a.jpg', 10, ItemStatus.queued, 0),
      item('b.jpg', 10, ItemStatus.failed, 0),
    ]);
    d.cancelAll();
    expect(d.queue.map((i) => i.name), ['done.jpg']);
  });
}
