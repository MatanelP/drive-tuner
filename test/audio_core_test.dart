import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drive_tuner/src/audio/id3.dart';
import 'package:drive_tuner/src/audio/mp3.dart';
import 'package:drive_tuner/src/core/formats.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds a valid MPEG-1 Layer III 128kbps 44.1kHz frame (417 bytes,
/// ~26.12ms each).
Uint8List mp3Frame() {
  final frame = Uint8List(417);
  frame[0] = 0xFF;
  frame[1] = 0xFB; // MPEG-1, Layer III, no CRC
  frame[2] = 0x90; // 128kbps, 44100Hz, no padding
  frame[3] = 0x00;
  for (var i = 4; i < frame.length; i++) {
    frame[i] = i & 0xFF;
  }
  return frame;
}

Uint8List mp3File(int frames, {bool withId3v2 = false, bool withXing = false}) {
  final builder = BytesBuilder();
  if (withId3v2) {
    builder.add(
      buildId3v2(const TrackTags(title: 'x', artist: 'y', album: 'z')),
    );
  }
  if (withXing) {
    final xing = mp3Frame();
    xing.setRange(36, 40, 'Xing'.codeUnits); // side-info offset, MPEG-1 stereo
    builder.add(xing);
  }
  for (var i = 0; i < frames; i++) {
    builder.add(mp3Frame());
  }
  return builder.takeBytes();
}

const _testMp3FrameDurationMs = 1152 * 1000 / 44100;

Uint8List numberedMp3Frame(int marker) {
  final frame = mp3Frame();
  frame[100] = marker & 0xff;
  return frame;
}

Uint8List numberedMp3File(
  int frames, {
  bool withId3v2 = false,
  bool withXing = false,
}) {
  final builder = BytesBuilder();
  if (withId3v2) {
    builder.add(buildId3v2(const TrackTags(title: 'source', artist: 'artist')));
  }
  if (withXing) {
    final xing = numberedMp3Frame(0xff);
    xing.setRange(36, 40, 'Xing'.codeUnits);
    builder.add(xing);
  }
  for (var i = 0; i < frames; i++) {
    builder.add(numberedMp3Frame(i));
  }
  return builder.takeBytes();
}

Mp3SourceRange frameRange(int firstFrame, int endFrameExclusive) => (
  startMs: (firstFrame * _testMp3FrameDurationMs).floor(),
  endMs: (endFrameExclusive * _testMp3FrameDurationMs).ceil(),
);

List<int> mp3FrameMarkers(Uint8List bytes) {
  final markers = <int>[];
  var offset = id3v2Size(bytes);
  var first = true;
  while (offset + 4 <= bytes.length) {
    final frame = parseFrameAt(bytes, offset);
    if (frame == null) {
      offset++;
      continue;
    }
    final vbrHeader = first && isVbrHeaderFrame(bytes, frame);
    first = false;
    if (!vbrHeader) markers.add(bytes[frame.offset + 100]);
    offset += frame.sizeBytes;
  }
  return markers;
}

Uint8List id3TextFrame(String id, int encoding, List<int> payload) {
  final body = <int>[encoding, ...payload];
  return Uint8List.fromList([
    ...ascii.encode(id),
    (body.length >> 24) & 0xff,
    (body.length >> 16) & 0xff,
    (body.length >> 8) & 0xff,
    body.length & 0xff,
    0,
    0,
    ...body,
  ]);
}

Uint8List id3v23(List<Uint8List> frames) {
  final body = BytesBuilder(copy: false);
  for (final frame in frames) {
    body.add(frame);
  }
  final bytes = body.takeBytes();
  return Uint8List.fromList([
    ...ascii.encode('ID3'),
    3,
    0,
    0,
    (bytes.length >> 21) & 0x7f,
    (bytes.length >> 14) & 0x7f,
    (bytes.length >> 7) & 0x7f,
    bytes.length & 0x7f,
    ...bytes,
  ]);
}

