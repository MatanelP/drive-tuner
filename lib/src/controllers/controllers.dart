/// App state controllers (ChangeNotifier-based, gateway-injected).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../audio/id3.dart' as id3;
import '../audio/mp3.dart' as mp3;
import '../core/formats.dart';
import '../data/store.dart';
import '../domain/models.dart';
import '../editor/draft_store.dart';
import '../net/downloader.dart';
import '../net/eco99.dart';
import '../net/podcast_resolver.dart';
import '../net/rss.dart';
import '../net/youtube.dart';
import '../platform/gateways.dart';
import '../sync/sync_engine.dart';
import '../update/updater.dart';

String newId() =>
    '${DateTime.now().microsecondsSinceEpoch}${identityHashCode(Object())}';

const renderedAudioArtifactSchemaVersion = 1;
const audioProjectRendererVersion = 'audio-project-render-v1';

String audioProjectRecipeKey(List<Map<String, Object?>> clips) {
  final canonical = <Map<String, Object?>>[
    for (final clip in clips)
      Map<String, Object?>.fromEntries(
        (clip.entries.toList()..sort((a, b) => a.key.compareTo(b.key))),
      ),
  ];
  return jsonEncode(canonical);
}

/// Returns the live identity of the protected editor source.
///
/// Track metadata alone is insufficient because a file can be replaced at the
/// same path while an editor is open. Size plus filesystem modification/change
/// times keep cache validation cheap without hashing a potentially huge MP3.
Future<String?> audioSourceFingerprint(Track source) async {
  final file = File(source.filePath);
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file || stat.size <= 0) return null;
  final normalizedPath = file.absolute.uri.normalizePath().toFilePath();
  return '$normalizedPath|${stat.size}|'
      '${stat.modified.microsecondsSinceEpoch}|'
      '${stat.changed.microsecondsSinceEpoch}';
}

// ---------------------------------------------------------------------------

class ActivityController extends ChangeNotifier {
  ActivityController(this._system);

  final SystemGateway _system;
  final List<AppTask> tasks = [];
  final Set<String> _pinned = {};

  bool get hasRunning => tasks.any((t) => t.state == AppTaskState.running);

  AppTask start(
    AppTaskKind kind,
    String label, {
    String detail = '',
    void Function()? onCancel,
  }) {
    final task = AppTask(
      id: newId(),
      kind: kind,
      label: label,
      detail: detail,
      onCancel: onCancel,
    );
    // New tasks go first, but below running pinned tasks.
    final index = tasks.indexWhere(
      (t) => !_pinned.contains(t.id) || t.state != AppTaskState.running,
    );
    tasks.insert(index < 0 ? tasks.length : index, task);
    _syncBusy();
    notifyListeners();
    return task;
  }

  /// Keeps a running [task] above tasks started after it, so a parent row
  /// (a playlist) stays put while its children (songs) come and go.
  void pin(AppTask task) {
    _pinned.add(task.id);
    notifyListeners();
  }

  void update(AppTask task, {double? progress, String? detail}) {
    if (progress != null) task.progress = progress;
    if (detail != null) task.detail = detail;
    notifyListeners();
  }

  void finish(
    AppTask task, {
    AppTaskState state = AppTaskState.done,
    String? error,
  }) {
    _pinned.remove(task.id);
    task.state = state;
    task.error = error;
    task.progress = state == AppTaskState.done ? 1 : task.progress;
    _syncBusy();
    notifyListeners();
  }

  void clearFinished() {
    tasks.removeWhere((t) => t.state != AppTaskState.running);
    notifyListeners();
  }

  Future<void> _syncBusy() async {
    try {
      final running = tasks
          .where((t) => t.state == AppTaskState.running)
          .toList();
      if (running.isEmpty) {
        await _system.setIdle();
      } else {
        await _system.setBusy(
          'DriveTuner is working',
          running.map((t) => t.label).join(', '),
        );
      }
    } catch (_) {}
  }
}

// ---------------------------------------------------------------------------

class SettingsController extends ChangeNotifier {
  SettingsController(this._store);

  final JsonStore _store;
  AppSettings settings = const AppSettings();

  Future<void> load() async {
    final raw = await _store.read('settings');
    if (raw is Map<String, dynamic>) {
      settings = AppSettings.fromJson(raw);
      notifyListeners();
    }
  }

  Future<void> update(AppSettings next) async {
    settings = next;
    notifyListeners();
    await _store.write('settings', settings.toJson());
  }
}

// ---------------------------------------------------------------------------

/// A finalized editor render that may be promoted into an export when its
/// complete encoding profile matches the requested output exactly.
class RenderedAudioArtifact {
  const RenderedAudioArtifact({
    required this.schemaVersion,
    required this.rendererVersion,
    required this.path,
    required this.format,
    required this.bitrateKbps,
    required this.durationMs,
    required this.sizeBytes,
    required this.modifiedAtMicros,
    required this.changedAtMicros,
    required this.recipeKey,
    required this.sourceFingerprint,
    required this.completed,
    this.sampleRate,
    this.channels,
  });

  final int schemaVersion;
  final String rendererVersion;
  final String path;
  final String format;
  final int bitrateKbps;
  final int durationMs;
  final int sizeBytes;
  final int modifiedAtMicros;
  final int changedAtMicros;
  final String recipeKey;
  final String sourceFingerprint;
  final bool completed;
  final int? sampleRate;
  final int? channels;
}

class LibraryController extends ChangeNotifier {
  LibraryController({
    required this.store,
    required this.saf,
    required this.media,
    required this.system,
    required this.activity,
    required this.downloader,
    required this.audioDir,
    this.youtube,
  });

  final JsonStore store;
  final SafGateway saf;
  final MediaGateway media;
  final SystemGateway system;
  final ActivityController activity;
  final Downloader downloader;
  final String audioDir;
  final YouTubeResolver? youtube;

  final List<Track> tracks = [];
  final Set<String> selectedIds = {};
  final Set<String> _reservedExportPaths = {};
  List<Track> _pendingUndo = [];
  Timer? _undoTimer;

  Future<void> load() async {
    final raw = await store.read('library');
    tracks.clear();
    if (raw is List) {
      for (final item in raw.whereType<Map>()) {
        var track = Track.fromJson(item.cast<String, dynamic>());
        if (!File(track.filePath).existsSync() &&
            track.status != TrackStatus.fileMissing) {
          track = track.copyWith(status: TrackStatus.fileMissing);
        }
        tracks.add(track);
      }
    }
    notifyListeners();
  }

  Future<void> _save() =>
      store.write('library', [for (final t in tracks) t.toJson()]);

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

  Future<int> automaticMp3Bitrate(Track source) async {
    if (!source.isMp3) return 192;
    final info = await mp3.inspectMp3File(source.filePath);
    final target = info?.averageBitrateKbps ?? 192;
    return _legalMp3Bitrates.reduce(
      (best, candidate) =>
          (candidate - target).abs() < (best - target).abs() ? candidate : best,
    );
  }

  String suggestExportBaseName(Track source, String format) {
    final base = '${sanitizeFileName(source.title)} - edited';
    var suggestion = base;
    var copy = 2;
    while (_exportNameCollision(source, suggestion, format)) {
      suggestion = '$base ($copy)';
      copy++;
    }
    return suggestion;
  }

  String? validateExportBaseName(
    Track source,
    String requestedName,
    String format, {
    Iterable<String> additionalNames = const [],
  }) {
    final clean = sanitizeFileName(requestedName);
    if (requestedName.trim().isEmpty) return 'Enter an output file name';
    final normalized = _normalizedExportName(clean, format);
    final sourceNames = <String>{
      _normalizedExportName(sanitizeFileName(source.title), format),
      _normalizedExportName(
        source.filePath.split(Platform.pathSeparator).last,
        format,
      ),
    };
    if (sourceNames.contains(normalized)) {
      return 'Choose a name different from the original';
    }
    if (additionalNames
        .map((name) => _normalizedExportName(name, format))
        .contains(normalized)) {
      return 'Each output needs a unique name';
    }
    if (_exportNameCollision(source, clean, format)) {
      return 'An audio file with this name already exists';
    }
    return null;
  }

  String _normalizedExportName(String name, String format) {
    var clean = sanitizeFileName(name).toLowerCase();
    final suffix = '.${format.toLowerCase()}';
    if (clean.endsWith(suffix)) {
      clean = clean.substring(0, clean.length - suffix.length);
    }
    return '$clean$suffix';
  }

  bool _exportNameCollision(Track source, String name, String format) {
    final normalized = _normalizedExportName(name, format);
    final candidate = '$audioDir/$normalized';
    final directory = Directory(audioDir);
    final diskCollision =
        directory.existsSync() &&
        directory
            .listSync(followLinks: false)
            .whereType<File>()
            .any(
              (file) =>
                  file.path.split(Platform.pathSeparator).last.toLowerCase() ==
                  normalized,
            );
    return diskCollision ||
        _reservedExportPaths.any(
          (path) => path.toLowerCase() == candidate.toLowerCase(),
        ) ||
        tracks.any(
          (track) =>
              track.id != source.id &&
              track.filePath.split(Platform.pathSeparator).last.toLowerCase() ==
                  normalized,
        );
  }

  bool canLosslesslyComposeMp3(Track source, List<Map<String, Object?>> clips) {
    if (!source.isMp3 || clips.isEmpty) return false;
    for (final clip in clips) {
      if (clip['path'] != source.filePath || clip.containsKey('silenceMs')) {
        return false;
      }
      num number(String key, num fallback) => clip[key] as num? ?? fallback;
      if (number('gainDb', 0) != 0 ||
          number('fadeInMs', 0) != 0 ||
          number('fadeOutMs', 0) != 0 ||
          number('speed', 1) != 1 ||
          number('crossfadeMs', 0) != 0 ||
          clip['reverse'] == true ||
          clip['normalizeTargetDb'] != null ||
          (clip['channelMode'] != null && clip['channelMode'] != 'source')) {
        return false;
      }
      final start = (clip['sourceStartMs'] as num?)?.toInt() ?? -1;
      final end = (clip['sourceEndMs'] as num?)?.toInt() ?? -1;
      if (start < 0 || end <= start) return false;
    }
    return true;
  }

  void select(String id) {
    selectedIds.add(id);
    notifyListeners();
  }

  void toggleSelection(String id) {
    selectedIds.contains(id) ? selectedIds.remove(id) : selectedIds.add(id);
    notifyListeners();
  }

  void selectAll() {
    selectedIds
      ..clear()
      ..addAll(tracks.map((track) => track.id));
    notifyListeners();
  }

  void clearSelection() {
    selectedIds.clear();
    notifyListeners();
  }

  List<Track> get selectedTracks =>
      tracks.where((t) => selectedIds.contains(t.id)).toList();

  Future<void> _add(Track track) async {
    tracks.insert(0, track);
    notifyListeners();
    await _save();
  }

