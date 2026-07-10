/// App state controllers (ChangeNotifier-based, gateway-injected).
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../audio/id3.dart' as id3;
import '../audio/mp3.dart' as mp3;
import '../data/store.dart';
import '../domain/models.dart';
import '../net/downloader.dart';
import '../net/podcast_resolver.dart';
import '../net/rss.dart';
import '../net/youtube.dart';
import '../platform/gateways.dart';
import '../sync/sync_engine.dart';

String newId() =>
    '${DateTime.now().microsecondsSinceEpoch}${identityHashCode(Object())}';

// ---------------------------------------------------------------------------

class ActivityController extends ChangeNotifier {
  ActivityController(this._system);

  final SystemGateway _system;
  final List<AppTask> tasks = [];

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
    tasks.insert(0, task);
    _syncBusy();
    notifyListeners();
    return task;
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

  void select(String id) {
    selectedIds.add(id);
    notifyListeners();
  }

  void toggleSelection(String id) {
    selectedIds.contains(id) ? selectedIds.remove(id) : selectedIds.add(id);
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
      try {
        final ext = doc.name.contains('.')
            ? doc.name.split('.').last.toLowerCase()
            : 'mp3';
        final path = '$audioDir/${newId()}.$ext';
        await saf.copyDocumentToFile(doc.uri, path);
        final meta = await _safeMetadata(path);
        if (meta.durationMs <= 0) {
          await File(path).delete();
          failures++;
          continue;
        }
        await _add(
          Track(
            id: newId(),
            filePath: path,
            title: meta.title.isEmpty
                ? doc.name.replaceAll(RegExp(r'\.\w+$'), '')
                : meta.title,
            artist: meta.artist,
            album: meta.album,
            durationMs: meta.durationMs,
            sizeBytes: await File(path).length(),
            addedAt: DateTime.now(),
          ),
        );
      } catch (_) {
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
        final bytes = await File(path).readAsBytes();
        final info = mp3.inspectMp3(bytes);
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

  /// Downloads a direct audio URL into the library.
  Future<void> downloadAudio(
    String url, {
    String title = '',
    String artist = '',
    String album = '',
    String artworkUrl = '',
    int? durationMs,
    void Function(String message, {required bool isError})? onDone,
  }) async {
    unawaited(system.requestNotificationPermission().catchError((_) {}));
    final handle = DownloadHandle();
    final label = title.isEmpty ? 'Downloading audio' : title;
    final task = activity.start(
      AppTaskKind.download,
      label,
      detail: 'Starting…',
      onCancel: handle.cancel,
    );
    var ext = _extensionFor(url);
    var streamUrl = url;
    var streamTitle = title;
    var streamArtist = artist;
    var streamArtworkUrl = artworkUrl;
    var headers = const <String, String>{};
    var isYouTube = false;
    var youtubeStreams = const <YouTubeAudioStream>[];
    try {
      // `yt:VIDEOID` pseudo-URLs (YouTube episodes) are resolved to a real
      // audio stream just before downloading — stream URLs expire quickly.
      if (url.startsWith('yt:')) {
        final videoId = url.substring(3);
        final resolver = youtube;
        if (resolver == null) {
          throw DownloadFailure('YouTube support is unavailable');
        }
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
      DownloadFailure? youtubeFailure;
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
            rethrow;
          }
          youtubeFailure = e;
          activity.update(
            task,
            detail: 'Stream ${i + 1} failed (${e.message}); trying another…',
          );
        }
      }
      if (youtubeFailure != null) throw youtubeFailure;
      // YouTube audio arrives as m4a/webm; convert so the library holds a
      // real MP3 ready for any player.
      if (isYouTube && !path.endsWith('.mp3')) {
        activity.update(task, detail: 'Converting to MP3…', progress: -1);
        final mp3Path = '$audioDir/${newId()}.mp3';
        try {
          await media.transcodeToMp3(
            path,
            mp3Path,
            bitrateKbps: 192,
            onProgress: (fraction) {
              final value = fraction.clamp(0.0, 1.0);
              activity.update(
                task,
                progress: value,
                detail: 'Converting to MP3 ${(value * 100).round()}%',
              );
            },
          );
          activity.update(task, progress: 1, detail: 'Converting to MP3 100%');
          await File(path).delete();
          path = mp3Path;
        } catch (_) {
          // Keep the original file; it can still be converted during sync.
        }
      }
      final meta = await _safeMetadata(path);
      await _add(
        Track(
          id: newId(),
          filePath: path,
          title: streamTitle.isNotEmpty
              ? streamTitle
              : (meta.title.isNotEmpty ? meta.title : 'Downloaded audio'),
          artist: streamArtist.isNotEmpty ? streamArtist : meta.artist,
          album: album.isNotEmpty ? album : meta.album,
          artworkUrl: streamArtworkUrl,
          durationMs: meta.durationMs > 0 ? meta.durationMs : (durationMs ?? 0),
          sizeBytes: await File(path).length(),
          originUrl: url,
          addedAt: DateTime.now(),
        ),
      );
      activity.finish(task);
      unawaited(system.notify('Download complete', label).catchError((_) {}));
      onDone?.call('Added to library: $label', isError: false);
    } on DownloadCancelled {
      activity.finish(task, state: AppTaskState.cancelled);
      onDone?.call('Download cancelled', isError: false);
    } catch (e) {
      activity.finish(task, state: AppTaskState.failed, error: e.toString());
      unawaited(
        system
            .notify('Download failed', label, success: false)
            .catchError((_) {}),
      );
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
  }) async {
    var ok = true;
    if (track.isMp3 && File(track.filePath).existsSync()) {
      ok = await id3.writeTags(
        track.filePath,
        id3.TrackTags(
          title: title,
          artist: artist,
          album: album,
          trackNumber: trackNumber,
        ),
      );
    }
    final index = tracks.indexWhere((t) => t.id == track.id);
    if (index < 0) return false;
    tracks[index] = tracks[index].copyWith(
      title: title,
      artist: artist,
      album: album,
      trackNumber: trackNumber,
      status: TrackStatus.edited,
      sizeBytes: File(track.filePath).existsSync()
          ? File(track.filePath).lengthSync()
          : track.sizeBytes,
    );
    notifyListeners();
    await _save();
    return ok;
  }

