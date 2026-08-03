/// Pure-Dart MP3 bitstream tools: frame parsing, duration, lossless editing.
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
  return _parseFrameHeader(
    bytes[offset],
    bytes[offset + 1],
    bytes[offset + 2],
    offset,
    bytes.length,
  );
}

Mp3Frame? _parseFrameHeader(
  int b1,
  int b2,
  int b3,
  int offset,
  int? availableEnd,
) {
  if (b1 != 0xFF || (b2 & 0xE0) != 0xE0) return null;

  final versionBits = (b2 >> 3) & 0x03; // 3=MPEG1, 2=MPEG2, 0=MPEG2.5
  final layerBits = (b2 >> 1) & 0x03; // 1=Layer III
  if (versionBits == 1 || layerBits != 1) return null;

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
  if (size <= 4 || (availableEnd != null && offset + size > availableEnd)) {
    return null;
  }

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
  const Mp3Info({
    required this.durationMs,
    required this.frameCount,
    this.averageBitrateKbps = 0,
    this.isVbr = false,
  });
  final int durationMs;
  final int frameCount;
  final int averageBitrateKbps;
  final bool isVbr;
}

/// A half-open source-time range used by [composeMp3File].
typedef Mp3SourceRange = ({int startMs, int endMs});

/// Details of a successfully composed MP3 bitstream.
class Mp3ComposeResult {
  const Mp3ComposeResult({
    required this.durationMs,
    required this.frameCount,
    required this.sizeBytes,
  });

  /// Actual duration of the copied whole frames, rounded to milliseconds.
  final int durationMs;

  final int frameCount;
  final int sizeBytes;
}

/// Walks all frames and returns total duration.
Mp3Info? inspectMp3(Uint8List bytes) {
  var offset = id3v2Size(bytes);
  var duration = 0.0;
  var frames = 0;
  var audioBytes = 0;
  final bitrates = <int>{};
  while (offset < bytes.length - 4) {
    final frame = parseFrameAt(bytes, offset);
    if (frame == null) {
      offset++;
      continue;
    }
    if (!(frames == 0 && isVbrHeaderFrame(bytes, frame))) {
      duration += frame.durationMs;
      audioBytes += frame.sizeBytes;
      bitrates.add(frame.bitrateKbps);
    }
    frames++;
    offset += frame.sizeBytes;
  }
  if (frames == 0) return null;
  return Mp3Info(
    durationMs: duration.round(),
    frameCount: frames,
    averageBitrateKbps: duration <= 0 ? 0 : (audioBytes * 8 / duration).round(),
    isVbr: bitrates.length > 1,
  );
}

/// Streams MP3 frame inspection from disk with a small rolling buffer.
Future<Mp3Info?> inspectMp3File(String path) async {
  final file = File(path);
  if (!await file.exists()) return null;
  final reader = await file.open(mode: FileMode.read);
  try {
    final length = await reader.length();
    final prefix = await reader.read(length < 10 ? length : 10);
    var offset = id3v2Size(prefix);
    if (offset > length) offset = 0;
    var bufferStart = -1;
    var buffer = Uint8List(0);

    Future<Uint8List> at(int position, int minimumBytes) async {
      final relative = position - bufferStart;
      if (relative >= 0 && relative + minimumBytes <= buffer.length) {
        return Uint8List.sublistView(buffer, relative, relative + minimumBytes);
      }
      await reader.setPosition(position);
      final remaining = length - position;
      const blockSize = 64 * 1024;
      final wanted = remaining < blockSize ? remaining : blockSize;
      buffer = await reader.read(wanted);
      bufferStart = position;
      final count = minimumBytes < buffer.length ? minimumBytes : buffer.length;
      return Uint8List.sublistView(buffer, 0, count);
    }

    var duration = 0.0;
    var frames = 0;
    var audioBytes = 0;
    final bitrates = <int>{};
    while (offset + 4 <= length) {
      final header = await at(offset, 4);
      if (header.length < 4) break;
      final frame = _parseFrameHeader(
        header[0],
        header[1],
        header[2],
        offset,
        length,
      );
      if (frame == null) {
        offset++;
        continue;
      }
      var skipVbr = false;
      if (frames == 0) {
        final probeLength = frame.sizeBytes < 44 ? frame.sizeBytes : 44;
        final probe = await at(offset, probeLength);
        skipVbr = isVbrHeaderFrame(
          probe,
          Mp3Frame(
            offset: 0,
            sizeBytes: frame.sizeBytes,
            durationMs: frame.durationMs,
            sampleRate: frame.sampleRate,
            bitrateKbps: frame.bitrateKbps,
          ),
        );
      }
      if (!skipVbr) {
        duration += frame.durationMs;
        audioBytes += frame.sizeBytes;
        bitrates.add(frame.bitrateKbps);
      }
      frames++;
      offset += frame.sizeBytes;
    }
    if (frames == 0) return null;
    return Mp3Info(
      durationMs: duration.round(),
      frameCount: frames,
      averageBitrateKbps: duration <= 0
          ? 0
          : (audioBytes * 8 / duration).round(),
      isVbr: bitrates.length > 1,
    );
  } finally {
    await reader.close();
  }
}