  /// Imports files chosen with the system audio picker.
  Future<String?> importPickedFiles() async {
    List<PickedDocument> docs;
    try {
      docs = await saf.pickAudioFiles();
    } catch (e) {
      return 'Could not open the file picker';
    }
    if (docs.isEmpty) return null;
    final task = activity.start(
      AppTaskKind.import,
      'Importing ${docs.length} file${docs.length == 1 ? '' : 's'}',
    );
    var failures = 0;
    for (var i = 0; i < docs.length; i++) {
      final doc = docs[i];
      activity.update(task, progress: i / docs.length, detail: doc.name);
      String? sourcePath;
      String? outputPath;
      try {
        final ext = doc.name.contains('.')
            ? doc.name.split('.').last.toLowerCase()
            : 'mp3';
        final id = newId();
        final isMp3 = ext == 'mp3';
        sourcePath = '$audioDir/.import-$id.$ext';
        outputPath = isMp3 ? '$audioDir/$id.mp3' : '$audioDir/$id.mp3';
        await saf.copyDocumentToFile(doc.uri, sourcePath);
        final meta = await _safeMetadata(sourcePath);
        if (meta.durationMs <= 0) {
          await File(sourcePath).delete();
          failures++;
          continue;
        }
        final tags = await _safeTags(sourcePath);
        if (isMp3) {
          await File(sourcePath).rename(outputPath);
        } else {
          activity.update(task, detail: 'Converting ${doc.name} to MP3');
          await media.transcodeToMp3(
            sourcePath,
            outputPath,
            bitrateKbps: 192,
            endMs: meta.durationMs,
            onProgress: (fraction) =>
                activity.update(task, progress: (i + fraction) / docs.length),
          );
          await File(sourcePath).delete();
        }
        final outputMeta = await _safeMetadata(outputPath);
        await _add(
          Track(
            id: newId(),
            filePath: outputPath,
            title: meta.title.isNotEmpty
                ? meta.title
                : tags.title.isNotEmpty
                ? tags.title
                : doc.name.replaceAll(RegExp(r'\.\w+$'), ''),
            artist: meta.artist.isNotEmpty ? meta.artist : tags.artist,
            album: meta.album.isNotEmpty ? meta.album : tags.album,
            albumArtist: tags.albumArtist,
            artworkPath: await _persistArtwork(tags),
            trackNumber: tags.trackNumber,
            discNumber: tags.discNumber,
            genre: tags.genre,
            year: tags.year,
            comment: tags.comment,
            durationMs: outputMeta.durationMs > 0
                ? outputMeta.durationMs
                : meta.durationMs,
            sizeBytes: await File(outputPath).length(),
            originLabel: 'Local file',
            addedAt: DateTime.now(),
          ),
        );
      } catch (_) {
        for (final path in [sourcePath, outputPath]) {
          if (path != null) {
            try {
              await File(path).delete();
            } catch (_) {}
          }
        }
        failures++;
      }
    }
    activity.finish(
      task,
      state: failures == docs.length ? AppTaskState.failed : AppTaskState.done,
      error: failures == docs.length
          ? 'Files could not be read (corrupt or unsupported audio)'
          : null,
    );
    if (failures > 0 && failures < docs.length) {
      return '$failures file(s) skipped (corrupt or unsupported)';
    }
    if (failures == docs.length) {
      return 'Import failed: files could not be read';
    }
    return null;
  }

  Future<AudioMetadata> _safeMetadata(String path) async {
    try {
      final meta = await media.metadata(path);
      if (meta.durationMs > 0) return meta;
    } catch (_) {}
    // Fallback: pure-Dart MP3 inspection.
    try {
      if (path.toLowerCase().endsWith('.mp3')) {
        final info = await mp3.inspectMp3File(path);
        final tags = await id3.readTags(path);
        if (info != null) {
          return AudioMetadata(
            title: tags.title,
            artist: tags.artist,
            album: tags.album,
            durationMs: info.durationMs,
          );
        }
      }
    } catch (_) {}
    return const AudioMetadata();
  }

  Future<id3.TrackTags> _safeTags(String path) async {
    if (!path.toLowerCase().endsWith('.mp3')) return const id3.TrackTags();
    return id3.readTags(path);
  }

  /// Downloads a direct audio URL into the library.
  Future<void> downloadAudio(
    String url, {
    String title = '',
    String artist = '',
    String album = '',
    String artworkUrl = '',
    int? durationMs,
    DateTime? originPublishedAt,
    String? originLabel,
    void Function(String message, {required bool isError})? onDone,
    DownloadHandle? handle,
    bool notify = true,
  }) async {
    unawaited(system.requestNotificationPermission().catchError((_) {}));
    handle ??= DownloadHandle();
    final label = title.isEmpty ? 'Downloading audio' : title;
    final task = activity.start(
      AppTaskKind.download,
      label,
      detail: 'Starting…',
      onCancel: handle.cancel,
    );
    for (final existing in tracks) {
      if (existing.status == TrackStatus.fileMissing ||
          !File(existing.filePath).existsSync()) {
        continue;
      }
      if (_sameMediaOrigin(existing.originUrl, url)) {
        activity.finish(task);
        onDone?.call('Already in library: $label', isError: false);
        return;
      }
    }
    var ext = _extensionFor(url);
    var streamUrl = url;
    var streamTitle = title;
    var streamArtist = artist;
    var streamArtworkUrl = artworkUrl;
    var headers = const <String, String>{};
    var isYouTube = false;
    var youtubeStreams = const <YouTubeAudioStream>[];
    YouTubeResolver? youtubeResolver;
    String? youtubeVideoId;
    try {
      // `yt:VIDEOID` pseudo-URLs (YouTube episodes) are resolved to a real
      // audio stream just before downloading — stream URLs expire quickly.
      if (url.startsWith('yt:')) {
        final videoId = url.substring(3);
        final resolver = youtube;
        if (resolver == null) {
          throw DownloadFailure('YouTube support is unavailable');
        }
        youtubeVideoId = videoId;
        youtubeResolver = resolver;
        activity.update(task, detail: 'Resolving YouTube stream…');
        youtubeStreams = await resolver.audioStreams(videoId);
        final stream = youtubeStreams.first;
        streamUrl = stream.url;
        ext = stream.extension;
        headers = _headersForYouTubeStream(stream);
        isYouTube = true;
        if (streamTitle.isEmpty || streamTitle == 'YouTube video') {
          streamTitle = stream.title;
        }
        if (streamArtist.isEmpty) streamArtist = stream.author;
        if (streamArtworkUrl.isEmpty) {
          streamArtworkUrl = youTubeThumbnailUrl(videoId);
        }
        durationMs ??= stream.durationMs;
      }
      var path = '$audioDir/${newId()}$ext';
      var refreshes = 0;
      DownloadFailure? youtubeFailure;
      while (true) {
        youtubeFailure = null;
        final attempts = isYouTube
            ? youtubeStreams
            : [
                YouTubeAudioStream(
                  url: streamUrl,
                  title: streamTitle,
                  author: streamArtist,
                  durationMs: durationMs ?? 0,
                  extension: ext,
                ),
              ];
        for (var i = 0; i < attempts.length; i++) {
          final attempt = attempts[i];
          if (isYouTube) {
            streamUrl = attempt.url;
            ext = attempt.extension;
            headers = _headersForYouTubeStream(attempt);
            path = '$audioDir/${newId()}$ext';
            debugPrint(
              'DriveTuner YouTube download attempt ${i + 1}/${attempts.length}: '
              '${attempt.clientName} ${attempt.extension}',
            );
            activity.update(
              task,
              detail: attempts.length == 1
                  ? 'Downloading audio…'
                  : 'Downloading audio (${i + 1}/${attempts.length})…',
            );
          }
          try {
            final uri = Uri.parse(streamUrl);
            void progress(double fraction, int received, int? total) {
              activity.update(
                task,
                progress: fraction,
                detail: total == null
                    ? _mb(received)
                    : '${_mb(received)} of ${_mb(total)}',
              );
            }

            if (isYouTube) {
              if (attempt.isHls) {
                await downloader.downloadHls(
                  uri,
                  path,
                  handle: handle,
                  headers: headers,
                  onProgress: progress,
                );
              } else if (attempt.mayRequirePoToken) {
                await downloader.download(
                  uri,
                  path,
                  handle: handle,
                  headers: headers,
                  onProgress: progress,
                );
              } else {
                await downloader.downloadInChunks(
                  uri,
                  path,
                  handle: handle,
                  headers: headers,
                  onProgress: progress,
                );
              }
            } else {
              await downloader.download(
                uri,
                path,
                handle: handle,
                headers: headers,
                onProgress: progress,
              );
            }
            youtubeFailure = null;
            break;
          } on DownloadFailure catch (e) {
            if (isYouTube) {
              debugPrint(
                'DriveTuner YouTube download attempt ${i + 1} failed: '
                '${e.message}',
              );
            }
            if (!isYouTube || i == attempts.length - 1) {
              if (isYouTube &&
                  attempt.mayRequirePoToken &&
                  e.message.contains('403')) {
                throw DownloadFailure(
                  'YouTube rejected this stream with 403. This video appears '
                  'to require YouTube proof-token access or bot verification.',
                );
              }
              youtubeFailure = e;
              break;
            }
            youtubeFailure = e;
            activity.update(
              task,
              detail: 'Stream ${i + 1} failed (${e.message}); trying another…',
            );
          }
        }
        if (youtubeFailure == null) break;
        if (!isYouTube || refreshes >= 2) {
          if (isYouTube && youtubeFailure.message.contains('403')) {
            throw DownloadFailure(
              'YouTube rejected every available audio stream (403). '
              'This video requires YouTube proof-token or sign-in access.',
            );
          }
          throw youtubeFailure;
        }
        refreshes++;
        activity.update(
          task,
          detail: 'Refreshing YouTube stream URLs ($refreshes/2)…',
        );
        final resolver = youtubeResolver;
        final videoId = youtubeVideoId;
        if (resolver == null || videoId == null) {
          throw DownloadFailure('YouTube support is unavailable');
        }
        youtubeStreams = await resolver.audioStreams(videoId);
      }
      final meta = await _safeMetadata(path);
      final tags = await _safeTags(path);
      await _add(
        Track(
          id: newId(),
          filePath: path,
          title: streamTitle.isNotEmpty
              ? streamTitle
              : meta.title.isNotEmpty
              ? meta.title
              : tags.title.isNotEmpty
              ? tags.title
              : 'Downloaded audio',
          artist: streamArtist.isNotEmpty
              ? streamArtist
              : meta.artist.isNotEmpty
              ? meta.artist
              : tags.artist,
          album: album.isNotEmpty
              ? album
              : meta.album.isNotEmpty
              ? meta.album
              : tags.album,
          albumArtist: tags.albumArtist,
          artworkPath: await _persistArtwork(tags),
          trackNumber: tags.trackNumber,
          discNumber: tags.discNumber,
          genre: tags.genre,
          year: tags.year,
          comment: tags.comment,
          artworkUrl: streamArtworkUrl,
          durationMs: meta.durationMs > 0 ? meta.durationMs : (durationMs ?? 0),
          sizeBytes: await File(path).length(),
          originUrl: url,
          originLabel: originLabel ?? (isYouTube ? 'YouTube' : 'Direct link'),
          originPublishedAt: originPublishedAt,
          addedAt: DateTime.now(),
        ),
      );
      activity.finish(task);
      if (notify) {
        unawaited(system.notify('Download complete', label).catchError((_) {}));
      }
      onDone?.call('Added to library: $label', isError: false);
    } on DownloadCancelled {
      activity.finish(task, state: AppTaskState.cancelled);
      onDone?.call('Download cancelled', isError: false);
    } catch (e) {
      activity.finish(task, state: AppTaskState.failed, error: e.toString());
      if (notify) {
        unawaited(
          system
              .notify('Download failed', label, success: false)
              .catchError((_) {}),
        );
      }
      onDone?.call('Download failed: $e', isError: true);
    }
  }

