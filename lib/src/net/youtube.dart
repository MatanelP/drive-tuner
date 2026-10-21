/// YouTube support: channels as subscribable shows, videos as MP3 sources.
///
/// Channels are followed through YouTube's official Atom feed
/// (`youtube.com/feeds/videos.xml?channel_id=…`), so refreshing a "show"
/// needs no scraping. Audio streams for individual videos are resolved with
/// the public InnerTube `player` endpoint using the ANDROID client, which
/// returns direct (unciphered) stream URLs.
library;

import 'dart:convert';

import 'downloader.dart';

/// Public InnerTube web API key (ships in the YouTube Android client).
const _innertubeKey = 'AIzaSyA8eiZmM1FaDVjRy-df2KTyQ_vz_yYM39w';

class YouTubeAudioStream {
  const YouTubeAudioStream({
    required this.url,
    required this.title,
    required this.author,
    required this.durationMs,
    required this.extension,
    this.userAgent,
    this.referer,
    this.clientName = 'YouTube',
    this.isHls = false,
    this.mayRequirePoToken = false,
  });

  final String url;
  final String title;
  final String author;
  final int durationMs;
  final String extension;
  final String? userAgent;
  final String? referer;
  final String clientName;
  final bool isHls;
  final bool mayRequirePoToken;
}

class YouTubeChannelInfo {
  const YouTubeChannelInfo({required this.id, this.imageUrl = ''});

  final String id;
  final String imageUrl;
}

class YouTubeChannelMetadata {
  const YouTubeChannelMetadata({
    this.imageUrl = '',
    this.durationMsByVideoId = const {},
  });

  final String imageUrl;
  final Map<String, int> durationMsByVideoId;
}

/// One video card from a YouTube search results page.
class YouTubeVideoResult {
  const YouTubeVideoResult({
    required this.videoId,
    required this.title,
    this.channel = '',
    this.durationMs,
  });

  final String videoId;
  final String title;
  final String channel;

  /// Null for live streams and cards without a length badge.
  final int? durationMs;
}

/// Extracts a video id from watch/short/embed URLs, or null.
String? youTubeVideoId(Uri uri) {
  final host = uri.host.replaceFirst('www.', '');
  if (!host.contains('youtube.com') && host != 'youtu.be') return null;
  if (host == 'youtu.be' && uri.pathSegments.isNotEmpty) {
    return uri.pathSegments.first;
  }
  if (uri.queryParameters['v'] case final id? when id.isNotEmpty) return id;
  final segs = uri.pathSegments;
  for (var i = 0; i < segs.length - 1; i++) {
    if (segs[i] == 'shorts' || segs[i] == 'embed' || segs[i] == 'live') {
      return segs[i + 1];
    }
  }
  return null;
}

/// True when the URL points at a channel (/channel/UC…, /@handle, /c/…).
bool isYouTubeChannelUrl(Uri uri) {
  final host = uri.host.replaceFirst('www.', '');
  if (!host.contains('youtube.com')) return false;
  final segs = uri.pathSegments;
  if (segs.isEmpty) return false;
  return segs.first == 'channel' ||
      segs.first == 'c' ||
      segs.first == 'user' ||
      segs.first.startsWith('@');
}

bool isYouTubeUrl(Uri uri) {
  final host = uri.host.replaceFirst('www.', '');
  return host.contains('youtube.com') || host == 'youtu.be';
}

String youTubeThumbnailUrl(String videoId) =>
    'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';

String channelFeedUrl(String channelId) =>
    'https://www.youtube.com/feeds/videos.xml?channel_id=$channelId';

/// Finds `"channelId":"UC…"` (or externalId) in a channel/video page.
String? extractChannelId(String html) {
  final m = RegExp(
    r'"(?:channelId|externalId)"\s*:\s*"(UC[0-9A-Za-z_-]{10,})"',
  ).firstMatch(html);
  return m?.group(1);
}

