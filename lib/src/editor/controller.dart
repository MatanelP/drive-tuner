import 'dart:convert';
import 'dart:math' as math;

import 'models.dart';

typedef EditorIdFactory = String Function(String prefix);
typedef EditorAutosaveCallback = void Function(Map<String, dynamic> json);

/// Pure-Dart, non-destructive command engine for a single output timeline.
///
/// Commands replace immutable [EditorProject] snapshots. Audio bytes are never
/// changed here; platform rendering consumes the resulting source ranges and
/// effects later.
class EditorEngine {
  EditorEngine({
    required EditorProject project,
    this.historyLimit = 100,
    EditorIdFactory? idFactory,
    this.onAutosave,
    this.onChanged,
  }) : assert(historyLimit > 0),
       _project = project,
       _idFactory = idFactory ?? _defaultIdFactory {
    project.validate();
    _knownIds.addAll(project.sources.map((source) => source.id));
    _knownIds.addAll(project.clips.map((clip) => clip.id));
    _knownIds.addAll(project.markers.map((marker) => marker.id));
  }

  final int historyLimit;
  final EditorIdFactory _idFactory;
  final EditorAutosaveCallback? onAutosave;
  final void Function(EditorProject project)? onChanged;

  EditorProject _project;
  EditorSelection? _selection;
  List<TimelineClip> _clipboard = const [];
  final List<_Snapshot> _undo = [];
  final List<_Snapshot> _redo = [];
  final Set<String> _knownIds = {};
  int revision = 0;
  String? lastAction;

  EditorProject get project => _project;
  EditorSelection? get selection => _selection;
  List<TimelineClip> get clipboard => List.unmodifiable(_clipboard);
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  String encodeProject() => jsonEncode(_project.toJson());

  static EditorProject decodeProject(String encoded) => EditorProject.fromJson(
    Map<String, dynamic>.from(jsonDecode(encoded) as Map),
  );

  EditorSelection select(int startMs, int endMs) {
    final start = _clamp(math.min(startMs, endMs), 0, _project.durationMs);
    final end = _clamp(math.max(startMs, endMs), 0, _project.durationMs);
    return _selection = EditorSelection(startMs: start, endMs: end);
  }

  void clearSelection() => _selection = null;

  bool copySelection() {
    final selected = _nonEmptySelection;
    if (selected == null) return false;
    _clipboard = _clipsInside(selected, keepOriginalIds: true);
    return _clipboard.isNotEmpty;
  }

  bool cutSelection() {
    if (!copySelection()) return false;
    return deleteSelection(action: 'cut');
  }

  bool deleteSelection({String action = 'delete'}) {
    final selected = _nonEmptySelection;
    if (selected == null) return false;
    final clips = _clipsOutside(selected);
    if (clips.isEmpty) return false;
    final markers = _project.markers
        .where(
          (marker) =>
              marker.timeMs < selected.startMs ||
              marker.timeMs > selected.endMs,
        )
        .map(
          (marker) => marker.timeMs > selected.endMs
              ? marker.copyWith(timeMs: marker.timeMs - selected.durationMs)
              : marker,
        )
        .toList(growable: false);
    _commit(
      action,
      _project.copyWith(clips: clips, markers: markers),
      EditorSelection(startMs: selected.startMs, endMs: selected.startMs),
    );
    return true;
  }

  bool cropToSelection() {
    final selected = _nonEmptySelection;
    if (selected == null ||
        (selected.startMs == 0 && selected.endMs == _project.durationMs)) {
      return false;
    }
    final clips = _clipsInside(selected, keepOriginalIds: true);
    if (clips.isEmpty) return false;
    final markers = _project.markers
        .where(
          (marker) =>
              marker.timeMs >= selected.startMs &&
              marker.timeMs <= selected.endMs,
        )
        .map(
          (marker) => marker.copyWith(timeMs: marker.timeMs - selected.startMs),
        )
        .toList(growable: false);
    final duration = clips.fold(0, (sum, clip) => sum + clip.outputDurationMs);
    _commit(
      'crop',
      _project.copyWith(clips: clips, markers: markers),
      EditorSelection(startMs: 0, endMs: duration),
    );
    return true;
  }

