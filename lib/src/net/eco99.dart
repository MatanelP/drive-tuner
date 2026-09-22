/// Eco99fm program and playlist link resolver.
library;

import 'dart:convert';

import 'downloader.dart';
import 'rss.dart';

const _eco99Host = 'eco99fm.maariv.co.il';
const _eco99ShortHost = 'eco99fm.page.link';

bool isEco99Url(Uri uri) {
  final host = uri.host.toLowerCase().replaceFirst('www.', '');
  return host == _eco99Host || host == _eco99ShortHost;
}

class Eco99Resolver {
  Eco99Resolver(this._http);

  final Downloader _http;

  /// Returns the stable category URL for an episode/playlist link. Used to
  /// repair sources saved by older versions that used the episode URL itself.
  Future<String?> canonicalFeedUrl(Uri input) async {
    var uri = input;
    if (_host(uri) == _eco99ShortHost) uri = await _http.resolveRedirect(uri);
    if (_host(uri) != _eco99Host) return null;
    if (uri.pathSegments case ['category', final id]) {
      return int.tryParse(id) == null ? null : uri.toString();
    }
    final segments = uri.pathSegments;
    if (segments.length < 2) return null;
    final type = segments.first;
    final kind = type == 'embedded-player'
        ? (segments.length >= 3 ? segments[1] : '')
        : type;
    final idText = type == 'embedded-player'
        ? (segments.length >= 3 ? segments[2] : '')
        : segments.last;
    final id = int.tryParse(idText);
    if ((kind != 'program' && kind != 'playlist') || id == null) return null;
    final endpoint = kind == 'program'
        ? '/api/v1/public/programs/program/$id'
        : '/api/v1/public/playlist/$id';
    final decoded = jsonDecode(
      await _http.fetchText(Uri.https(_eco99Host, endpoint)),
    );
    final item = decoded is Map ? decoded['item'] : null;
    if (item is! Map) return null;
    var categoryId = _intValue(item['original_category_id']);
    if (categoryId == null && kind == 'playlist') {
      final title =
          (_stringValue(item['name_he']) ??
                  _stringValue(item['name_en']) ??
                  _stringValue(item['short_description']) ??
                  '')
              .replaceFirst(RegExp(r'\s+-\s+\d{1,2}\.\d{1,2}\.\d{2,4}$'), '');
      final matches = jsonDecode(
        await _http.fetchText(
          Uri.https(_eco99Host, '/api/v1/public/programs', {
            'page': '1',
            'itemsPerPage': '1',
            'name_filter': title,
          }),
        ),
      );
      final programs = matches is Map ? matches['programs'] : null;
      if (programs is List && programs.isNotEmpty && programs.first is Map) {
        categoryId = _intValue(programs.first['original_category_id']);
      }
    }
    return categoryId == null
        ? null
        : Uri.https(_eco99Host, '/category/$categoryId').toString();
  }

