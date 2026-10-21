<p align="center">
  <img src="assets/brand/drivetuner_icon.png" alt="DriveTuner logo" width="128" height="128">
</p>

# DriveTuner

> Fetch, forge, and flash your audio — no PC needed.

DriveTuner turns an Android phone into a complete audio workstation and transfer hub for physical USB MP3 players. Download podcasts and audio, edit and tag them, and sync them straight onto a USB drive over OTG.

Built with **Flutter** (Dart UI + edit logic) and a Kotlin/Java Android host for storage, media, rendering, and USB integration. MP3 encoding uses the pure-Java Jump3r/LAME port. The app contains no C, C++, JNI, NDK, or CMake audio path.

---

## Features

### Library ("Forge")
- Import audio from direct URLs, RSS feeds, Spotify podcast links, or local files.
- Paste or share a Spotify playlist or song link to download every song one by one (songs are matched to YouTube audio by artist, title, and length; Spotify itself is only read for the track list).
- Inline preview player (play / pause / seek) for every track.
- **Full non-destructive audio editor** with a real decoded waveform, overview/detail timeline, zoom, pan, playhead, range handles, precise time entry, markers, and selection looping.
- Cut, copy, paste, crop, delete, duplicate, split, join, move, and generated-silence insertion, with bounded undo/redo history.
- Per-range gain, fades, peak normalization, reverse, 0.5×–2× speed with optional pitch preservation, and mono/left/right channel processing.
- Source-safe, versioned autosaved drafts: the original file is never overwritten by an edit or export.
- MP3 (128/192/256/320 kbps) and PCM WAV export with progress/cancel support; completed renders are added as new Library tracks.
- **Metadata editor** for title, artist, album, album artist, track/disc, genre, year, comment, and embedded ID3v2.3 artwork (UTF-16, Hebrew/RTL safe), plus ID3v1.1 compatibility fields.
- Multi-select with bulk queue/delete, undo on delete, and recovery actions for missing files.

### Podcasts
- Save favorite shows once — search by name (iTunes directory), or paste an RSS / Spotify show link (resolved generically via oEmbed + iTunes, no accounts needed).
- Episode lists with dates, durations, sizes, new-episode badges, and one-tap downloads with live progress.
- Downloaded episodes land in the Library ready to edit, tag, and sync.

### Transfer
- Connect a USB OTG drive via the system folder picker (Storage Access Framework); the grant persists across launches.
- Capacity gauge, free-space preflight, safe eject with "safe to remove" confirmation.
- Sync queue with per-file and overall progress, cancellation with partial-file cleanup, name-collision handling, and disconnect-tolerant error reporting.
- Optional **on-the-fly transcoding** of FLAC / WAV / AAC / M4A to CBR MP3 (128/192/320 kbps) using MediaCodec decode → pure-Java LAME encode.

### Drive
- Browse the USB drive: folders with breadcrumbs, sorting, per-file delete, storage stats, pull-to-refresh.

### Everywhere
- Activity center with progress bars and cancel buttons for every download, import, and sync; foreground-service notifications keep work alive off-screen.
- Light/dark/system themes; calm paper-and-ink design; fully offline except the downloader; no telemetry.

---

## Architecture

```
lib/
├── main.dart                 # bootstrap
└── src/
    ├── app.dart              # MaterialApp + theming
    ├── theme/                # design tokens, light/dark themes
    ├── core/                 # formatting helpers
    ├── domain/               # models (Track, PodcastShow, UsbDriveInfo, …)
    ├── data/                 # atomic JSON persistence
    ├── audio/                # pure-Dart MP3 frame parser/trimmer and ID3 r/w
    ├── editor/               # versioned project model, command engine, drafts, render recipe
    ├── net/                  # streaming downloader, RSS parser, podcast resolver
    ├── platform/             # gateway interfaces + method/event channel impl
    ├── controllers/          # ChangeNotifier state (library, podcasts, drive, transfer, …)
    ├── sync/                 # sync engine (prepare → preflight → copy pipeline)
    └── ui/                   # shell + Library / Podcasts / Transfer / Drive / Settings

android/app/src/main/
├── kotlin/…/MainActivity.kt  # channels: SAF, USB events, media, system
├── java/…/PureJavaMp3Encoder.java # primitive PCM adapter for Jump3r/LAME
├── kotlin/…/MediaEngine.kt   # MediaCodec decode, waveform, transcode, preview player
├── kotlin/…/AudioProjectRenderer.kt # bounded PCM effects/composition, MP3/WAV output
└── kotlin/…/DriveTunerService.kt  # dataSync foreground service
```

- **Zero runtime pub dependencies** — dart:io/convert/async plus platform channels.
- Controllers receive gateway interfaces by constructor, so all logic is unit-testable with fakes.

## Getting started

Requirements: Flutter 3.35+ and the Android SDK (API 26+ device). No NDK or CMake installation is required.

```bash
flutter pub get
flutter run          # or: flutter build apk
```

`android/local.properties` must point at your SDK (`sdk.dir=…`) and Flutter (`flutter.sdk=…`); `flutter run` creates it if missing.

## Releases

Version tags use the `vX.Y.Z` format. Each tag runs the release workflow and
publishes a signed, release-mode ARM64 APK plus its SHA-256 checksum:

```text
DriveTuner-vX.Y.Z-arm64.apk
DriveTuner-vX.Y.Z-arm64.apk.sha256
```

Install the APK asset from the [GitHub Releases](https://github.com/MatanelP/drive-tuner/releases)
page. The automatically generated "Source code" ZIP and TAR files are not
Android installation packages.

DriveTuner also checks the latest stable release once per day. Updates are
downloaded as cancellable background Activity tasks and are installed only
after the APK checksum, package name, version, and release signing certificate
have been verified and the user confirms Android's system installer.

## Testing

```bash
flutter analyze      # static analysis (zero issues)
flutter test         # unit + widget suites
```

Coverage includes the editor project/command engine, draft persistence, renderer recipes, editor widget flows, streaming MP3 trimming, extended ID3 round-trips (including Hebrew UTF-16 and artwork), RSS parsing, the downloader against a local HTTP server, and the sync engine (happy path, drive-full, disconnect, collisions, cancel).

## Legal

- [Privacy Policy](PRIVACY.md)
- [Terms and Conditions](TERMS.md)
- [License](LICENSE)
- [Third-Party Notices](THIRD_PARTY_NOTICES.md)
