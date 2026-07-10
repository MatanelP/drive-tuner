import 'dart:async';
import 'dart:io';

import 'package:drive_tuner/src/controllers/controllers.dart';
import 'package:drive_tuner/src/data/store.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:drive_tuner/src/net/downloader.dart';
import 'package:drive_tuner/src/net/podcast_resolver.dart';
import 'package:drive_tuner/src/platform/gateways.dart';

class FakeSaf implements SafGateway {
  UsbDriveInfo? drive;
  UsbDriveInfo? restoreDrive;
  final List<DriveEntry> entries = [];
  final List<(String name, String srcPath)> copied = [];
  bool failCopy = false;
  bool zeroByteCopy = false;
  bool failVerification = false;
  bool disconnectAfterFirstCopy = false;
  int freeBytesOverride = -1;
  int restoreNullCount = 0;
  int releaseDriveCalls = 0;

  @override
  Future<UsbDriveInfo?> pickDriveRoot() async => drive;

  @override
  Future<UsbDriveInfo?> restorePersistedDrive() async {
    if (restoreNullCount > 0) {
      restoreNullCount--;
      return null;
    }
    final restored = restoreDrive ?? drive;
    if (restored != null) drive = restored;
    return restored;
  }

  @override
  Future<void> releaseDrive() async {
    releaseDriveCalls++;
    drive = null;
    restoreDrive = null;
  }

  @override
  Future<UsbDriveInfo?> driveStats(String rootUri) async {
    final d = drive;
    if (d == null) return null;
    return freeBytesOverride >= 0
        ? UsbDriveInfo(
            rootUri: d.rootUri,
            name: d.name,
            totalBytes: d.totalBytes,
            freeBytes: freeBytesOverride,
          )
        : d;
  }

  @override
  Future<List<DriveEntry>> listEntries(String uri) async => List.of(entries);

  @override
  Future<bool> deleteEntry(String uri) async {
    final before = entries.length;
    entries.removeWhere((e) => e.uri == uri);
    return entries.length < before;
  }

  @override
  Future<DriveCopyResult> copyToDrive(
    String dirUri,
    String displayName,
    String srcPath, {
    void Function(double fraction)? onProgress,
    void Function()? onVerifying,
    Future<void>? cancelSignal,
  }) async {
    if (failCopy) throw Exception('Drive is no longer connected');
    onProgress?.call(0.5);
    onProgress?.call(0.8);
    onVerifying?.call();
    onProgress?.call(0.95);
    if (failVerification) {
      throw Exception('Copy verification failed: SHA-256 mismatch');
    }
    final size = zeroByteCopy ? 0 : File(srcPath).lengthSync();
    copied.add((displayName, srcPath));
    entries.add(
      DriveEntry(
        uri: 'usb://$displayName',
        name: displayName,
        isDirectory: false,
        sizeBytes: size,
      ),
    );
    if (disconnectAfterFirstCopy) {
      failCopy = true;
      drive = null;
    }
    return DriveCopyResult(
      name: displayName,
      sizeBytes: size,
      sha256: List.filled(64, '0').join(),
    );
  }

  @override
  Future<List<PickedDocument>> pickAudioFiles() async => const [];

  @override
  Future<void> copyDocumentToFile(String srcUri, String destPath) async {}
}

class FakeMedia implements MediaGateway {
  /// When set, [envelope] delegates here (lets tests hang or fail analysis).
  Future<List<double>> Function()? envelopeOverride;

  @override
  Future<AudioMetadata> metadata(String path) async =>
      const AudioMetadata(durationMs: 60000, title: 'Meta title');

  @override
  Future<List<double>> envelope(
    String path,
    int bucketMs, {
    void Function(double fraction)? onProgress,
    Future<void>? cancelSignal,
  }) async => envelopeOverride != null
      ? await envelopeOverride!()
      : List.filled(100, -10.0);

  @override
  Future<void> transcodeToMp3(
    String srcPath,
    String destPath, {
    required int bitrateKbps,
    int startMs = 0,
    int endMs = 0,
    void Function(double fraction)? onProgress,
    Future<void>? cancelSignal,
  }) async {
    onProgress?.call(0.5);
    await File(destPath).writeAsBytes(List.filled(1000, 1));
  }
}

class FakePlayer implements PlayerGateway {
  final controller = StreamController<PlayerState>.broadcast();
  @override
  Stream<PlayerState> get states => controller.stream;
  @override
  Future<void> play(String path) async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> seek(int positionMs) async {}
  @override
  Future<void> stop() async {}
}

class FakeUsb implements UsbGateway {
  final controller = StreamController<bool>.broadcast();
  @override
  Stream<bool> get events => controller.stream;
}

class FakeShare implements ShareGateway {
  final controller = StreamController<String>.broadcast();
  String? pendingText;

  @override
  Stream<String> get sharedText => controller.stream;

  @override
  Future<String?> consumeSharedText() async {
    final text = pendingText;
    pendingText = null;
    return text;
  }
}

class FakeSystem implements SystemGateway {
  @override
  Future<({String cacheDir, String filesDir})> appDirs() async =>
      (cacheDir: '/tmp', filesDir: '/tmp');
  @override
  Future<void> setBusy(String title, String text) async {}
  @override
  Future<void> setIdle() async {}
  @override
  Future<void> notify(String title, String text, {bool success = true}) async {}
  @override
  Future<void> requestNotificationPermission() async {}
}

/// A fully faked service graph rooted in a temp directory.
Future<(AppServices, Directory, FakeSaf, FakeUsb)> buildFakeServices() async {
  final dir = await Directory.systemTemp.createTemp('dt_widget');
  final store = JsonStore(Directory('${dir.path}/state'));
  final audioDir = '${dir.path}/audio';
  await Directory(audioDir).create(recursive: true);
  final saf = FakeSaf();
  final media = FakeMedia();
  final usb = FakeUsb();
  final share = FakeShare();
  final system = FakeSystem();
  final downloader = Downloader();
  final podcastResolver = PodcastResolver(downloader);

  final activity = ActivityController(system);
  final settings = SettingsController(store);
  final library = LibraryController(
    store: store,
    saf: saf,
    media: media,
    system: system,
    activity: activity,
    downloader: downloader,
    audioDir: audioDir,
    youtube: podcastResolver.youtube,
  );
  final player = PlayerController(FakePlayer());
  final podcasts = PodcastsController(
    store: store,
    resolver: podcastResolver,
    library: library,
  );
  final drive = DriveController(saf: saf, usb: usb, system: system);
  final transfer = TransferController(
    saf: saf,
    media: media,
    system: system,
    activity: activity,
    library: library,
    driveController: drive,
    cacheDir: dir.path,
  );
  await settings.load();
  await library.load();
  await podcasts.load();
  await drive.init();
  return (
    AppServices(
      settings: settings,
      activity: activity,
      library: library,
      player: player,
      podcasts: podcasts,
      drive: drive,
      transfer: transfer,
      media: media,
      share: share,
    ),
    dir,
    saf,
    usb,
  );
}
