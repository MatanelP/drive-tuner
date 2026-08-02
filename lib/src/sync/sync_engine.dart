/// Transfers workspace tracks onto the USB drive.
///
/// Pipeline per track: prepare final file in cache (re-tag MP3s, or
/// transcode non-MP3 sources to MP3 when conversion is enabled) → preflight
/// free space → staged copy → SHA-256 readback verification → cleanup. Handles
/// cancellation, disconnects, name collisions, and out-of-space gracefully.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../audio/id3.dart';
import '../core/formats.dart';
import '../domain/models.dart';
import '../platform/gateways.dart';

enum SyncItemState {
  pending,
  preparing,
  copying,
  verifying,
  done,
  failed,
  skipped,
}

class SyncItem {
  SyncItem(this.track);
  final Track track;
  SyncItemState state = SyncItemState.pending;
  double progress = 0;
  String? error;
  String? finalName;
}

class SyncOptions {
  const SyncOptions({this.convertToMp3 = true, this.bitrateKbps = 320});
  final bool convertToMp3;
  final int bitrateKbps;
}

class SyncResult {
  const SyncResult(this.items, {required this.cancelled});
  final List<SyncItem> items;
  final bool cancelled;
  int get succeeded => items.where((i) => i.state == SyncItemState.done).length;
  int get failed => items.where((i) => i.state == SyncItemState.failed).length;
}

class SyncEngine {
  SyncEngine({required this.saf, required this.media, required this.cacheDir});

  final SafGateway saf;
  final MediaGateway media;
  final String cacheDir;

  var _cancelled = false;
  final _cancelCompleter = Completer<void>();
  final List<SyncItem> items = [];

  static const _legalMp3Bitrates = <int>[
    8,
    16,
    24,
    32,
    40,
    48,
    56,
    64,
    80,
    96,
    112,
    128,
    144,
    160,
    192,
    224,
    256,
    320,
  ];

  Future<int> _automaticBitrate(Track track) async {
    final metadata = await media.metadata(track.filePath);
    final target = metadata.bitrateKbps > 0 ? metadata.bitrateKbps : 192;
    return _legalMp3Bitrates.reduce(
      (best, candidate) =>
          (candidate - target).abs() < (best - target).abs() ? candidate : best,
    );
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    if (!_cancelCompleter.isCompleted) _cancelCompleter.complete();
  }

