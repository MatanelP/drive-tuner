import 'dart:convert';
import 'dart:io';

import 'package:drive_tuner/src/controllers/controllers.dart';
import 'package:drive_tuner/src/data/store.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:drive_tuner/src/editor/draft_store.dart';
import 'package:drive_tuner/src/net/downloader.dart';
import 'package:drive_tuner/src/net/podcast_resolver.dart';
import 'package:drive_tuner/src/net/rss.dart';
import 'package:drive_tuner/src/net/youtube.dart';
import 'package:drive_tuner/src/update/updater.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const rssFixture = '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
<channel>
  <title><![CDATA[בוקר חדש]]></title>
  <itunes:author>eco99fm</itunes:author>
  <itunes:image href="https://example.com/art.jpg"/>
  <item>
    <title><![CDATA[בוקר חדש - 9.6.26 &amp; more]]></title>
    <pubDate>Tue, 09 Jun 2026 05:00:00 +0000</pubDate>
    <itunes:duration>01:02:03</itunes:duration>
    <itunes:image href="https://example.com/ep1.jpg"/>
    <enclosure url="https://cdn.example.com/ep1.mp3" length="55123456" type="audio/mpeg"/>
    <description><![CDATA[<p>Morning show</p>]]></description>
  </item>
  <item>
    <title>Old episode</title>
    <pubDate>Mon, 01 Jun 2026 05:00:00 +0000</pubDate>
    <itunes:duration>1830</itunes:duration>
    <enclosure url="https://cdn.example.com/ep0.mp3" length="1000" type="audio/mpeg"/>
  </item>
  <item>
    <title>No enclosure item is skipped</title>
  </item>
</channel>
</rss>
''';

void main() {
  group('rss parser', () {
    test('parses channel and episodes', () {
      final feed = parseFeed(rssFixture);
      expect(feed.title, 'בוקר חדש');
      expect(feed.author, 'eco99fm');
      expect(feed.imageUrl, 'https://example.com/art.jpg');
      expect(feed.episodes.length, 2);
      final ep = feed.episodes.first;
      expect(ep.title, contains('9.6.26'));
      expect(ep.title, contains('&')); // entity unescaped
      expect(ep.audioUrl, 'https://cdn.example.com/ep1.mp3');
      expect(ep.durationMs, (1 * 3600 + 2 * 60 + 3) * 1000);
      expect(ep.sizeBytes, 55123456);
      expect(ep.imageUrl, 'https://example.com/ep1.jpg');
      expect(ep.publishedAt, DateTime.utc(2026, 6, 9, 5));
      expect(ep.description, 'Morning show');
    });

    test('parses plain-seconds duration', () {
      expect(parseItunesDuration('1830'), 1830 * 1000);
      expect(parseItunesDuration('12:34'), (12 * 60 + 34) * 1000);
      expect(parseItunesDuration(''), isNull);
      expect(parseItunesDuration('abc'), isNull);
    });
  });

  group('episode matching', () {
    final feed = parseFeed(rssFixture);

    test('matches by normalized title', () {
      final match = matchEpisode(feed, 'בוקר חדש - 9.6.26 & more');
      expect(match, isNotNull);
      expect(match!.audioUrl, endsWith('ep1.mp3'));
    });

    test('matches by date token', () {
      final match = matchEpisode(feed, 'Episode from 9.6.26');
      expect(match, isNotNull);
    });

    test('returns null when nothing matches', () {
      expect(matchEpisode(feed, 'completely different'), isNull);
    });
  });

  test('looksLikeAudioUrl', () {
    expect(looksLikeAudioUrl(Uri.parse('https://x.com/a.mp3')), isTrue);
    expect(looksLikeAudioUrl(Uri.parse('https://x.com/a.mp3?sig=1')), isTrue);
    expect(looksLikeAudioUrl(Uri.parse('https://x.com/page')), isFalse);
  });

  test('firstHttpUrl extracts a shared link payload', () {
    expect(
      firstHttpUrl('Great episode\nhttps://example.com/show/1?x=2.'),
      'https://example.com/show/1?x=2',
    );
    expect(
      firstHttpUrl('Watch this on YouTube\nhttps://youtu.be/abc123DEF45?si=x'),
      'https://youtu.be/abc123DEF45?si=x',
    );
    expect(firstHttpUrl('no link here'), isNull);
  });

  test('youTubeVideoId extracts common shared URL forms', () {
    expect(
      youTubeVideoId(Uri.parse('https://youtu.be/abc123DEF45?si=x')),
      'abc123DEF45',
    );
    expect(
      youTubeVideoId(
        Uri.parse('https://www.youtube.com/watch?v=abc123DEF45&feature=share'),
      ),
      'abc123DEF45',
    );
    expect(
      youTubeVideoId(Uri.parse('https://youtube.com/shorts/abc123DEF45')),
      'abc123DEF45',
    );
    expect(
      youTubeVideoId(Uri.parse('https://m.youtube.com/live/abc123DEF45')),
      'abc123DEF45',
    );
  });

  test('YouTube Atom episodes include thumbnails', () {
    final feed = parseFeed('''