  static String _mb(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  static Map<String, String> _headersForYouTubeStream(
    YouTubeAudioStream stream,
  ) => {
    if (stream.userAgent != null) 'user-agent': stream.userAgent!,
    if (stream.referer != null) 'referer': stream.referer!,
    'accept': '*/*',
    'accept-encoding': 'identity',
  };

  static String _extensionFor(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    for (final ext in ['.mp3', '.m4a', '.aac', '.wav', '.flac', '.ogg']) {
      if (path.endsWith(ext)) return ext;
    }
    return '.mp3';
  }

  Future<bool> updateTags(
    Track track, {
    required String title,
    required String artist,
    required String album,
    required int trackNumber,
    String? albumArtist,
    int? discNumber,
    String? genre,
    int? year,
    String? comment,
  }) async {
    final nextAlbumArtist = albumArtist ?? track.albumArtist;
    final nextDiscNumber = discNumber ?? track.discNumber;
    final nextGenre = genre ?? track.genre;
    final nextYear = year ?? track.year;
    final nextComment = comment ?? track.comment;
    var ok = true;
    if (track.isMp3 && File(track.filePath).existsSync()) {
      final existing = await id3.readTags(track.filePath);
      ok = await id3.writeTags(
        track.filePath,
        id3.TrackTags(
          title: title,
          artist: artist,
          album: album,
          albumArtist: nextAlbumArtist,
          trackNumber: trackNumber,
          discNumber: nextDiscNumber,
          genre: nextGenre,
          year: nextYear,
          comment: nextComment,
          artwork: existing.artwork,
          artworkMime: existing.artworkMime,
        ),
      );
    }
    final index = tracks.indexWhere((t) => t.id == track.id);
    if (index < 0) return false;
    tracks[index] = tracks[index].copyWith(
      title: title,
      artist: artist,
      album: album,
      albumArtist: nextAlbumArtist,
      trackNumber: trackNumber,
      discNumber: nextDiscNumber,
      genre: nextGenre,
      year: nextYear,
      comment: nextComment,
      status: TrackStatus.edited,
      sizeBytes: File(track.filePath).existsSync()
          ? File(track.filePath).lengthSync()
          : track.sizeBytes,
    );
    notifyListeners();
    await _save();
    return ok;
  }

  /// Exports a non-destructive range edit as a new library track.
  ///
  /// The source file and source [Track] are never modified. MP3 sources take
  /// the lossless frame-copy path; other Android-decodable formats are
  /// rendered through the injected media gateway.
  Future<({Track? track, String? error})> exportRange(
    Track source, {
    required int startMs,
    required int endMs,
    required String title,
    String? artist,
    String? album,
    String? albumArtist,
    int? trackNumber,
    int? discNumber,
    String? genre,
    int? year,
    String? comment,
    int bitrateKbps = 320,
  }) async {
    if (startMs < 0 || endMs > source.durationMs || endMs - startMs < 1000) {
      return (track: null, error: 'Selection must be at least 1 second');
    }
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) {
      return (track: null, error: 'A title is required');
    }

    final cancel = Completer<void>();
    var cancelled = false;
    final task = activity.start(
      AppTaskKind.edit,
      'Exporting $cleanTitle',
      detail: 'Preparing audio',
      onCancel: () {
        cancelled = true;
        if (!cancel.isCompleted) cancel.complete();
      },
    );
    final outPath = '$audioDir/${newId()}.mp3';
    final output = File(outPath);
    try {
      if (source.isMp3) {
        activity.update(task, progress: 0.2, detail: 'Copying MP3 frames');
        final ok = await mp3.trimMp3File(
          source.filePath,
          outPath,
          startMs,
          endMs,
          cancelSignal: cancel.future,
          onProgress: (fraction) => activity.update(
            task,
            progress: 0.05 + fraction * 0.8,
            detail: 'Copying MP3 frames',
          ),
        );
        if (cancelled) throw const _EditCancelled();
        if (!ok) throw Exception('Unsupported or corrupt MP3 data');
      } else {
        await media.transcodeToMp3(
          source.filePath,
          outPath,
          bitrateKbps: bitrateKbps,
          startMs: startMs,
          endMs: endMs,
          cancelSignal: cancel.future,
          onProgress: (fraction) => activity.update(
            task,
            progress: 0.05 + fraction * 0.8,
            detail: 'Rendering audio',
          ),
        );
      }
      if (cancelled) throw const _EditCancelled();
      if (!await output.exists() || await output.length() <= 0) {
        throw Exception('The exported file is empty');
      }

      activity.update(task, progress: 0.9, detail: 'Writing metadata');
      final tags = id3.TrackTags(
        title: cleanTitle,
        artist: artist ?? source.artist,
        album: album ?? source.album,
        albumArtist: albumArtist ?? source.albumArtist,
        trackNumber: trackNumber ?? source.trackNumber,
        discNumber: discNumber ?? source.discNumber,
        genre: genre ?? source.genre,
        year: year ?? source.year,
        comment: comment ?? source.comment,
      );
      final result = await _registerExportedAudio(
        source: source,
        outputPath: outPath,
        expectedDurationMs: endMs - startMs,
        tags: tags,
        outputFormat: 'mp3',
      );
      activity.finish(task);
      return (track: result, error: null);
    } on _EditCancelled {
      try {
        await output.delete();
      } catch (_) {}
      activity.finish(task, state: AppTaskState.cancelled);
      return (track: null, error: 'Export cancelled');
    } catch (error) {
      try {
        if (await output.exists()) await output.delete();
      } catch (_) {}
      if (cancelled) {
        activity.finish(task, state: AppTaskState.cancelled);
        return (track: null, error: 'Export cancelled');
      }
      final message = 'Export failed: $error';
      activity.finish(task, state: AppTaskState.failed, error: message);
      return (track: null, error: message);
    }
  }