  Future<({String feedUrl, Feed feed, FeedEpisode episode})?> resolve(
    Uri input,
  ) async {
    var uri = input;
    if (_host(uri) == _eco99ShortHost) uri = await _http.resolveRedirect(uri);
    if (_host(uri) != _eco99Host) return null;

    final segments = uri.pathSegments;
    if (segments.length < 2) return null;
    final type = segments.first;
    if (type == 'category') {
      final categoryId = int.tryParse(segments.last);
      return categoryId == null ? null : _resolveCategory(categoryId);
    }
    final kind = type == 'embedded-player'
        ? (segments.length >= 3 ? segments[1] : '')
        : type;
    final idText = type == 'embedded-player'
        ? (segments.length >= 3 ? segments[2] : '')
        : segments.last;
    final id = int.tryParse(idText);
    if ((kind != 'program' && kind != 'playlist') || id == null) return null;

    final endpoint = kind == 'program'
        ? '/api/v1/public/programs/program/$id'
        : '/api/v1/public/playlist/$id';
    final body = await _http.fetchText(Uri.https(_eco99Host, endpoint));
    final decoded = jsonDecode(body);
    final item = decoded is Map ? decoded['item'] : null;
    if (item is! Map) {
      throw DownloadFailure('Eco99fm did not return that audio item');
    }

    final rawUrl = kind == 'program'
        ? _stringValue(item['download_url']) ?? _stringValue(item['url'])
        : _stringValue(item['url']);
    final audioUrl = rawUrl?.trim() ?? '';
    if (audioUrl.isEmpty || Uri.tryParse(audioUrl)?.hasScheme != true) {
      throw DownloadFailure('That Eco99fm item has no downloadable audio');
    }

    final title = kind == 'program'
        ? (_stringValue(item['name']) ?? '').trim()
        : (_stringValue(item['name_he']) ??
                  _stringValue(item['name_en']) ??
                  _stringValue(item['short_description']) ??
                  '')
              .trim();
    final image = kind == 'program'
        ? (_stringValue(item['image_url']) ?? _stringValue(item['image_name']))
        : (_stringValue(item['image']) ?? _stringValue(item['image_mobile']));
    final dateText = kind == 'program'
        ? _stringValue(item['insert_date'])
        : _stringValue(item['publish_date']);
    final selectedEpisode = FeedEpisode(
      title: title.isEmpty ? 'Eco99fm audio' : title,
      audioUrl: audioUrl,
      publishedAt: DateTime.tryParse(dateText ?? ''),
      imageUrl: image?.trim() ?? '',
    );
    var episodes = <FeedEpisode>[selectedEpisode];
    var feedTitle = selectedEpisode.title;
    var categoryId = _intValue(item['original_category_id']);
    var seriesTitle = selectedEpisode.title;
    if (kind == 'playlist' && categoryId == null) {
      seriesTitle = seriesTitle.replaceFirst(
        RegExp(r'\s+-\s+\d{1,2}\.\d{1,2}\.\d{2,4}$'),
        '',
      );
      final searchBody = await _http.fetchText(
        Uri.https(_eco99Host, '/api/v1/public/programs', {
          'page': '1',
          'itemsPerPage': '1',
          'name_filter': seriesTitle,
        }),
      );
      final matches = (jsonDecode(searchBody) as Map)['programs'];
      if (matches is List && matches.isNotEmpty && matches.first is Map) {
        categoryId = _intValue(matches.first['original_category_id']);
      }
    }
    if (categoryId != null) {
      try {
        final programsBody = await _http.fetchText(
          Uri.https(_eco99Host, '/api/v1/public/programs', {
            'page': '1',
            'itemsPerPage': '50',
            'category_id': '$categoryId',
          }),
        );
        final programs = (jsonDecode(programsBody) as Map)['programs'];
        if (programs is List) {
          final hydrated = [
            for (final program in programs.whereType<Map>())
              if (_programAudioUrl(program) != null) _programEpisode(program),
          ];
          if (hydrated.isNotEmpty) {
            episodes = await Future.wait(hydrated.map(_addDuration));
          }
        }
      } catch (_) {
        // Keep the specific item usable if the catalogue request is temporarily
        // unavailable. A shared episode must never turn into an empty source.
      }
      if (kind == 'program') {
        seriesTitle = seriesTitle.replaceFirst(RegExp(r'\s+-\s+יום\s+.*$'), '');
      }
      if (seriesTitle.trim().isNotEmpty) feedTitle = seriesTitle.trim();
    }
    final feed = Feed(
      title: feedTitle,
      author: 'eco99fm',
      imageUrl: selectedEpisode.imageUrl,
      episodes: episodes,
    );
    final selected = episodes.firstWhere(
      (episode) => episode.audioUrl == selectedEpisode.audioUrl,
      orElse: () => selectedEpisode,
    );
    final feedUrl = categoryId == null
        ? uri.toString()
        : Uri.https(_eco99Host, '/category/$categoryId').toString();
    return (feedUrl: feedUrl, feed: feed, episode: selected);
  }

  Future<({String feedUrl, Feed feed, FeedEpisode episode})> _resolveCategory(
    int categoryId,
  ) async {
    final body = await _http.fetchText(
      Uri.https(_eco99Host, '/api/v1/public/programs', {
        'page': '1',
        'itemsPerPage': '50',
        'category_id': '$categoryId',
      }),
    );
    final rawPrograms = (jsonDecode(body) as Map)['programs'];
    final programs = rawPrograms is List
        ? rawPrograms.whereType<Map>()
        : const <Map>[];
    final episodes = await Future.wait([
      for (final program in programs)
        if (_programAudioUrl(program) != null)
          _addDuration(_programEpisode(program)),
    ]);
    if (episodes.isEmpty) {
      throw DownloadFailure('Eco99fm category has no downloadable episodes');
    }
    final first = episodes.first;
    return (
      feedUrl: Uri.https(_eco99Host, '/category/$categoryId').toString(),
      feed: Feed(
        title: _categoryTitle(first.title),
        author: 'eco99fm',
        imageUrl: first.imageUrl,
        episodes: episodes,
      ),
      episode: first,
    );
  }

  String _categoryTitle(String title) => title
      .replaceFirst(RegExp(r'\s+-\s+יום\s+.*$'), '')
      .replaceFirst(RegExp(r'\s+-\s+\d{1,2}\.\d{1,2}\.\d{2,4}$'), '')
      .trim();

  String _host(Uri uri) => uri.host.toLowerCase().replaceFirst('www.', '');

  String? _programAudioUrl(Map program) {
    final raw =
        _stringValue(program['download_url']) ?? _stringValue(program['url']);
    final uri = raw == null ? null : Uri.tryParse(raw);
    return uri?.hasScheme == true ? raw!.trim() : null;
  }

  FeedEpisode _programEpisode(Map program) {
    final rawUrl = _programAudioUrl(program)!;
    final image =
        _stringValue(program['image_url']) ??
        _stringValue(program['image_name']) ??
        '';
    return FeedEpisode(
      title: (_stringValue(program['name']) ?? 'Eco99fm audio').trim(),
      audioUrl: rawUrl,
      publishedAt: DateTime.tryParse(
        _stringValue(program['insert_date']) ?? '',
      ),
      imageUrl: image.trim(),
    );
  }

  Future<FeedEpisode> _addDuration(FeedEpisode episode) async {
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
  }

  static String? _stringValue(Object? value) => value is String ? value : null;

  static int? _intValue(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }
}
