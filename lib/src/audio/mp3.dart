/// Pure-Dart MP3 bitstream tools: frame parsing, duration, lossless trim.
///
/// Supports MPEG-1/2/2.5 Layer III, skips ID3v2 headers, drops VBR
/// (Xing/Info/VBRI) headers when trimming since their seek tables become
/// invalid after a cut.
library;

import 'dart:io';
import 'dart:typed_data';

class Mp3Frame {
  const Mp3Frame({
    required this.offset,
    required this.sizeBytes,
    required this.durationMs,
    required this.sampleRate,
    required this.bitrateKbps,
  });

  final int offset;
  final int sizeBytes;
  final double durationMs;
  final int sampleRate;
  final int bitrateKbps;
}

const _bitratesV1L3 = [
  0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0, //
];
const _bitratesV2L3 = [
  0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0, //
];
const _sampleRatesV1 = [44100, 48000, 32000, 0];
const _sampleRatesV2 = [22050, 24000, 16000, 0];
const _sampleRatesV25 = [11025, 12000, 8000, 0];

/// Returns the size of an ID3v2 tag at the start of [bytes], or 0.
int id3v2Size(Uint8List bytes) {
  if (bytes.length < 10) return 0;
  if (bytes[0] != 0x49 || bytes[1] != 0x44 || bytes[2] != 0x33) return 0;
  // Syncsafe integer.
  final size = (bytes[6] << 21) | (bytes[7] << 14) | (bytes[8] << 7) | bytes[9];
  final footer = (bytes[5] & 0x10) != 0 ? 10 : 0;
  return 10 + size + footer;
}

/// Parses the frame at [offset], or returns null if not a valid header.
Mp3Frame? parseFrameAt(Uint8List bytes, int offset) {
  if (offset + 4 > bytes.length) return null;
  final b1 = bytes[offset];
  final b2 = bytes[offset + 1];
  if (b1 != 0xFF || (b2 & 0xE0) != 0xE0) return null;

  final versionBits = (b2 >> 3) & 0x03; // 3=MPEG1, 2=MPEG2, 0=MPEG2.5
  final layerBits = (b2 >> 1) & 0x03; // 1=Layer III
  if (versionBits == 1 || layerBits != 1) return null;

  final b3 = bytes[offset + 2];
  final bitrateIdx = (b3 >> 4) & 0x0F;
  final sampleRateIdx = (b3 >> 2) & 0x03;
  final padding = (b3 >> 1) & 0x01;
  if (bitrateIdx == 0 || bitrateIdx == 15 || sampleRateIdx == 3) return null;

  final isV1 = versionBits == 3;
  final bitrate = (isV1 ? _bitratesV1L3 : _bitratesV2L3)[bitrateIdx];
  final sampleRate = switch (versionBits) {
    3 => _sampleRatesV1[sampleRateIdx],
    2 => _sampleRatesV2[sampleRateIdx],
    _ => _sampleRatesV25[sampleRateIdx],
  };
  final samplesPerFrame = isV1 ? 1152 : 576;
  final coeff = samplesPerFrame ~/ 8;
  final size = (coeff * bitrate * 1000) ~/ sampleRate + padding;
  if (size <= 4 || offset + size > bytes.length) return null;

  return Mp3Frame(
    offset: offset,
    sizeBytes: size,
    durationMs: samplesPerFrame * 1000.0 / sampleRate,
    sampleRate: sampleRate,
    bitrateKbps: bitrate,
  );
}

/// True if the frame at [frame] carries a Xing/Info/VBRI header
/// (a metadata-only first frame written by encoders).
bool isVbrHeaderFrame(Uint8List bytes, Mp3Frame frame) {
  final end = frame.offset + frame.sizeBytes;
  for (var i = frame.offset + 4; i + 4 <= end && i < frame.offset + 40; i++) {
    final tag = String.fromCharCodes(bytes.sublist(i, i + 4));
    if (tag == 'Xing' || tag == 'Info' || tag == 'VBRI') return true;
  }
  return false;
}

class Mp3Info {
  const Mp3Info({required this.durationMs, required this.frameCount});
  final int durationMs;
  final int frameCount;
}

/// Walks all frames and returns total duration.
Mp3Info? inspectMp3(Uint8List bytes) {
  var offset = id3v2Size(bytes);
  var duration = 0.0;
  var frames = 0;
  while (offset < bytes.length - 4) {
    final frame = parseFrameAt(bytes, offset);
    if (frame == null) {
      offset++;
      continue;
    }
    if (!(frames == 0 && isVbrHeaderFrame(bytes, frame))) {
      duration += frame.durationMs;
    }
    frames++;
    offset += frame.sizeBytes;
  }
  if (frames == 0) return null;
  return Mp3Info(durationMs: duration.round(), frameCount: frames);
}

/// Losslessly trims [input] MP3 bytes to [startMs, endMs), returning the new
/// bitstream (no ID3 tags — callers re-tag), or null if no frames matched.
Uint8List? trimMp3(Uint8List input, int startMs, int endMs) {
  if (endMs <= startMs) return null;
  var offset = id3v2Size(input);
  final out = BytesBuilder(copy: false);
  var currentMs = 0.0;
  var first = true;
  while (offset < input.length - 4) {
    final frame = parseFrameAt(input, offset);
    if (frame == null) {
      offset++;
      continue;
    }
    final skipVbr = first && isVbrHeaderFrame(input, frame);
    first = false;
    if (!skipVbr) {
      if (currentMs >= startMs && currentMs + frame.durationMs <= endMs + 1) {
        out.add(
          Uint8List.sublistView(
            input,
            frame.offset,
            frame.offset + frame.sizeBytes,
          ),
        );
      }
      currentMs += frame.durationMs;
      if (currentMs > endMs) break;
    }
    offset += frame.sizeBytes;
  }
  final bytes = out.takeBytes();
  return bytes.isEmpty ? null : bytes;
}

/// Trims an MP3 file on disk. Returns true on success.
Future<bool> trimMp3File(
  String inputPath,
  String outputPath,
  int startMs,
  int endMs,
) async {
  final input = File(inputPath);
  if (!await input.exists()) return false;
  final bytes = await input.readAsBytes();
  final trimmed = trimMp3(bytes, startMs, endMs);
  if (trimmed == null) return false;
  final out = File(outputPath);
  await out.parent.create(recursive: true);
  final tmp = File('$outputPath.tmp');
  await tmp.writeAsBytes(trimmed, flush: true);
  await tmp.rename(outputPath);
  return true;
}