  /// Runs the sync. [onUpdate] fires whenever any item's state/progress
  /// changes; [onOverall] receives 0..1 overall progress.
  Future<SyncResult> run(
    List<Track> tracks,
    UsbDriveInfo drive,
    SyncOptions options, {
    void Function()? onUpdate,
    void Function(double overall)? onOverall,
  }) async {
    items
      ..clear()
      ..addAll([for (final t in tracks) SyncItem(t)]);

    Set<String> existingNames;
    try {
      existingNames = (await saf.listEntries(
        drive.rootUri,
      )).map((e) => e.name.toLowerCase()).toSet();
    } catch (_) {
      existingNames = {};
    }

    void overall() {
      if (items.isEmpty) return;
      var total = 0.0;
      for (final i in items) {
        total += switch (i.state) {
          SyncItemState.done ||
          SyncItemState.failed ||
          SyncItemState.skipped => 1.0,
          _ => i.progress,
        };
      }
      onOverall?.call(total / items.length);
    }

    for (final item in items) {
      if (_cancelled) {
        item.state = SyncItemState.skipped;
        onUpdate?.call();
        continue;
      }
      final track = item.track;
      File? prepared;
      try {
        item.state = SyncItemState.preparing;
        onUpdate?.call();

        final source = File(track.filePath);
        if (!await source.exists()) {
          throw Exception('Source file is missing');
        }

        Uint8List? localArtwork;
        var localArtworkMime = 'image/jpeg';
        if (track.artworkPath.isNotEmpty) {
          final artworkFile = File(track.artworkPath);
          if (await artworkFile.exists() &&
              await artworkFile.length() <= 10 * 1024 * 1024) {
            localArtwork = await artworkFile.readAsBytes();
            final lower = track.artworkPath.toLowerCase();
            localArtworkMime = lower.endsWith('.png')
                ? 'image/png'
                : lower.endsWith('.webp')
                ? 'image/webp'
                : 'image/jpeg';
          }
        }

        // 1. Prepare the outgoing file in cache.
        final outPath = '$cacheDir/sync_${track.id}.mp3';
        prepared = File(outPath);
        if (await prepared.exists()) await prepared.delete();

        if (track.isMp3) {
          await source.copy(outPath);
          final existingTags = await readTags(outPath);
          await writeTags(
            outPath,
            TrackTags(
              title: track.title,
              artist: track.artist,
              album: track.album,
              albumArtist: track.albumArtist,
              trackNumber: track.trackNumber,
              discNumber: track.discNumber,
              genre: track.genre,
              year: track.year,
              comment: track.comment,
              artwork: existingTags.artwork ?? localArtwork,
              artworkMime: existingTags.artwork == null
                  ? localArtworkMime
                  : existingTags.artworkMime,
            ),
          );
        } else if (options.convertToMp3) {
          final automaticBitrate = await _automaticBitrate(track);
          await media.transcodeToMp3(
            track.filePath,
            outPath,
            bitrateKbps: automaticBitrate,
            onProgress: (f) {
              item.progress = f * 0.5;
              onUpdate?.call();
              overall();
            },
            cancelSignal: _cancelCompleter.future,
          );
          await writeTags(
            outPath,
            TrackTags(
              title: track.title,
              artist: track.artist,
              album: track.album,
              albumArtist: track.albumArtist,
              trackNumber: track.trackNumber,
              discNumber: track.discNumber,
              genre: track.genre,
              year: track.year,
              comment: track.comment,
              artwork: localArtwork,
              artworkMime: localArtworkMime,
            ),
          );
        } else {
          // Copy as-is, keeping the original extension.
          final ext = track.filePath.split('.').last;
          prepared = File('$cacheDir/sync_${track.id}.$ext');
          if (await prepared.exists()) await prepared.delete();
          await source.copy(prepared.path);
        }

        if (_cancelled) throw _CancelledError();

        // 2. Free-space preflight (refresh stats; abort the rest on space).
        final size = await prepared.length();
        if (size <= 0) {
          throw Exception('Prepared file is empty; transfer was not started');
        }
        final stats = await saf.driveStats(drive.rootUri);
        if (stats == null) {
          throw Exception('Drive is no longer connected');
        }
        if (stats.freeBytes >= 0 && stats.freeBytes < size + 1024 * 1024) {
          item.state = SyncItemState.failed;
          item.error =
              'Not enough space on drive (${formatBytes(stats.freeBytes)} free)';
          onUpdate?.call();
          // No point trying larger queue items either — mark rest skipped.
          for (final rest in items.where(
            (i) => i.state == SyncItemState.pending,
          )) {
            rest.state = SyncItemState.skipped;
            rest.error = 'Skipped: drive is full';
          }
          onUpdate?.call();
          break;
        }

        // 3. Unique destination name.
        final ext = prepared.path.split('.').last;
        final base = sanitizeFileName(
          track.artist.isEmpty
              ? track.title
              : '${track.artist} - ${track.title}',
        );
        var name = '$base.$ext';
        var counter = 2;
        while (existingNames.contains(name.toLowerCase())) {
          name = '$base (${counter++}).$ext';
        }

        // 4. Copy to drive.
        item.state = SyncItemState.copying;
        onUpdate?.call();
        final baseProgress = track.isMp3 || !options.convertToMp3 ? 0.0 : 0.5;
        final span = 1.0 - baseProgress;
        final copy = await saf.copyToDrive(
          drive.rootUri,
          name,
          prepared.path,
          onProgress: (f) {
            item.progress = baseProgress + f * span;
            onUpdate?.call();
            overall();
          },
          onVerifying: () {
            item.state = SyncItemState.verifying;
            onUpdate?.call();
            overall();
          },
          cancelSignal: _cancelCompleter.future,
        );
        if (copy.sizeBytes != size) {
          throw Exception(
            'Copy verification failed: verified ${formatBytes(copy.sizeBytes)} of ${formatBytes(size)}',
          );
        }
        if (!RegExp(
          r'^[0-9a-f]{64}$',
          caseSensitive: false,
        ).hasMatch(copy.sha256)) {
          throw Exception('Copy verification failed: invalid SHA-256 result');
        }
        existingNames.add(copy.name.toLowerCase());
        item.finalName = copy.name;
        item.progress = 1;
        item.state = SyncItemState.done;
      } on _CancelledError {
        item.state = SyncItemState.skipped;
        item.error = 'Cancelled';
      } catch (e) {
        item.state = _cancelled ? SyncItemState.skipped : SyncItemState.failed;
        item.error = e.toString().replaceFirst('Exception: ', '');
      } finally {
        try {
          if (prepared != null && await prepared.exists()) {
            await prepared.delete();
          }
        } catch (_) {}
        onUpdate?.call();
        overall();
      }
    }

    return SyncResult(items, cancelled: _cancelled);
  }
}

class _CancelledError implements Exception {}
