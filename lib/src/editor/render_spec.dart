/// Conversion from the pure-Dart editor project to the compact platform wire
/// recipe consumed by the Android renderer.
library;

import 'models.dart';

extension EditorProjectRenderSpec on EditorProject {
  List<Map<String, Object?>> toRenderClips() => [
    for (final clip in _coalescedRenderClips(clips)) _renderClip(clip),
  ];

  Map<String, Object?> _renderClip(TimelineClip clip) {
    if (clip.isSilence) {
      return {'silenceMs': clip.outputDurationMs};
    }
    final source = sourceById(clip.sourceId!);
    if (source == null) {
      throw StateError('Missing editor source ${clip.sourceId}');
    }
    final effects = clip.effects;
    return {
      'path': source.path,
      'sourceStartMs': clip.sourceStartMs,
      'sourceEndMs': clip.sourceEndMs,
      'effectSourceStartMs': clip.effectDomainStartMs,
      'effectSourceEndMs': clip.effectDomainEndMs,
      'gainDb': effects.gainDb,
      'fadeInMs': effects.fadeInMs,
      'fadeOutMs': effects.fadeOutMs,
      'reverse': effects.reversed,
      'speed': effects.speed,
      'preservePitch': effects.preservePitch,
      'channelMode': switch (effects.channelMode) {
        EditorChannelMode.original => 'source',
        EditorChannelMode.monoMix => 'mono',
        EditorChannelMode.left => 'left',
        EditorChannelMode.right => 'right',
      },
      if (effects.normalizeTargetDb case final target?)
        'normalizeTargetDb': target,
    };
  }
}

List<TimelineClip> _coalescedRenderClips(List<TimelineClip> clips) {
  final result = <TimelineClip>[];
  for (final clip in clips) {
    final previous = result.lastOrNull;
    if (previous == null || !_areRenderSiblings(previous, clip)) {
      result.add(clip);
      continue;
    }
    result[result.length - 1] = previous.copyWith(
      sourceStartMs: previous.effects.reversed
          ? clip.sourceStartMs
          : previous.sourceStartMs,
      sourceEndMs: previous.effects.reversed
          ? previous.sourceEndMs
          : clip.sourceEndMs,
    );
  }
  return result;
}

bool _areRenderSiblings(TimelineClip first, TimelineClip second) {
  if (first.isSilence || second.isSilence) return false;
  if (first.renderGroupId.isEmpty ||
      first.renderGroupId != second.renderGroupId ||
      first.sourceId != second.sourceId ||
      first.effectDomainStartMs != second.effectDomainStartMs ||
      first.effectDomainEndMs != second.effectDomainEndMs ||
      first.effects != second.effects) {
    return false;
  }
  return first.effects.reversed
      ? first.sourceStartMs == second.sourceEndMs
      : first.sourceEndMs == second.sourceStartMs;
}