<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015"
      xmlns:media="http://search.yahoo.com/mrss/">
  <yt:channelId>UCabc</yt:channelId>
  <title>Channel name</title>
  <author><name>Creator</name></author>
  <entry>
    <yt:videoId>abc123DEF45</yt:videoId>
    <title>Video title</title>
    <published>2026-06-09T05:00:00+00:00</published>
    <media:description>Video description</media:description>
  </entry>
  <entry>
    <yt:videoId>abc123DEF45</yt:videoId>
    <title>Duplicate video title</title>
  </entry>
</feed>
''');
    expect(feed.episodes, hasLength(1));
    expect(feed.episodes.single.title, 'Video title');
    expect(feed.imageUrl, 'https://i.ytimg.com/vi/abc123DEF45/hqdefault.jpg');
    expect(
      feed.episodes.single.imageUrl,
      'https://i.ytimg.com/vi/abc123DEF45/hqdefault.jpg',
    );
  });

  test('YouTube Atom hides Shorts that duplicate a full video title', () {
    final feed = parseFeed('''
<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015"
      xmlns:media="http://search.yahoo.com/mrss/">
  <yt:channelId>UCabc</yt:channelId>
  <title>Channel name</title>
  <author><name>Creator</name></author>
  <entry>
    <yt:videoId>shortCopy01</yt:videoId>
    <title>Weekly episode #370</title>
    <link rel="alternate" href="https://www.youtube.com/shorts/shortCopy01"/>
  </entry>
  <entry>
    <yt:videoId>fullVideo01</yt:videoId>
    <title>Weekly episode #370</title>
    <link rel="alternate" href="https://www.youtube.com/watch?v=fullVideo01"/>
  </entry>
  <entry>
    <yt:videoId>uniqueShort</yt:videoId>
    <title>A distinct clip</title>
    <link rel="alternate" href="https://www.youtube.com/shorts/uniqueShort"/>
  </entry>