  bool paste({int? atMs}) {
    if (_clipboard.isEmpty) return false;
    final at = _clamp(
      atMs ?? _selection?.startMs ?? _project.durationMs,
      0,
      _project.durationMs,
    );
    final copiedRenderGroups = <String, String>{};
    final inserted = _clipboard
        .map((clip) {
          if (clip.isSilence) return clip.copyWith(id: _newId('clip'));
          final lineage = clip.renderGroupId.isEmpty
              ? clip.id
              : clip.renderGroupId;
          return clip.copyWith(
            id: _newId('clip'),
            renderGroupId: copiedRenderGroups.putIfAbsent(
              lineage,
              () => _newId('render'),
            ),
          );
        })
        .toList(growable: false);
    final clips = _insertAt(at, inserted);
    final insertedDuration = inserted.fold(
      0,
      (sum, clip) => sum + clip.outputDurationMs,
    );
    final markers = _project.markers
        .map(
          (marker) => marker.timeMs >= at
              ? marker.copyWith(timeMs: marker.timeMs + insertedDuration)
              : marker,
        )
        .toList(growable: false);
    _commit(
      'paste',
      _project.copyWith(clips: clips, markers: markers),
      EditorSelection(startMs: at, endMs: at + insertedDuration),
    );
    return true;
  }

  bool duplicateSelection() {
    final selected = _nonEmptySelection;
    if (selected == null || !copySelection()) return false;
    return paste(atMs: selected.endMs);
  }

  bool split({required int atMs}) {
    if (atMs <= 0 || atMs >= _project.durationMs) return false;
    final clips = <TimelineClip>[];
    var changed = false;
    for (final positioned in _project.positionedClips) {
      if (!changed && atMs > positioned.startMs && atMs < positioned.endMs) {
        clips.add(_slice(positioned, positioned.startMs, atMs, keepId: true)!);
        clips.add(_slice(positioned, atMs, positioned.endMs, keepId: false)!);
        changed = true;
      } else {
        clips.add(positioned.clip);
      }
    }
    if (!changed) return false;
    _commit('split', _project.copyWith(clips: clips), _selection);
    return true;
  }

  bool insertSilence({required int atMs, required int durationMs}) {
    if (durationMs <= 0) return false;
    final at = _clamp(atMs, 0, _project.durationMs);
    final silence = TimelineClip.silence(
      id: _newId('silence'),
      durationMs: durationMs,
    );
    final markers = _project.markers
        .map(
          (marker) => marker.timeMs >= at
              ? marker.copyWith(timeMs: marker.timeMs + durationMs)
              : marker,
        )
        .toList(growable: false);
    _commit(
      'insertSilence',
      _project.copyWith(clips: _insertAt(at, [silence]), markers: markers),
      EditorSelection(startMs: at, endMs: at + durationMs),
    );
    return true;
  }

  bool moveClip({required String clipId, required int targetIndex}) {
    final from = _project.clips.indexWhere((clip) => clip.id == clipId);
    if (from < 0 || targetIndex < 0 || targetIndex >= _project.clips.length) {
      return false;
    }
    final clips = [..._project.clips];
    final clip = clips.removeAt(from);
    clips.insert(_clamp(targetIndex, 0, clips.length), clip);
    if (_sameOrder(clips, _project.clips)) return false;
    _commit('moveClip', _project.copyWith(clips: clips), _selection);
    return true;
  }