  /// Renders an editor timeline and adds the validated result as a new track.
  Future<({Track? track, String? error})> exportAudioProject(
    Track source, {
    required List<Map<String, Object?>> clips,
    required int durationMs,
    required id3.TrackTags tags,
    int bitrateKbps = 320,
    String outputFormat = 'mp3',
    int? outputSampleRate,
    int? outputChannels,
    bool writeId3v1 = true,
    String? outputBaseName,
    RenderedAudioArtifact? renderedArtifact,
  }) async {
    final format = outputFormat.toLowerCase();
    if (format != 'mp3' && format != 'wav') {
      return (track: null, error: 'Unsupported export format');
    }
    if (clips.isEmpty || durationMs < 1000) {
      return (track: null, error: 'The project must contain at least 1 second');
    }
    if (tags.title.trim().isEmpty) {
      return (track: null, error: 'A title is required');
    }
    final requestedName = outputBaseName?.replaceAll(
      '{title}',
      tags.title.trim(),
    );
    if (requestedName != null) {
      final nameError = validateExportBaseName(source, requestedName, format);
      if (nameError != null) return (track: null, error: nameError);
    }

    final cancel = Completer<void>();
    var cancelled = false;
    final task = activity.start(
      AppTaskKind.edit,
      'Exporting ${tags.title.trim()}',
      detail: 'Preparing timeline',
      onCancel: () {
        cancelled = true;
        if (!cancel.isCompleted) cancel.complete();
      },
    );
    final outPath = _reserveExportPath(format, requestedName);
    final output = File(outPath);
    File? stagedArtifact;

    Future<void> deleteQuietly(File? file) async {
      if (file == null) return;
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }

    Future<void> copyArtifact(
      File sourceFile,
      File destinationFile,
      int expectedBytes,
    ) async {
      RandomAccessFile? reader;
      RandomAccessFile? writer;
      try {
        try {
          reader = await sourceFile.open(mode: FileMode.read);
        } catch (_) {
          throw const _RenderedArtifactUnavailable();
        }
        // Opening the destination is deliberately outside the cache-failure
        // fallback. Storage/permission errors must fail immediately instead
        // of starting another long render.
        writer = await destinationFile.open(mode: FileMode.write);
        const blockSize = 1024 * 1024;
        var copied = 0;
        while (copied < expectedBytes) {
          if (cancelled) throw const _EditCancelled();
          final remaining = expectedBytes - copied;
          late final List<int> bytes;
          try {
            bytes = await reader.read(
              remaining < blockSize ? remaining : blockSize,
            );
          } catch (_) {
            throw const _RenderedArtifactUnavailable();
          }
          if (bytes.isEmpty) throw const _RenderedArtifactUnavailable();
          await writer.writeFrom(bytes);
          copied += bytes.length;
          activity.update(
            task,
            progress: 0.05 + (copied / expectedBytes) * 0.75,
            detail: 'Reusing prepared audio',
          );
        }
        await writer.flush();
      } finally {
        try {
          await reader?.close();
        } catch (_) {}
        try {
          await writer?.close();
        } catch (_) {}
      }
    }

    try {
      final effectiveBitrate = format == 'mp3'
          ? await automaticMp3Bitrate(source)
          : bitrateKbps;
      var usedRenderedArtifact = false;
      final liveSourceFingerprint = renderedArtifact == null
          ? null
          : await audioSourceFingerprint(source);
      final artifactProfileMatches =
          renderedArtifact != null &&
          renderedArtifact.schemaVersion ==
              renderedAudioArtifactSchemaVersion &&
          renderedArtifact.rendererVersion == audioProjectRendererVersion &&
          renderedArtifact.completed &&
          renderedArtifact.format.toLowerCase() == format &&
          renderedArtifact.bitrateKbps == effectiveBitrate &&
          renderedArtifact.sampleRate == outputSampleRate &&
          renderedArtifact.channels == outputChannels &&
          renderedArtifact.durationMs == durationMs &&
          renderedArtifact.sizeBytes > 0 &&
          renderedArtifact.modifiedAtMicros > 0 &&
          renderedArtifact.changedAtMicros > 0 &&
          renderedArtifact.recipeKey == audioProjectRecipeKey(clips) &&
          renderedArtifact.sourceFingerprint == liveSourceFingerprint;
      if (artifactProfileMatches) {
        final artifact = renderedArtifact;
        if (cancelled) throw const _EditCancelled();
        final cached = File(artifact.path);
        FileStat? beforeCopy;
        try {
          final stat = await cached.stat();
          if (stat.type == FileSystemEntityType.file &&
              stat.size == artifact.sizeBytes &&
              stat.modified.microsecondsSinceEpoch ==
                  artifact.modifiedAtMicros &&
              stat.changed.microsecondsSinceEpoch == artifact.changedAtMicros) {
            beforeCopy = stat;
          }
        } catch (_) {
          // An unavailable or unreadable cache is a normal render fallback.
        }
        if (beforeCopy != null) {
          activity.update(
            task,
            progress: 0.3,
            detail: 'Reusing prepared audio',
          );
          stagedArtifact = File('$audioDir/.editor-render-${newId()}.$format');
          var copied = false;
          try {
            await copyArtifact(cached, stagedArtifact, artifact.sizeBytes);
            copied = true;
          } on _RenderedArtifactUnavailable {
            await deleteQuietly(stagedArtifact);
            stagedArtifact = null;
            if (cancelled) throw const _EditCancelled();
            // Source read failures fall through to a fresh render.
          }
          if (cancelled) throw const _EditCancelled();
          if (copied) {
            FileStat? afterCopy;
            try {
              afterCopy = await cached.stat();
            } catch (_) {
              // A cache disappearing during copy is a normal fallback.
            }
            final sourceUnchanged =
                afterCopy != null &&
                afterCopy.type == FileSystemEntityType.file &&
                afterCopy.size == beforeCopy.size &&
                afterCopy.modified == beforeCopy.modified &&
                afterCopy.changed == beforeCopy.changed &&
                await audioSourceFingerprint(source) ==
                    artifact.sourceFingerprint;
            if (!sourceUnchanged) {
              await deleteQuietly(stagedArtifact);
              stagedArtifact = null;
            } else {
              final stagedStat = await stagedArtifact!.stat();
              if (stagedStat.type != FileSystemEntityType.file ||
                  stagedStat.size != artifact.sizeBytes) {
                throw FileSystemException(
                  'Rendered artifact staging failed',
                  stagedArtifact.path,
                );
              }
              // Rename is the atomic publication point. Destination failures
              // are real export failures and must never trigger a re-render.
              await stagedArtifact.rename(outPath);
              usedRenderedArtifact = true;
              stagedArtifact = null;
            }
          }
        }
      }
      if (!usedRenderedArtifact) {
        var copiedLosslessly = false;
        if (format == 'mp3' && canLosslesslyComposeMp3(source, clips)) {
          final composed = await mp3.composeMp3File(
            source.filePath,
            outPath,
            [
              for (final clip in clips)
                (
                  startMs: (clip['sourceStartMs'] as num).toInt(),
                  endMs: (clip['sourceEndMs'] as num).toInt(),
                ),
            ],
            cancelSignal: cancel.future,
            onProgress: (fraction) => activity.update(
              task,
              progress: fraction * 0.9,
              detail: 'Copying original MP3 frames',
            ),
          );
          if (cancelled) throw const _EditCancelled();
          copiedLosslessly = composed != null;
        }
        if (!copiedLosslessly) {
          await media.renderAudioProject(
            clips,
            outPath,
            bitrateKbps: effectiveBitrate,
            outputFormat: format,
            outputSampleRate: outputSampleRate,
            outputChannels: outputChannels,
            cancelSignal: cancel.future,
            onProgress: (fraction, stage) => activity.update(
              task,
              progress: fraction.clamp(0.0, 0.9),
              detail: switch (stage) {
                'decoding' => 'Decoding sources',
                'processing' => 'Applying edits',
                'encoding' =>
                  format == 'wav'
                      ? 'Writing WAV'
                      : 'Encoding at source quality',
                'finalizing' => 'Finalizing file',
                _ => 'Rendering timeline',
              },
            ),
          );
        }
      }
      if (cancelled) throw const _EditCancelled();
      if (!await output.exists() || await output.length() <= 0) {
        throw Exception('The exported file is empty');
      }
      activity.update(
        task,
        progress: 0.93,
        detail: format == 'mp3'
            ? 'Writing metadata'
            : 'Finalizing library item',
      );
      final result = await _registerExportedAudio(
        source: source,
        outputPath: outPath,
        expectedDurationMs: durationMs,
        tags: tags.copyWith(title: tags.title.trim()),
        outputFormat: format,
        writeId3v1: writeId3v1,
      );
      if (cancelled) throw const _EditCancelled();
      activity.finish(task);
      unawaited(
        system
            .notify(
              'Export complete',
              '${result.title} was added to the library',
            )
            .catchError((_) {}),
      );
      return (track: result, error: null);
    } on _EditCancelled {
      await deleteQuietly(stagedArtifact);
      await _rollbackAudioPartExport(const [], [outPath]);
      activity.finish(task, state: AppTaskState.cancelled);
      return (track: null, error: 'Export cancelled');
    } catch (error) {
      await deleteQuietly(stagedArtifact);
      await _rollbackAudioPartExport(const [], [outPath]);
      if (cancelled) {
        activity.finish(task, state: AppTaskState.cancelled);
        return (track: null, error: 'Export cancelled');
      }
      final message = 'Export failed: $error';
      activity.finish(task, state: AppTaskState.failed, error: message);
      unawaited(
        system
            .notify('Export failed', message, success: false)
            .catchError((_) {}),
      );
      return (track: null, error: message);
    } finally {
      _reservedExportPaths.remove(outPath);
    }
  }

  /// Renders marker regions as one transaction. No library items become
  /// visible until every part has rendered successfully; registration errors
  /// roll back files, artwork, and any tracks already added by this batch.
  Future<({List<Track> tracks, String? error})> exportAudioProjectParts(
    Track source, {
    required List<
      ({
        List<Map<String, Object?>> clips,
        int durationMs,
        id3.TrackTags tags,
        String outputBaseName,
      })
    >
    parts,
    int bitrateKbps = 320,
    String outputFormat = 'mp3',
    int? outputSampleRate,
    int? outputChannels,
    bool writeId3v1 = true,
  }) async {
    final format = outputFormat.toLowerCase();
    if (format != 'mp3' && format != 'wav') {
      return (tracks: const <Track>[], error: 'Unsupported export format');
    }
    if (parts.isEmpty ||
        parts.any(
          (part) =>
              part.clips.isEmpty ||
              part.durationMs < 1000 ||
              part.tags.title.trim().isEmpty,
        )) {
      return (
        tracks: const <Track>[],
        error: 'Every part needs a title and at least 1 second of audio',
      );
    }
    final requestedNames = <String>[];
    for (final part in parts) {
      final name = part.outputBaseName.replaceAll(
        '{title}',
        part.tags.title.trim(),
      );
      final error = validateExportBaseName(
        source,
        name,
        format,
        additionalNames: requestedNames,
      );
      if (error != null) return (tracks: const <Track>[], error: error);
      requestedNames.add(name);
    }

    final reservedFinalPaths = <String>[
      for (final name in requestedNames) _reserveExportPath(format, name),
    ];

    final cancel = Completer<void>();
    var cancelled = false;
    final task = activity.start(
      AppTaskKind.edit,
      'Exporting ${parts.length} audio parts',
      detail: 'Preparing timeline',
      onCancel: () {
        cancelled = true;
        if (!cancel.isCompleted) cancel.complete();
      },
    );
    final stagedPaths = <String>[];
    final finalPaths = <String>[];
    try {
      final effectiveBitrate = format == 'mp3'
          ? await automaticMp3Bitrate(source)
          : bitrateKbps;
      for (var index = 0; index < parts.length; index++) {
        final part = parts[index];
        final stagePath =
            '$audioDir/.editor-part-${newId()}-${index + 1}.$format';
        stagedPaths.add(stagePath);
        var copiedLosslessly = false;
        if (format == 'mp3' && canLosslesslyComposeMp3(source, part.clips)) {
          final composed = await mp3.composeMp3File(
            source.filePath,
            stagePath,
            [
              for (final clip in part.clips)
                (
                  startMs: (clip['sourceStartMs'] as num).toInt(),
                  endMs: (clip['sourceEndMs'] as num).toInt(),
                ),
            ],
            cancelSignal: cancel.future,
            onProgress: (fraction) => activity.update(
              task,
              progress: ((index + fraction) / parts.length) * 0.85,
              detail:
                  'Part ${index + 1} of ${parts.length} · Copying MP3 frames',
            ),
          );
          if (cancelled) throw const _EditCancelled();
          copiedLosslessly = composed != null;
        }
        if (!copiedLosslessly) {
          await media.renderAudioProject(
            part.clips,
            stagePath,
            bitrateKbps: effectiveBitrate,
            outputFormat: format,
            outputSampleRate: outputSampleRate,
            outputChannels: outputChannels,
            cancelSignal: cancel.future,
            onProgress: (fraction, stage) => activity.update(
              task,
              progress:
                  ((index + fraction.clamp(0.0, 1.0)) / parts.length) * 0.85,
              detail:
                  'Part ${index + 1} of ${parts.length} · '
                  '${switch (stage) {
                    'decoding' => 'Decoding sources',
                    'processing' => 'Applying edits',
                    'encoding' => format == 'wav' ? 'Writing WAV' : 'Encoding at source quality',
                    'finalizing' => 'Finalizing file',
                    _ => 'Rendering timeline',
                  }}',
            ),
          );
        }
        if (cancelled) throw const _EditCancelled();
        final staged = File(stagePath);
        if (!await staged.exists() || await staged.length() <= 0) {
          throw Exception('Part ${index + 1} is empty');
        }
      }

