/// Persistent, versioned storage for non-destructive editor drafts.
library;

import 'dart:io';

import '../data/store.dart';
import 'models.dart';

class EditorDraftStore {
  EditorDraftStore(this._store);

  static const storageKey = 'editor_projects';
  static const waveformStorageKey = 'editor_waveforms';

  final JsonStore _store;
  final Map<String, Map<String, dynamic>> _drafts = {};
  final Map<String, Map<String, dynamic>> _waveforms = {};
  bool _loaded = false;

  bool get isLoaded => _loaded;

  Future<void> load() async {
    final raw = await _store.read(storageKey);
    final rawWaveforms = await _store.read(waveformStorageKey);
    _drafts.clear();
    if (raw is Map) {
      for (final entry in raw.entries) {
        if (entry.key is! String || entry.value is! Map) continue;
        _drafts[entry.key as String] = Map<String, dynamic>.from(
          entry.value as Map,
        );
      }
    }
    _waveforms.clear();
    if (rawWaveforms is Map) {
      for (final entry in rawWaveforms.entries) {
        if (entry.key is! String || entry.value is! Map) continue;
        _waveforms[entry.key as String] = Map<String, dynamic>.from(
          entry.value as Map,
        );
      }
    }
    _loaded = true;
  }

  Map<String, dynamic>? readRaw(String trackId) {
    final value = _drafts[trackId];
    return value == null ? null : _deepCopy(value);
  }

  EditorProject? readProject(String trackId) {
    final raw = readRaw(trackId);
    if (raw == null) return null;
    try {
      return EditorProject.fromJson(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveRaw(String trackId, Map<String, dynamic> project) async {
    if (!_loaded) await load();
    _drafts[trackId] = _deepCopy(project);
    await _flush();
  }

  Future<void> saveProject(String trackId, EditorProject project) {
    project.validate();
    return saveRaw(trackId, project.toJson());
  }

  Future<void> delete(String trackId) async {
    if (!_loaded) await load();
    final removedDraft = _drafts.remove(trackId) != null;
    final removedWaveform = _waveforms.remove(trackId) != null;
    if (removedDraft) await _flush();
    if (removedWaveform) await _flushWaveforms();
  }

  List<double>? readWaveform(
    String trackId, {
    required String fingerprint,
    required int bucketMs,
  }) {
    final cached = _waveforms[trackId];
    if (cached == null ||
        cached['fingerprint'] != fingerprint ||
        cached['bucketMs'] != bucketMs ||
        cached['values'] is! List) {
      return null;
    }
    return [
      for (final value in cached['values'] as List)
        if (value is num) value.toDouble(),
    ];
  }

  Future<void> saveWaveform(
    String trackId, {
    required String fingerprint,
    required int bucketMs,
    required List<double> values,
  }) async {
    if (!_loaded) await load();
    _waveforms[trackId] = {
      'fingerprint': fingerprint,
      'bucketMs': bucketMs,
      'values': List<double>.of(values),
    };
    await _flushWaveforms();
  }

  Future<void> retainTrackIds(Set<String> trackIds) async {
    if (!_loaded) await load();
    final before = _drafts.length;
    final waveformsBefore = _waveforms.length;
    _drafts.removeWhere((id, _) => !trackIds.contains(id));
    _waveforms.removeWhere((id, _) => !trackIds.contains(id));
    if (_drafts.length != before) await _flush();
    if (_waveforms.length != waveformsBefore) await _flushWaveforms();
  }

  /// Removes editor-imported artwork that no persisted draft can reach.
  ///
  /// Undo/redo may reference older artwork while an editor is open, so this is
  /// intentionally a startup/maintenance operation rather than part of every
  /// autosave. Only DriveTuner's dedicated `editor_art_` files are eligible.
  Future<void> pruneArtworkFiles(String audioDirectoryPath) async {
    if (!_loaded) await load();
    final referenced = <String>{};
    for (final draft in _drafts.values) {
      final metadata = draft['metadata'];
      if (metadata is! Map) continue;
      final path = metadata['artworkPath'];
      if (path is String && path.isNotEmpty) referenced.add(path);
    }
    final directory = Directory(audioDirectoryPath);
    if (!await directory.exists()) return;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!name.startsWith('editor_art_') || referenced.contains(entity.path)) {
        continue;
      }
      try {
        await entity.delete();
      } catch (_) {
        // A concurrent metadata import may still hold the file. A later
        // maintenance pass can retry without blocking application startup.
      }
    }
  }

  Future<void> _flush() => _store.write(storageKey, {
    for (final entry in _drafts.entries) entry.key: entry.value,
  });

  Future<void> _flushWaveforms() => _store.write(waveformStorageKey, {
    for (final entry in _waveforms.entries) entry.key: entry.value,
  });
}

Map<String, dynamic> _deepCopy(Map<String, dynamic> source) => {
  for (final entry in source.entries) entry.key: _copyValue(entry.value),
};

Object? _copyValue(Object? value) => switch (value) {
  Map value => <String, dynamic>{
    for (final entry in value.entries)
      if (entry.key is String) entry.key as String: _copyValue(entry.value),
  },
  List value => [for (final item in value) _copyValue(item)],
  _ => value,
};
