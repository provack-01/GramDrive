/// "Check my drive": a list of plain checks, each with a result and, where
/// possible, a button that fixes it.

enum CheckStatus { ok, warning, problem, info }

class CheckItem {
  const CheckItem({
    required this.id,
    required this.group,
    required this.status,
    required this.title,
    required this.detail,
    this.fixId,
    this.fixLabel,
  });

  final String id;
  final String group;
  final CheckStatus status;
  final String title;
  final String detail;

  /// What the fix button does, and what it says. Null when nothing can be
  /// fixed from here (the detail says what to do instead).
  final String? fixId;
  final String? fixLabel;

  bool get needsAttention =>
      status == CheckStatus.warning || status == CheckStatus.problem;
}

/// What is known about one channel.
class ChannelFacts {
  const ChannelFacts({
    required this.role,
    this.found = true,
    this.isChannel = true,
    this.isPrivate = true,
    this.isOwner = true,
    this.autoDeleteSeconds = 0,
    this.protectedContent = false,
    this.error,
  });

  /// 'vault' or 'mirror'.
  final String role;
  final bool found;
  final bool isChannel;
  final bool isPrivate;
  final bool isOwner;
  final int autoDeleteSeconds;
  final bool protectedContent;
  final String? error;
}

/// Everything the checks need, gathered once.
class CheckFacts {
  const CheckFacts({
    required this.vault,
    this.mirror,
    this.mirrorCanRead = true,
    this.unfinished = 0,
    this.notMirrored = 0,
    this.missingPreviews = 0,
    this.trashExpiring = 0,
    this.hasEncryption = false,
    this.encryptionLocked = false,
    this.recoveryKeySaved = true,
    this.vaultTwoStep,
    this.mirrorTwoStep,
    this.lastVerify,
    this.lastVerifyClean = true,
    this.lastRestoreTest,
    this.lastRestoreClean = true,
    this.recoveryKeyTested = false,
    this.pendingIndexChanges = false,
    this.signedInDevices,
    required this.now,
  });

  final ChannelFacts vault;

  /// Null when there is no mirror account.
  final ChannelFacts? mirror;

  /// Whether the mirror account can read the vault channel (it must, to copy).
  final bool mirrorCanRead;
  final int unfinished;
  final int notMirrored;
  final int missingPreviews;
  final int trashExpiring;
  final bool hasEncryption;
  final bool encryptionLocked;
  final bool recoveryKeySaved;

  /// Null when it could not be found out.
  final bool? vaultTwoStep;
  final bool? mirrorTwoStep;
  final DateTime? lastVerify;
  final bool lastVerifyClean;
  final DateTime? lastRestoreTest;
  final bool lastRestoreClean;
  final bool recoveryKeyTested;
  final bool pendingIndexChanges;
  final int? signedInDevices;
  final DateTime now;
}

List<CheckItem> _channelChecks(ChannelFacts c) {
  final who = c.role == 'vault' ? 'Vault' : 'Mirror';
  final group = 'Storage';
  if (!c.found) {
    return [
      CheckItem(
        id: '${c.role}-found',
        group: group,
        status: CheckStatus.problem,
        title: '$who channel cannot be found',
        detail: c.error ??
            'The channel may have been deleted, or the account lost access. '
                'Use "Verify backups" to see what is affected.',
      ),
    ];
  }
  return [
    if (!c.isChannel)
      CheckItem(
        id: '${c.role}-kind',
        group: group,
        status: CheckStatus.warning,
        title: '$who is not a channel',
        detail: 'GramDrive expects a private channel.',
      ),
    if (!c.isPrivate)
      CheckItem(
        id: '${c.role}-public',
        group: group,
        status: CheckStatus.problem,
        title: '$who channel is public',
        detail: 'Anyone with the link can find it. Make it private again.',
        fixId: 'public:${c.role}',
        fixLabel: 'Make private',
      ),
    if (!c.isOwner)
      CheckItem(
        id: '${c.role}-owner',
        group: group,
        status: CheckStatus.warning,
        title: '$who channel is not owned by this account',
        detail: 'If the owner is lost, the channel and its files are deleted '
            'with it. A channel should belong to the account that holds it.',
      ),
    if (c.autoDeleteSeconds > 0)
      CheckItem(
        id: '${c.role}-autodelete',
        group: group,
        status: CheckStatus.problem,
        title: '$who channel deletes old messages by itself',
        detail: 'A self-destruct timer is set, so files would disappear. '
            'Turn it off.',
        fixId: 'autodelete:${c.role}',
        fixLabel: 'Turn it off',
      ),
    if (c.protectedContent)
      CheckItem(
        id: '${c.role}-protected',
        group: group,
        status: CheckStatus.problem,
        title: '$who channel blocks copying and saving',
        detail: 'With "Restrict saving content" on, the mirror cannot copy '
            'files from it and nothing can be downloaded.',
        fixId: 'protected:${c.role}',
        fixLabel: 'Allow saving',
      ),
  ];
}

