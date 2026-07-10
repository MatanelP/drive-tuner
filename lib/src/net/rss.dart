/// Tolerant podcast RSS feed parser (regex-based; survives real-world feeds
/// with CDATA, namespaced tags, RTL text, and missing fields).
library;

import 'youtube.dart';

class FeedEpisode {
  const FeedEpisode({
    required this.title,
    required this.audioUrl,
    this.publishedAt,
    this.durationMs,
    this.sizeBytes,
    this.imageUrl = '',
    this.description = '',
  });

  final String title;
  final String audioUrl;
  final DateTime? publishedAt;
  final int? durationMs;
  final int? sizeBytes;
  final String imageUrl;
  final String description;
}

class Feed {
  const Feed({
    required this.title,
    this.author = '',
    this.imageUrl = '',
    this.episodes = const [],
  });

  final String title;
  final String author;
  final String imageUrl;
  final List<FeedEpisode> episodes;
}

String _stripCdata(String s) =>
    s.replaceAll('<![CDATA[', '').replaceAll(']]>', '').trim();

String _unescape(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&apos;', "'");

String _tag(String xml, String tag) {
  final m = RegExp(
    '<$tag(?:\\s[^>]*)?>([\\s\\S]*?)</$tag>',
    caseSensitive: false,
  ).firstMatch(xml);
  return m == null ? '' : _unescape(_stripCdata(m.group(1)!));
}

String _attr(String xml, String tag, String attr) {
  final m = RegExp(
    '<$tag[^>]*\\b$attr="([^"]*)"',
    caseSensitive: false,
  ).firstMatch(xml);
  return m == null ? '' : _unescape(m.group(1)!);
}

int? parseItunesDuration(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  if (!text.contains(':')) {
    final secs = int.tryParse(text);
    return secs == null ? null : secs * 1000;
  }
  final parts = text.split(':').map((p) => int.tryParse(p.trim())).toList();
  if (parts.any((p) => p == null)) return null;
  var seconds = 0;
  for (final part in parts) {
    seconds = seconds * 60 + part!;
  }
  return seconds * 1000;
}

const _months = {
  'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6, //
  'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
};

/// Parses RFC-822 style dates used by RSS ("Tue, 09 Jun 2026 08:00:00 +0000").
DateTime? parseRfc822(String raw) {
  final m = RegExp(
    r'(\d{1,2})\s+([A-Za-z]{3})\w*\s+(\d{2,4})(?:\s+(\d{1,2}):(\d{2})(?::(\d{2}))?)?',
  ).firstMatch(raw);
  if (m == null) return null;
  final month = _months[m.group(2)!.toLowerCase()];
  if (month == null) return null;
  var year = int.parse(m.group(3)!);
  if (year < 100) year += 2000;
  return DateTime.utc(
    year,
    month,
    int.parse(m.group(1)!),
    int.tryParse(m.group(4) ?? '') ?? 0,
    int.tryParse(m.group(5) ?? '') ?? 0,
    int.tryParse(m.group(6) ?? '') ?? 0,
  );
}

/// Parses a YouTube channel Atom feed (youtube.com/feeds/videos.xml).
/// Episodes carry a `yt:VIDEOID` pseudo-URL, resolved to a real audio
/// stream at download time.
Feed? parseYouTubeAtom(String xml) {
  if (!xml.contains('yt:channelId') && !xml.contains('videoId')) return null;
  final entries = RegExp(
    r'<entry>([\s\S]*?)</entry>',
    caseSensitive: false,
  ).allMatches(xml).map((m) => m.group(1)!).toList();
  final head = entries.isEmpty ? xml : xml.substring(0, xml.indexOf('<entry>'));
  final candidates = <({FeedEpisode episode, bool isShort})>[];
  final seenVideoIds = <String>{};
  for (final entry in entries) {
    final videoId = _tag(entry, r'yt:videoId');
    if (videoId.isEmpty || !seenVideoIds.add(videoId)) continue;
    final alternateUrl = _attr(entry, 'link', 'href');
    candidates.add((
      episode: FeedEpisode(
        title: _tag(entry, 'title'),
        audioUrl: 'yt:$videoId',
        publishedAt: DateTime.tryParse(_tag(entry, 'published')),
        imageUrl: youTubeThumbnailUrl(videoId),
        description: _tag(
          entry,
          r'media:description',
        ).replaceAll(RegExp(r'\s+'), ' ').trim(),
      ),
      isShort: _isYouTubeShortUrl(alternateUrl),
    ));
  }
  final longFormTitles = <String>{
    for (final candidate in candidates)
      if (!candidate.isShort) _youtubeTitleKey(candidate.episode.title),
  }..remove('');
  final episodes = [
    for (final candidate in candidates)
      if (!candidate.isShort ||
          !longFormTitles.contains(_youtubeTitleKey(candidate.episode.title)))
        candidate.episode,
  ];
  return Feed(
    title: _tag(head, 'title'),
    author: _tag(head, 'name'),
    imageUrl: episodes.isEmpty ? '' : episodes.first.imageUrl,
    episodes: episodes,
  );
}

bool _isYouTubeShortUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      uri.pathSegments.isNotEmpty &&
      uri.pathSegments.first.toLowerCase() == 'shorts';
}

String _youtubeTitleKey(String value) => value.toLowerCase().replaceAll(
  RegExp(r'[^\p{L}\p{N}]+', unicode: true),
  '',
);

Feed parseFeed(String xml) {
  final atom = parseYouTubeAtom(xml);
  if (atom != null && atom.episodes.isNotEmpty) return atom;
  final items = RegExp(
    r'<item(?:\s[^>]*)?>([\s\S]*?)</item>',
    caseSensitive: false,
  ).allMatches(xml).map((m) => m.group(1)!).toList();

  final channelXml = items.isEmpty
      ? xml
      : xml.substring(0, xml.indexOf('<item'));

  final episodes = <FeedEpisode>[];
  final seenAudioUrls = <String>{};
  for (final item in items) {
    final audioUrl = _attr(item, 'enclosure', 'url');
    if (audioUrl.isEmpty || !seenAudioUrls.add(audioUrl)) continue;
    final sizeRaw = _attr(item, 'enclosure', 'length');
    var imageUrl = _attr(item, r'itunes:image', 'href');
    if (imageUrl.isEmpty) imageUrl = _attr(item, r'media:thumbnail', 'url');
    episodes.add(
      FeedEpisode(
        title: _tag(item, 'title'),
        audioUrl: audioUrl,
        publishedAt: parseRfc822(_tag(item, 'pubDate')),
        durationMs: parseItunesDuration(_tag(item, r'itunes:duration')),
        sizeBytes: int.tryParse(sizeRaw),
        imageUrl: imageUrl,
        description: _tag(item, 'description')
            .replaceAll(RegExp(r'<[^>]+>'), ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim(),
      ),
    );
  }

  var image = _attr(channelXml, r'itunes:image', 'href');
  if (image.isEmpty) {
    final imgBlock = RegExp(
      r'<image(?:\s[^>]*)?>([\s\S]*?)</image>',
      caseSensitive: false,
    ).firstMatch(channelXml)?.group(1);
    if (imgBlock != null) image = _tag(imgBlock, 'url');
  }

  var author = _tag(channelXml, r'itunes:author');
  if (author.isEmpty) author = _tag(channelXml, 'managingEditor');

  return Feed(
    title: _tag(channelXml, 'title'),
    author: author,
    imageUrl: image,
    episodes: episodes,
  );
}
