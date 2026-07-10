import 'dart:async';
import 'dart:io';

import 'package:drive_tuner/src/audio/mp3.dart' as mp3;
import 'package:drive_tuner/src/app.dart';
import 'package:drive_tuner/src/controllers/controllers.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:drive_tuner/src/ui/trim_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'audio_core_test.dart' show mp3File;
import 'fakes.dart';

void main() {
  late AppServices services;
  late Directory tmp;
  late FakeMedia media;

  Future<void> init(WidgetTester tester) async {
    final built = (await tester.runAsync(buildFakeServices))!;
    services = built.$1;
    tmp = built.$2;
    media = services.media as FakeMedia;
  }

  tearDown(() {
    trimAnalysisTimeout = const Duration(seconds: 8);
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> openEditor(
    WidgetTester tester, {
    bool settle = true,
    int frames = 50,
  }) async {
    await tester.runAsync(() async {
      final path = '${tmp.path}/audio/t1.mp3';
      final bytes = mp3File(frames);
      await File(path).writeAsBytes(bytes);
      final info = mp3.inspectMp3(bytes)!;
      services.library.tracks.add(
        Track(
          id: 't1',
          filePath: path,
          title: 'Long Podcast',
          artist: 'Radio',
          durationMs: info.durationMs,
          sizeBytes: File(path).lengthSync(),
        ),
      );
    });
    await tester.pumpWidget(DriveTunerApp(services: services));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Track options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trim & split'));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      // Fixed-duration pumps: keep the fake clock under the analysis
      // timeout so the "analyzing" state stays observable.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
  }

  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(done(), isTrue);
  }

  testWidgets('editor shows waveform and silence chips on success', (
    tester,
  ) async {
    await init(tester);
    // 10s envelope: loud, 1s silence in the middle, loud.
    media.envelopeOverride = () async => [
      ...List.filled(45, -10.0),
      ...List.filled(10, -50.0),
      ...List.filled(45, -10.0),
    ];
    await openEditor(tester);

    expect(find.text('Trim & split'), findsOneWidget);
    expect(find.text('Manual split'), findsOneWidget);
    expect(find.text('Add split point'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('silence point'),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.textContaining('silence point'), findsOneWidget);
    expect(find.text('0:05'), findsWidgets); // split chip at silence midpoint
    expect(find.textContaining('Trim to'), findsOneWidget);
    expect(find.text('Reading audio…'), findsNothing);
  });

  testWidgets('slow analysis shows retry without restarting the scan', (
    tester,
  ) async {
    await init(tester);
    trimAnalysisTimeout = const Duration(seconds: 2);
    final analysis = Completer<List<double>>();
    var calls = 0;
    media.envelopeOverride = () {
      calls++;
      return analysis.future;
    };
    await openEditor(tester, settle: false);

    // Trimming is available immediately while analysis runs.
    expect(
      find.textContaining('you can already trim by time', skipOffstage: false),
      findsOneWidget,
    );
    expect(find.textContaining('Trim to', skipOffstage: false), findsOneWidget);
    expect(
      find.textContaining('Loading waveform', skipOffstage: false),
      findsOneWidget,
    );
    expect(
      find.byType(CircularProgressIndicator, skipOffstage: false),
      findsWidgets,
    );

    // Past the soft timeout the scan is still running and Retry keeps waiting
    // for that same native operation instead of starting from zero.
    await tester.pump(const Duration(seconds: 3));
    expect(find.textContaining('Still analyzing'), findsWidgets);
    expect(find.text('Retry'), findsWidgets);
    await tester.tap(find.text('Retry').first);
    await tester.pump();
    expect(calls, 1);

    analysis.complete([
      ...List.filled(45, -10.0),
      ...List.filled(10, -50.0),
      ...List.filled(45, -10.0),
    ]);
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.textContaining('silence point'),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.textContaining('silence point'), findsOneWidget);
    expect(calls, 1);
  });

  testWidgets('analysis failure still allows trimming by time', (tester) async {
    await init(tester);
    media.envelopeOverride = () async => throw Exception('decoder stalled');
    await openEditor(tester);

    expect(find.textContaining('Waveform analysis failed'), findsOneWidget);
    expect(find.text('Retry'), findsWidgets);
    await tester.scrollUntilVisible(
      find.textContaining('Silence detection is unavailable'),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    expect(
      find.textContaining('Silence detection is unavailable'),
      findsOneWidget,
    );
    expect(find.textContaining('Trim to'), findsOneWidget);
  });

  testWidgets('time dialog set trims a real mp3 without crashing', (
    tester,
  ) async {
    await init(tester);
    media.envelopeOverride = () async => List.filled(100, -10.0);
    await openEditor(tester, frames: 120);

    await tester.tap(find.text('0:03').last); // End time.
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Hours'), '0');
    await tester.enterText(find.widgetWithText(TextField, 'Min'), '0');
    await tester.enterText(find.widgetWithText(TextField, 'Sec'), '1');
    await tester.tap(find.text('Set'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Trim to 0:01'), findsOneWidget);
    await tester.tap(find.textContaining('Trim to 0:01'));
    await tester.pump();
    await waitFor(
      tester,
      () => services.library.tracks.single.durationMs == 1000,
    );

    expect(services.library.tracks.single.durationMs, 1000);
    expect(File(services.library.tracks.single.filePath).existsSync(), isTrue);
  });

  testWidgets('manual split adds a point and splits a real mp3', (
    tester,
  ) async {
    await init(tester);
    media.envelopeOverride = () async => List.filled(120, -10.0);
    await openEditor(tester, frames: 120);

    await tester.scrollUntilVisible(
      find.byKey(const Key('manualSplitAddButton')),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    await Scrollable.ensureVisible(
      tester.element(find.byKey(const Key('manualSplitAddButton'))),
      alignment: 0.5,
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('manualSplitAddButton')));
    await tester.pump();
    expect(find.text('Split into 2 parts'), findsOneWidget);

    await tester.tap(find.byKey(const Key('manualSplitApplyButton')));
    await tester.pump();
    await waitFor(tester, () => services.library.tracks.length == 2);

    expect(services.library.tracks.length, 2);
    expect(
      services.library.tracks.every(
        (track) => File(track.filePath).existsSync(),
      ),
      isTrue,
    );
    expect(
      services.library.tracks.map((track) => track.title),
      everyElement(contains('Part')),
    );
  });
}
