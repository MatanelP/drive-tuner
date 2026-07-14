import 'dart:math' as math;

/// Current on-disk JSON schema for editor drafts.
const int editorProjectSchemaVersion = 1;

enum EditorChannelMode { original, monoMix, left, right }

enum EditorExportFormat { mp3, wav }

enum EditorSplitMode { singleFile, clips, markers }

class ClipEffects {
  const ClipEffects({
    this.gainDb = 0,
    this.fadeInMs = 0,
    this.fadeOutMs = 0,
    this.speed = 1,
    this.preservePitch = true,
    this.reversed = false,
    this.channelMode = EditorChannelMode.original,
    this.normalizeTargetDb,
  });

  final double gainDb;
  final int fadeInMs;
  final int fadeOutMs;
  final double speed;
  final bool preservePitch;
  final bool reversed;
  final EditorChannelMode channelMode;
  final double? normalizeTargetDb;

  ClipEffects copyWith({
    double? gainDb,
    int? fadeInMs,
    int? fadeOutMs,
    double? speed,
    bool? preservePitch,
    bool? reversed,
    EditorChannelMode? channelMode,
    Object? normalizeTargetDb = _unset,
  }) => ClipEffects(
    gainDb: gainDb ?? this.gainDb,
    fadeInMs: fadeInMs ?? this.fadeInMs,
    fadeOutMs: fadeOutMs ?? this.fadeOutMs,
    speed: speed ?? this.speed,
    preservePitch: preservePitch ?? this.preservePitch,
    reversed: reversed ?? this.reversed,
    channelMode: channelMode ?? this.channelMode,
    normalizeTargetDb: identical(normalizeTargetDb, _unset)
        ? this.normalizeTargetDb
        : normalizeTargetDb as double?,
  );

  Map<String, dynamic> toJson() => {
    'gainDb': gainDb,
    'fadeInMs': fadeInMs,
    'fadeOutMs': fadeOutMs,
    'speed': speed,
    'preservePitch': preservePitch,
    'reversed': reversed,
    'channelMode': channelMode.name,
    'normalizeTargetDb': normalizeTargetDb,
  };

  factory ClipEffects.fromJson(Map<String, dynamic> json) => ClipEffects(
    gainDb: (json['gainDb'] as num?)?.toDouble() ?? 0,
    fadeInMs: (json['fadeInMs'] as num?)?.toInt() ?? 0,
    fadeOutMs: (json['fadeOutMs'] as num?)?.toInt() ?? 0,
    speed: (json['speed'] as num?)?.toDouble() ?? 1,
    preservePitch: json['preservePitch'] as bool? ?? true,
    reversed: json['reversed'] as bool? ?? false,
    channelMode:
        EditorChannelMode.values.asNameMap()[json['channelMode']] ??
        EditorChannelMode.original,
    normalizeTargetDb: (json['normalizeTargetDb'] as num?)?.toDouble(),
  );

  @override
  bool operator ==(Object other) =>
      other is ClipEffects &&
      gainDb == other.gainDb &&
      fadeInMs == other.fadeInMs &&
      fadeOutMs == other.fadeOutMs &&
      speed == other.speed &&
      preservePitch == other.preservePitch &&
      reversed == other.reversed &&
      channelMode == other.channelMode &&
      normalizeTargetDb == other.normalizeTargetDb;

  @override
  int get hashCode => Object.hash(
    gainDb,
    fadeInMs,
    fadeOutMs,
    speed,
    preservePitch,
    reversed,
    channelMode,
    normalizeTargetDb,
  );
}

class EditorSource {
  const EditorSource({
    required this.id,
    required this.path,
    required this.durationMs,
    required this.sampleRateHz,
    required this.channels,
    this.format = 'mp3',
    this.sizeBytes = 0,
    this.fingerprint = '',
  });

  final String id;
  final String path;
  final String format;
  final int durationMs;
  final int sampleRateHz;
  final int channels;
  final int sizeBytes;
  final String fingerprint;

  EditorSource copyWith({
    String? path,
    String? format,
    int? durationMs,
    int? sampleRateHz,
    int? channels,
    int? sizeBytes,
    String? fingerprint,
  }) => EditorSource(
    id: id,
    path: path ?? this.path,
    format: format ?? this.format,
    durationMs: durationMs ?? this.durationMs,
    sampleRateHz: sampleRateHz ?? this.sampleRateHz,
    channels: channels ?? this.channels,
    sizeBytes: sizeBytes ?? this.sizeBytes,
    fingerprint: fingerprint ?? this.fingerprint,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'path': path,
    'format': format,
    'durationMs': durationMs,
    'sampleRateHz': sampleRateHz,
    'channels': channels,
    'sizeBytes': sizeBytes,
    'fingerprint': fingerprint,
  };