  /// Merges split siblings when they reference contiguous source audio and
  /// have identical processing. Different source files remain separate clips.
  bool joinAdjacent({required String firstClipId}) {
    final index = _project.clips.indexWhere((clip) => clip.id == firstClipId);
    if (index < 0 || index + 1 >= _project.clips.length) return false;
    final first = _project.clips[index];
    final second = _project.clips[index + 1];
    if (first.sourceId == null ||
        first.sourceId != second.sourceId ||
        first.effects != second.effects ||
        first.renderGroupId.isEmpty ||
        first.renderGroupId != second.renderGroupId ||
        first.effectDomainStartMs != second.effectDomainStartMs ||
        first.effectDomainEndMs != second.effectDomainEndMs) {
      return false;
    }
    final contiguous = first.effects.reversed
        ? first.sourceStartMs == second.sourceEndMs
        : first.sourceEndMs == second.sourceStartMs;
    if (!contiguous) return false;
    final merged = first.copyWith(
      sourceStartMs: math.min(first.sourceStartMs, second.sourceStartMs),
      sourceEndMs: math.max(first.sourceEndMs, second.sourceEndMs),
    );
    final clips = [..._project.clips]..replaceRange(index, index + 2, [merged]);
    _commit('join', _project.copyWith(clips: clips), _selection);
    return true;
  }

  bool applyEffects(ClipEffects effects, {EditorSelection? range}) {
    final selected = range ?? _nonEmptySelection;
    if (selected == null || selected.isCollapsed) return false;
    final bounded = EditorSelection(
      startMs: _clamp(
        math.min(selected.startMs, selected.endMs),
        0,
        _project.durationMs,
      ),
      endMs: _clamp(
        math.max(selected.startMs, selected.endMs),
        0,
        _project.durationMs,
      ),
    );
    if (bounded.isCollapsed) return false;
    final clips = <TimelineClip>[];
    var selectedDuration = 0;
    for (final positioned in _project.positionedClips) {
      if (positioned.endMs <= bounded.startMs ||
          positioned.startMs >= bounded.endMs) {
        clips.add(positioned.clip);
        continue;
      }
      final before = _slice(
        positioned,
        positioned.startMs,
        math.min(bounded.startMs, positioned.endMs),
        keepId: true,
      );
      if (before != null) clips.add(before);
      final middle = _slice(
        positioned,
        math.max(bounded.startMs, positioned.startMs),
        math.min(bounded.endMs, positioned.endMs),
        keepId: before == null,
      );
      if (middle != null) {
        final effected = middle.copyWith(
          effects: effects,
          effectSourceStartMs: middle.sourceStartMs,
          effectSourceEndMs: middle.sourceEndMs,
          renderGroupId: _newId('render'),
        );
        selectedDuration += effected.outputDurationMs;
        clips.add(effected);
      }
      final after = _slice(
        positioned,
        math.max(bounded.endMs, positioned.startMs),
        positioned.endMs,
        keepId: before == null && middle == null,
      );
      if (after != null) clips.add(after);
    }
    final markers = _remapMarkers(
      bounded,
      newRangeDurationMs: selectedDuration,
    );
    _commit(
      'effects',
      _project.copyWith(clips: clips, markers: markers),
      EditorSelection(
        startMs: bounded.startMs,
        endMs: bounded.startMs + selectedDuration,
      ),
    );
    return true;
  }

  bool setClipEffects(String clipId, ClipEffects effects) {
    final positioned = _project.positionedClips
        .where((value) => value.clip.id == clipId)
        .firstOrNull;
    if (positioned == null || positioned.clip.effects == effects) return false;
    final oldRange = EditorSelection(
      startMs: positioned.startMs,
      endMs: positioned.endMs,
    );
    final updated = positioned.clip.copyWith(
      effects: effects,
      effectSourceStartMs: positioned.clip.sourceStartMs,
      effectSourceEndMs: positioned.clip.sourceEndMs,
      renderGroupId: _newId('render'),
    );
    final clips = _project.clips
        .map((clip) => clip.id == clipId ? updated : clip)
        .toList(growable: false);
    _commit(
      'effects',
      _project.copyWith(
        clips: clips,
        markers: _remapMarkers(
          oldRange,
          newRangeDurationMs: updated.outputDurationMs,
        ),
      ),
      _selection,
    );
    return true;
  }