</feed>
''');

    expect(feed.episodes, hasLength(2));
    expect(
      feed.episodes.map((episode) => episode.audioUrl),
      containsAll(['yt:fullVideo01', 'yt:uniqueShort']),
    );
    expect(
      feed.episodes.map((episode) => episode.audioUrl),
      isNot(contains('yt:shortCopy01')),
    );
  });

  test('extractChannelImageUrl reads YouTube avatar JSON', () {
    final html = r'''
{"avatar":{"thumbnails":[{"url":"https://yt3.ggpht.com/avatar=s88-c-k-c0x00ffffff-no-rj\u0026x=1","width":88}]}}
''';
    expect(
      extractChannelImageUrl(html),
      'https://yt3.ggpht.com/avatar=s88-c-k-c0x00ffffff-no-rj&x=1',
    );
  });

  test('extractYouTubeVideoDurations reads channel video lengths', () {
    final durations = extractYouTubeVideoDurations(r'''
{"videoRenderer":{"videoId":"shortVideo1","title":{"simpleText":"Short"},"lengthText":{"accessibility":{"accessibilityData":{"label":"1 minute, 5 seconds"}},"simpleText":"1:05"}}}
{"videoRenderer":{"videoId":"longVideo22","title":{"simpleText":"Long"},"lengthText":{"runs":[{"text":"1:02:03"}]}}}
{"videoRenderer":{"videoId":"liveVideo333","title":{"simpleText":"Live"}}}
{"lockupViewModel":{"contentImage":{"thumbnailViewModel":{"overlays":[{"thumbnailBottomOverlayViewModel":{"badges":[{"thumbnailBadgeViewModel":{"text":"16:54"}}]}}]}},"metadata":{"lockupMetadataViewModel":{"title":{"content":"Modern video"}}},"contentId":"modernVideo4","contentType":"LOCKUP_CONTENT_TYPE_VIDEO"}}
''');

    expect(durations['shortVideo1'], 65000);
    expect(durations['longVideo22'], 3723000);
    expect(durations['modernVideo4'], 1014000);
    expect(durations, isNot(contains('liveVideo333')));
  });

  test('YouTube audio candidates prefer direct audio over HLS fallback', () {
    final streams = pickAudioStreams({
      'playabilityStatus': {'status': 'OK'},
      'videoDetails': {'title': 'Video', 'lengthSeconds': '10'},
      'streamingData': {
        'hlsManifestUrl': 'https://example.com/audio.m3u8',
        'adaptiveFormats': [
          {
            'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
            'url': 'https://example.com/audio.m4a',
            'bitrate': 128000,
          },
        ],
      },
    });

    expect(streams.first.isHls, isFalse);
    expect(streams.first.extension, '.m4a');
    expect(streams.last.isHls, isTrue);
    expect(streams.last.extension, '.aac');
  });

  test(
    'YouTube audio candidates keep the original track when dubbed tracks exist',
    () {
      final streams = pickAudioStreams({
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {'title': 'Video', 'lengthSeconds': '10'},
        'streamingData': {
          'hlsManifestUrl': 'https://example.com/audio.m3u8',
          'adaptiveFormats': [
            {
              'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
              'url': 'https://example.com/dub.m4a',
              'bitrate': 192000,
              'audioTrackType': 'DUBBED',
            },
            {
              'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
              'url': 'https://example.com/original.m4a',
              'bitrate': 128000,
              'audioTrackType': 'ORIGINAL',
            },
          ],
        },
      });

      expect(streams.first.url, 'https://example.com/original.m4a');
      expect(streams.last.isHls, isTrue);
    },
  );

  test('YouTube feed source image uses channel avatar', () async {
    final resolver = PodcastResolver(_FakeYouTubeFeedDownloader());
    final feed = await resolver.fetchFeed(
      'https://www.youtube.com/feeds/videos.xml?channel_id=UCabc',
    );

    expect(feed.imageUrl, 'https://yt3.ggpht.com/channel-avatar');
    expect(feed.episodes.single.durationMs, 65000);
    expect(
      feed.episodes.single.imageUrl,
      'https://i.ytimg.com/vi/abc123DEF45/hqdefault.jpg',
    );
  });

  test('parseYouTubeChannelSearchResults reads channel cards', () {
    final results = parseYouTubeChannelSearchResults(r'''
{"channelRenderer":{"channelId":"UC1234567890abcdefghi","title":{"simpleText":"Drive Channel"},"thumbnail":{"thumbnails":[{"url":"https://yt3.ggpht.com/avatar\u0026s=88"}]},"subscriberCountText":{"simpleText":"12K subscribers"}}},{"videoRenderer":{}}
{"channelRenderer":{"channelId":"UC1234567890abcdefghi","title":{"simpleText":"Duplicate"}}}
{"channelRenderer":{"channelId":"UCABCDEFGHIJKabcdefgh","title":{"runs":[{"text":"Second Channel"}]},"thumbnail":{"thumbnails":[{"url":"https://yt3.ggpht.com/second"}]}}}
''');

    expect(results, hasLength(2));
    expect(results.first.name, 'Drive Channel');
    expect(results.first.author, '12K subscribers');
    expect(results.first.feedUrl, contains('channel_id=UC1234567890abcdefghi'));
    expect(results.first.artworkUrl, 'https://yt3.ggpht.com/avatar&s=88');
    expect(results.first.sourceLabel, 'YouTube');
    expect(results.last.name, 'Second Channel');
  });

  test('YouTube channel search fetches YouTube results', () async {
    final resolver = PodcastResolver(_FakeYouTubeSearchDownloader());
    final results = await resolver.searchYouTubeChannels('drive');

    expect(results.single.name, 'Drive Channel');
    expect(
      results.single.feedUrl,
      contains('channel_id=UC1234567890abcdefghi'),
    );
  });

  test('Eco99fm program links resolve to their downloadable episode', () async {
    final resolver = PodcastResolver(_FakeEco99Downloader());
    final resolved = await resolver.resolve(
      'https://eco99fm.maariv.co.il/program/%D7%91%D7%95%D7%A7%D7%A8_%D7%97%D7%93%D7%A9/41389',
    );

    expect(resolved, isA<ResolvedShow>());
    final show = resolved as ResolvedShow;
    expect(show.feed.title, 'בוקר חדש');
    expect(show.feed.author, 'eco99fm');
    expect(show.feedUrl, 'https://eco99fm.maariv.co.il/category/32');
    expect(show.matchedEpisode?.title, 'בוקר חדש - יום ה\'');
    expect(
      show.matchedEpisode?.audioUrl,
      'https://a99.mediacast.co.il/99fm/mediafiles/new_boker_full_170926.mp3?attachment=true',
    );
    expect(show.feed.episodes, hasLength(2));
    expect(
      show.feed.episodes.map((episode) => episode.title),
      contains('בוקר חדש - יום ד\''),
    );
  });

  test('Eco99fm short links follow to the same source', () async {
    final resolver = PodcastResolver(_FakeEco99Downloader());
    final resolved = await resolver.resolve(
      'https://eco99fm.page.link/p4JdXEzGtTGiroYS9',
    );

    expect(resolved, isA<ResolvedShow>());
    final show = resolved as ResolvedShow;
    expect(show.matchedEpisode, isNotNull);
    expect(show.feed.episodes, hasLength(2));
  });

  test('Eco99 category links resolve to the same stable source', () async {
    final resolver = PodcastResolver(_FakeEco99Downloader());
    final resolved = await resolver.resolve(
      'https://eco99fm.maariv.co.il/category/32',
    );

    expect(resolved, isA<ResolvedShow>());
    final show = resolved as ResolvedShow;
    expect(show.feedUrl, 'https://eco99fm.maariv.co.il/category/32');
    expect(show.feed.episodes, hasLength(2));
  });

  test('Eco99fm shared episode links keep the whole category feed', () async {
    final resolver = PodcastResolver(_FakeEco99Downloader());
    final resolved = await resolver.resolve(
      'https://eco99fm.page.link/jgEcSkgwoBJsY8yA9',
    );

    expect(resolved, isA<ResolvedShow>());
    final show = resolved as ResolvedShow;
    expect(show.matchedEpisode?.audioUrl, contains('fast_170926.mp3'));
    expect(show.feed.episodes, hasLength(2));
    expect(show.feed.episodes.first.durationMs, 123000);
  });

  test('YouTube audio stream retries when a client is rejected', () async {
    final downloader = _FakePostJsonDownloader([
      DownloadFailure('Server responded 400'),
      jsonEncode({
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {
          'title': 'Video title',
          'author': 'Channel name',
          'lengthSeconds': '123',
        },
        'streamingData': {
          'adaptiveFormats': [
            {
              'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
              'url': 'https://example.com/audio.m4a',
              'bitrate': 128000,
            },
          ],
        },
      }),
    ]);

    final stream = await YouTubeResolver(downloader).audioStream('abc123');

    expect(downloader.calls, greaterThanOrEqualTo(2));
    expect(stream.url, 'https://example.com/audio.m4a');
    expect(stream.title, 'Video title');
    expect(stream.author, 'Channel name');
    expect(stream.durationMs, 123000);
    expect(stream.userAgent, isNotEmpty);
    expect(stream.referer, 'https://www.youtube.com/watch?v=abc123');
  });

  test('library retries another YouTube stream after media 403', () async {
    final dir = await Directory.systemTemp.createTemp('dt_youtube_retry');
    addTearDown(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
    final downloader = _FakeYouTubeDownloadDownloader();
    final activity = ActivityController(FakeSystem());
    final library = LibraryController(
      store: JsonStore(Directory('${dir.path}/state')),
      saf: FakeSaf(),
      media: FakeMedia(),
      system: FakeSystem(),
      activity: activity,
      downloader: downloader,
      audioDir: '${dir.path}/audio',
      youtube: YouTubeResolver(downloader),
    );
    await Directory('${dir.path}/audio').create(recursive: true);
    await library.load();

    await library.downloadAudio('yt:abc123', title: 'YouTube video');

    expect(downloader.downloadCalls, 2);
    expect(library.tracks, hasLength(1));
    expect(library.tracks.single.title, 'Video title');
    expect(library.tracks.single.artist, 'Channel name');
    expect(library.tracks.single.artworkUrl, youTubeThumbnailUrl('abc123'));
    expect(library.tracks.single.filePath.endsWith('.m4a'), isTrue);
    expect(File(library.tracks.single.filePath).existsSync(), isTrue);
    expect(activity.tasks.single.progress, 1);
    expect(activity.tasks.single.state, AppTaskState.done);
  });

  test('shared text import starts the same direct download flow', () async {
    final dir = await Directory.systemTemp.createTemp('dt_shared_import');
    addTearDown(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
    final downloader = _FakeDirectAudioDownloader();
    final saf = FakeSaf();
    final media = FakeMedia();
    final system = FakeSystem();
    final usb = FakeUsb();
    final activity = ActivityController(system);
    await Directory('${dir.path}/settings').create(recursive: true);
    await Directory('${dir.path}/library').create(recursive: true);
    await Directory('${dir.path}/podcasts').create(recursive: true);
    await Directory('${dir.path}/audio').create(recursive: true);
    final settings = SettingsController(
      JsonStore(Directory('${dir.path}/settings')),
    );
    final library = LibraryController(
      store: JsonStore(Directory('${dir.path}/library')),
      saf: saf,
      media: media,
      system: system,
      activity: activity,
      downloader: downloader,
      audioDir: '${dir.path}/audio',
    );
    await library.load();
    final podcasts = PodcastsController(
      store: JsonStore(Directory('${dir.path}/podcasts')),
      resolver: PodcastResolver(downloader),
      library: library,
    );
    final drive = DriveController(saf: saf, usb: usb, system: system);
    final updates = UpdateController(
      store: JsonStore(Directory('${dir.path}/updates')),
      downloader: downloader,
      activity: activity,
      system: system,
      cacheDir: dir.path,
    );
    final services = AppServices(
      settings: settings,
      activity: activity,
      library: library,
      player: PlayerController(FakePlayer()),
      podcasts: podcasts,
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
      editorDrafts: EditorDraftStore(
        JsonStore(Directory('${dir.path}/editor-projects')),
      ),
      updates: updates,
    );
    final reports = <String>[];

    await services.importLinkFromText(
      'Shared from another app\nhttps://cdn.example.com/great%20mix.mp3?sig=1',
      report: (message, {required bool isError}) => reports.add(message),
    );
    for (
      var i = 0;
      i < 100 && (library.tracks.isEmpty || reports.isEmpty);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    expect(downloader.downloadCalls, 1);
    expect(downloader.downloadedUrl.toString(), contains('great%20mix.mp3'));
    expect(library.tracks, hasLength(1));
    expect(library.tracks.single.title, 'great mix');
    expect(reports.single, startsWith('Added to library:'));
  });

  group('downloader against a local server', () {
    late HttpServer server;
    late Downloader downloader;
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('dt_test');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      downloader = Downloader();
      server.listen((request) async {
        final path = request.uri.path;
        if (path == '/ok.mp3') {
          final data = List<int>.generate(200000, (i) => i & 0xFF);
          request.response.headers.contentType = ContentType('audio', 'mpeg');
          request.response.contentLength = data.length;
          request.response.add(data);
        } else if (path == '/page') {
          request.response.headers.contentType = ContentType.html;
          request.response.write('<html>nope</html>');
        } else if (path == '/feed.xml') {
          request.response.headers.contentType = ContentType(
            'application',
            'rss+xml',
            charset: 'utf-8',
          );
          request.response.add(utf8.encode(rssFixture));
        } else if (path == '/empty') {
          request.response.headers.contentType = ContentType('audio', 'mpeg');
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
    });

    tearDown(() async {
      downloader.close();
      await server.close(force: true);
      await tmp.delete(recursive: true);
    });

    Uri url(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

    test('downloads with progress and atomic rename', () async {
      final dest = '${tmp.path}/out.mp3';
      final fractions = <double>[];
      await downloader.download(
        url('/ok.mp3'),
        dest,
        onProgress: (f, _, _) => fractions.add(f),
      );
      expect(File(dest).lengthSync(), 200000);
      expect(File('$dest.part').existsSync(), isFalse);
      expect(fractions.last, 1.0);
      expect(fractions.first, lessThanOrEqualTo(fractions.last));
    });

    test('404 raises DownloadFailure and cleans up', () async {
      final dest = '${tmp.path}/missing.mp3';
      await expectLater(
        downloader.download(url('/nope'), dest),
        throwsA(isA<DownloadFailure>()),
      );
      expect(File(dest).existsSync(), isFalse);
      expect(File('$dest.part').existsSync(), isFalse);
    });

    test('HTML page is rejected', () async {
      await expectLater(
        downloader.download(url('/page'), '${tmp.path}/x.mp3'),
        throwsA(
          predicate(
            (e) => e is DownloadFailure && e.message.contains('web page'),
          ),
        ),
      );
    });

    test('empty body is rejected', () async {
      await expectLater(
        downloader.download(url('/empty'), '${tmp.path}/e.mp3'),
        throwsA(isA<DownloadFailure>()),
      );
    });

    test('cancellation aborts and removes partial file', () async {
      final dest = '${tmp.path}/cancel.mp3';
      final handle = DownloadHandle();
      final future = downloader.download(
        url('/ok.mp3'),
        dest,
        handle: handle,
        onProgress: (f, _, _) => handle.cancel(),
      );
      await expectLater(future, throwsA(isA<DownloadCancelled>()));
      expect(File(dest).existsSync(), isFalse);
      expect(File('$dest.part').existsSync(), isFalse);
    });

    test('fetchText reads UTF-8 documents', () async {
      final text = await downloader.fetchText(url('/feed.xml'));
      expect(text, contains('בוקר חדש'));
    });

    test('resolver treats an RSS URL as a show', () async {
      final resolver = PodcastResolver(downloader);
      final resolved = await resolver.resolve(url('/feed.xml').toString());
      expect(resolved, isA<ResolvedShow>());
      final show = resolved as ResolvedShow;
      expect(show.feed.title, 'בוקר חדש');
      expect(show.feed.episodes.length, 2);
    });

    test('resolver passes through direct audio URLs', () async {
      final resolver = PodcastResolver(downloader);
      final resolved = await resolver.resolve(
        'https://cdn.example.com/great%20mix.mp3',
      );
      expect(resolved, isA<ResolvedAudio>());
      expect((resolved as ResolvedAudio).suggestedTitle, 'great mix');
    });

    test('resolver accepts direct audio URLs inside shared text', () async {
      final resolver = PodcastResolver(downloader);
      final resolved = await resolver.resolve(
        'Listen to this\nhttps://cdn.example.com/great%20mix.mp3.',
      );
      expect(resolved, isA<ResolvedAudio>());
      expect((resolved as ResolvedAudio).url, contains('great%20mix.mp3'));
    });

    test('resolver rejects non-http input', () async {
      final resolver = PodcastResolver(downloader);
      await expectLater(
        resolver.resolve('not a url'),
        throwsA(isA<DownloadFailure>()),
      );
    });
    test('downloads HLS media playlists', () async {
      final segmentA = List<int>.filled(128, 1);
      final segmentB = List<int>.filled(256, 2);
      server.close(force: true);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        switch (request.uri.path) {
          case '/master.m3u8':
            request.response.headers.contentType = ContentType(
              'application',
              'vnd.apple.mpegurl',
            );
            request.response.write('''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Dubbed",DEFAULT=NO,URI="dub.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English Original",DEFAULT=YES,URI="media.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=128000,AUDIO="audio"
