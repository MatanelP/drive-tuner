import 'package:drive_tuner/src/editor/models.dart';
import 'package:drive_tuner/src/editor/render_spec.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('serializes source effects and generated silence for Android', () {
    final project = EditorProject(
      id: 'p',
      name: 'Edit',
      sources: const [
        EditorSource(
          id: 's',
          path: '/audio/source.mp3',
          durationMs: 10000,
          sampleRateHz: 44100,
          channels: 2,
        ),
      ],
      clips: [
        const TimelineClip(
          id: 'c',
          sourceId: 's',
          sourceStartMs: 1000,
          sourceEndMs: 5000,
          effects: ClipEffects(
            gainDb: -3,
            fadeInMs: 200,
            speed: 1.25,
            preservePitch: true,
            reversed: true,
            channelMode: EditorChannelMode.monoMix,
          ),
        ),
        TimelineClip.silence(id: 'quiet', durationMs: 750),
      ],
    );

    final wire = project.toRenderClips();

    expect(wire, hasLength(2));
    expect(wire.first['path'], '/audio/source.mp3');
    expect(wire.first['sourceStartMs'], 1000);
    expect(wire.first['reverse'], isTrue);
    expect(wire.first['preservePitch'], isTrue);
    expect(wire.first['channelMode'], 'mono');
    expect(wire.last, {'silenceMs': 750});
  });

  test('coalesces untouched split siblings without restarting effects', () {
    final project = EditorProject(
      id: 'p',
      name: 'Split',
      sources: const [
        EditorSource(
          id: 's',
          path: '/audio/source.mp3',
          durationMs: 10000,
          sampleRateHz: 44100,
          channels: 2,
        ),
      ],
      clips: const [
        TimelineClip(
          id: 'left',
          sourceId: 's',
          sourceStartMs: 0,
          sourceEndMs: 4000,
          effectSourceStartMs: 0,
          effectSourceEndMs: 10000,
          renderGroupId: 'original',
          effects: ClipEffects(fadeInMs: 2000, normalizeTargetDb: -3),
        ),
        TimelineClip(
          id: 'right',
          sourceId: 's',
          sourceStartMs: 4000,
          sourceEndMs: 10000,
          effectSourceStartMs: 0,
          effectSourceEndMs: 10000,
          renderGroupId: 'original',
          effects: ClipEffects(fadeInMs: 2000, normalizeTargetDb: -3),
        ),
      ],
    );

    final wire = project.toRenderClips();

    expect(wire, hasLength(1));
    expect(wire.single['sourceStartMs'], 0);
    expect(wire.single['sourceEndMs'], 10000);
    expect(wire.single['effectSourceStartMs'], 0);
    expect(wire.single['effectSourceEndMs'], 10000);
  });
}
