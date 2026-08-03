import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../audio/id3.dart' as id3;
import '../audio/mp3.dart' as mp3;
import '../controllers/controllers.dart';
import '../core/formats.dart';
import '../domain/models.dart';
import '../editor/models.dart' as editor;
import '../platform/gateways.dart' show PlayerClipRange;
import '../theme/theme.dart';
import 'editor_waveform.dart';
import 'widgets.dart';

/// Full-screen, non-destructive editor workspace for a single output track.
///
/// Waveform extraction, edited preview rendering, and export use the injected
/// app gateways. Timeline mutations are represented as an edit recipe; the
/// original [Track.filePath] is never modified by this screen.
class AudioEditorScreen extends StatefulWidget {
  const AudioEditorScreen({super.key, required this.trackId});

  final String trackId;

  @override
  State<AudioEditorScreen> createState() => _AudioEditorScreenState();
}

enum _SelectionPreviewStatus { stopped, playing, paused }

class _AudioEditorScreenState extends State<AudioEditorScreen> {
  static int _previewSessionSequence = 0;

  final int _previewSessionId = _previewSessionSequence++;
  AppServices? _services;
  Track? _track;
  bool _initialized = false;
  bool _waveformRequested = false;
  bool _waveformLoading = false;
  bool _waveformFailed = false;
  double _waveformProgress = 0;
  List<double> _envelope = const [];
  List<double> _displayEnvelope = const [];
  Completer<void>? _analysisCancel;
  int _waveformRequest = 0;

  double _viewportStartMs = 0;
  double _viewportEndMs = 1;
  double _selectionStartMs = 0;
  double _selectionEndMs = 1;
  int _cursorMs = 0;
  bool _loopSelection = false;
  bool _snapEnabled = true;

  _EditorRecipe? _recipe;
  final List<_EditorRecipe> _undo = [];
  final List<_EditorRecipe> _redo = [];
  List<_TimelineClip>? _clipboardClips;
  bool _exporting = false;
  bool _preparingPreview = false;
  bool _playbackRequestInFlight = false;
  int _audioRevision = 0;
  int? _previewRevision;
  String? _previewPath;
  Completer<void>? _previewCancel;
  int _previewDurationMs = 1;
  RenderedAudioArtifact? _previewArtifact;
  double _previewProgress = 0;
  String? _previewStage;
  int? _activePlaybackRevision;
  String? _activePlaybackPath;
  int? _activeRangeStartMs;
  int? _activeRangeEndMs;