  factory EditorSource.fromJson(Map<String, dynamic> json) => EditorSource(
    id: json['id'] as String,
    path: json['path'] as String,
    format: json['format'] as String? ?? 'mp3',
    durationMs: (json['durationMs'] as num).toInt(),
    sampleRateHz: (json['sampleRateHz'] as num?)?.toInt() ?? 44100,
    channels: (json['channels'] as num?)?.toInt() ?? 2,
    sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
    fingerprint: json['fingerprint'] as String? ?? '',
  );
}

class TimelineClip {
  const TimelineClip({
    required this.id,
    required this.sourceId,
    required this.sourceStartMs,
    required this.sourceEndMs,
    this.effects = const ClipEffects(),
    this.renderGroupId = '',
    this.effectSourceStartMs,
    this.effectSourceEndMs,
  });

  factory TimelineClip.silence({required String id, required int durationMs}) =>
      TimelineClip(
        id: id,
        sourceId: null,
        sourceStartMs: 0,
        sourceEndMs: durationMs,
      );

  final String id;

  /// Null means generated digital silence.
  final String? sourceId;
  final int sourceStartMs;
  final int sourceEndMs;
  final ClipEffects effects;

  /// Pieces with the same non-empty id were created by a non-destructive
  /// split of one effect region. Renderers may coalesce adjacent, contiguous
  /// pieces while their effects still match so a split is acoustically inert.
  final String renderGroupId;
  final int? effectSourceStartMs;
  final int? effectSourceEndMs;

  int get effectDomainStartMs => effectSourceStartMs ?? sourceStartMs;
  int get effectDomainEndMs => effectSourceEndMs ?? sourceEndMs;

  bool get isSilence => sourceId == null;
  int get sourceDurationMs => sourceEndMs - sourceStartMs;
  int get outputDurationMs =>
      math.max(1, (sourceDurationMs / effects.speed).round());

  TimelineClip copyWith({
    String? id,
    Object? sourceId = _unset,
    int? sourceStartMs,
    int? sourceEndMs,
    ClipEffects? effects,
    String? renderGroupId,
    int? effectSourceStartMs,
    int? effectSourceEndMs,
  }) => TimelineClip(
    id: id ?? this.id,
    sourceId: identical(sourceId, _unset) ? this.sourceId : sourceId as String?,
    sourceStartMs: sourceStartMs ?? this.sourceStartMs,
    sourceEndMs: sourceEndMs ?? this.sourceEndMs,
    effects: effects ?? this.effects,
    renderGroupId: renderGroupId ?? this.renderGroupId,
    effectSourceStartMs: effectSourceStartMs ?? this.effectSourceStartMs,
    effectSourceEndMs: effectSourceEndMs ?? this.effectSourceEndMs,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'sourceId': sourceId,
    'sourceStartMs': sourceStartMs,
    'sourceEndMs': sourceEndMs,
    'effects': effects.toJson(),
    if (renderGroupId.isNotEmpty) 'renderGroupId': renderGroupId,
    if (effectSourceStartMs != null) 'effectSourceStartMs': effectSourceStartMs,
    if (effectSourceEndMs != null) 'effectSourceEndMs': effectSourceEndMs,
  };

  factory TimelineClip.fromJson(Map<String, dynamic> json) => TimelineClip(
    id: json['id'] as String,
    sourceId: json['sourceId'] as String?,
    sourceStartMs: (json['sourceStartMs'] as num).toInt(),
    sourceEndMs: (json['sourceEndMs'] as num).toInt(),
    effects: json['effects'] is Map
        ? ClipEffects.fromJson(_map(json['effects']))
        : const ClipEffects(),
    renderGroupId: json['renderGroupId'] as String? ?? '',
    effectSourceStartMs: (json['effectSourceStartMs'] as num?)?.toInt(),
    effectSourceEndMs: (json['effectSourceEndMs'] as num?)?.toInt(),
  );
}

class EditorSelection {
  const EditorSelection({required this.startMs, required this.endMs});

  final int startMs;
  final int endMs;

  int get durationMs => endMs - startMs;
  bool get isCollapsed => startMs == endMs;

  Map<String, dynamic> toJson() => {'startMs': startMs, 'endMs': endMs};

