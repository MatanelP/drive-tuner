/// Domain models with JSON codecs.
library;

enum TrackStatus { fresh, edited, onDrive, fileMissing }

class Track {
  const Track({
    required this.id,
    required this.filePath,
    required this.title,
    this.artist = '',
    this.album = '',
    this.albumArtist = '',
    this.artworkUrl = '',
    this.artworkPath = '',
    this.trackNumber = 0,
    this.discNumber = 0,
    this.genre = '',
    this.year = 0,
    this.comment = '',
    this.durationMs = 0,
    this.sizeBytes = 0,
    this.originUrl,
    this.originLabel = '',
    this.originPublishedAt,
    this.status = TrackStatus.fresh,
    this.addedAt,
  });

  final String id;
  final String filePath;
  final String title;
  final String artist;
  final String album;
  final String albumArtist;
  final String artworkUrl;
  final String artworkPath;
  final int trackNumber;
  final int discNumber;
  final String genre;
  final int year;
  final String comment;
  final int durationMs;
  final int sizeBytes;
  final String? originUrl;
  final String originLabel;
  final DateTime? originPublishedAt;
  final TrackStatus status;
  final DateTime? addedAt;

  bool get isMp3 => filePath.toLowerCase().endsWith('.mp3');

  Track copyWith({
    String? filePath,
    String? title,
    String? artist,
    String? album,
    String? albumArtist,
    String? artworkUrl,
    String? artworkPath,
    int? trackNumber,
    int? discNumber,
    String? genre,
    int? year,
    String? comment,
    int? durationMs,
    int? sizeBytes,
    String? originLabel,
    TrackStatus? status,
  }) => Track(
    id: id,
    filePath: filePath ?? this.filePath,
    title: title ?? this.title,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    albumArtist: albumArtist ?? this.albumArtist,
    artworkUrl: artworkUrl ?? this.artworkUrl,
    artworkPath: artworkPath ?? this.artworkPath,
    trackNumber: trackNumber ?? this.trackNumber,
    discNumber: discNumber ?? this.discNumber,
    genre: genre ?? this.genre,
    year: year ?? this.year,
    comment: comment ?? this.comment,
    durationMs: durationMs ?? this.durationMs,
    sizeBytes: sizeBytes ?? this.sizeBytes,
    originUrl: originUrl,
    originLabel: originLabel ?? this.originLabel,
    originPublishedAt: originPublishedAt,
    status: status ?? this.status,
    addedAt: addedAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'filePath': filePath,
    'title': title,
    'artist': artist,
    'album': album,
    'albumArtist': albumArtist,
    'artworkUrl': artworkUrl,
    'artworkPath': artworkPath,
    'trackNumber': trackNumber,
    'discNumber': discNumber,
    'genre': genre,
    'year': year,
    'comment': comment,
    'durationMs': durationMs,
    'sizeBytes': sizeBytes,
    'originUrl': originUrl,
    'originLabel': originLabel,
    'originPublishedAt': originPublishedAt?.toIso8601String(),
    'status': status.name,
    'addedAt': addedAt?.toIso8601String(),
  };

  static Track fromJson(Map<String, dynamic> json) => Track(
    id: json['id'] as String,
    filePath: json['filePath'] as String,
    title: (json['title'] as String?) ?? '',
    artist: (json['artist'] as String?) ?? '',
    album: (json['album'] as String?) ?? '',
    albumArtist: (json['albumArtist'] as String?) ?? '',
    artworkUrl: (json['artworkUrl'] as String?) ?? '',
    artworkPath: (json['artworkPath'] as String?) ?? '',
    trackNumber: (json['trackNumber'] as num?)?.toInt() ?? 0,
    discNumber: (json['discNumber'] as num?)?.toInt() ?? 0,
    genre: (json['genre'] as String?) ?? '',
    year: (json['year'] as num?)?.toInt() ?? 0,
    comment: (json['comment'] as String?) ?? '',
    durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
    sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
    originUrl: json['originUrl'] as String?,
    originLabel: (json['originLabel'] as String?) ?? '',
    originPublishedAt: DateTime.tryParse(
      (json['originPublishedAt'] as String?) ?? '',
    ),
    status: TrackStatus.values.asNameMap()[json['status']] ?? TrackStatus.fresh,
    addedAt: DateTime.tryParse((json['addedAt'] as String?) ?? ''),
  );
}

class PodcastShow {
  const PodcastShow({
    required this.feedUrl,
    required this.name,
    this.author = '',
    this.artworkUrl = '',
    this.sourceLabel = 'Podcast',
    this.lastSeenEpisodeDate,
    this.downloadedEpisodeUrls = const {},
  });

  final String feedUrl;
  final String name;
  final String author;
  final String artworkUrl;
  final String sourceLabel;
  final DateTime? lastSeenEpisodeDate;
  final Set<String> downloadedEpisodeUrls;

