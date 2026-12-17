import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/checkup.dart';

final now = DateTime.utc(2026, 7, 1);

CheckFacts facts({
  ChannelFacts? vault,
  ChannelFacts? mirror,
  bool noMirror = false,
  int unfinished = 0,
  int notMirrored = 0,
  int missingPreviews = 0,
  int trashExpiring = 0,
  bool hasEncryption = false,
  bool recoveryKeySaved = true,
  bool? vaultTwoStep = true,
  bool? mirrorTwoStep = true,
  DateTime? lastVerify,
  bool lastVerifyClean = true,
  bool mirrorCanRead = true,
}) =>
    CheckFacts(
      vault: vault ?? const ChannelFacts(role: 'vault'),
      mirror: noMirror ? null : (mirror ?? const ChannelFacts(role: 'mirror')),
      mirrorCanRead: mirrorCanRead,
      unfinished: unfinished,
      notMirrored: notMirrored,
      missingPreviews: missingPreviews,
      trashExpiring: trashExpiring,
      hasEncryption: hasEncryption,
      recoveryKeySaved: recoveryKeySaved,
      vaultTwoStep: vaultTwoStep,
      mirrorTwoStep: mirrorTwoStep,
      lastVerify: lastVerify ?? now.subtract(const Duration(days: 2)),
      lastVerifyClean: lastVerifyClean,
      lastRestoreTest: now.subtract(const Duration(days: 2)),
      now: now,
    );

CheckItem item(List<CheckItem> l, String id) => l.firstWhere((i) => i.id == id);

void main() {
  test('a healthy drive has nothing that needs attention', () {
    final r = evaluateCheckup(facts());
    expect(r.where((i) => i.needsAttention), isEmpty);
    expect(item(r, 'channels').status, CheckStatus.ok);
    expect(item(r, 'mirrored').status, CheckStatus.ok);
  });

  test('a public channel, a timer and blocked saving each get a fix', () {
    final r = evaluateCheckup(facts(
      vault: const ChannelFacts(
        role: 'vault',
        isPrivate: false,
        autoDeleteSeconds: 86400,
        protectedContent: true,
      ),
    ));
    expect(item(r, 'vault-public').fixId, 'public:vault');
    expect(item(r, 'vault-autodelete').fixId, 'autodelete:vault');
    expect(item(r, 'vault-protected').fixId, 'protected:vault');
    expect(item(r, 'vault-public').status, CheckStatus.problem);
    expect(r.any((i) => i.id == 'channels'), isFalse);
  });

  test('a channel that is not owned by the account is a warning', () {
    final r = evaluateCheckup(
        facts(mirror: const ChannelFacts(role: 'mirror', isOwner: false)));
    expect(item(r, 'mirror-owner').status, CheckStatus.warning);
  });

  test('a missing channel is a problem with no fix button', () {
    final r = evaluateCheckup(
        facts(vault: const ChannelFacts(role: 'vault', found: false)));
    expect(item(r, 'vault-found').status, CheckStatus.problem);
    expect(item(r, 'vault-found').fixId, isNull);
  });

  test('files missing from the mirror offer to copy them', () {
    final r = evaluateCheckup(facts(notMirrored: 12));
    expect(item(r, 'not-mirrored').fixId, 'mirror-sync');
    expect(item(r, 'not-mirrored').title, contains('12 files'));
    expect(r.any((i) => i.id == 'mirrored'), isFalse);
  });

  test('no mirror account is a warning, not an error', () {
    final r = evaluateCheckup(facts(noMirror: true));
    expect(item(r, 'no-mirror').status, CheckStatus.warning);
    expect(r.any((i) => i.id.startsWith('twostep-mirror')), isFalse);
  });

  test('a mirror that cannot read the vault is a problem', () {
    final r = evaluateCheckup(facts(mirrorCanRead: false));
    expect(item(r, 'mirror-access').status, CheckStatus.problem);
  });

  test('the full check: never, recent, old and failed', () {
    final never = evaluateCheckup(CheckFacts(
      vault: const ChannelFacts(role: 'vault'), now: now,
    ));
    expect(item(never, 'verify').status, CheckStatus.warning);
    expect(item(never, 'verify').fixId, 'verify');

    expect(item(evaluateCheckup(facts()), 'verify').status, CheckStatus.ok);

    final old = evaluateCheckup(
        facts(lastVerify: now.subtract(const Duration(days: 45))));
    expect(item(old, 'verify').status, CheckStatus.warning);
    expect(item(old, 'verify').title, contains('45 days'));

    final failed = evaluateCheckup(facts(lastVerifyClean: false));
    expect(item(failed, 'verify').status, CheckStatus.problem);
  });

  test('two-step verification being off is flagged for the right account', () {
    final r = evaluateCheckup(facts(vaultTwoStep: false, mirrorTwoStep: true));
    expect(item(r, 'twostep-vault').status, CheckStatus.warning);
    expect(item(r, 'twostep-mirror').status, CheckStatus.ok);
    // Unknown answers are simply left out.
    final unknown = evaluateCheckup(facts(vaultTwoStep: null, mirrorTwoStep: null));
    expect(unknown.any((i) => i.id.startsWith('twostep')), isFalse);
  });

  test('an unconfirmed recovery key is flagged only when encryption is on', () {
    expect(
      evaluateCheckup(facts(recoveryKeySaved: false)).any((i) => i.id == 'recovery-key'),
      isFalse,
    );
    final r = evaluateCheckup(facts(hasEncryption: true, recoveryKeySaved: false));
    expect(item(r, 'recovery-key').status, CheckStatus.warning);
    expect(item(r, 'recovery-key').fixId, 'recovery-key');
  });

  test('housekeeping items offer their fixes', () {
    final r = evaluateCheckup(facts(
        missingPreviews: 40, trashExpiring: 3, unfinished: 2));
    expect(item(r, 'previews').fixId, 'previews');
    expect(item(r, 'trash-expiring').fixId, 'trash-restore');
    expect(item(r, 'unfinished').fixId, 'unfinished');
  });

  test('problems come first, then warnings, then notes, then good news', () {
    final r = evaluateCheckup(facts(
      vault: const ChannelFacts(role: 'vault', isPrivate: false),
      notMirrored: 1,
      missingPreviews: 5,
    ));
    final statuses = r.map((i) => i.status.index).toList();
    final sorted = [...statuses]..sort();
    // problem(1) < warning(2) < info(3) < ok(0) is the display order; compare by rank.
    const rank = {CheckStatus.problem: 0, CheckStatus.warning: 1, CheckStatus.info: 2, CheckStatus.ok: 3};
    final ranks = r.map((i) => rank[i.status]!).toList();
    expect(ranks, [...ranks]..sort());
    expect(statuses.length, sorted.length);
  });
}
