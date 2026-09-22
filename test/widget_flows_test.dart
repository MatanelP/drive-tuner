import 'dart:io';

import 'package:drive_tuner/src/app.dart';
import 'package:drive_tuner/src/controllers/controllers.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:drive_tuner/src/net/rss.dart';
import 'package:drive_tuner/src/ui/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'audio_core_test.dart' show mp3File;
import 'fakes.dart';

void main() {
  late AppServices services;
  late Directory tmp;
  late FakeSaf saf;
  late FakeUsb usb;

  // Real file/network I/O does not progress inside the FakeAsync test zone,
  // so service construction, file seeding, and waits on background work are
  // wrapped in tester.runAsync.
  Future<void> init(WidgetTester tester) async {
    final built = (await tester.runAsync(buildFakeServices))!;
    services = built.$1;
    tmp = built.$2;
    saf = built.$3;
    usb = built.$4;
  }

  tearDown(() async {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<Track> seedTrack(
    WidgetTester tester,
    String id, {
    String title = 'Morning Mix',
    String artist = 'Radio',
    String? originUrl,
    int durationMs = 1300,
    DateTime? originPublishedAt,
  }) async {
    return (await tester.runAsync(() async {
      final path = '${tmp.path}/audio/$id.mp3';
      await File(path).writeAsBytes(mp3File(50));
      final track = Track(
        id: id,
        filePath: path,
        title: title,
        artist: artist,
        durationMs: durationMs,
        sizeBytes: File(path).lengthSync(),
        originUrl: originUrl,
        originPublishedAt: originPublishedAt,
      );
      services.library.tracks.add(track);
      return track;
    }))!;
  }

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(DriveTunerApp(services: services));
    await tester.pumpAndSettle();
  }

  /// Lets real async work progress until [done] is true, pumping frames.
  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(done(), isTrue, reason: 'condition not reached in time');
    await tester.pumpAndSettle();
  }

  /// Drains snackbar/undo timers so no timers are pending at test end.
  Future<void> drainTimers(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 12));
    await tester.pumpAndSettle();
  }

  testWidgets('shell navigates across all three tabs', (tester) async {
    await init(tester);
    await pumpApp(tester);
    expect(find.text('Your library is empty'), findsOneWidget);

    await tester.tap(find.text('Sources (0)'));
    await tester.pumpAndSettle();
    expect(find.text('No sources yet'), findsOneWidget);

    await tester.tap(find.text('Transfer'));
    await tester.pumpAndSettle();
    expect(find.text('No USB drive connected'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Connect a USB drive to start'),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Nothing queued yet'), findsOneWidget);
    expect(find.text('Connect a USB drive to start'), findsOneWidget);

    await tester.tap(find.text('Drive'));
    await tester.pumpAndSettle();
    expect(find.text('No drive connected'), findsOneWidget);
  });

  testWidgets('unknown media length stays visible', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: MediaLength(null))),
      ),
    );

    expect(find.text('--:--'), findsOneWidget);
    expect(find.byTooltip('Length unavailable'), findsOneWidget);
  });

  testWidgets('import sheet validates empty input', (tester) async {
    await init(tester);
    await pumpApp(tester);
    await tester.tap(find.text('Add audio').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fetch from link'));
    await tester.pumpAndSettle();
    expect(find.text('Paste a link first'), findsOneWidget);
  });

  testWidgets('sheet insets include navigation bar padding', (tester) async {
    await init(tester);
    late EdgeInsets insets;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          viewPadding: EdgeInsets.only(bottom: 36, left: 4, right: 6),
        ),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(
            builder: (context) {
              insets = sheetInsets(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(insets.left, 24);
    expect(insets.right, 26);
    expect(insets.bottom, 60);
  });

  testWidgets('add source sheet lets user choose source type', (tester) async {
    await init(tester);
    await pumpApp(tester);

    await tester.tap(find.text('Sources (0)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add source').first);
    await tester.pumpAndSettle();

    expect(find.text('Source type'), findsOneWidget);
    expect(find.text('All sources'), findsOneWidget);

    await tester.tap(find.text('All sources'));
    await tester.pumpAndSettle();
    expect(find.text('YouTube'), findsOneWidget);
    expect(find.text('Spotify'), findsOneWidget);

    await tester.tap(find.text('YouTube').last);
    await tester.pumpAndSettle();
    expect(find.text('YouTube'), findsOneWidget);
  });

  testWidgets('usb attach switches to transfer tab', (tester) async {
    await init(tester);
    await pumpApp(tester);
    expect(find.text('Your library is empty'), findsOneWidget);

    usb.controller.add(true);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();

    expect(find.text('USB drive detected'), findsOneWidget);
    expect(find.textContaining('mounting'), findsOneWidget);
  });

  testWidgets('usb attach waits before restored drive becomes active', (
    tester,
  ) async {
    await init(tester);
    saf.drive = UsbDriveInfo(
      rootUri: 'usb://root',
      name: 'SANDISK',
      totalBytes: 32 << 30,
      freeBytes: 16 << 30,
    );
    saf.restoreNullCount = 1;
    await pumpApp(tester);

    usb.controller.add(true);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(find.text('USB drive detected'), findsOneWidget);

    await waitFor(tester, () => services.drive.drive != null);
    expect(find.text('SANDISK'), findsOneWidget);
  });

  testWidgets('pending shared text is imported through shell', (tester) async {
    await init(tester);
    (services.share as FakeShare).pendingText = 'not a url';
    await pumpApp(tester);
    await tester.pumpAndSettle();

    expect(find.text('Enter a valid http(s) link'), findsOneWidget);
  });

  testWidgets('library selection queues tracks for transfer', (tester) async {
    await init(tester);
    await seedTrack(tester, 't1');
    await seedTrack(tester, 't2', title: 'Second Song');
    await pumpApp(tester);

    expect(find.text('Morning Mix'), findsOneWidget);
    expect(find.byTooltip('Length 0:01'), findsWidgets);
    await tester.longPress(find.text('Morning Mix'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);

    await tester.tap(find.text('Transfer'));
    await tester.pumpAndSettle();
    expect(find.text('Morning Mix'), findsOneWidget); // in queue card
    expect(find.textContaining('1 track'), findsWidgets);
  });

  testWidgets('connected drive enables sync and completes it', (tester) async {
    await init(tester);
    saf.drive = UsbDriveInfo(
      rootUri: 'usb://root',
      name: 'SANDISK',
      totalBytes: 32 << 30,
      freeBytes: 16 << 30,
    );
    await tester.runAsync(services.drive.refresh);
    final track = await seedTrack(tester, 't1');
    services.library.select(track.id);

    await pumpApp(tester);
    await tester.tap(find.text('Transfer'));
    await tester.pumpAndSettle();

    expect(find.text('SANDISK'), findsOneWidget);
    expect(find.textContaining('free'), findsWidgets);

    await tester.scrollUntilVisible(
      find.textContaining('Sync 1 track'),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.textContaining('Sync 1 track'));
    await waitFor(
      tester,
      () => services.transfer.phase == TransferPhase.finished,
    );

    expect(saf.copied.single.$1, 'Radio - Morning Mix.mp3');
    expect(services.library.tracks.single.status, TrackStatus.onDrive);
    await tester.scrollUntilVisible(
      find.text('Sync complete'),
      -120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Sync complete'), findsOneWidget);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing queued yet'), findsOneWidget);
  });

  testWidgets('tag editor updates a track', (tester) async {
    await init(tester);
    await seedTrack(tester, 't1');
    await pumpApp(tester);

    await tester.tap(find.byTooltip('Track options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit tags'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'Title'),
      'Renamed Track',
    );
    await tester.tap(find.text('Save tags'));
    await waitFor(
      tester,
      () => services.library.tracks.single.title == 'Renamed Track',
    );

    expect(find.text('Renamed Track'), findsWidgets);
    await drainTimers(tester);
  });

  testWidgets('delete offers undo and restores', (tester) async {
    await init(tester);
    await seedTrack(tester, 't1');
    await pumpApp(tester);

    await tester.tap(find.byTooltip('Track options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last); // confirm dialog
    await tester.pumpAndSettle();

    expect(services.library.tracks, isEmpty);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(services.library.tracks.length, 1);
    await drainTimers(tester);
  });

  testWidgets('deleting a downloaded episode makes it downloadable again', (
    tester,
  ) async {
    await init(tester);
    const feedUrl = 'https://example.com/show.xml';
    const episodeUrl = 'https://example.com/e1.mp3';
    const episode = FeedEpisode(
      title: 'Episode one',
      audioUrl: episodeUrl,
      durationMs: 65000,
    );
    services.podcasts.feeds[feedUrl] = const Feed(
      title: 'Test Source',
      episodes: [episode],
    );
    services.podcasts.shows.add(
      const PodcastShow(
        feedUrl: feedUrl,
        name: 'Test Source',
        downloadedEpisodeUrls: {episodeUrl},
      ),
    );
    await seedTrack(
      tester,
      'episode-one',
      title: 'Episode one',
      originUrl: episodeUrl,
    );
    await pumpApp(tester);

    await tester.tap(find.byTooltip('Track options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();

    expect(services.library.tracks, isEmpty);
    expect(
      services.podcasts.shows.single.downloadedEpisodeUrls,
      isNot(contains(episodeUrl)),
    );

    await tester.tap(find.text('Sources (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test Source'));
    await tester.pumpAndSettle();

    expect(find.text('Episode one'), findsOneWidget);
    expect(find.byTooltip('Length 1:05'), findsOneWidget);
    expect(find.byTooltip('Download episode'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsNothing);
    await drainTimers(tester);
  });

  testWidgets('source derives YouTube length, checkmark, and Hebrew bidi', (
    tester,
  ) async {
    await init(tester);
    const feedUrl =
        'https://www.youtube.com/feeds/videos.xml?channel_id=UCtest';
    const episode = FeedEpisode(
      title: 'פרק ראשון 2026',
      audioUrl: 'yt:D4A6-WuEx8I',
    );
    services.podcasts.feeds[feedUrl] = const Feed(
      title: 'ערוץ בדיקה 12',
      author: 'יוצר ישראלי',
      episodes: [episode],
    );
    services.podcasts.shows.add(
      const PodcastShow(
        feedUrl: feedUrl,
        name: 'ערוץ בדיקה 12',
        author: 'יוצר ישראלי',
      ),
    );
    await seedTrack(
      tester,
      'youtube-hebrew',
      title: episode.title,
      artist: 'ערוץ בדיקה 12',
      originUrl: 'https://www.youtube.com/watch?v=D4A6-WuEx8I',
    );
    await pumpApp(tester);

    await tester.tap(find.text('Sources (1)'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 saved'), findsOneWidget);

    final channelText = tester.widget<Text>(find.text('ערוץ בדיקה 12'));
    expect(channelText.textDirection, TextDirection.rtl);
    final sourceMeta = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(MetaText),
            matching: find.byType(Text),
          ),
        )
        .map((text) => text.data ?? '')
        .join();
    expect(sourceMeta, contains('\u2068יוצר ישראלי\u2069'));

    await tester.tap(find.text('ערוץ בדיקה 12'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Length 0:01'), findsOneWidget);
    expect(find.byTooltip('In your library'), findsOneWidget);
    expect(find.byTooltip('Download episode'), findsNothing);
    final episodeText = tester.widget<Text>(find.text(episode.title));
    expect(episodeText.textDirection, TextDirection.rtl);
    expect(tester.takeException(), isNull);
  });

  testWidgets('YouTube checkmarks require the exact video ID', (tester) async {
    await init(tester);
    const feedUrl =
        'https://www.youtube.com/feeds/videos.xml?channel_id=UCidentity';
    const downloadedEpisode = FeedEpisode(
      title: 'Repeated episode title',
      audioUrl: 'yt:fullVideo01',
    );
    const otherEpisode = FeedEpisode(
      title: 'Repeated episode title',
      audioUrl: 'yt:shortCopy01',
    );
    const show = PodcastShow(
      feedUrl: feedUrl,
      name: 'Test channel',
      author: 'Creator',
    );
    services.podcasts.feeds[feedUrl] = const Feed(
      title: 'Test channel',
      author: 'Creator',
      episodes: [downloadedEpisode, otherEpisode],
    );
    services.podcasts.shows.add(show);
    await seedTrack(
      tester,
      'youtube-exact-id',
      title: downloadedEpisode.title,
      artist: show.name,
      originUrl: downloadedEpisode.audioUrl,
    );
    await pumpApp(tester);

    expect(services.podcasts.downloadedEpisodeCount(show), 1);
    await tester.tap(find.text('Sources (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(show.name));
    await tester.pumpAndSettle();

    expect(find.byTooltip('In your library'), findsOneWidget);
    expect(find.byTooltip('Download episode'), findsOneWidget);
    expect(find.byTooltip('Length 0:01'), findsOneWidget);
    expect(find.byTooltip('Length unavailable'), findsOneWidget);
  });

  testWidgets('same-titled source episodes use date and length identity', (
    tester,
  ) async {
    await init(tester);
    const feedUrl = 'https://example.com/duplicate.xml';
    final olderDate = DateTime.utc(2026, 9, 16, 8);
    final newerDate = DateTime.utc(2026, 9, 17, 8);
    final downloaded = FeedEpisode(
      title: 'Repeated episode',
      audioUrl: 'https://example.com/old.mp3',
      durationMs: 65000,
      publishedAt: olderDate,
    );
    final other = FeedEpisode(
      title: 'Repeated episode',
      audioUrl: 'https://example.com/new.mp3',
      durationMs: 70000,
      publishedAt: newerDate,
    );
    const show = PodcastShow(
      feedUrl: feedUrl,
      name: 'Duplicate source',
      author: 'Radio',
    );
    services.podcasts.feeds[feedUrl] = Feed(
      title: show.name,
      author: show.author,
      episodes: [downloaded, other],
    );
    services.podcasts.shows.add(show);
    await seedTrack(
      tester,
      'duplicate-episode',
      title: downloaded.title,
      artist: show.name,
      durationMs: downloaded.durationMs!,
      originPublishedAt: downloaded.publishedAt,
    );
    await pumpApp(tester);

    expect(services.podcasts.downloadedEpisodeCount(show), 1);
    await tester.tap(find.text('Sources (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(show.name));
    await tester.pumpAndSettle();
    expect(find.byTooltip('In your library'), findsOneWidget);
    expect(find.byTooltip('Download episode'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading sources repairs duplicate YouTube channels', (
    tester,
  ) async {
    await init(tester);
    await seedTrack(tester, 'duplicate-a', originUrl: 'yt:videoA');
    await seedTrack(tester, 'duplicate-b', originUrl: 'yt:videoB');
    final older = DateTime.utc(2026, 1, 1);
    final newer = DateTime.utc(2026, 2, 1);
    await tester.runAsync(() async {
      await services.podcasts.store.write('podcasts', [
        PodcastShow(
          feedUrl:
              'https://www.youtube.com/feeds/videos.xml?channel_id=UCduplicate',
          name: 'Duplicate channel',
          author: 'Creator',
          lastSeenEpisodeDate: older,
          downloadedEpisodeUrls: const {'yt:videoA'},
        ).toJson(),
        PodcastShow(
          feedUrl:
              'https://youtube.com/feeds/videos.xml?extra=1&channel_id=UCduplicate',
          name: 'Duplicate channel',
          author: 'Creator',
          artworkUrl: 'https://example.com/channel.jpg',
          lastSeenEpisodeDate: newer,
          downloadedEpisodeUrls: const {'yt:videoB'},
        ).toJson(),
      ]);
      await services.podcasts.load();
    });

    expect(services.podcasts.shows, hasLength(1));
    final repaired = services.podcasts.shows.single;
    expect(repaired.lastSeenEpisodeDate, newer);
    expect(repaired.artworkUrl, 'https://example.com/channel.jpg');
    expect(repaired.downloadedEpisodeUrls, {'yt:videoA', 'yt:videoB'});
    final persisted =
        (await tester.runAsync(() => services.podcasts.store.read('podcasts')))!
            as List;
    expect(persisted, hasLength(1));
  });

  testWidgets('Spotify and Eco99 sources remain independent', (tester) async {
    await init(tester);
    const ecoFeed = 'https://eco99fm.maariv.co.il/category/41389';
    const spotifyFeed = 'https://feeds.example.com/eco99-boker.xml';
    final feed = Feed(
      title: 'Boker Hadash',
      author: 'eco99fm',
      episodes: const [],
    );

    final eco = (await tester.runAsync(
      () => services.podcasts.addShow(ecoFeed, feed),
    ))!;
    await tester.runAsync(() => services.podcasts.addShow(spotifyFeed, feed));

    expect(services.podcasts.shows, hasLength(2));
    await tester.runAsync(() => services.podcasts.removeShow(eco));
    expect(services.podcasts.shows, hasLength(1));
    expect(services.podcasts.shows.single.feedUrl, spotifyFeed);
  });

  testWidgets('drive browser lists and deletes files', (tester) async {
    await init(tester);
    saf.drive = UsbDriveInfo(
      rootUri: 'usb://root',
      name: 'SANDISK',
      totalBytes: 32 << 30,
      freeBytes: 16 << 30,
    );
    saf.entries.addAll(const [
      DriveEntry(uri: 'usb://music', name: 'MUSIC', isDirectory: true),
      DriveEntry(
        uri: 'usb://a.mp3',
        name: 'a.mp3',
        isDirectory: false,
        sizeBytes: 12345,
      ),
    ]);
    await tester.runAsync(services.drive.refresh);
    await pumpApp(tester);

    await tester.tap(find.text('Drive'));
    await tester.pumpAndSettle();
    expect(find.text('MUSIC'), findsOneWidget);
    expect(find.text('a.mp3'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete from drive'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('a.mp3'), findsNothing);
    await drainTimers(tester);
  });

  testWidgets('settings keeps update check action in its tile', (tester) async {
    await init(tester);
    await pumpApp(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(services.settings.settings.themeMode, ThemeModeSetting.dark);

    final updatesTile = find.byKey(const Key('appUpdatesTile'));
    final checkButton = find.byKey(const Key('checkForUpdatesButton'));
    await tester.scrollUntilVisible(
      updatesTile,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Check for updates'), findsNothing);
    expect(find.text('Check'), findsOneWidget);
    expect(
      tester.getRect(updatesTile).contains(tester.getRect(checkButton).center),
      isTrue,
    );

    final aboutDescription = find.byKey(const Key('aboutDescription'));
    final aboutVersion = find.byKey(const Key('aboutVersion'));
    await tester.scrollUntilVisible(
      aboutVersion,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Fetch, forge, and flash your audio — no PC needed.'),
      findsOneWidget,
    );
    expect(
      tester.getRect(aboutVersion).top,
      greaterThan(tester.getRect(aboutDescription).bottom),
    );
  });
}