media.m3u8
''');
          case '/media.m3u8':
            request.response.headers.contentType = ContentType(
              'application',
              'vnd.apple.mpegurl',
            );
            request.response.write('''
#EXTM3U
#EXT-X-TARGETDURATION:10
#EXTINF:10,
seg-a.ts
#EXTINF:10,
seg-b.ts
#EXT-X-ENDLIST
''');
          case '/seg-a.ts':
            request.response.add(segmentA);
          case '/seg-b.ts':
            request.response.add(segmentB);
          default:
            request.response.statusCode = 404;
        }
        await request.response.close();
      });

      final dest = '${tmp.path}/hls.ts';
      final fractions = <double>[];
      await downloader.downloadHls(
        url('/master.m3u8'),
        dest,
        onProgress: (f, _, _) => fractions.add(f),
      );

      expect(File(dest).readAsBytesSync(), [...segmentA, ...segmentB]);
      expect(File('$dest.part').existsSync(), isFalse);
      expect(fractions.last, 1.0);
    });
  });

  test('rfc822 date variants', () {
    expect(
      parseRfc822('Tue, 09 Jun 2026 08:30:15 +0000'),
      DateTime.utc(2026, 6, 9, 8, 30, 15),
    );
    expect(parseRfc822('9 Jun 26'), DateTime.utc(2026, 6, 9));
    expect(parseRfc822('garbage'), isNull);
  });

  test('jsonDecode sanity for oEmbed-style payloads', () {
    final map =
        jsonDecode('{"title":"בוקר חדש | Episode"}') as Map<String, dynamic>;
    expect(map['title'], contains('בוקר'));
  });
}

class _FakePostJsonDownloader extends Downloader {
  _FakePostJsonDownloader(this.responses);

  final List<Object> responses;
  var calls = 0;

  @override
  Future<String> postJson(
    Uri url,
    Map<String, dynamic> body, {
    String? userAgent,
    Map<String, String> headers = const {},
  }) async {
    final index = calls++;
    final response =
        responses[index < responses.length ? index : responses.length - 1];
    if (response is DownloadFailure) throw response;
    return response as String;
  }
}

class _FakeYouTubeDownloadDownloader extends Downloader {
  var postCalls = 0;
  var downloadCalls = 0;

  @override
  Future<String> postJson(
    Uri url,
    Map<String, dynamic> body, {
    String? userAgent,
    Map<String, String> headers = const {},
  }) async {
    postCalls++;
    return jsonEncode({
      'playabilityStatus': {'status': 'OK'},
      'videoDetails': {
        'title': 'Video title',
        'author': 'Channel name',
        'lengthSeconds': '123',
      },
      'streamingData': {
        'adaptiveFormats': [
          {
            'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
            'url': 'https://example.com/first.m4a',
            'bitrate': 128000,
          },
          {
            'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
            'url': 'https://example.com/second.m4a',
            'bitrate': 96000,
          },
        ],
      },
    });
  }

  @override
  Future<void> download(
    Uri url,
    String destPath, {
    DownloadHandle? handle,
    Map<String, String> headers = const {},
    void Function(double fraction, int receivedBytes, int? totalBytes)?
    onProgress,
  }) async {
    downloadCalls++;
    expect(headers['origin'], isNull);
    expect(headers['accept-encoding'], 'identity');
    if (downloadCalls == 1) {
      throw DownloadFailure('Server responded 403');
    }
    await File(destPath).writeAsBytes(List.filled(1000, 1));
    onProgress?.call(1, 1000, 1000);
  }

  @override
  Future<void> downloadInChunks(
    Uri url,
    String destPath, {
    DownloadHandle? handle,
    Map<String, String> headers = const {},
    int chunkBytes = 4 * 1024 * 1024,
    void Function(double fraction, int receivedBytes, int? totalBytes)?
    onProgress,
  }) => download(
    url,
    destPath,
    handle: handle,
    headers: headers,
    onProgress: onProgress,
  );
}

class _FakeDirectAudioDownloader extends Downloader {
  var downloadCalls = 0;
  Uri? downloadedUrl;

  @override
  Future<void> download(
    Uri url,
    String destPath, {
    DownloadHandle? handle,
    Map<String, String> headers = const {},
    void Function(double fraction, int receivedBytes, int? totalBytes)?
    onProgress,
  }) async {
    downloadCalls++;
    downloadedUrl = url;
    await File(destPath).writeAsBytes(List.filled(1000, 1));
    onProgress?.call(1, 1000, 1000);
  }
}

class _FakeYouTubeFeedDownloader extends Downloader {
  @override
  Future<String> fetchText(Uri url, {int maxBytes = 8 * 1024 * 1024}) async {
    if (url.path == '/feeds/videos.xml') {
      return '''
