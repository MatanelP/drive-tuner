<p align="center">
  <img src="assets/brand/drivetuner_icon.png" alt="DriveTuner logo" width="128" height="128">
</p>

# DriveTuner

> Fetch, forge, and flash your audio — no PC needed.

DriveTuner turns an Android phone into a complete audio workstation and transfer hub for physical USB MP3 players. Download podcasts and audio, trim and tag them, and sync them straight onto a USB drive over OTG.

Built with **Flutter** (Dart UI + logic) and a thin Kotlin platform layer for Android storage, media, and USB integration. Real MP3 encoding via a vendored **LAME 3.100** compiled with the NDK.

---

## Features

### Library ("Forge")
- Import audio from direct URLs, RSS feeds, Spotify podcast links, or local files.
- Inline preview player (play / pause / seek) for every track.
- **Waveform trim editor** — drag a range over the real waveform, snap to detected silences, and cut losslessly (MP3) or via transcode (other formats).
- **Auto-split** long recordings at silence points (below −35 dBFS for ≥ 0.6 s), reviewed and toggled before cutting into "(Part n)" tracks.
- **Tag editor** writing ID3v2.3 (UTF-16, Hebrew/RTL safe) plus an ID3v1.1 trailer for legacy players.
- Multi-select with bulk queue/delete, undo on delete, and recovery actions for missing files.

### Podcasts
- Save favorite shows once — search by name (iTunes directory), or paste an RSS / Spotify show link (resolved generically via oEmbed + iTunes, no accounts needed).
- Episode lists with dates, durations, sizes, new-episode badges, and one-tap downloads with live progress.
- Downloaded episodes land in the Library ready to trim, tag, and sync.

### Transfer
- Connect a USB OTG drive via the system folder picker (Storage Access Framework); the grant persists across launches.
- Capacity gauge, free-space preflight, safe eject with "safe to remove" confirmation.
- Sync queue with per-file and overall progress, cancellation with partial-file cleanup, name-collision handling, and disconnect-tolerant error reporting.
- Optional **on-the-fly transcoding** of FLAC / WAV / AAC / M4A to CBR MP3 (128/192/320 kbps) using MediaCodec decode → LAME encode.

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
    ├── audio/                # pure-Dart MP3 frame parser/trimmer, ID3 r/w, silence detection
    ├── net/                  # streaming downloader, RSS parser, podcast resolver
    ├── platform/             # gateway interfaces + method/event channel impl
    ├── controllers/          # ChangeNotifier state (library, podcasts, drive, transfer, …)
    ├── sync/                 # sync engine (prepare → preflight → copy pipeline)
    └── ui/                   # shell + Library / Podcasts / Transfer / Drive / Settings

android/app/src/main/
├── kotlin/…/MainActivity.kt  # channels: SAF, USB events, media, system
├── kotlin/…/MediaEngine.kt   # MediaCodec decode, envelope, LAME transcode, preview player
├── kotlin/…/DriveTunerService.kt  # dataSync foreground service
└── cpp/                      # vendored LAME 3.100 + JNI bridge (NDK/CMake)
```

- **Zero runtime pub dependencies** — dart:io/convert/async plus platform channels.
- Controllers receive gateway interfaces by constructor, so all logic is unit-testable with fakes.

## Getting started

Requirements: Flutter 3.35+, Android SDK (API 26+ device), NDK + CMake (installed via SDK manager).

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

## Testing

```bash
flutter analyze      # static analysis (zero issues)
flutter test         # unit + widget suites
```

Coverage includes the MP3 parser/trimmer (synthesized frames), ID3 round-trips (incl. Hebrew UTF-16), silence detection, RSS parsing, the downloader against a local HTTP server (progress/cancel/errors), the sync engine (happy path, drive-full, disconnect, collisions, cancel), and widget flows for every tab.

## Legal

- [Privacy Policy](PRIVACY.md)
- [Terms and Conditions](TERMS.md)
- [License](LICENSE)
- [Third-Party Notices](THIRD_PARTY_NOTICES.md)
