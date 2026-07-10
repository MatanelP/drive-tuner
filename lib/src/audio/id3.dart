/// Pure-Dart ID3 tag reading and writing.
///
/// Writes an ID3v2.3 tag (UTF-16 with BOM, so Hebrew and other non-Latin
/// titles are preserved) at the head of the file plus an ID3v1.1 trailer for
/// legacy hardware players. Reads v2.3/v2.4 text frames and v1 as fallback.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'mp3.dart' show id3v2Size;

class TrackTags {
  const TrackTags({
    this.title = '',
    this.artist = '',
    this.album = '',
    this.trackNumber = 0,
  });

  final String title;
  final String artist;
  final String album;
  final int trackNumber;

  TrackTags copyWith({
    String? title,
    String? artist,
    String? album,
    int? trackNumber,
  }) => TrackTags(
    title: title ?? this.title,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    trackNumber: trackNumber ?? this.trackNumber,
  );
}

Uint8List _utf16Frame(String id, String value) {
  final codeUnits = value.codeUnits;
  final content = BytesBuilder()
    ..addByte(0x01) // UTF-16 with BOM
    ..addByte(0xFF)
    ..addByte(0xFE);
  for (final unit in codeUnits) {
    content.addByte(unit & 0xFF);
    content.addByte((unit >> 8) & 0xFF);
  }
  final body = content.takeBytes();
  final frame = BytesBuilder()
    ..add(ascii.encode(id))
    ..addByte((body.length >> 24) & 0xFF)
    ..addByte((body.length >> 16) & 0xFF)
    ..addByte((body.length >> 8) & 0xFF)
    ..addByte(body.length & 0xFF)
    ..addByte(0)
    ..addByte(0)
    ..add(body);
  return frame.takeBytes();
}

/// Builds a complete ID3v2.3 tag block.
Uint8List buildId3v2(TrackTags tags) {
  final frames = BytesBuilder()
    ..add(_utf16Frame('TIT2', tags.title))
    ..add(_utf16Frame('TPE1', tags.artist))
    ..add(_utf16Frame('TALB', tags.album));
  if (tags.trackNumber > 0) {
    frames.add(_utf16Frame('TRCK', tags.trackNumber.toString()));
  }
  final body = frames.takeBytes();
  final size = body.length;
  final header = Uint8List(10);
  header.setRange(0, 3, ascii.encode('ID3'));
  header[3] = 3; // v2.3
  header[4] = 0;
  header[5] = 0;
  header[6] = (size >> 21) & 0x7F;
  header[7] = (size >> 14) & 0x7F;
  header[8] = (size >> 7) & 0x7F;
  header[9] = size & 0x7F;
  final out = BytesBuilder()
    ..add(header)
    ..add(body);
  return out.takeBytes();
}

/// Builds an ID3v1.1 trailer (128 bytes). Latin-1 best effort.
Uint8List buildId3v1(TrackTags tags) {
  final block = Uint8List(128);
  block.setRange(0, 3, ascii.encode('TAG'));
  void put(String text, int offset, int max) {
    final bytes = latin1.encode(
      text.runes.map((r) => r <= 0xFF ? String.fromCharCode(r) : '?').join(),
    );
    block.setRange(
      offset,
      offset + (bytes.length > max ? max : bytes.length),
      bytes,
    );
  }

  put(tags.title, 3, 30);
  put(tags.artist, 33, 30);
  put(tags.album, 63, 30);
  block[125] = 0;
  block[126] = tags.trackNumber.clamp(0, 255);
  block[127] = 12; // genre: Other
  return block;
}

