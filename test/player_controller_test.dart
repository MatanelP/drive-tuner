import 'dart:async';

import 'package:drive_tuner/src/controllers/controllers.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:drive_tuner/src/platform/gateways.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const _track = Track(
  id: 'track',
  filePath: '/tmp/track.mp3',
  title: 'Track',
  durationMs: 60000,
  sizeBytes: 1,
);

void main() {
  test('forwards bounded playback and in-place loop changes', () async {
    final gateway = FakePlayer();
    final player = PlayerController(gateway);
    addTearDown(player.dispose);

    await player.play(_track, startMs: 1200, endMs: 3400, loop: true);
    await player.setLoop(false);

    expect(gateway.playCalls.single, (
      path: _track.filePath,
      startMs: 1200,
      endMs: 3400,
      loop: true,
    ));
    expect(gateway.setLoopCalls, [false]);
  });

  test('forwards neutral clip sequence and uses playback identity', () async {
    final gateway = FakePlayer();
    final player = PlayerController(gateway);
    addTearDown(player.dispose);
    const clips = [
      PlayerClipRange(sourceStartMs: 1000, sourceEndMs: 4000),
      PlayerClipRange(sourceStartMs: 8000, sourceEndMs: 10000),
    ];

    await player.playClipSequence(
      sourcePath: _track.filePath,
      playbackId: 'editor://track/revision-4',
      clips: clips,
      startMs: 1500,
      endMs: 4500,
      loop: true,
    );

    final call = gateway.clipSequencePlayCalls.single;
    expect(call.sourcePath, _track.filePath);
    expect(call.playbackId, 'editor://track/revision-4');
    expect(call.clips, clips);
    expect(call.startMs, 1500);
    expect(call.endMs, 4500);
    expect(call.loop, isTrue);
    expect(player.currentPath, 'editor://track/revision-4');
    expect(player.state.trackPath, 'editor://track/revision-4');
    expect(player.state.positionMs, 1500);
  });

  test(
    'terminal null platform state clears optimistic playback identity',
    () async {
      final gateway = FakePlayer();
      final player = PlayerController(gateway);
      addTearDown(player.dispose);

      await player.play(_track);
      expect(player.currentPath, _track.filePath);

      gateway.emit(const PlayerState());
      await Future<void>.delayed(Duration.zero);

      expect(player.currentPath, isNull);
    },
  );

  test(
    'matching platform state restores identity after transient null',
    () async {
      final gateway = FakePlayer();
      final player = PlayerController(gateway);
      addTearDown(player.dispose);

      await player.play(_track);
      gateway.emit(const PlayerState());
      gateway.emit(
        const PlayerState(
          isPlaying: true,
          positionMs: 250,
          durationMs: 60000,
          trackPath: '/tmp/track.mp3',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(player.currentPath, _track.filePath);
      expect(player.state.positionMs, 250);
    },
  );

  test('late state from replaced playback identity is ignored', () async {
    final gateway = FakePlayer();
    final player = PlayerController(gateway);
    addTearDown(player.dispose);

    await player.playClipSequence(
      sourcePath: _track.filePath,
      playbackId: 'editor://current',
      clips: const [PlayerClipRange(sourceStartMs: 0, sourceEndMs: 1000)],
    );
    gateway.emit(
      const PlayerState(
        isPlaying: true,
        positionMs: 900,
        durationMs: 60000,
        trackPath: '/tmp/replaced.mp3',
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(player.currentPath, 'editor://current');
    expect(player.state.trackPath, 'editor://current');
  });

  test(
    'synchronous sequence start failure clears optimistic identity',
    () async {
      final gateway = FakePlayer()
        ..clipSequencePlayError = Exception('platform rejected playback');
      final player = PlayerController(gateway);
      addTearDown(player.dispose);

      await player.playClipSequence(
        sourcePath: _track.filePath,
        playbackId: 'editor://failed',
        clips: const [PlayerClipRange(sourceStartMs: 0, sourceEndMs: 1000)],
      );

      expect(player.currentPath, isNull);
      expect(player.state.trackPath, isNull);
    },
  );

  test('seek state rejects short and late stale platform events', () async {
    final gateway = FakePlayer();
    final player = PlayerController(gateway);
    addTearDown(player.dispose);
    await player.play(_track);
    gateway.emit(
      const PlayerState(
        isPlaying: true,
        positionMs: 1000,
        durationMs: 60000,
        trackPath: '/tmp/track.mp3',
      ),
    );
    gateway.emitSeekState = false;

    await player.seek(1100);
    expect(player.state.positionMs, 1100);
    gateway.emit(
      const PlayerState(
        isPlaying: true,
        positionMs: 1000,
        durationMs: 60000,
        trackPath: '/tmp/track.mp3',
      ),
    );
    expect(player.state.positionMs, 1100);

    gateway.emit(
      const PlayerState(
        isPlaying: true,
        positionMs: 1100,
        durationMs: 60000,
        trackPath: '/tmp/track.mp3',
        seekRequestId: 1,
      ),
    );
    expect(player.state.positionMs, 1100);
    gateway.emit(
      const PlayerState(
        isPlaying: true,
        positionMs: 1000,
        durationMs: 60000,
        trackPath: '/tmp/track.mp3',
      ),
    );
    expect(player.state.positionMs, 1100);
  });

  test(
    'failed seek completion is harmless after controller disposal',
    () async {
      final gateway = _BlockingSeekPlayer();
      final player = PlayerController(gateway);
      await player.play(_track);
      final seek = player.seek(5000);
      player.dispose();
      gateway.seekCompletion.completeError(Exception('seek failed'));

      await expectLater(seek, completes);
      await gateway.statesController.close();
    },
  );
}

class _BlockingSeekPlayer implements PlayerGateway {
  final statesController = StreamController<PlayerState>.broadcast();
  final seekCompletion = Completer<void>();

  @override
  Stream<PlayerState> get states => statesController.stream;

  @override
  Future<void> play(
    String path, {
    int startMs = 0,
    int? endMs,
    bool loop = false,
  }) async {
    statesController.add(
      PlayerState(
        isPlaying: true,
        positionMs: startMs,
        durationMs: 60000,
        trackPath: path,
      ),
    );
  }

  @override
  Future<void> playClipSequence({
    required String sourcePath,
    required String playbackId,
    required List<PlayerClipRange> clips,
    int startMs = 0,
    int? endMs,
    bool loop = false,
  }) async {}

  @override
  Future<void> seek(int positionMs, {int requestId = 0}) =>
      seekCompletion.future;

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> setLoop(bool loop) async {}

  @override
  Future<void> stop() async {}
}