  factory EditorSelection.fromJson(Map<String, dynamic> json) =>
      EditorSelection(
        startMs: (json['startMs'] as num).toInt(),
        endMs: (json['endMs'] as num).toInt(),
      );

  @override
  bool operator ==(Object other) =>
      other is EditorSelection &&
      startMs == other.startMs &&
      endMs == other.endMs;

  @override
  int get hashCode => Object.hash(startMs, endMs);
}

class EditorMarker {
  const EditorMarker({
    required this.id,
    required this.timeMs,
    this.label = '',
    this.includeInSplitExport = true,
  });

  final String id;
  final int timeMs;
  final String label;
  final bool includeInSplitExport;

  EditorMarker copyWith({
    int? timeMs,
    String? label,
    bool? includeInSplitExport,
  }) => EditorMarker(
    id: id,
    timeMs: timeMs ?? this.timeMs,
    label: label ?? this.label,
    includeInSplitExport: includeInSplitExport ?? this.includeInSplitExport,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'timeMs': timeMs,
    'label': label,
    'includeInSplitExport': includeInSplitExport,
  };

  factory EditorMarker.fromJson(Map<String, dynamic> json) => EditorMarker(
    id: json['id'] as String,
    timeMs: (json['timeMs'] as num).toInt(),
    label: json['label'] as String? ?? '',
    includeInSplitExport: json['includeInSplitExport'] as bool? ?? true,
  );
}

class EditorMetadata {
  const EditorMetadata({
    this.title = '',
    this.artist = '',
    this.album = '',
    this.albumArtist = '',
    this.trackNumber = 0,
    this.discNumber = 0,
    this.genre = '',
    this.year = 0,
    this.comment = '',
    this.artworkPath,
    this.removeArtwork = false,
  });

  final String title;
  final String artist;
  final String album;
  final String albumArtist;
  final int trackNumber;
  final int discNumber;
  final String genre;
  final int year;
  final String comment;
  final String? artworkPath;
  final bool removeArtwork;

  EditorMetadata copyWith({
    String? title,
    String? artist,
    String? album,
    String? albumArtist,
    int? trackNumber,
    int? discNumber,
    String? genre,
    int? year,
    String? comment,
    Object? artworkPath = _unset,
    bool? removeArtwork,
  }) => EditorMetadata(
    title: title ?? this.title,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    albumArtist: albumArtist ?? this.albumArtist,
    trackNumber: trackNumber ?? this.trackNumber,
    discNumber: discNumber ?? this.discNumber,
    genre: genre ?? this.genre,
    year: year ?? this.year,
    comment: comment ?? this.comment,
    artworkPath: identical(artworkPath, _unset)
        ? this.artworkPath
        : artworkPath as String?,
    removeArtwork: removeArtwork ?? this.removeArtwork,
  );

  Map<String, dynamic> toJson() => {
    'title': title,
    'artist': artist,
    'album': album,
    'albumArtist': albumArtist,
    'trackNumber': trackNumber,
    'discNumber': discNumber,
    'genre': genre,
    'year': year,
    'comment': comment,
    'artworkPath': artworkPath,
    'removeArtwork': removeArtwork,
  };

  factory EditorMetadata.fromJson(Map<String, dynamic> json) => EditorMetadata(
    title: json['title'] as String? ?? '',
    artist: json['artist'] as String? ?? '',
    album: json['album'] as String? ?? '',
    albumArtist: json['albumArtist'] as String? ?? '',
    trackNumber: (json['trackNumber'] as num?)?.toInt() ?? 0,
    discNumber: (json['discNumber'] as num?)?.toInt() ?? 0,
    genre: json['genre'] as String? ?? '',
    year: (json['year'] as num?)?.toInt() ?? 0,
    comment: json['comment'] as String? ?? '',
    artworkPath: json['artworkPath'] as String?,
    removeArtwork: json['removeArtwork'] as bool? ?? false,
  );
}

class EditorExportSettings {
  const EditorExportSettings({
    this.format = EditorExportFormat.mp3,
    this.bitrateKbps = 320,
    this.splitMode = EditorSplitMode.singleFile,
    this.filenameTemplate = '{title}',
    this.writeId3v1 = false,
  });

  final EditorExportFormat format;
  final int bitrateKbps;
  final EditorSplitMode splitMode;
  final String filenameTemplate;
  final bool writeId3v1;

