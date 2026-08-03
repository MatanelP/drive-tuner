import 'dart:async';
import 'dart:io';

import 'package:drive_tuner/src/controllers/controllers.dart';
import 'package:drive_tuner/src/data/store.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:drive_tuner/src/editor/draft_store.dart';
import 'package:drive_tuner/src/net/downloader.dart';
import 'package:drive_tuner/src/net/podcast_resolver.dart';
import 'package:drive_tuner/src/platform/gateways.dart';
import 'package:drive_tuner/src/update/updater.dart';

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
  PickedDocument? pickedImage;
  int pickImageFileCalls = 0;
  final List<PickedDocument> pickedAudio = [];
  final Map<String, List<int>> documentBytes = {};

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
  Future<List<PickedDocument>> pickAudioFiles() async => List.of(pickedAudio);

  @override
  Future<PickedDocument?> pickImageFile() async {
    pickImageFileCalls++;
    return pickedImage;
  }

  @override
  Future<void> copyDocumentToFile(String srcUri, String destPath) async {
    final bytes = documentBytes[srcUri];
    if (bytes == null) return;
    final destination = File(destPath);
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(bytes);
  }
}

class FakeMedia implements MediaGateway {
  /// When set, [envelope] delegates here (lets tests hang or fail analysis).
  Future<List<double>> Function()? envelopeOverride;
  int envelopeCallCount = 0;
  final List<List<Map<String, Object?>>> renderedProjects = [];
  int? lastRenderBitrateKbps;
  String? lastRenderOutputFormat;
  String? lastRenderDestination;
  Completer<void>? renderBlocker;
  int renderCallCount = 0;
  int? renderFailureAtCall;

  @override
  Future<AudioMetadata> metadata(String path) async =>
      const AudioMetadata(durationMs: 60000, title: 'Meta title');

  @override
  Future<List<double>> envelope(
    String path,
    int bucketMs, {
    void Function(double fraction)? onProgress,
    Future<void>? cancelSignal,
  }) async {
    envelopeCallCount++;
    return envelopeOverride != null
        ? await envelopeOverride!()
        : List.filled(100, -10.0);
  }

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

  @override
  Future<void> renderAudioProject(
    List<Map<String, Object?>> clips,
    String destPath, {
    required int bitrateKbps,
    String outputFormat = 'mp3',
    int? outputSampleRate,
    int? outputChannels,
    void Function(double fraction, String? stage)? onProgress,
    Future<void>? cancelSignal,
  }) async {
    renderCallCount++;
    if (renderFailureAtCall == renderCallCount) {
      throw Exception('Synthetic render failure');
    }
    renderedProjects.add([
      for (final clip in clips) Map<String, Object?>.of(clip),
    ]);
    lastRenderBitrateKbps = bitrateKbps;
    lastRenderOutputFormat = outputFormat;
    lastRenderDestination = destPath;
    onProgress?.call(0.5, 'rendering');
    if (renderBlocker case final blocker?) {
      final cancellation = cancelSignal?.then<void>(
        (_) => throw Exception('Cancelled'),
      );
      await Future.any<void>([
        blocker.future,
        if (cancellation != null) cancellation,
      ]);
    }
    await File(destPath).writeAsBytes(List.filled(1000, 1));
    onProgress?.call(1, 'finalizing');
  }
}

class FakePlayer implements PlayerGateway {
  final controller = StreamController<PlayerState>.broadcast();
  final List<({String path, int startMs, int? endMs, bool loop})> playCalls =
      [];
  final List<bool> setLoopCalls = [];
  final List<
    ({
      String sourcePath,
      String playbackId,
      List<PlayerClipRange> clips,
      int startMs,
      int? endMs,
      bool loop,
    })
  >
  clipSequencePlayCalls = [];
  final List<int> seekCalls = [];
  int pauseCalls = 0;
  int resumeCalls = 0;
  int stopCalls = 0;
  bool emitSeekState = true;
  Object? playError;
  Object? clipSequencePlayError;
  PlayerState state = const PlayerState();

  void emit(PlayerState next) {
    state = next;
    controller.add(next);
  }