/// Finds the channel avatar image URL in a YouTube page.
String extractChannelImageUrl(String html) {
  final patterns = [
    RegExp(
      r'"avatar"\s*:\s*\{\s*"thumbnails"\s*:\s*\[\s*\{\s*"url"\s*:\s*"([^"]+)"',
    ),
    RegExp(
      r'"channelThumbnailWithLinkRenderer"\s*:\s*\{[\s\S]*?"url"\s*:\s*"([^"]+)"',
    ),
    RegExp(r'<link\s+rel="image_src"\s+href="([^"]+)"'),
  ];
  for (final pattern in patterns) {
    final match = pattern.firstMatch(html);
    if (match == null) continue;
    return _decodeJsonString(match.group(1)!);
  }
  return '';
}

/// Reads the visible video lengths embedded in a YouTube channel page.
Map<String, int> extractYouTubeVideoDurations(String html) {
  final durations = <String, int>{};
  void collect(String rendererName, String idField) {
    for (final block in _rendererBlocks(html, rendererName)) {
      final videoId = RegExp(
        '"$idField"\\s*:\\s*"([^"\\\\]+)"',
      ).firstMatch(block)?.group(1);
      if (videoId == null || videoId.isEmpty) continue;
      final text = RegExp(
        r'"(?:simpleText|text)"\s*:\s*"(\d{1,3}:\d{2}(?::\d{2})?)"',
      ).firstMatch(block)?.group(1);
      final accessibility = RegExp(
        r'"label"\s*:\s*"((?:\d+\s+hours?,?\s*)?(?:\d+\s+minutes?,?\s*)?\d+\s+seconds?)"',
      ).firstMatch(block)?.group(1);
      final durationMs = text == null
          ? _naturalDurationMs(accessibility)
          : _clockDurationMs(text);
      if (durationMs != null && durationMs > 0) {
        durations[videoId] = durationMs;
      }
    }
  }

  collect('videoRenderer', 'videoId');
  collect('lockupViewModel', 'contentId');
  return durations;
}

int? _clockDurationMs(String text) {
  final parts = text.trim().split(':');
  if (parts.length < 2 || parts.length > 3) return null;
  var seconds = 0;
  for (final part in parts) {
    final value = int.tryParse(part);
    if (value == null) return null;
    seconds = seconds * 60 + value;
  }
  return seconds * 1000;
}

int? _naturalDurationMs(String? text) {
  if (text == null) return null;
  final hours =
      int.tryParse(
        RegExp(r'(\d+)\s+hours?').firstMatch(text)?.group(1) ?? '',
      ) ??
      0;
  final minutes =
      int.tryParse(
        RegExp(r'(\d+)\s+minutes?').firstMatch(text)?.group(1) ?? '',
      ) ??
      0;
  final seconds =
      int.tryParse(
        RegExp(r'(\d+)\s+seconds?').firstMatch(text)?.group(1) ?? '',
      ) ??
      0;
  final total = hours * 3600 + minutes * 60 + seconds;
  return total > 0 ? total * 1000 : null;
}

Iterable<String> _rendererBlocks(String html, String rendererName) sync* {
  final needle = '"$rendererName"';
  var searchFrom = 0;
  while (true) {
    final nameIndex = html.indexOf(needle, searchFrom);
    if (nameIndex < 0) return;
    final objectStart = html.indexOf('{', nameIndex + needle.length);
    if (objectStart < 0) return;
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = objectStart; i < html.length; i++) {
      final char = html.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (char == 0x5c) {
          escaped = true;
        } else if (char == 0x22) {
          inString = false;
        }
        continue;
      }
      if (char == 0x22) {
        inString = true;
      } else if (char == 0x7b) {
        depth++;
      } else if (char == 0x7d) {
        depth--;
        if (depth == 0) {
          yield html.substring(objectStart, i + 1);
          searchFrom = i + 1;
          break;
        }
      }
    }
    if (searchFrom <= nameIndex) return;
  }
}