/// Rewrites [path] (an MP3 file) with fresh ID3v2 + ID3v1 tags.
Future<bool> writeTags(String path, TrackTags tags) async {
  final file = File(path);
  if (!await file.exists()) return false;
  try {
    final bytes = await file.readAsBytes();
    var start = id3v2Size(bytes);
    var end = bytes.length;
    if (end - start >= 128 &&
        bytes[end - 128] == 0x54 &&
        bytes[end - 127] == 0x41 &&
        bytes[end - 126] == 0x47) {
      end -= 128;
    }
    final out = BytesBuilder(copy: false)
      ..add(buildId3v2(tags))
      ..add(Uint8List.sublistView(bytes, start, end))
      ..add(buildId3v1(tags));
    final tmp = File('$path.tagtmp');
    await tmp.writeAsBytes(out.takeBytes(), flush: true);
    await tmp.rename(path);
    return true;
  } catch (_) {
    return false;
  }
}

String _decodeText(int encoding, Uint8List data) {
  if (data.isEmpty) return '';
  switch (encoding) {
    case 0: // Latin-1
      return latin1.decode(data).replaceAll('\x00', '');
    case 3: // UTF-8
      return utf8.decode(data, allowMalformed: true).replaceAll('\x00', '');
    default: // 1: UTF-16 BOM, 2: UTF-16BE
      var bytes = data;
      var bigEndian = encoding == 2;
      if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
        bytes = Uint8List.sublistView(bytes, 2);
      } else if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
        bytes = Uint8List.sublistView(bytes, 2);
        bigEndian = true;
      }
      final units = <int>[];
      for (var i = 0; i + 1 < bytes.length; i += 2) {
        units.add(
          bigEndian
              ? (bytes[i] << 8) | bytes[i + 1]
              : (bytes[i + 1] << 8) | bytes[i],
        );
      }
      return String.fromCharCodes(units).replaceAll('\x00', '');
  }
}

/// Reads tags from an MP3 file (v2 preferred, v1 fallback).
Future<TrackTags> readTags(String path) async {
  try {
    final bytes = await File(path).readAsBytes();
    var title = '', artist = '', album = '';
    var trackNumber = 0;

    final tagSize = id3v2Size(bytes);
    if (tagSize > 10) {
      final version = bytes[3];
      var offset = 10;
      final end = tagSize < bytes.length ? tagSize : bytes.length;
      while (offset + 10 <= end) {
        final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
        if (id == '\x00\x00\x00\x00') break;
        int size;
        if (version >= 4) {
          size =
              (bytes[offset + 4] << 21) |
              (bytes[offset + 5] << 14) |
              (bytes[offset + 6] << 7) |
              bytes[offset + 7];
        } else {
          size =
              (bytes[offset + 4] << 24) |
              (bytes[offset + 5] << 16) |
              (bytes[offset + 6] << 8) |
              bytes[offset + 7];
        }
        if (size <= 0 || offset + 10 + size > end) break;
        if (id.startsWith('T') && size > 1) {
          final encoding = bytes[offset + 10];
          final data = Uint8List.sublistView(
            bytes,
            offset + 11,
            offset + 10 + size,
          );
          final text = _decodeText(encoding, data).trim();
          switch (id) {
            case 'TIT2':
              title = text;
            case 'TPE1':
              artist = text;
            case 'TALB':
              album = text;
            case 'TRCK':
              trackNumber = int.tryParse(text.split('/').first) ?? 0;
          }
        }
        offset += 10 + size;
      }
    }

    if (title.isEmpty &&
        bytes.length >= 128 &&
        bytes[bytes.length - 128] == 0x54 &&
        bytes[bytes.length - 127] == 0x41 &&
        bytes[bytes.length - 126] == 0x47) {
      final v1 = bytes.sublist(bytes.length - 128);
      String field(int start, int len) => latin1
          .decode(v1.sublist(start, start + len))
          .replaceAll('\x00', '')
          .trim();
      title = field(3, 30);
      if (artist.isEmpty) artist = field(33, 30);
      if (album.isEmpty) album = field(63, 30);
      if (trackNumber == 0 && v1[125] == 0) trackNumber = v1[126];
    }

    return TrackTags(
      title: title,
      artist: artist,
      album: album,
      trackNumber: trackNumber,
    );
  } catch (_) {
    return const TrackTags();
  }
}
