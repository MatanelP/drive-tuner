import 'dart:convert';
import 'dart:io';

import 'package:drive_tuner/src/controllers/controllers.dart';
import 'package:drive_tuner/src/data/store.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:drive_tuner/src/editor/draft_store.dart';
import 'package:drive_tuner/src/net/downloader.dart';
import 'package:drive_tuner/src/net/podcast_resolver.dart';
import 'package:drive_tuner/src/net/spotify.dart';
import 'package:drive_tuner/src/net/youtube.dart';
import 'package:drive_tuner/src/update/updater.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

String _embedPage(Map<String, Object?> entity) =>
    '<html><script id="__NEXT_DATA__" type="application/json">'
    '${jsonEncode({
      'props': {
        'pageProps': {
          'state': {
            'data': {'entity': entity},
          },
        },
      },
    })}'
    '</script></html>';

final _playlistPage = _embedPage({
  'type': 'playlist',
  'name': 'Road Trip',
  'trackList': [
    {
      'uri': 'spotify:track:1',
      'title': 'expectations (feat. Chappell Roan)',
      'subtitle': 'Olivia Rodrigo, Chappell Roan',
      'duration': 223935,
      'entityType': 'track',
    },
    {
      'uri': 'spotify:episode:2',
      'title': 'Morning news',
      'subtitle': 'Daily Show',
      'duration': 1800000,
      'entityType': 'episode',
    },
    {'uri': 'spotify:track:3', 'title': '', 'entityType': 'track'},
  ],
});

final _trackPage = _embedPage({
  'type': 'track',
  'name': 'Nicole Kidman',
  'uri': 'spotify:track:70cHKK8bHAfJrOGVnfRG9J',
  'duration': 181270,
  'artists': [
    {'name': 'ADÉLA', 'uri': 'spotify:artist:a'},
  ],
});

const _song = SpotifyItem(
  kind: SpotifyItemKind.track,
  title: 'expectations (feat. Chappell Roan)',
  artists: 'Olivia Rodrigo, Chappell Roan',
  durationMs: 223935,
);

