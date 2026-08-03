/// Platform gateways: Dart side of the Android method/event channels.
///
/// Abstract interfaces keep controllers and the sync engine fully testable;
/// [ChannelGateways] is the production implementation.
library;

import 'dart:async';

import 'package:flutter/services.dart';

import '../domain/models.dart';

class OpProgress {
  const OpProgress(
    this.opId,
    this.fraction, {
    this.done = false,
    this.error,
    this.stage,
  });
  final String opId;
  final double fraction;
  final bool done;
  final String? error;
  final String? stage;
}

class PlayerState {
  const PlayerState({
    this.isPlaying = false,
    this.positionMs = 0,
    this.durationMs = 0,
    this.trackPath,
    this.seekRequestId = 0,
  });

  final bool isPlaying;
  final int positionMs;
  final int durationMs;
  final String? trackPath;
  final int seekRequestId;
}

/// One source interval in a neutral editor project. Sequence playback derives
/// the virtual project timeline from these durations in list order.
class PlayerClipRange {
  const PlayerClipRange({
    required this.sourceStartMs,
    required this.sourceEndMs,
  }) : assert(sourceStartMs >= 0),
       assert(sourceEndMs > sourceStartMs);

  final int sourceStartMs;
  final int sourceEndMs;

  Map<String, int> toMap() => {
    'sourceStartMs': sourceStartMs,
    'sourceEndMs': sourceEndMs,
  };
}

class AudioMetadata {
  const AudioMetadata({
    this.title = '',
    this.artist = '',
    this.album = '',
    this.durationMs = 0,
    this.mimeType = '',
    this.bitrateKbps = 0,
  });

  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final String mimeType;
  final int bitrateKbps;
}

class AppPackageInfo {
  const AppPackageInfo({this.versionName = '0.0.0', this.versionCode = 0});

  final String versionName;
  final int versionCode;
}

class UpdateApkValidation {
  const UpdateApkValidation({required this.valid, required this.message});

  final bool valid;
  final String message;
}

class PickedDocument {
  const PickedDocument({
    required this.uri,
    required this.name,
    this.sizeBytes = 0,
  });
  final String uri;
  final String name;
  final int sizeBytes;

  factory PickedDocument.fromMap(dynamic raw, {required String fallbackName}) {
    final map = (raw as Map).cast<String, dynamic>();
    return PickedDocument(
      uri: map['uri'] as String,
      name: (map['name'] as String?) ?? fallbackName,
      sizeBytes: (map['size'] as num?)?.toInt() ?? 0,
    );
  }
}

class DriveCopyResult {
  const DriveCopyResult({
    required this.name,
    required this.sizeBytes,
    required this.sha256,
  });

  final String name;
  final int sizeBytes;
  final String sha256;

  factory DriveCopyResult.fromMap(dynamic raw) {
    final map = (raw as Map).cast<String, dynamic>();
    return DriveCopyResult(
      name: map['name'] as String,
      sizeBytes: (map['sizeBytes'] as num).toInt(),
      sha256: map['sha256'] as String,
    );
  }
}

abstract class SafGateway {
  /// Opens the system tree picker; returns null if the user cancelled.
  Future<UsbDriveInfo?> pickDriveRoot();

  /// Restores a previously granted drive, if permission is still held.
  Future<UsbDriveInfo?> restorePersistedDrive();

  Future<void> releaseDrive();

  Future<UsbDriveInfo?> driveStats(String rootUri);

  Future<List<DriveEntry>> listEntries(String uri);

  Future<bool> deleteEntry(String uri);

  /// Copies, flushes, and verifies a local file before exposing its final name.
  Future<DriveCopyResult> copyToDrive(
    String dirUri,
    String displayName,
    String srcPath, {
    void Function(double fraction)? onProgress,
    void Function()? onVerifying,
    Future<void>? cancelSignal,
  });

  /// Opens the system audio picker (multi-select).
  Future<List<PickedDocument>> pickAudioFiles();