  PodcastShow copyWith({
    String? feedUrl,
    String? name,
    String? author,
    String? artworkUrl,
    String? sourceLabel,
    DateTime? lastSeenEpisodeDate,
    Set<String>? downloadedEpisodeUrls,
  }) => PodcastShow(
    feedUrl: feedUrl ?? this.feedUrl,
    name: name ?? this.name,
    author: author ?? this.author,
    artworkUrl: artworkUrl ?? this.artworkUrl,
    sourceLabel: sourceLabel ?? this.sourceLabel,
    lastSeenEpisodeDate: lastSeenEpisodeDate ?? this.lastSeenEpisodeDate,
    downloadedEpisodeUrls: downloadedEpisodeUrls ?? this.downloadedEpisodeUrls,
  );

  Map<String, dynamic> toJson() => {
    'feedUrl': feedUrl,
    'name': name,
    'author': author,
    'artworkUrl': artworkUrl,
    'sourceLabel': sourceLabel,
    'lastSeenEpisodeDate': lastSeenEpisodeDate?.toIso8601String(),
    'downloadedEpisodeUrls': downloadedEpisodeUrls.toList(),
  };

  static PodcastShow fromJson(Map<String, dynamic> json) => PodcastShow(
    feedUrl: json['feedUrl'] as String,
    name: (json['name'] as String?) ?? '',
    author: (json['author'] as String?) ?? '',
    artworkUrl: (json['artworkUrl'] as String?) ?? '',
    sourceLabel: (json['sourceLabel'] as String?) ?? 'Podcast',
    lastSeenEpisodeDate: DateTime.tryParse(
      (json['lastSeenEpisodeDate'] as String?) ?? '',
    ),
    downloadedEpisodeUrls:
        ((json['downloadedEpisodeUrls'] as List?) ?? const [])
            .cast<String>()
            .toSet(),
  );
}

class UsbDriveInfo {
  const UsbDriveInfo({
    required this.rootUri,
    required this.name,
    required this.totalBytes,
    required this.freeBytes,
  });

  final String rootUri;
  final String name;
  final int totalBytes;
  final int freeBytes;

  int get usedBytes => totalBytes - freeBytes;
  double get usedFraction =>
      totalBytes <= 0 ? 0 : (usedBytes / totalBytes).clamp(0.0, 1.0);
}

class DriveEntry {
  const DriveEntry({
    required this.uri,
    required this.name,
    required this.isDirectory,
    this.sizeBytes = 0,
    this.lastModified,
  });

  final String uri;
  final String name;
  final bool isDirectory;
  final int sizeBytes;
  final DateTime? lastModified;
}

enum AppTaskKind { download, sync, import, edit, update }

enum AppTaskState { running, done, failed, cancelled }

/// A unit of visible background work (drives the Activity center UI).
class AppTask {
  AppTask({
    required this.id,
    required this.kind,
    required this.label,
    this.detail = '',
    this.progress = -1,
    this.state = AppTaskState.running,
    this.error,
    void Function()? onCancel,
  }) : cancel = onCancel;

  final String id;
  final AppTaskKind kind;
  final String label;
  String detail;

  /// 0..1, or -1 for indeterminate.
  double progress;
  AppTaskState state;
  String? error;
  final void Function()? cancel;
}

enum ThemeModeSetting { system, light, dark }

class AppSettings {
  const AppSettings({
    this.themeMode = ThemeModeSetting.system,
    this.convertToMp3 = false,
    this.bitrateKbps = 192,
    this.showAdvancedEditorTools = false,
  });

  final ThemeModeSetting themeMode;
  final bool convertToMp3;
  final int bitrateKbps;
  final bool showAdvancedEditorTools;

  AppSettings copyWith({
    ThemeModeSetting? themeMode,
    bool? convertToMp3,
    int? bitrateKbps,
    bool? showAdvancedEditorTools,
  }) => AppSettings(
    themeMode: themeMode ?? this.themeMode,
    convertToMp3: convertToMp3 ?? this.convertToMp3,
    bitrateKbps: bitrateKbps ?? this.bitrateKbps,
    showAdvancedEditorTools:
        showAdvancedEditorTools ?? this.showAdvancedEditorTools,
  );

  Map<String, dynamic> toJson() => {
    'themeMode': themeMode.name,
    'convertToMp3': convertToMp3,
    'bitrateKbps': bitrateKbps,
    'showAdvancedEditorTools': showAdvancedEditorTools,
  };

  static AppSettings fromJson(Map<String, dynamic> json) => AppSettings(
    themeMode:
        ThemeModeSetting.values.asNameMap()[json['themeMode']] ??
        ThemeModeSetting.system,
    // Legacy fields remain readable so existing settings files migrate
    // without failure. Conversion is now an explicit per-sync choice.
    convertToMp3: false,
    bitrateKbps: 192,
    showAdvancedEditorTools:
        (json['showAdvancedEditorTools'] as bool?) ?? false,
  );
}
