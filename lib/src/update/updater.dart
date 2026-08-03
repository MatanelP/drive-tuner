library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../controllers/controllers.dart' show ActivityController;
import '../data/store.dart';
import '../domain/models.dart';
import '../net/downloader.dart';
import '../platform/gateways.dart';

enum UpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verified,
  permissionRequired,
  installing,
  failed,
}

class UpdateRelease {
  const UpdateRelease({
    required this.version,
    required this.name,
    required this.notes,
    required this.publishedAt,
    required this.apkUrl,
    required this.apkName,
    required this.apkSize,
    required this.sha256,
    this.checksumUrl,
  });

  final String version;
  final String name;
  final String notes;
  final DateTime? publishedAt;
  final Uri apkUrl;
  final String apkName;
  final int apkSize;
  final String sha256;
  final Uri? checksumUrl;
}

class UpdateController extends ChangeNotifier {
  UpdateController({
    required this.store,
    required this.downloader,
    required this.activity,
    required this.system,
    required this.cacheDir,
    this.now = DateTime.now,
    Uri? latestReleaseUri,
  }) : latestReleaseUri =
           latestReleaseUri ??
           Uri.https(
             'api.github.com',
             '/repos/MatanelP/drive-tuner/releases/latest',
           );

  static const checkInterval = Duration(hours: 24);

  final JsonStore store;
  final Downloader downloader;
  final ActivityController activity;
  final SystemGateway system;
  final String cacheDir;
  final DateTime Function() now;
  final Uri latestReleaseUri;

  UpdatePhase phase = UpdatePhase.idle;
  AppPackageInfo appInfo = const AppPackageInfo();
  UpdateRelease? release;
  String? error;
  DateTime? lastCheckedAt;
  DateTime? deferredUntil;
  String? deferredVersion;
  String? verifiedApkPath;
  DownloadHandle? _downloadHandle;
  bool _initialized = false;

  bool get updateAvailable =>
      release != null &&
      compareVersions(release!.version, appInfo.versionName) > 0;

  bool get isNewerThanLatestRelease =>
      release != null &&
      compareVersions(appInfo.versionName, release!.version) > 0;

  bool get shouldPrompt {
    if (!updateAvailable || phase == UpdatePhase.downloading) return false;
    if (deferredVersion != release!.version) return true;
    return deferredUntil == null || !now().isBefore(deferredUntil!);
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    appInfo = await system.appPackageInfo();
    final raw = await store.read('updates');
    if (raw is Map<String, dynamic>) {
      lastCheckedAt = DateTime.tryParse(raw['lastCheckedAt'] as String? ?? '');
      deferredUntil = DateTime.tryParse(raw['deferredUntil'] as String? ?? '');
      deferredVersion = raw['deferredVersion'] as String?;
      final cachedPath = raw['verifiedApkPath'] as String?;
      if (cachedPath != null && File(cachedPath).existsSync()) {
        verifiedApkPath = cachedPath;
      }
    }
    notifyListeners();
  }

  Future<void> check({bool manual = false}) async {
    await init();
    if (phase == UpdatePhase.checking || phase == UpdatePhase.downloading) {
      return;
    }
    final checked = lastCheckedAt;
    if (!manual &&
        checked != null &&
        now().difference(checked) < checkInterval) {
      return;
    }
    phase = UpdatePhase.checking;
    error = null;
    notifyListeners();
    try {
      final body = await downloader.fetchTextWithHeaders(
        latestReleaseUri,
        maxBytes: 512 * 1024,
        headers: const {
          HttpHeaders.acceptHeader: 'application/vnd.github+json',
          HttpHeaders.userAgentHeader: 'DriveTuner-Android-Updater',
          'X-GitHub-Api-Version': '2022-11-28',
        },
      );
      final parsed = _parseRelease(jsonDecode(body));
      lastCheckedAt = now();
      release = parsed;
      if (compareVersions(parsed.version, appInfo.versionName) > 0) {
        phase = UpdatePhase.available;
        final cached = verifiedApkPath;
        if (cached != null && File(cached).existsSync()) {
          final validation = await system.validateUpdateApk(
            cached,
            expectedSha256: parsed.sha256,
            expectedVersionName: parsed.version,
          );
          if (validation.valid) phase = UpdatePhase.verified;
        }
      } else {
        phase = UpdatePhase.upToDate;
        await _deleteObsoleteApk();
      }
      await _persist();
    } catch (caught) {
      phase = UpdatePhase.failed;
      error = caught is DownloadFailure
          ? caught.message
          : 'Could not check for updates';
      lastCheckedAt = now();
      await _persist();
    }
    notifyListeners();
  }