  String addMarker({required int timeMs, String label = '', String? id}) {
    final marker = EditorMarker(
      id: id ?? _newId('marker'),
      timeMs: _clamp(timeMs, 0, _project.durationMs),
      label: label,
    );
    final markers = [..._project.markers, marker]
      ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    _commit('addMarker', _project.copyWith(markers: markers), _selection);
    return marker.id;
  }

  bool updateMarker(
    String id, {
    int? timeMs,
    String? label,
    bool? includeInSplitExport,
  }) {
    final index = _project.markers.indexWhere((marker) => marker.id == id);
    if (index < 0) return false;
    final markers = [..._project.markers];
    markers[index] = markers[index].copyWith(
      timeMs: timeMs == null ? null : _clamp(timeMs, 0, _project.durationMs),
      label: label,
      includeInSplitExport: includeInSplitExport,
    );
    markers.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    _commit('updateMarker', _project.copyWith(markers: markers), _selection);
    return true;
  }

  bool removeMarker(String id) {
    final markers = _project.markers
        .where((marker) => marker.id != id)
        .toList();
    if (markers.length == _project.markers.length) return false;
    _commit('removeMarker', _project.copyWith(markers: markers), _selection);
    return true;
  }

  void updateMetadata(EditorMetadata metadata) =>
      _commit('metadata', _project.copyWith(metadata: metadata), _selection);

  void updateExportSettings(EditorExportSettings settings) => _commit(
    'exportSettings',
    _project.copyWith(exportSettings: settings),
    _selection,
  );

  bool undo() {
    if (_undo.isEmpty) return false;
    _redo.add(_Snapshot(_project, _selection));
    final previous = _undo.removeLast();
    _restore(previous, 'undo');
    return true;
  }

  bool redo() {
    if (_redo.isEmpty) return false;
    _undo.add(_Snapshot(_project, _selection));
    final next = _redo.removeLast();
    _restore(next, 'redo');
    return true;
  }

  EditorSelection? get _nonEmptySelection {
    final value = _selection;
    return value == null || value.isCollapsed ? null : value;
  }

  List<TimelineClip> _clipsInside(
    EditorSelection range, {
    required bool keepOriginalIds,
  }) {
    final clips = <TimelineClip>[];
    for (final positioned in _project.positionedClips) {
      final clip = _slice(
        positioned,
        math.max(range.startMs, positioned.startMs),
        math.min(range.endMs, positioned.endMs),
        keepId: keepOriginalIds,
      );
      if (clip != null) clips.add(clip);
    }
    return clips;
  }

  List<TimelineClip> _clipsOutside(EditorSelection range) {
    final clips = <TimelineClip>[];
    for (final positioned in _project.positionedClips) {
      if (positioned.endMs <= range.startMs ||
          positioned.startMs >= range.endMs) {
        clips.add(positioned.clip);
        continue;
      }
      final before = _slice(
        positioned,
        positioned.startMs,
        math.min(range.startMs, positioned.endMs),
        keepId: true,
      );
      if (before != null) clips.add(before);
      final after = _slice(
        positioned,
        math.max(range.endMs, positioned.startMs),
        positioned.endMs,
        keepId: before == null,
      );
      if (after != null) clips.add(after);
    }
    return clips;
  }

  List<TimelineClip> _insertAt(int atMs, List<TimelineClip> inserted) {
    final result = <TimelineClip>[];
    var didInsert = false;
    for (final positioned in _project.positionedClips) {
      if (!didInsert && atMs <= positioned.startMs) {
        result.addAll(inserted);
        didInsert = true;
      }
      if (!didInsert && atMs > positioned.startMs && atMs < positioned.endMs) {
        result.add(_slice(positioned, positioned.startMs, atMs, keepId: true)!);
        result.addAll(inserted);
        result.add(_slice(positioned, atMs, positioned.endMs, keepId: false)!);
        didInsert = true;
      } else {
        result.add(positioned.clip);
      }
    }
    if (!didInsert) result.addAll(inserted);
    return result;
  }