  /// Opens the system image picker; returns null if the user cancelled.
  ///
  /// The returned content URI should be copied while the app is running. The
  /// gateway deliberately returns metadata rather than loading image bytes
  /// across the platform channel.
  Future<PickedDocument?> pickImageFile();

  Future<void> copyDocumentToFile(String srcUri, String destPath);
}

abstract class UsbGateway {
  /// Emits true on USB attach, false on detach.
  Stream<bool> get events;
}

abstract class ShareGateway {
  /// Text received through Android ACTION_SEND.
  Stream<String> get sharedText;

  /// Returns text shared before Dart attached, if any.
  Future<String?> consumeSharedText();
}

abstract class MediaGateway {
  Future<AudioMetadata> metadata(String path);

  /// RMS envelope in dBFS, one value per [bucketMs].
  Future<List<double>> envelope(
    String path,
    int bucketMs, {
    void Function(double fraction)? onProgress,
    Future<void>? cancelSignal,
  });

  /// Decodes any supported format and encodes MP3 CBR at [bitrateKbps],
  /// honoring trim bounds (ms; endMs<=0 means end of file).
  Future<void> transcodeToMp3(
    String srcPath,
    String destPath, {
    required int bitrateKbps,
    int startMs = 0,
    int endMs = 0,
    void Function(double fraction)? onProgress,
    Future<void>? cancelSignal,
  });

  /// Renders an ordered non-destructive editor recipe to a new MP3 or WAV.
  ///
  /// Each clip map contains a source path/range plus optional PCM effects.
  /// Silence clips omit `path` and provide `silenceMs`. PCM never crosses the
  /// platform channel; only this compact edit-decision list does.
  Future<void> renderAudioProject(
    List<Map<String, Object?>> clips,
    String destPath, {
    required int bitrateKbps,
    String outputFormat = 'mp3',
    int? outputSampleRate,
    int? outputChannels,
    void Function(double fraction, String? stage)? onProgress,
    Future<void>? cancelSignal,
  });
}

abstract class PlayerGateway {
  Stream<PlayerState> get states;
  Future<void> play(
    String path, {
    int startMs = 0,
    int? endMs,
    bool loop = false,
  });
  Future<void> playClipSequence({
    required String sourcePath,
    required String playbackId,
    required List<PlayerClipRange> clips,
    int startMs = 0,
    int? endMs,
    bool loop = false,
  });
  Future<void> setLoop(bool loop);
  Future<void> pause();
  Future<void> resume();
  Future<void> seek(int positionMs, {int requestId = 0});
  Future<void> stop();
}

abstract class SystemGateway {
  Future<({String filesDir, String cacheDir})> appDirs();
  Future<void> setBusy(String title, String text); // foreground service on
  Future<void> setIdle(); // foreground service off
  Future<void> notify(String title, String text, {bool success = true});
  Future<void> requestNotificationPermission();
  Future<AppPackageInfo> appPackageInfo();
  Future<UpdateApkValidation> validateUpdateApk(
    String path, {
    required String expectedSha256,
    required String expectedVersionName,
  });
  Future<bool> canRequestPackageInstalls();
  Future<void> openInstallPermissionSettings();
  Future<void> installUpdateApk(String path);
}

// ---------------------------------------------------------------------------
// Channel-backed implementation
// ---------------------------------------------------------------------------

const _method = MethodChannel('drivetuner/methods');
const _progressChannel = EventChannel('drivetuner/progress');
const _playerChannel = EventChannel('drivetuner/player');
const _usbChannel = EventChannel('drivetuner/usb');
const _shareChannel = EventChannel('drivetuner/share');