class _Mp3ByteSpan {
  _Mp3ByteSpan(this.offset, this.length);

  final int offset;
  int length;
}

class _IndexedMp3Range {
  _IndexedMp3Range(this.range);

  final Mp3SourceRange range;
  final List<_Mp3ByteSpan> spans = [];
  int frameCount = 0;
  int sizeBytes = 0;
  double durationMs = 0;

  void addFrame(Mp3Frame frame) {
    final previous = spans.lastOrNull;
    if (previous != null && previous.offset + previous.length == frame.offset) {
      previous.length += frame.sizeBytes;
    } else {
      spans.add(_Mp3ByteSpan(frame.offset, frame.sizeBytes));
    }
    frameCount++;
    sizeBytes += frame.sizeBytes;
    durationMs += frame.durationMs;
  }
}

/// Losslessly composes [ranges] from one MP3 source into [outputPath].
///
/// The source is scanned once. Only compact byte spans for the requested whole
/// frames are retained, then those spans are copied in caller order, including
/// reordered or repeated ranges. ID3 data and a leading Xing/Info/VBRI frame
/// are deliberately omitted because their metadata does not describe the new
/// bitstream.
///
/// The destination is installed from `outputPath.tmp` only after every range
/// has been copied successfully. Invalid ranges, cancellation, an unsupported
/// source, or a range containing no complete frame returns null and leaves an
/// existing destination untouched.
Future<Mp3ComposeResult?> composeMp3File(
  String inputPath,
  String outputPath,
  List<Mp3SourceRange> ranges, {
  void Function(double fraction)? onProgress,
  Future<void>? cancelSignal,
}) async {
  final orderedRanges = List<Mp3SourceRange>.of(ranges, growable: false);
  if (orderedRanges.isEmpty ||
      orderedRanges.any(
        (range) => range.startMs < 0 || range.endMs <= range.startMs,
      )) {
    return null;
  }

  final input = File(inputPath);
  final output = File(outputPath);
  final normalizedInput = input.absolute.uri.normalizePath().toFilePath();
  final normalizedOutput = output.absolute.uri.normalizePath().toFilePath();
  if (normalizedInput == normalizedOutput || !await input.exists()) {
    return null;
  }
  await output.parent.create(recursive: true);
  final temporary = File('$outputPath.tmp');
  if (await temporary.exists()) await temporary.delete();

  var cancelled = false;
  cancelSignal?.then<void>(
    (_) => cancelled = true,
    onError: (_, _) => cancelled = true,
  );
  RandomAccessFile? reader;
  RandomAccessFile? writer;
  var installed = false;
  var lastProgress = -1.0;

  void report(double fraction) {
    final value = fraction.clamp(0.0, 1.0).toDouble();
    if (value == 1 || value - lastProgress >= 0.01) {
      lastProgress = value;
      onProgress?.call(value);
    }
  }

  try {
    report(0);
    reader = await input.open(mode: FileMode.read);
    if (cancelled) return null;
    final sourceLength = await reader.length();
    final prefix = await reader.read(sourceLength < 10 ? sourceLength : 10);
    var offset = id3v2Size(Uint8List.fromList(prefix));
    if (offset > sourceLength) offset = 0;

    var bufferStart = -1;
    var scanBuffer = Uint8List(0);
    Future<Uint8List> bytesAt(int position, int minimumBytes) async {
      final relative = position - bufferStart;
      if (relative >= 0 && relative + minimumBytes <= scanBuffer.length) {
        return Uint8List.sublistView(
          scanBuffer,
          relative,
          relative + minimumBytes,
        );
      }
      await reader!.setPosition(position);
      final remaining = sourceLength - position;
      const blockSize = 64 * 1024;
      final wanted = remaining < blockSize ? remaining : blockSize;
      scanBuffer = await reader.read(wanted);
      bufferStart = position;
      final count = minimumBytes < scanBuffer.length
          ? minimumBytes
          : scanBuffer.length;
      return Uint8List.sublistView(scanBuffer, 0, count);
    }

    final indexedByRange = <Mp3SourceRange, _IndexedMp3Range>{};
    for (final range in orderedRanges) {
      indexedByRange.putIfAbsent(range, () => _IndexedMp3Range(range));
    }
    final maxEndMs = indexedByRange.keys
        .map((range) => range.endMs)
        .reduce((first, second) => first > second ? first : second);

    var currentMs = 0.0;
    var firstFrame = true;
    while (offset + 4 <= sourceLength && !cancelled) {
      final header = await bytesAt(offset, 4);
      if (header.length < 4) break;
      final frame = _parseFrameHeader(
        header[0],
        header[1],
        header[2],
        offset,
        sourceLength,
      );
      if (frame == null) {
        offset++;
        if (sourceLength > 0) report(offset / sourceLength * 0.5);
        continue;
      }

      var vbrHeader = false;
      if (firstFrame) {
        final probeLength = frame.sizeBytes < 44 ? frame.sizeBytes : 44;
        final probe = await bytesAt(offset, probeLength);
        vbrHeader = isVbrHeaderFrame(
          probe,
          Mp3Frame(
            offset: 0,
            sizeBytes: frame.sizeBytes,
            durationMs: frame.durationMs,
            sampleRate: frame.sampleRate,
            bitrateKbps: frame.bitrateKbps,
          ),
        );
        firstFrame = false;
      }

      if (!vbrHeader) {
        final frameStartMs = currentMs;
        final frameEndMs = frameStartMs + frame.durationMs;
        for (final indexed in indexedByRange.values) {
          if (frameStartMs >= indexed.range.startMs &&
              frameEndMs <= indexed.range.endMs + 1) {
            indexed.addFrame(frame);
          }
        }
        currentMs = frameEndMs;
        if (currentMs > maxEndMs + 1) break;
      }
      offset += frame.sizeBytes;
      if (sourceLength > 0) report(offset / sourceLength * 0.5);
    }

    if (cancelled ||
        indexedByRange.values.any((indexed) => indexed.frameCount == 0)) {
      return null;
    }
    final orderedIndex = [
      for (final range in orderedRanges) indexedByRange[range]!,
    ];
    final outputBytes = orderedIndex.fold<int>(
      0,
      (total, indexed) => total + indexed.sizeBytes,
    );
    final outputFrames = orderedIndex.fold<int>(
      0,
      (total, indexed) => total + indexed.frameCount,
    );
    final outputDuration = orderedIndex.fold<double>(
      0,
      (total, indexed) => total + indexed.durationMs,
    );
    if (outputBytes <= 0 || outputFrames <= 0) return null;

    report(0.5);
    writer = await temporary.open(mode: FileMode.write);
    final copyBuffer = Uint8List(128 * 1024);
    var copiedBytes = 0;
    for (final indexed in orderedIndex) {
      for (final span in indexed.spans) {
        await reader.setPosition(span.offset);
        var remaining = span.length;
        while (remaining > 0) {
          if (cancelled) return null;
          final count = remaining < copyBuffer.length
              ? remaining
              : copyBuffer.length;
          final read = await reader.readInto(copyBuffer, 0, count);
          if (read <= 0) {
            throw FileSystemException(
              'MP3 source changed while composing',
              inputPath,
            );
          }
          if (cancelled) return null;
          await writer.writeFrom(copyBuffer, 0, read);
          remaining -= read;
          copiedBytes += read;
          // Reserve 100% for the atomic install, not merely the final write.
          report(0.5 + copiedBytes / outputBytes * 0.49);
        }
      }
    }
    if (cancelled || copiedBytes != outputBytes) return null;
    await writer.flush();
    await writer.close();
    writer = null;
    await reader.close();
    reader = null;
    if (cancelled) return null;

    await temporary.rename(outputPath);
    installed = true;
    report(1);
    return Mp3ComposeResult(
      durationMs: outputDuration.round(),
      frameCount: outputFrames,
      sizeBytes: outputBytes,
    );
  } finally {
    try {
      await writer?.close();
    } catch (_) {}
    try {
      await reader?.close();
    } catch (_) {}
    if (!installed) {
      try {
        if (await temporary.exists()) await temporary.delete();
      } catch (_) {}
    }
  }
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
  int endMs, {
  void Function(double fraction)? onProgress,
  Future<void>? cancelSignal,
}) async {
  final result = await composeMp3File(
    inputPath,
    outputPath,
    [(startMs: startMs, endMs: endMs)],
    onProgress: onProgress,
    cancelSignal: cancelSignal,
  );
  return result != null;
}
