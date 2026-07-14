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
    this.albumArtist = '',
    this.trackNumber = 0,
    this.discNumber = 0,
    this.genre = '',
    this.year = 0,
    this.comment = '',
    this.artwork,
    this.artworkMime = 'image/jpeg',
  });

  final String title;
  final String artist;
  final String album;
  final String albumArtist;
  final int trackNumber;
  final int discNumber;
  final String genre;
  final int year;
  final String comment;
  final Uint8List? artwork;
  final String artworkMime;

  TrackTags copyWith({
    String? title,
    String? artist,
    String? album,
    String? albumArtist,
    int? trackNumber,
    int? discNumber,
    String? genre,
    int? year,
    String? comment,
    Uint8List? artwork,
    bool removeArtwork = false,
    String? artworkMime,
  }) => TrackTags(
    title: title ?? this.title,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    albumArtist: albumArtist ?? this.albumArtist,
    trackNumber: trackNumber ?? this.trackNumber,
    discNumber: discNumber ?? this.discNumber,
    genre: genre ?? this.genre,
    year: year ?? this.year,
    comment: comment ?? this.comment,
    artwork: removeArtwork ? null : artwork ?? this.artwork,
    artworkMime: artworkMime ?? this.artworkMime,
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

Uint8List _rawFrame(String id, Uint8List body) {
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

Uint8List _commentFrame(String value) {
  final content = BytesBuilder()
    ..addByte(0x01)
    ..add(ascii.encode('eng'))
    ..add([0xFF, 0xFE, 0x00, 0x00]); // empty UTF-16 description
  for (final unit in value.codeUnits) {
    content
      ..addByte(unit & 0xFF)
      ..addByte((unit >> 8) & 0xFF);
  }
  return _rawFrame('COMM', content.takeBytes());
}

Uint8List _artworkFrame(Uint8List artwork, String mime) {
  final content = BytesBuilder()
    ..addByte(0x00) // ISO-8859-1 for MIME/description
    ..add(latin1.encode(mime))
    ..addByte(0)
    ..addByte(0x03) // front cover
    ..addByte(0) // empty description
    ..add(artwork);
  return _rawFrame('APIC', content.takeBytes());
}

/// Builds a complete ID3v2.3 tag block.
Uint8List buildId3v2(TrackTags tags) {
  final frames = BytesBuilder()
    ..add(_utf16Frame('TIT2', tags.title))
    ..add(_utf16Frame('TPE1', tags.artist))
    ..add(_utf16Frame('TALB', tags.album));
  if (tags.albumArtist.isNotEmpty) {
    frames.add(_utf16Frame('TPE2', tags.albumArtist));
  }
  if (tags.trackNumber > 0) {
    frames.add(_utf16Frame('TRCK', tags.trackNumber.toString()));
  }
  if (tags.discNumber > 0) {
    frames.add(_utf16Frame('TPOS', tags.discNumber.toString()));
  }
  if (tags.genre.isNotEmpty) frames.add(_utf16Frame('TCON', tags.genre));
  if (tags.year > 0) frames.add(_utf16Frame('TYER', tags.year.toString()));
  if (tags.comment.isNotEmpty) frames.add(_commentFrame(tags.comment));
  if (tags.artwork case final artwork? when artwork.isNotEmpty) {
    frames.add(_artworkFrame(artwork, tags.artworkMime));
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
  if (tags.year > 0) put(tags.year.toString(), 93, 4);
  put(tags.comment, 97, 28);
  block[125] = 0;
  block[126] = tags.trackNumber.clamp(0, 255);
  block[127] = 12; // genre: Other
  return block;
}

/// Rewrites [path] (an MP3 file) with fresh ID3v2 + ID3v1 tags.
Future<bool> writeTags(
  String path,
  TrackTags tags, {
  bool writeId3v1 = true,
}) async {
  final file = File(path);
  if (!await file.exists()) return false;
  final tmp = File('$path.tagtmp');
  RandomAccessFile? reader;
  RandomAccessFile? writer;
  try {
    reader = await file.open(mode: FileMode.read);
    final length = await reader.length();
    final header = await reader.read(length < 10 ? length : 10);
    var start = id3v2Size(header);
    if (start > length) start = 0;
    var end = length;
    if (end - start >= 128) {
      await reader.setPosition(end - 128);
      final trailer = await reader.read(3);
      if (trailer.length == 3 &&
          trailer[0] == 0x54 &&
          trailer[1] == 0x41 &&
          trailer[2] == 0x47) {
        end -= 128;
      }
    }

    writer = await tmp.open(mode: FileMode.write);
    await writer.writeFrom(buildId3v2(tags));
    await reader.setPosition(start);
    var remaining = end - start;
    const blockSize = 256 * 1024;
    while (remaining > 0) {
      final block = await reader.read(
        remaining < blockSize ? remaining : blockSize,
      );
      if (block.isEmpty) throw const FileSystemException('Unexpected EOF');
      await writer.writeFrom(block);
      remaining -= block.length;
    }
    if (writeId3v1) await writer.writeFrom(buildId3v1(tags));
    await writer.flush();
    await reader.close();
    reader = null;
    await writer.close();
    writer = null;
    await tmp.rename(path);
    return true;
  } catch (_) {
    try {
      await reader?.close();
    } catch (_) {}
    try {
      await writer?.close();
    } catch (_) {}
    try {
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {}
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
    final file = File(path);
    if (!await file.exists()) return const TrackTags();
    final reader = await file.open(mode: FileMode.read);
    late final Uint8List bytes;
    Uint8List? v1;
    try {
      final length = await reader.length();
      final header = await reader.read(length < 10 ? length : 10);
      final tagSize = id3v2Size(header);
      // Covers large embedded artwork while preventing a corrupt header from
      // allocating memory proportional to the audio file.
      const maxTagBytes = 16 * 1024 * 1024;
      if (tagSize > 10 && tagSize <= length && tagSize <= maxTagBytes) {
        await reader.setPosition(0);
        bytes = await reader.read(tagSize);
      } else {
        bytes = header;
      }
      if (length >= 128) {
        await reader.setPosition(length - 128);
        final trailer = await reader.read(128);
        if (trailer.length == 128 &&
            trailer[0] == 0x54 &&
            trailer[1] == 0x41 &&
            trailer[2] == 0x47) {
          v1 = trailer;
        }
      }
    } finally {
      await reader.close();
    }
    var title = '', artist = '', album = '', albumArtist = '';
    var genre = '', comment = '';
    var trackNumber = 0, discNumber = 0, year = 0;
    Uint8List? artwork;
    var artworkMime = 'image/jpeg';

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
            case 'TPE2':
              albumArtist = text;
            case 'TPOS':
              discNumber = int.tryParse(text.split('/').first) ?? 0;
            case 'TCON':
              genre = text;
            case 'TYER':
            case 'TDRC':
              year =
                  int.tryParse(RegExp(r'\d{4}').stringMatch(text) ?? '') ?? 0;
          }
        } else if (id == 'COMM' && size > 5) {
          final encoding = bytes[offset + 10];
          var dataStart = offset + 14; // encoding + language
          final frameEnd = offset + 10 + size;
          if (encoding == 0 || encoding == 3) {
            while (dataStart < frameEnd && bytes[dataStart++] != 0) {}
          } else {
            while (dataStart + 1 < frameEnd) {
              if (bytes[dataStart] == 0 && bytes[dataStart + 1] == 0) {
                dataStart += 2;
                break;
              }
              dataStart += 2;
            }
          }
          comment = _decodeText(
            encoding,
            Uint8List.sublistView(bytes, dataStart, frameEnd),
          ).trim();
        } else if (id == 'APIC' && size > 4) {
          final frameStart = offset + 10;
          final frameEnd = frameStart + size;
          var cursor = frameStart + 1;
          final mimeStart = cursor;
          while (cursor < frameEnd && bytes[cursor] != 0) {
            cursor++;
          }
          artworkMime = latin1.decode(bytes.sublist(mimeStart, cursor));
          cursor += 2; // terminator + picture type
          final encoding = bytes[frameStart];
          if (encoding == 0 || encoding == 3) {
            while (cursor < frameEnd && bytes[cursor++] != 0) {}
          } else {
            while (cursor + 1 < frameEnd) {
              if (bytes[cursor] == 0 && bytes[cursor + 1] == 0) {
                cursor += 2;
                break;
              }
              cursor += 2;
            }
          }
          if (cursor < frameEnd) {
            artwork = Uint8List.fromList(bytes.sublist(cursor, frameEnd));
          }
        }
        offset += 10 + size;
      }
    }

    if (v1 case final trailer?) {
      String field(int start, int len) => latin1
          .decode(trailer.sublist(start, start + len))
          .replaceAll('\x00', '')
          .trim();
      if (title.isEmpty) title = field(3, 30);
      if (artist.isEmpty) artist = field(33, 30);
      if (album.isEmpty) album = field(63, 30);
      if (trackNumber == 0 && trailer[125] == 0) {
        trackNumber = trailer[126];
      }
      if (year == 0) year = int.tryParse(field(93, 4)) ?? 0;
      if (comment.isEmpty) comment = field(97, 28);
    }

    return TrackTags(
      title: title,
      artist: artist,
      album: album,
      albumArtist: albumArtist,
      trackNumber: trackNumber,
      discNumber: discNumber,
      genre: genre,
      year: year,
      comment: comment,
      artwork: artwork,
      artworkMime: artworkMime,
    );
  } catch (_) {
    return const TrackTags();
  }
}
