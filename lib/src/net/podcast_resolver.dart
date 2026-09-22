/// Resolves user-pasted links into downloadable audio.
///
/// Supported inputs:
///  * Direct audio URLs (.mp3/.m4a/.aac/.wav/.flac/.ogg, with or without query)
///  * RSS feed URLs (subscribe to the show)
///  * Spotify show/episode links — resolved generically: the public oEmbed
///    endpoint yields the title, then the iTunes Search API locates the
///    show's RSS feed, and episodes are matched by title/date.
///  * Free-text search (podcast name) via iTunes Search.
library;

import 'dart:convert';

import 'downloader.dart';
import 'eco99.dart';
import 'rss.dart';
import 'youtube.dart';

sealed class ResolvedInput {
  const ResolvedInput();
}

class ResolvedAudio extends ResolvedInput {
  const ResolvedAudio({required this.url, required this.suggestedTitle});
  final String url;
  final String suggestedTitle;
}

class ResolvedShow extends ResolvedInput {
  const ResolvedShow({
    required this.feedUrl,
    required this.feed,
    this.matchedEpisode,
    this.sourceLabel = 'Podcast',
  });

  final String feedUrl;
  final Feed feed;

  /// Set when the input pointed at a specific episode.
  final FeedEpisode? matchedEpisode;
  final String sourceLabel;
}

class ShowSearchResult {
  const ShowSearchResult({
    required this.name,
    required this.author,
    required this.feedUrl,
    required this.artworkUrl,
    this.sourceLabel = 'Podcast',
  });

  final String name;
  final String author;
  final String feedUrl;
  final String artworkUrl;
  final String sourceLabel;
}

const _audioExtensions = ['.mp3', '.m4a', '.aac', '.wav', '.flac', '.ogg'];

bool looksLikeAudioUrl(Uri uri) {
  final path = uri.path.toLowerCase();
  return _audioExtensions.any(path.endsWith);
}

String? firstHttpUrl(String input) {
  final match = RegExp(r'https?://[^\s<>"\]]+').firstMatch(input);
  if (match == null) return null;
  return match.group(0)!.replaceFirst(RegExp(r'[),.;:!?]+$'), '');
}

class PodcastResolver {
  PodcastResolver(this._http) : youtube = YouTubeResolver(_http);

  final Downloader _http;
  final YouTubeResolver youtube;
  late final Eco99Resolver eco99 = Eco99Resolver(_http);

  Future<List<ShowSearchResult>> searchShows(String query) async {
    final uri = Uri.https('itunes.apple.com', '/search', {
      'media': 'podcast',
      'limit': '12',
      'term': query,
    });
    final body = await _http.fetchText(uri);
    final json = jsonDecode(body) as Map<String, dynamic>;
    final results = (json['results'] as List?) ?? const [];
    return [
      for (final r in results.cast<Map<String, dynamic>>())
        if ((r['feedUrl'] as String?)?.isNotEmpty ?? false)
          ShowSearchResult(
            name: (r['collectionName'] as String?) ?? '',
            author: (r['artistName'] as String?) ?? '',
            feedUrl: r['feedUrl'] as String,
            artworkUrl: (r['artworkUrl100'] as String?) ?? '',
          ),
    ];
  }

  Future<List<ShowSearchResult>> searchYouTubeChannels(String query) async {
    final uri = Uri.https('www.youtube.com', '/results', {
      'search_query': query,
      'sp': 'EgIQAg%3D%3D',
    });
    final body = await _http.fetchText(uri, maxBytes: 4 * 1024 * 1024);
    return parseYouTubeChannelSearchResults(body);
  }

  Future<Feed> fetchFeed(String feedUrl) async {
    final uri = Uri.tryParse(feedUrl);
    if (uri != null && isEco99Url(uri)) {
      final resolved = await eco99.resolve(uri);
      if (resolved != null) return resolved.feed;
    }
    final xml = await _http.fetchText(Uri.parse(feedUrl));
    var feed = parseFeed(xml);
    if (feed.episodes.isEmpty && feed.title.isEmpty) {
      throw DownloadFailure('That URL is not a podcast feed');
    }
    feed = await _withYouTubeChannelMetadata(feedUrl, feed);
    feed = await _withMissingDurations(feed);
    return feed;
  }

  Future<Feed> _withMissingDurations(Feed feed) async {
    final episodes = await Future.wait(
      feed.episodes.map((episode) async {
        if (episode.durationMs != null ||
            !episode.audioUrl.toLowerCase().contains('.mp3')) {
          return episode;
        }
        final durationMs = await _http.probeMp3Duration(
          Uri.parse(episode.audioUrl),
        );
        if (durationMs == null || durationMs <= 0) return episode;
        return FeedEpisode(
          title: episode.title,
          audioUrl: episode.audioUrl,
          publishedAt: episode.publishedAt,
          durationMs: durationMs,
          sizeBytes: episode.sizeBytes,
          imageUrl: episode.imageUrl,
          description: episode.description,
        );
      }),
    );
    return Feed(
      title: feed.title,
      author: feed.author,
      imageUrl: feed.imageUrl,
      episodes: episodes,
    );
  }

