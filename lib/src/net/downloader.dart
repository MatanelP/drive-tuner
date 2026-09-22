/// Streaming HTTP downloader with progress and cancellation.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../audio/mp3.dart';

class DownloadCancelled implements Exception {}

class DownloadFailure implements Exception {
  DownloadFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

class DownloadHandle {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class Downloader {
  Downloader({HttpClient? client}) : _client = client ?? HttpClient() {
    _client.userAgent = 'Mozilla/5.0 (Linux; Android 14) DriveTuner/2.0';
    _client.connectionTimeout = const Duration(seconds: 20);
  }

  final HttpClient _client;

  /// Downloads [url] to [destPath] atomically (tmp + rename).
  ///
  /// Reports fractional progress (0..1, or -1 when length unknown) and byte
  /// counts via [onProgress]. Throws [DownloadCancelled] or [DownloadFailure].
  Future<void> download(
    Uri url,
    String destPath, {
    DownloadHandle? handle,
    Map<String, String> headers = const {},
    void Function(double fraction, int receivedBytes, int? totalBytes)?
    onProgress,
  }) async {
    final tmp = File('$destPath.part');
    await tmp.parent.create(recursive: true);
    IOSink? sink;
    try {
      final request = await _client.getUrl(url);
      request.followRedirects = true;
      request.maxRedirects = 8;
      for (final entry in headers.entries) {
        request.headers.set(entry.key, entry.value);
      }
      final response = await request.close();
      if (response.statusCode != 200 && response.statusCode != 206) {
        throw DownloadFailure('Server responded ${response.statusCode}');
      }
      final contentType = response.headers.contentType?.mimeType ?? '';
      if (contentType.startsWith('text/html')) {
        throw DownloadFailure('The link points to a web page, not audio');
      }
      final total = response.contentLength > 0 ? response.contentLength : null;
      var received = 0;
      sink = tmp.openWrite();
      await for (final chunk in response) {
        if (handle?.isCancelled ?? false) throw DownloadCancelled();
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(
          total == null ? -1 : received / total,
          received,
          total,
        );
        // Re-check: cancel() may have been called from the progress callback.
        if (handle?.isCancelled ?? false) throw DownloadCancelled();
      }
      await sink.close();
      sink = null;
      if (received == 0) throw DownloadFailure('Downloaded file was empty');
      await tmp.rename(destPath);
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      if (e is DownloadCancelled || e is DownloadFailure) rethrow;
      throw DownloadFailure('Download failed: $e');
    }
  }

  /// Downloads [url] in explicit byte ranges. This is mainly for signed media
  /// URLs that reject or stall large single GET requests on some devices.
  Future<void> downloadInChunks(
    Uri url,
    String destPath, {
    DownloadHandle? handle,
    Map<String, String> headers = const {},
    int chunkBytes = 4 * 1024 * 1024,
    void Function(double fraction, int receivedBytes, int? totalBytes)?
    onProgress,
  }) async {
    final tmp = File('$destPath.part');
    await tmp.parent.create(recursive: true);
    IOSink? sink;
    try {
      sink = tmp.openWrite();
      var start = 0;
      int? total;
      while (total == null || start < total) {
        if (handle?.isCancelled ?? false) throw DownloadCancelled();
        final end = start + chunkBytes - 1;
        final request = await _client.getUrl(url);
        request.followRedirects = true;
        request.maxRedirects = 8;
        for (final entry in headers.entries) {
          request.headers.set(entry.key, entry.value);
        }
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
        final response = await request.close();
        if (response.statusCode == 416) break;
        if (response.statusCode != 200 && response.statusCode != 206) {
          throw DownloadFailure('Server responded ${response.statusCode}');
        }
        final contentType = response.headers.contentType?.mimeType ?? '';
        if (contentType.startsWith('text/html')) {
          throw DownloadFailure('The link points to a web page, not audio');
        }
        final rangeTotal = _contentRangeTotal(
          response.headers.value(HttpHeaders.contentRangeHeader),
        );
        total ??= rangeTotal;
        var chunkReceived = 0;
        await for (final chunk in response) {
          if (handle?.isCancelled ?? false) throw DownloadCancelled();
          sink.add(chunk);
          chunkReceived += chunk.length;
          start += chunk.length;
          onProgress?.call(total == null ? -1 : start / total, start, total);
          if (handle?.isCancelled ?? false) throw DownloadCancelled();
        }
        if (chunkReceived == 0) break;
        if (response.statusCode == 200) {
          total ??= start;
          break;
        }
        if (total == null && chunkReceived < chunkBytes) break;
      }
      await sink.close();
      sink = null;
      if (start == 0) throw DownloadFailure('Downloaded file was empty');
      await tmp.rename(destPath);
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      if (e is DownloadCancelled || e is DownloadFailure) rethrow;
      throw DownloadFailure('Download failed: $e');
    }
  }

