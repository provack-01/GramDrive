<div align="center">

# GramDrive

**Private, encrypted backup for your photos and files, stored in your own Telegram account, with a second account as a safety net.**

![Status](https://img.shields.io/badge/status-early%20beta-orange)
![Flutter](https://img.shields.io/badge/Flutter-3.50-02569B?logo=flutter&logoColor=white)
![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Android%20%7C%20macOS-blue)
![Tests](https://img.shields.io/badge/tests-217%20passing-brightgreen)
![Telemetry](https://img.shields.io/badge/telemetry-none-success)

</div>

GramDrive turns the Telegram account you already have into a personal cloud drive. Your files live in **private channels that only you can see**, optionally **sealed with encryption before they leave your device**, and can be **copied to a second Telegram account** so that losing one account never means losing your files.

There is no GramDrive server. Your device talks straight to Telegram.

> **Early beta.** GramDrive is being built and tested step by step. Keep another copy of anything you cannot afford to lose, and read [Responsible use](#responsible-use) first.

---

## Why GramDrive

Telegram gives generous free storage, but a Telegram account can be locked or banned without warning, and **everything an account owns is deleted with it**. Most "Telegram as a drive" tools use one account and hope for the best.

GramDrive is built around that risk:

- **Two accounts, two copies.** A *vault* account holds your files. An optional *mirror* account keeps its own copy, made **inside Telegram's servers** (nothing is uploaded twice).
- **Either one can take over.** If one account is lost, the other still has everything, and you can add a new one in a few taps. If both work, you can swap their roles.
- **Slow and steady by design.** Uploads follow a daily allowance that ramps up gently and is shared by all your devices. This avoids the bursts that get new accounts flagged.

## Highlights

| | |
|---|---|
| **Private and encrypted** | Optional client-side encryption (Argon2id passphrase, per-file keys, XChaCha20-Poly1305 in 1 MB chunks) with a recovery key. File names and the index are sealed too. Tampering is detected. |
| **Two-account mirroring** | Server-side copy to a second account. Add it any time, swap roles, or replace a lost account without re-uploading. |
| **Scales to huge libraries** | The index in Telegram is a full file plus small "what changed" updates, and the drive is saved on your device as a snapshot plus a journal of changes. Saving after each uploaded file stays quick, and updates stay a few kilobytes, even with hundreds of thousands of files. |
| **Works across devices** | Sign in on a new phone or PC and recover your whole drive from Telegram. Changes from different devices merge safely. |
| **A real drive in This PC** | Mount your files as a drive in Windows Explorer (WinFsp and rclone), with streaming reads and a local cache that is wiped when you unmount. |
| **Made for photos** | Media wall with zoom, a **Photos timeline** with date headings and a month scroll bar, **favourites and albums**, a swipe-through gallery viewer whose buttons fade away, video thumbnails, and previews that stay encrypted on disk. |
| **In-app video player** | Plays videos while they download, remembers where you stopped, speed control, subtitles and audio tracks, picture-in-picture on Android. |
| **Your upload rules** | Wi-Fi only, only while charging, quiet hours, a gentle pace, and your own daily limit (with a warning above the safe default). Anything waiting carries on by itself. |
| **Phone backup that checks itself** | Backs up chosen photo albums in the background, files them by year and month, shows what is not backed up yet, and offers *Free up space*, which removes a picture only after Telegram confirms every copy right now. |
| **Tray and notifications** | On Windows, keeps uploading from the tray icon after the window is closed; notifications tell you when uploads finish or need you. |
| **Files app on Android** | Your drive appears in the phone's own Files app, so other apps can open, add and share files. |
| **Organised your way** | Optional automatic Year / Month filing of new uploads, virtual folders (instant rename and move, no re-upload), Trash with 30-day recovery, search, seven view modes. |
| **Upload that explains itself** | Queue that survives restarts, live progress, speed and time left, pause, retry, drag and drop. |
| **Automatic backup** | Watch folders (and the camera folder on Android) and back them up on their own. Never deletes anything. |
| **Offline copy** | Save a full, readable copy of your drive on a disk of your own (with a list of every file and checksums you can verify with standard tools). Run it again any time and only new files are added. |
| **Storage overview and self-checks** | See what is in your drive by type and year, how much is protected in both accounts, and what could be tidied. The drive also checks itself monthly or weekly: it proves every copy is still in Telegram, restores a few files, and tells you the result. |
| **Offline files** | Keep chosen files or whole folders on a device so they open without the internet. Encrypted files stay encrypted on disk. New files in a kept folder are added automatically. |
| **Search and filters** | Search by words and year, and narrow by type, date, size, star, album, or files not yet in both accounts. All on your device. |
| **Memories, archive, slideshow, share** | An "On this day" strip, an archive that hides clutter from the timeline, a slideshow, and sharing a copy through the system share sheet (never a public link). |
| **Documents, music and photo editing** | Read PDFs and text files and play music inside the app. Rotate, flip, crop and adjust a picture; the edit is saved as a new version and the original is kept. |
| **Connection and help** | Optional proxy for places where Telegram is blocked, a manual update check, and a cleaned log you can copy for a bug report. |
| **Duplicate finder** | Finds files stored more than once (even under different names), keeps the best copy with every star and album, and moves the extras to the Trash. |
| **Protects against mistakes** | Mass-delete guard, duplicate-post protection, backup verification, large-file splitting that resumes where it stopped. |

## How it works

```mermaid
flowchart LR
    You[Your device<br/>GramDrive] -->|TDLib, your own API key| V[(Vault channels<br/>Telegram account A)]
    V -. copied inside Telegram .-> M[(Mirror channels<br/>Telegram account B)]
    You -->|WebDAV, this PC only| D[Drive in This PC]
    D --> You
    V --- I[Encrypted index<br/>pinned in the channel]
    I -->|rebuilds your drive| N[New device]
```

- **Index.** A small encrypted file pinned in your channel lists every folder and file. A new device downloads it and your whole drive appears. Nothing important lives only on one device.
- **Files.** Each file is one Telegram message (large files are split into parts under 2 GB and shown as one). With encryption on, Telegram only ever sees random-looking data.
- **Mirror.** Accounts are tied together in the index, so GramDrive always knows which copy is which.

## Built to avoid account bans

Nothing can guarantee a Telegram account is never restricted, but GramDrive avoids the behaviour that triggers restrictions:

- **Your own API key** (never a shared one) and **no telemetry**, so there is no pattern to link users.
- **A daily upload allowance** that starts small and grows, shared across all your devices, with random pauses between files and parts.
- **Respects "slow down" replies** from Telegram and waits as long as it is told.
- **Mirrors by server-side copy**, which halves upload traffic compared with uploading twice.
- **Spaced-out channel creation**, appears "offline" while syncing, and searches run on your device, never against Telegram.

## Platform status

| Platform | Status |
|---|---|
| Windows | Built and used daily. Includes the drive in This PC. |
| Android | Builds and installs. Background upload and camera backup are in place; broader testing is ongoing. |
| macOS | Builds, installs and runs day to day. |
| iOS, Linux | Not targeted yet. |

## Getting started

### 1. You need

- [Flutter](https://docs.flutter.dev/get-started/install) (3.50 or newer)
- A Telegram **API ID and API hash** of your own: sign in at [my.telegram.org](https://my.telegram.org), choose *API development tools*, and create an app
- Windows: Visual Studio Build Tools with the C++ desktop workload. Android: the Android SDK

### 2. Add your API credentials

```bash
cp secrets.example.json secrets.json
```

Open `secrets.json` and fill in `TG_API_ID` and `TG_API_HASH`. This file is ignored by git and never leaves your machine.

### 3. Run it

```bash
flutter pub get
flutter run --dart-define-from-file=secrets.json
```

### 4. Build

```bash
# Android (one APK per processor type)
flutter build apk --release --split-per-abi --dart-define-from-file=secrets.json

# Windows
flutter build windows --release --dart-define-from-file=secrets.json
```

The Android build bundles the Telegram library (TDLib). **On Windows, TDLib must be built once** and placed in `windows/tdlib/windows-x64/tdjson.dll`; see [Building TDLib for Windows](#building-tdlib-for-windows).

### Android release signing

Without any setup, `flutter build apk --release` signs with Flutter's debug keys, which is fine for trying it on your own phone. To publish your own build (e.g. to the Play Store), create your own keystore and it will be picked up automatically:

```bash
keytool -genkeypair -v -keystore android/app/keystore/release.jks \
  -alias gramdrive -keyalg RSA -keysize 2048 -validity 10000
cp android/key.properties.example android/key.properties
# edit android/key.properties with the passwords you just chose and the storeFile path above
```

`android/key.properties` and any `.jks`/`.keystore` file are git-ignored and must never be committed — whoever holds that file can sign updates to your app identity, and if it is ever lost there is no way to recover it.

### Building TDLib for Windows

GramDrive uses [TDLib](https://github.com/tdlib/td), Telegram's official client library. The Android package ships ready-made binaries. For Windows, build `tdjson.dll` from the TDLib commit that matches the `handy_tdlib` package, following [TDLib's build instructions](https://github.com/tdlib/td#building), and copy it to `windows/tdlib/windows-x64/`. Build in a folder path **without spaces**, or the dependency builder fails.

### The drive in This PC (optional)

In **Settings**, press **Mount in This PC**. GramDrive installs [WinFsp](https://winfsp.dev) and [rclone](https://rclone.org) for you (Windows asks permission once) and shows your files as a normal drive. It listens only on your computer, behind a password that is created per install.

## Project layout

```
lib/
  telegram/    TDLib client, sign-in, account handling
  drive/       index, uploads, mirroring, trash, recovery, safety checks
  crypto/      encryption (keys, chunks, index sealing)
  dav/         local WebDAV server and the Windows/macOS drive mount
  ui/          screens: files, upload, settings, sign-in flow, viewer
test/          217 automated tests (encryption, index merge, recovery, safety)
```

Run the tests with `flutter test`.

## Roadmap

- [x] Two-account mirroring, swap and replace, recovery on a new device
- [x] Encryption, Trash, media wall, viewer, upload progress, drive in This PC
- [x] Mass-delete guard and duplicate-post protection
- [x] File versions, "check my drive" and restore test
- [x] Upload rules (Wi-Fi, charging, quiet hours, daily limit)
- [x] Phone backup with a safe "free up space"
- [x] Timeline, favourites, albums, gallery viewer and in-app video player
- [x] Tray icon, notifications and the Android Files app
- [ ] Imports (Google Photos, Telegram chats, links) and offline export
- [x] Duplicate finder
- [x] Offline export and Year / Month filing of new uploads
- [x] Offline files, search filters, memories, archive, slideshow, share, document and music viewer, photo editing, proxy, update check, log
- [ ] More languages (needs every on-screen text moved into translation files), search inside documents, look-alike photos

## FAQ

**Can I lose my files?** Telegram can lock an account at any time. That is exactly why the mirror account exists. For anything irreplaceable, also keep a copy outside Telegram.

**Do I need Telegram Premium?** No. Files over 2 GB are split into parts and put back together automatically.

**Can Telegram or GramDrive read my files?** With encryption on, only you can: files are sealed on your device before upload, and GramDrive has no server. Without encryption, files are stored as they are in your private channels.

**What if I forget my passphrase?** Use the recovery key shown when you set up encryption. If you lose both, the encrypted files cannot be opened by anyone.

**Is it allowed?** GramDrive uses Telegram's public API with your own credentials. Telegram's terms still apply to how you use your account. See below.

## Responsible use

GramDrive is an independent project. It is **not affiliated with, endorsed by, or sponsored by Telegram**. You are responsible for following [Telegram's Terms of Service](https://telegram.org/tos) and for the content you store. Do not use GramDrive for anything illegal or to host content you do not have the right to store. The software is provided as it is, with no warranty.

## Contributing

Issues and ideas are welcome. Please run `flutter analyze` and `flutter test` before opening a pull request, and never include API keys, sessions, signing keystores/passwords or personal files in an issue or commit. To report a security problem, use the repository's private *Report a vulnerability* option instead of a public issue.

## Acknowledgements

GramDrive was shaped by studying open-source projects in this space, including Telegrive, TDrive, Telegram-Drive, teledrive, NoBuf, Tele2Drive, craft_cloud and folded-app. Their ideas inspired parts of the design; GramDrive's code is its own. It is built on [Flutter](https://flutter.dev), [TDLib](https://github.com/tdlib/td) (via `handy_tdlib`), and the open-source Flutter packages listed in `pubspec.yaml`. The Inter typeface is included under the SIL Open Font License (see `assets/fonts/OFL.txt`).

## License

See [LICENSE](LICENSE).