  /// Applies a destructive trim, replacing the track's file.
  Future<String?> applyTrim(Track track, int startMs, int endMs) async {
    if (endMs - startMs < 1000) return 'Selection must be at least 1 second';
    final outPath = '$audioDir/${newId()}.mp3';
    try {
      if (track.isMp3) {
        final ok = await mp3.trimMp3File(
          track.filePath,
          outPath,
          startMs,
          endMs,
        );
        if (!ok) return 'Could not trim this file (unsupported MP3 data)';
        await id3.writeTags(
          outPath,
          id3.TrackTags(
            title: track.title,
            artist: track.artist,
            album: track.album,
            trackNumber: track.trackNumber,
          ),
        );
      } else {
        await media.transcodeToMp3(
          track.filePath,
          outPath,
          bitrateKbps: 320,
          startMs: startMs,
          endMs: endMs,
        );
      }
      final index = tracks.indexWhere((t) => t.id == track.id);
      if (index < 0) return 'Track no longer exists';
      final old = tracks[index].filePath;
      tracks[index] = tracks[index].copyWith(
        filePath: outPath,
        durationMs: endMs - startMs,
        sizeBytes: await File(outPath).length(),
        status: TrackStatus.edited,
      );
      notifyListeners();
      await _save();
      if (old != outPath) {
        try {
          await File(old).delete();
        } catch (_) {}
      }
      return null;
    } catch (e) {
      return 'Trim failed: $e';
    }
  }