class ChannelGateways
    implements
        SafGateway,
        UsbGateway,
        ShareGateway,
        MediaGateway,
        PlayerGateway,
        SystemGateway {
  ChannelGateways() {
    _progress = _progressChannel
        .receiveBroadcastStream()
        .map((e) => (e as Map).cast<String, dynamic>())
        .map(
          (m) => OpProgress(
            m['opId'] as String,
            (m['fraction'] as num?)?.toDouble() ?? -1,
            done: (m['done'] as bool?) ?? false,
            error: m['error'] as String?,
            stage: m['stage'] as String?,
          ),
        )
        .asBroadcastStream();
  }

  late final Stream<OpProgress> _progress;
  var _opCounter = 0;

  String _newOpId() =>
      'op${_opCounter++}_${DateTime.now().microsecondsSinceEpoch}';

  Future<void> _runOp(
    String method,
    Map<String, dynamic> args, {
    void Function(double fraction)? onProgress,
    void Function(double fraction, String? stage)? onStageProgress,
    Future<void>? cancelSignal,
  }) async {
    final opId = _newOpId();
    final completer = Completer<void>();
    final sub = _progress.where((p) => p.opId == opId).listen((p) {
      if (p.error != null) {
        if (!completer.isCompleted) {
          completer.completeError(Exception(p.error));
        }
      } else if (p.done) {
        if (!completer.isCompleted) completer.complete();
      } else {
        onProgress?.call(p.fraction);
        onStageProgress?.call(p.fraction, p.stage);
      }
    });
    cancelSignal?.then((_) => _method.invokeMethod('cancelOp', {'opId': opId}));
    try {
      await _method.invokeMethod(method, {...args, 'opId': opId});
      await completer.future;
    } finally {
      await sub.cancel();
    }
  }

  UsbDriveInfo? _driveFromMap(dynamic raw) {
    if (raw == null) return null;
    final m = (raw as Map).cast<String, dynamic>();
    return UsbDriveInfo(
      rootUri: m['rootUri'] as String,
      name: (m['name'] as String?) ?? 'USB drive',
      totalBytes: (m['totalBytes'] as num?)?.toInt() ?? 0,
      freeBytes: (m['freeBytes'] as num?)?.toInt() ?? 0,
    );
  }

  // SafGateway ---------------------------------------------------------------

  @override
  Future<UsbDriveInfo?> pickDriveRoot() async =>
      _driveFromMap(await _method.invokeMethod('pickDriveRoot'));

  @override
  Future<UsbDriveInfo?> restorePersistedDrive() async =>
      _driveFromMap(await _method.invokeMethod('restorePersistedDrive'));

  @override
  Future<void> releaseDrive() => _method.invokeMethod('releaseDrive');

  @override
  Future<UsbDriveInfo?> driveStats(String rootUri) async =>
      _driveFromMap(await _method.invokeMethod('driveStats', {'uri': rootUri}));

  @override
  Future<List<DriveEntry>> listEntries(String uri) async {
    final raw = await _method.invokeMethod('listEntries', {'uri': uri});
    return [
      for (final e in (raw as List).cast<Map>())
        DriveEntry(
          uri: e['uri'] as String,
          name: (e['name'] as String?) ?? '?',
          isDirectory: (e['isDir'] as bool?) ?? false,
          sizeBytes: (e['size'] as num?)?.toInt() ?? 0,
          lastModified:
              (e['modified'] as num?) == null || (e['modified'] as num) <= 0
              ? null
              : DateTime.fromMillisecondsSinceEpoch(
                  (e['modified'] as num).toInt(),
                ),
        ),
    ];
  }

  @override
  Future<bool> deleteEntry(String uri) async =>
      (await _method.invokeMethod('deleteEntry', {'uri': uri}) as bool?) ??
      false;

  @override
  Future<DriveCopyResult> copyToDrive(
    String dirUri,
    String displayName,
    String srcPath, {
    void Function(double fraction)? onProgress,
    void Function()? onVerifying,
    Future<void>? cancelSignal,
  }) async {
    final opId = _newOpId();
    var verificationStarted = false;
    final sub = _progress.where((p) => p.opId == opId).listen((p) {
      if (p.error == null && !p.done) {
        if (!verificationStarted && p.stage == 'verifying') {
          verificationStarted = true;
          onVerifying?.call();
        }
        onProgress?.call(p.fraction);
      }
    });
    cancelSignal?.then((_) => _method.invokeMethod('cancelOp', {'opId': opId}));
    try {
      final raw = await _method.invokeMethod('copyToDrive', {
        'dirUri': dirUri,
        'name': displayName,
        'srcPath': srcPath,
        'opId': opId,
      });
      return DriveCopyResult.fromMap(raw);
    } finally {
      await sub.cancel();
    }
  }

  @override
  Future<List<PickedDocument>> pickAudioFiles() async {
    final raw = await _method.invokeMethod('pickAudioFiles');
    return [
      for (final e in (raw as List? ?? const []).cast<Map>())
        PickedDocument.fromMap(e, fallbackName: 'audio'),
    ];
  }

  @override
  Future<PickedDocument?> pickImageFile() async {
    final raw = await _method.invokeMethod('pickImageFile');
    return raw == null
        ? null
        : PickedDocument.fromMap(raw, fallbackName: 'artwork');
  }

  @override
  Future<void> copyDocumentToFile(String srcUri, String destPath) =>
      _method.invokeMethod('copyDocumentToFile', {
        'srcUri': srcUri,
        'destPath': destPath,
      });

  // UsbGateway ---------------------------------------------------------------

  @override
  Stream<bool> get events =>
      _usbChannel.receiveBroadcastStream().map((e) => e == true);

  // ShareGateway ------------------------------------------------------------

  @override
  Stream<String> get sharedText => _shareChannel
      .receiveBroadcastStream()
      .where((e) => e is String && e.trim().isNotEmpty)
      .map((e) => (e as String).trim());

  @override
  Future<String?> consumeSharedText() async {
    final text = await _method.invokeMethod<String>('consumeSharedText');
    final trimmed = text?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  // MediaGateway ---------------------------------------------------------------

  @override
  Future<AudioMetadata> metadata(String path) async {
    final raw = await _method.invokeMethod('metadata', {'path': path});
    final m = (raw as Map).cast<String, dynamic>();
    return AudioMetadata(
      title: (m['title'] as String?) ?? '',
      artist: (m['artist'] as String?) ?? '',
      album: (m['album'] as String?) ?? '',
      durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
      mimeType: (m['mime'] as String?) ?? '',
      bitrateKbps: ((m['bitrate'] as num?)?.toInt() ?? 0) ~/ 1000,
    );
  }

  @override
  Future<List<double>> envelope(
    String path,
    int bucketMs, {
    void Function(double fraction)? onProgress,
    Future<void>? cancelSignal,
  }) async {
    final opId = _newOpId();
    cancelSignal?.then((_) => _method.invokeMethod('cancelOp', {'opId': opId}));
    final sub = onProgress == null
        ? null
        : _progress.where((p) => p.opId == opId).listen((p) {
            if (!p.done && p.error == null) onProgress(p.fraction);
          });
    try {
      final raw = await _method.invokeMethod('envelope', {
        'path': path,
        'bucketMs': bucketMs,
        'opId': opId,
      });
      return (raw as List).map((e) => (e as num).toDouble()).toList();
    } finally {
      await sub?.cancel();
    }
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
  }) => _runOp(
    'transcodeToMp3',
    {
      'srcPath': srcPath,
      'destPath': destPath,
      'bitrateKbps': bitrateKbps,
      'startMs': startMs,
      'endMs': endMs,
    },
    onProgress: onProgress,
    cancelSignal: cancelSignal,
  );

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
  }) => _runOp(
    'renderAudioProject',
    {
      'clips': clips,
      'destPath': destPath,
      'bitrateKbps': bitrateKbps,
      'outputFormat': outputFormat,
      if (outputSampleRate != null) 'outputSampleRate': outputSampleRate,
      if (outputChannels != null) 'outputChannels': outputChannels,
    },
    onStageProgress: onProgress,
    cancelSignal: cancelSignal,
  );

  // PlayerGateway --------------------------------------------------------------

  @override
  Stream<PlayerState> get states => _playerChannel
      .receiveBroadcastStream()
      .map((e) => (e as Map).cast<String, dynamic>())
      .map(
        (m) => PlayerState(
          isPlaying: (m['isPlaying'] as bool?) ?? false,
          positionMs: (m['positionMs'] as num?)?.toInt() ?? 0,
          durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
          trackPath: m['path'] as String?,
          seekRequestId: (m['seekRequestId'] as num?)?.toInt() ?? 0,
        ),
      );

  @override
  Future<void> play(
    String path, {
    int startMs = 0,
    int? endMs,
    bool loop = false,
  }) => _method.invokeMethod('playerPlay', {
    'path': path,
    'startMs': startMs,
    if (endMs != null) 'endMs': endMs,
    'loop': loop,
  });
  @override
  Future<void> playClipSequence({
    required String sourcePath,
    required String playbackId,
    required List<PlayerClipRange> clips,
    int startMs = 0,
    int? endMs,
    bool loop = false,
  }) => _method.invokeMethod('playerPlayClipSequence', {
    'path': sourcePath,
    'playbackId': playbackId,
    'clips': clips.map((clip) => clip.toMap()).toList(growable: false),
    'startMs': startMs,
    if (endMs != null) 'endMs': endMs,
    'loop': loop,
  });
  @override
  Future<void> setLoop(bool loop) =>
      _method.invokeMethod('playerSetLoop', {'loop': loop});
  @override
  Future<void> pause() => _method.invokeMethod('playerPause');
  @override
  Future<void> resume() => _method.invokeMethod('playerResume');
  @override
  Future<void> seek(int positionMs, {int requestId = 0}) =>
      _method.invokeMethod('playerSeek', {
        'positionMs': positionMs,
        'requestId': requestId,
      });
  @override
  Future<void> stop() => _method.invokeMethod('playerStop');

  // SystemGateway --------------------------------------------------------------

  @override
  Future<({String filesDir, String cacheDir})> appDirs() async {
    final raw = await _method.invokeMethod('appDirs');
    final m = (raw as Map).cast<String, dynamic>();
    return (
      filesDir: m['filesDir'] as String,
      cacheDir: m['cacheDir'] as String,
    );
  }

  @override
  Future<void> setBusy(String title, String text) =>
      _method.invokeMethod('setBusy', {'title': title, 'text': text});

  @override
  Future<void> setIdle() => _method.invokeMethod('setIdle');

  @override
  Future<void> notify(String title, String text, {bool success = true}) =>
      _method.invokeMethod('notify', {
        'title': title,
        'text': text,
        'success': success,
      });

  @override
  Future<void> requestNotificationPermission() =>
      _method.invokeMethod('requestNotificationPermission');

  @override
  Future<AppPackageInfo> appPackageInfo() async {
    final raw = await _method.invokeMethod('appPackageInfo');
    final map = (raw as Map).cast<String, dynamic>();
    return AppPackageInfo(
      versionName: map['versionName'] as String? ?? '0.0.0',
      versionCode: (map['versionCode'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<UpdateApkValidation> validateUpdateApk(
    String path, {
    required String expectedSha256,
    required String expectedVersionName,
  }) async {
    final raw = await _method.invokeMethod('validateUpdateApk', {
      'path': path,
      'expectedSha256': expectedSha256,
      'expectedVersionName': expectedVersionName,
    });
    final map = (raw as Map).cast<String, dynamic>();
    return UpdateApkValidation(
      valid: map['valid'] == true,
      message: map['message'] as String? ?? 'Update validation failed',
    );
  }

  @override
  Future<bool> canRequestPackageInstalls() async =>
      await _method.invokeMethod<bool>('canRequestPackageInstalls') ?? false;

  @override
  Future<void> openInstallPermissionSettings() =>
      _method.invokeMethod('openInstallPermissionSettings');

  @override
  Future<void> installUpdateApk(String path) =>
      _method.invokeMethod('installUpdateApk', {'path': path});
}
