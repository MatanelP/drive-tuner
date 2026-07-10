import 'dart:typed_data';

import 'package:drive_tuner/src/audio/id3.dart';
import 'package:drive_tuner/src/audio/mp3.dart';
import 'package:drive_tuner/src/audio/silence.dart';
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
  });

  group('silence detection', () {
    test('finds midpoints of long silences', () {
      // 100ms buckets: 20 loud, 10 silent (1s), 20 loud.
      final env = [
        ...List.filled(20, -10.0),
        ...List.filled(10, -50.0),
        ...List.filled(20, -10.0),
      ];
      final splits = detectSilenceSplits(
        env,
        100,
        options: const SilenceOptions(minSegmentMs: 1000),
      );
      expect(splits, [2500]); // silence spans 2000..3000ms
    });

    test('ignores short silences', () {
      final env = [
        ...List.filled(20, -10.0),
        ...List.filled(3, -50.0), // 300ms < 600ms minimum
        ...List.filled(20, -10.0),
      ];
      expect(detectSilenceSplits(env, 100), isEmpty);
    });

    test('enforces minimum segment spacing', () {
      final env = [
        ...List.filled(10, -10.0),
        ...List.filled(8, -50.0),
        ...List.filled(5, -10.0),
        ...List.filled(8, -50.0),
        ...List.filled(10, -10.0),
      ];
      // First silence midpoint (1400ms) is too close to the start; the
      // second (2700ms) satisfies the 2s minimum segment length.
      final splits = detectSilenceSplits(
        env,
        100,
        options: const SilenceOptions(minSegmentMs: 2000),
      );
      expect(splits, [2700]);
    });

    test('trailing silence is not a split point', () {
      final env = [...List.filled(20, -10.0), ...List.filled(30, -50.0)];
      expect(detectSilenceSplits(env, 100), isEmpty);
    });
  });
}