  EditorExportSettings copyWith({
    EditorExportFormat? format,
    int? bitrateKbps,
    EditorSplitMode? splitMode,
    String? filenameTemplate,
    bool? writeId3v1,
  }) => EditorExportSettings(
    format: format ?? this.format,
    bitrateKbps: bitrateKbps ?? this.bitrateKbps,
    splitMode: splitMode ?? this.splitMode,
    filenameTemplate: filenameTemplate ?? this.filenameTemplate,
    writeId3v1: writeId3v1 ?? this.writeId3v1,
  );

  Map<String, dynamic> toJson() => {
    'format': format.name,
    'bitrateKbps': bitrateKbps,
    'splitMode': splitMode.name,
    'filenameTemplate': filenameTemplate,
    'writeId3v1': writeId3v1,
  };

  factory EditorExportSettings.fromJson(Map<String, dynamic> json) =>
      EditorExportSettings(
        format:
            EditorExportFormat.values.asNameMap()[json['format']] ??
            EditorExportFormat.mp3,
        bitrateKbps: (json['bitrateKbps'] as num?)?.toInt() ?? 320,
        splitMode:
            EditorSplitMode.values.asNameMap()[json['splitMode']] ??
            EditorSplitMode.singleFile,
        filenameTemplate: json['filenameTemplate'] as String? ?? '{title}',
        writeId3v1: json['writeId3v1'] as bool? ?? false,
      );
}

class PositionedTimelineClip {
  const PositionedTimelineClip({
    required this.clip,
    required this.startMs,
    required this.endMs,
  });

  final TimelineClip clip;
  final int startMs;
  final int endMs;
}

class EditorProject {
  EditorProject({
    required this.id,
    required this.name,
    required List<EditorSource> sources,
    required List<TimelineClip> clips,
    this.metadata = const EditorMetadata(),
    List<EditorMarker> markers = const [],
    this.exportSettings = const EditorExportSettings(),
    this.schemaVersion = editorProjectSchemaVersion,
    DateTime? createdAt,
    DateTime? modifiedAt,
  }) : sources = List.unmodifiable(sources),
       clips = List.unmodifiable(clips),
       markers = List.unmodifiable(markers),
       createdAt = createdAt ?? DateTime.now().toUtc(),
       modifiedAt = modifiedAt ?? DateTime.now().toUtc();

  factory EditorProject.fromSource({
    required String id,
    required EditorSource source,
    String? name,
    String? clipId,
    EditorMetadata metadata = const EditorMetadata(),
  }) => EditorProject(
    id: id,
    name: name ?? metadata.title,
    sources: [source],
    clips: [
      TimelineClip(
        id: clipId ?? 'clip-$id',
        sourceId: source.id,
        sourceStartMs: 0,
        sourceEndMs: source.durationMs,
      ),
    ],
    metadata: metadata,
  );

  final int schemaVersion;
  final String id;
  final String name;
  final List<EditorSource> sources;
  final List<TimelineClip> clips;
  final EditorMetadata metadata;
  final List<EditorMarker> markers;
  final EditorExportSettings exportSettings;
  final DateTime createdAt;
  final DateTime modifiedAt;

  int get durationMs =>
      clips.fold(0, (sum, clip) => sum + clip.outputDurationMs);

  List<PositionedTimelineClip> get positionedClips {
    var cursor = 0;
    return clips
        .map((clip) {
          final positioned = PositionedTimelineClip(
            clip: clip,
            startMs: cursor,
            endMs: cursor + clip.outputDurationMs,
          );
          cursor = positioned.endMs;
          return positioned;
        })
        .toList(growable: false);
  }

  EditorSource? sourceById(String id) {
    for (final source in sources) {
      if (source.id == id) return source;
    }
    return null;
  }

  EditorProject copyWith({
    String? name,
    List<EditorSource>? sources,
    List<TimelineClip>? clips,
    EditorMetadata? metadata,
    List<EditorMarker>? markers,
    EditorExportSettings? exportSettings,
    DateTime? modifiedAt,
  }) => EditorProject(
    id: id,
    name: name ?? this.name,
    sources: sources ?? this.sources,
    clips: clips ?? this.clips,
    metadata: metadata ?? this.metadata,
    markers: markers ?? this.markers,
    exportSettings: exportSettings ?? this.exportSettings,
    schemaVersion: schemaVersion,
    createdAt: createdAt,
    modifiedAt: modifiedAt ?? this.modifiedAt,
  );