  Future<Feed> _withYouTubeChannelMetadata(String feedUrl, Feed feed) async {
    final uri = Uri.tryParse(feedUrl);
    final channelId = uri?.queryParameters['channel_id'];
    if (uri == null ||
        !uri.host.contains('youtube.com') ||
        uri.path != '/feeds/videos.xml' ||
        channelId == null ||
        channelId.isEmpty) {
      return feed;
    }
    final metadata = await youtube.channelMetadataForId(channelId);
    final durations = <String, int>{...metadata.durationMsByVideoId};
    final missingIds = [
      for (final episode in feed.episodes)
        if (_youTubeEpisodeId(episode).isNotEmpty &&
            !durations.containsKey(_youTubeEpisodeId(episode)))
          _youTubeEpisodeId(episode),
    ];
    if (missingIds.isNotEmpty) {
      final discovered = await Future.wait(
        missingIds.map(
          (id) async =>
              (id: id, durationMs: await youtube.durationForVideo(id)),
        ),
      );
      for (final result in discovered) {
        if (result.durationMs case final duration? when duration > 0) {
          durations[result.id] = duration;
        }
      }
    }
    if (metadata.imageUrl.isEmpty && durations.isEmpty) return feed;
    return Feed(
      title: feed.title,
      author: feed.author,
      imageUrl: metadata.imageUrl.isEmpty ? feed.imageUrl : metadata.imageUrl,
      episodes: [
        for (final episode in feed.episodes)
          FeedEpisode(
            title: episode.title,
            audioUrl: episode.audioUrl,
            publishedAt: episode.publishedAt,
            durationMs:
                episode.durationMs ?? durations[_youTubeEpisodeId(episode)],
            sizeBytes: episode.sizeBytes,
            imageUrl: episode.imageUrl,
            description: episode.description,
          ),
      ],
    );
  }

  /// Resolves any pasted link. Throws [DownloadFailure] with a
  /// user-presentable message when the input cannot be handled.
  Future<ResolvedInput> resolve(String input) async {
    final raw = firstHttpUrl(input.trim()) ?? input.trim();
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !uri.hasScheme ||
        !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw DownloadFailure('Enter a valid http(s) link');
    }

    if (looksLikeAudioUrl(uri)) {
      final name = uri.pathSegments.isEmpty
          ? 'download'
          : uri.pathSegments.last;
      return ResolvedAudio(
        url: raw,
        suggestedTitle: Uri.decodeComponent(
          name,
        ).replaceAll(RegExp(r'\.\w+$'), ''),
      );
    }

    if (uri.host.contains('spotify.com')) {
      return _resolveSpotify(uri);
    }

    if (isEco99Url(uri)) {
      final resolved = await eco99.resolve(uri);
      if (resolved != null) {
        return ResolvedShow(
          feedUrl: resolved.feedUrl,
          feed: resolved.feed,
          matchedEpisode: resolved.episode,
          sourceLabel: 'Eco99fm',
        );
      }
    }

    if (isYouTubeUrl(uri)) {
      return _resolveYouTube(uri);
    }

    // Try as an RSS feed.
    try {
      final feed = await fetchFeed(raw);
      return ResolvedShow(feedUrl: raw, feed: feed, sourceLabel: 'Podcast');
    } on DownloadFailure {
      throw DownloadFailure(
        'Could not read that link. Paste a direct audio URL, an RSS feed, '
        'a YouTube video/channel, an Eco99fm program, or a Spotify podcast link.',
      );
    }
  }

  /// YouTube: a channel URL becomes a show (via the channel Atom feed);
  /// a video URL becomes that show plus the matching episode to download.
  Future<ResolvedShow> _resolveYouTube(Uri uri) async {
    final videoId = youTubeVideoId(uri);
    final channelId = videoId != null
        ? await youtube.channelIdForVideo(videoId)
        : await youtube.channelIdFor(uri);
    final feedUrl = channelFeedUrl(channelId);
    final feed = await fetchFeed(feedUrl);
    FeedEpisode? episode;
    if (videoId != null) {
      episode = feed.episodes
          .where((e) => e.audioUrl == 'yt:$videoId')
          .firstOrNull;
      // Older videos fall out of the feed's latest-15 window; synthesize.
      episode ??= FeedEpisode(
        title: 'YouTube video',
        audioUrl: 'yt:$videoId',
        durationMs: await youtube.durationForVideo(videoId),
        imageUrl: youTubeThumbnailUrl(videoId),
      );
    }
    return ResolvedShow(
      feedUrl: feedUrl,
      feed: feed,
      matchedEpisode: episode,
      sourceLabel: 'YouTube',
    );
  }

  Future<ResolvedShow> _resolveSpotify(Uri uri) async {
    final isEpisode = uri.path.contains('/episode/');
    final isShow = uri.path.contains('/show/');
    if (!isEpisode && !isShow) {
      throw DownloadFailure(
        'Only Spotify podcast show/episode links are supported',
      );
    }

    // 1. Title via public oEmbed (no auth required).
    String title;
    try {
      final body = await _http.fetchText(
        Uri.https('open.spotify.com', '/oembed', {'url': uri.toString()}),
      );
      title =
          ((jsonDecode(body) as Map<String, dynamic>)['title'] as String?) ??
          '';
    } catch (_) {
      throw DownloadFailure('Could not reach Spotify for that link');
    }
    if (title.isEmpty) {
      throw DownloadFailure('Spotify did not return details for that link');
    }

    // 2. For episodes we still need the show name to find the feed; the
    //    oEmbed title of an episode is the episode name. Search iTunes with
    //    the episode title first, then fall back to its leading words.
    final candidates = <String>[
      title,
      title.split(RegExp(r'[|\-–:]')).first.trim(),
    ];
    for (final term in candidates.where((t) => t.isNotEmpty)) {
      List<ShowSearchResult> shows;
      try {
        shows = await searchShows(term);
      } catch (_) {
        continue;
      }
      for (final show in shows.take(3)) {
        try {
          final feed = await fetchFeed(show.feedUrl);
          if (isShow) {
            return ResolvedShow(
              feedUrl: show.feedUrl,
              feed: feed,
              sourceLabel: 'Spotify',
            );
          }
          final match = matchEpisode(feed, title);
          if (match != null) {
            return ResolvedShow(
              feedUrl: show.feedUrl,
              feed: feed,
              matchedEpisode: match,
              sourceLabel: 'Spotify',
            );
          }
        } catch (_) {
          continue;
        }
      }
    }
    throw DownloadFailure(
      'Could not find an open RSS feed for that show. Try pasting its RSS link instead.',
    );
  }
}