String _decodeJsonString(String raw) {
  try {
    return jsonDecode('"${raw.replaceAll('"', r'\"')}"') as String;
  } catch (_) {
    return raw.replaceAll(r'\u0026', '&');
  }
}

/// Picks usable audio streams out of an InnerTube player response, best first.
List<YouTubeAudioStream> pickAudioStreams(
  Map<String, dynamic> player, {
  String? userAgent,
  String? referer,
  String clientName = 'YouTube',
  bool includeDirectFormats = true,
  bool markDirectAsPoTokenFallback = false,
}) {
  final status = (player['playabilityStatus'] as Map?)?.cast<String, dynamic>();
  if (status != null && status['status'] != 'OK') return const [];
  final details =
      (player['videoDetails'] as Map?)?.cast<String, dynamic>() ?? const {};
  final streaming =
      (player['streamingData'] as Map?)?.cast<String, dynamic>() ?? const {};
  final seconds =
      int.tryParse((details['lengthSeconds'] as String?) ?? '') ?? 0;
  final streams = <YouTubeAudioStream>[];
  final hlsManifestUrl = streaming['hlsManifestUrl'] as String?;
  if (!includeDirectFormats) {
    if (hlsManifestUrl != null && hlsManifestUrl.isNotEmpty) {
      streams.add(
        _hlsStream(
          hlsManifestUrl,
          details,
          seconds,
          userAgent,
          referer,
          clientName,
        ),
      );
    }
    return streams;
  }

  final formats = ((streaming['adaptiveFormats'] as List?) ?? const [])
      .cast<Map>()
      .map((m) => m.cast<String, dynamic>())
      .where(
        (f) =>
            (f['mimeType'] as String? ?? '').startsWith('audio/') &&
            (f['url'] as String? ?? '').isNotEmpty,
      )
      .toList();
  final originalFormats = formats.where(_isOriginalAudioFormat).toList();
  final selectedFormats = originalFormats.isEmpty ? formats : originalFormats;
  selectedFormats.sort((a, b) {
    final aIsMp4 = ((a['mimeType'] as String?) ?? '').startsWith('audio/mp4');
    final bIsMp4 = ((b['mimeType'] as String?) ?? '').startsWith('audio/mp4');
    if (aIsMp4 != bIsMp4) return bIsMp4 ? 1 : -1;
    return ((b['bitrate'] as num?) ?? 0).compareTo((a['bitrate'] as num?) ?? 0);
  });
  streams.addAll(
    selectedFormats.map((format) {
      final mime = format['mimeType'] as String;
      return YouTubeAudioStream(
        url: format['url'] as String,
        title: (details['title'] as String?) ?? 'YouTube audio',
        author: (details['author'] as String?) ?? 'YouTube',
        durationMs: seconds * 1000,
        extension: mime.startsWith('audio/mp4') ? '.m4a' : '.webm',
        userAgent: userAgent,
        referer: referer,
        clientName: markDirectAsPoTokenFallback
            ? '$clientName direct fallback'
            : clientName,
        mayRequirePoToken: markDirectAsPoTokenFallback,
      );
    }),
  );
  // Keep HLS as a fallback. Direct original audio is preferable because HLS
  // manifests can contain multiple dubbed renditions and older code selected
  // the first rendition blindly.
  if (hlsManifestUrl != null && hlsManifestUrl.isNotEmpty) {
    streams.add(
      _hlsStream(
        hlsManifestUrl,
        details,
        seconds,
        userAgent,
        referer,
        clientName,
      ),
    );
  }
  streams.sort((a, b) {
    if (a.isHls != b.isHls) return a.isHls ? 1 : -1;
    return 0;
  });
  return streams;
}

YouTubeAudioStream _hlsStream(
  String url,
  Map<String, dynamic> details,
  int seconds,
  String? userAgent,
  String? referer,
  String clientName,
) => YouTubeAudioStream(
  url: url,
  title: (details['title'] as String?) ?? 'YouTube audio',
  author: (details['author'] as String?) ?? 'YouTube',
  durationMs: seconds * 1000,
  // downloadHls concatenates YouTube's audio segments. The current HLS audio
  // playlists contain ADTS AAC, not an MPEG-TS container.
  extension: '.aac',
  userAgent: userAgent,
  referer: referer,
  clientName: '$clientName HLS',
  isHls: true,
);

bool _isOriginalAudioFormat(Map<String, dynamic> format) {
  final track = (format['audioTrack'] as Map?)?.cast<String, dynamic>();
  final type =
      ((format['audioTrackType'] ?? track?['audioTrackType']) as String?)
          ?.toUpperCase();
  if (type == 'ORIGINAL') return true;
  if (type == 'DUBBED' || type == 'ALTERNATE') return false;
  if (format['audioIsDefault'] == true || track?['audioIsDefault'] == true) {
    return true;
  }
  final label = [
    format['displayName'],
    format['audioTrackName'],
    track?['displayName'],
    track?['name'],
  ].whereType<String>().join(' ').toLowerCase();
  return label.contains('original') && !label.contains('dubbed');
}

/// Picks the best audio stream out of an InnerTube player response.
YouTubeAudioStream? pickAudioStream(
  Map<String, dynamic> player, {
  String? userAgent,
  String? referer,
  String clientName = 'YouTube',
  bool includeDirectFormats = true,
  bool markDirectAsPoTokenFallback = false,
}) {
  final streams = pickAudioStreams(
    player,
    userAgent: userAgent,
    referer: referer,
    clientName: clientName,
    includeDirectFormats: includeDirectFormats,
    markDirectAsPoTokenFallback: markDirectAsPoTokenFallback,
  );
  return streams.isEmpty ? null : streams.first;
}

class YouTubeResolver {
  YouTubeResolver(this._http);

  final Downloader _http;

  /// Resolves any channel-ish URL to its `UC…` channel id.
  Future<String> channelIdFor(Uri uri) async {
    return (await channelInfoFor(uri)).id;
  }

  Future<YouTubeChannelInfo> channelInfoFor(Uri uri) async {
    final segs = uri.pathSegments;
    if (segs.isNotEmpty && segs.first == 'channel' && segs.length > 1) {
      final id = segs[1];
      final imageUrl = await _channelImageForId(id);
      return YouTubeChannelInfo(id: id, imageUrl: imageUrl);
    }
    final html = await _http.fetchText(uri);
    final id = extractChannelId(html);
    if (id == null) {
      throw DownloadFailure('Could not find that YouTube channel');
    }
    return YouTubeChannelInfo(id: id, imageUrl: extractChannelImageUrl(html));
  }

  /// Resolves the channel id owning a given video.
  Future<String> channelIdForVideo(String videoId) async {
    return (await channelInfoForVideo(videoId)).id;
  }

  Future<YouTubeChannelInfo> channelInfoForVideo(String videoId) async {
    final html = await _http.fetchText(
      Uri.parse('https://www.youtube.com/watch?v=$videoId'),
    );
    final id = extractChannelId(html);
    if (id == null) {
      throw DownloadFailure('Could not find the channel for that video');
    }
    return YouTubeChannelInfo(id: id, imageUrl: extractChannelImageUrl(html));
  }

  Future<String> channelImageForId(String channelId) async =>
      _channelImageForId(channelId);

  Future<YouTubeChannelMetadata> channelMetadataForId(String channelId) async {
    try {
      final html = await _http.fetchText(
        Uri.parse('https://www.youtube.com/channel/$channelId/videos'),
        maxBytes: 4 * 1024 * 1024,
      );
      return YouTubeChannelMetadata(
        imageUrl: extractChannelImageUrl(html),
        durationMsByVideoId: extractYouTubeVideoDurations(html),
      );
    } catch (_) {
      return const YouTubeChannelMetadata();
    }
  }

  /// Gets duration without requiring a downloadable Googlevideo URL. This is
  /// used to fill channel source rows when YouTube omits duration badges.
  Future<int?> durationForVideo(String videoId) async {
    final visitorData = await _visitorDataForVideo(videoId);
    for (final client in _innerTubeClients.take(3)) {
      try {
        final body = await _http.postJson(
          Uri.parse(
            'https://${client.host}/youtubei/v1/player?key=$_innertubeKey&prettyPrint=false',
          ),
          {
            'videoId': videoId,
            'contentCheckOk': true,
            'racyCheckOk': true,
            'context': {
              'client': {
                ...client.context,
                if (client.userAgent != null) 'userAgent': client.userAgent!,
                'hl': 'en',
                'gl': 'US',
              },
            },
          },
          userAgent: client.userAgent,
          headers: {
            if (client.clientCode != null)
              'X-YouTube-Client-Name': client.clientCode!,
            'X-YouTube-Client-Version': client.clientVersion,
            'Origin': 'https://${client.host}',
            if (visitorData.isNotEmpty) 'X-Goog-Visitor-Id': visitorData,
          },
        );
        final player = jsonDecode(body) as Map<String, dynamic>;
        final seconds = int.tryParse(
          ((player['videoDetails'] as Map?)?['lengthSeconds'] as String?) ?? '',
        );
        if (seconds != null && seconds > 0) return seconds * 1000;
      } catch (_) {}
    }
    return null;
  }

  Future<String> _channelImageForId(String channelId) async {
    try {
      final html = await _http.fetchText(
        Uri.parse('https://www.youtube.com/channel/$channelId'),
      );
      return extractChannelImageUrl(html);
    } catch (_) {
      return '';
    }
  }

  /// Resolves a direct audio stream URL for [videoId] via InnerTube.
  Future<YouTubeAudioStream> audioStream(String videoId) async {
    final streams = await audioStreams(videoId);
    return streams.first;
  }

  /// Resolves direct audio stream candidates for [videoId], best first.
  Future<List<YouTubeAudioStream>> audioStreams(String videoId) async {
    DownloadFailure? lastFailure;
    final streams = <YouTubeAudioStream>[];
    final poTokenFallbackStreams = <YouTubeAudioStream>[];
    final visitorData = await _visitorDataForVideo(videoId);
    _logYouTube('resolving video=$videoId clients=${_innerTubeClients.length}');
    for (final client in _innerTubeClients) {
      try {
        _logYouTube('request ${client.name}');
        final body = await _http.postJson(
          Uri.parse(
            'https://${client.host}/youtubei/v1/player?key=$_innertubeKey&prettyPrint=false',
          ),
          {
            'videoId': videoId,
            'contentCheckOk': true,
            'racyCheckOk': true,
            'playbackContext': {
              'contentPlaybackContext': {'html5Preference': 'HTML5_PREF_WANTS'},
            },
            'context': {
              'client': {
                ...client.context,
                if (client.userAgent != null) 'userAgent': client.userAgent!,
                'hl': 'en',
                'gl': 'US',
              },
            },
          },
          userAgent: client.userAgent,
          headers: {
            if (client.clientCode != null)
              'X-YouTube-Client-Name': client.clientCode!,
            'X-YouTube-Client-Version': client.clientVersion,
            'Origin': 'https://${client.host}',
            if (visitorData.isNotEmpty) 'X-Goog-Visitor-Id': visitorData,
          },
        );
        final player = jsonDecode(body) as Map<String, dynamic>;
        final status = (player['playabilityStatus'] as Map?)
            ?.cast<String, dynamic>();
        final streaming =
            (player['streamingData'] as Map?)?.cast<String, dynamic>() ??
            const {};
        final hlsManifestUrl = streaming['hlsManifestUrl'] as String?;
        final adaptiveFormats =
            ((streaming['adaptiveFormats'] as List?) ?? const [])
                .cast<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList();
        final directAudioCount = adaptiveFormats
            .where(
              (f) =>
                  (f['mimeType'] as String? ?? '').startsWith('audio/') &&
                  (f['url'] as String? ?? '').isNotEmpty,
            )
            .length;
        final clientStreams = pickAudioStreams(
          player,
          userAgent: client.userAgent,
          referer: 'https://www.youtube.com/watch?v=$videoId',
          clientName: client.name,
          includeDirectFormats: !client.directHttpsRequiresPoToken,
        );
        final fallbackStreams = client.directHttpsRequiresPoToken
            ? pickAudioStreams(
                player,
                userAgent: client.userAgent,
                referer: 'https://www.youtube.com/watch?v=$videoId',
                clientName: client.name,
                includeDirectFormats: true,
                markDirectAsPoTokenFallback: true,
              ).where((stream) => !stream.isHls).toList()
            : const <YouTubeAudioStream>[];
        _logYouTube(
          '${client.name} status=${status?['status'] ?? 'missing'} '
          'reason=${status?['reason'] ?? ''} '
          'hls=${hlsManifestUrl?.isNotEmpty ?? false} '
          'directAudio=$directAudioCount '
          'directSkipped=${client.directHttpsRequiresPoToken} '
          'usable=${clientStreams.length} '
          'poFallback=${fallbackStreams.length}',
        );
        streams.addAll(clientStreams);
        poTokenFallbackStreams.addAll(fallbackStreams);
      } on DownloadFailure catch (e) {
        lastFailure = e;
        _logYouTube('${client.name} request failed: ${e.message}');
        continue;
      } catch (e) {
        lastFailure = DownloadFailure('YouTube request failed: $e');
        _logYouTube('${client.name} parse failed: $e');
        continue;
      }
    }
    if (streams.isNotEmpty) {
      // Prefer direct streams after filtering to the original audio track.
      // HLS manifests can contain dubbed renditions; they remain a fallback
      // when the direct original URL is rejected.
      streams.sort((a, b) {
        if (a.isHls != b.isHls) return a.isHls ? 1 : -1;
        return 0;
      });
      _logYouTube(
        'resolved ${streams.length} usable stream(s): '
        '${streams.map((s) => '${s.clientName}${s.extension}').join(', ')}',
      );
      return streams;
    }
    if (poTokenFallbackStreams.isNotEmpty) {
      _logYouTube(
        'no normal streams; trying ${poTokenFallbackStreams.length} '
        'PO-token direct fallback stream(s): '
        '${poTokenFallbackStreams.map((s) => '${s.clientName}${s.extension}').join(', ')}',
      );
      return poTokenFallbackStreams;
    }
    if (lastFailure != null &&
        !lastFailure.message.startsWith('Server responded')) {
      _logYouTube('no streams; throwing last failure: ${lastFailure.message}');
      throw lastFailure;
    }
    _logYouTube('no usable streams from any client');
    throw DownloadFailure(
      'YouTube blocked this video for this app. It may require sign-in, '
      'bot verification, or a YouTube proof token.',
    );
  }

  Future<String> _visitorDataForVideo(String videoId) async {
    try {
      final html = await _http.fetchText(
        Uri.parse('https://www.youtube.com/watch?v=$videoId'),
      );
      final match =
          RegExp(r'"visitorData"\s*:\s*"([^"]+)"').firstMatch(html) ??
          RegExp(r'VISITOR_DATA"\s*:\s*"([^"]+)"').firstMatch(html);
      final visitorData = match == null
          ? ''
          : _decodeJsonString(match.group(1)!);
      _logYouTube(
        visitorData.isEmpty
            ? 'visitorData missing'
            : 'visitorData found length=${visitorData.length}',
      );
      return visitorData;
    } catch (e) {
      _logYouTube('visitorData fetch failed: $e');
      return '';
    }
  }
}

// Keep this as print instead of debugPrint: this file is also used by command
// line smoke tests, and device logs need the exact resolver diagnostics.
void _logYouTube(String message) {
  // ignore: avoid_print
  print('DriveTuner YouTube resolver: $message');
}

class _InnerTubeClient {
  const _InnerTubeClient({
    required this.name,
    required this.host,
    required this.clientVersion,
    required this.context,
    this.clientCode,
    this.userAgent,
    this.directHttpsRequiresPoToken = false,
  });

  final String name;
  final String host;
  final String clientVersion;
  final Map<String, Object> context;
  final String? clientCode;
  final String? userAgent;
  final bool directHttpsRequiresPoToken;
}

const _innerTubeClients = [
  // Current yt-dlp releases prefer this JS-less client. It avoids the 403s
  // returned by the older Android-VR URLs for some otherwise public videos.
  _InnerTubeClient(
    name: 'VISIONOS',
    host: 'www.youtube.com',
    clientVersion: '1.02',
    clientCode: '101',
    context: {
      'clientName': 'VISIONOS',
      'clientVersion': '1.02',
      'deviceMake': 'Apple',
      'deviceModel': 'RealityDevice17,1',
      'osName': 'visionOS',
      'osVersion': '26.5.23O471',
    },
    userAgent:
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) '
        'AppleWebKit/605.1.15 (KHTML, like Gecko) '
        'Version/26.0 Safari/605.1.15',
  ),
  _InnerTubeClient(
    name: 'ANDROID',
    host: 'www.youtube.com',
    clientVersion: '21.02.35',
    clientCode: '3',
    context: {
      'clientName': 'ANDROID',
      'clientVersion': '21.02.35',
      'androidSdkVersion': 30,
      'osName': 'Android',
      'osVersion': '11',
    },
    userAgent:
        'com.google.android.youtube/21.02.35 (Linux; U; Android 11) gzip',
    directHttpsRequiresPoToken: true,
  ),
  _InnerTubeClient(
    name: 'IOS',
    host: 'www.youtube.com',
    clientVersion: '21.02.3',
    clientCode: '5',
    context: {
      'clientName': 'IOS',
      'clientVersion': '21.02.3',
      'deviceMake': 'Apple',
      'deviceModel': 'iPhone16,2',
      'osName': 'iPhone',
      'osVersion': '18.3.2.22D82',
    },
    userAgent:
        'com.google.ios.youtube/21.02.3 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
    directHttpsRequiresPoToken: true,
  ),
  _InnerTubeClient(
    name: 'ANDROID_VR',
    host: 'www.youtube.com',
    clientVersion: '1.65.10',
    clientCode: '28',
    context: {
      'clientName': 'ANDROID_VR',
      'clientVersion': '1.65.10',
      'deviceMake': 'Oculus',
      'deviceModel': 'Quest 3',
      'androidSdkVersion': 32,
      'osName': 'Android',
      'osVersion': '12L',
    },
    userAgent:
        'com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
  ),
  _InnerTubeClient(
    name: 'WEB',
    host: 'www.youtube.com',
    clientVersion: '2.20260114.08.00',
    clientCode: '1',
    context: {'clientName': 'WEB', 'clientVersion': '2.20260114.08.00'},
    userAgent:
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/121.0.0.0 Safari/537.36',
  ),
  _InnerTubeClient(
    name: 'WEB_EMBEDDED',
    host: 'www.youtube.com',
    clientVersion: '1.20260115.01.00',
    clientCode: '56',
    context: {
      'clientName': 'WEB_EMBEDDED_PLAYER',
      'clientVersion': '1.20260115.01.00',
    },
    userAgent:
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/121.0.0.0 Safari/537.36',
  ),
  _InnerTubeClient(
    name: 'MWEB',
    host: 'www.youtube.com',
    clientVersion: '2.20260115.01.00',
    clientCode: '2',
    context: {'clientName': 'MWEB', 'clientVersion': '2.20260115.01.00'},
    userAgent:
        'Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1,gzip(gfe)',
    directHttpsRequiresPoToken: true,
  ),
  _InnerTubeClient(
    name: 'TV',
    host: 'www.youtube.com',
    clientVersion: '7.20260114.12.00',
    clientCode: '7',
    context: {'clientName': 'TVHTML5', 'clientVersion': '7.20260114.12.00'},
    userAgent:
        'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)',
  ),
];