  int get _durationMs =>
      math.max(1, _recipe?.durationMs ?? _track?.durationMs ?? 1);
  _EditorRecipe get _currentRecipe => _recipe!;
  // Waveform analysis and export are background activities. Neither blocks
  // timeline mutations, navigation, or the transport controls.
  bool get _workspaceBlocked => false;
  String get _structuralPlaybackId =>
      'editor-project:${_track!.id}:$_audioRevision';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final services = AppScope.of(context);
    _services = services;
    for (final candidate in services.library.tracks) {
      if (candidate.id == widget.trackId) {
        _track = candidate;
        break;
      }
    }
    final track = _track;
    if (track == null) return;
    _recipe = _EditorRecipe.initial(track);
    final saved = services.editorDrafts.readProject(track.id);
    if (saved != null &&
        saved.sources.any((source) => source.path == track.filePath)) {
      try {
        _recipe = _EditorRecipe.fromProject(saved);
      } catch (_) {
        // Ignore an incompatible draft and start from the protected source.
      }
    }
    final duration = math.max(1, _currentRecipe.durationMs).toDouble();
    _viewportEndMs = duration;
    _selectionEndMs = duration;
  }

  @override
  void dispose() {
    final ownsPlayback = _isEditorAudioCurrent;
    final cancel = _analysisCancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
    final previewCancel = _previewCancel;
    if (previewCancel != null && !previewCancel.isCompleted) {
      previewCancel.complete();
    }
    final path = _previewPath;
    unawaited(_stopPlaybackThenDeletePreview(ownsPlayback, path));
    super.dispose();
  }

  Future<void> _stopPlaybackThenDeletePreview(
    bool ownsPlayback,
    String? previewPath,
  ) async {
    if (ownsPlayback) await _services!.player.stop();
    if (previewPath != null) await _deletePreviewFile(previewPath);
  }

  Future<void> _loadWaveform() async {
    if (_waveformLoading || _envelope.isNotEmpty) return;
    final services = _services!;
    final track = _track!;
    final request = ++_waveformRequest;
    setState(() {
      _waveformRequested = true;
      _waveformLoading = true;
      _waveformFailed = false;
      _waveformProgress = 0;
    });
    final bucketMs = track.durationMs > 60 * 60 * 1000 ? 50 : 20;
    final fingerprint =
        '${track.filePath}|${track.sizeBytes}|${track.durationMs}';
    final cached = services.editorDrafts.readWaveform(
      track.id,
      fingerprint: fingerprint,
      bucketMs: bucketMs,
    );
    if (cached != null && cached.isNotEmpty) {
      if (!mounted || request != _waveformRequest) return;
      setState(() {
        _envelope = cached;
        _displayEnvelope = _composeEnvelope(cached, _currentRecipe, track);
        _waveformLoading = false;
        _waveformFailed = false;
        _waveformProgress = 1;
      });
      return;
    }
    final cancel = Completer<void>();
    _analysisCancel = cancel;
    try {
      final values = await services.media.envelope(
        track.filePath,
        bucketMs,
        cancelSignal: cancel.future,
        onProgress: (value) {
          if (!mounted || request != _waveformRequest) return;
          setState(() {
            _waveformProgress = value.clamp(0.0, 0.98).toDouble();
          });
        },
      );
      if (!mounted || request != _waveformRequest) return;
      setState(() {
        _envelope = values;
        _displayEnvelope = _composeEnvelope(values, _currentRecipe, track);
        _waveformLoading = false;
        _waveformFailed = values.isEmpty;
        _waveformProgress = values.isEmpty ? 0 : 1;
      });
      if (values.isNotEmpty) {
        unawaited(
          services.editorDrafts.saveWaveform(
            track.id,
            fingerprint: fingerprint,
            bucketMs: bucketMs,
            values: values,
          ),
        );
      }
    } catch (_) {
      if (!mounted || cancel.isCompleted || request != _waveformRequest) {
        return;
      }
      setState(() {
        _waveformLoading = false;
        _waveformFailed = true;
      });
    } finally {
      if (request == _waveformRequest) _analysisCancel = null;
    }
  }

  void _cancelWaveform() {
    final cancel = _analysisCancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
    _waveformRequest++;
    setState(() {
      _waveformRequested = false;
      _waveformLoading = false;
      _waveformFailed = false;
      _waveformProgress = 0;
    });
  }

  bool get _isEditorAudioCurrent {
    final current = _services?.player.currentPath;
    return current != null &&
        (current == _track?.filePath ||
            current == _previewPath ||
            current == _activePlaybackPath);
  }

  _SelectionPreviewStatus get _selectionPreviewStatus {
    final services = _services;
    final track = _track;
    if (services == null || track == null) {
      return _SelectionPreviewStatus.stopped;
    }
    final player = services.player;
    final currentPath = player.currentPath;
    if (currentPath == null ||
        currentPath != _activePlaybackPath ||
        _activePlaybackRevision != _audioRevision) {
      return _SelectionPreviewStatus.stopped;
    }

    final selectionStart = _selectionStartMs.round();
    final selectionEnd = _selectionEndMs.round();
    if (_activeRangeStartMs != selectionStart ||
        _activeRangeEndMs != selectionEnd) {
      return _SelectionPreviewStatus.stopped;
    }
    if (currentPath == _previewPath && _previewRevision == _audioRevision) {
      // A rendered preview represents the entire current project. Playback is
      // bounded independently by the absolute selection range.
    } else if (currentPath == track.filePath &&
        _currentRecipe.isSourceEquivalent(track)) {
      // Source-equivalent projects can always use the protected original,
      // including partial selections.
    } else if (currentPath == _structuralPlaybackId &&
        _neutralSourceRanges(track, _currentRecipe.clips) != null) {
      // Neutral structural edits play as a native virtual timeline without
      // creating an intermediate file.
    } else {
      return _SelectionPreviewStatus.stopped;
    }

    final state = player.state;
    if (state.trackPath != currentPath) {
      return _SelectionPreviewStatus.stopped;
    }
    if (state.isPlaying) return _SelectionPreviewStatus.playing;
    final completed =
        selectionEnd > selectionStart && state.positionMs >= selectionEnd - 20;
    return completed
        ? _SelectionPreviewStatus.stopped
        : _SelectionPreviewStatus.paused;
  }

  Track get _activePlaybackTrack {
    final track = _track!;
    final path = _services?.player.currentPath;
    if (path != null && path != track.filePath) {
      return track.copyWith(
        filePath: path,
        durationMs: path == _previewPath ? _previewDurationMs : _durationMs,
        sizeBytes: 0,
      );
    }
    return track;
  }

  int get _playheadMs {
    final services = _services;
    if (services != null && _isEditorAudioCurrent) {
      var position = services.player.state.positionMs.clamp(0, _durationMs);
      final activeStart = _activeRangeStartMs;
      final activeEnd = _activeRangeEndMs;
      if (services.player.currentPath == _activePlaybackPath &&
          activeStart != null &&
          activeEnd != null) {
        position = position.clamp(activeStart, activeEnd);
      }
      return position;
    }
    return _cursorMs.clamp(0, _durationMs);
  }

  Future<void> _seek(int milliseconds) async {
    if (_workspaceBlocked) return;
    final selectionStart = _selectionStartMs.round();
    final selectionEnd = _selectionEndMs.round();
    final raw = milliseconds.clamp(selectionStart, selectionEnd);
    final snapped = _snapEnabled ? _snappedTime(raw) : raw;
    final value = snapped.clamp(selectionStart, selectionEnd);
    setState(() => _cursorMs = value);
    final services = _services!;
    if (_isEditorAudioCurrent) {
      await services.player.seek(value);
    }
  }

  Future<void> _togglePlayback({bool selectionOnly = true}) async {
    if (_workspaceBlocked || _preparingPreview || _playbackRequestInFlight) {
      return;
    }
    _playbackRequestInFlight = true;
    try {
      final services = _services!;
      final player = services.player;
      final status = _selectionPreviewStatus;
      if (selectionOnly && status != _SelectionPreviewStatus.stopped) {
        await player.toggle(_activePlaybackTrack);
        return;
      }
      final source = _track!;
      final structuralRanges = _currentRecipe.isSourceEquivalent(source)
          ? null
          : _neutralSourceRanges(source, _currentRecipe.clips);
      if (structuralRanges != null) {
        final start = selectionOnly
            ? _selectionStartMs.round()
            : _cursorMs.clamp(0, _durationMs);
        final end = selectionOnly ? _selectionEndMs.round() : _durationMs;
        final playbackId = _structuralPlaybackId;
        _activePlaybackRevision = _audioRevision;
        _activePlaybackPath = playbackId;
        _activeRangeStartMs = start;
        _activeRangeEndMs = end;
        await player.playClipSequence(
          sourcePath: source.filePath,
          playbackId: playbackId,
          clips: [
            for (final range in structuralRanges)
              PlayerClipRange(
                sourceStartMs: range.startMs,
                sourceEndMs: range.endMs,
              ),
          ],
          startMs: start,
          endMs: selectionOnly ? end : null,
          loop: selectionOnly && _loopSelection,
        );
        return;
      }
      final playbackRevision = _audioRevision;
      final track = await _preparePlaybackTrack(selectionOnly: selectionOnly);
      if (track == null || !mounted || playbackRevision != _audioRevision) {
        return;
      }
      final start = selectionOnly
          ? _selectionStartMs.round()
          : _cursorMs.clamp(0, _durationMs);
      final end = selectionOnly ? _selectionEndMs.round() : _durationMs;
      _activePlaybackRevision = _audioRevision;
      _activePlaybackPath = track.filePath;
      _activeRangeStartMs = start;
      _activeRangeEndMs = end;
      if (selectionOnly) {
        await player.play(
          track,
          startMs: start,
          endMs: end,
          loop: _loopSelection,
        );
      } else {
        await player.play(track, startMs: start);
      }
    } finally {
      _playbackRequestInFlight = false;
    }
  }

  Future<Track?> _preparePlaybackTrack({required bool selectionOnly}) async {
    if (_exporting) return null;
    final source = _track!;
    if (_currentRecipe.isSourceEquivalent(source)) {
      _previewDurationMs = _durationMs;
      return source;
    }
    final cachedRevision = _previewRevision;
    final cachedPath = _previewPath;
    if (cachedRevision == _audioRevision && cachedPath != null) {
      final file = File(cachedPath);
      final stat = await file.stat();
      final length = stat.type == FileSystemEntityType.file ? stat.size : 0;
      final artifact = _previewArtifact;
      final liveSourceFingerprint = artifact == null
          ? null
          : await audioSourceFingerprint(source);
      final cacheStillCurrent =
          mounted &&
          _audioRevision == cachedRevision &&
          _previewRevision == cachedRevision &&
          _previewPath == cachedPath;
      if (!cacheStillCurrent) return null;
      if (length > 0 &&
          artifact != null &&
          artifact.path == cachedPath &&
          artifact.sizeBytes == length &&
          artifact.modifiedAtMicros == stat.modified.microsecondsSinceEpoch &&
          artifact.changedAtMicros == stat.changed.microsecondsSinceEpoch &&
          artifact.sourceFingerprint == liveSourceFingerprint) {
        return source.copyWith(
          filePath: file.path,
          durationMs: _previewDurationMs,
          sizeBytes: length,
        );
      }
      _previewPath = null;
      _previewRevision = null;
      _previewArtifact = null;
      if (length > 0) await _deletePreviewFile(cachedPath);
    }

    final revision = _audioRevision;
    final cancel = Completer<void>();
    _previewCancel = cancel;
    bool requestIsStale() =>
        !mounted ||
        cancel.isCompleted ||
        revision != _audioRevision ||
        !identical(_previewCancel, cancel);
    final safeId = source.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final path =
        '${_services!.transfer.cacheDir}/editor_preview_'
        '${safeId}_${_previewSessionId}_$revision.mp3';
    final previewClips = List<_TimelineClip>.of(_currentRecipe.clips);
    final previewMaps = _renderMaps(
      previewClips,
      source.filePath,
      compactLocalDomains: true,
    );
    final previewDuration = math.max(1, _timelineDuration(previewClips));
    final previewBitrateKbps = await _services!.library.automaticMp3Bitrate(
      source,
    );
    if (requestIsStale()) return null;
    setState(() {
      _preparingPreview = true;
      _previewProgress = 0;
      _previewStage = 'Preparing preview';
    });
    try {
      await Directory(_services!.transfer.cacheDir).create(recursive: true);
      if (requestIsStale()) {
        await _deletePreviewFile(path);
        return null;
      }
      final sourceFingerprintBefore = await audioSourceFingerprint(source);
      if (sourceFingerprintBefore == null || requestIsStale()) {
        await _deletePreviewFile(path);
        return null;
      }
      var preparedLosslessly = false;
      if (_services!.library.canLosslesslyComposeMp3(source, previewMaps)) {
        final composed = await mp3.composeMp3File(
          source.filePath,
          path,
          [
            for (final clip in previewMaps)
              (
                startMs: (clip['sourceStartMs'] as num).toInt(),
                endMs: (clip['sourceEndMs'] as num).toInt(),
              ),
          ],
          cancelSignal: cancel.future,
          onProgress: (fraction) {
            if (requestIsStale()) return;
            setState(() {
              _previewProgress = fraction;
              _previewStage = 'Copying original MP3 frames';
            });
          },
        );
        preparedLosslessly = composed != null;
      }
      if (!preparedLosslessly && !requestIsStale()) {
        await _services!.media.renderAudioProject(
          previewMaps,
          path,
          bitrateKbps: previewBitrateKbps,
          outputFormat: 'mp3',
          onProgress: (fraction, stage) {
            if (requestIsStale()) return;
            setState(() {
              _previewProgress = fraction.clamp(0.0, 1.0).toDouble();
              _previewStage = _previewStageLabel(stage);
            });
          },
          cancelSignal: cancel.future,
        );
      }
      if (requestIsStale()) {
        await _deletePreviewFile(path);
        return null;
      }
      final file = File(path);
      final stat = await file.stat();
      final length = stat.type == FileSystemEntityType.file ? stat.size : 0;
      final sourceFingerprintAfter = await audioSourceFingerprint(source);
      if (requestIsStale()) {
        await _deletePreviewFile(path);
        return null;
      }
      if (sourceFingerprintAfter != sourceFingerprintBefore) {
        throw Exception('The source audio changed while preparing preview');
      }
      if (length <= 0) {
        throw Exception('Preview renderer produced no audio');
      }
      final oldPath = _previewPath;
      _previewPath = path;
      _previewRevision = revision;
      _previewDurationMs = previewDuration;
      _previewArtifact = RenderedAudioArtifact(
        schemaVersion: renderedAudioArtifactSchemaVersion,
        rendererVersion: audioProjectRendererVersion,
        path: path,
        format: 'mp3',
        bitrateKbps: previewBitrateKbps,
        durationMs: previewDuration,
        sizeBytes: length,
        modifiedAtMicros: stat.modified.microsecondsSinceEpoch,
        changedAtMicros: stat.changed.microsecondsSinceEpoch,
        recipeKey: audioProjectRecipeKey(previewMaps),
        sourceFingerprint: sourceFingerprintBefore,
        completed: true,
      );
      if (oldPath != null && oldPath != path) {
        unawaited(_deletePreviewFile(oldPath));
      }
      return source.copyWith(
        filePath: path,
        durationMs: previewDuration,
        sizeBytes: length,
      );
    } catch (_) {
      await _deletePreviewFile(path);
      final stale = requestIsStale();
      if (mounted && !stale) {
        showSnack(
          context,
          'Could not prepare an edited preview. Try again.',
          isError: true,
        );
      }
      return null;
    } finally {
      if (identical(_previewCancel, cancel)) {
        _previewCancel = null;
        if (mounted) {
          setState(() {
            _preparingPreview = false;
            _previewProgress = 0;
            _previewStage = null;
          });
        }
      }
    }
  }

  List<({int startMs, int endMs})>? _neutralSourceRanges(
    Track source,
    List<_TimelineClip> clips,
  ) {
    final coalesced = _coalescedRenderClips(clips);
    if (coalesced.isEmpty) return null;
    final ranges = <({int startMs, int endMs})>[];
    for (final clip in coalesced) {
      if (clip.isSilence ||
          !clip.effects.isNeutral ||
          clip.sourceStartMs < 0 ||
          clip.sourceEndMs <= clip.sourceStartMs ||
          clip.sourceEndMs > source.durationMs) {
        return null;
      }
      ranges.add((startMs: clip.sourceStartMs, endMs: clip.sourceEndMs));
    }
    return ranges;
  }

  void _invalidatePreview() {
    final cancel = _previewCancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
    final oldPath = _previewPath;
    final oldActivePath = _activePlaybackPath;
    final currentPath = _services?.player.currentPath;
    final wasCurrent =
        currentPath != null &&
        (currentPath == _track?.filePath ||
            currentPath == oldPath ||
            currentPath == oldActivePath);
    _audioRevision++;
    _previewPath = null;
    _previewRevision = null;
    _previewDurationMs = 1;
    _previewArtifact = null;
    _activePlaybackRevision = null;
    _activePlaybackPath = null;
    _activeRangeStartMs = null;
    _activeRangeEndMs = null;
    if (cancel == null) {
      _previewProgress = 0;
      _previewStage = null;
    }
    if (wasCurrent) unawaited(_services!.player.stop());
    if (oldPath != null) unawaited(_deletePreviewFile(oldPath));
  }

  Future<void> _deletePreviewFile(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  void _changeSelection(double startMs, double endMs) {
    if (_workspaceBlocked) return;
    var start = startMs.round().clamp(0, _durationMs);
    var end = endMs.round().clamp(0, _durationMs);
    if (_snapEnabled) {
      start = _snappedTime(start);
      end = _snappedTime(end);
    }
    if (end <= start) {
      if (start < _durationMs) {
        end = start + 1;
      } else {
        start = math.max(0, end - 1);
      }
    }
    setState(() {
      _selectionStartMs = start.toDouble();
      _selectionEndMs = end.toDouble();
    });
    final activeSelectionChanged =
        _activePlaybackPath != null &&
        (_activeRangeStartMs != start || _activeRangeEndMs != end);
    if (activeSelectionChanged) {
      _activePlaybackRevision = null;
      _activePlaybackPath = null;
      _activeRangeStartMs = null;
      _activeRangeEndMs = null;
      unawaited(_services!.player.stop());
    }
  }

  void _setLoopSelection(bool value) {
    if (_workspaceBlocked) return;
    setState(() => _loopSelection = value);
    final services = _services;
    if (services == null ||
        _selectionPreviewStatus == _SelectionPreviewStatus.stopped) {
      return;
    }
    unawaited(services.player.setLoop(value));
  }

  int _snappedTime(int milliseconds) {
    final candidates = <int>{0, _durationMs, ..._currentRecipe.markersMs};
    var cursor = 0;
    for (final clip in _currentRecipe.clips) {
      cursor += clip.outputDurationMs;
      candidates.add(cursor);
    }
    final threshold = ((_viewportEndMs - _viewportStartMs) / 120).round().clamp(
      25,
      500,
    );
    var best = milliseconds;
    var distance = threshold + 1;
    for (final candidate in candidates) {
      final nextDistance = (candidate - milliseconds).abs();
      if (nextDistance < distance) {
        best = candidate;
        distance = nextDistance;
      }
    }
    return distance <= threshold ? best : milliseconds;
  }

  void _changeViewport(double startMs, double endMs) {
    final span = (endMs - startMs)
        .clamp(math.min(1500.0, _durationMs.toDouble()), _durationMs.toDouble())
        .toDouble();
    final start = startMs
        .clamp(0.0, math.max(0.0, _durationMs - span))
        .toDouble();
    setState(() {
      _viewportStartMs = start;
      _viewportEndMs = start + span;
    });
  }

  void _zoom(double factor, {double? centerMs}) {
    final oldSpan = _viewportEndMs - _viewportStartMs;
    final span = (oldSpan * factor).clamp(
      math.min(1500.0, _durationMs.toDouble()),
      _durationMs.toDouble(),
    );
    final center = centerMs ?? (_viewportStartMs + oldSpan / 2);
    _changeViewport(center - span / 2, center + span / 2);
  }

  void _fitSelection() {
    final padding = (_selectionEndMs - _selectionStartMs) * 0.08;
    _changeViewport(_selectionStartMs - padding, _selectionEndMs + padding);
  }

  void _fitProject() => _changeViewport(0, _durationMs.toDouble());

  void _commit(
    _EditorRecipe next,
    String message, {
    int? selectionStartMs,
    int? selectionEndMs,
    int? cursorMs,
  }) {
    if (_workspaceBlocked) return;
    if (next == _currentRecipe) return;
    final previous = _currentRecipe;
    final audioChanged = !_samePreviewAudio(previous, next);
    final artworkCandidates = <String?>[
      for (final recipe in _redo) recipe.metadata.artworkPath,
    ];
    setState(() {
      _undo.add(previous);
      if (_undo.length > 100) {
        artworkCandidates.add(_undo.removeAt(0).metadata.artworkPath);
      }
      _redo.clear();
      _applyRecipeState(
        next,
        selectionStartMs: selectionStartMs,
        selectionEndMs: selectionEndMs,
        cursorMs: cursorMs,
      );
    });
    if (audioChanged) _invalidatePreview();
    _saveDraft();
    _pruneArtworkCandidates(artworkCandidates);
    showSnack(context, message);
  }

  void _pruneArtworkCandidates(Iterable<String?> candidates) {
    final services = _services;
    if (services == null) return;
    final referenced = <String>{
      if (_track != null && _track!.artworkPath.isNotEmpty) _track!.artworkPath,
      if (_recipe?.metadata.artworkPath case final path when path != null) path,
      for (final recipe in _undo)
        if (recipe.metadata.artworkPath case final path when path != null) path,
      for (final recipe in _redo)
        if (recipe.metadata.artworkPath case final path when path != null) path,
    };
    final editorPrefix = '${services.library.audioDir}/editor_art_';
    for (final path in candidates.whereType<String>().toSet()) {
      if (path.startsWith(editorPrefix) && !referenced.contains(path)) {
        unawaited(_deleteFileQuietly(path));
      }
    }
  }

  void _saveDraft() {
    final services = _services;
    final track = _track;
    final recipe = _recipe;
    if (services == null || track == null || recipe == null) return;
    unawaited(() async {
      try {
        await services.editorDrafts.saveProject(
          track.id,
          recipe.toProject(track),
        );
      } catch (_) {
        // Editing stays available if draft persistence is temporarily blocked.
      }
    }());
  }

  void _applyRecipeState(
    _EditorRecipe next, {
    int? selectionStartMs,
    int? selectionEndMs,
    int? cursorMs,
  }) {
    _recipe = next;
    _displayEnvelope = _composeEnvelope(_envelope, next, _track!);
    final duration = math.max(1, next.durationMs);
    final start = (selectionStartMs ?? _selectionStartMs.round()).clamp(
      0,
      duration - 1,
    );
    final requestedEnd = selectionEndMs ?? _selectionEndMs.round();
    final end = requestedEnd.clamp(start + 1, duration);
    _selectionStartMs = start.toDouble();
    _selectionEndMs = end.toDouble();
    _cursorMs = (cursorMs ?? _cursorMs).clamp(0, duration);

    final viewportSpan = (_viewportEndMs - _viewportStartMs)
        .clamp(math.min(1500.0, duration.toDouble()), duration.toDouble())
        .toDouble();
    _viewportStartMs = _viewportStartMs
        .clamp(0.0, math.max(0.0, duration - viewportSpan))
        .toDouble();
    _viewportEndMs = _viewportStartMs + viewportSpan;
  }

  void _undoEdit() {
    if (_workspaceBlocked || _undo.isEmpty) return;
    final previous = _currentRecipe;
    final next = _undo.last;
    final audioChanged = !_samePreviewAudio(previous, next);
    setState(() {
      _redo.add(previous);
      _applyRecipeState(_undo.removeLast());
    });
    if (audioChanged) _invalidatePreview();
    _saveDraft();
  }

  void _redoEdit() {
    if (_workspaceBlocked || _redo.isEmpty) return;
    final previous = _currentRecipe;
    final next = _redo.last;
    final audioChanged = !_samePreviewAudio(previous, next);
    setState(() {
      _undo.add(previous);
      _applyRecipeState(_redo.removeLast());
    });
    if (audioChanged) _invalidatePreview();
    _saveDraft();
  }

  bool _samePreviewAudio(_EditorRecipe first, _EditorRecipe second) =>
      _sameRenderMaps(
        _renderMaps(first.clips, _track!.filePath, compactLocalDomains: true),
        _renderMaps(second.clips, _track!.filePath, compactLocalDomains: true),
      );

  String get _selectionLabel =>
      '${_formatPrecise(_selectionStartMs.round())}–'
      '${_formatPrecise(_selectionEndMs.round())}';

  _TimelinePartition get _selectedPartition => _partitionTimeline(
    _currentRecipe.clips,
    _selectionStartMs.round(),
    _selectionEndMs.round(),
  );

  void _keepSelection() {
    if (_workspaceBlocked) return;
    final start = _selectionStartMs.round();
    final end = _selectionEndMs.round();
    final cursor = (_playheadMs - start).clamp(0, end - start);
    final selected = _selectedPartition.selected;
    if (selected.isEmpty) return;
    final nextDuration = _timelineDuration(selected);
    final markers = <int>{
      for (final marker in _currentRecipe.markersMs)
        if (marker >= start && marker <= end)
          marker == end
              ? nextDuration
              : (marker - start).clamp(0, nextDuration),
    }.toList()..sort();
    _commit(
      _currentRecipe.copyWith(
        clips: selected,
        markersMs: markers,
        operations: [..._currentRecipe.operations, 'Crop $_selectionLabel'],
      ),
      'Cropped to the selection',
      selectionStartMs: 0,
      selectionEndMs: nextDuration,
      cursorMs: cursor.clamp(0, nextDuration),
    );
    _fitProject();
  }

  void _deleteSelection({bool copyFirst = false}) {
    if (_workspaceBlocked) return;
    final start = _selectionStartMs.round();
    final end = _selectionEndMs.round();
    final partition = _selectedPartition;
    if (partition.selected.isEmpty) return;
    if (partition.before.isEmpty && partition.after.isEmpty) {
      showSnack(context, 'A project must contain some audio', isError: true);
      return;
    }
    if (copyFirst) {
      _clipboardClips = List<_TimelineClip>.of(partition.selected);
    }
    final clips = [...partition.before, ...partition.after];
    final newDuration = _timelineDuration(clips);
    final splicePoint = _timelineDuration(
      partition.before,
    ).clamp(0, math.max(0, newDuration - 1)).toInt();
    final markers = <int>{
      for (final marker in _currentRecipe.markersMs)
        if (marker < start)
          marker.clamp(0, splicePoint)
        else if (marker >= end)
          (splicePoint + marker - end).clamp(0, newDuration),
    }.toList()..sort();
    final verb = copyFirst ? 'Cut' : 'Delete';
    _commit(
      _currentRecipe.copyWith(
        clips: clips,
        markersMs: markers,
        operations: [..._currentRecipe.operations, '$verb $_selectionLabel'],
      ),
      copyFirst ? 'Selection cut to the clipboard' : 'Selection deleted',
      selectionStartMs: splicePoint,
      selectionEndMs: math.min(newDuration, splicePoint + 1),
      cursorMs: splicePoint,
    );
  }

  void _splitAtCursor() {
    if (_workspaceBlocked) return;
    final point = _playheadMs;
    if (point <= 0 || point >= _durationMs) {
      showSnack(
        context,
        'Move the playhead inside the track first',
        isError: true,
      );
      return;
    }
    final clips = _splitTimelineAt(_currentRecipe.clips, point);
    final alreadyBoundary =
        clips.length == _currentRecipe.clips.length &&
        List.generate(
          clips.length,
          (index) => identical(clips[index], _currentRecipe.clips[index]),
        ).every((same) => same);
    if (alreadyBoundary) {
      showSnack(context, 'The playhead is already on a clip boundary');
      return;
    }
    _commit(
      _currentRecipe.copyWith(
        clips: clips,
        operations: [
          ..._currentRecipe.operations,
          'Split at ${_formatPrecise(point)}',
        ],
      ),
      'Clip split at the playhead',
    );
  }

  void _addMarker() {
    if (_workspaceBlocked) return;
    final point = _playheadMs;
    final markers = {..._currentRecipe.markersMs, point}.toList()..sort();
    _commit(
      _currentRecipe.copyWith(markersMs: markers),
      'Marker added at ${_formatPrecise(point)}',
    );
  }

  Future<void> _showMarkerManager() async {
    if (_workspaceBlocked) return;
    final result = await showAppModalBottomSheet<_MarkerSheetResult>(
      context: context,
      builder: (_) => _MarkerManagerSheet(
        markersMs: _currentRecipe.markersMs,
        durationMs: _durationMs,
      ),
    );
    if (result == null || !mounted) return;
    final changed = !_sameIntList(result.markersMs, _currentRecipe.markersMs);
    if (changed) {
      _commit(
        _currentRecipe.copyWith(
          markersMs: result.markersMs,
          operations: [
            ..._currentRecipe.operations,
            'Manage ${result.markersMs.length} markers',
          ],
        ),
        'Markers updated',
      );
    }
    if (result.seekMs case final value?) {
      await _seek(value);
      if (mounted) {
        final span = _viewportEndMs - _viewportStartMs;
        _changeViewport(value - span / 2, value + span / 2);
      }
    }
  }

  void _copySelection() {
    if (_workspaceBlocked) return;
    final selected = _selectedPartition.selected;
    if (selected.isEmpty) return;
    _clipboardClips = List<_TimelineClip>.of(selected);
    showSnack(context, '${_formatPrecise(_timelineDuration(selected))} copied');
  }

  void _pasteSelection() {
    if (_workspaceBlocked) return;
    final clipboard = _clipboardClips;
    if (clipboard == null || clipboard.isEmpty) {
      showSnack(context, 'Copy a selection first', isError: true);
      return;
    }
    final point = _playheadMs;
    final partition = _partitionTimeline(_currentRecipe.clips, point, point);
    final copies = _cloneTimelineForInsertion(clipboard);
    final length = _timelineDuration(copies);
    final clips = [...partition.before, ...copies, ...partition.after];
    _commit(
      _currentRecipe.copyWith(
        clips: clips,
        markersMs: _shiftMarkersForInsert(
          _currentRecipe.markersMs,
          point,
          length,
        ),
        operations: [
          ..._currentRecipe.operations,
          'Paste ${_formatPrecise(length)} at ${_formatPrecise(_playheadMs)}',
        ],
      ),
      'Copied audio inserted at the playhead',
      selectionStartMs: point,
      selectionEndMs: point + length,
    );
  }

  void _duplicateSelection() {
    if (_workspaceBlocked) return;
    final start = _selectionStartMs.round();
    final end = _selectionEndMs.round();
    final partition = _selectedPartition;
    if (partition.selected.isEmpty) return;
    final copies = _cloneTimelineForInsertion(partition.selected);
    final length = _timelineDuration(copies);
    final clips = [
      ...partition.before,
      ...partition.selected,
      ...copies,
      ...partition.after,
    ];
    _commit(
      _currentRecipe.copyWith(
        clips: clips,
        markersMs: _shiftMarkersForInsert(
          _currentRecipe.markersMs,
          end,
          length,
        ),
        operations: [
          ..._currentRecipe.operations,
          'Duplicate $_selectionLabel',
        ],
      ),
      'Selection duplicated',
      selectionStartMs: end,
      selectionEndMs: end + length,
    );
    _cursorMs = start;
  }

  Future<void> _insertSilence() async {
    if (_workspaceBlocked) return;
    final duration = await showAppModalBottomSheet<int>(
      context: context,
      builder: (_) => const _InsertSilenceSheet(),
    );
    if (duration == null || !mounted) return;
    final point = _playheadMs;
    final partition = _partitionTimeline(_currentRecipe.clips, point, point);
    final silence = _TimelineClip.silence(duration);
    _commit(
      _currentRecipe.copyWith(
        clips: [...partition.before, silence, ...partition.after],
        markersMs: _shiftMarkersForInsert(
          _currentRecipe.markersMs,
          point,
          duration,
        ),
        operations: [
          ..._currentRecipe.operations,
          'Insert ${_formatPrecise(duration)} silence at '
              '${_formatPrecise(_playheadMs)}',
        ],
      ),
      'Silence inserted into the edit recipe',
      selectionStartMs: point,
      selectionEndMs: point + duration,
    );
  }

  Future<void> _showEffects() async {
    if (_workspaceBlocked) return;
    final next = await showAppModalBottomSheet<_EffectSettings>(
      context: context,
      builder: (_) => _EffectsSheet(initial: _currentRecipe.effects),
    );
    if (next == null || !mounted) return;
    final start = _selectionStartMs.round();
    final end = _selectionEndMs.round();
    final partition = _selectedPartition;
    final changed = _clipsWithEffects(partition.selected, next);
    final oldLength = _timelineDuration(partition.selected);
    final newLength = _timelineDuration(changed);
    final lengthDelta = newLength - oldLength;
    final markers = <int>[
      for (final marker in _currentRecipe.markersMs)
        if (marker <= start)
          marker
        else if (marker >= end)
          marker + lengthDelta
        else
          start + ((marker - start) * newLength / oldLength).round(),
    ];
    _commit(
      _currentRecipe.copyWith(
        clips: [...partition.before, ...changed, ...partition.after],
        markersMs: markers,
        effects: next,
        operations: [
          ..._currentRecipe.operations,
          'Effects on $_selectionLabel',
        ],
      ),
      'Effects applied to the selection',
      selectionStartMs: start,
      selectionEndMs: start + newLength,
    );
  }

  Future<void> _showMetadata() async {
    if (_workspaceBlocked) return;
    final next = await showAppModalBottomSheet<_MetadataDraft>(
      context: context,
      builder: (_) => _MetadataSheet(initial: _currentRecipe.metadata),
    );
    if (next == null || !mounted) return;
    _commit(_currentRecipe.copyWith(metadata: next), 'Metadata updated');
  }

  Future<void> _showClipArrangement() async {
    if (_workspaceBlocked) return;
    final next = await showAppModalBottomSheet<List<_TimelineClip>>(
      context: context,
      builder: (_) => _ClipArrangementSheet(clips: _currentRecipe.clips),
    );
    if (next == null || !mounted) return;
    _commit(
      _currentRecipe.copyWith(
        clips: next,
        operations: [
          ..._currentRecipe.operations,
          'Arrange ${next.length} timeline clips',
        ],
      ),
      'Clip order updated',
    );
  }

  RenderedAudioArtifact? _matchingPreviewArtifact(
    _EditorRecipe recipe,
    _ExportSettings settings,
    List<Map<String, Object?>> canonicalClips,
  ) {
    final path = _previewPath;
    final artifact = _previewArtifact;
    if (path == null ||
        artifact == null ||
        settings.exportParts ||
        settings.format != _ExportFormat.mp3 ||
        _previewRevision != _audioRevision ||
        _previewDurationMs != recipe.durationMs ||
        artifact.path != path ||
        !artifact.completed ||
        artifact.schemaVersion != renderedAudioArtifactSchemaVersion ||
        artifact.rendererVersion != audioProjectRendererVersion ||
        artifact.durationMs != recipe.durationMs ||
        artifact.format != settings.format.name ||
        artifact.bitrateKbps != settings.bitrateKbps ||
        artifact.recipeKey != audioProjectRecipeKey(canonicalClips)) {
      return null;
    }
    return artifact;
  }

  Future<void> _showExport() async {
    if (_workspaceBlocked || _preparingPreview) return;
    final currentExport = _currentRecipe.export;
    final initialNameError = _services!.library.validateExportBaseName(
      _track!,
      currentExport.fileName,
      currentExport.format.name,
    );
    final initialExport = initialNameError == null
        ? currentExport
        : _ExportSettings(
            format: _track!.isMp3 ? _ExportFormat.mp3 : currentExport.format,
            bitrateKbps: currentExport.bitrateKbps,
            exportParts: currentExport.exportParts,
            fileName: _services!.library.suggestExportBaseName(
              _track!,
              _track!.isMp3 ? 'mp3' : currentExport.format.name,
            ),
            legacyId3: currentExport.legacyId3,
          );
    final settings = await showAppModalBottomSheet<_ExportSettings>(
      context: context,
      builder: (_) => _ExportSheet(
        track: _track!,
        initial: initialExport,
        hasMarkers: _currentRecipe.markersMs.isNotEmpty,
      ),
    );
    if (settings == null || !mounted || _exporting || _preparingPreview) {
      return;
    }
    setState(() {
      _recipe = _currentRecipe.copyWith(export: settings);
      _exporting = true;
    });
    _saveDraft();

    try {
      final recipe = _currentRecipe;
      final automaticBitrate = await _services!.library.automaticMp3Bitrate(
        _track!,
      );
      final renderSettings = _ExportSettings(
        format: settings.format,
        bitrateKbps: automaticBitrate,
        exportParts: settings.exportParts,
        fileName: settings.fileName,
        legacyId3: settings.legacyId3,
      );
      final tags = await _tagsFor(recipe.metadata);
      if (settings.exportParts && recipe.markersMs.isNotEmpty) {
        final boundaries = <int>{
          0,
          recipe.durationMs,
          for (final marker in recipe.markersMs)
            if (marker > 0 && marker < recipe.durationMs) marker,
        }.toList()..sort();
        for (var i = 0; i < boundaries.length - 1; i++) {
          if (boundaries[i + 1] - boundaries[i] < 1000) {
            if (mounted) {
              showSnack(
                context,
                'Every exported part must be at least 1 second. Move or remove nearby markers.',
                isError: true,
              );
            }
            return;
          }
        }
        final parts = [
          for (var i = 0; i < boundaries.length - 1; i++)
            () {
              final clips = _partitionTimeline(
                recipe.clips,
                boundaries[i],
                boundaries[i + 1],
              ).selected;
              return (
                clips: _renderMaps(
                  clips,
                  _track!.filePath,
                  compactLocalDomains: true,
                ),
                durationMs: _timelineDuration(clips),
                tags: tags.copyWith(
                  title: '${tags.title} — Part ${i + 1}',
                  trackNumber: i + 1,
                ),
                outputBaseName: '${settings.fileName} (${i + 1})',
              );
            }(),
        ];
        final result = await _services!.library.exportAudioProjectParts(
          _track!,
          parts: parts,
          bitrateKbps: automaticBitrate,
          outputFormat: settings.format.name,
          writeId3v1: settings.legacyId3,
        );
        if (!mounted) return;
        if (result.error != null) {
          showSnack(context, result.error!, isError: true);
          return;
        }
        if (mounted) {
          showSnack(
            context,
            'Exported ${result.tracks.length} parts to the library · original preserved',
          );
        }
      } else {
        final canonicalClips = _renderMaps(
          recipe.clips,
          _track!.filePath,
          compactLocalDomains: true,
        );
        final result = await _services!.library.exportAudioProject(
          _track!,
          clips: canonicalClips,
          durationMs: recipe.durationMs,
          tags: tags,
          bitrateKbps: automaticBitrate,
          outputFormat: settings.format.name,
          writeId3v1: settings.legacyId3,
          outputBaseName: settings.fileName,
          renderedArtifact: _matchingPreviewArtifact(
            recipe,
            renderSettings,
            canonicalClips,
          ),
        );
        if (!mounted) return;
        if (result.error != null) {
          showSnack(context, result.error!, isError: true);
        } else {
          showSnack(
            context,
            'Exported “${result.track!.title}” to the library · original preserved',
          );
        }
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<id3.TrackTags> _tagsFor(_MetadataDraft metadata) async {
    var tags = id3.TrackTags(
      title: metadata.title.trim().isEmpty
          ? _track!.title
          : metadata.title.trim(),
      artist: metadata.artist,
      album: metadata.album,
      albumArtist: metadata.albumArtist,
      trackNumber: metadata.trackNumber,
      discNumber: metadata.discNumber,
      genre: metadata.genre,
      year: int.tryParse(metadata.year) ?? 0,
      comment: metadata.comment,
    );
    final artworkPath = metadata.artworkPath;
    if (metadata.removeArtwork) {
      // An empty, non-null payload suppresses source-artwork inheritance;
      // the ID3 writer then emits no APIC frame.
      tags = tags.copyWith(artwork: Uint8List(0));
    } else if (artworkPath != null) {
      final file = File(artworkPath);
      if (await file.exists() && await file.length() <= 10 * 1024 * 1024) {
        tags = tags.copyWith(
          artwork: await file.readAsBytes(),
          artworkMime: _artworkMime(artworkPath),
        );
      }
    }
    return tags;
  }

  Future<void> _resetProject() async {
    if (_workspaceBlocked) return;
    final ok = await confirm(
      context,
      title: 'Reset this edit?',
      message:
          'All edits, effects, markers, and metadata changes in this draft will be removed. The original audio is not affected.',
      confirmLabel: 'Reset edit',
      destructive: true,
    );
    if (!ok || !mounted) return;
    _commit(_EditorRecipe.initial(_track!), 'Edit reset');
    _changeSelection(0, _durationMs.toDouble());
    _fitProject();
  }

  @override
  Widget build(BuildContext context) {
    final track = _track;
    if (track == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Audio editor')),
        body: const EmptyState(
          icon: Icons.audio_file_outlined,
          title: 'Track not found',
          message: 'It may have been moved or deleted from the library.',
        ),
      );
    }
    final services = _services!;
    return ListenableBuilder(
      listenable: Listenable.merge([services.player, services.settings]),
      builder: (context, _) {
        return PopScope<Object?>(
          key: const Key('audioEditorPopScope'),
          canPop: true,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop && _isEditorAudioCurrent) {
              unawaited(services.player.stop());
            }
          },
          child: Scaffold(
            appBar: _buildAppBar(context),
            body: SafeArea(
              bottom: false,
              child: Stack(
                children: [
                  AbsorbPointer(
                    key: const Key('audioEditorInteractionBlocker'),
                    absorbing: _workspaceBlocked,
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 180),
                      opacity: _workspaceBlocked ? 0.38 : 1,
                      child: LayoutBuilder(
                        builder: (context, constraints) =>
                            constraints.maxWidth >= 780
                            ? _buildWideBody(context)
                            : _buildCompactBody(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            bottomNavigationBar: IgnorePointer(
              ignoring: _workspaceBlocked,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 180),
                opacity: _workspaceBlocked ? 0.45 : 1,
                child: _TransportBar(
                  positionMs: _playheadMs,
                  durationMs: _durationMs,
                  previewStatus: _selectionPreviewStatus,
                  preparing: _preparingPreview,
                  preparationProgress: _previewProgress,
                  preparationStage: _previewStage,
                  onPlayPause: _togglePlayback,
                  onBack: () => _seek(_playheadMs - 5000),
                  onForward: () => _seek(_playheadMs + 5000),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _buildAppBar(BuildContext context) {
    final theme = Theme.of(context);
    final compact = MediaQuery.sizeOf(context).width < 600;
    final controlsEnabled = !_workspaceBlocked;
    final exportEnabled = controlsEnabled && !_preparingPreview && !_exporting;
    return AppBar(
      titleSpacing: compact ? 0 : 4,
      title: compact
          ? const Text(
              'Audio editor',
              key: Key('audioEditorTitle'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Audio editor', key: Key('audioEditorTitle')),
                Text(
                  'Draft autosaved · source protected',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: theme.inkMuted,
                  ),
                ),
              ],
            ),
      actions: [
        if (!compact) ...[
          IconButton(
            tooltip: 'Undo last edit',
            onPressed: !controlsEnabled || _undo.isEmpty ? null : _undoEdit,
            icon: const Icon(Icons.undo),
          ),
          IconButton(
            tooltip: 'Redo edit',
            onPressed: !controlsEnabled || _redo.isEmpty ? null : _redoEdit,
            icon: const Icon(Icons.redo),
          ),
        ],
        if (compact)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 2),
            child: IconButton.filledTonal(
              key: const Key('audioEditorExportButton'),
              tooltip: _exporting ? 'Exporting audio' : 'Export audio',
              onPressed: exportEnabled ? _showExport : null,
              icon: _exporting
                  ? const SizedBox(
                      width: 19,
                      height: 19,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.ios_share, size: 20),
            ),
          ),
        MenuAnchor(
          builder: (context, controller, _) => IconButton(
            tooltip: 'Editor options',
            icon: const Icon(Icons.more_vert),
            onPressed: !controlsEnabled
                ? null
                : () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
          ),
          menuChildren: [
            if (compact) ...[
              MenuItemButton(
                leadingIcon: const Icon(Icons.undo),
                onPressed: _undo.isEmpty ? null : _undoEdit,
                child: const Text('Undo'),
              ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.redo),
                onPressed: _redo.isEmpty ? null : _redoEdit,
                child: const Text('Redo'),
              ),
            ],
            MenuItemButton(
              leadingIcon: const Icon(Icons.restart_alt),
              onPressed: _resetProject,
              child: const Text('Reset edit'),
            ),
            MenuItemButton(
              leadingIcon: const Icon(Icons.help_outline),
              onPressed: () => showAppModalBottomSheet<void>(
                context: context,
                builder: (_) => const _EditorHelpSheet(),
              ),
              child: const Text('Editor gestures'),
            ),
          ],
        ),
        if (!compact)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 12),
            child: FilledButton.icon(
              key: const Key('audioEditorExportButton'),
              onPressed: exportEnabled ? _showExport : null,
              icon: _exporting
                  ? const SizedBox(
                      width: 17,
                      height: 17,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.ios_share, size: 18),
              label: Text(_exporting ? 'Exporting…' : 'Export'),
            ),
          ),
      ],
    );
  }

  Widget _buildCompactBody(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        _buildTrackHeader(context),
        const SizedBox(height: 14),
        _buildWaveformWorkspace(context, detailedHeight: 180),
        const SizedBox(height: 14),
        _buildSelectionPanel(context),
        const SizedBox(height: 14),
        _buildToolsPanel(context),
        const SizedBox(height: 14),
        _buildRecipeSummary(context),
      ],
    );
  }

  Widget _buildWideBody(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
      child: Column(
        children: [
          _buildTrackHeader(context),
          const SizedBox(height: 14),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _buildWaveformWorkspace(
                    context,
                    detailedHeight: double.infinity,
                  ),
                ),
                const SizedBox(width: 14),
                SizedBox(
                  width: 330,
                  child: ListView(
                    children: [
                      _buildSelectionPanel(context),
                      const SizedBox(height: 14),
                      _buildToolsPanel(context),
                      const SizedBox(height: 14),
                      _buildRecipeSummary(context),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrackHeader(BuildContext context) {
    final theme = Theme.of(context);
    final track = _track!;
    return Row(
      children: [
        ArtworkTile(
          name: track.title,
          imageUrl: track.artworkUrl,
          imagePath: track.artworkPath,
          size: 50,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BidiText(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: theme.ink,
                ),
              ),
              const SizedBox(height: 3),
              MetaText([track.artist, track.album, trackMeta(track)]),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Tooltip(
          message: 'All edits are non-destructive',
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: theme.success.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.shield_outlined, size: 15, color: theme.success),
                  const SizedBox(width: 5),
                  Text(
                    'Original safe',
                    style: TextStyle(
                      color: theme.success,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWaveformWorkspace(
    BuildContext context, {
    required double detailedHeight,
  }) {
    final theme = Theme.of(context);
    final zoom = _durationMs / (_viewportEndMs - _viewportStartMs);
    final detail = EditorWaveform(
      key: const Key('audioEditorDetailedWaveform'),
      envelope: _displayEnvelope,
      durationMs: _durationMs,
      viewportStartMs: _viewportStartMs,
      viewportEndMs: _viewportEndMs,
      selectionStartMs: _selectionStartMs,
      selectionEndMs: _selectionEndMs,
      playheadMs: _playheadMs,
      markersMs: _currentRecipe.markersMs,
      loadingProgress: _waveformLoading ? _waveformProgress : null,
      onSeek: _seek,
      onSelectionChanged: _changeSelection,
      onViewportChanged: _changeViewport,
    );
    final detailPane = Stack(
      fit: StackFit.expand,
      children: [
        detail,
        if (_envelope.isEmpty && !_waveformLoading)
          PositionedDirectional(
            top: 32,
            end: 8,
            child: OutlinedButton.icon(
              key: const Key('audioEditorLoadWaveformButton'),
              onPressed: _loadWaveform,
              style: OutlinedButton.styleFrom(
                foregroundColor: theme.ink,
                backgroundColor: theme.surface2.withValues(alpha: 0.94),
                minimumSize: const Size(0, 34),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                side: BorderSide(color: theme.hairline),
                shape: const StadiumBorder(),
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              icon: Icon(
                _waveformFailed ? Icons.refresh : Icons.graphic_eq,
                color: theme.accent,
                size: 15,
              ),
              label: Text(_waveformFailed ? 'Retry waveform' : 'Show waveform'),
            ),
          ),
      ],
    );

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Timeline',
                        style: TextStyle(
                          color: theme.ink,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (_waveformLoading)
                        TextButton(
                          key: const Key('audioEditorCancelWaveformButton'),
                          onPressed: _cancelWaveform,
                          style: TextButton.styleFrom(
                            minimumSize: Size.zero,
                            padding: EdgeInsets.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                          ),
                          child: Text(
                            _waveformProgress > 0
                                ? 'Reading waveform ${(_waveformProgress * 100).round()}% · Cancel'
                                : 'Reading waveform · Cancel',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                        )
                      else if (_waveformFailed)
                        Text(
                          'Waveform unavailable',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: theme.danger, fontSize: 11),
                        )
                      else if (!_waveformRequested)
                        Text(
                          'Optional visual guide',
                          key: const Key('audioEditorWaveformOptionalLabel'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: theme.inkMuted, fontSize: 11),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Zoom out',
                  onPressed: zoom <= 1.01 ? null : () => _zoom(1.5),
                  icon: const Icon(Icons.zoom_out, size: 20),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 42),
                  child: Text(
                    '${zoom.toStringAsFixed(zoom < 10 ? 1 : 0)}×',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: theme.inkMuted,
                      fontSize: 12,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Zoom in',
                  onPressed: (_viewportEndMs - _viewportStartMs) <= 1501
                      ? null
                      : () => _zoom(2 / 3, centerMs: _playheadMs.toDouble()),
                  icon: const Icon(Icons.zoom_in, size: 20),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Zoom options',
                  onSelected: (value) {
                    if (value == 'selection') _fitSelection();
                    if (value == 'project') _fitProject();
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'selection',
                      child: Text('Fit selection'),
                    ),
                    PopupMenuItem(value: 'project', child: Text('Fit project')),
                  ],
                ),
              ],
            ),
            SizedBox(
              height: 54,
              child: EditorWaveform(
                key: const Key('audioEditorOverviewWaveform'),
                envelope: _displayEnvelope,
                durationMs: _durationMs,
                viewportStartMs: _viewportStartMs,
                viewportEndMs: _viewportEndMs,
                selectionStartMs: _selectionStartMs,
                selectionEndMs: _selectionEndMs,
                playheadMs: _playheadMs,
                markersMs: _currentRecipe.markersMs,
                overview: true,
                onSeek: (value) {
                  _seek(value);
                  final span = _viewportEndMs - _viewportStartMs;
                  _changeViewport(value - span / 2, value + span / 2);
                },
                onViewportChanged: _changeViewport,
              ),
            ),
            const SizedBox(height: 8),
            if (detailedHeight.isFinite)
              SizedBox(height: detailedHeight, child: detailPane)
            else
              Expanded(child: detailPane),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.pinch, size: 15, color: theme.inkMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Pinch to zoom · drag to pan · tap to seek',
                    style: TextStyle(color: theme.inkMuted, fontSize: 11.5),
                  ),
                ),
                Text(
                  _formatPrecise(_playheadMs),
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                    color: theme.accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSelectionPanel(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  'Selection',
                  style: TextStyle(
                    color: theme.ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Tooltip(
                      message: _loopSelection
                          ? 'Turn off selection loop'
                          : 'Loop selection',
                      child: FilterChip(
                        key: const Key('audioEditorLoopChip'),
                        avatar: const Icon(Icons.repeat_one, size: 15),
                        label: const Text('Loop'),
                        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                        selected: _loopSelection,
                        onSelected: _setLoopSelection,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: _snapEnabled
                          ? 'Snapping enabled'
                          : 'Snapping disabled',
                      child: FilterChip(
                        avatar: const Icon(Icons.grid_4x4, size: 15),
                        label: const Text('Snap'),
                        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                        selected: _snapEnabled,
                        onSelected: (value) =>
                            setState(() => _snapEnabled = value),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _PreciseTimeButton(
                    key: const Key('audioEditorSelectionIn'),
                    label: 'In',
                    milliseconds: _selectionStartMs.round(),
                    maxMilliseconds: _selectionEndMs.round() - 1,
                    onChanged: (value) =>
                        _changeSelection(value.toDouble(), _selectionEndMs),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _PreciseTimeButton(
                    key: const Key('audioEditorSelectionOut'),
                    label: 'Out',
                    milliseconds: _selectionEndMs.round(),
                    minMilliseconds: _selectionStartMs.round() + 1,
                    maxMilliseconds: _durationMs,
                    onChanged: (value) =>
                        _changeSelection(_selectionStartMs, value.toDouble()),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _ReadOnlyTime(
                    label: 'Length',
                    milliseconds: (_selectionEndMs - _selectionStartMs).round(),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolsPanel(BuildContext context) {
    final showAdvanced = AppScope.of(
      context,
    ).settings.settings.showAdvancedEditorTools;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                'Edit tools',
                style: TextStyle(
                  color: Theme.of(context).ink,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              key: const Key('audioEditorToolsWrap'),
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 4,
                runSpacing: 4,
                children: [
                  _ToolButton(
                    icon: Icons.crop,
                    label: 'Crop',
                    tooltip: 'Crop to the selection',
                    onPressed: _keepSelection,
                  ),
                  _ToolButton(
                    icon: Icons.content_cut,
                    label: 'Cut',
                    tooltip: 'Cut selection to the clipboard',
                    onPressed: () => _deleteSelection(copyFirst: true),
                  ),
                  _ToolButton(
                    icon: Icons.call_split,
                    label: 'Split',
                    tooltip: 'Split at playhead',
                    onPressed: _splitAtCursor,
                  ),
                  _ToolButton(
                    icon: Icons.delete_outline,
                    label: 'Delete',
                    tooltip: 'Delete selection',
                    onPressed: _deleteSelection,
                  ),
                  if (showAdvanced) ...[
                    _ToolButton(
                      icon: Icons.copy_outlined,
                      label: 'Copy',
                      tooltip: 'Copy selection',
                      onPressed: _copySelection,
                    ),
                    _ToolButton(
                      icon: Icons.content_paste,
                      label: 'Paste',
                      tooltip: 'Paste at playhead',
                      onPressed: _pasteSelection,
                    ),
                    _ToolButton(
                      icon: Icons.control_point_duplicate_outlined,
                      label: 'Duplicate',
                      tooltip: 'Duplicate selection',
                      onPressed: _duplicateSelection,
                    ),
                    _ToolButton(
                      icon: Icons.space_bar,
                      label: 'Silence',
                      tooltip: 'Insert silence at playhead',
                      onPressed: _insertSilence,
                    ),
                    _ToolButton(
                      icon: Icons.bookmark_add_outlined,
                      label: 'Marker',
                      tooltip: 'Add marker at playhead',
                      onPressed: _addMarker,
                    ),
                    _ToolButton(
                      key: const Key('audioEditorMarkersButton'),
                      icon: Icons.bookmarks_outlined,
                      label: 'Markers',
                      tooltip: 'Seek, move, or remove markers',
                      onPressed: _showMarkerManager,
                    ),
                    _ToolButton(
                      key: const Key('audioEditorClipsButton'),
                      icon: Icons.reorder,
                      label: 'Clips',
                      tooltip: 'Reorder or join timeline clips',
                      onPressed: _showClipArrangement,
                    ),
                    _ToolButton(
                      key: const Key('audioEditorEffectsButton'),
                      icon: Icons.tune,
                      label: 'Effects',
                      tooltip: 'Selection effects',
                      emphasized: true,
                      onPressed: _showEffects,
                    ),
                    _ToolButton(
                      icon: Icons.sell_outlined,
                      label: 'Metadata',
                      tooltip: 'Edit track metadata',
                      onPressed: _showMetadata,
                    ),
                  ],
                ],
              ),
            ),
            if (!showAdvanced) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  'More tools: Settings › Editor',
                  style: TextStyle(
                    color: Theme.of(context).inkMuted,
                    fontSize: 11.5,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRecipeSummary(BuildContext context) {
    final theme = Theme.of(context);
    final operations = _currentRecipe.operations;
    return Card(
      child: ExpansionTile(
        initiallyExpanded: operations.isNotEmpty,
        tilePadding: const EdgeInsets.symmetric(horizontal: 14),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        leading: Icon(Icons.layers_outlined, color: theme.inkMuted),
        title: const Text(
          'Edit recipe',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          operations.isEmpty
              ? 'No edits yet'
              : '${operations.length} non-destructive edit${operations.length == 1 ? '' : 's'}',
          style: TextStyle(fontSize: 12, color: theme.inkMuted),
        ),
        children: [
          if (operations.isEmpty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                'Select audio, then choose an edit tool. Your source file stays unchanged.',
                style: TextStyle(
                  color: theme.inkMuted,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
            )
          else
            for (var i = 0; i < operations.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 7),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 20,
                      height: 20,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: theme.accent.withValues(alpha: 0.10),
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        '${i + 1}',
                        style: TextStyle(
                          color: theme.accent,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        operations[i],
                        style: TextStyle(color: theme.ink, fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

class _EditorRecipe {
  const _EditorRecipe({
    required this.clips,
    required this.operations,
    required this.markersMs,
    required this.effects,
    required this.metadata,
    required this.export,
  });

  factory _EditorRecipe.initial(Track track) => _EditorRecipe(
    clips: [
      _TimelineClip.source(
        0,
        math.max(1, track.durationMs),
        renderGroupId: _newRenderGroupId(),
      ),
    ],
    operations: const [],
    markersMs: const [],
    effects: const _EffectSettings(),
    metadata: _MetadataDraft(
      title: track.title,
      artist: track.artist,
      album: track.album,
      albumArtist: track.albumArtist,
      trackNumber: track.trackNumber,
      discNumber: track.discNumber,
      genre: track.genre,
      year: track.year > 0 ? '${track.year}' : '',
      comment: track.comment,
      artworkPath: track.artworkPath.isEmpty ? null : track.artworkPath,
    ),
    export: _ExportSettings(
      fileName: '${sanitizeFileName(track.title)} - edited',
    ),
  );

  factory _EditorRecipe.fromProject(editor.EditorProject project) {
    final clips = <_TimelineClip>[
      for (final clip in project.clips)
        if (clip.isSilence)
          _TimelineClip.silence(clip.sourceDurationMs)
        else
          _TimelineClip._(
            sourceStartMs: clip.sourceStartMs,
            sourceEndMs: clip.sourceEndMs,
            effectSourceStartMs: clip.effectDomainStartMs,
            effectSourceEndMs: clip.effectDomainEndMs,
            silenceMs: 0,
            renderGroupId: clip.renderGroupId.isEmpty
                ? _newRenderGroupId()
                : clip.renderGroupId,
            effects: _EffectSettings(
              gainDb: clip.effects.gainDb,
              fadeInMs: clip.effects.fadeInMs,
              fadeOutMs: clip.effects.fadeOutMs,
              speed: clip.effects.speed,
              preservePitch: clip.effects.preservePitch,
              channelMode: _channelModeLabel(clip.effects.channelMode),
              reverse: clip.effects.reversed,
              normalizeTargetDb: clip.effects.normalizeTargetDb,
            ),
          ),
    ];
    final metadata = project.metadata;
    final export = project.exportSettings;
    final lastEffects = clips
        .where((clip) => !clip.isSilence)
        .map((clip) => clip.effects)
        .lastOrNull;
    return _EditorRecipe(
      clips: clips,
      operations: clips.length > 1
          ? ['Restored ${clips.length} timeline clips']
          : const [],
      markersMs: [for (final marker in project.markers) marker.timeMs],
      effects: lastEffects ?? const _EffectSettings(),
      metadata: _MetadataDraft(
        title: metadata.title,
        artist: metadata.artist,
        album: metadata.album,
        albumArtist: metadata.albumArtist,
        genre: metadata.genre,
        year: metadata.year > 0 ? '${metadata.year}' : '',
        comment: metadata.comment,
        trackNumber: metadata.trackNumber,
        discNumber: metadata.discNumber,
        artworkPath: metadata.artworkPath,
        removeArtwork: metadata.removeArtwork,
      ),
      export: _ExportSettings(
        format: export.format == editor.EditorExportFormat.wav
            ? _ExportFormat.wav
            : _ExportFormat.mp3,
        bitrateKbps: export.bitrateKbps,
        exportParts: export.splitMode == editor.EditorSplitMode.markers,
        fileName:
            export.filenameTemplate == '{title}' ||
                export.filenameTemplate == project.metadata.title
            ? '${sanitizeFileName(project.metadata.title)} - edited'
            : export.filenameTemplate,
        legacyId3: export.writeId3v1,
      ),
    );
  }

  final List<_TimelineClip> clips;
  final List<String> operations;
  final List<int> markersMs;
  final _EffectSettings effects;
  final _MetadataDraft metadata;
  final _ExportSettings export;

  int get durationMs => _timelineDuration(clips);

  bool isSourceEquivalent(Track track) {
    final expected = _TimelineClip.source(
      0,
      math.max(1, track.durationMs),
      renderGroupId: 'source-equivalence',
    );
    return _sameRenderMaps(
      _renderMaps(clips, track.filePath, compactLocalDomains: true),
      _renderMaps([expected], track.filePath, compactLocalDomains: true),
    );
  }

  editor.EditorProject toProject(Track track) {
    final sourceId = 'source-${track.id}';
    final source = editor.EditorSource(
      id: sourceId,
      path: track.filePath,
      durationMs: math.max(1, track.durationMs),
      sampleRateHz: 44100,
      channels: 2,
      format: track.filePath.contains('.')
          ? track.filePath.split('.').last.toLowerCase()
          : 'mp3',
      sizeBytes: track.sizeBytes,
      fingerprint: '${track.filePath}|${track.sizeBytes}|${track.durationMs}',
    );
    return editor.EditorProject(
      id: 'editor-${track.id}',
      name: metadata.title,
      sources: [source],
      clips: [
        for (var index = 0; index < clips.length; index++)
          if (clips[index].isSilence)
            editor.TimelineClip.silence(
              id: 'clip-$index',
              durationMs: clips[index].silenceMs,
            )
          else
            editor.TimelineClip(
              id: 'clip-$index',
              sourceId: sourceId,
              sourceStartMs: clips[index].sourceStartMs,
              sourceEndMs: clips[index].sourceEndMs,
              effectSourceStartMs: clips[index].effectSourceStartMs,
              effectSourceEndMs: clips[index].effectSourceEndMs,
              effects: _publicEffects(clips[index]),
              renderGroupId: clips[index].renderGroupId,
            ),
      ],
      metadata: editor.EditorMetadata(
        title: metadata.title,
        artist: metadata.artist,
        album: metadata.album,
        albumArtist: metadata.albumArtist,
        trackNumber: metadata.trackNumber,
        discNumber: metadata.discNumber,
        genre: metadata.genre,
        year: int.tryParse(metadata.year) ?? 0,
        comment: metadata.comment,
        artworkPath: metadata.artworkPath,
        removeArtwork: metadata.removeArtwork,
      ),
      markers: [
        for (var index = 0; index < markersMs.length; index++)
          editor.EditorMarker(
            id: 'marker-$index',
            timeMs: markersMs[index],
            label: 'Marker ${index + 1}',
          ),
      ],
      exportSettings: editor.EditorExportSettings(
        format: export.format == _ExportFormat.wav
            ? editor.EditorExportFormat.wav
            : editor.EditorExportFormat.mp3,
        bitrateKbps: export.bitrateKbps,
        splitMode: export.exportParts
            ? editor.EditorSplitMode.markers
            : editor.EditorSplitMode.singleFile,
        filenameTemplate: export.fileName,
        writeId3v1: export.legacyId3,
      ),
    );
  }

  _EditorRecipe copyWith({
    List<_TimelineClip>? clips,
    List<String>? operations,
    List<int>? markersMs,
    _EffectSettings? effects,
    _MetadataDraft? metadata,
    _ExportSettings? export,
  }) => _EditorRecipe(
    clips: clips ?? this.clips,
    operations: operations ?? this.operations,
    markersMs: markersMs ?? this.markersMs,
    effects: effects ?? this.effects,
    metadata: metadata ?? this.metadata,
    export: export ?? this.export,
  );
}

int _renderGroupSequence = 0;

String _newRenderGroupId() =>
    'group-${DateTime.now().microsecondsSinceEpoch}-${_renderGroupSequence++}';

class _TimelineClip {
  const _TimelineClip._({
    required this.sourceStartMs,
    required this.sourceEndMs,
    required this.effectSourceStartMs,
    required this.effectSourceEndMs,
    required this.silenceMs,
    required this.effects,
    required this.renderGroupId,
  });

  factory _TimelineClip.source(
    int startMs,
    int endMs, {
    required String renderGroupId,
  }) => _TimelineClip._(
    sourceStartMs: startMs,
    sourceEndMs: endMs,
    effectSourceStartMs: startMs,
    effectSourceEndMs: endMs,
    silenceMs: 0,
    effects: const _EffectSettings(),
    renderGroupId: renderGroupId,
  );

  factory _TimelineClip.silence(int durationMs) => _TimelineClip._(
    sourceStartMs: 0,
    sourceEndMs: 0,
    effectSourceStartMs: 0,
    effectSourceEndMs: 0,
    silenceMs: math.max(1, durationMs),
    effects: const _EffectSettings(),
    renderGroupId: '',
  );

  final int sourceStartMs;
  final int sourceEndMs;
  final int effectSourceStartMs;
  final int effectSourceEndMs;
  final int silenceMs;
  final _EffectSettings effects;
  final String renderGroupId;

  bool get isSilence => silenceMs > 0;
  int get sourceDurationMs =>
      isSilence ? silenceMs : math.max(1, sourceEndMs - sourceStartMs);
  int get outputDurationMs => isSilence
      ? silenceMs
      : math.max(1, (sourceDurationMs / effects.speed).round());

  _TimelineClip copy({String? renderGroupId}) => _TimelineClip._(
    sourceStartMs: sourceStartMs,
    sourceEndMs: sourceEndMs,
    effectSourceStartMs: effectSourceStartMs,
    effectSourceEndMs: effectSourceEndMs,
    silenceMs: silenceMs,
    effects: effects,
    renderGroupId: renderGroupId ?? this.renderGroupId,
  );

  _TimelineClip copyWith({
    int? sourceStartMs,
    int? sourceEndMs,
    int? effectSourceStartMs,
    int? effectSourceEndMs,
    int? silenceMs,
    _EffectSettings? effects,
    String? renderGroupId,
  }) => _TimelineClip._(
    sourceStartMs: sourceStartMs ?? this.sourceStartMs,
    sourceEndMs: sourceEndMs ?? this.sourceEndMs,
    effectSourceStartMs: effectSourceStartMs ?? this.effectSourceStartMs,
    effectSourceEndMs: effectSourceEndMs ?? this.effectSourceEndMs,
    silenceMs: silenceMs ?? this.silenceMs,
    effects: effects ?? this.effects,
    renderGroupId: renderGroupId ?? this.renderGroupId,
  );

  List<_TimelineClip> splitAtOutput(int offsetMs) {
    final duration = outputDurationMs;
    if (offsetMs <= 0 || offsetMs >= duration) return [this];
    if (isSilence) {
      return [
        _TimelineClip.silence(offsetMs),
        _TimelineClip.silence(duration - offsetMs),
      ];
    }
    if (sourceDurationMs <= 1) return [this];

    final sourceDelta = (offsetMs * effects.speed).round().clamp(
      1,
      sourceDurationMs - 1,
    );
    // A split is only an edit boundary. Both children retain the exact effect
    // region and render lineage, so render-time coalescing reproduces the
    // unsplit audio until one child is explicitly changed.
    final leftEffects = effects;
    final rightEffects = effects;
    if (effects.reverse) {
      final boundary = sourceEndMs - sourceDelta;
      return [
        _TimelineClip._(
          sourceStartMs: boundary,
          sourceEndMs: sourceEndMs,
          effectSourceStartMs: effectSourceStartMs,
          effectSourceEndMs: effectSourceEndMs,
          silenceMs: 0,
          effects: leftEffects,
          renderGroupId: renderGroupId,
        ),
        _TimelineClip._(
          sourceStartMs: sourceStartMs,
          sourceEndMs: boundary,
          effectSourceStartMs: effectSourceStartMs,
          effectSourceEndMs: effectSourceEndMs,
          silenceMs: 0,
          effects: rightEffects,
          renderGroupId: renderGroupId,
        ),
      ];
    }
    final boundary = sourceStartMs + sourceDelta;
    return [
      _TimelineClip._(
        sourceStartMs: sourceStartMs,
        sourceEndMs: boundary,
        effectSourceStartMs: effectSourceStartMs,
        effectSourceEndMs: effectSourceEndMs,
        silenceMs: 0,
        effects: leftEffects,
        renderGroupId: renderGroupId,
      ),
      _TimelineClip._(
        sourceStartMs: boundary,
        sourceEndMs: sourceEndMs,
        effectSourceStartMs: effectSourceStartMs,
        effectSourceEndMs: effectSourceEndMs,
        silenceMs: 0,
        effects: rightEffects,
        renderGroupId: renderGroupId,
      ),
    ];
  }

  Map<String, Object?> toRenderMap(
    String sourcePath, {
    bool compactLocalDomain = false,
  }) => {
    if (isSilence)
      'silenceMs': silenceMs
    else ...{
      'path': sourcePath,
      'sourceStartMs': sourceStartMs,
      'sourceEndMs': sourceEndMs,
      'effectSourceStartMs': compactLocalDomain && !_requiresWholeEffectDomain
          ? sourceStartMs
          : effectSourceStartMs,
      'effectSourceEndMs': compactLocalDomain && !_requiresWholeEffectDomain
          ? sourceEndMs
          : effectSourceEndMs,
    },
    'gainDb': effects.gainDb,
    'fadeInMs': effects.fadeInMs,
    'fadeOutMs': effects.fadeOutMs,
    'reverse': effects.reverse,
    'speed': effects.speed,
    'preservePitch': effects.preservePitch,
    'normalizeTargetDb': effects.normalizeTargetDb,
    'channelMode': _channelModeWire(effects.channelMode),
    'crossfadeMs': 0,
  };

  bool get _requiresWholeEffectDomain =>
      effects.fadeInMs > 0 ||
      effects.fadeOutMs > 0 ||
      effects.normalizeTargetDb != null ||
      effects.reverse ||
      (effects.speed - 1).abs() >= 0.001;
}

List<_TimelineClip> _cloneTimelineForInsertion(List<_TimelineClip> clips) {
  final copiedGroups = <String, String>{};
  return [
    for (final clip in clips)
      if (clip.isSilence)
        clip.copy()
      else
        clip.copy(
          renderGroupId: copiedGroups.putIfAbsent(
            clip.renderGroupId,
            _newRenderGroupId,
          ),
        ),
  ];
}

List<_TimelineClip> _clipsWithEffects(
  List<_TimelineClip> clips,
  _EffectSettings effects,
) {
  final result = <_TimelineClip>[];
  for (final clip in clips) {
    if (clip.isSilence) {
      result.add(clip);
      continue;
    }
    final previous = result.lastOrNull;
    final sourceContiguous =
        previous != null &&
        !previous.isSilence &&
        previous.sourceEndMs == clip.sourceStartMs;
    if (sourceContiguous) {
      result[result.length - 1] = previous.copyWith(
        sourceStartMs: math.min(previous.sourceStartMs, clip.sourceStartMs),
        sourceEndMs: math.max(previous.sourceEndMs, clip.sourceEndMs),
        effectSourceStartMs: math.min(
          previous.sourceStartMs,
          clip.sourceStartMs,
        ),
        effectSourceEndMs: math.max(previous.sourceEndMs, clip.sourceEndMs),
        effects: effects,
      );
    } else {
      result.add(
        clip.copyWith(
          effectSourceStartMs: clip.sourceStartMs,
          effectSourceEndMs: clip.sourceEndMs,
          effects: effects,
          renderGroupId: _newRenderGroupId(),
        ),
      );
    }
  }
  return result;
}

List<_TimelineClip> _coalescedRenderClips(Iterable<_TimelineClip> clips) {
  final result = <_TimelineClip>[];
  for (final clip in clips) {
    if (result.isEmpty || !_areRenderSiblings(result.last, clip)) {
      result.add(clip);
      continue;
    }
    final previous = result.last;
    result[result.length - 1] = previous.copyWith(
      sourceStartMs: previous.effects.reverse
          ? clip.sourceStartMs
          : previous.sourceStartMs,
      sourceEndMs: previous.effects.reverse
          ? previous.sourceEndMs
          : clip.sourceEndMs,
    );
  }
  return result;
}

bool _areRenderSiblings(_TimelineClip first, _TimelineClip second) {
  if (first.isSilence || second.isSilence) return false;
  if (first.renderGroupId.isEmpty ||
      first.renderGroupId != second.renderGroupId ||
      first.effectSourceStartMs != second.effectSourceStartMs ||
      first.effectSourceEndMs != second.effectSourceEndMs ||
      first.effects != second.effects) {
    return false;
  }
  return first.effects.reverse
      ? first.sourceStartMs == second.sourceEndMs
      : first.sourceEndMs == second.sourceStartMs;
}

List<Map<String, Object?>> _renderMaps(
  Iterable<_TimelineClip> clips,
  String sourcePath, {
  bool compactLocalDomains = false,
}) => [
  for (final clip in _coalescedRenderClips(clips))
    clip.toRenderMap(sourcePath, compactLocalDomain: compactLocalDomains),
];

bool _sameRenderMaps(
  List<Map<String, Object?>> first,
  List<Map<String, Object?>> second,
) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    final left = first[index];
    final right = second[index];
    if (left.length != right.length) return false;
    for (final entry in left.entries) {
      if (!right.containsKey(entry.key) || right[entry.key] != entry.value) {
        return false;
      }
    }
  }
  return true;
}

class _TimelinePartition {
  const _TimelinePartition({
    required this.before,
    required this.selected,
    required this.after,
  });

  final List<_TimelineClip> before;
  final List<_TimelineClip> selected;
  final List<_TimelineClip> after;
}

int _timelineDuration(Iterable<_TimelineClip> clips) =>
    clips.fold(0, (duration, clip) => duration + clip.outputDurationMs);

List<_TimelineClip> _splitTimelineAt(
  List<_TimelineClip> clips,
  int positionMs,
) {
  final duration = _timelineDuration(clips);
  if (positionMs <= 0 || positionMs >= duration) return List.of(clips);
  final result = <_TimelineClip>[];
  var cursor = 0;
  var split = false;
  for (final clip in clips) {
    final end = cursor + clip.outputDurationMs;
    if (!split && positionMs > cursor && positionMs < end) {
      result.addAll(clip.splitAtOutput(positionMs - cursor));
      split = true;
    } else {
      result.add(clip);
    }
    cursor = end;
  }
  return result;
}

_TimelineClip? _sliceTimelineSource(
  _TimelineClip clip,
  int sourceOffsetStartMs,
  int sourceOffsetEndMs,
) {
  final start = sourceOffsetStartMs.clamp(0, clip.sourceDurationMs);
  final end = sourceOffsetEndMs.clamp(start, clip.sourceDurationMs);
  if (end <= start) return null;
  if (start == 0 && end == clip.sourceDurationMs) return clip;
  if (clip.effects.reverse) {
    return clip.copyWith(
      sourceStartMs: clip.sourceEndMs - end,
      sourceEndMs: clip.sourceEndMs - start,
    );
  }
  return clip.copyWith(
    sourceStartMs: clip.sourceStartMs + start,
    sourceEndMs: clip.sourceStartMs + end,
  );
}

// Slice each original positioned clip against the requested intersections.
// Classifying already-split children is unsafe because speed conversion can
// round a child by one output millisecond and move it into the wrong region.
_TimelinePartition _partitionTimeline(
  List<_TimelineClip> clips,
  int startMs,
  int endMs,
) {
  final duration = _timelineDuration(clips);
  final start = startMs.clamp(0, duration);
  final end = endMs.clamp(start, duration);
  final before = <_TimelineClip>[];
  final selected = <_TimelineClip>[];
  final after = <_TimelineClip>[];
  var cursor = 0;
  for (final clip in clips) {
    final clipDuration = clip.outputDurationMs;
    final clipEnd = cursor + clipDuration;
    final localStart = (start - cursor).clamp(0, clipDuration);
    final localEnd = (end - cursor).clamp(localStart, clipDuration);

    if (clip.isSilence) {
      if (localStart > 0) before.add(_TimelineClip.silence(localStart));
      if (localEnd > localStart) {
        selected.add(_TimelineClip.silence(localEnd - localStart));
      }
      if (localEnd < clipDuration) {
        after.add(_TimelineClip.silence(clipDuration - localEnd));
      }
      cursor = clipEnd;
      continue;
    }

    final hasBefore = localStart > 0;
    final hasSelected = localEnd > localStart;
    final hasAfter = localEnd < clipDuration;
    final requiredSlices =
        (hasBefore ? 1 : 0) + (hasSelected ? 1 : 0) + (hasAfter ? 1 : 0);
    final sourceDuration = clip.sourceDurationMs;
    var firstBoundary = (localStart * clip.effects.speed).round().clamp(
      0,
      sourceDuration,
    );
    var secondBoundary = (localEnd * clip.effects.speed).round().clamp(
      firstBoundary,
      sourceDuration,
    );

    if (sourceDuration >= requiredSlices) {
      firstBoundary = hasBefore
          ? firstBoundary.clamp(
              1,
              sourceDuration - (hasSelected ? 1 : 0) - (hasAfter ? 1 : 0),
            )
          : 0;
      if (!hasSelected) {
        secondBoundary = firstBoundary;
      } else if (!hasAfter) {
        secondBoundary = sourceDuration;
      } else {
        secondBoundary = secondBoundary.clamp(
          firstBoundary + 1,
          sourceDuration - 1,
        );
      }
    }

    final beforeSlice = _sliceTimelineSource(clip, 0, firstBoundary);
    if (beforeSlice != null) before.add(beforeSlice);
    final selectedSlice = _sliceTimelineSource(
      clip,
      firstBoundary,
      secondBoundary,
    );
    if (selectedSlice != null) selected.add(selectedSlice);
    final afterSlice = _sliceTimelineSource(
      clip,
      secondBoundary,
      sourceDuration,
    );
    if (afterSlice != null) after.add(afterSlice);

    cursor = clipEnd;
  }
  return _TimelinePartition(before: before, selected: selected, after: after);
}

List<int> _shiftMarkersForInsert(
  List<int> markers,
  int insertionMs,
  int durationMs,
) => [
  for (final marker in markers)
    marker >= insertionMs ? marker + durationMs : marker,
];

bool _sameIntList(List<int> first, List<int> second) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index] != second[index]) return false;
  }
  return true;
}

String _channelModeWire(String value) => switch (value) {
  'Mix to mono' => 'mono',
  'Left only' => 'left',
  'Right only' => 'right',
  _ => 'source',
};

String _channelModeLabel(editor.EditorChannelMode value) => switch (value) {
  editor.EditorChannelMode.monoMix => 'Mix to mono',
  editor.EditorChannelMode.left => 'Left only',
  editor.EditorChannelMode.right => 'Right only',
  editor.EditorChannelMode.original => 'Keep stereo',
};

editor.ClipEffects _publicEffects(_TimelineClip clip) {
  final effects = clip.effects;
  final mode = switch (effects.channelMode) {
    'Mix to mono' => editor.EditorChannelMode.monoMix,
    'Left only' => editor.EditorChannelMode.left,
    'Right only' => editor.EditorChannelMode.right,
    _ => editor.EditorChannelMode.original,
  };
  return editor.ClipEffects(
    gainDb: effects.gainDb,
    fadeInMs: effects.fadeInMs,
    fadeOutMs: effects.fadeOutMs,
    speed: effects.speed,
    preservePitch: effects.preservePitch,
    reversed: effects.reverse,
    channelMode: mode,
    normalizeTargetDb: effects.normalizeTargetDb,
  );
}

List<double> _composeEnvelope(
  List<double> sourceEnvelope,
  _EditorRecipe recipe,
  Track track,
) {
  if (sourceEnvelope.isEmpty || track.durationMs <= 0) return sourceEnvelope;
  final sourceBucketMs = track.durationMs / sourceEnvelope.length;
  // Keep the full timeline represented even for very long tracks. Increasing
  // the display bucket uniformly is preferable to truncating the tail.
  final outputBucketMs = math.max(
    math.max(10.0, sourceBucketMs),
    recipe.durationMs / 100000,
  );
  final result = <double>[];
  for (final clip in _coalescedRenderClips(recipe.clips)) {
    final count = math.max(1, (clip.outputDurationMs / outputBucketMs).round());
    if (clip.isSilence) {
      result.addAll(List<double>.filled(count, -60));
      continue;
    }
    var normalizationGainDb = 0.0;
    final normalizeTarget = clip.effects.normalizeTargetDb;
    if (normalizeTarget != null) {
      final firstIndex =
          (clip.effectSourceStartMs / track.durationMs * sourceEnvelope.length)
              .floor()
              .clamp(0, sourceEnvelope.length - 1);
      final lastIndex =
          (clip.effectSourceEndMs / track.durationMs * sourceEnvelope.length)
              .ceil()
              .clamp(firstIndex + 1, sourceEnvelope.length);
      var peakDb = -60.0;
      for (var index = firstIndex; index < lastIndex; index++) {
        peakDb = math.max(peakDb, sourceEnvelope[index]);
      }
      // Native normalization reaches the requested peak first, then applies
      // explicit gain. Mirror that order in the visual approximation.
      normalizationGainDb = normalizeTarget - peakDb;
    }
    for (var outputIndex = 0; outputIndex < count; outputIndex++) {
      final outputFraction = count <= 1 ? 0.5 : outputIndex / (count - 1);
      final sourceFraction = clip.effects.reverse
          ? 1 - outputFraction
          : outputFraction;
      final sourceTime =
          clip.sourceStartMs + clip.sourceDurationMs * sourceFraction;
      final sourceIndex =
          (sourceTime / track.durationMs * sourceEnvelope.length).floor().clamp(
            0,
            sourceEnvelope.length - 1,
          );
      var db =
          sourceEnvelope[sourceIndex] +
          clip.effects.gainDb +
          normalizationGainDb;
      final outputTime = clip.effects.reverse
          ? (clip.effectSourceEndMs - sourceTime) / clip.effects.speed
          : (sourceTime - clip.effectSourceStartMs) / clip.effects.speed;
      final effectDuration =
          (clip.effectSourceEndMs - clip.effectSourceStartMs) /
          clip.effects.speed;
      var multiplier = 1.0;
      if (clip.effects.fadeInMs > 0) {
        multiplier *= (outputTime / clip.effects.fadeInMs).clamp(0.0, 1.0);
      }
      if (clip.effects.fadeOutMs > 0) {
        multiplier *= ((effectDuration - outputTime) / clip.effects.fadeOutMs)
            .clamp(0.0, 1.0);
      }
      if (multiplier <= 0.001) {
        db = -60;
      } else {
        db += 20 * math.log(multiplier) / math.ln10;
      }
      result.add(db.clamp(-60.0, 6.0).toDouble());
    }
  }
  return result;
}

bool _clipsCanJoin(_TimelineClip first, _TimelineClip second) {
  if (first.isSilence || second.isSilence) {
    return first.isSilence && second.isSilence;
  }
  if (first.renderGroupId.isEmpty ||
      first.renderGroupId != second.renderGroupId ||
      first.effectSourceStartMs != second.effectSourceStartMs ||
      first.effectSourceEndMs != second.effectSourceEndMs ||
      first.effects != second.effects) {
    return false;
  }
  return first.effects.reverse
      ? first.sourceStartMs == second.sourceEndMs
      : first.sourceEndMs == second.sourceStartMs;
}

_TimelineClip _joinClips(_TimelineClip first, _TimelineClip second) {
  if (first.isSilence && second.isSilence) {
    return _TimelineClip.silence(first.silenceMs + second.silenceMs);
  }
  return _TimelineClip._(
    sourceStartMs: math.min(first.sourceStartMs, second.sourceStartMs),
    sourceEndMs: math.max(first.sourceEndMs, second.sourceEndMs),
    effectSourceStartMs: first.effectSourceStartMs,
    effectSourceEndMs: first.effectSourceEndMs,
    silenceMs: 0,
    effects: first.effects,
    renderGroupId: first.renderGroupId,
  );
}

class _ClipArrangementSheet extends StatefulWidget {
  const _ClipArrangementSheet({required this.clips});

  final List<_TimelineClip> clips;

  @override
  State<_ClipArrangementSheet> createState() => _ClipArrangementSheetState();
}

class _ClipArrangementSheetState extends State<_ClipArrangementSheet> {
  late List<_TimelineClip> _clips;

  @override
  void initState() {
    super.initState();
    _clips = List.of(widget.clips);
  }

  bool get _hasJoinable {
    for (var index = 0; index < _clips.length - 1; index++) {
      if (_clipsCanJoin(_clips[index], _clips[index + 1])) return true;
    }
    return false;
  }

  void _joinCompatible() {
    final joined = <_TimelineClip>[];
    for (final clip in _clips) {
      if (joined.isNotEmpty && _clipsCanJoin(joined.last, clip)) {
        joined[joined.length - 1] = _joinClips(joined.last, clip);
      } else {
        joined.add(clip);
      }
    }
    setState(() => _clips = joined);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: sheetInsets(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Arrange clips',
            style: TextStyle(
              color: theme.ink,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Drag clips into output order. Compatible neighboring pieces can be joined without re-encoding the draft.',
            style: TextStyle(color: theme.inkMuted, fontSize: 13),
          ),
          const SizedBox(height: 12),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: math.min(420, MediaQuery.sizeOf(context).height * 0.5),
            ),
            child: ReorderableListView.builder(
              shrinkWrap: true,
              buildDefaultDragHandles: false,
              itemCount: _clips.length,
              onReorder: (oldIndex, newIndex) {
                setState(() {
                  if (newIndex > oldIndex) newIndex--;
                  final clip = _clips.removeAt(oldIndex);
                  _clips.insert(newIndex, clip);
                });
              },
              itemBuilder: (context, index) {
                final clip = _clips[index];
                return ListTile(
                  key: ValueKey('clip-${identityHashCode(clip)}'),
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor: theme.accent.withValues(alpha: 0.10),
                    foregroundColor: theme.accent,
                    child: Icon(
                      clip.isSilence ? Icons.space_bar : Icons.graphic_eq,
                      size: 19,
                    ),
                  ),
                  title: Text(
                    clip.isSilence
                        ? 'Silence'
                        : '${_formatPrecise(clip.sourceStartMs)}–${_formatPrecise(clip.sourceEndMs)}',
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontSize: 13.5),
                  ),
                  subtitle: Text(
                    '${_formatPrecise(clip.outputDurationMs)} output'
                    '${clip.effects.speed == 1 ? '' : ' · ${clip.effects.speed.toStringAsFixed(2)}×'}',
                    textDirection: TextDirection.ltr,
                    style: TextStyle(color: theme.inkMuted, fontSize: 11.5),
                  ),
                  trailing: ReorderableDragStartListener(
                    index: index,
                    child: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Icon(Icons.drag_handle),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _hasJoinable ? _joinCompatible : null,
                icon: const Icon(Icons.merge_type),
                label: const Text('Join neighbors'),
              ),
              const Spacer(),
              FilledButton.icon(
                onPressed: () => Navigator.pop(context, _clips),
                icon: const Icon(Icons.check),
                label: const Text('Apply order'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    super.key,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
    this.emphasized = false,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onPressed;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 71,
        height: 62,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: emphasized
                  ? theme.accent.withValues(alpha: 0.10)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 21,
                  color: emphasized ? theme.accent : theme.inkMuted,
                ),
                const SizedBox(height: 5),
                Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    color: emphasized ? theme.accent : theme.ink,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TransportBar extends StatelessWidget {
  const _TransportBar({
    required this.positionMs,
    required this.durationMs,
    required this.previewStatus,
    required this.preparing,
    required this.preparationProgress,
    required this.preparationStage,
    required this.onPlayPause,
    required this.onBack,
    required this.onForward,
  });

  final int positionMs;
  final int durationMs;
  final _SelectionPreviewStatus previewStatus;
  final bool preparing;
  final double preparationProgress;
  final String? preparationStage;
  final VoidCallback onPlayPause;
  final VoidCallback onBack;
  final VoidCallback onForward;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final playing = previewStatus == _SelectionPreviewStatus.playing;
    final playbackLabel = preparing
        ? 'Preparing edited preview'
        : switch (previewStatus) {
            _SelectionPreviewStatus.playing => 'Pause preview',
            _SelectionPreviewStatus.paused => 'Resume preview',
            _SelectionPreviewStatus.stopped => 'Play selection',
          };
    return Material(
      color: theme.surface2,
      shape: Border(top: BorderSide(color: theme.hairline)),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: preparing ? 98 : 76,
          child: Column(
            children: [
              if (preparing) ...[
                LinearProgressIndicator(
                  value: preparationProgress > 0
                      ? preparationProgress.clamp(0.0, 1.0)
                      : null,
                  minHeight: 3,
                ),
                const SizedBox(height: 4),
                Text(
                  '${preparationStage ?? 'Preparing preview'}'
                  '${preparationProgress > 0 ? ' · ${(preparationProgress * 100).round()}%' : ''}',
                  semanticsLabel:
                      '${preparationStage ?? 'Preparing preview'} '
                      '${(preparationProgress * 100).round()} percent',
                  style: TextStyle(color: theme.inkMuted, fontSize: 11.5),
                ),
              ],
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Text(
                        _formatTransportTime(positionMs, durationMs),
                        key: const Key('audioEditorTransportPosition'),
                        semanticsLabel: _formatPrecise(positionMs),
                        textAlign: TextAlign.end,
                        textDirection: TextDirection.ltr,
                        maxLines: 1,
                        style: TextStyle(
                          color: theme.ink,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    IconButton(
                      key: const Key('audioEditorBackButton'),
                      tooltip: 'Back 5 seconds',
                      onPressed: onBack,
                      icon: const Icon(Icons.replay_5),
                    ),
                    const SizedBox(width: 4),
                    Semantics(
                      button: true,
                      label: playbackLabel,
                      child: IconButton.filled(
                        key: const Key('audioEditorPlayButton'),
                        iconSize: 28,
                        tooltip: playbackLabel,
                        onPressed: preparing ? null : onPlayPause,
                        icon: preparing
                            ? const SizedBox(
                                width: 24,
                                height: 24,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(playing ? Icons.pause : Icons.play_arrow),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      key: const Key('audioEditorForwardButton'),
                      tooltip: 'Forward 5 seconds',
                      onPressed: onForward,
                      icon: const Icon(Icons.forward_5),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _formatTransportTime(durationMs, durationMs),
                        key: const Key('audioEditorTransportDuration'),
                        semanticsLabel: _formatPrecise(durationMs),
                        textDirection: TextDirection.ltr,
                        maxLines: 1,
                        style: TextStyle(
                          color: theme.inkMuted,
                          fontSize: 13,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PreciseTimeButton extends StatelessWidget {
  const _PreciseTimeButton({
    super.key,
    required this.label,
    required this.milliseconds,
    required this.maxMilliseconds,
    required this.onChanged,
    this.minMilliseconds = 0,
  });

  final String label;
  final int milliseconds;
  final int minMilliseconds;
  final int maxMilliseconds;
  final ValueChanged<int> onChanged;

  Future<void> _open(BuildContext context) async {
    final result = await showDialog<int>(
      context: context,
      builder: (_) => _TimecodeDialog(
        label: label,
        milliseconds: milliseconds,
        minMilliseconds: minMilliseconds,
        maxMilliseconds: maxMilliseconds,
      ),
    );
    if (result != null) onChanged(result);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      label: '$label time ${_formatPrecise(milliseconds)}',
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _open(context),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: theme.paper,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: theme.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(color: theme.inkMuted, fontSize: 10.5),
              ),
              const SizedBox(height: 3),
              Text(
                _formatPrecise(milliseconds),
                maxLines: 1,
                textDirection: TextDirection.ltr,
                style: TextStyle(
                  color: theme.ink,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReadOnlyTime extends StatelessWidget {
  const _ReadOnlyTime({required this.label, required this.milliseconds});

  final String label;
  final int milliseconds;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: theme.paper.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: theme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: theme.inkMuted, fontSize: 10.5)),
          const SizedBox(height: 3),
          Text(
            _formatPrecise(milliseconds),
            maxLines: 1,
            textDirection: TextDirection.ltr,
            style: TextStyle(
              color: theme.inkMuted,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _TimecodeDialog extends StatefulWidget {
  const _TimecodeDialog({
    required this.label,
    required this.milliseconds,
    required this.minMilliseconds,
    required this.maxMilliseconds,
  });

  final String label;
  final int milliseconds;
  final int minMilliseconds;
  final int maxMilliseconds;

  @override
  State<_TimecodeDialog> createState() => _TimecodeDialogState();
}

class _TimecodeDialogState extends State<_TimecodeDialog> {
  late final TextEditingController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: _formatPrecise(widget.milliseconds),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _parseTimecode(_controller.text);
    if (value == null) {
      setState(() => _error = 'Use HH:MM:SS.mmm');
      return;
    }
    if (value < widget.minMilliseconds || value > widget.maxMilliseconds) {
      setState(
        () => _error =
            'Enter ${_formatPrecise(widget.minMilliseconds)} to ${_formatPrecise(widget.maxMilliseconds)}',
      );
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Set ${widget.label.toLowerCase()} time'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.datetime,
        textInputAction: TextInputAction.done,
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(r'[0-9:.]')),
        ],
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: 'HH:MM:SS.mmm',
          errorText: _error,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Set')),
      ],
    );
  }
}

const Object _unsetNormalizeTarget = Object();

class _EffectSettings {
  const _EffectSettings({
    this.gainDb = 0,
    this.fadeInMs = 0,
    this.fadeOutMs = 0,
    this.speed = 1,
    this.preservePitch = true,
    this.channelMode = 'Keep stereo',
    this.reverse = false,
    this.normalizeTargetDb,
  });

  final double gainDb;
  final int fadeInMs;
  final int fadeOutMs;
  final double speed;
  final bool preservePitch;
  final String channelMode;
  final bool reverse;
  final double? normalizeTargetDb;

  bool get isNeutral =>
      gainDb == 0 &&
      fadeInMs == 0 &&
      fadeOutMs == 0 &&
      speed == 1 &&
      channelMode == 'Keep stereo' &&
      !reverse &&
      normalizeTargetDb == null;

  _EffectSettings copyWith({
    double? gainDb,
    int? fadeInMs,
    int? fadeOutMs,
    double? speed,
    bool? preservePitch,
    String? channelMode,
    bool? reverse,
    Object? normalizeTargetDb = _unsetNormalizeTarget,
  }) => _EffectSettings(
    gainDb: gainDb ?? this.gainDb,
    fadeInMs: fadeInMs ?? this.fadeInMs,
    fadeOutMs: fadeOutMs ?? this.fadeOutMs,
    speed: speed ?? this.speed,
    preservePitch: preservePitch ?? this.preservePitch,
    channelMode: channelMode ?? this.channelMode,
    reverse: reverse ?? this.reverse,
    normalizeTargetDb: identical(normalizeTargetDb, _unsetNormalizeTarget)
        ? this.normalizeTargetDb
        : normalizeTargetDb as double?,
  );

  @override
  bool operator ==(Object other) =>
      other is _EffectSettings &&
      other.gainDb == gainDb &&
      other.fadeInMs == fadeInMs &&
      other.fadeOutMs == fadeOutMs &&
      other.speed == speed &&
      other.preservePitch == preservePitch &&
      other.channelMode == channelMode &&
      other.reverse == reverse &&
      other.normalizeTargetDb == normalizeTargetDb;

  @override
  int get hashCode => Object.hash(
    gainDb,
    fadeInMs,
    fadeOutMs,
    speed,
    preservePitch,
    channelMode,
    reverse,
    normalizeTargetDb,
  );
}

class _EffectsSheet extends StatefulWidget {
  const _EffectsSheet({required this.initial});

  final _EffectSettings initial;

  @override
  State<_EffectsSheet> createState() => _EffectsSheetState();
}

class _EffectsSheetState extends State<_EffectsSheet> {
  late double _gain;
  late double _speed;
  late double _fadeInSeconds;
  late double _fadeOutSeconds;
  late bool _preservePitch;
  late bool _reverse;
  late String _channelMode;
  late double? _normalizeTargetDb;

  @override
  void initState() {
    super.initState();
    _gain = widget.initial.gainDb;
    _speed = widget.initial.speed;
    _fadeInSeconds = widget.initial.fadeInMs / 1000;
    _fadeOutSeconds = widget.initial.fadeOutMs / 1000;
    _preservePitch = widget.initial.preservePitch;
    _reverse = widget.initial.reverse;
    _channelMode = widget.initial.channelMode;
    _normalizeTargetDb = widget.initial.normalizeTargetDb;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: sheetInsets(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Selection effects',
            style: TextStyle(
              color: theme.ink,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Effects stay editable and are rendered in preview and export.',
            style: TextStyle(color: theme.inkMuted, fontSize: 13),
          ),
          const SizedBox(height: 18),
          _LabeledSlider(
            label: 'Gain',
            valueLabel:
                '${_gain >= 0 ? '+' : ''}${_gain.toStringAsFixed(1)} dB',
            value: _gain,
            min: -24,
            max: 24,
            divisions: 96,
            onChanged: (value) => setState(() => _gain = value),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Peak normalize'),
            subtitle: const Text('Raise or lower the peak to a safe target'),
            value: _normalizeTargetDb != null,
            onChanged: (value) =>
                setState(() => _normalizeTargetDb = value ? -1 : null),
          ),
          if (_normalizeTargetDb case final target?)
            _LabeledSlider(
              label: 'Normalize target',
              valueLabel: '${target.toStringAsFixed(1)} dBFS',
              value: target,
              min: -12,
              max: 0,
              divisions: 24,
              onChanged: (value) => setState(() => _normalizeTargetDb = value),
            ),
          _LabeledSlider(
            label: 'Fade in',
            valueLabel: '${_fadeInSeconds.toStringAsFixed(1)} s',
            value: _fadeInSeconds,
            min: 0,
            max: 10,
            divisions: 100,
            onChanged: (value) => setState(() => _fadeInSeconds = value),
          ),
          _LabeledSlider(
            label: 'Fade out',
            valueLabel: '${_fadeOutSeconds.toStringAsFixed(1)} s',
            value: _fadeOutSeconds,
            min: 0,
            max: 10,
            divisions: 100,
            onChanged: (value) => setState(() => _fadeOutSeconds = value),
          ),
          _LabeledSlider(
            key: const Key('audioEditorSpeedSlider'),
            label: 'Speed',
            valueLabel: '${_speed.toStringAsFixed(2)}×',
            value: _speed,
            min: 0.5,
            max: 2,
            divisions: 30,
            onChanged: (value) => setState(() => _speed = value),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Preserve pitch'),
            subtitle: const Text(
              'Keep voices and music at their original pitch',
            ),
            value: _preservePitch,
            onChanged: (value) => setState(() => _preservePitch = value),
          ),
          DropdownButtonFormField<String>(
            initialValue: _channelMode,
            decoration: const InputDecoration(labelText: 'Channels'),
            items: const [
              DropdownMenuItem(
                value: 'Keep stereo',
                child: Text('Keep stereo'),
              ),
              DropdownMenuItem(
                value: 'Mix to mono',
                child: Text('Mix to mono'),
              ),
              DropdownMenuItem(
                value: 'Left only',
                child: Text('Left channel only'),
              ),
              DropdownMenuItem(
                value: 'Right only',
                child: Text('Right channel only'),
              ),
            ],
            onChanged: (value) => setState(() => _channelMode = value!),
          ),
          if (_channelMode != 'Keep stereo') ...[
            const SizedBox(height: 6),
            Text(
              'The waveform is an approximate mono overview; the selected channel is exact in preview and export.',
              style: TextStyle(color: theme.inkMuted, fontSize: 12),
            ),
          ],
          const SizedBox(height: 8),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Reverse selection'),
            value: _reverse,
            onChanged: (value) => setState(() => _reverse = value),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: () => setState(() {
                  _gain = 0;
                  _speed = 1;
                  _fadeInSeconds = 0;
                  _fadeOutSeconds = 0;
                  _preservePitch = true;
                  _channelMode = 'Keep stereo';
                  _reverse = false;
                  _normalizeTargetDb = null;
                }),
                child: const Text('Reset effects'),
              ),
              FilledButton.icon(
                onPressed: () => Navigator.pop(
                  context,
                  _EffectSettings(
                    gainDb: _gain,
                    fadeInMs: (_fadeInSeconds * 1000).round(),
                    fadeOutMs: (_fadeOutSeconds * 1000).round(),
                    speed: _speed,
                    preservePitch: _preservePitch,
                    channelMode: _channelMode,
                    reverse: _reverse,
                    normalizeTargetDb: _normalizeTargetDb,
                  ),
                ),
                icon: const Icon(Icons.check),
                label: const Text('Apply to selection'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LabeledSlider extends StatelessWidget {
  const _LabeledSlider({
    super.key,
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            const Spacer(),
            Text(valueLabel, textDirection: TextDirection.ltr),
          ],
        ),
        Slider(
          value: value,
          min: min,
          max: max,
          divisions: divisions,
          label: valueLabel,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _MetadataDraft {
  const _MetadataDraft({
    required this.title,
    required this.artist,
    required this.album,
    this.albumArtist = '',
    this.genre = '',
    this.year = '',
    this.comment = '',
    this.trackNumber = 0,
    this.discNumber = 0,
    this.artworkPath,
    this.removeArtwork = false,
  });

  final String title;
  final String artist;
  final String album;
  final String albumArtist;
  final String genre;
  final String year;
  final String comment;
  final int trackNumber;
  final int discNumber;
  final String? artworkPath;
  final bool removeArtwork;
}

class _MetadataSheet extends StatefulWidget {
  const _MetadataSheet({required this.initial});

  final _MetadataDraft initial;

  @override
  State<_MetadataSheet> createState() => _MetadataSheetState();
}

class _MetadataSheetState extends State<_MetadataSheet> {
  late final TextEditingController _title;
  late final TextEditingController _artist;
  late final TextEditingController _album;
  late final TextEditingController _albumArtist;
  late final TextEditingController _genre;
  late final TextEditingController _year;
  late final TextEditingController _track;
  late final TextEditingController _disc;
  late final TextEditingController _comment;
  String? _artworkPath;
  bool _choosingArtwork = false;
  bool _removeArtwork = false;
  bool _saved = false;
  final Set<String> _createdArtworkPaths = {};

  @override
  void initState() {
    super.initState();
    final value = widget.initial;
    _title = TextEditingController(text: value.title);
    _artist = TextEditingController(text: value.artist);
    _album = TextEditingController(text: value.album);
    _albumArtist = TextEditingController(text: value.albumArtist);
    _genre = TextEditingController(text: value.genre);
    _year = TextEditingController(text: value.year);
    _track = TextEditingController(
      text: value.trackNumber > 0 ? '${value.trackNumber}' : '',
    );
    _disc = TextEditingController(
      text: value.discNumber > 0 ? '${value.discNumber}' : '',
    );
    _comment = TextEditingController(text: value.comment);
    _artworkPath = value.artworkPath;
    _removeArtwork = value.removeArtwork;
  }

  Future<void> _chooseArtwork() async {
    if (_choosingArtwork) return;
    setState(() => _choosingArtwork = true);
    String? pendingPath;
    try {
      final services = AppScope.of(context);
      final document = await services.library.saf.pickImageFile();
      if (document == null || !mounted) return;
      if (document.sizeBytes > 10 * 1024 * 1024) {
        showSnack(
          context,
          'Cover artwork must be 10 MB or smaller',
          isError: true,
        );
        return;
      }
      final base =
          '${services.library.audioDir}/editor_art_${DateTime.now().microsecondsSinceEpoch}';
      final temporaryPath = '$base.image';
      pendingPath = temporaryPath;
      await services.library.saf.copyDocumentToFile(
        document.uri,
        temporaryPath,
      );
      final file = File(temporaryPath);
      if (!await file.exists()) {
        throw Exception('The selected image could not be copied');
      }
      if (await file.length() > 10 * 1024 * 1024) {
        await file.delete();
        pendingPath = null;
        if (mounted) {
          showSnack(
            context,
            'Cover artwork must be 10 MB or smaller',
            isError: true,
          );
        }
        return;
      }
      final bytes = await file.readAsBytes();
      final extension = _sniffArtworkExtension(bytes);
      if (extension == null) {
        await file.delete();
        pendingPath = null;
        if (mounted) {
          showSnack(
            context,
            'Choose a JPEG, PNG, or WebP image',
            isError: true,
          );
        }
        return;
      }
      final path = '$base.$extension';
      await file.rename(path);
      pendingPath = path;
      if (!mounted) return;
      final previous = _artworkPath;
      if (previous != null && _createdArtworkPaths.remove(previous)) {
        unawaited(_deleteFileQuietly(previous));
      }
      _createdArtworkPaths.add(path);
      pendingPath = null;
      setState(() {
        _artworkPath = path;
        _removeArtwork = false;
      });
    } catch (_) {
      if (mounted) {
        showSnack(context, 'Could not import cover artwork', isError: true);
      }
    } finally {
      if (pendingPath case final path?) {
        await _deleteFileQuietly(path);
      }
      if (mounted) setState(() => _choosingArtwork = false);
    }
  }

  @override
  void dispose() {
    for (final controller in [
      _title,
      _artist,
      _album,
      _albumArtist,
      _genre,
      _year,
      _track,
      _disc,
      _comment,
    ]) {
      controller.dispose();
    }
    if (!_saved) {
      for (final path in _createdArtworkPaths) {
        unawaited(_deleteFileQuietly(path));
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: sheetInsets(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Track metadata',
            style: TextStyle(
              color: theme.ink,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _title,
            decoration: const InputDecoration(labelText: 'Title'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _artist,
            decoration: const InputDecoration(labelText: 'Artist'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _album,
            decoration: const InputDecoration(labelText: 'Album'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _albumArtist,
            decoration: const InputDecoration(labelText: 'Album artist'),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _genre,
                  decoration: const InputDecoration(labelText: 'Genre'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _year,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Year'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _track,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Track number'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _disc,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Disc number'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _comment,
            maxLines: 2,
            decoration: const InputDecoration(labelText: 'Comment'),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 64,
                  height: 64,
                  child: _artworkPath == null
                      ? ColoredBox(
                          color: theme.paper,
                          child: Icon(
                            Icons.image_outlined,
                            color: theme.inkMuted,
                          ),
                        )
                      : Image.file(
                          File(_artworkPath!),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => ColoredBox(
                            color: theme.paper,
                            child: Icon(
                              Icons.broken_image_outlined,
                              color: theme.inkMuted,
                            ),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Cover artwork',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _removeArtwork
                          ? 'Artwork will be removed from MP3 exports'
                          : _artworkPath == null
                          ? 'Use source artwork when available'
                          : 'Custom artwork will be embedded in MP3 exports',
                      style: TextStyle(color: theme.inkMuted, fontSize: 12),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton.icon(
                          onPressed: _choosingArtwork ? null : _chooseArtwork,
                          icon: _choosingArtwork
                              ? const SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.add_photo_alternate_outlined),
                          label: Text(
                            _artworkPath == null ? 'Choose' : 'Replace',
                          ),
                        ),
                        if (_artworkPath != null)
                          TextButton(
                            onPressed: () {
                              final previous = _artworkPath;
                              if (previous != null &&
                                  _createdArtworkPaths.remove(previous)) {
                                unawaited(_deleteFileQuietly(previous));
                              }
                              setState(() {
                                _artworkPath = null;
                                _removeArtwork = true;
                              });
                            },
                            child: const Text('Remove'),
                          ),
                        if (_artworkPath == null && _removeArtwork)
                          TextButton(
                            onPressed: () =>
                                setState(() => _removeArtwork = false),
                            child: const Text('Use original'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () {
                _saved = true;
                Navigator.pop(
                  context,
                  _MetadataDraft(
                    title: _title.text.trim(),
                    artist: _artist.text.trim(),
                    album: _album.text.trim(),
                    albumArtist: _albumArtist.text.trim(),
                    genre: _genre.text.trim(),
                    year: _year.text.trim(),
                    trackNumber: int.tryParse(_track.text) ?? 0,
                    discNumber: int.tryParse(_disc.text) ?? 0,
                    comment: _comment.text.trim(),
                    artworkPath: _artworkPath,
                    removeArtwork: _removeArtwork,
                  ),
                );
              },
              icon: const Icon(Icons.check),
              label: const Text('Save metadata'),
            ),
          ),
        ],
      ),
    );
  }
}

enum _ExportFormat { mp3, wav }

class _ExportSettings {
  const _ExportSettings({
    this.format = _ExportFormat.mp3,
    this.bitrateKbps = 320,
    this.exportParts = false,
    this.fileName = 'track',
    this.legacyId3 = true,
  });

  final _ExportFormat format;
  final int bitrateKbps;
  final bool exportParts;
  final String fileName;
  final bool legacyId3;
}

class _MarkerSheetResult {
  const _MarkerSheetResult({required this.markersMs, this.seekMs});

  final List<int> markersMs;
  final int? seekMs;
}

class _MarkerManagerSheet extends StatefulWidget {
  const _MarkerManagerSheet({
    required this.markersMs,
    required this.durationMs,
  });

  final List<int> markersMs;
  final int durationMs;

  @override
  State<_MarkerManagerSheet> createState() => _MarkerManagerSheetState();
}

class _MarkerManagerSheetState extends State<_MarkerManagerSheet> {
  late List<int> _markers;

  @override
  void initState() {
    super.initState();
    _markers = List<int>.of(widget.markersMs)..sort();
  }

  Future<void> _editMarker(int value) async {
    final next = await showDialog<int>(
      context: context,
      builder: (_) => _TimecodeDialog(
        label: 'Marker',
        milliseconds: value,
        minMilliseconds: 0,
        maxMilliseconds: widget.durationMs,
      ),
    );
    if (next == null || !mounted) return;
    setState(() {
      _markers = {..._markers.where((marker) => marker != value), next}.toList()
        ..sort();
    });
  }

  void _finish({int? seekMs}) {
    Navigator.pop(
      context,
      _MarkerSheetResult(
        markersMs: List.unmodifiable(_markers),
        seekMs: seekMs,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: sheetInsets(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Markers',
            style: TextStyle(
              color: theme.ink,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Tap a marker to seek, or edit its exact time for split exports.',
            style: TextStyle(color: theme.inkMuted, fontSize: 13),
          ),
          const SizedBox(height: 12),
          if (_markers.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text(
                  'No markers yet',
                  style: TextStyle(color: theme.inkMuted),
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: math.min(
                  420,
                  MediaQuery.sizeOf(context).height * 0.52,
                ),
              ),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _markers.length,
                itemBuilder: (context, index) {
                  final marker = _markers[index];
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    onTap: () => _finish(seekMs: marker),
                    leading: CircleAvatar(
                      backgroundColor: theme.accent.withValues(alpha: 0.1),
                      foregroundColor: theme.accent,
                      child: Text('${index + 1}'),
                    ),
                    title: Text('Marker ${index + 1}'),
                    subtitle: Text(
                      _formatPrecise(marker),
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Edit marker time',
                          onPressed: () => _editMarker(marker),
                          icon: const Icon(Icons.edit_outlined),
                        ),
                        IconButton(
                          tooltip: 'Delete marker',
                          onPressed: () => setState(
                            () => _markers.removeWhere(
                              (candidate) => candidate == marker,
                            ),
                          ),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          const SizedBox(height: 14),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton.icon(
              onPressed: _finish,
              icon: const Icon(Icons.check),
              label: const Text('Apply markers'),
            ),
          ),
        ],
      ),
    );
  }
}

class _ExportSheet extends StatefulWidget {
  const _ExportSheet({
    required this.track,
    required this.initial,
    required this.hasMarkers,
  });

  final Track track;
  final _ExportSettings initial;
  final bool hasMarkers;

  @override
  State<_ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<_ExportSheet> {
  late _ExportFormat _format;
  late bool _parts;
  late bool _legacyId3;
  late final TextEditingController _fileName;

  @override
  void initState() {
    super.initState();
    _format = widget.track.isMp3 ? _ExportFormat.mp3 : widget.initial.format;
    _parts = widget.initial.exportParts && widget.hasMarkers;
    _legacyId3 = widget.initial.legacyId3;
    _fileName = TextEditingController(text: widget.initial.fileName);
  }

  @override
  void dispose() {
    _fileName.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final library = AppScope.of(context).library;
    final nameError = library.validateExportBaseName(
      widget.track,
      _fileName.text,
      _format.name,
    );
    return SingleChildScrollView(
      padding: sheetInsets(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Export new audio',
            style: TextStyle(
              color: theme.ink,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Icon(Icons.shield_outlined, size: 16, color: theme.success),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'A new file is created. ${widget.track.title} stays unchanged.',
                  style: TextStyle(color: theme.inkMuted, fontSize: 13),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          if (widget.track.isMp3)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.speed),
              title: const Text('Original MP3 quality'),
              subtitle: const Text(
                'Simple edits copy the original frames without conversion.',
              ),
            )
          else ...[
            Text(
              'This source must be converted to create an edited file.',
              style: TextStyle(color: theme.inkMuted, fontSize: 13),
            ),
            const SizedBox(height: 10),
            SegmentedButton<_ExportFormat>(
              segments: const [
                ButtonSegment(
                  value: _ExportFormat.mp3,
                  label: Text('MP3'),
                  icon: Icon(Icons.audio_file),
                ),
                ButtonSegment(
                  value: _ExportFormat.wav,
                  label: Text('WAV'),
                  icon: Icon(Icons.graphic_eq),
                ),
              ],
              selected: {_format},
              onSelectionChanged: (value) =>
                  setState(() => _format = value.single),
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _fileName,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Output file name',
              suffixText: _format == _ExportFormat.mp3 ? '.mp3' : '.wav',
              errorText: nameError,
            ),
          ),
          if (widget.hasMarkers)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Export marker regions as parts'),
              subtitle: const Text('Creates sequentially numbered files'),
              value: _parts,
              onChanged: (value) => setState(() => _parts = value),
            ),
          if (_format == _ExportFormat.mp3)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Legacy player compatibility'),
              subtitle: const Text('Write an ID3v1.1 metadata trailer'),
              value: _legacyId3,
              onChanged: (value) => setState(() => _legacyId3 = value),
            ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.paper,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: theme.hairline),
            ),
            child: Text(
              _format == _ExportFormat.mp3
                  ? _legacyId3
                        ? 'MP3 exports include ID3v2.3 metadata plus an ID3v1.1 trailer for legacy players.'
                        : 'MP3 exports include Unicode ID3v2.3 metadata.'
                  : 'WAV exports are uncompressed 16-bit PCM masters. Metadata remains in the library record.',
              style: TextStyle(
                color: theme.inkMuted,
                fontSize: 12.5,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const Key('audioEditorStartExportButton'),
              onPressed: nameError != null
                  ? null
                  : () => Navigator.pop(
                      context,
                      _ExportSettings(
                        format: _format,
                        bitrateKbps: widget.initial.bitrateKbps,
                        exportParts: _parts,
                        fileName: sanitizeFileName(_fileName.text),
                        legacyId3: _legacyId3,
                      ),
                    ),
              icon: const Icon(Icons.ios_share),
              label: Text(_parts ? 'Export parts' : 'Export new file'),
            ),
          ),
        ],
      ),
    );
  }
}

class _InsertSilenceSheet extends StatefulWidget {
  const _InsertSilenceSheet();

  @override
  State<_InsertSilenceSheet> createState() => _InsertSilenceSheetState();
}

class _InsertSilenceSheetState extends State<_InsertSilenceSheet> {
  double _seconds = 1;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: sheetInsets(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Insert silence',
            style: TextStyle(
              color: theme.ink,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 14),
          _LabeledSlider(
            label: 'Duration',
            valueLabel: '${_seconds.toStringAsFixed(1)} seconds',
            value: _seconds,
            min: 0.1,
            max: 30,
            divisions: 299,
            onChanged: (value) => setState(() => _seconds = value),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () =>
                  Navigator.pop(context, (_seconds * 1000).round()),
              icon: const Icon(Icons.add),
              label: const Text('Insert at playhead'),
            ),
          ),
        ],
      ),
    );
  }
}

class _EditorHelpSheet extends StatelessWidget {
  const _EditorHelpSheet();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const items = [
      (Icons.touch_app_outlined, 'Tap', 'Move the playhead'),
      (Icons.swipe, 'Drag', 'Pan across a zoomed waveform'),
      (Icons.pinch, 'Pinch', 'Zoom around your fingers'),
      (Icons.drag_handle, 'Selection handles', 'Set precise in and out points'),
    ];
    return Padding(
      padding: sheetInsets(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Editor gestures',
            style: TextStyle(
              color: theme.ink,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 14),
          for (final item in items)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(item.$1, color: theme.accent),
              title: Text(item.$2),
              subtitle: Text(item.$3),
            ),
        ],
      ),
    );
  }
}

String _previewStageLabel(String? stage) {
  final value = stage?.trim().toLowerCase();
  return switch (value) {
    'decoding' => 'Decoding selection',
    'rendering' => 'Rendering project',
    'encoding' => 'Encoding preview',
    'finalizing' => 'Finalizing preview',
    _ => 'Preparing preview',
  };
}

String _formatPrecise(int milliseconds) {
  final value = math.max(0, milliseconds);
  final hours = value ~/ 3600000;
  final minutes = (value ~/ 60000).remainder(60);
  final seconds = (value ~/ 1000).remainder(60);
  final millis = value.remainder(1000);
  return '${hours.toString().padLeft(2, '0')}:'
      '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}.'
      '${millis.toString().padLeft(3, '0')}';
}

String _formatTransportTime(int milliseconds, int durationMs) {
  final precise = _formatPrecise(milliseconds);
  return durationMs < Duration.millisecondsPerHour
      ? precise.substring(3)
      : precise.substring(0, 8);
}

int? _parseTimecode(String text) {
  final match = RegExp(
    r'^(?:(\d+):)?(\d{1,2}):(\d{1,2})(?:\.(\d{1,3}))?$',
  ).firstMatch(text.trim());
  if (match == null) return null;
  final hours = int.tryParse(match.group(1) ?? '0') ?? 0;
  final minutes = int.tryParse(match.group(2) ?? '') ?? -1;
  final seconds = int.tryParse(match.group(3) ?? '') ?? -1;
  if (minutes < 0 || minutes > 59 || seconds < 0 || seconds > 59) return null;
  final fraction = (match.group(4) ?? '').padRight(3, '0');
  final millis = int.tryParse(fraction.isEmpty ? '0' : fraction) ?? 0;
  return hours * 3600000 + minutes * 60000 + seconds * 1000 + millis;
}

String? _sniffArtworkExtension(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff) {
    return 'jpg';
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0d &&
      bytes[5] == 0x0a &&
      bytes[6] == 0x1a &&
      bytes[7] == 0x0a) {
    return 'png';
  }
  if (bytes.length >= 12 &&
      String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
      String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
    return 'webp';
  }
  return null;
}

String _artworkMime(String path) {
  final extension = path.split('.').last.toLowerCase();
  return switch (extension) {
    'png' => 'image/png',
    'webp' => 'image/webp',
    _ => 'image/jpeg',
  };
}

Future<void> _deleteFileQuietly(String path) async {
  try {
    final file = File(path);
    if (await file.exists()) await file.delete();
  } catch (_) {}
}
