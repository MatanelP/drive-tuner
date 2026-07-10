import 'dart:io';

import 'package:drive_tuner/src/domain/models.dart';
import 'package:drive_tuner/src/sync/sync_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'audio_core_test.dart' show mp3File;
import 'fakes.dart';

void main() {
  late Directory tmp;
  late FakeSaf saf;
  late FakeMedia media;
  late UsbDriveInfo drive;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dt_sync');
    saf = FakeSaf();
    media = FakeMedia();
    drive = UsbDriveInfo(
      rootUri: 'usb://root',
      name: 'SANDISK',
      totalBytes: 32 << 30,
      freeBytes: 16 << 30,
    );
    saf.drive = drive;
  });

  tearDown(() => tmp.delete(recursive: true));

  Future<Track> makeMp3Track(String id, {String title = 'Song'}) async {
    final path = '${tmp.path}/$id.mp3';
    await File(path).writeAsBytes(mp3File(200));
    return Track(
      id: id,
      filePath: path,
      title: title,
      artist: 'Artist',
      durationMs: 5000,
      sizeBytes: File(path).lengthSync(),
    );
  }

  SyncEngine engine() => SyncEngine(saf: saf, media: media, cacheDir: tmp.path);

  test('happy path copies re-tagged MP3s and reports progress', () async {
    final tracks = [
      await makeMp3Track('a'),
      await makeMp3Track('b', title: 'Other'),
    ];
    final overall = <double>[];
    final sync = engine();
    final states = <SyncItemState>[];
    final result = await sync.run(
      tracks,
      drive,
      const SyncOptions(),
      onUpdate: () {
        if (sync.items.isNotEmpty) states.add(sync.items.first.state);
      },
      onOverall: overall.add,
    );
    expect(result.succeeded, 2);
    expect(result.failed, 0);
    expect(saf.copied.map((c) => c.$1), [
      'Artist - Song.mp3',
      'Artist - Other.mp3',
    ]);
    expect(overall.last, 1.0);
    expect(states, contains(SyncItemState.verifying));
    // Temp files cleaned.
    expect(
      tmp.listSync().whereType<File>().where((f) => f.path.contains('sync_')),
      isEmpty,
    );
  });

  test('name collisions get numbered suffixes', () async {
    saf.entries.add(
      const DriveEntry(
        uri: 'usb://x',
        name: 'Artist - Song.mp3',
        isDirectory: false,
      ),
    );
    final result = await engine().run(
      [await makeMp3Track('a')],
      drive,
      const SyncOptions(),
    );
    expect(result.succeeded, 1);
    expect(saf.copied.single.$1, 'Artist - Song (2).mp3');
  });

  test('non-MP3 is transcoded when conversion is on', () async {
    final path = '${tmp.path}/c.wav';
    await File(path).writeAsBytes(List.filled(4000, 7));
    final track = Track(
      id: 'c',
      filePath: path,
      title: 'Wave',
      durationMs: 1000,
      sizeBytes: 4000,
    );
    final result = await engine().run(
      [track],
      drive,
      const SyncOptions(bitrateKbps: 192),
    );
    expect(result.succeeded, 1);
    expect(saf.copied.single.$1, 'Wave.mp3');
  });

  test('non-MP3 keeps its extension when conversion is off', () async {
    final path = '${tmp.path}/c.wav';
    await File(path).writeAsBytes(List.filled(4000, 7));
    final track = Track(
      id: 'c',
      filePath: path,
      title: 'Wave',
      durationMs: 1000,
      sizeBytes: 4000,
    );
    final result = await engine().run(
      [track],
      drive,
      const SyncOptions(convertToMp3: false),
    );
    expect(result.succeeded, 1);
    expect(saf.copied.single.$1, 'Wave.wav');
  });

  test('drive full: fails item and skips the rest', () async {
    saf.freeBytesOverride = 10; // bytes
    final tracks = [await makeMp3Track('a'), await makeMp3Track('b')];
    final result = await engine().run(tracks, drive, const SyncOptions());
    expect(result.succeeded, 0);
    expect(result.items[0].state, SyncItemState.failed);
    expect(result.items[0].error, contains('space'));
    expect(result.items[1].state, SyncItemState.skipped);
  });

  test('disconnect mid-sync fails gracefully per item', () async {
    saf.disconnectAfterFirstCopy = true;
    final tracks = [await makeMp3Track('a'), await makeMp3Track('b')];
    final result = await engine().run(tracks, drive, const SyncOptions());
    expect(result.items[0].state, SyncItemState.done);
    expect(result.items[1].state, SyncItemState.failed);
    expect(result.failed, 1);
  });

  test('zero-byte drive copy is treated as failed', () async {
    saf.zeroByteCopy = true;
    final result = await engine().run(
      [await makeMp3Track('a')],
      drive,
      const SyncOptions(),
    );

    expect(result.succeeded, 0);
    expect(result.items.single.state, SyncItemState.failed);
    expect(result.items.single.error, contains('Copy verification failed'));
  });

  test('same-size checksum failure never creates a completed item', () async {
    saf.failVerification = true;
    final result = await engine().run(
      [await makeMp3Track('a')],
      drive,
      const SyncOptions(),
    );

    expect(result.succeeded, 0);
    expect(result.items.single.state, SyncItemState.failed);
    expect(result.items.single.error, contains('SHA-256 mismatch'));
    expect(saf.copied, isEmpty);
    expect(saf.entries, isEmpty);
  });

  test('missing source file fails only that item', () async {
    final good = await makeMp3Track('a');
    const gone = Track(
      id: 'x',
      filePath: '/nonexistent/file.mp3',
      title: 'Ghost',
    );
    final result = await engine().run([gone, good], drive, const SyncOptions());
    expect(result.items[0].state, SyncItemState.failed);
    expect(result.items[0].error, contains('missing'));
    expect(result.items[1].state, SyncItemState.done);
  });

  test('cancel before start skips everything', () async {
    final e = engine();
    e.cancel();
    final result = await e.run(
      [await makeMp3Track('a')],
      drive,
      const SyncOptions(),
    );
    expect(result.cancelled, isTrue);
    expect(result.items.single.state, SyncItemState.skipped);
  });
}