void main() {
  group('formats', () {
    test('formatBytes', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(512), '512 B');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(3 * 1024 * 1024 * 1024), '3.0 GB');
    });

    test('formatDuration', () {
      expect(formatDuration(const Duration(seconds: 65)), '1:05');
      expect(formatDuration(const Duration(hours: 1, seconds: 5)), '1:00:05');
    });

    test('bidi helpers isolate mixed Hebrew metadata', () {
      expect(startsWithRtlText('ערוץ 12'), isTrue);
      expect(startsWithRtlText('Channel ערוץ'), isFalse);
      expect(
        joinBidiParts(['ערוץ בדיקה', '12.3 MB']),
        '\u2068ערוץ בדיקה\u2069  ·  \u206812.3 MB\u2069',
      );
    });

    test('sanitizeFileName strips illegal characters', () {
      expect(sanitizeFileName('a/b:c*d?"e<f>g|h'), 'a_b_c_d__e_f_g_h');
      expect(sanitizeFileName('  '), 'track');
      expect(sanitizeFileName('name...'), 'name');
    });
  });

  group('mp3 parser', () {
    test('inspects duration from frames', () {
      final info = inspectMp3(mp3File(100))!;
      expect(info.frameCount, 100);
      // 100 frames * 1152/44100 s ≈ 2612 ms
      expect(info.durationMs, inInclusiveRange(2600, 2625));
    });

    test('skips ID3v2 header', () {
      final info = inspectMp3(mp3File(50, withId3v2: true))!;
      expect(info.frameCount, 50);
    });

    test('rejects garbage', () {
      expect(inspectMp3(Uint8List.fromList(List.filled(1000, 0x41))), isNull);
    });

    test('trims to the middle', () {
      // 100 frames ≈ 2612ms. Trim 500..1500ms → ~38 frames.
      final out = trimMp3(mp3File(100), 500, 1500)!;
      final info = inspectMp3(out)!;
      expect(info.durationMs, inInclusiveRange(900, 1050));
    });

    test('drops Xing header frame when trimming', () {
      final out = trimMp3(mp3File(100, withXing: true), 0, 999999)!;
      final info = inspectMp3(out)!;
      expect(info.frameCount, 100); // Xing frame excluded
      expect(isVbrHeaderFrame(out, parseFrameAt(out, 0)!), isFalse);
    });

    test('returns null for empty selection', () {
      expect(trimMp3(mp3File(100), 5000, 4000), isNull);
      expect(trimMp3(mp3File(10), 100000, 200000), isNull);
    });

    test(
      'streams a file trim without loading the source into the output API',
      () async {
        final dir = await Directory.systemTemp.createTemp('dt_mp3_stream');
        addTearDown(() => dir.delete(recursive: true));
        final source = File('${dir.path}/source.mp3');
        final output = File('${dir.path}/output.mp3');
        await source.writeAsBytes(mp3File(200, withId3v2: true));
        final progress = <double>[];

        final streamedInfo = await inspectMp3File(source.path);
        expect(streamedInfo?.frameCount, 200);

        expect(
          await trimMp3File(
            source.path,
            output.path,
            1000,
            3000,
            onProgress: progress.add,
          ),
          isTrue,
        );
        final info = inspectMp3(await output.readAsBytes())!;
        expect(info.durationMs, inInclusiveRange(1900, 2050));
        expect(progress.last, 1);
      },
    );

    test('composes ordered ranges and reports the actual output', () async {
      final dir = await Directory.systemTemp.createTemp('dt_mp3_compose');
      addTearDown(() => dir.delete(recursive: true));
      final source = File('${dir.path}/source.mp3');
      final output = File('${dir.path}/output.mp3');
      final original = numberedMp3File(12, withId3v2: true, withXing: true);
      await source.writeAsBytes(original);
      final progress = <double>[];

      final result = await composeMp3File(source.path, output.path, [
        frameRange(0, 3),
        frameRange(6, 9),
      ], onProgress: progress.add);

      expect(result, isNotNull);
      final bytes = await output.readAsBytes();
      final info = inspectMp3(bytes)!;
      expect(mp3FrameMarkers(bytes), [0, 1, 2, 6, 7, 8]);
      expect(id3v2Size(bytes), 0);
      expect(isVbrHeaderFrame(bytes, parseFrameAt(bytes, 0)!), isFalse);
      expect(result!.frameCount, 6);
      expect(result.durationMs, info.durationMs);
      expect(result.sizeBytes, bytes.length);
      expect(await source.readAsBytes(), original);
      expect(progress.first, 0);
      expect(progress.last, 1);
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i], greaterThanOrEqualTo(progress[i - 1]));
      }
    });

    test('composes reordered and repeated ranges without rescanning', () async {
      final dir = await Directory.systemTemp.createTemp('dt_mp3_reorder');
      addTearDown(() => dir.delete(recursive: true));
      final source = File('${dir.path}/source.mp3');
      final output = File('${dir.path}/output.mp3');
      await source.writeAsBytes(numberedMp3File(12));
      final later = frameRange(6, 9);
      final earlier = frameRange(0, 3);

      final result = await composeMp3File(source.path, output.path, [
        later,
        earlier,
        later,
      ]);

      expect(result?.frameCount, 9);
      expect(mp3FrameMarkers(await output.readAsBytes()), [
        6,
        7,
        8,
        0,
        1,
        2,
        6,
        7,
        8,
      ]);
      expect(
        result?.durationMs,
        inspectMp3(await output.readAsBytes())?.durationMs,
      );
    });

    test(
      'cancellation preserves the destination and removes temp data',
      () async {
        final dir = await Directory.systemTemp.createTemp('dt_mp3_cancel');
        addTearDown(() => dir.delete(recursive: true));
        final source = File('${dir.path}/source.mp3');
        final output = File('${dir.path}/output.mp3');
        final temporary = File('${output.path}.tmp');
        final original = numberedMp3File(5000);
        const priorOutput = [9, 8, 7];
        await source.writeAsBytes(original);
        await output.writeAsBytes(priorOutput);
        await temporary.writeAsBytes([1, 2, 3]);
        final cancel = Completer<void>();

        final result = await composeMp3File(
          source.path,
          output.path,
          [frameRange(0, 5000)],
          cancelSignal: cancel.future,
          onProgress: (progress) {
            if (progress >= 0.56 && !cancel.isCompleted) cancel.complete();
          },
        );

        expect(result, isNull);
        expect(await output.readAsBytes(), priorOutput);
        expect(await temporary.exists(), isFalse);
        expect(await source.readAsBytes(), original);
      },
    );

    test('invalid or empty selections do not create an output', () async {
      final dir = await Directory.systemTemp.createTemp('dt_mp3_empty');
      addTearDown(() => dir.delete(recursive: true));
      final source = File('${dir.path}/source.mp3');
      final output = File('${dir.path}/output.mp3');
      await source.writeAsBytes(numberedMp3File(3));

      expect(
        await composeMp3File(source.path, output.path, [frameRange(20, 21)]),
        isNull,
      );
      expect(await output.exists(), isFalse);
      expect(
        await composeMp3File(source.path, output.path, const [
          (startMs: 10, endMs: 10),
        ]),
        isNull,
      );
      expect(await output.exists(), isFalse);
      expect(await File('${output.path}.tmp').exists(), isFalse);
    });
  });

  group('id3', () {
    test('v2 roundtrip with Hebrew text', () {
      const tags = TrackTags(
        title: 'בוקר חדש 9.6.26',
        artist: 'eco99fm',
        album: 'פודקאסט',
        trackNumber: 7,
      );
      final block = buildId3v2(tags);
      expect(id3v2Size(block), block.length);
    });

    test('v1 trailer layout', () {
      final block = buildId3v1(
        const TrackTags(title: 'Song', trackNumber: 300),
      );
      expect(String.fromCharCodes(block.sublist(0, 3)), 'TAG');
      expect(block[126], 255); // clamped
      expect(block.length, 128);
    });

    test('roundtrips extended v2.3 metadata and cover artwork', () async {
      final dir = await Directory.systemTemp.createTemp('dt_id3');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/tagged.mp3');
      await file.writeAsBytes(mp3File(20));
      final artwork = Uint8List.fromList([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]);
      final tags = TrackTags(
        title: 'עריכה מלאה',
        artist: 'Artist',
        album: 'Album',
        albumArtist: 'Various',
        trackNumber: 2,
        discNumber: 1,
        genre: 'Podcast',
        year: 2026,
        comment: 'Edited in DriveTuner',
        artwork: artwork,
      );

      expect(await writeTags(file.path, tags), isTrue);
      final read = await readTags(file.path);
      expect(read.title, tags.title);
      expect(read.albumArtist, tags.albumArtist);
      expect(read.discNumber, 1);
      expect(read.genre, 'Podcast');
      expect(read.year, 2026);
      expect(read.comment, tags.comment);
      expect(read.artwork, artwork);
    });

    test('strips standard text terminators for every ID3 encoding', () async {
      final dir = await Directory.systemTemp.createTemp('dt_id3_terminators');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/terminated.mp3');
      final tag = id3v23([
        id3TextFrame('TIT2', 0, [...latin1.encode('Latin title'), 0, 0]),
        id3TextFrame('TPE1', 3, [...utf8.encode('UTF-8 artist'), 0]),
        id3TextFrame('TALB', 1, [
          0xff,
          0xfe,
          ...'אלבום'.codeUnits.expand((unit) => [unit & 0xff, unit >> 8]),
          0,
          0,
        ]),
      ]);
      await file.writeAsBytes([...tag, ...mp3File(4)]);

      final tags = await readTags(file.path);
      expect(tags.title, 'Latin title');
      expect(tags.artist, 'UTF-8 artist');
      expect(tags.album, 'אלבום');
      expect(
        '${tags.title}${tags.artist}${tags.album}',
        isNot(contains('\u0000')),
      );
    });

    test('strips ID3v1 NUL padding from imported fields', () async {
      final dir = await Directory.systemTemp.createTemp('dt_id3_v1_padding');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/v1.mp3');
      await file.writeAsBytes([
        ...mp3File(4),
        ...buildId3v1(
          const TrackTags(
            title: 'Padded',
            artist: 'Artist',
            album: 'Album',
            comment: 'Comment',
          ),
        ),
      ]);

      final tags = await readTags(file.path);
      expect(tags.title, 'Padded');
      expect(tags.artist, 'Artist');
      expect(tags.album, 'Album');
      expect(tags.comment, 'Comment');
      expect(
        '${tags.title}${tags.artist}${tags.album}${tags.comment}',
        isNot(contains('\u0000')),
      );
    });

    test('can omit the legacy ID3v1 trailer', () async {
      final dir = await Directory.systemTemp.createTemp('dt_id3_v2_only');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/tagged.mp3');
      await file.writeAsBytes(mp3File(20));

      expect(
        await writeTags(
          file.path,
          const TrackTags(title: 'Modern only'),
          writeId3v1: false,
        ),
        isTrue,
      );
      final bytes = await file.readAsBytes();
      expect(
        String.fromCharCodes(
          bytes.sublist(bytes.length - 128, bytes.length - 125),
        ),
        isNot('TAG'),
      );
    });

    test(
      'corrupt oversized ID3 headers fall back to the bounded v1 read',
      () async {
        final dir = await Directory.systemTemp.createTemp('dt_id3_bounded');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/corrupt.mp3');
        final corruptHeader = Uint8List.fromList([
          0x49,
          0x44,
          0x33,
          3,
          0,
          0,
          0x7F,
          0x7F,
          0x7F,
          0x7F,
        ]);
        await file.writeAsBytes([
          ...corruptHeader,
          ...List<int>.filled(512, 0),
          ...buildId3v1(const TrackTags(title: 'Safe fallback')),
        ]);

        expect((await readTags(file.path)).title, 'Safe fallback');
      },
    );
  });
}