  /// Splits a track at [pointsMs], producing "(Part n)" tracks.
  Future<String?> splitTrack(Track track, List<int> pointsMs) async {
    if (pointsMs.isEmpty) return 'No split points selected';
    final bounds = [0, ...pointsMs..sort(), track.durationMs];
    final created = <Track>[];
    try {
      for (var i = 0; i < bounds.length - 1; i++) {
        final start = bounds[i];
        final end = bounds[i + 1];
        if (end - start < 1000) continue;
        final outPath = '$audioDir/${newId()}.mp3';
        if (track.isMp3) {
          final ok = await mp3.trimMp3File(track.filePath, outPath, start, end);
          if (!ok) continue;
        } else {
          await media.transcodeToMp3(
            track.filePath,
            outPath,
            bitrateKbps: 320,
            startMs: start,
            endMs: end,
          );
        }
        final title = '${track.title} (Part ${created.length + 1})';
        await id3.writeTags(
          outPath,
          id3.TrackTags(
            title: title,
            artist: track.artist,
            album: track.album,
            trackNumber: created.length + 1,
          ),
        );
        created.add(
          Track(
            id: newId(),
            filePath: outPath,
            title: title,
            artist: track.artist,
            album: track.album,
            artworkUrl: track.artworkUrl,
            trackNumber: created.length + 1,
            durationMs: end - start,
            sizeBytes: await File(outPath).length(),
            originUrl: track.originUrl,
            status: TrackStatus.edited,
            addedAt: DateTime.now(),
          ),
        );
      }
      if (created.isEmpty) return 'Split produced no parts';
      final index = tracks.indexWhere((t) => t.id == track.id);
      if (index >= 0) {
        tracks.removeAt(index);
        tracks.insertAll(index, created);
        try {
          await File(track.filePath).delete();
        } catch (_) {}
      } else {
        tracks.insertAll(0, created);
      }
      selectedIds.remove(track.id);
      notifyListeners();
      await _save();
      return null;
    } catch (e) {
      return 'Split failed: $e';
    }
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

// ---------------------------------------------------------------------------

class PlayerController extends ChangeNotifier {
  PlayerController(this._player) {
    _sub = _player.states.listen((s) {
      state = s;
      notifyListeners();
    }, onError: (_) {});
  }

  final PlayerGateway _player;
  StreamSubscription? _sub;
  PlayerState state = const PlayerState();
  String? currentPath;

  bool isCurrent(Track t) => currentPath == t.filePath;

  Future<void> toggle(Track track) async {
    try {
      if (isCurrent(track)) {
        state.isPlaying ? await _player.pause() : await _player.resume();
      } else {
        currentPath = track.filePath;
        notifyListeners();
        await _player.play(track.filePath);
      }
    } catch (_) {}
  }

  Future<void> seek(int ms) async {
    try {
      await _player.seek(ms);
    } catch (_) {}
  }

  Future<void> stop() async {
    currentPath = null;
    notifyListeners();
    try {
      await _player.stop();
    } catch (_) {}
  }

  @override
  void dispose() {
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
    _reconcileDownloadedEpisodes(save: false);
    notifyListeners();
    if (repairedDuplicates) await _save();
  }

  Future<void> _save() =>
      store.write('podcasts', [for (final s in shows) s.toJson()]);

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

  Future<PodcastShow> addShow(String feedUrl, Feed feed) async {
    final candidate = PodcastShow(
      feedUrl: feedUrl,
      name: feed.title,
      author: feed.author,
      artworkUrl: feed.imageUrl,
      lastSeenEpisodeDate: feed.episodes.firstOrNull?.publishedAt,
    );
    final existingIndex = shows.indexWhere(
      (show) => _samePodcastSource(show, candidate),
    );
    if (existingIndex >= 0) {
      final existing = _mergePodcastShows(shows[existingIndex], candidate);
      shows[existingIndex] = existing;
      feeds[existing.feedUrl] = feed;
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
          _mediaIdentityText(track.artist) == showName) {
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
  return _isYouTubeSource(left.feedUrl) &&
      _isYouTubeSource(right.feedUrl) &&
      _mediaIdentityText(left.name).isNotEmpty &&
      _mediaIdentityText(left.name) == _mediaIdentityText(right.name) &&
      _mediaIdentityText(left.author) == _mediaIdentityText(right.author);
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
    lastSeenEpisodeDate: newestSeen,
    downloadedEpisodeUrls: {
      ...preferred.downloadedEpisodeUrls,
      ...duplicate.downloadedEpisodeUrls,
    },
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
      case ResolvedShow(:final feedUrl, :final feed, :final matchedEpisode):
        final show = await podcasts.addShow(feedUrl, feed);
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
    }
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

    await Future.wait([settings.load(), library.load()]);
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
