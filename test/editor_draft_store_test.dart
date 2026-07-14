import 'dart:io';

import 'package:drive_tuner/src/data/store.dart';
import 'package:drive_tuner/src/editor/draft_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'editor drafts persist independently and return defensive copies',
    () async {
      final directory = await Directory.systemTemp.createTemp('dt_drafts');
      addTearDown(() => directory.delete(recursive: true));
      final json = JsonStore(Directory('${directory.path}/state'));
      final drafts = EditorDraftStore(json);
      await drafts.load();

      await drafts.saveRaw('track-a', {
        'schemaVersion': 1,
        'clips': [
          {'sourceStartMs': 100, 'sourceEndMs': 2000},
        ],
      });
      final firstRead = drafts.readRaw('track-a')!;
      (firstRead['clips'] as List).clear();

      final restored = EditorDraftStore(json);
      await restored.load();
      expect((restored.readRaw('track-a')!['clips'] as List), hasLength(1));
    },
  );

  test('orphan cleanup retains only active library tracks', () async {
    final directory = await Directory.systemTemp.createTemp('dt_drafts');
    addTearDown(() => directory.delete(recursive: true));
    final json = JsonStore(Directory('${directory.path}/state'));
    final drafts = EditorDraftStore(json);
    await drafts.load();
    await drafts.saveRaw('keep', {'schemaVersion': 1});
    await drafts.saveRaw('remove', {'schemaVersion': 1});

    await drafts.retainTrackIds({'keep'});

    expect(drafts.readRaw('keep'), isNotNull);
    expect(drafts.readRaw('remove'), isNull);
  });

  test('waveform cache is fingerprinted and persists independently', () async {
    final directory = await Directory.systemTemp.createTemp('dt_waveforms');
    addTearDown(() => directory.delete(recursive: true));
    final json = JsonStore(Directory('${directory.path}/state'));
    final drafts = EditorDraftStore(json);
    await drafts.load();
    await drafts.saveWaveform(
      'track-a',
      fingerprint: 'path|100|5000',
      bucketMs: 100,
      values: const [-12, -6, -18],
    );

    final restored = EditorDraftStore(json);
    await restored.load();
    expect(
      restored.readWaveform(
        'track-a',
        fingerprint: 'path|100|5000',
        bucketMs: 100,
      ),
      [-12, -6, -18],
    );
    expect(
      restored.readWaveform('track-a', fingerprint: 'changed', bucketMs: 100),
      isNull,
    );
  });

  test(
    'artwork cleanup keeps only files referenced by active drafts',
    () async {
      final directory = await Directory.systemTemp.createTemp('dt_draft_art');
      addTearDown(() => directory.delete(recursive: true));
      final audio = Directory('${directory.path}/audio');
      await audio.create();
      final kept = File('${audio.path}/editor_art_keep.jpg');
      final orphan = File('${audio.path}/editor_art_orphan.png');
      final libraryCover = File('${audio.path}/track_cover.jpg');
      await Future.wait([
        kept.writeAsBytes([1]),
        orphan.writeAsBytes([2]),
        libraryCover.writeAsBytes([3]),
      ]);
      final drafts = EditorDraftStore(
        JsonStore(Directory('${directory.path}/state')),
      );
      await drafts.load();
      await drafts.saveRaw('track-a', {
        'schemaVersion': 1,
        'metadata': {'artworkPath': kept.path},
      });

      await drafts.pruneArtworkFiles(audio.path);

      expect(await kept.exists(), isTrue);
      expect(await orphan.exists(), isFalse);
      expect(await libraryCover.exists(), isTrue);
    },
  );
}