String _youTubeEpisodeId(FeedEpisode episode) =>
    episode.audioUrl.startsWith('yt:') ? episode.audioUrl.substring(3) : '';

List<ShowSearchResult> parseYouTubeChannelSearchResults(String html) {
  final results = <ShowSearchResult>[];
  final seen = <String>{};
  for (final block in _youtubeRendererBlocks(html, 'channelRenderer')) {
    final channelId = RegExp(
      r'"channelId"\s*:\s*"(UC[0-9A-Za-z_-]{10,})"',
    ).firstMatch(block)?.group(1);
    if (channelId == null || !seen.add(channelId)) continue;
    final title =
        RegExp(
          r'"title"\s*:\s*\{\s*"simpleText"\s*:\s*"([^"]+)"',
        ).firstMatch(block)?.group(1) ??
        RegExp(
          r'"title"\s*:\s*\{\s*"runs"\s*:\s*\[\s*\{\s*"text"\s*:\s*"([^"]+)"',
        ).firstMatch(block)?.group(1) ??
        'YouTube channel';
    final handle =
        RegExp(
          r'"subscriberCountText"[\s\S]*?"simpleText"\s*:\s*"([^"]+)"',
        ).firstMatch(block)?.group(1) ??
        'YouTube';
    final imageUrl =
        RegExp(
          r'"thumbnail"\s*:\s*\{\s*"thumbnails"\s*:\s*\[\s*\{\s*"url"\s*:\s*"([^"]+)"',
        ).firstMatch(block)?.group(1) ??
        '';
    results.add(
      ShowSearchResult(
        name: _decodeSearchString(title),
        author: _decodeSearchString(handle),
        feedUrl: channelFeedUrl(channelId),
        artworkUrl: _decodeSearchString(imageUrl),
        sourceLabel: 'YouTube',
      ),
    );
  }
  return results.take(12).toList();
}

Iterable<String> _youtubeRendererBlocks(
  String html,
  String rendererName,
) sync* {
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
        } else if (char == 0x5C) {
          escaped = true;
        } else if (char == 0x22) {
          inString = false;
        }
        continue;
      }
      if (char == 0x22) {
        inString = true;
      } else if (char == 0x7B) {
        depth++;
      } else if (char == 0x7D) {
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

String _decodeSearchString(String raw) {
  try {
    return jsonDecode('"${raw.replaceAll('"', r'\"')}"') as String;
  } catch (_) {
    return raw.replaceAll(r'\u0026', '&');
  }
}

String _normalize(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

/// Finds a feed episode matching [episodeTitle] (exact/containment after
/// normalization, then date token match e.g. "9.6.26").
FeedEpisode? matchEpisode(Feed feed, String episodeTitle) {
  final target = _normalize(episodeTitle);
  if (target.isEmpty) return null;
  for (final ep in feed.episodes) {
    final t = _normalize(ep.title);
    if (t.isEmpty) continue;
    if (t == target || t.contains(target) || target.contains(t)) return ep;
  }
  final date = RegExp(r'\d{1,2}\.\d{1,2}\.\d{2,4}').firstMatch(episodeTitle);
  if (date != null) {
    for (final ep in feed.episodes) {
      if (ep.title.contains(date.group(0)!)) return ep;
    }
  }
  return null;
}