  TimelineClip? _slice(
    PositionedTimelineClip positioned,
    int startMs,
    int endMs, {
    required bool keepId,
  }) {
    final start = math.max(startMs, positioned.startMs);
    final end = math.min(endMs, positioned.endMs);
    if (end <= start) return null;
    final clip = positioned.clip;
    final localStart = start - positioned.startMs;
    final localEnd = end - positioned.startMs;
    final sourceOffsetStart = (localStart * clip.effects.speed).round();
    final sourceOffsetEnd = (localEnd * clip.effects.speed).round();
    int sourceStart;
    int sourceEnd;
    if (clip.effects.reversed) {
      sourceStart = clip.sourceEndMs - sourceOffsetEnd;
      sourceEnd = clip.sourceEndMs - sourceOffsetStart;
    } else {
      sourceStart = clip.sourceStartMs + sourceOffsetStart;
      sourceEnd = clip.sourceStartMs + sourceOffsetEnd;
    }
    sourceStart = _clamp(sourceStart, clip.sourceStartMs, clip.sourceEndMs - 1);
    sourceEnd = _clamp(sourceEnd, sourceStart + 1, clip.sourceEndMs);
    return clip.copyWith(
      id: keepId ? clip.id : _newId('clip'),
      sourceStartMs: sourceStart,
      sourceEndMs: sourceEnd,
      effectSourceStartMs: clip.effectDomainStartMs,
      effectSourceEndMs: clip.effectDomainEndMs,
      renderGroupId: clip.renderGroupId.isEmpty
          ? 'legacy-render-${clip.id}'
          : clip.renderGroupId,
    );
  }

  List<EditorMarker> _remapMarkers(
    EditorSelection oldRange, {
    required int newRangeDurationMs,
  }) {
    final delta = newRangeDurationMs - oldRange.durationMs;
    return _project.markers
        .map((marker) {
          if (marker.timeMs <= oldRange.startMs) return marker;
          if (marker.timeMs >= oldRange.endMs) {
            return marker.copyWith(timeMs: marker.timeMs + delta);
          }
          final fraction =
              (marker.timeMs - oldRange.startMs) / oldRange.durationMs;
          return marker.copyWith(
            timeMs: oldRange.startMs + (fraction * newRangeDurationMs).round(),
          );
        })
        .toList(growable: false);
  }

  void _commit(
    String action,
    EditorProject next,
    EditorSelection? nextSelection,
  ) {
    final timestamped = next.copyWith(modifiedAt: DateTime.now().toUtc());
    timestamped.validate();
    _undo.add(_Snapshot(_project, _selection));
    if (_undo.length > historyLimit) _undo.removeAt(0);
    _redo.clear();
    _project = timestamped;
    _selection = nextSelection;
    revision++;
    lastAction = action;
    _notify();
  }

  void _restore(_Snapshot snapshot, String action) {
    _project = snapshot.project;
    _selection = snapshot.selection;
    revision++;
    lastAction = action;
    _notify();
  }

  void _notify() {
    onChanged?.call(_project);
    onAutosave?.call(_project.toJson());
  }

  String _newId(String prefix) {
    for (var attempt = 0; attempt < 100; attempt++) {
      final candidate = _idFactory(prefix);
      if (candidate.isNotEmpty && _knownIds.add(candidate)) return candidate;
    }
    var suffix = _knownIds.length;
    while (!_knownIds.add('${prefix}_$suffix')) {
      suffix++;
    }
    return '${prefix}_$suffix';
  }
}

typedef EditorController = EditorEngine;

class _Snapshot {
  const _Snapshot(this.project, this.selection);

  final EditorProject project;
  final EditorSelection? selection;
}

int _idCounter = 0;

String _defaultIdFactory(String prefix) =>
    '${prefix}_${DateTime.now().microsecondsSinceEpoch}_${_idCounter++}';

int _clamp(int value, int lower, int upper) =>
    math.min(upper, math.max(lower, value));

bool _sameOrder(List<TimelineClip> a, List<TimelineClip> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].id != b[i].id) return false;
  }
  return true;
}

extension<T> on Iterable<T> {
  T? get firstOrNull {
    final iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}