/// Turns what is known into the list the person sees. Items that need
/// attention come first.
List<CheckItem> evaluateCheckup(CheckFacts f) {
  final items = <CheckItem>[];

  // ---- Storage -------------------------------------------------------------
  final channelItems = [
    ..._channelChecks(f.vault),
    if (f.mirror != null) ..._channelChecks(f.mirror!),
  ];
  items.addAll(channelItems);
  if (channelItems.isEmpty) {
    items.add(CheckItem(
      id: 'channels',
      group: 'Storage',
      status: CheckStatus.ok,
      title: f.mirror == null
          ? 'Your vault channel is private and yours'
          : 'Both channels are private and belong to their accounts',
      detail: 'No timers, no public link, and saving is allowed.',
    ));
  }
  if (f.unfinished > 0) {
    items.add(CheckItem(
      id: 'unfinished',
      group: 'Storage',
      status: CheckStatus.warning,
      title: '${f.unfinished} ${f.unfinished == 1 ? 'upload was' : 'uploads were'} never finished',
      detail: 'Parts of these files are stored but the files are incomplete, '
          'so they do not show in your folders. Upload them again, or clear '
          'the leftovers.',
      fixId: 'unfinished',
      fixLabel: 'Clear leftovers',
    ));
  }

  // ---- Copies --------------------------------------------------------------
  if (f.mirror == null) {
    items.add(const CheckItem(
      id: 'no-mirror',
      group: 'Copies',
      status: CheckStatus.warning,
      title: 'There is no second copy',
      detail: 'Your files are in one account only. If it is ever lost, so are '
          'they. Add a mirror account from the Upload tab.',
    ));
  } else {
    if (!f.mirrorCanRead) {
      items.add(const CheckItem(
        id: 'mirror-access',
        group: 'Copies',
        status: CheckStatus.problem,
        title: 'The mirror account cannot read the vault',
        detail: 'It must be a member of the vault channel to copy from it. '
            'Replace the mirror from the Upload tab.',
      ));
    }
    if (f.notMirrored > 0) {
      items.add(CheckItem(
        id: 'not-mirrored',
        group: 'Copies',
        status: CheckStatus.warning,
        title: '${f.notMirrored} ${f.notMirrored == 1 ? 'file is' : 'files are'} not in the mirror yet',
        detail: 'They are safe in the vault but have no second copy.',
        fixId: 'mirror-sync',
        fixLabel: 'Copy them now',
      ));
    } else if (f.mirrorCanRead) {
      items.add(const CheckItem(
        id: 'mirrored',
        group: 'Copies',
        status: CheckStatus.ok,
        title: 'Every file has a second copy',
        detail: 'The mirror matches the vault.',
      ));
    }
  }
  final verified = f.lastVerify;
  if (verified == null) {
    items.add(const CheckItem(
      id: 'verify',
      group: 'Copies',
      status: CheckStatus.warning,
      title: 'Your backups have never been checked',
      detail: 'A full check confirms every part of every file is still in '
          'Telegram. It can take a while for a large drive.',
      fixId: 'verify',
      fixLabel: 'Check now',
    ));
  } else {
    final days = f.now.difference(verified).inDays;
    if (!f.lastVerifyClean) {
      items.add(const CheckItem(
        id: 'verify',
        group: 'Copies',
        status: CheckStatus.problem,
        title: 'The last full check found missing copies',
        detail: 'Run it again to see what is missing and repair what can be.',
        fixId: 'verify',
        fixLabel: 'Check again',
      ));
    } else if (days >= 30) {
      items.add(CheckItem(
        id: 'verify',
        group: 'Copies',
        status: CheckStatus.warning,
        title: 'The last full check was $days days ago',
        detail: 'Check now and then, so a lost file is noticed early.',
        fixId: 'verify',
        fixLabel: 'Check now',
      ));
    } else {
      items.add(CheckItem(
        id: 'verify',
        group: 'Copies',
        status: CheckStatus.ok,
        title: 'Backups checked ${days == 0 ? 'today' : '$days days ago'}',
        detail: 'Every part was found in Telegram.',
        fixId: 'verify',
        fixLabel: 'Check again',
      ));
    }
  }

  // A backup you have never restored is a guess.
  final restored = f.lastRestoreTest;
  if (restored == null) {
    items.add(const CheckItem(
      id: 'restore-test',
      group: 'Copies',
      status: CheckStatus.warning,
      title: 'You have never tested a restore',
      detail: 'A backup is only proven when you get a file back out of it. '
          'The restore test downloads a few files from both copies and checks '
          'they are exactly what you stored.',
      fixId: 'restore-test',
      fixLabel: 'Test now',
    ));
  } else {
    final days = f.now.difference(restored).inDays;
    if (!f.lastRestoreClean) {
      items.add(const CheckItem(
        id: 'restore-test',
        group: 'Copies',
        status: CheckStatus.problem,
        title: 'The last restore test failed',
        detail: 'At least one copy could not be restored. Open the test to see '
            'which, then use "Verify backups" to repair.',
        fixId: 'restore-test',
        fixLabel: 'See and retest',
      ));
    } else if (days >= 90) {
      items.add(CheckItem(
        id: 'restore-test',
        group: 'Copies',
        status: CheckStatus.warning,
        title: 'The last restore test was $days days ago',
        detail: 'Test again now and then, so a problem shows up while you can '
            'still fix it.',
        fixId: 'restore-test',
        fixLabel: 'Test again',
      ));
    } else {
      items.add(CheckItem(
        id: 'restore-test',
        group: 'Copies',
        status: CheckStatus.ok,
        title: 'A restore test passed ${days == 0 ? 'today' : '$days days ago'}',
        detail: 'Files came back from both copies exactly as stored.',
        fixId: 'restore-test',
        fixLabel: 'Test again',
      ));
    }
  }

  // ---- Security --------------------------------------------------------------
  void twoStep(String who, bool? on) {
    if (on == null) return;
    items.add(CheckItem(
      id: 'twostep-$who',
      group: 'Security',
      status: on ? CheckStatus.ok : CheckStatus.warning,
      title: on
          ? 'Two-step verification is on for the $who account'
          : 'Two-step verification is off for the $who account',
      detail: on
          ? 'A stolen login code alone cannot open it.'
          : 'Without it, anyone who gets a login code can take the account. '
              'Turn it on in Telegram: Settings, Privacy and Security, '
              'Two-Step Verification.',
    ));
  }

  twoStep('vault', f.vaultTwoStep);
  if (f.mirror != null) twoStep('mirror', f.mirrorTwoStep);

  if (f.hasEncryption) {
    if (f.encryptionLocked) {
      items.add(const CheckItem(
        id: 'locked',
        group: 'Security',
        status: CheckStatus.info,
        title: 'Encryption is locked',
        detail: 'Unlock it from the Upload tab to see encrypted previews.',
      ));
    }
    items.add(CheckItem(
      id: 'recovery-key',
      group: 'Security',
      status: f.recoveryKeySaved ? CheckStatus.ok : CheckStatus.warning,
      title: f.recoveryKeyTested
          ? 'Your recovery key was tested and works'
          : f.recoveryKeySaved
          ? 'You confirmed saving your recovery key'
          : 'You have not confirmed saving your recovery key',
      detail: f.recoveryKeySaved
          ? 'If you forget your passphrase, the key still opens your files.'
          : 'It was shown once when you set up encryption. Without it and '
              'without your passphrase, encrypted files cannot be opened by '
              'anyone. Only confirm if you really saved it.',
      fixId: f.recoveryKeySaved ? null : 'recovery-key',
      fixLabel: f.recoveryKeySaved ? null : 'I have saved it',
    ));
  }
  if (f.signedInDevices != null) {
    items.add(CheckItem(
      id: 'devices',
      group: 'Security',
      status: CheckStatus.info,
      title: 'The vault account is signed in on ${f.signedInDevices} '
          '${f.signedInDevices == 1 ? 'device' : 'devices'}',
      detail: 'Open Telegram, Settings, Devices, and end any session you do '
          'not recognise.',
    ));
  }

  // ---- Housekeeping --------------------------------------------------------
  if (f.missingPreviews > 0) {
    items.add(CheckItem(
      id: 'previews',
      group: 'Housekeeping',
      status: CheckStatus.info,
      title: '${f.missingPreviews} ${f.missingPreviews == 1 ? 'picture has' : 'pictures have'} no preview',
      detail: 'Previews make browsing fast. They are made from the files.',
      fixId: 'previews',
      fixLabel: 'Make previews',
    ));
  }
  if (f.trashExpiring > 0) {
    items.add(CheckItem(
      id: 'trash-expiring',
      group: 'Housekeeping',
      status: CheckStatus.warning,
      title: '${f.trashExpiring} ${f.trashExpiring == 1 ? 'file in the Trash is' : 'files in the Trash are'} about to be deleted for good',
      detail: 'Files stay in the Trash for 30 days. Put them back if you '
          'still want them.',
      fixId: 'trash-restore',
      fixLabel: 'Put them back',
    ));
  }
  if (f.pendingIndexChanges) {
    items.add(const CheckItem(
      id: 'index',
      group: 'Housekeeping',
      status: CheckStatus.info,
      title: 'Some changes are not saved to Telegram yet',
      detail: 'They are published a few minutes after you stop changing '
          'things. Other devices see them then.',
      fixId: 'sync',
      fixLabel: 'Save now',
    ));
  }

  final order = {
    CheckStatus.problem: 0,
    CheckStatus.warning: 1,
    CheckStatus.info: 2,
    CheckStatus.ok: 3,
  };
  items.sort((a, b) => order[a.status]!.compareTo(order[b.status]!));
  return items;
}