void main() {
  group('Spotify links', () {
    test('recognizes playlist and song links, not shows or episodes', () {
      expect(
        spotifyCollectionRef(
          Uri.parse('https://open.spotify.com/playlist/37i9dQZF1DX?si=x'),
        ),
        (kind: 'playlist', id: '37i9dQZF1DX'),
      );
      expect(
        spotifyCollectionRef(
          Uri.parse('https://open.spotify.com/intl-he/track/3XmwAZpIM'),
        ),
        (kind: 'track', id: '3XmwAZpIM'),
      );
      expect(
        spotifyCollectionRef(Uri.parse('https://open.spotify.com/show/abc')),
        isNull,
      );
      expect(
        spotifyCollectionRef(Uri.parse('https://open.spotify.com/episode/abc')),
        isNull,
      );
      expect(
        spotifyCollectionRef(Uri.parse('https://example.com/playlist/abc')),
        isNull,
      );
    });

    test('parses a playlist embed page', () {
      final playlist = parseSpotifyEmbed(_playlistPage);
      expect(playlist.name, 'Road Trip');
      expect(playlist.items, hasLength(2));
      final song = playlist.items.first;
      expect(song.kind, SpotifyItemKind.track);
      expect(song.title, 'expectations (feat. Chappell Roan)');
      expect(song.artists, 'Olivia Rodrigo, Chappell Roan');
      expect(song.durationMs, 223935);
      final episode = playlist.items.last;
      expect(episode.kind, SpotifyItemKind.episode);
      expect(episode.artists, 'Daily Show');
    });

    test('parses a song embed page as a one-item playlist', () {
      final track = parseSpotifyEmbed(_trackPage);
      expect(track.name, 'Nicole Kidman');
      expect(track.items.single.artists, 'ADÉLA');
      expect(track.items.single.durationMs, 181270);
    });

    test('rejects pages without playlist data', () {
      expect(
        () => parseSpotifyEmbed('<html>blocked</html>'),
        throwsA(isA<DownloadFailure>()),
      );
      expect(
        () => parseSpotifyEmbed(
          _embedPage({'type': 'playlist', 'name': 'Empty', 'trackList': []}),
        ),
        throwsA(isA<DownloadFailure>()),
      );
    });

    test('resolve returns a playlist for Spotify playlist links', () async {
      final http = _FakeSpotifyDownloader();
      final resolved = await PodcastResolver(
        http,
      ).resolve('Listen: https://open.spotify.com/playlist/abc123?si=zz');
      expect(http.fetched.single.path, '/embed/playlist/abc123');
      expect(resolved, isA<ResolvedPlaylist>());
      expect((resolved as ResolvedPlaylist).name, 'Road Trip');
      expect(resolved.items, hasLength(2));
    });

    test('other Spotify links keep failing with a clear message', () async {
      await expectLater(
        PodcastResolver(
          _FakeSpotifyDownloader(),
        ).resolve('https://open.spotify.com/artist/abc'),
        throwsA(
          isA<DownloadFailure>().having(
            (e) => e.message,
            'message',
            contains('playlist'),
          ),
        ),
      );
    });
  });

  group('YouTube matching', () {
    test('parses video cards from search results', () {
      final results = parseYouTubeVideoSearchResults(r'''
{"videoRenderer":{"videoId":"gsZauX8gwxo","thumbnail":{"thumbnails":[]},"title":{"runs":[{"text":"Olivia Rodrigo - expectations (Official Music Video)"}]},"ownerText":{"runs":[{"text":"Olivia Rodrigo"}]},"lengthText":{"accessibility":{"accessibilityData":{"label":"4 minutes"}},"simpleText":"4:53"}}}
{"videoRenderer":{"videoId":"SmzLX_weRMc","title":{"runs":[{"text":"Olivia Rodrigo & Chappell Roan - expectations (Lyric \"Video\")"}]},"ownerText":{"runs":[{"text":"OliviaRodrigoVEVO"}]},"lengthText":{"simpleText":"1:03:45"}}}
{"videoRenderer":{"videoId":"liveStream1","title":{"runs":[{"text":"24/7 radio"}]}}}
{"videoRenderer":{"videoId":"gsZauX8gwxo","title":{"runs":[{"text":"Duplicate"}]}}}
''');
      expect(results, hasLength(3));
      expect(results.first.videoId, 'gsZauX8gwxo');
      expect(results.first.channel, 'Olivia Rodrigo');
      expect(results.first.durationMs, 293000);
      expect(
        results[1].title,
        'Olivia Rodrigo & Chappell Roan - expectations (Lyric "Video")',
      );
      expect(results[1].durationMs, 3825000);
      expect(results.last.durationMs, isNull);
    });

    test('prefers the result whose length matches the song', () {
      final match = pickYouTubeMatch(_song, const [
        YouTubeVideoResult(
          videoId: 'musicvideo1',
          title: 'Olivia Rodrigo - expectations (Official Music Video)',
          channel: 'Olivia Rodrigo',
          durationMs: 293000,
        ),
        YouTubeVideoResult(
          videoId: 'lyricvideo1',
          title: 'Olivia Rodrigo, Chappell Roan - expectations (Lyric Video)',
          channel: 'OliviaRodrigoVEVO',
          durationMs: 225000,
        ),
        YouTubeVideoResult(
          videoId: 'reaction001',
          title: 'Producer Reacts to expectations',
          durationMs: 564000,
        ),
      ]);
      expect(match?.videoId, 'lyricvideo1');
    });

    test('avoids live and cover versions the song title does not name', () {
      final match = pickYouTubeMatch(_song, const [
        YouTubeVideoResult(
          videoId: 'liveversion',
          title: 'Olivia Rodrigo - expectations (Live at Glastonbury)',
          durationMs: 224000,
        ),
        YouTubeVideoResult(
          videoId: 'topicupload',
          title: 'expectations',
          channel: 'Olivia Rodrigo - Topic',
          durationMs: 226000,
        ),
      ]);
      expect(match?.videoId, 'topicupload');
    });

    test('returns null when no result is plausibly the song', () {
      expect(
        pickYouTubeMatch(_song, const [
          YouTubeVideoResult(
            videoId: 'unrelated01',
            title: 'Some other song',
            channel: 'Someone else',
            durationMs: 224000,
          ),
          YouTubeVideoResult(
            videoId: 'toolong0001',
            title: 'Olivia Rodrigo - expectations 1 hour loop',
            durationMs: 3600000,
          ),
        ]),
        isNull,
      );
    });

    test('songs resolve to a yt: source for the existing downloader', () async {
      final http = _FakeSpotifyDownloader();
      final source = await PodcastResolver(http).resolveSpotifyItem(_song);
      expect(source.url, 'yt:SmzLX_weRMc');
      expect(source.title, _song.title);
      expect(source.artist, 'Olivia Rodrigo, Chappell Roan');
      final search = http.fetched.single;
      expect(search.path, '/results');
      expect(
        search.queryParameters['search_query'],
        'Olivia Rodrigo expectations (feat. Chappell Roan)',
      );
      expect(http.lastHeaders['user-agent'], contains('Chrome'));
    });
  });

  test('pinned activity rows stay above newer rows until finished', () {
    final activity = ActivityController(FakeSystem());
    final older = activity.start(AppTaskKind.sync, 'Older');
    final parent = activity.start(AppTaskKind.download, 'Parent');
    activity.pin(parent);
    final child = activity.start(AppTaskKind.download, 'Child');
    expect(activity.tasks, [parent, child, older]);
    activity.finish(parent);
    final next = activity.start(AppTaskKind.download, 'Next');
    expect(activity.tasks.first, same(next));
  });

  group('playlist download', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('dt_playlist');
    });

    tearDown(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    test(
      'downloads items one by one and keeps going after a failure',
      () async {
        final resolver = _FakePlaylistResolver({
          'One': 'https://cdn.example.com/one.mp3',
          'Three': 'https://cdn.example.com/three.mp3',
        });
        final (services, downloader, system) = await _services(dir, resolver);
        final reports = <(String, bool)>[];

        await services.downloadPlaylist(
          _playlist(['One', 'Two', 'Three']),
          report: (message, {required bool isError}) =>
              reports.add((message, isError)),
        );

        expect(resolver.resolved, ['One', 'Two', 'Three']);
        expect(downloader.urls, [
          'https://cdn.example.com/one.mp3',
          'https://cdn.example.com/three.mp3',
        ]);
        expect(services.library.tracks.map((t) => t.title).toSet(), {
          'One',
          'Three',
        });
        expect(
          services.library.tracks.every((t) => t.originLabel == 'Spotify'),
          isTrue,
        );
        expect(reports.single.$1, contains('Downloaded 2 of 3'));
        expect(reports.single.$1, contains('Failed: Two'));
        expect(reports.single.$2, isTrue);
        final playlistTask = services.activity.tasks.singleWhere(
          (t) => t.label == 'Playlist: Mix',
        );
        expect(playlistTask.state, AppTaskState.done);
        // Song rows appear below the playlist row, which stays on top.
        expect(services.activity.tasks.first, same(playlistTask));
        expect(services.activity.tasks.skip(1).map((t) => t.label), [
          'Three',
          'One',
        ]);
        // One summary notification instead of one per song.
        expect(system.notifications, ['Playlist finished']);
      },
    );

    test('cancelling the playlist stops the remaining items', () async {
      final resolver = _FakePlaylistResolver({
        'One': 'https://cdn.example.com/one.mp3',
        'Two': 'https://cdn.example.com/two.mp3',
        'Three': 'https://cdn.example.com/three.mp3',
      });
      final (services, downloader, _) = await _services(dir, resolver);
      resolver.onResolve = (title) {
        if (title == 'Two') {
          services.activity.tasks
              .singleWhere((t) => t.label == 'Playlist: Mix')
              .cancel!();
        }
      };
      final reports = <String>[];

      await services.downloadPlaylist(
        _playlist(['One', 'Two', 'Three']),
        report: (message, {required bool isError}) => reports.add(message),
      );

      expect(downloader.urls, ['https://cdn.example.com/one.mp3']);
      expect(services.library.tracks, hasLength(1));
      expect(
        services.activity.tasks
            .singleWhere((t) => t.label == 'Playlist: Mix')
            .state,
        AppTaskState.cancelled,
      );
      expect(reports.single, contains('after 1 of 3'));
      expect(
        services.activity.tasks
            .singleWhere((t) => t.label == 'Playlist: Mix')
            .detail,
        'Stopping…',
      );
    });

    test('pasted playlist links start the playlist download', () async {
      final resolver = _FakePlaylistResolver({
        'expectations (feat. Chappell Roan)': 'https://cdn.example.com/a.mp3',
        'Morning news': 'https://cdn.example.com/b.mp3',
      });
      final (services, downloader, _) = await _services(dir, resolver);
      final reports = <String>[];

      await services.importLinkFromText(
        'https://open.spotify.com/playlist/abc123',
        report: (message, {required bool isError}) => reports.add(message),
      );
      for (var i = 0; i < 100 && reports.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(reports.first, contains('2 items from "Road Trip"'));
      expect(reports.last, 'Downloaded all 2 from "Road Trip"');
      expect(downloader.urls, hasLength(2));
    });
  });
}

