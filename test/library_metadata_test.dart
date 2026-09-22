import 'dart:io';
import 'dart:typed_data';

import 'package:drive_tuner/src/audio/id3.dart';
import 'package:drive_tuner/src/platform/gateways.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

Uint8List _taggedMp3(TrackTags tags) {
  final frame = Uint8List(417);
  frame[0] = 0xFF;
  frame[1] = 0xFB;
  frame[2] = 0x90;
  final bytes = BytesBuilder(copy: false)..add(buildId3v2(tags));
  for (var index = 0; index < 10; index++) {
    bytes.add(frame);
  }
  bytes.add(buildId3v1(tags));
  return bytes.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'MP3 import loads extended tags and later edits preserve artwork',
    () async {
      final (services, directory, saf, _) = await buildFakeServices();
      addTearDown(() async {
        services.drive.dispose();
        services.player.dispose();
        await directory.delete(recursive: true);
      });
      final artwork = Uint8List.fromList([0xFF, 0xD8, 1, 2, 0xFF, 0xD9]);
      final bytes = _taggedMp3(
        TrackTags(
          title: 'Imported title',
          artist: 'Artist',
          album: 'Album',
          albumArtist: 'Album artist',
          trackNumber: 4,
          discNumber: 2,
          genre: 'Speech',
          year: 2026,
          comment: 'Original comment',
          artwork: artwork,
        ),
      );
      saf.pickedAudio.add(
        PickedDocument(
          uri: 'content://audio/tagged',
          name: 'tagged.mp3',
          sizeBytes: bytes.length,
        ),
      );
      saf.documentBytes['content://audio/tagged'] = bytes;

      expect(await services.library.importPickedFiles(), isNull);
      final imported = services.library.tracks.single;
      expect(imported.albumArtist, 'Album artist');
      expect(imported.trackNumber, 4);
      expect(imported.discNumber, 2);
      expect(imported.genre, 'Speech');
      expect(imported.year, 2026);
      expect(imported.comment, 'Original comment');
      expect(imported.artworkPath, isNotEmpty);
      expect(await File(imported.artworkPath).readAsBytes(), artwork);

      expect(
        await services.library.updateTags(
          imported,
          title: 'Updated',
          artist: imported.artist,
          album: imported.album,
          trackNumber: imported.trackNumber,
        ),
        isTrue,
      );
      expect((await readTags(imported.filePath)).artwork, artwork);
    },
  );

  test('video import is converted to an MP3 track', () async {
    final (services, directory, saf, _) = await buildFakeServices();
    addTearDown(() async {
      services.drive.dispose();
      services.player.dispose();
      await directory.delete(recursive: true);
    });
    saf.pickedAudio.add(
      const PickedDocument(
        uri: 'content://video/movie.mkv',
        name: 'movie.mkv',
        sizeBytes: 100,
      ),
    );
    saf.documentBytes['content://video/movie.mkv'] = [1, 2, 3];

    expect(await services.library.importPickedFiles(), isNull);
    final imported = services.library.tracks.single;
    expect(imported.filePath, endsWith('.mp3'));
    expect(imported.title, 'Meta title');
    expect(imported.originLabel, 'Local file');
    expect(await File(imported.filePath).exists(), isTrue);
  });
}