      final registered = <Track>[];
      for (var index = 0; index < parts.length; index++) {
        if (cancelled) throw const _EditCancelled();
        final part = parts[index];
        final finalPath = reservedFinalPaths[index];
        await File(stagedPaths[index]).rename(finalPath);
        finalPaths.add(finalPath);
        activity.update(
          task,
          progress: 0.85 + ((index + 0.5) / parts.length) * 0.14,
          detail: 'Registering part ${index + 1} of ${parts.length}',
        );
        registered.add(
          await _registerExportedAudio(
            source: source,
            outputPath: finalPath,
            expectedDurationMs: part.durationMs,
            tags: part.tags.copyWith(title: part.tags.title.trim()),
            outputFormat: format,
            writeId3v1: writeId3v1,
          ),
        );
        if (cancelled) throw const _EditCancelled();
      }
      activity.finish(task);
      unawaited(
        system
            .notify(
              'Export complete',
              '${registered.length} audio parts were added to the library',
            )
            .catchError((_) {}),
      );
      return (tracks: registered, error: null);
    } on _EditCancelled {
      await _rollbackAudioPartExport(stagedPaths, finalPaths);
      activity.finish(task, state: AppTaskState.cancelled);
      return (tracks: const <Track>[], error: 'Export cancelled');
    } catch (error) {
      await _rollbackAudioPartExport(stagedPaths, finalPaths);
      if (cancelled) {
        activity.finish(task, state: AppTaskState.cancelled);
        return (tracks: const <Track>[], error: 'Export cancelled');
      }
      final message = 'Export failed: $error';
      activity.finish(task, state: AppTaskState.failed, error: message);
      return (tracks: const <Track>[], error: message);
    } finally {
      _reservedExportPaths.removeAll(reservedFinalPaths);
    }
  }

  Future<void> _rollbackAudioPartExport(
    List<String> stagedPaths,
    List<String> finalPaths,
  ) async {
    final pathSet = finalPaths.toSet();
    final added = tracks
        .where((track) => pathSet.contains(track.filePath))
        .toList(growable: false);
    if (added.isNotEmpty) {
      final ids = added.map((track) => track.id).toSet();
      tracks.removeWhere((track) => ids.contains(track.id));
      selectedIds.removeAll(ids);
      notifyListeners();
      try {
        await _save();
      } catch (_) {}
    }
    for (final track in added) {
      if (track.artworkPath.isNotEmpty) {
        try {
          await File(track.artworkPath).delete();
        } catch (_) {}
      }
    }
    for (final path in {...stagedPaths, ...finalPaths}) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  String _availableExportPath(String format, String? requestedName) {
    final requested = requestedName?.trim();
    if (requested == null || requested.isEmpty) {
      return '$audioDir/${newId()}.$format';
    }
    var base = sanitizeFileName(requested);
    final suffix = '.$format';
    if (base.toLowerCase().endsWith(suffix)) {
      base = base.substring(0, base.length - suffix.length);
    }
    if (base.isEmpty) base = 'track';
    var candidate = '$audioDir/$base$suffix';
    var copy = 2;
    while (File(candidate).existsSync() ||
        _reservedExportPaths.contains(candidate) ||
        tracks.any((track) => track.filePath == candidate)) {
      candidate = '$audioDir/$base ($copy)$suffix';
      copy++;
    }
    return candidate;
  }

  String _reserveExportPath(String format, String? requestedName) {
    final path = _availableExportPath(format, requestedName);
    _reservedExportPaths.add(path);
    return path;
  }

  Future<Track> _registerExportedAudio({
    required Track source,
    required String outputPath,
    required int expectedDurationMs,
    required id3.TrackTags tags,
    required String outputFormat,
    bool writeId3v1 = true,
  }) async {
    var effectiveTags = tags;
    if (outputFormat == 'mp3') {
      if (effectiveTags.artwork == null && source.isMp3) {
        final sourceTags = await id3.readTags(source.filePath);
        effectiveTags = effectiveTags.copyWith(
          artwork: sourceTags.artwork,
          artworkMime: sourceTags.artworkMime,
        );
      }
      if (!await id3.writeTags(
        outputPath,
        effectiveTags,
        writeId3v1: writeId3v1,
      )) {
        throw Exception('Could not write MP3 metadata');
      }
    }
    final inspected = await _safeMetadata(outputPath);
    if (inspected.durationMs <= 0) {
      throw Exception('The exported audio could not be decoded');
    }
    final file = File(outputPath);
    final result = Track(
      id: newId(),
      filePath: outputPath,
      title: effectiveTags.title,
      artist: effectiveTags.artist,
      album: effectiveTags.album,
      albumArtist: effectiveTags.albumArtist,
      artworkUrl: tags.artwork?.isEmpty == true ? '' : source.artworkUrl,
      artworkPath: await _persistArtwork(effectiveTags, fallback: source),
      trackNumber: effectiveTags.trackNumber,
      discNumber: effectiveTags.discNumber,
      genre: effectiveTags.genre,
      year: effectiveTags.year,
      comment: effectiveTags.comment,
      // Encoded MP3 containers include delay/padding frames even though the
      // finalized LAME tag lets decoders output the exact edited samples.
      // Keep the non-destructive timeline duration as the library truth.
      durationMs: expectedDurationMs > 0
          ? expectedDurationMs
          : inspected.durationMs,
      sizeBytes: await file.length(),
      originUrl: source.originUrl,
      status: TrackStatus.edited,
      addedAt: DateTime.now(),
    );
    await _add(result);
    return result;
  }

  Future<String> _persistArtwork(id3.TrackTags tags, {Track? fallback}) async {
    var artwork = tags.artwork;
    var mime = tags.artworkMime;
    if (artwork == null &&
        fallback != null &&
        fallback.artworkPath.isNotEmpty) {
      final sourceFile = File(fallback.artworkPath);
      if (await sourceFile.exists() &&
          await sourceFile.length() <= 10 * 1024 * 1024) {
        artwork = await sourceFile.readAsBytes();
        final lower = fallback.artworkPath.toLowerCase();
        mime = lower.endsWith('.png')
            ? 'image/png'
            : lower.endsWith('.webp')
            ? 'image/webp'
            : 'image/jpeg';
      }
    }
    if (artwork == null ||
        artwork.isEmpty ||
        artwork.length > 10 * 1024 * 1024) {
      return '';
    }
    final extension = switch (mime.toLowerCase()) {
      'image/png' => 'png',
      'image/webp' => 'webp',
      _ => 'jpg',
    };
    final path = '$audioDir/${newId()}_cover.$extension';
    await File(path).writeAsBytes(artwork, flush: true);
    return path;
  }

  /// Soft-deletes with a 5-second undo window.
  void deleteTracks(List<Track> toDelete) {
    _purgeUndo();
    _pendingUndo = toDelete;
    tracks.removeWhere((t) => toDelete.any((d) => d.id == t.id));
    selectedIds.removeWhere((id) => toDelete.any((d) => d.id == id));
    notifyListeners();
    unawaited(_save());
    _undoTimer = Timer(const Duration(seconds: 6), _purgeUndo);
  }

  void undoDelete() {
    _undoTimer?.cancel();
    _undoTimer = null;
    tracks.insertAll(0, _pendingUndo);
    _pendingUndo = [];
    notifyListeners();
    unawaited(_save());
  }

  void _purgeUndo() {
    _undoTimer?.cancel();
    _undoTimer = null;
    for (final track in _pendingUndo) {
      try {
        File(track.filePath).deleteSync();
      } catch (_) {}
      if (track.artworkPath.isNotEmpty) {
        try {
          File(track.artworkPath).deleteSync();
        } catch (_) {}
      }
    }
    _pendingUndo = [];
  }

  void markOnDrive(Iterable<String> ids) {
    for (final id in ids) {
      final index = tracks.indexWhere((t) => t.id == id);
      if (index >= 0) {
        tracks[index] = tracks[index].copyWith(status: TrackStatus.onDrive);
      }
    }
    notifyListeners();
    unawaited(_save());
  }
}

class _EditCancelled implements Exception {
  const _EditCancelled();
}

class _RenderedArtifactUnavailable implements Exception {
  const _RenderedArtifactUnavailable();
}

// ---------------------------------------------------------------------------

class PlayerController extends ChangeNotifier {
  PlayerController(this._player) {
    _sub = _player.states.listen((s) {
      final pending = _pendingSeekMs;
      final pendingRequest = _pendingSeekRequestId;
      if (_disposed) return;
      final eventPath = s.trackPath;
      if (eventPath == null) {
        currentPath = null;
      } else if (currentPath == null || currentPath == eventPath) {
        // Restore an optimistically selected identity after a transient null,
        // but never let a late event from a replaced player take ownership.
        currentPath = eventPath;
      } else {
        return;
      }
      if (pending != null &&
          pendingRequest != null &&
          s.trackPath == currentPath) {
        if (s.seekRequestId >= pendingRequest) {
          _lastCompletedSeekRequestId = s.seekRequestId;
          _clearPendingSeek();
          state = s;
        } else {
          // MediaPlayer.seekTo is asynchronous and can publish its previous
          // position immediately. Keep the last requested position visible
          // until the platform reports that the seek has landed.
          state = PlayerState(
            isPlaying: s.isPlaying,
            positionMs: pending,
            durationMs: s.durationMs,
            trackPath: s.trackPath,
            seekRequestId: s.seekRequestId,
          );
        }
      } else {
        _clearPendingSeek();
        final staleCompletedSeek =
            s.trackPath == currentPath &&
            s.seekRequestId < _lastCompletedSeekRequestId;
        if (staleCompletedSeek) {
          state = PlayerState(
            isPlaying: s.isPlaying,
            positionMs: state.positionMs,
            durationMs: s.durationMs,
            trackPath: s.trackPath,
            seekRequestId: _lastCompletedSeekRequestId,
          );
        } else {
          if (s.seekRequestId > _lastCompletedSeekRequestId) {
            _lastCompletedSeekRequestId = s.seekRequestId;
          }
          state = s;
        }
      }
      notifyListeners();
    }, onError: (_) {});
  }

  final PlayerGateway _player;
  StreamSubscription? _sub;
  Timer? _seekGuardTimer;
  int? _pendingSeekMs;
  int? _pendingSeekRequestId;
  int _lastCompletedSeekRequestId = 0;
  int _seekGeneration = 0;
  bool _disposed = false;
  PlayerState state = const PlayerState();
  String? currentPath;

  void _clearPendingSeek() {
    _pendingSeekMs = null;
    _pendingSeekRequestId = null;
    _seekGuardTimer?.cancel();
    _seekGuardTimer = null;
  }

  bool isCurrent(Track t) => currentPath == t.filePath;

  Future<void> play(
    Track track, {
    int startMs = 0,
    int? endMs,
    bool loop = false,
  }) async {
    try {
      _clearPendingSeek();
      _lastCompletedSeekRequestId = 0;
      currentPath = track.filePath;
      if (!_disposed) notifyListeners();
      await _player.play(
        track.filePath,
        startMs: startMs,
        endMs: endMs,
        loop: loop,
      );
    } catch (_) {
      if (!_disposed && currentPath == track.filePath) {
        currentPath = null;
        state = const PlayerState();
        notifyListeners();
      }
    }
  }

  Future<void> playClipSequence({
    required String sourcePath,
    required String playbackId,
    required List<PlayerClipRange> clips,
    int startMs = 0,
    int? endMs,
    bool loop = false,
  }) async {
    try {
      _clearPendingSeek();
      _lastCompletedSeekRequestId = 0;
      currentPath = playbackId;
      if (!_disposed) notifyListeners();
      await _player.playClipSequence(
        sourcePath: sourcePath,
        playbackId: playbackId,
        clips: clips,
        startMs: startMs,
        endMs: endMs,
        loop: loop,
      );
    } catch (_) {
      if (!_disposed && currentPath == playbackId) {
        currentPath = null;
        state = const PlayerState();
        notifyListeners();
      }
    }
  }

  Future<void> setLoop(bool loop) async {
    if (currentPath == null) return;
    try {
      await _player.setLoop(loop);
    } catch (_) {}
  }

  Future<void> toggle(Track track) async {
    try {
      if (isCurrent(track)) {
        state.isPlaying ? await _player.pause() : await _player.resume();
      } else {
        await play(track);
      }
    } catch (_) {}
  }