<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015"
      xmlns:media="http://search.yahoo.com/mrss/">
  <yt:channelId>UCabc</yt:channelId>
  <title>Channel name</title>
  <author><name>Creator</name></author>
  <entry>
    <yt:videoId>abc123DEF45</yt:videoId>
    <title>Video title</title>
    <published>2026-06-09T05:00:00+00:00</published>
    <media:description>Video description</media:description>
  </entry>
</feed>
''';
    }
    if (url.path == '/channel/UCabc/videos') {
      return r'''
{"avatar":{"thumbnails":[{"url":"https://yt3.ggpht.com/channel-avatar","width":88}]}},
{"videoRenderer":{"videoId":"abc123DEF45","lengthText":{"simpleText":"1:05"}}}
''';
    }
    throw DownloadFailure('Unexpected URL $url');
  }
}

class _FakeEco99Downloader extends Downloader {
  @override
  Future<int?> probeMp3Duration(Uri url) async => 123000;

  @override
  Future<Uri> resolveRedirect(Uri url) async =>
      url.path.contains('jgEcSkgwoBJsY8yA9')
      ? Uri.parse(
          'https://eco99fm.maariv.co.il/program/%D7%98%D7%9C_%D7%95%D7%90%D7%91%D7%99%D7%A2%D7%93/41382',
        )
      : Uri.parse('https://eco99fm.maariv.co.il/playlist/15634?referral');

  @override
  Future<String> fetchText(Uri url, {int maxBytes = 8 * 1024 * 1024}) async {
    if (url.path == '/api/v1/public/programs/program/41389') {
      return jsonEncode({
        'item': {
          'name': 'בוקר חדש - יום ה\'',
          'download_url':
              'https://a99.mediacast.co.il/99fm/mediafiles/new_boker_full_170926.mp3?attachment=true',
          'insert_date': '2026-09-17T08:17:00.000Z',
          'original_category_id': 32,
          'image_url': 'https://eco99fm.maariv.co.il/program.png',
        },
      });
    }
    if (url.path == '/api/v1/public/programs/program/41382') {
      return jsonEncode({
        'item': {
          'name': 'צום ומצפן - 17.9.26',
          'download_url':
              'https://a99.mediacast.co.il/99fm/mediafiles/fast_170926.mp3?attachment=true',
          'insert_date': '2026-09-17T04:42:00.000Z',
          'original_category_id': '31',
          'image_url': 'https://eco99fm.maariv.co.il/program.png',
        },
      });
    }
    if (url.path == '/api/v1/public/programs') {
      return jsonEncode({
        'programs': [
          {
            'name': 'בוקר חדש - יום ה\'',
            'original_category_id': 32,
            'download_url':
                'https://a99.mediacast.co.il/99fm/mediafiles/new_boker_full_170926.mp3?attachment=true',
            'insert_date': '2026-09-17T08:17:00.000Z',
          },
          {
            'name': 'בוקר חדש - יום ד\'',
            'download_url':
                'https://a99.mediacast.co.il/99fm/mediafiles/new_boker_full_160926.mp3?attachment=true',
            'insert_date': '2026-09-16T08:17:00.000Z',
          },
        ],
      });
    }
    if (url.path == '/api/v1/public/playlist/15634') {
      return jsonEncode({
        'item': {
          'name_he': 'בוקר חדש - 17.9.26',
          'url':
              'https://a99.livecdn.biz/99fm/mediafiles/new_boker_full_music_170926.mp3',
          'publish_date': '2026-09-27T06:30:00.000Z',
          'image': 'https://eco99fm.maariv.co.il/playlist.png',
        },
      });
    }
    throw DownloadFailure('Unexpected URL $url');
  }
}

class _FakeYouTubeSearchDownloader extends Downloader {
  @override
  Future<String> fetchText(Uri url, {int maxBytes = 8 * 1024 * 1024}) async {
    expect(url.host, 'www.youtube.com');
    expect(url.path, '/results');
    expect(url.queryParameters['search_query'], 'drive');
    return r'''
{"channelRenderer":{"channelId":"UC1234567890abcdefghi","title":{"simpleText":"Drive Channel"},"thumbnail":{"thumbnails":[{"url":"https://yt3.ggpht.com/avatar"}]}}}
''';
  }
}
