# GramDrive: handoff for the next session

Read this first, then `README.md`. It records what is not obvious from the code.

## What this is
GramDrive is a private storage and backup app that uses the owner's own Telegram accounts as storage. It targets Windows, Android and macOS (Flutter plus TDLib). The owner backs up personal files (about 500 GB) and wants safety first and a low chance of account bans.

- **Vault account:** holds the files, in private channels.
- **Mirror account (optional):** keeps a second copy, made by a server-side copy inside Telegram, so nothing is uploaded twice.
- **No server and no telemetry.** Everything is in the owner's Telegram accounts and on their devices.

## How to work with this owner
- Explain in plain, non-technical words. Say what was tested and what was not.
- **Ask before building a new feature** unless the owner has approved it. They have approved everything built so far; the open items below are not yet approved.
- **No app lock or PIN.** The owner said it is not needed. Do not suggest it again.
- After a change, say what to test. Rebuild Windows and Android.
- Never put the owner's e-mail or other personal details into outside requests or commits. Commits use the GitHub no-reply address; end commit messages with `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.
- Before any push, scan the staged changes for keys, tokens, e-mail addresses and local paths.
- Pushing to GitHub happens only when the owner asks ("push everything to GitHub").

## Moving to the Mac (what is missing from the clone)
1. `secrets.json` (Telegram `TG_API_ID` and `TG_API_HASH`). It is git-ignored on purpose. The owner copies it over privately. Run the app with `--dart-define-from-file=secrets.json`.
2. **macOS has never been run.** Needs Flutter, Xcode, CocoaPods. Expect first-run fixes. Not yet checked: that the Telegram engine's macOS binaries are in place, the macOS drive mount (`MountManager._mountMac`), and the tray (Windows only so far).
3. The Windows TDLib build, WinFsp and the rclone auto-install are Windows-only.

## Architecture in one page
- **Accounts:** `lib/telegram/` (TDLib through `handy_tdlib`, JSON requests). `AccountController` handles sign-in states. `proxy.dart` and `proxy_service.dart` add optional proxies.
- **Drive:** `lib/drive/drive_controller.dart` is the large core: channels, upload queue (`_process`), mirroring, thumbnails, trash, versions, checks, index publishing, offline copies, account replacement.
- **Data:** `drive_state.dart` (`DriveEntry`, `DriveState`). The drive is saved on a device as a **snapshot plus a journal** (`entry_store.dart`), so a save costs a few KB even at 200,000 files. Changed files are found by fingerprint and tracked in `pending`.
- **Index in Telegram** (`index_codec.dart`, `index_plan.dart`): one full pinned index file, followed by small "update" files listing only what changed. The pinned message's caption (`gdindex3 {"d":[ids]}`) lists the updates. Updates fold into a new full index after 40 updates, when large, or when accounts change roles. Merging is by file id and newest change wins; deletions use tombstones. A single shared daily upload allowance is kept per device in a ledger.
- **Safety design:** own API id and hash, a daily upload cap (5 GB, then 15, then 35, or the owner's own), paced uploads, spaced channel creation, mass-delete guard, duplicate-post protection, optional encryption (Argon2id, XChaCha20-Poly1305 in 1 MiB chunks, per-file keys, encrypted index).
- **UI:** `lib/ui/` with Material 3. Tabs are Photos, Files, Upload, Settings (`shell.dart`). The viewer is `viewer.dart` plus `video_page.dart` (media_kit).
- **Local server:** `lib/dav/` is a WebDAV server on 127.0.0.1 with a random password. It serves the Windows drive, video streaming and the Android Files app (`android/.../GramDriveProvider.kt`).
- **Other modules:** `lib/import/` (Google Photos export, folders, OneDrive through rclone), `lib/export/` (offline copy to a disk), `lib/media/` (photo editing, playback memory), `lib/platform/` (notifications, tray, health scheduler, log, update check).

## What exists (all approved, tested with unit tests, 217 passing)
Two-account mirroring with swap and replace; encryption; Trash with 30-day recovery; versions; mass-delete guard; duplicate-post protection; Check my drive; Restore test; automatic monthly health check; Storage overview; Photos tab (timeline, scroll bar, stars, albums, archive, "On this day", slideshow); swipe gallery viewer; in-app video player; document, text and music viewer; photo editing; share a copy; search filters; keep on this device (offline); upload rules (Wi-Fi only, charging, quiet hours, gentle pace, own daily limit); Android phone backup with a careful "free up space"; Windows tray and notifications; Android Files app link; Year/Month filing of new uploads; imports (Google Photos export, any folder, OneDrive through rclone); offline export; duplicate finder; proxy; update check; cleaned log.

## Honest testing status
- **Unit tests cover the logic.** They do **not** run real Telegram calls.
- **Never tried against the owner's real Telegram accounts:** the changes-only index (update files, caption editing, reading with updates), offline copying, the automatic health check, the OneDrive sign-in (rclone), the Google Photos import on a real export, offline export on real files, the new PDF viewer on real PDFs, phone backup and "free up space" on a real phone.
- Windows debug build and Android release APKs build. Windows was run by the owner earlier; the newest features were not yet used.
- Before the changes-only index was first run, the owner's old saved drive file was backed up as `drive_state.before-index-update.json` on the Windows PC (not in Git).

## Open items (not approved yet; ask first)
- More languages (needs every on-screen text moved into translation files first, a large step).
- Search inside documents; places by GPS; look-alike photo finder (suggest only, never clean automatically).
- Add a `macOS` check of everything above once the app runs there.
- Optional: `HANDOFF.md` is a snapshot; update it when the plan changes.

## First steps on the Mac
1. `flutter pub get`, then `flutter test` (all tests should pass; some use the Windows-only rclone and skip if missing).
2. Put `secrets.json` in the project root, then `flutter run -d macos --dart-define-from-file=secrets.json`.
3. Fix macOS build problems one by one, and report each plainly to the owner.
4. Ask the owner what to do next from the open items.

## Prompt to paste into the new session
> Read HANDOFF.md and README.md in this repo and continue GramDrive. Follow the working agreement in HANDOFF.md. First get the app to build and run on macOS, tell me what works and what does not, then ask me what to build next.