  @override
  Stream<PlayerState> get states => controller.stream;

  @override
  Future<void> play(
    String path, {
    int startMs = 0,
    int? endMs,
    bool loop = false,
  }) async {
    if (playError case final error?) throw error;
    playCalls.add((path: path, startMs: startMs, endMs: endMs, loop: loop));
    emit(
      PlayerState(
        isPlaying: true,
        positionMs: startMs,
        durationMs: state.durationMs,
        trackPath: path,
      ),
    );
  }

  @override
  Future<void> playClipSequence({
    required String sourcePath,
    required String playbackId,
    required List<PlayerClipRange> clips,
    int startMs = 0,
    int? endMs,
    bool loop = false,
  }) async {
    if (clipSequencePlayError case final error?) throw error;
    clipSequencePlayCalls.add((
      sourcePath: sourcePath,
      playbackId: playbackId,
      clips: List<PlayerClipRange>.unmodifiable(clips),
      startMs: startMs,
      endMs: endMs,
      loop: loop,
    ));
    emit(
      PlayerState(
        isPlaying: true,
        positionMs: startMs,
        durationMs:
            endMs ??
            clips.fold<int>(
              0,
              (sum, clip) => sum + clip.sourceEndMs - clip.sourceStartMs,
            ),
        trackPath: playbackId,
      ),
    );
  }

  @override
  Future<void> setLoop(bool loop) async {
    setLoopCalls.add(loop);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    emit(
      PlayerState(
        positionMs: state.positionMs,
        durationMs: state.durationMs,
        trackPath: state.trackPath,
        seekRequestId: state.seekRequestId,
      ),
    );
  }

  @override
  Future<void> resume() async {
    resumeCalls++;
    emit(
      PlayerState(
        isPlaying: true,
        positionMs: state.positionMs,
        durationMs: state.durationMs,
        trackPath: state.trackPath,
        seekRequestId: state.seekRequestId,
      ),
    );
  }

  @override
  Future<void> seek(int positionMs, {int requestId = 0}) async {
    seekCalls.add(positionMs);
    if (!emitSeekState) return;
    emit(
      PlayerState(
        isPlaying: state.isPlaying,
        positionMs: positionMs,
        durationMs: state.durationMs,
        trackPath: state.trackPath,
        seekRequestId: requestId,
      ),
    );
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    emit(const PlayerState());
  }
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
  AppPackageInfo packageInfo = const AppPackageInfo(
    versionName: '1.1.1',
    versionCode: 3,
  );
  UpdateApkValidation apkValidation = const UpdateApkValidation(
    valid: true,
    message: 'Verified',
  );
  bool installPermission = true;
  int installCalls = 0;
  int permissionSettingsCalls = 0;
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
  @override
  Future<AppPackageInfo> appPackageInfo() async => packageInfo;
  @override
  Future<UpdateApkValidation> validateUpdateApk(
    String path, {
    required String expectedSha256,
    required String expectedVersionName,
  }) async => apkValidation;
  @override
  Future<bool> canRequestPackageInstalls() async => installPermission;
  @override
  Future<void> openInstallPermissionSettings() async {
    permissionSettingsCalls++;
  }

  @override
  Future<void> installUpdateApk(String path) async {
    installCalls++;
  }
}

/// A fully faked service graph rooted in a temp directory.
Future<(AppServices, Directory, FakeSaf, FakeUsb)> buildFakeServices({
  void Function(FakePlayer player)? onPlayerCreated,
}) async {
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
  final editorDrafts = EditorDraftStore(store);
  final updates = UpdateController(
    store: store,
    downloader: downloader,
    activity: activity,
    system: system,
    cacheDir: dir.path,
  );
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
  final playerGateway = FakePlayer();
  onPlayerCreated?.call(playerGateway);
  final player = PlayerController(playerGateway);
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
  await editorDrafts.load();
  await library.load();
  await podcasts.load();
  await drive.init();
  await updates.init();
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
      editorDrafts: editorDrafts,
      updates: updates,
    ),
    dir,
    saf,
    usb,
  );
}