ResolvedPlaylist _playlist(List<String> titles) => ResolvedPlaylist(
  name: 'Mix',
  items: [
    for (final title in titles)
      SpotifyItem(
        kind: SpotifyItemKind.track,
        title: title,
        artists: 'Artist',
        durationMs: 180000,
      ),
  ],
);

class _FakeSpotifyDownloader extends _RecordingDownloader {
  final fetched = <Uri>[];
  var lastHeaders = <String, String>{};

  @override
  Future<String> fetchTextWithHeaders(
    Uri url, {
    int maxBytes = 8 * 1024 * 1024,
    Map<String, String> headers = const {},
  }) async {
    fetched.add(url);
    lastHeaders = headers;
    if (url.host == 'open.spotify.com' && url.path.startsWith('/embed/')) {
      return _playlistPage;
    }
    if (url.host == 'www.youtube.com' && url.path == '/results') {
      return r'''
{"videoRenderer":{"videoId":"gsZauX8gwxo","title":{"runs":[{"text":"Olivia Rodrigo - expectations (Official Music Video)"}]},"ownerText":{"runs":[{"text":"Olivia Rodrigo"}]},"lengthText":{"simpleText":"4:53"}}}
{"videoRenderer":{"videoId":"SmzLX_weRMc","title":{"runs":[{"text":"Olivia Rodrigo, Chappell Roan - expectations (Lyric Video)"}]},"ownerText":{"runs":[{"text":"OliviaRodrigoVEVO"}]},"lengthText":{"simpleText":"3:45"}}}
''';
    }
    throw DownloadFailure('Unexpected fetch $url');
  }
}