  static int? _contentRangeTotal(String? header) {
    if (header == null) return null;
    final m = RegExp(r'bytes\s+\d+-\d+/(\d+|\*)').firstMatch(header);
    if (m == null || m.group(1) == '*') return null;
    return int.tryParse(m.group(1)!);
  }

  /// Fetches a small text resource (RSS, JSON APIs). Throws [DownloadFailure].
  Future<String> fetchText(Uri url, {int maxBytes = 8 * 1024 * 1024}) async {
    return fetchTextWithHeaders(url, maxBytes: maxBytes);
  }

  /// Reads only the beginning of an MP3 and uses its bitrate plus the remote
  /// content length to estimate duration. This keeps source lists informative
  /// without downloading each episode.
  Future<int?> probeMp3Duration(Uri url) async {
    try {
      final request = await _client.getUrl(url);
      request.followRedirects = true;
      request.maxRedirects = 8;
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-65535');
      final response = await request.close();
      if (response.statusCode != 200 && response.statusCode != 206) {
        await response.drain<void>();
        return null;
      }
      final total =
          _contentRangeTotal(
            response.headers.value(HttpHeaders.contentRangeHeader),
          ) ??
          (response.statusCode == 200 && response.contentLength > 0
              ? response.contentLength
              : null);
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response) {
        buffer.add(chunk);
        if (buffer.length >= 64 * 1024) break;
      }
      final info = inspectMp3(buffer.takeBytes());
      if (info == null || info.averageBitrateKbps <= 0) return null;
      if (total != null && total > 0) {
        return (total * 8 / info.averageBitrateKbps).round();
      }
      return info.durationMs > 0 ? info.durationMs : null;
    } catch (_) {
      // Duration is optional metadata; a failed probe must not block a source.
      return null;
    }
  }

  Future<String> fetchTextWithHeaders(
    Uri url, {
    int maxBytes = 8 * 1024 * 1024,
    Map<String, String> headers = const {},
  }) async {
    try {
      final request = await _client.getUrl(url);
      request.followRedirects = true;
      request.maxRedirects = 8;
      for (final entry in headers.entries) {
        request.headers.set(entry.key, entry.value);
      }
      final response = await request.close();
      if (response.statusCode != 200) {
        throw DownloadFailure('Server responded ${response.statusCode}');
      }
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response) {
        buffer.add(chunk);
        if (buffer.length > maxBytes) {
          throw DownloadFailure('Response too large');
        }
      }
      return utf8.decode(buffer.takeBytes(), allowMalformed: true);
    } on DownloadFailure {
      rethrow;
    } catch (e) {
      throw DownloadFailure('Request failed: $e');
    }
  }

