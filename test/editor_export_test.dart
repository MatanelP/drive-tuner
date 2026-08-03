import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drive_tuner/src/audio/id3.dart';
import 'package:drive_tuner/src/controllers/controllers.dart';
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

Future<RenderedAudioArtifact> _artifactFor({
  required Track source,
  required File cache,
  required List<Map<String, Object?>> clips,
  required int durationMs,
  int bitrateKbps = 128,
}) async {
  final stat = await cache.stat();
  final sourceFingerprint = await audioSourceFingerprint(source);
  if (sourceFingerprint == null) {
    throw StateError('Test source is missing');
  }
  return RenderedAudioArtifact(
    schemaVersion: renderedAudioArtifactSchemaVersion,
    rendererVersion: audioProjectRendererVersion,
    path: cache.path,
    format: 'mp3',
    bitrateKbps: bitrateKbps,
    durationMs: durationMs,
    sizeBytes: stat.size,
    modifiedAtMicros: stat.modified.microsecondsSinceEpoch,
    changedAtMicros: stat.changed.microsecondsSinceEpoch,
    recipeKey: audioProjectRecipeKey(clips),
    sourceFingerprint: sourceFingerprint,
    completed: true,
  );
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

  test('neutral MP3 timeline export copies frames without rendering', () async {
    final (services, directory, _, _) = await buildFakeServices();
    addTearDown(() async {
      services.drive.dispose();
      services.player.dispose();
      await directory.delete(recursive: true);
    });
    final media = services.media as FakeMedia;
    final sourceFile = File('${directory.path}/audio/source.mp3');
    await sourceFile.writeAsBytes(_mp3Frames(240));
    final sourceBytes = await sourceFile.readAsBytes();
    final source = Track(
      id: 'source',
      filePath: sourceFile.path,
      title: 'Original',
      durationMs: 6200,
      sizeBytes: sourceBytes.length,
    );

    final result = await services.library.exportAudioProject(
      source,
      clips: [
        {'path': source.filePath, 'sourceStartMs': 1000, 'sourceEndMs': 3000},
      ],
      durationMs: 2000,
      tags: const TrackTags(title: 'Original - edited'),
      outputBaseName: 'Original - edited',
    );

    expect(result.error, isNull);
    expect(media.renderCallCount, 0);
    expect(result.track?.filePath, endsWith('/Original - edited.mp3'));
    expect(await sourceFile.readAsBytes(), sourceBytes);
    expect(services.activity.tasks.single.state, AppTaskState.done);
  });

  test(
    'export names default away from and cannot duplicate the source',
    () async {
      final (services, directory, _, _) = await buildFakeServices();
      addTearDown(() async {
        services.drive.dispose();
        services.player.dispose();
        await directory.delete(recursive: true);
      });
      final sourceFile = File('${directory.path}/audio/Original file.mp3');
      await sourceFile.writeAsBytes(_mp3Frames(80));
      final source = Track(
        id: 'source',
        filePath: sourceFile.path,
        title: 'Original title',
        durationMs: 2000,
      );

      expect(
        services.library.suggestExportBaseName(source, 'mp3'),
        'Original title - edited',
      );
      expect(
        services.library.validateExportBaseName(
          source,
          'Original title',
          'mp3',
        ),
        contains('different from the original'),
      );
      expect(
        services.library.validateExportBaseName(
          source,
          'Original file.mp3',
          'mp3',
        ),
        contains('different from the original'),
      );
      await File(
        '${services.library.audioDir}/Taken Name.MP3',
      ).writeAsBytes([1]);
      expect(
        services.library.validateExportBaseName(source, 'taken name', 'mp3'),
        contains('already exists'),
      );
    },
  );

  test('timeline export promotes an exact rendered artifact', () async {
    final (services, directory, _, _) = await buildFakeServices();
    addTearDown(() async {
      services.drive.dispose();
      services.player.dispose();
      await directory.delete(recursive: true);
    });
    final media = services.media as FakeMedia;
    final sourceFile = File('${directory.path}/audio/source.mp3');
    await sourceFile.writeAsBytes(_mp3Frames(120));
    final source = Track(
      id: 'source',
      filePath: sourceFile.path,
      title: 'Original',
      durationMs: 3000,
      sizeBytes: await sourceFile.length(),
    );
    final cache = File('${directory.path}/cache/rendered.mp3');
    await cache.parent.create(recursive: true);
    await cache.writeAsBytes(_mp3Frames(120));
    final cacheBytes = await cache.readAsBytes();
    final clips = <Map<String, Object?>>[
      {
        'path': source.filePath,
        'sourceStartMs': 0,
        'sourceEndMs': 2000,
        'gainDb': -2.0,
      },
    ];
    final artifact = await _artifactFor(
      source: source,
      cache: cache,
      clips: clips,
      durationMs: 2000,
    );

    final result = await services.library.exportAudioProject(
      source,
      clips: clips,
      durationMs: 2000,
      tags: const TrackTags(title: 'Cached result'),
      outputBaseName: 'cached result',
      renderedArtifact: artifact,
    );

    expect(result.error, isNull);
    expect(media.renderCallCount, 0);
    expect(result.track?.filePath, endsWith('/cached result.mp3'));
    expect(await cache.readAsBytes(), cacheBytes);
    expect(
      Directory(services.library.audioDir).listSync().whereType<File>().where(
        (file) => file.path.contains('.editor-render-'),
      ),
      isEmpty,
    );
  });

  test('live source or cache changes reject a rendered artifact', () async {
    final (services, directory, _, _) = await buildFakeServices();
    addTearDown(() async {
      services.drive.dispose();
      services.player.dispose();
      await directory.delete(recursive: true);
    });
    final media = services.media as FakeMedia;
    final sourceFile = File('${directory.path}/audio/source.mp3');
    await sourceFile.writeAsBytes(_mp3Frames(100));
    final source = Track(
      id: 'source',
      filePath: sourceFile.path,
      title: 'Original',
      durationMs: 2600,
      sizeBytes: await sourceFile.length(),
    );
    final cache = File('${directory.path}/cache/rendered.mp3');
    await cache.parent.create(recursive: true);
    await cache.writeAsBytes(_mp3Frames(100));
    final clips = <Map<String, Object?>>[
      {
        'path': source.filePath,
        'sourceStartMs': 0,
        'sourceEndMs': 1500,
        'gainDb': -1.0,
      },
    ];
    final artifact = await _artifactFor(
      source: source,
      cache: cache,
      clips: clips,
      durationMs: 1500,
    );
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final replacement = await sourceFile.readAsBytes();
    replacement[replacement.length - 1] ^= 0x7f;
    await sourceFile.writeAsBytes(replacement, flush: true);

    final sourceChanged = await services.library.exportAudioProject(
      source,
      clips: clips,
      durationMs: 1500,
      tags: const TrackTags(title: 'Source changed'),
      outputBaseName: 'source changed',
      renderedArtifact: artifact,
    );

    expect(sourceChanged.error, isNull);
    expect(media.renderCallCount, 1);

    final freshArtifact = await _artifactFor(
      source: source,
      cache: cache,
      clips: clips,
      durationMs: 1500,
    );
    await cache.writeAsBytes(const [1], flush: true);
    final cacheChanged = await services.library.exportAudioProject(
      source,
      clips: clips,
      durationMs: 1500,
      tags: const TrackTags(title: 'Cache changed'),
      outputBaseName: 'cache changed',
      renderedArtifact: freshArtifact,
    );

    expect(cacheChanged.error, isNull);
    expect(media.renderCallCount, 2);
  });

  test(
    'cancelling artifact promotion keeps cache and removes staging',
    () async {
      final (services, directory, _, _) = await buildFakeServices();
      addTearDown(() async {
        services.drive.dispose();
        services.player.dispose();
        await directory.delete(recursive: true);
      });
      final media = services.media as FakeMedia;
      final sourceFile = File('${directory.path}/audio/source.mp3');
      await sourceFile.writeAsBytes(_mp3Frames(100));
      final source = Track(
        id: 'source',
        filePath: sourceFile.path,
        title: 'Original',
        durationMs: 2600,
        sizeBytes: await sourceFile.length(),
      );
      final cache = File('${directory.path}/cache/large-render.mp3');
      await cache.parent.create(recursive: true);
      final sink = await cache.open(mode: FileMode.write);
      final block = Uint8List(1024 * 1024);
      for (var index = 0; index < 12; index++) {
        await sink.writeFrom(block);
      }
      await sink.close();
      final clips = <Map<String, Object?>>[
        {'path': source.filePath, 'sourceStartMs': 0, 'sourceEndMs': 1500},
      ];
      final artifact = await _artifactFor(
        source: source,
        cache: cache,
        clips: clips,
        durationMs: 1500,
      );

      final pending = services.library.exportAudioProject(
        source,
        clips: clips,
        durationMs: 1500,
        tags: const TrackTags(title: 'Cancelled cache'),
        renderedArtifact: artifact,
      );
      for (
        var index = 0;
        index < 100 &&
            services.activity.tasks.single.detail != 'Reusing prepared audio';
        index++
      ) {
        await Future<void>.delayed(Duration.zero);
      }
      services.activity.tasks.single.cancel!();
      final result = await pending;

      expect(result.error, 'Export cancelled');
      expect(media.renderCallCount, 0);
      expect(await cache.length(), 12 * 1024 * 1024);
      expect(
        Directory(services.library.audioDir).listSync().whereType<File>().where(
          (file) => file.path.contains('.editor-render-'),
        ),
        isEmpty,
      );
    },
  );

  test('concurrent exports reject a duplicate requested filename', () async {
    final (services, directory, _, _) = await buildFakeServices();
    addTearDown(() async {
      services.drive.dispose();
      services.player.dispose();
      await directory.delete(recursive: true);
    });
    final media = services.media as FakeMedia;
    final renderBlocker = Completer<void>();
    media.renderBlocker = renderBlocker;
    final sourceFile = File('${directory.path}/audio/source.mp3');
    await sourceFile.writeAsBytes(_mp3Frames(100));
    final source = Track(
      id: 'source',
      filePath: sourceFile.path,
      title: 'Original',
      durationMs: 2600,
      sizeBytes: await sourceFile.length(),
    );
    final clips = <Map<String, Object?>>[
      {
        'path': source.filePath,
        'sourceStartMs': 0,
        'sourceEndMs': 1500,
        'gainDb': -1.0,
      },
    ];

    final first = services.library.exportAudioProject(
      source,
      clips: clips,
      durationMs: 1500,
      tags: const TrackTags(title: 'First'),
      outputBaseName: 'same name',
    );
    while (media.renderCallCount < 1) {
      await Future<void>.delayed(Duration.zero);
    }
    final second = await services.library.exportAudioProject(
      source,
      clips: clips,
      durationMs: 1500,
      tags: const TrackTags(title: 'Second'),
      outputBaseName: 'same name',
    );
    renderBlocker.complete();
    final firstResult = await first;

    expect(firstResult.error, isNull);
    expect(second.track, isNull);
    expect(second.error, contains('already exists'));
    expect(firstResult.track!.filePath, endsWith('same name.mp3'));
  });

  test('missing library records still block duplicate output names', () async {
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
      sizeBytes: await sourceFile.length(),
    );
    final missing = Track(
      id: 'missing',
      filePath: '${services.library.audioDir}/same name.mp3',
      title: 'Missing file record',
      durationMs: 1500,
    );
    services.library.tracks.add(missing);
    final clips = <Map<String, Object?>>[
      {'path': source.filePath, 'sourceStartMs': 0, 'sourceEndMs': 1500},
    ];
    final failed = await services.library.exportAudioProject(
      source,
      clips: clips,
      durationMs: 1500,
      tags: const TrackTags(title: 'Failed'),
      outputBaseName: 'same name',
    );

    expect(failed.error, contains('already exists'));
    expect(services.library.tracks, contains(missing));

    final succeeded = await services.library.exportAudioProject(
      source,
      clips: clips,
      durationMs: 1500,
      tags: const TrackTags(title: 'Succeeded'),
      outputBaseName: 'same name',
    );

    expect(succeeded.error, contains('already exists'));
    expect(succeeded.track, isNull);
    expect(services.library.tracks, contains(missing));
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
