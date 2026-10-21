/// Spotify playlist and song links.
///
/// Spotify audio is DRM-protected, so only metadata is read from Spotify: the
/// public embed page (`open.spotify.com/embed/{kind}/{id}`) carries the item
/// list as Next.js JSON, with no account or API key. Songs are then matched to
/// a YouTube upload with [pickYouTubeMatch]; podcast episodes go through the
/// iTunes/RSS lookup used for Spotify episode links.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'downloader.dart';
import 'youtube.dart';

enum SpotifyItemKind { track, episode }

class SpotifyItem {
  const SpotifyItem({
    required this.kind,
    required this.title,
    this.artists = '',
    this.durationMs,
    this.uri = '',
  });

  final SpotifyItemKind kind;
  final String title;

  /// Comma-separated artists for songs; the show name for episodes.
  final String artists;
  final int? durationMs;
  final String uri;
}

class SpotifyCollection {
  const SpotifyCollection({required this.name, required this.items});

  final String name;
  final List<SpotifyItem> items;
}

/// Kind (`playlist` or `track`) and id of a Spotify link, or null for other
/// Spotify links. Locale prefixes such as `/intl-he/` are allowed.
({String kind, String id})? spotifyCollectionRef(Uri uri) {
  if (!uri.host.contains('spotify.com')) return null;
  final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  for (var i = 0; i < segs.length - 1; i++) {
    if (segs[i] != 'playlist' && segs[i] != 'track') continue;
    final id = segs[i + 1];
    if (RegExp(r'^[A-Za-z0-9]+$').hasMatch(id)) {
      return (kind: segs[i], id: id);
    }
  }
  return null;
}

Uri spotifyEmbedUrl(({String kind, String id}) ref) =>
    Uri.https('open.spotify.com', '/embed/${ref.kind}/${ref.id}');

/// Reads the playlist or track embedded in a Spotify embed page.
SpotifyCollection parseSpotifyEmbed(String html) {
  final match = RegExp(
    r'<script id="__NEXT_DATA__"[^>]*>([\s\S]*?)</script>',
  ).firstMatch(html);
  Object? entity;
  try {
    entity = _at(jsonDecode(match?.group(1) ?? ''), const [
      'props',
      'pageProps',
      'state',
      'data',
      'entity',
    ]);
  } on FormatException {
    entity = null;
  }
  if (entity is! Map) {
    throw DownloadFailure('Spotify did not return details for that link');
  }
  final name = _text(entity['name']).isNotEmpty
      ? _text(entity['name'])
      : _text(entity['title']);
  final items = <SpotifyItem>[];
  if (entity['type'] == 'track') {
    final artists = entity['artists'];
    items.add(
      SpotifyItem(
        kind: SpotifyItemKind.track,
        title: name,
        artists: artists is List
            ? artists
                  .whereType<Map>()
                  .map((a) => _text(a['name']))
                  .where((a) => a.isNotEmpty)
                  .join(', ')
            : '',
        durationMs: _duration(entity['duration']),
        uri: _text(entity['uri']),
      ),
    );
  } else if (entity['trackList'] case final List trackList) {
    for (final raw in trackList.whereType<Map>()) {
      final title = _text(raw['title']);
      if (title.isEmpty) continue;
      items.add(
        SpotifyItem(
          kind: raw['entityType'] == 'episode'
              ? SpotifyItemKind.episode
              : SpotifyItemKind.track,
          title: title,
          artists: _text(raw['subtitle']),
          durationMs: _duration(raw['duration']),
          uri: _text(raw['uri']),
        ),
      );
    }
  }
  items.removeWhere((item) => item.title.isEmpty);
  if (items.isEmpty) {
    throw DownloadFailure('That Spotify playlist is empty or private');
  }
  return SpotifyCollection(
    name: name.isEmpty ? 'Spotify playlist' : name,
    items: items,
  );
}

/// YouTube search text for a song.
String spotifySongQuery(SpotifyItem song) =>
    '${song.artists.split(',').first.trim()} ${song.title}'.trim();

/// Picks the search result most likely to be [song]'s audio, or null.
///
/// A result must mention the song title or its first artist. When Spotify
/// gives a duration, results far from it are rejected — that is what separates
/// the song from long music-video cuts, live sets, and reaction videos.
YouTubeVideoResult? pickYouTubeMatch(
  SpotifyItem song,
  List<YouTubeVideoResult> results,
) {
  final title = _normalize(_mainTitle(song.title));
  final artist = _normalize(song.artists.split(',').first);
  final songText = song.title.toLowerCase();
  final target = song.durationMs;
  YouTubeVideoResult? best;
  var bestScore = double.negativeInfinity;
  for (final result in results.take(10)) {
    var score = 0.0;
    if (target != null && target > 0) {
      final duration = result.durationMs;
      if (duration == null) continue;
      final diff = (duration - target).abs();
      if (diff > math.max(15000, target * 0.12)) continue;
      score -= diff / 10000;
    }
    final haystack = _normalize('${result.title} ${result.channel}');
    final titleMatch = title.isNotEmpty && haystack.contains(title);
    final artistMatch = artist.isNotEmpty && haystack.contains(artist);
    if (!titleMatch && !artistMatch) continue;
    if (titleMatch) score += 3;
    if (artistMatch) score += 2;
    // "Artist - Topic" channels carry the label's audio-only upload.
    if (result.channel.endsWith(' - Topic')) score += 1.5;
    final resultTitle = result.title.toLowerCase();
    for (final word in _alternateVersionWords) {
      if (_hasWord(resultTitle, word) && !_hasWord(songText, word)) {
        score -= 3;
      }
    }
    if (score > bestScore) {
      best = result;
      bestScore = score;
    }
  }
  return best;
}

const _alternateVersionWords = [
  'live',
  'cover',
  'remix',
  'karaoke',
  'instrumental',
  'reaction',
  'reacts',
  '8d',
  'sped up',
  'slowed',
  'nightcore',
  'acoustic',
  'tutorial',
  'lesson',
  'mashup',
  'extended',
  'hour',
];

bool _hasWord(String text, String word) => RegExp(
  '(^|[^\\p{L}\\p{N}])${RegExp.escape(word)}(\$|[^\\p{L}\\p{N}])',
  unicode: true,
).hasMatch(text);

/// "Song (feat. X) - Remastered 2011" → "Song".
String _mainTitle(String title) {
  final main = title
      .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ')
      .split(RegExp(r'\s[-–]\s'))
      .first
      .trim();
  return main.isEmpty ? title : main;
}

String _normalize(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

Object? _at(Object? value, List<String> path) {
  for (final key in path) {
    if (value is! Map) return null;
    value = value[key];
  }
  return value;
}

String _text(Object? value) =>
    value is String ? value.replaceAll(' ', ' ').trim() : '';

int? _duration(Object? value) =>
    value is num && value > 0 ? value.toInt() : null;