  Future<void> seek(int ms) async {
    if (currentPath == null) return;
    var target = ms < 0 ? 0 : ms;
    if (state.durationMs > 0 && target > state.durationMs) {
      target = state.durationMs;
    }
    final generation = ++_seekGeneration;
    _pendingSeekMs = target;
    _pendingSeekRequestId = generation;
    state = PlayerState(
      isPlaying: state.isPlaying,
      positionMs: target,
      durationMs: state.durationMs,
      trackPath: state.trackPath ?? currentPath,
      seekRequestId: state.seekRequestId,
    );
    if (!_disposed) notifyListeners();
    _seekGuardTimer?.cancel();
    _seekGuardTimer = Timer(const Duration(seconds: 1), () {
      if (_disposed ||
          _seekGeneration != generation ||
          _pendingSeekRequestId != generation) {
        return;
      }
      _lastCompletedSeekRequestId = generation;
      _clearPendingSeek();
      notifyListeners();
    });
    try {
      await _player.seek(target, requestId: generation);
    } catch (_) {
      if (!_disposed &&
          _seekGeneration == generation &&
          _pendingSeekRequestId == generation) {
        _clearPendingSeek();
        notifyListeners();
      }
    }
  }

  Future<void> stop() async {
    _seekGeneration++;
    _clearPendingSeek();
    _lastCompletedSeekRequestId = 0;
    currentPath = null;
    if (!_disposed) notifyListeners();
    try {
      await _player.stop();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _seekGeneration++;
    _clearPendingSeek();
    _seekGuardTimer?.cancel();
    _sub?.cancel();
    super.dispose();
  }
}

// ---------------------------------------------------------------------------

class PodcastsController extends ChangeNotifier {
  PodcastsController({
    required this.store,
    required this.resolver,
    required this.library,
  }) {
    library.addListener(_reconcileDownloadedEpisodes);
  }

  final JsonStore store;
  final PodcastResolver resolver;
  final LibraryController library;

  final List<PodcastShow> shows = [];
  final Map<String, Feed> feeds = {}; // feedUrl -> latest fetched feed
  final Set<String> refreshing = {};
  final Set<String> downloadingEpisodeUrls = {};
  final Set<String> selectedFeedUrls = {};

  List<PodcastShow> get selectedShows =>
      shows.where((show) => selectedFeedUrls.contains(show.feedUrl)).toList();

  void toggleShowSelection(String feedUrl) {
    selectedFeedUrls.contains(feedUrl)
        ? selectedFeedUrls.remove(feedUrl)
        : selectedFeedUrls.add(feedUrl);
    notifyListeners();
  }

  void clearShowSelection() {
    if (selectedFeedUrls.isEmpty) return;
    selectedFeedUrls.clear();
    notifyListeners();
  }

  void selectAllShows() {
    selectedFeedUrls
      ..clear()
      ..addAll(shows.map((show) => show.feedUrl));
    notifyListeners();
  }

  Future<void> load() async {
    final raw = await store.read('podcasts');
    shows.clear();
    var repairedDuplicates = false;
    if (raw is List) {
      for (final item in raw.whereType<Map>()) {
        final show = PodcastShow.fromJson(item.cast<String, dynamic>());
        final existingIndex = shows.indexWhere(
          (existing) => _samePodcastSource(existing, show),
        );
        if (existingIndex < 0) {
          shows.add(show);
        } else {
          shows[existingIndex] = _mergePodcastShows(shows[existingIndex], show);
          repairedDuplicates = true;
        }
      }
    }
    await _repairEco99Sources();
    _reconcileDownloadedEpisodes(save: false);
    notifyListeners();
    if (repairedDuplicates) await _save();
  }

  Future<void> _save() =>
      store.write('podcasts', [for (final s in shows) s.toJson()]);

  Future<void> _repairEco99Sources() async {
    for (final original in List<PodcastShow>.of(shows)) {
      final uri = Uri.tryParse(original.feedUrl);
      if (uri == null || !isEco99Url(uri)) continue;
      final canonical = await resolver.eco99.canonicalFeedUrl(uri);
      if (canonical == null || canonical == original.feedUrl) continue;
      final repaired = original.copyWith(feedUrl: canonical);
      final oldIndex = shows.indexOf(original);
      final duplicateIndex = shows.indexWhere(
        (show) => show != original && _samePodcastSource(show, repaired),
      );
      if (duplicateIndex >= 0) {
        shows[duplicateIndex] = _mergePodcastShows(
          shows[duplicateIndex],
          repaired,
        );
        shows.removeAt(oldIndex);
      } else if (oldIndex >= 0) {
        shows[oldIndex] = repaired;
      }
    }
  }

  bool isFavorite(String feedUrl) => shows.any(
    (show) => _sourceUrlKey(show.feedUrl) == _sourceUrlKey(feedUrl),
  );

  int newEpisodeCount(PodcastShow show) {
    final feed = feeds[show.feedUrl];
    final seen = show.lastSeenEpisodeDate;
    if (feed == null || seen == null) return 0;
    return feed.episodes
        .where((e) => e.publishedAt != null && e.publishedAt!.isAfter(seen))
        .length;
  }

  Future<PodcastShow> addShow(
    String feedUrl,
    Feed feed, {
    String sourceLabel = 'Podcast',
  }) async {
    final candidate = PodcastShow(
      feedUrl: feedUrl,
      name: feed.title,
      author: feed.author,
      artworkUrl: feed.imageUrl,
      sourceLabel: sourceLabel,
      lastSeenEpisodeDate: feed.episodes.firstOrNull?.publishedAt,
    );
    final existingIndex = shows.indexWhere(
      (show) => _samePodcastSource(show, candidate),
    );
    if (existingIndex >= 0) {
      final existing = _mergePodcastShows(shows[existingIndex], candidate);
      shows[existingIndex] = existing;
      feeds[existing.feedUrl] = _mergeFeeds(feeds[existing.feedUrl], feed);
      notifyListeners();
      await _save();
      return existing;
    }
    shows.insert(0, candidate);
    feeds[feedUrl] = feed;
    notifyListeners();
    await _save();
    return candidate;
  }

  Future<void> removeShow(PodcastShow show) async {
    final duplicates = shows.where((saved) => _samePodcastSource(saved, show));
    for (final duplicate in duplicates.toList()) {
      feeds.remove(duplicate.feedUrl);
    }
    shows.removeWhere((saved) => _samePodcastSource(saved, show));
    notifyListeners();
    await _save();
  }

  Future<void> removeShows(Iterable<PodcastShow> selected) async {
    final urls = selected.map((show) => show.feedUrl).toSet();
    if (urls.isEmpty) return;
    for (final url in urls) {
      feeds.remove(url);
      selectedFeedUrls.remove(url);
    }
    shows.removeWhere((show) => urls.contains(show.feedUrl));
    notifyListeners();
    await _save();
  }

  Future<String?> refresh(PodcastShow show) async {
    refreshing.add(show.feedUrl);
    notifyListeners();
    try {
      final feed = await resolver.fetchFeed(show.feedUrl);
      feeds[show.feedUrl] = feed;
      final index = shows.indexWhere((s) => s.feedUrl == show.feedUrl);
      if (index >= 0) {
        shows[index] = shows[index].copyWith(
          name: feed.title.isEmpty ? show.name : feed.title,
          author: feed.author.isEmpty ? show.author : feed.author,
          artworkUrl: feed.imageUrl.isEmpty ? show.artworkUrl : feed.imageUrl,
        );
      }
      _reconcileDownloadedEpisodes();
      return null;
    } catch (e) {
      return 'Could not refresh feed: $e';
    } finally {
      refreshing.remove(show.feedUrl);
      notifyListeners();
    }
  }

  void markSeen(PodcastShow show) {
    final feed = feeds[show.feedUrl];
    final newest = feed?.episodes.firstOrNull?.publishedAt;
    if (newest == null) return;
    final index = shows.indexWhere((s) => s.feedUrl == show.feedUrl);
    if (index < 0) return;
    if (shows[index].lastSeenEpisodeDate == newest) return;
    shows[index] = shows[index].copyWith(lastSeenEpisodeDate: newest);
    notifyListeners();
    unawaited(_save());
  }

  Track? downloadedTrackFor(PodcastShow show, FeedEpisode episode) {
    final episodeTitle = _mediaIdentityText(episode.title);
    final showName = _mediaIdentityText(show.name);
    final youtubeEpisodeId = _youTubeOriginId(episode.audioUrl);
    for (final track in library.tracks) {
      if (track.status == TrackStatus.fileMissing ||
          !File(track.filePath).existsSync()) {
        continue;
      }
      if (_sameMediaOrigin(track.originUrl, episode.audioUrl)) return track;
      // YouTube titles are not identities: channels often publish a full
      // video and several Shorts under the same title. Only the video ID can
      // prove that a YouTube item is the downloaded track.
      if (youtubeEpisodeId != null) continue;
      if (episodeTitle.isNotEmpty &&
          _mediaIdentityText(track.title) == episodeTitle &&
          showName.isNotEmpty &&
          _mediaIdentityText(track.artist) == showName &&
          _sameTrackDuration(track.durationMs, episode.durationMs) &&
          _sameEpisodeDate(track.originPublishedAt, episode.publishedAt)) {
        return track;
      }
    }
    return null;
  }

  bool isDownloaded(PodcastShow show, FeedEpisode episode) =>
      downloadedTrackFor(show, episode) != null;

  int downloadedEpisodeCount(PodcastShow show) {
    final feed = feeds[show.feedUrl];
    if (feed == null) return show.downloadedEpisodeUrls.length;
    return feed.episodes.where((episode) => isDownloaded(show, episode)).length;
  }

  void _reconcileDownloadedEpisodes({bool save = true}) {
    if (shows.isEmpty) return;
    final activeTracks = library.tracks
        .where(
          (track) =>
              track.originUrl != null &&
              track.status != TrackStatus.fileMissing &&
              File(track.filePath).existsSync(),
        )
        .toList();
    var changed = false;
    for (var i = 0; i < shows.length; i++) {
      final show = shows[i];
      final downloaded = <String>{
        for (final cached in show.downloadedEpisodeUrls)
          if (activeTracks.any(
            (track) => _sameMediaOrigin(track.originUrl, cached),
          ))
            cached,
        for (final episode
            in feeds[show.feedUrl]?.episodes ?? const <FeedEpisode>[])
          if (downloadedTrackFor(show, episode) != null) episode.audioUrl,
      };
      if (!_sameStringSet(downloaded, show.downloadedEpisodeUrls)) {
        shows[i] = shows[i].copyWith(downloadedEpisodeUrls: downloaded);
        changed = true;
      }
    }
    if (!changed) return;
    notifyListeners();
    if (save) unawaited(_save());
  }

  Future<void> downloadEpisode(
    PodcastShow show,
    FeedEpisode episode, {
    void Function(String message, {required bool isError})? onDone,
  }) async {
    if (downloadingEpisodeUrls.contains(episode.audioUrl)) return;
    downloadingEpisodeUrls.add(episode.audioUrl);
    notifyListeners();
    await library.downloadAudio(
      episode.audioUrl,
      title: episode.title,
      artist: show.name,
      album: show.author.isEmpty ? 'Podcast' : show.author,
      artworkUrl: episode.imageUrl.isEmpty ? show.artworkUrl : episode.imageUrl,
      durationMs: episode.durationMs,
      originLabel: show.sourceLabel,
      originPublishedAt: episode.publishedAt,
      onDone: (message, {required bool isError}) {
        if (!isError) {
          final index = shows.indexWhere((s) => s.feedUrl == show.feedUrl);
          if (index >= 0) {
            shows[index] = shows[index].copyWith(
              downloadedEpisodeUrls: {
                ...shows[index].downloadedEpisodeUrls,
                episode.audioUrl,
              },
            );
            unawaited(_save());
          }
        }
        onDone?.call(message, isError: isError);
      },
    );
    downloadingEpisodeUrls.remove(episode.audioUrl);
    notifyListeners();
  }