  UpdateRelease _parseRelease(Object? raw) {
    if (raw is! Map) throw const FormatException('Invalid release response');
    final map = raw.cast<String, dynamic>();
    if (map['draft'] == true || map['prerelease'] == true) {
      throw const FormatException('Latest release is not stable');
    }
    final tag = (map['tag_name'] as String? ?? '').trim();
    final match = RegExp(r'^v(\d+)\.(\d+)\.(\d+)$').firstMatch(tag);
    if (match == null) throw const FormatException('Invalid release version');
    final version = tag.substring(1);
    final assets = (map['assets'] as List? ?? const [])
        .whereType<Map>()
        .map((asset) => asset.cast<String, dynamic>())
        .toList(growable: false);
    final expectedName = 'DriveTuner-$tag-arm64.apk';
    final apk = assets
        .where((asset) => asset['name'] == expectedName)
        .singleOrNull;
    if (apk == null) throw const FormatException('Release APK is missing');
    final checksum = assets
        .where((asset) => asset['name'] == '$expectedName.sha256')
        .singleOrNull;
    final digest = (apk['digest'] as String? ?? '').trim().toLowerCase();
    final sha256 = digest.startsWith('sha256:') ? digest.substring(7) : '';
    if (sha256.isNotEmpty && !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      throw const FormatException('Release checksum is invalid');
    }
    if (sha256.isEmpty && checksum == null) {
      throw const FormatException('Release checksum is missing');
    }
    return UpdateRelease(
      version: version,
      name: (map['name'] as String? ?? 'DriveTuner $version').trim(),
      notes: (map['body'] as String? ?? '').trim(),
      publishedAt: DateTime.tryParse(map['published_at'] as String? ?? ''),
      apkUrl: Uri.parse(apk['browser_download_url'] as String),
      apkName: expectedName,
      apkSize: (apk['size'] as num?)?.toInt() ?? 0,
      sha256: sha256,
      checksumUrl: checksum == null
          ? null
          : Uri.tryParse(checksum['browser_download_url'] as String? ?? ''),
    );
  }

  Future<void> download() async {
    final target = release;
    if (target == null || phase == UpdatePhase.downloading) return;
    var expectedSha = target.sha256;
    if (expectedSha.isEmpty) {
      final checksumUrl = target.checksumUrl;
      if (checksumUrl == null) return;
      try {
        final checksum = await downloader.fetchText(
          checksumUrl,
          maxBytes: 4096,
        );
        expectedSha =
            RegExp(
              r'\b[0-9a-fA-F]{64}\b',
            ).firstMatch(checksum)?.group(0)?.toLowerCase() ??
            '';
      } catch (_) {}
      if (expectedSha.isEmpty) {
        phase = UpdatePhase.failed;
        error = 'The release checksum could not be verified';
        notifyListeners();
        return;
      }
    }
    final handle = DownloadHandle();
    _downloadHandle = handle;
    final task = activity.start(
      AppTaskKind.update,
      'Downloading DriveTuner ${target.version}',
      detail: 'Starting download',
      onCancel: handle.cancel,
    );
    phase = UpdatePhase.downloading;
    error = null;
    notifyListeners();
    final path = '$cacheDir/${target.apkName}';
    try {
      await downloader.download(
        target.apkUrl,
        path,
        handle: handle,
        headers: const {
          HttpHeaders.userAgentHeader: 'DriveTuner-Android-Updater',
        },
        onProgress: (fraction, received, total) => activity.update(
          task,
          progress: fraction,
          detail: total == null
              ? '${_megabytes(received)} downloaded'
              : '${_megabytes(received)} of ${_megabytes(total)}',
        ),
      );
      activity.update(task, progress: 0.98, detail: 'Verifying update');
      final validation = await system.validateUpdateApk(
        path,
        expectedSha256: expectedSha,
        expectedVersionName: target.version,
      );
      if (!validation.valid) throw DownloadFailure(validation.message);
      verifiedApkPath = path;
      phase = UpdatePhase.verified;
      activity.finish(task);
      await _persist();
      unawaited(
        system.notify(
          'Update ready',
          'DriveTuner ${target.version} is ready to install',
        ),
      );
    } on DownloadCancelled {
      phase = UpdatePhase.available;
      activity.finish(task, state: AppTaskState.cancelled);
      await _deleteFile(path);
    } catch (caught) {
      phase = UpdatePhase.failed;
      error = caught is DownloadFailure
          ? caught.message
          : 'The update download failed';
      activity.finish(task, state: AppTaskState.failed, error: error);
      await _deleteFile(path);
    } finally {
      _downloadHandle = null;
      notifyListeners();
    }
  }