  /// Follows HTTP redirects and returns the final URL without downloading the
  /// response body. Used for share links that redirect to a provider page.
  Future<Uri> resolveRedirect(Uri url) async {
    var current = url;
    try {
      for (var i = 0; i < 8; i++) {
        final request = await _client.getUrl(current);
        request.followRedirects = false;
        final response = await request.close();
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null ||
            response.statusCode < 300 ||
            response.statusCode >= 400) {
          return current;
        }
        current = current.resolve(location);
      }
      throw DownloadFailure('Too many redirects');
    } on DownloadFailure {
      rethrow;
    } catch (e) {
      throw DownloadFailure('Could not follow link: $e');
    }
  }

  Future<void> downloadHls(
    Uri manifestUrl,
    String destPath, {
    DownloadHandle? handle,
    Map<String, String> headers = const {},
    void Function(double fraction, int receivedBytes, int? totalBytes)?
    onProgress,
  }) async {
    final tmp = File('$destPath.part');
    await tmp.parent.create(recursive: true);
    IOSink? sink;
    try {
      final mediaPlaylist = await _resolveHlsMediaPlaylist(
        manifestUrl,
        headers,
      );
      if (mediaPlaylist.content.contains('#EXT-X-KEY:') &&
          !mediaPlaylist.content.contains('METHOD=NONE')) {
        throw DownloadFailure('Encrypted HLS streams are not supported');
      }
      final segmentUrls = _hlsSegmentUrls(
        mediaPlaylist.content,
        mediaPlaylist.url,
      );
      if (segmentUrls.isEmpty) {
        throw DownloadFailure('HLS stream had no media segments');
      }
      sink = tmp.openWrite();
      var received = 0;
      for (var i = 0; i < segmentUrls.length; i++) {
        if (handle?.isCancelled ?? false) throw DownloadCancelled();
        final request = await _client.getUrl(segmentUrls[i]);
        request.followRedirects = true;
        request.maxRedirects = 8;
        for (final entry in headers.entries) {
          request.headers.set(entry.key, entry.value);
        }
        final response = await request.close();
        if (response.statusCode != 200) {
          throw DownloadFailure('Server responded ${response.statusCode}');
        }
        await for (final chunk in response) {
          if (handle?.isCancelled ?? false) throw DownloadCancelled();
          sink.add(chunk);
          received += chunk.length;
        }
        onProgress?.call((i + 1) / segmentUrls.length, received, null);
      }
      await sink.close();
      sink = null;
      if (received == 0) throw DownloadFailure('Downloaded file was empty');
      await tmp.rename(destPath);
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      if (e is DownloadCancelled || e is DownloadFailure) rethrow;
      throw DownloadFailure('Download failed: $e');
    }
  }

  Future<({Uri url, String content})> _resolveHlsMediaPlaylist(
    Uri manifestUrl,
    Map<String, String> headers,
  ) async {
    var currentUrl = manifestUrl;
    var current = await fetchTextWithHeaders(currentUrl, headers: headers);
    for (var depth = 0; depth < 3; depth++) {
      final nested = _selectHlsPlaylist(current, currentUrl);
      if (nested == null) return (url: currentUrl, content: current);
      currentUrl = nested;
      current = await fetchTextWithHeaders(currentUrl, headers: headers);
    }
    return (url: currentUrl, content: current);
  }

  static Uri? _selectHlsPlaylist(String manifest, Uri baseUrl) {
    final lines = manifest
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    final audioMedia = <({String uri, int score})>[];
    final variants = <({int bandwidth, String uri})>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.startsWith('#EXT-X-MEDIA:') &&
          line.contains('TYPE=AUDIO') &&
          line.contains('URI=')) {
        final uri = _hlsAttr(line, 'URI');
        if (uri != null) {
          final lower = line.toLowerCase();
          var score = 0;
          if (_hlsAttr(line, 'DEFAULT')?.toUpperCase() == 'YES') score += 100;
          if (lower.contains('original')) score += 80;
          if (lower.contains('dubbed') || lower.contains('alternate')) {
            score -= 200;
          }
          audioMedia.add((uri: uri, score: score));
        }
      }
      if (line.startsWith('#EXT-X-STREAM-INF:')) {
        var j = i + 1;
        while (j < lines.length && lines[j].startsWith('#')) {
          j++;
        }
        if (j < lines.length) {
          variants.add((
            bandwidth: int.tryParse(_hlsAttr(line, 'BANDWIDTH') ?? '') ?? 0,
            uri: lines[j],
          ));
        }
      }
    }
    if (audioMedia.isNotEmpty) {
      audioMedia.sort((a, b) => b.score.compareTo(a.score));
      return baseUrl.resolve(audioMedia.first.uri);
    }
    if (variants.isEmpty) return null;
    variants.sort((a, b) => a.bandwidth.compareTo(b.bandwidth));
    return baseUrl.resolve(variants.first.uri);
  }

  static List<Uri> _hlsSegmentUrls(String playlist, Uri baseUrl) {
    final out = <Uri>[];
    for (final line in playlist.split('\n').map((line) => line.trim())) {
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-MAP:')) {
        final uri = _hlsAttr(line, 'URI');
        if (uri != null) out.add(baseUrl.resolve(uri));
        continue;
      }
      if (!line.startsWith('#')) out.add(baseUrl.resolve(line));
    }
    return out;
  }

  static String? _hlsAttr(String line, String name) {
    final quoted = RegExp('$name="([^"]+)"').firstMatch(line);
    if (quoted != null) return quoted.group(1);
    final plain = RegExp('$name=([^,]+)').firstMatch(line);
    return plain?.group(1);
  }

  /// POSTs a JSON body and returns the response text.
  Future<String> postJson(
    Uri url,
    Map<String, dynamic> body, {
    String? userAgent,
    Map<String, String> headers = const {},
  }) async {
    try {
      final request = await _client.postUrl(url);
      request.headers.contentType = ContentType.json;
      if (userAgent != null) {
        request.headers.set(HttpHeaders.userAgentHeader, userAgent);
      }
      for (final entry in headers.entries) {
        request.headers.set(entry.key, entry.value);
      }
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close();
      if (response.statusCode != 200) {
        throw DownloadFailure('Server responded ${response.statusCode}');
      }
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response) {
        buffer.add(chunk);
      }
      return utf8.decode(buffer.takeBytes(), allowMalformed: true);
    } on DownloadFailure {
      rethrow;
    } catch (e) {
      throw DownloadFailure('Request failed: $e');
    }
  }

  void close() => _client.close(force: true);
}
