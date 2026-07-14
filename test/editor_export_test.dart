import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drive_tuner/src/audio/id3.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

Uint8List _mp3Frames(int count) {
  final out = BytesBuilder(copy: false);
  for (var frameIndex = 0; frameIndex < count; frameIndex++) {
    final frame = Uint8List(417);
    frame[0] = 0xFF;
    frame[1] = 0xFB;
    frame[2] = 0x90;
    for (var i = 4; i < frame.length; i++) {
      frame[i] = (frameIndex + i) & 0xFF;
    }
    out.add(frame);
  }
  return out.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('range export creates a new track and preserves its source', () async {
    final (services, directory, _, _) = await buildFakeServices();
    addTearDown(() async {
      services.drive.dispose();
      services.player.dispose();
      await directory.delete(recursive: true);
    });
    final sourceFile = File('${directory.path}/audio/source.mp3');
    await sourceFile.writeAsBytes(_mp3Frames(200));
    final sourceBytes = await sourceFile.readAsBytes();
    final source = Track(
      id: 'source',
      filePath: sourceFile.path,
      title: 'Original',
      artist: 'Artist',
      album: 'Album',
      albumArtist: 'Album Artist',
      trackNumber: 3,
      discNumber: 1,
      genre: 'Podcast',
      year: 2026,
      comment: 'Source comment',
      durationMs: 5200,
      sizeBytes: sourceBytes.length,
    );
    services.library.tracks.add(source);

    final result = await services.library.exportRange(
      source,
      startMs: 1000,
      endMs: 4000,
      title: 'Edited copy',
    );

    expect(result.error, isNull);
    expect(result.track, isNotNull);
    expect(result.track!.id, isNot(source.id));
    expect(result.track!.title, 'Edited copy');
    expect(result.track!.albumArtist, source.albumArtist);
    expect(result.track!.genre, source.genre);
    expect(await sourceFile.readAsBytes(), sourceBytes);
    expect(services.library.tracks, contains(source));
    expect(services.library.tracks, contains(result.track));
    expect(services.activity.tasks.single.state, AppTaskState.done);
  });

  test(
    'range export rejects invalid selections without creating work',
    () async {
      final (services, directory, _, _) = await buildFakeServices();
      addTearDown(() async {
        services.drive.dispose();
        services.player.dispose();
        await directory.delete(recursive: true);
      });
      const source = Track(
        id: 'source',
        filePath: '/missing.mp3',
        title: 'Original',
        durationMs: 5000,
      );

      final result = await services.library.exportRange(
        source,
        startMs: 4500,
        endMs: 5000,
        title: 'Too short',
      );

      expect(result.track, isNull);
      expect(result.error, contains('at least 1 second'));
      expect(services.activity.tasks, isEmpty);
    },
  );

  test('timeline export registers a new composed result', () async {
    final (services, directory, _, _) = await buildFakeServices();
    addTearDown(() async {
      services.drive.dispose();
      services.player.dispose();
      await directory.delete(recursive: true);
    });
    final sourceFile = File('${directory.path}/audio/source.mp3');
    await sourceFile.writeAsBytes(_mp3Frames(100));
    final source = Track(
      id: 'source',
      filePath: sourceFile.path,
      title: 'Original',
      durationMs: 2600,
    );

    final result = await services.library.exportAudioProject(
      source,
      clips: [
        {
          'path': source.filePath,
          'sourceStartMs': 0,
          'sourceEndMs': 1500,
          'gainDb': -3.0,
          'fadeInMs': 100,
        },
        {'silenceMs': 500},
      ],
      durationMs: 2000,
      tags: const TrackTags(title: 'Composed result', genre: 'Speech'),
      bitrateKbps: 192,
      writeId3v1: false,
      outputBaseName: 'edited result.mp3',
    );

    expect(result.error, isNull);
    expect(result.track?.title, 'Composed result');
    expect(result.track?.genre, 'Speech');
    expect(result.track?.filePath, endsWith('/edited result.mp3'));
    final resultBytes = await File(result.track!.filePath).readAsBytes();
    expect(
      String.fromCharCodes(
        resultBytes.sublist(resultBytes.length - 128, resultBytes.length - 125),
      ),
      isNot('TAG'),
    );
    expect(await sourceFile.exists(), isTrue);
    expect(services.activity.tasks.single.state, AppTaskState.done);
  });

  test('timeline export supports WAV and reports the chosen format', () async {
    final (services, directory, _, _) = await buildFakeServices();
    addTearDown(() async {
      services.drive.dispose();
      services.player.dispose();
      await directory.delete(recursive: true);
    });
    final media = services.media as FakeMedia;
    const source = Track(
      id: 'source',
      filePath: '/source.flac',
      title: 'Original',
      durationMs: 3000,
    );

    final result = await services.library.exportAudioProject(
      source,
      clips: const [
        {'silenceMs': 1500},
      ],
      durationMs: 1500,
      tags: const TrackTags(title: 'Wave result'),
      outputFormat: 'wav',
    );

    expect(result.error, isNull);
    expect(result.track?.filePath, endsWith('.wav'));
    expect(media.lastRenderOutputFormat, 'wav');
    expect(media.lastRenderDestination, endsWith('.wav'));
  });

  test('marker-part export rolls back the whole batch on failure', () async {
    final (services, directory, _, _) = await buildFakeServices();
    addTearDown(() async {
      services.drive.dispose();
      services.player.dispose();
      await directory.delete(recursive: true);
    });
    final media = services.media as FakeMedia;
    media.renderFailureAtCall = 2;
    const source = Track(
      id: 'source',
      filePath: '/source.mp3',
      title: 'Original',
      durationMs: 4000,
    );
    services.library.tracks.add(source);

    final result = await services.library.exportAudioProjectParts(
      source,
      parts: const [
        (
          clips: [
            <String, Object?>{'silenceMs': 1500},
          ],
          durationMs: 1500,
          tags: TrackTags(title: 'Part 1'),
          outputBaseName: 'Part 1',
        ),
        (
          clips: [
            <String, Object?>{'silenceMs': 1500},
          ],
          durationMs: 1500,
          tags: TrackTags(title: 'Part 2'),
          outputBaseName: 'Part 2',
        ),
      ],
    );

    expect(result.error, contains('Export failed'));
    expect(result.tracks, isEmpty);
    expect(services.library.tracks, [source]);
    expect(
      Directory(services.library.audioDir).listSync().whereType<File>().where(
        (file) => file.path.contains('.editor-part-'),
      ),
      isEmpty,
    );
  });

  test('timeline cancellation is reported as cancelled, not failed', () async {
    final (services, directory, _, _) = await buildFakeServices();
    addTearDown(() async {
      services.drive.dispose();
      services.player.dispose();
      await directory.delete(recursive: true);
    });
    final media = services.media as FakeMedia;
    media.renderBlocker = Completer<void>();
    const source = Track(
      id: 'source',
      filePath: '/source.mp3',
      title: 'Original',
      durationMs: 3000,
    );

    final pending = services.library.exportAudioProject(
      source,
      clips: const [
        {'silenceMs': 1500},
      ],
      durationMs: 1500,
      tags: const TrackTags(title: 'Cancelled result'),
    );
    await Future<void>.delayed(Duration.zero);
    services.activity.tasks.single.cancel!();
    final result = await pending;

    expect(result.track, isNull);
    expect(result.error, 'Export cancelled');
    expect(services.activity.tasks.single.state, AppTaskState.cancelled);
  });
}