  void cancelDownload() => _downloadHandle?.cancel();

  Future<void> install() async {
    final path = verifiedApkPath;
    if (path == null || !File(path).existsSync()) {
      phase = UpdatePhase.available;
      error = 'Download the update again';
      notifyListeners();
      return;
    }
    if (!await system.canRequestPackageInstalls()) {
      phase = UpdatePhase.permissionRequired;
      notifyListeners();
      return;
    }
    phase = UpdatePhase.installing;
    error = null;
    notifyListeners();
    try {
      await system.installUpdateApk(path);
    } catch (_) {
      phase = UpdatePhase.failed;
      error = 'Android could not start the installer';
      notifyListeners();
    }
  }

  Future<void> openInstallPermissionSettings() =>
      system.openInstallPermissionSettings();

  Future<void> resumeInstallAfterPermission() async {
    if (phase == UpdatePhase.permissionRequired) {
      if (await system.canRequestPackageInstalls()) await install();
      return;
    }
    if (phase != UpdatePhase.installing) return;

    // A successful package replacement terminates this process. Reaching the
    // resumed lifecycle on the old installation means the Android installer
    // was dismissed or could not complete, so make the verified APK retryable.
    appInfo = await system.appPackageInfo();
    final target = release;
    if (target != null &&
        compareVersions(appInfo.versionName, target.version) >= 0) {
      phase = UpdatePhase.upToDate;
      error = null;
      await _deleteObsoleteApk();
      await _persist();
    } else {
      phase = UpdatePhase.verified;
      error = 'The update was not installed. You can try again.';
    }
    notifyListeners();
  }

  Future<void> defer() async {
    final current = release;
    if (current == null) return;
    deferredVersion = current.version;
    deferredUntil = now().add(checkInterval);
    await _persist();
    notifyListeners();
  }

  Future<void> _deleteObsoleteApk() async {
    final path = verifiedApkPath;
    verifiedApkPath = null;
    if (path != null) await _deleteFile(path);
  }

  Future<void> _deleteFile(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<void> _persist() => store.write('updates', {
    if (lastCheckedAt != null)
      'lastCheckedAt': lastCheckedAt!.toIso8601String(),
    if (deferredUntil != null)
      'deferredUntil': deferredUntil!.toIso8601String(),
    if (deferredVersion != null) 'deferredVersion': deferredVersion,
    if (verifiedApkPath != null) 'verifiedApkPath': verifiedApkPath,
  });
}

int compareVersions(String first, String second) {
  List<int> parts(String value) {
    final clean = value.trim().replaceFirst(RegExp(r'^v'), '').split('+').first;
    final match = RegExp(r'^(\d+)\.(\d+)\.(\d+)').firstMatch(clean);
    return match == null
        ? const [0, 0, 0]
        : [
            for (var index = 1; index <= 3; index++)
              int.parse(match.group(index)!),
          ];
  }

  final left = parts(first);
  final right = parts(second);
  for (var index = 0; index < 3; index++) {
    if (left[index] != right[index]) return left[index].compareTo(right[index]);
  }
  return 0;
}

String _megabytes(int bytes) =>
    '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