  @override
  void dispose() {
    library.removeListener(_reconcileDownloadedEpisodes);
    super.dispose();
  }
}

String _mediaIdentityText(String value) => value.toLowerCase().replaceAll(
  RegExp(r'[^\p{L}\p{N}]+', unicode: true),
  '',
);

String? _youTubeOriginId(String? value) {
  if (value == null || value.isEmpty) return null;
  if (value.startsWith('yt:')) {
    final id = value.substring(3).trim();
    return id.isEmpty ? null : id;
  }
  final uri = Uri.tryParse(value);
  return uri == null ? null : youTubeVideoId(uri);
}

bool _sameMediaOrigin(String? left, String right) {
  if (left == null) return false;
  if (left == right) return true;
  final leftYouTubeId = _youTubeOriginId(left);
  return leftYouTubeId != null && leftYouTubeId == _youTubeOriginId(right);
}

bool _sameTrackDuration(int trackMs, int? episodeMs) {
  if (trackMs <= 0 || episodeMs == null || episodeMs <= 0) return false;
  // Metadata readers can differ by a few milliseconds at the final frame.
  return (trackMs - episodeMs).abs() <= 2000;
}

bool _sameEpisodeDate(DateTime? trackDate, DateTime? episodeDate) {
  if (trackDate == null || episodeDate == null) return false;
  return trackDate.toUtc().difference(episodeDate.toUtc()).abs() <=
      const Duration(minutes: 2);
}

bool _sameStringSet(Set<String> left, Set<String> right) =>
    left.length == right.length && left.containsAll(right);

String _sourceUrlKey(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null) return value.trim();
  final host = uri.host.toLowerCase().replaceFirst('www.', '');
  if (host == 'youtube.com' || host.endsWith('.youtube.com')) {
    final channelId = uri.queryParameters['channel_id'];
    if (channelId != null && channelId.isNotEmpty) {
      return 'youtube-channel:$channelId';
    }
    final segments = uri.pathSegments;
    if (segments.length > 1 && segments.first == 'channel') {
      return 'youtube-channel:${segments[1]}';
    }
    if (segments.isNotEmpty && segments.first.startsWith('@')) {
      return 'youtube-handle:${segments.first.toLowerCase()}';
    }
  }
  final path = uri.path.length > 1 && uri.path.endsWith('/')
      ? uri.path.substring(0, uri.path.length - 1)
      : uri.path;
  final query = uri.queryParameters.entries.toList()
    ..sort((left, right) => left.key.compareTo(right.key));
  return Uri(
    scheme: uri.scheme.toLowerCase(),
    host: host,
    path: path,
    queryParameters: query.isEmpty
        ? null
        : {for (final entry in query) entry.key: entry.value},
  ).toString();
}

bool _isYouTubeSource(String value) {
  final uri = Uri.tryParse(value);
  final host = uri?.host.toLowerCase() ?? '';
  return host == 'youtu.be' || host.contains('youtube.com');
}

bool _samePodcastSource(PodcastShow left, PodcastShow right) {
  if (_sourceUrlKey(left.feedUrl) == _sourceUrlKey(right.feedUrl)) return true;
  if (_isEco99Source(left) && _isEco99Source(right)) {
    // Eco99 exposes the same channel through program pages, playlists,
    // short links, and category feeds. Keep those variants in one source so
    // episodes discovered through one URL do not create duplicate cards.
    return true;
  }
  return _isYouTubeSource(left.feedUrl) &&
      _isYouTubeSource(right.feedUrl) &&
      _mediaIdentityText(left.name).isNotEmpty &&
      _mediaIdentityText(left.name) == _mediaIdentityText(right.name) &&
      _mediaIdentityText(left.author) == _mediaIdentityText(right.author);
}

bool _isEco99Source(PodcastShow show) {
  // Source kind comes from the canonical URL, not display metadata. A
  // Spotify show can legitimately use "eco99fm" as its author and must stay
  // independent from an Eco99 web source.
  final host = Uri.tryParse(show.feedUrl)?.host.toLowerCase() ?? '';
  return host == 'eco99fm.maariv.co.il' || host == 'eco99fm.page.link';
}

PodcastShow _mergePodcastShows(PodcastShow preferred, PodcastShow duplicate) {
  final preferredSeen = preferred.lastSeenEpisodeDate;
  final duplicateSeen = duplicate.lastSeenEpisodeDate;
  final newestSeen = preferredSeen == null
      ? duplicateSeen
      : duplicateSeen == null || preferredSeen.isAfter(duplicateSeen)
      ? preferredSeen
      : duplicateSeen;
  return PodcastShow(
    feedUrl: preferred.feedUrl,
    name: preferred.name.isEmpty ? duplicate.name : preferred.name,
    author: preferred.author.isEmpty ? duplicate.author : preferred.author,
    artworkUrl: preferred.artworkUrl.isEmpty
        ? duplicate.artworkUrl
        : preferred.artworkUrl,
    sourceLabel: preferred.sourceLabel == 'Podcast'
        ? duplicate.sourceLabel
        : preferred.sourceLabel,
    lastSeenEpisodeDate: newestSeen,
    downloadedEpisodeUrls: {
      ...preferred.downloadedEpisodeUrls,
      ...duplicate.downloadedEpisodeUrls,
    },
  );
}

Feed _mergeFeeds(Feed? existing, Feed incoming) {
  if (existing == null) return incoming;
  final episodesByUrl = <String, FeedEpisode>{
    for (final episode in existing.episodes) episode.audioUrl: episode,
    for (final episode in incoming.episodes) episode.audioUrl: episode,
  };
  final episodes = episodesByUrl.values.toList()
    ..sort((left, right) {
      final leftDate = left.publishedAt;
      final rightDate = right.publishedAt;
      if (leftDate == null && rightDate == null) return 0;
      if (leftDate == null) return 1;
      if (rightDate == null) return -1;
      return rightDate.compareTo(leftDate);
    });
  return Feed(
    title: existing.title.isEmpty ? incoming.title : existing.title,
    author: existing.author.isEmpty ? incoming.author : existing.author,
    imageUrl: existing.imageUrl.isEmpty ? incoming.imageUrl : existing.imageUrl,
    episodes: episodes,
  );
}

// ---------------------------------------------------------------------------

class DriveController extends ChangeNotifier with WidgetsBindingObserver {
  DriveController({required this.saf, required this.usb, required this.system});

  final SafGateway saf;
  final UsbGateway usb;
  final SystemGateway system;

  UsbDriveInfo? drive;
  bool ejecting = false;
  bool justEjected = false;
  bool checkingAttach = false;
  int attachSignal = 0;
  int _attachGeneration = 0;
  StreamSubscription? _usbSub;
  Timer? _driveMonitor;
  bool _monitorInFlight = false;
  bool _resumed = true;
  int _failedHealthChecks = 0;

  Future<void> init() async {
    WidgetsBinding.instance.addObserver(this);
    _usbSub = usb.events.listen((attached) async {
      if (attached) {
        justEjected = false;
        attachSignal++;
        final generation = ++_attachGeneration;
        notifyListeners();
        _startDriveMonitor();
        unawaited(_settleAttachedDrive(generation));
      } else {
        _attachGeneration++;
        _failedHealthChecks = 0;
        drive = null;
        justEjected = false;
        checkingAttach = false;
        notifyListeners();
        _startDriveMonitor();
      }
    }, onError: (_) {});
    try {
      drive = await saf.restorePersistedDrive();
    } catch (_) {}
    notifyListeners();
    _startDriveMonitor();
  }