/// Writes a small file for every download and records the URL.
class _RecordingDownloader extends Downloader {
  final urls = <String>[];

  @override
  Future<void> download(
    Uri url,
    String destPath, {
    DownloadHandle? handle,
    Map<String, String> headers = const {},
    void Function(double fraction, int receivedBytes, int? totalBytes)?
    onProgress,
  }) async {
    urls.add(url.toString());
    await File(destPath).writeAsBytes(List.filled(1000, 1));
    onProgress?.call(1, 1000, 1000);
  }
}

class _FakePlaylistResolver extends PodcastResolver {
  _FakePlaylistResolver(this.urlsByTitle) : super(_FakeSpotifyDownloader());

  final Map<String, String> urlsByTitle;
  final resolved = <String>[];
  void Function(String title)? onResolve;

  @override
  Future<PlaylistItemSource> resolveSpotifyItem(SpotifyItem item) async {
    resolved.add(item.title);
    onResolve?.call(item.title);
    final url = urlsByTitle[item.title];
    if (url == null) throw DownloadFailure('No YouTube match');
    return PlaylistItemSource(
      url: url,
      title: item.title,
      artist: item.artists,
    );
  }
}

class _RecordingSystem extends FakeSystem {
  final notifications = <String>[];

  @override
  Future<void> notify(String title, String text, {bool success = true}) async {
    notifications.add(title);
  }
}

Future<(AppServices, _RecordingDownloader, _RecordingSystem)> _services(
  Directory dir,
  PodcastResolver resolver,
) async {
  final downloader = _RecordingDownloader();
  final saf = FakeSaf();
  final media = FakeMedia();
  final system = _RecordingSystem();
  final activity = ActivityController(system);
  final store = JsonStore(Directory('${dir.path}/state'));
  await Directory('${dir.path}/audio').create(recursive: true);
  final library = LibraryController(
    store: store,
    saf: saf,
    media: media,
    system: system,
    activity: activity,
    downloader: downloader,
    audioDir: '${dir.path}/audio',
  );
  await library.load();
  final drive = DriveController(saf: saf, usb: FakeUsb(), system: system);
  final services = AppServices(
    settings: SettingsController(store),
    activity: activity,
    library: library,
    player: PlayerController(FakePlayer()),
    podcasts: PodcastsController(
      store: store,
      resolver: resolver,
      library: library,
    ),
    drive: drive,
    transfer: TransferController(
      saf: saf,
      media: media,
      system: system,
      activity: activity,
      library: library,
      driveController: drive,
      cacheDir: dir.path,
    ),
    media: media,
    share: FakeShare(),
    editorDrafts: EditorDraftStore(store),
    updates: UpdateController(
      store: store,
      downloader: downloader,
      activity: activity,
      system: system,
      cacheDir: dir.path,
    ),
  );
  return (services, downloader, system);
}