  void validate() {
    if (schemaVersion != editorProjectSchemaVersion) {
      throw FormatException('Unsupported editor schema $schemaVersion');
    }
    if (id.isEmpty || clips.isEmpty) {
      throw const FormatException('An editor project needs an id and audio');
    }
    final sourceIds = <String>{};
    for (final source in sources) {
      if (source.id.isEmpty ||
          !sourceIds.add(source.id) ||
          source.durationMs <= 0 ||
          source.sampleRateHz <= 0 ||
          source.channels <= 0) {
        throw const FormatException('Invalid or duplicate editor source');
      }
    }
    final clipIds = <String>{};
    for (final clip in clips) {
      final source = clip.sourceId == null ? null : sourceById(clip.sourceId!);
      if (clip.id.isEmpty ||
          !clipIds.add(clip.id) ||
          clip.sourceStartMs < 0 ||
          clip.sourceEndMs <= clip.sourceStartMs ||
          (clip.sourceId != null && source == null) ||
          (source != null && clip.sourceEndMs > source.durationMs) ||
          (!clip.isSilence &&
              (clip.effectDomainStartMs < 0 ||
                  clip.effectDomainStartMs > clip.sourceStartMs ||
                  clip.effectDomainEndMs < clip.sourceEndMs ||
                  clip.effectDomainEndMs <= clip.effectDomainStartMs ||
                  (source != null &&
                      clip.effectDomainEndMs > source.durationMs))) ||
          !clip.effects.speed.isFinite ||
          clip.effects.speed < 0.5 ||
          clip.effects.speed > 2 ||
          !clip.effects.gainDb.isFinite ||
          clip.effects.gainDb < -24 ||
          clip.effects.gainDb > 24 ||
          (clip.effects.normalizeTargetDb != null &&
              (!clip.effects.normalizeTargetDb!.isFinite ||
                  clip.effects.normalizeTargetDb! < -24 ||
                  clip.effects.normalizeTargetDb! > 0)) ||
          clip.effects.fadeInMs < 0 ||
          clip.effects.fadeOutMs < 0) {
        throw const FormatException('Invalid editor clip');
      }
    }
    final markerIds = <String>{};
    for (final marker in markers) {
      if (marker.id.isEmpty ||
          !markerIds.add(marker.id) ||
          marker.timeMs < 0 ||
          marker.timeMs > durationMs) {
        throw const FormatException('Invalid editor marker');
      }
    }
    if (metadata.trackNumber < 0 ||
        metadata.discNumber < 0 ||
        metadata.year < 0 ||
        metadata.year > 9999) {
      throw const FormatException('Invalid editor metadata');
    }
    if (exportSettings.format == EditorExportFormat.mp3 &&
        !const {128, 192, 256, 320}.contains(exportSettings.bitrateKbps)) {
      throw const FormatException('Unsupported MP3 bitrate');
    }
  }

  Map<String, dynamic> toJson() => {
    'schemaVersion': schemaVersion,
    'id': id,
    'name': name,
    'sources': sources.map((source) => source.toJson()).toList(),
    'clips': clips.map((clip) => clip.toJson()).toList(),
    'metadata': metadata.toJson(),
    'markers': markers.map((marker) => marker.toJson()).toList(),
    'exportSettings': exportSettings.toJson(),
    'createdAt': createdAt.toIso8601String(),
    'modifiedAt': modifiedAt.toIso8601String(),
  };

  factory EditorProject.fromJson(Map<String, dynamic> json) {
    final project = EditorProject(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
      id: json['id'] as String,
      name: json['name'] as String? ?? '',
      sources: _maps(
        json['sources'],
      ).map(EditorSource.fromJson).toList(growable: false),
      clips: _maps(
        json['clips'],
      ).map(TimelineClip.fromJson).toList(growable: false),
      metadata: json['metadata'] is Map
          ? EditorMetadata.fromJson(_map(json['metadata']))
          : const EditorMetadata(),
      markers: _maps(
        json['markers'],
      ).map(EditorMarker.fromJson).toList(growable: false),
      exportSettings: json['exportSettings'] is Map
          ? EditorExportSettings.fromJson(_map(json['exportSettings']))
          : const EditorExportSettings(),
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
      modifiedAt: DateTime.tryParse(json['modifiedAt'] as String? ?? ''),
    );
    project.validate();
    return project;
  }
}

const Object _unset = Object();

Map<String, dynamic> _map(Object? value) =>
    Map<String, dynamic>.from(value! as Map);

Iterable<Map<String, dynamic>> _maps(Object? value) =>
    (value as List? ?? const []).map(_map);