  void _startDriveMonitor() {
    if (!_resumed || _driveMonitor?.isActive == true) return;
    _driveMonitor = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_pollDrive()),
    );
    if (drive == null && !justEjected) unawaited(_pollDrive());
  }

  void _stopDriveMonitor() {
    _driveMonitor?.cancel();
    _driveMonitor = null;
  }

  Future<void> _pollDrive() async {
    if (_monitorInFlight || !_resumed) return;
    _monitorInFlight = true;
    try {
      final current = drive;
      if (current != null) {
        final stats = await saf.driveStats(current.rootUri);
        if (stats == null) {
          _failedHealthChecks++;
          if (_failedHealthChecks >= 2) {
            drive = null;
            checkingAttach = false;
            justEjected = false;
            notifyListeners();
          }
        } else {
          _failedHealthChecks = 0;
          if (stats.totalBytes != current.totalBytes ||
              stats.freeBytes != current.freeBytes ||
              stats.name != current.name) {
            drive = stats;
            notifyListeners();
          }
        }
      } else if (!justEjected) {
        final restored = await saf.restorePersistedDrive();
        if (restored != null) {
          drive = restored;
          _failedHealthChecks = 0;
          checkingAttach = false;
          justEjected = false;
          notifyListeners();
        }
      }
    } catch (_) {
      // SAF providers can briefly disappear while Android mounts a USB volume.
    } finally {
      _monitorInFlight = false;
    }
  }

  Future<void> _settleAttachedDrive(int generation) async {
    checkingAttach = true;
    notifyListeners();
    const delays = [
      Duration(milliseconds: 400),
      Duration(milliseconds: 900),
      Duration(milliseconds: 1600),
      Duration(milliseconds: 2600),
      Duration(milliseconds: 4000),
    ];
    for (final delay in delays) {
      await Future<void>.delayed(delay);
      if (generation != _attachGeneration) return;
      await _pollDrive();
      if (drive != null) return;
    }
    if (generation != _attachGeneration) return;
    checkingAttach = false;
    notifyListeners();
  }

  Future<bool> connect() async {
    try {
      final picked =
          await saf.restorePersistedDrive() ?? await saf.pickDriveRoot();
      if (picked == null) return false;
      drive = picked;
      _failedHealthChecks = 0;
      checkingAttach = false;
      justEjected = false;
      notifyListeners();
      _startDriveMonitor();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> refresh() async {
    final current = drive;
    try {
      drive = current == null
          ? await saf.restorePersistedDrive()
          : await saf.driveStats(current.rootUri) ?? current;
    } catch (_) {}
    if (drive != null) checkingAttach = false;
    notifyListeners();
    _startDriveMonitor();
  }

  Future<void> eject() async {
    ejecting = true;
    notifyListeners();
    // Keep the persisted SAF grant. Android will reuse it after reconnecting,
    // so a normal eject never forces the user through the folder picker again.
    await Future<void>.delayed(const Duration(milliseconds: 150));
    drive = null;
    _failedHealthChecks = 0;
    ejecting = false;
    justEjected = true;
    notifyListeners();
    unawaited(
      system
          .notify(
            'Safe to remove',
            'Verified transfers are complete. You can unplug the USB drive.',
          )
          .catchError((_) {}),
    );
  }

  Future<List<DriveEntry>> list(String uri) => saf.listEntries(uri);

  Future<bool> delete(String uri) async {
    final ok = await saf.deleteEntry(uri);
    if (ok) await refresh();
    return ok;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (_resumed) {
      _startDriveMonitor();
      if (drive == null && !justEjected) unawaited(_pollDrive());
    } else {
      _stopDriveMonitor();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopDriveMonitor();
    _usbSub?.cancel();
    super.dispose();
  }
}

// ---------------------------------------------------------------------------

enum TransferPhase { idle, running, finished }

class TransferController extends ChangeNotifier {
  TransferController({
    required this.saf,
    required this.media,
    required this.system,
    required this.activity,
    required this.library,
    required this.driveController,
    required this.cacheDir,
  });

  final SafGateway saf;
  final MediaGateway media;
  final SystemGateway system;
  final ActivityController activity;
  final LibraryController library;
  final DriveController driveController;
  final String cacheDir;

  TransferPhase phase = TransferPhase.idle;
  List<SyncItem> items = [];
  double overall = 0;
  SyncEngine? _engine;
  SyncResult? result;

  bool get canStart =>
      phase != TransferPhase.running &&
      driveController.drive != null &&
      library.selectedIds.isNotEmpty;

  Future<void> start(SyncOptions options) async {
    final drive = driveController.drive;
    final tracks = library.selectedTracks
        .where((t) => t.status != TrackStatus.fileMissing)
        .toList();
    if (drive == null || tracks.isEmpty || phase == TransferPhase.running) {
      return;
    }
    unawaited(system.requestNotificationPermission().catchError((_) {}));
    phase = TransferPhase.running;
    overall = 0;
    result = null;
    final engine = SyncEngine(saf: saf, media: media, cacheDir: cacheDir);
    _engine = engine;
    items = [];
    notifyListeners();

    final task = activity.start(
      AppTaskKind.sync,
      'Syncing ${tracks.length} track${tracks.length == 1 ? '' : 's'} to USB',
      onCancel: engine.cancel,
    );

    final syncResult = await engine.run(
      tracks,
      drive,
      options,
      onUpdate: () {
        if (engine == _engine) items = List.of(engine.items);
        notifyListeners();
      },
      onOverall: (value) {
        overall = value;
        activity.update(task, progress: value);
        notifyListeners();
      },
    );

    result = syncResult;
    items = syncResult.items;
    library.markOnDrive(
      syncResult.items
          .where((i) => i.state == SyncItemState.done)
          .map((i) => i.track.id),
    );
    phase = TransferPhase.finished;
    notifyListeners();
    await driveController.refresh();

    if (syncResult.cancelled) {
      activity.finish(task, state: AppTaskState.cancelled);
    } else if (syncResult.failed > 0) {
      activity.finish(
        task,
        state: AppTaskState.failed,
        error: '${syncResult.failed} track(s) failed',
      );
      unawaited(
        system
            .notify(
              'Sync finished with errors',
              '${syncResult.succeeded} copied, ${syncResult.failed} failed',
              success: false,
            )
            .catchError((_) {}),
      );
    } else {
      activity.finish(task);
      unawaited(
        system
            .notify(
              'Sync complete',
              '${syncResult.succeeded} track(s) copied to the USB drive',
            )
            .catchError((_) {}),
      );
    }
  }

  void cancel() => _engine?.cancel();

  void reset() {
    if (phase == TransferPhase.running) return;
    phase = TransferPhase.idle;
    items = [];
    overall = 0;
    result = null;
    notifyListeners();
  }

  /// Runs the SyncEngine's item list through [items] so UI can bind early.
  void bindItems(List<SyncItem> list) {
    items = list;
    notifyListeners();
  }
}

// ---------------------------------------------------------------------------

class AppServices {
  AppServices({
    required this.settings,
    required this.activity,
    required this.library,
    required this.player,
    required this.podcasts,
    required this.drive,
    required this.transfer,
    required this.media,
    required this.share,
    required this.editorDrafts,
    required this.updates,
  });

  final SettingsController settings;
  final ActivityController activity;
  final LibraryController library;
  final PlayerController player;
  final PodcastsController podcasts;
  final DriveController drive;
  final TransferController transfer;
  final MediaGateway media;
  final ShareGateway share;
  final EditorDraftStore editorDrafts;
  final UpdateController updates;

  Future<void> importLinkFromText(
    String input, {
    required void Function(String message, {required bool isError}) report,
  }) async {
    final resolved = await podcasts.resolver.resolve(input);
    switch (resolved) {
      case ResolvedAudio(:final url, :final suggestedTitle):
        unawaited(
          library.downloadAudio(url, title: suggestedTitle, onDone: report),
        );
      case ResolvedShow(
        :final feedUrl,
        :final feed,
        :final matchedEpisode,
        :final sourceLabel,
      ):
        final show = await podcasts.addShow(
          feedUrl,
          feed,
          sourceLabel: sourceLabel,
        );
        if (matchedEpisode != null) {
          report(
            'Found "${matchedEpisode.title}" — downloading. Source saved.',
            isError: false,
          );
          unawaited(
            podcasts.downloadEpisode(show, matchedEpisode, onDone: report),
          );
        } else {
          report(
            'Added "${feed.title}" to Sources — pick episodes there.',
            isError: false,
          );
        }
      case ResolvedPlaylist():
        report(
          resolved.items.length == 1
              ? 'Downloading "${resolved.items.single.title}"…'
              : 'Downloading ${resolved.items.length} items from '
                    '"${resolved.name}" one by one…',
          isError: false,
        );
        unawaited(downloadPlaylist(resolved, report: report));
    }
  }

  /// Downloads a Spotify playlist's items one after another. Each item gets
  /// its own Activity row; a failed item doesn't stop the rest. Cancelling the
  /// playlist row also cancels the item in flight.
  Future<void> downloadPlaylist(
    ResolvedPlaylist playlist, {
    required void Function(String message, {required bool isError}) report,
  }) async {
    final total = playlist.items.length;
    var cancelled = false;
    DownloadHandle? current;
    late final AppTask task;
    task = activity.start(
      AppTaskKind.download,
      total == 1 ? playlist.items.single.title : 'Playlist: ${playlist.name}',
      detail: total == 1 ? 'Finding audio…' : '0 of $total',
      onCancel: () {
        cancelled = true;
        current?.cancel();
        // The item in flight may still be resolving its stream.
        activity.update(task, detail: 'Stopping…');
      },
    );
    activity.pin(task);
    var downloaded = 0;
    final failed = <String>[];
    for (var i = 0; i < total && !cancelled; i++) {
      final item = playlist.items[i];
      activity.update(
        task,
        progress: i / total,
        detail: total == 1
            ? 'Finding audio…'
            : '${i + 1} of $total · ${item.title}',
      );
      try {
        final source = await podcasts.resolver.resolveSpotifyItem(item);
        if (cancelled) break;
        final handle = current = DownloadHandle();
        var ok = false;
        await library.downloadAudio(
          source.url,
          title: source.title,
          artist: source.artist,
          album: source.album,
          artworkUrl: source.artworkUrl,
          durationMs: source.durationMs,
          originPublishedAt: source.publishedAt,
          originLabel: 'Spotify',
          handle: handle,
          notify: false,
          onDone: (message, {required bool isError}) => ok = !isError,
        );
        current = null;
        if (ok && !handle.isCancelled) {
          downloaded++;
        } else if (!handle.isCancelled) {
          failed.add(item.title);
        }
      } catch (_) {
        failed.add(item.title);
      }
    }
    final String summary;
    if (cancelled) {
      activity.finish(task, state: AppTaskState.cancelled);
      summary = 'Stopped "${playlist.name}" after $downloaded of $total';
    } else if (downloaded == 0 && failed.isNotEmpty) {
      activity.finish(
        task,
        state: AppTaskState.failed,
        error: total == 1 ? 'No audio found' : 'Nothing downloaded',
      );
      summary = total == 1
          ? 'Could not download "${failed.single}"'
          : 'Could not download any of "${playlist.name}"';
    } else {
      activity.finish(task);
      summary = failed.isEmpty
          ? (total == 1
                ? 'Added to library: ${playlist.items.single.title}'
                : 'Downloaded all $total from "${playlist.name}"')
          : 'Downloaded $downloaded of $total from "${playlist.name}". '
                'Failed: ${failed.take(3).join(', ')}'
                '${failed.length > 3 ? ' +${failed.length - 3} more' : ''}';
    }
    final isError = !cancelled && failed.isNotEmpty;
    report(summary, isError: isError);
    unawaited(
      library.system
          .notify(
            total == 1
                ? (isError ? 'Download failed' : 'Download complete')
                : (cancelled ? 'Playlist stopped' : 'Playlist finished'),
            summary,
            success: !isError,
          )
          .catchError((_) {}),
    );
  }

  static Future<AppServices> production() async {
    final gateways = ChannelGateways();
    final dirs = await gateways.appDirs();
    final store = JsonStore(Directory('${dirs.filesDir}/state'));
    final audioDir = '${dirs.filesDir}/audio';
    await Directory(audioDir).create(recursive: true);
    final downloader = Downloader();
    final podcastResolver = PodcastResolver(downloader);

    final activity = ActivityController(gateways);
    final settings = SettingsController(store);
    final editorDrafts = EditorDraftStore(store);
    final updates = UpdateController(
      store: store,
      downloader: downloader,
      activity: activity,
      system: gateways,
      cacheDir: dirs.cacheDir,
    );
    final library = LibraryController(
      store: store,
      saf: gateways,
      media: gateways,
      system: gateways,
      activity: activity,
      downloader: downloader,
      audioDir: audioDir,
      youtube: podcastResolver.youtube,
    );
    final player = PlayerController(gateways);
    final podcasts = PodcastsController(
      store: store,
      resolver: podcastResolver,
      library: library,
    );
    final drive = DriveController(
      saf: gateways,
      usb: gateways,
      system: gateways,
    );
    final transfer = TransferController(
      saf: gateways,
      media: gateways,
      system: gateways,
      activity: activity,
      library: library,
      driveController: drive,
      cacheDir: dirs.cacheDir,
    );

    await Future.wait([
      settings.load(),
      library.load(),
      editorDrafts.load(),
      updates.init(),
    ]);
    await editorDrafts.retainTrackIds({
      for (final track in library.tracks) track.id,
    });
    await editorDrafts.pruneArtworkFiles(audioDir);
    await podcasts.load();
    await drive.init();

    return AppServices(
      settings: settings,
      activity: activity,
      library: library,
      player: player,
      podcasts: podcasts,
      drive: drive,
      transfer: transfer,
      media: gateways,
      share: gateways,
      editorDrafts: editorDrafts,
      updates: updates,
    );
  }
}

class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.services, required super.child});

  final AppServices services;

  static AppServices of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.services;

  @override
  bool updateShouldNotify(AppScope oldWidget) => services != oldWidget.services;
}
