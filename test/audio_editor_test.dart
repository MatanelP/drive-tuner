import 'dart:async';
import 'dart:io';

import 'package:drive_tuner/src/controllers/controllers.dart';
import 'package:drive_tuner/src/data/store.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:drive_tuner/src/editor/models.dart';
import 'package:drive_tuner/src/editor/render_spec.dart';
import 'package:drive_tuner/src/platform/gateways.dart';
import 'package:drive_tuner/src/theme/theme.dart';
import 'package:drive_tuner/src/ui/audio_editor.dart';
import 'package:drive_tuner/src/ui/editor_waveform.dart';
import 'package:drive_tuner/src/ui/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  late AppServices services;
  late Directory temp;
  late FakeMedia media;
  late FakePlayer playerGateway;
  late File sourceFile;

  setUp(() async {
    final built = await buildFakeServices(
      onPlayerCreated: (player) => playerGateway = player,
    );
    services = built.$1;
    temp = built.$2;
    media = services.media as FakeMedia;
    sourceFile = File('${temp.path}/audio/podcast.mp3');
    await sourceFile.writeAsBytes(List.filled(1000, 7));
    services.library.tracks.add(
      Track(
        id: 'editor-track',
        filePath: sourceFile.path,
        title: 'A careful edit',
        artist: 'DriveTuner Radio',
        album: 'Field recordings',
        durationMs: 60000,
        sizeBytes: 4000000,
      ),
    );
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpEditor(
    WidgetTester tester, {
    Size size = const Size(430, 900),
    bool settle = true,
  }) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      AppScope(
        services: services,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: const AudioEditorScreen(trackId: 'editor-track'),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  Future<void> enableAdvancedTools() => services.settings.update(
    services.settings.settings.copyWith(showAdvancedEditorTools: true),
  );

  Future<void> setSelectionBoundary(
    WidgetTester tester,
    Key key,
    String timestamp,
  ) async {
    await tester.scrollUntilVisible(
      find.byKey(key),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), timestamp);
    await tester.tap(find.text('Set'));
    await tester.pumpAndSettle();
  }

  Future<void> setSelectionStart(WidgetTester tester, String timestamp) =>
      setSelectionBoundary(
        tester,
        const Key('audioEditorSelectionIn'),
        timestamp,
      );

  Future<void> setSelectionEnd(WidgetTester tester, String timestamp) =>
      setSelectionBoundary(
        tester,
        const Key('audioEditorSelectionOut'),
        timestamp,
      );

  Future<void> tapTool(WidgetTester tester, String label) async {
    await tester.scrollUntilVisible(
      find.text(label),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(find.text(label)),
      alignment: 0.55,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pump();
  }

  Future<void> waitForRenderCount(WidgetTester tester, int count) async {
    for (var i = 0; i < 80 && media.renderedProjects.length < count; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(media.renderedProjects, hasLength(count));
  }

  Future<void> waitForPlayCount(WidgetTester tester, int count) async {
    for (var i = 0; i < 80 && playerGateway.playCalls.length < count; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(playerGateway.playCalls, hasLength(count));
  }

  Future<Track> exportEditor(WidgetTester tester) async {
    final expectedTracks = services.library.tracks.length + 1;
    await tester.tap(find.byKey(const Key('audioEditorExportButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('audioEditorStartExportButton')));
    await tester.pump();
    for (
      var i = 0;
      i < 100 && services.library.tracks.length < expectedTracks;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(services.library.tracks, hasLength(expectedTracks));
    return services.library.tracks.first;
  }

  Future<EditorProject> waitForDraft(
    WidgetTester tester,
    bool Function(EditorProject project) matches,
  ) async {
    for (var i = 0; i < 50; i++) {
      final project = services.editorDrafts.readProject('editor-track');
      if (project != null && matches(project)) return project;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    fail('Editor draft did not reach the expected state');
  }

  Future<void> seedDraft({
    ClipEffects effects = const ClipEffects(),
    List<int> markersMs = const [],
  }) => services.editorDrafts.saveProject(
    'editor-track',
    EditorProject(
      id: 'editor-editor-track',
      name: 'A careful edit',
      sources: [
        EditorSource(
          id: 'source-editor-track',
          path: sourceFile.path,
          durationMs: 60000,
          sampleRateHz: 44100,
          channels: 2,
          sizeBytes: 4000000,
          fingerprint: '${sourceFile.path}|4000000|60000',
        ),
      ],
      clips: [
        TimelineClip(
          id: 'clip-0',
          sourceId: 'source-editor-track',
          sourceStartMs: 0,
          sourceEndMs: 60000,
          effects: effects,
        ),
      ],
      markers: [
        for (var index = 0; index < markersMs.length; index++)
          EditorMarker(id: 'marker-$index', timeMs: markersMs[index]),
      ],
      metadata: const EditorMetadata(
        title: 'A careful edit',
        artist: 'DriveTuner Radio',
        album: 'Field recordings',
      ),
    ),
  );

  testWidgets('shows a complete non-destructive editor workspace', (
    tester,
  ) async {
    await pumpEditor(tester);

    expect(find.text('Audio editor'), findsOneWidget);
    expect(find.text('A careful edit'), findsOneWidget);
    expect(find.text('Original safe'), findsOneWidget);
    expect(find.byType(EditorWaveform), findsNWidgets(2));
    expect(find.text('Show waveform'), findsOneWidget);
    expect(media.envelopeCallCount, 0);
    expect(find.byKey(const Key('audioEditorPlayButton')), findsOneWidget);
    expect(
      tester
          .getSize(find.byKey(const Key('audioEditorDetailedWaveform')))
          .height,
      180,
    );
    expect(
      find.byKey(const Key('audioEditorSelectionPreviewButton')),
      findsNothing,
    );
    expect(find.byKey(const Key('audioEditorExportButton')), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Edit tools'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Crop'), findsOneWidget);
    expect(find.text('Cut'), findsOneWidget);
    expect(find.text('Split'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    final toolWrap = tester.widget<Wrap>(
      find.ancestor(of: find.text('Crop'), matching: find.byType(Wrap)).first,
    );
    expect(toolWrap.alignment, WrapAlignment.center);
    final cropRect = tester.getRect(
      find
          .ancestor(of: find.text('Crop'), matching: find.byType(Tooltip))
          .first,
    );
    final deleteRect = tester.getRect(
      find
          .ancestor(of: find.text('Delete'), matching: find.byType(Tooltip))
          .first,
    );
    final toolsCenter = (cropRect.left + deleteRect.right) / 2;
    final panelCenter = tester
        .getRect(find.byKey(const Key('audioEditorToolsWrap')))
        .center
        .dx;
    expect(toolsCenter, moreOrLessEquals(panelCenter, epsilon: 0.5));
    expect(find.text('Copy'), findsNothing);
    expect(find.byKey(const Key('audioEditorEffectsButton')), findsNothing);
    expect(find.text('More tools: Settings › Editor'), findsOneWidget);

    await tester.tap(find.byKey(const Key('audioEditorExportButton')));
    await tester.pumpAndSettle();

    expect(find.text('Export new audio'), findsOneWidget);
    expect(find.text('Original MP3 quality'), findsOneWidget);
    expect(find.textContaining('kbps'), findsNothing);
    expect(find.textContaining('stays unchanged'), findsOneWidget);
    expect(
      find.byKey(const Key('audioEditorStartExportButton')),
      findsOneWidget,
    );
  });

  testWidgets('advanced editor setting reveals the extended tool set', (
    tester,
  ) async {
    await tester.runAsync(enableAdvancedTools);
    await pumpEditor(tester);

    await tester.scrollUntilVisible(
      find.byKey(const Key('audioEditorEffectsButton')),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(find.byKey(const Key('audioEditorEffectsButton'))),
      alignment: 0.55,
    );
    await tester.pumpAndSettle();
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Metadata'), findsOneWidget);
    expect(find.text('More tools: Settings › Editor'), findsNothing);
    await tester.tap(find.byKey(const Key('audioEditorEffectsButton')));
    await tester.pumpAndSettle();
    expect(find.text('Selection effects'), findsOneWidget);
    expect(find.text('Peak normalize'), findsOneWidget);
  });

  testWidgets('settings screen exposes the persistent advanced tools toggle', (
    tester,
  ) async {
    await tester.pumpWidget(
      AppScope(
        services: services,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(services.settings.settings.showAdvancedEditorTools, isFalse);
    await tester.tap(find.byKey(const Key('showAdvancedEditorToolsSwitch')));
    await tester.pumpAndSettle();
    expect(services.settings.settings.showAdvancedEditorTools, isTrue);
  });

  test(
    'advanced editor tools default off and persist through settings JSON',
    () async {
      expect(const AppSettings().showAdvancedEditorTools, isFalse);
      await services.settings.update(
        services.settings.settings.copyWith(showAdvancedEditorTools: true),
      );
      final restored = SettingsController(
        JsonStore(Directory('${temp.path}/state')),
      );
      await restored.load();
      expect(restored.settings.showAdvancedEditorTools, isTrue);
    },
  );

  testWidgets('Crop retains only the selected source range', (tester) async {
    await tester.runAsync(
      () => seedDraft(markersMs: const [3000, 7000, 15000, 20000]),
    );
    await pumpEditor(tester);
    await setSelectionStart(tester, '00:00:05.000');
    await setSelectionEnd(tester, '00:00:15.000');
    await tapTool(tester, 'Crop');

    final draft = await waitForDraft(
      tester,
      (project) => project.durationMs == 10000,
    );
    expect(draft.clips, hasLength(1));
    expect(draft.clips.single.sourceStartMs, 5000);
    expect(draft.clips.single.sourceEndMs, 15000);
    expect(draft.durationMs, 10000);
    expect([for (final marker in draft.markers) marker.timeMs], [2000, 10000]);
    expect(await tester.runAsync(sourceFile.readAsBytes), List.filled(1000, 7));
  });

  testWidgets(
    'Crop slices a non-grid speed-adjusted range and rebases playhead markers',
    (tester) async {
      await tester.runAsync(
        () => seedDraft(
          effects: const ClipEffects(speed: 0.9),
          markersMs: const [20000],
        ),
      );
      await pumpEditor(tester);
      await setSelectionStart(tester, '00:00:12.345');
      await setSelectionEnd(tester, '00:00:20.000');
      for (var index = 0; index < 3; index++) {
        await tester.tap(find.byKey(const Key('audioEditorForwardButton')));
        await tester.pump();
      }

      await tapTool(tester, 'Crop');
      final draft = await waitForDraft(
        tester,
        (project) =>
            project.clips.single.sourceStartMs == 11111 &&
            project.clips.single.sourceEndMs == 18000,
      );

      expect(draft.durationMs, 7654);
      expect(draft.clips.single.effects.speed, 0.9);
      expect(draft.markers.single.timeMs, draft.durationMs);
      expect(
        tester
            .widget<EditorWaveform>(
              find.byKey(const Key('audioEditorDetailedWaveform')),
            )
            .playheadMs,
        7654,
      );
      expect(
        await tester.runAsync(sourceFile.readAsBytes),
        List.filled(1000, 7),
      );
    },
  );

  testWidgets('slow-speed Duplicate partitions source without overlap', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(effects: const ClipEffects(speed: 0.5)),
    );
    await tester.runAsync(enableAdvancedTools);
    await pumpEditor(tester);
    await setSelectionStart(tester, '00:00:01.001');
    await setSelectionEnd(tester, '00:00:01.002');
    await tapTool(tester, 'Duplicate');

    final draft = await waitForDraft(
      tester,
      (project) => project.clips.length == 4,
    );
    expect(draft.durationMs, 120002);
    expect(
      [for (final clip in draft.clips) (clip.sourceStartMs, clip.sourceEndMs)],
      [(0, 501), (501, 502), (501, 502), (502, 60000)],
    );
    expect(draft.clips[0].sourceEndMs, draft.clips[1].sourceStartMs);
    expect(draft.clips[1].sourceEndMs, draft.clips[3].sourceStartMs);
  });

  testWidgets('speed-adjusted Delete uses the actual quantized splice point', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(
        effects: const ClipEffects(speed: 0.9),
        markersMs: const [20000],
      ),
    );
    await pumpEditor(tester);
    await setSelectionStart(tester, '00:00:12.345');
    await setSelectionEnd(tester, '00:00:20.000');
    await tapTool(tester, 'Delete');

    final draft = await waitForDraft(
      tester,
      (project) => project.clips.length == 2,
    );
    expect(draft.clips.first.sourceEndMs, 11111);
    expect(draft.clips.last.sourceStartMs, 18000);
    expect(draft.markers.single.timeMs, 12346);
    expect(
      tester
          .widget<EditorWaveform>(
            find.byKey(const Key('audioEditorDetailedWaveform')),
          )
          .playheadMs,
      12346,
    );
  });

  testWidgets('Cut removes the selection and Paste restores its clipboard', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(markersMs: const [3000, 7000, 15000, 20000]),
    );
    await tester.runAsync(enableAdvancedTools);
    await pumpEditor(tester);
    await setSelectionStart(tester, '00:00:05.000');
    await setSelectionEnd(tester, '00:00:15.000');
    await tapTool(tester, 'Cut');

    final cutDraft = await waitForDraft(
      tester,
      (project) => project.durationMs == 50000,
    );
    expect(cutDraft.clips, hasLength(2));
    expect(
      [
        for (final clip in cutDraft.clips)
          (clip.sourceStartMs, clip.sourceEndMs),
      ],
      [(0, 5000), (15000, 60000)],
    );
    expect(
      [for (final marker in cutDraft.markers) marker.timeMs],
      [3000, 5000, 10000],
    );

    await tapTool(tester, 'Paste');
    final pastedDraft = await waitForDraft(
      tester,
      (project) => project.durationMs == 60000 && project.clips.length == 3,
    );
    expect(
      [
        for (final clip in pastedDraft.clips)
          (clip.sourceStartMs, clip.sourceEndMs),
      ],
      [(0, 5000), (5000, 15000), (15000, 60000)],
    );
  });

  testWidgets('Split creates two clips at the playhead without time loss', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorForwardButton')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('audioEditorForwardButton')));
    await tester.pump();
    expect(
      tester
          .widget<EditorWaveform>(
            find.byKey(const Key('audioEditorDetailedWaveform')),
          )
          .playheadMs,
      10000,
    );

    await tapTool(tester, 'Split');
    final draft = await waitForDraft(
      tester,
      (project) => project.clips.length == 2,
    );
    expect(draft.durationMs, 60000);
    expect(
      [for (final clip in draft.clips) (clip.sourceStartMs, clip.sourceEndMs)],
      [(0, 10000), (10000, 60000)],
    );
  });

  testWidgets('Delete does not populate the clipboard used by Paste', (
    tester,
  ) async {
    await tester.runAsync(enableAdvancedTools);
    await pumpEditor(tester);
    await setSelectionStart(tester, '00:00:05.000');
    await setSelectionEnd(tester, '00:00:15.000');
    await tapTool(tester, 'Delete');

    final deletedDraft = await waitForDraft(
      tester,
      (project) => project.durationMs == 50000,
    );
    expect(deletedDraft.clips, hasLength(2));
    final deletedJson = deletedDraft.toJson();

    await tapTool(tester, 'Paste');
    await tester.pump(const Duration(milliseconds: 250));
    final afterPaste = services.editorDrafts.readProject('editor-track');
    expect(afterPaste, isNotNull);
    expect(afterPaste!.toJson(), deletedJson);
  });

  testWidgets(
    'destructive tools reject the full source and Split ignores boundaries',
    (tester) async {
      await tester.runAsync(enableAdvancedTools);
      await pumpEditor(tester);
      final originalBytes = await tester.runAsync(sourceFile.readAsBytes);

      await tapTool(tester, 'Delete');
      expect(find.text('A project must contain some audio'), findsOneWidget);
      await tapTool(tester, 'Cut');
      expect(find.text('A project must contain some audio'), findsOneWidget);
      expect(services.editorDrafts.readProject('editor-track'), isNull);

      await tapTool(tester, 'Split');
      expect(services.editorDrafts.readProject('editor-track'), isNull);
      for (var index = 0; index < 2; index++) {
        await tester.tap(find.byKey(const Key('audioEditorForwardButton')));
        await tester.pump();
      }
      await tapTool(tester, 'Split');
      final splitDraft = await waitForDraft(
        tester,
        (project) => project.clips.length == 2,
      );
      final splitJson = splitDraft.toJson();

      await tapTool(tester, 'Split');
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        services.editorDrafts.readProject('editor-track')!.toJson(),
        splitJson,
      );

      for (var index = 0; index < 10; index++) {
        await tester.tap(find.byKey(const Key('audioEditorForwardButton')));
        await tester.pump();
      }
      await tapTool(tester, 'Split');
      expect(
        services.editorDrafts.readProject('editor-track')!.toJson(),
        splitJson,
      );
      expect(await tester.runAsync(sourceFile.readAsBytes), originalBytes);
    },
  );

  testWidgets('adapts to narrow phones and landscape workspaces', (
    tester,
  ) async {
    await pumpEditor(tester, size: const Size(411, 700));
    expect(find.text('Audio editor'), findsOneWidget);
    expect(find.byKey(const Key('audioEditorPlayButton')), findsOneWidget);
    expect(
      tester.widget(find.byKey(const Key('audioEditorExportButton'))),
      isA<IconButton>(),
    );
    final title = tester.renderObject<RenderParagraph>(
      find.byKey(const Key('audioEditorTitle')),
    );
    expect(title.didExceedMaxLines, isFalse);
    final scaffoldCenter = tester.getRect(find.byType(Scaffold)).center.dx;
    final playCenter = tester
        .getRect(find.byKey(const Key('audioEditorPlayButton')))
        .center
        .dx;
    final backCenter = tester
        .getRect(find.byKey(const Key('audioEditorBackButton')))
        .center
        .dx;
    final forwardCenter = tester
        .getRect(find.byKey(const Key('audioEditorForwardButton')))
        .center
        .dx;
    expect(playCenter, moreOrLessEquals(scaffoldCenter, epsilon: 0.01));
    expect(
      playCenter - backCenter,
      moreOrLessEquals(forwardCenter - playCenter, epsilon: 0.01),
    );
    expect(
      tester
          .renderObject<RenderParagraph>(
            find.descendant(
              of: find.byKey(const Key('audioEditorTransportPosition')),
              matching: find.byType(RichText),
            ),
          )
          .didExceedMaxLines,
      isFalse,
    );
    expect(
      tester
          .renderObject<RenderParagraph>(
            find.descendant(
              of: find.byKey(const Key('audioEditorTransportDuration')),
              matching: find.byType(RichText),
            ),
          )
          .didExceedMaxLines,
      isFalse,
    );

    tester.view.physicalSize = const Size(1000, 620);
    await tester.pumpAndSettle();
    expect(find.byType(EditorWaveform), findsNWidgets(2));
    expect(find.text('Selection'), findsOneWidget);
    expect(find.text('Edit tools'), findsOneWidget);
  });

  testWidgets('detailed waveform tap and white playhead drag seek exactly', (
    tester,
  ) async {
    await pumpEditor(tester);
    final waveformFinder = find.byKey(const Key('audioEditorDetailedWaveform'));
    final waveformRect = tester.getRect(waveformFinder);

    await tester.tapAt(
      Offset(
        waveformRect.left + waveformRect.width * 0.25,
        waveformRect.center.dy,
      ),
    );
    await tester.pump();
    expect(
      tester.widget<EditorWaveform>(waveformFinder).playheadMs,
      closeTo(15000, 100),
    );

    await tester.dragFrom(
      Offset(
        waveformRect.left + waveformRect.width * 0.25,
        waveformRect.top + 8,
      ),
      Offset(waveformRect.width * 0.35, 0),
    );
    await tester.pump();
    expect(
      tester.widget<EditorWaveform>(waveformFinder).playheadMs,
      closeTo(36000, 250),
    );

    await tester.tapAt(
      Offset(
        waveformRect.left + waveformRect.width * 0.75,
        waveformRect.center.dy,
      ),
    );
    await tester.pump();
    expect(
      tester.widget<EditorWaveform>(waveformFinder).playheadMs,
      closeTo(45000, 100),
    );
    expect(EditorWaveform.detailedPlayheadColor, Colors.white);
    expect(
      EditorWaveform.detailedPlayheadColor,
      isNot(Theme.of(tester.element(waveformFinder)).accent),
    );
  });

  testWidgets('exports the edited clip timeline and preserves its source', (
    tester,
  ) async {
    await tester.runAsync(enableAdvancedTools);
    await pumpEditor(tester);

    await tester.scrollUntilVisible(
      find.byKey(const Key('audioEditorSelectionOut')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(find.byKey(const Key('audioEditorSelectionOut'))),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('audioEditorSelectionOut')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '00:00:05.000');
    await tester.tap(find.text('Set'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Duplicate'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(find.text('Duplicate')),
      alignment: 0.55,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Duplicate'));
    await tester.pumpAndSettle();

    for (
      var i = 0;
      i < 30 && services.editorDrafts.readProject('editor-track') == null;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    final draft = services.editorDrafts.readProject('editor-track');
    expect(draft, isNotNull);
    expect(draft!.clips, hasLength(3));
    expect(draft.durationMs, 65000);

    await tester.tap(find.byKey(const Key('audioEditorExportButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('audioEditorStartExportButton')));
    await tester.pump();
    for (var i = 0; i < 100 && services.library.tracks.length < 2; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pump();

    expect(media.renderedProjects, hasLength(1));
    expect(media.lastRenderBitrateKbps, 192);
    final clips = media.renderedProjects.single;
    expect(clips, hasLength(3));
    expect(clips[0]['sourceStartMs'], 0);
    expect(clips[0]['sourceEndMs'], 5000);
    expect(clips[1]['sourceStartMs'], 0);
    expect(clips[1]['sourceEndMs'], 5000);
    expect(clips[2]['sourceStartMs'], 5000);
    expect(clips[2]['sourceEndMs'], 60000);
    expect(clips.every((clip) => clip['preservePitch'] == true), isTrue);
    final sourceBytes = (await tester.runAsync(sourceFile.readAsBytes))!;
    expect(sourceBytes, List.filled(1000, 7));
    expect(services.library.tracks, hasLength(2));
    expect(
      services.library.tracks.where(
        (track) => track.status == TrackStatus.edited,
      ),
      hasLength(1),
    );
  });

  testWidgets('waveform is opt-in and never blocks editing', (tester) async {
    final waveform = Completer<List<double>>();
    media.envelopeOverride = () => waveform.future;
    await pumpEditor(tester, settle: false);
    await tester.pump();

    expect(media.envelopeCallCount, 0);
    expect(
      find.byKey(const Key('audioEditorLoadWaveformButton')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('audioEditorWaveformOptionalLabel')),
      findsOneWidget,
    );
    final waveformRect = tester.getRect(
      find.byKey(const Key('audioEditorDetailedWaveform')),
    );
    final loadButtonRect = tester.getRect(
      find.byKey(const Key('audioEditorLoadWaveformButton')),
    );
    expect(waveformRect.contains(loadButtonRect.center), isTrue);
    expect(loadButtonRect.top, greaterThanOrEqualTo(waveformRect.top));
    expect(loadButtonRect.bottom, lessThanOrEqualTo(waveformRect.bottom));
    expect(loadButtonRect.center.dy, lessThan(waveformRect.center.dy));
    expect(loadButtonRect.height, lessThanOrEqualTo(40));
    expect(
      tester
          .widget<AbsorbPointer>(
            find.byKey(const Key('audioEditorInteractionBlocker')),
          )
          .absorbing,
      isFalse,
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('audioEditorExportButton')))
          .onPressed,
      isNotNull,
    );

    await tester.tap(find.byKey(const Key('audioEditorLoadWaveformButton')));
    await tester.pump();
    expect(media.envelopeCallCount, 1);
    expect(
      find.byKey(const Key('audioEditorCancelWaveformButton')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<AbsorbPointer>(
            find.byKey(const Key('audioEditorInteractionBlocker')),
          )
          .absorbing,
      isFalse,
    );

    await tester.tap(find.byKey(const Key('audioEditorForwardButton')));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Split'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(find.text('Split'));
    await tester.pump();
    final draft = await waitForDraft(
      tester,
      (project) => project.clips.length == 2,
    );
    expect(draft.durationMs, 60000);

    waveform.complete(List<double>.filled(100, -12));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditorWaveform>(
            find.byKey(const Key('audioEditorDetailedWaveform')),
          )
          .envelope,
      isNotEmpty,
    );
  });

  testWidgets('cached waveform also stays hidden until requested', (
    tester,
  ) async {
    await tester.runAsync(
      () => services.editorDrafts.saveWaveform(
        'editor-track',
        fingerprint: '${sourceFile.path}|4000000|60000',
        bucketMs: 20,
        values: List<double>.filled(100, -9),
      ),
    );
    await pumpEditor(tester);

    expect(media.envelopeCallCount, 0);
    expect(
      tester
          .widget<EditorWaveform>(
            find.byKey(const Key('audioEditorDetailedWaveform')),
          )
          .envelope,
      isEmpty,
    );

    await tester.tap(find.byKey(const Key('audioEditorLoadWaveformButton')));
    await tester.pump();

    expect(media.envelopeCallCount, 0);
    expect(
      tester
          .widget<EditorWaveform>(
            find.byKey(const Key('audioEditorDetailedWaveform')),
          )
          .envelope,
      isNotEmpty,
    );
  });

  testWidgets('plays a full unchanged source without rendering a preview', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await tester.pump();

    expect(media.renderedProjects, isEmpty);
    expect(services.player.currentPath, sourceFile.path);
    expect(playerGateway.playCalls, hasLength(1));
    expect(playerGateway.playCalls.single.path, sourceFile.path);
    expect(playerGateway.playCalls.single.startMs, 0);
    expect(playerGateway.playCalls.single.endMs, 60000);
    expect(playerGateway.playCalls.single.loop, isFalse);
  });

  testWidgets('bottom transport follows player pause and completion', (
    tester,
  ) async {
    await pumpEditor(tester);
    final button = find.byKey(const Key('audioEditorPlayButton'));
    expect(tester.widget<IconButton>(button).tooltip, 'Play selection');
    expect(
      find.descendant(of: button, matching: find.byIcon(Icons.play_arrow)),
      findsOneWidget,
    );

    await tester.tap(button);
    await tester.pump();
    expect(tester.widget<IconButton>(button).tooltip, 'Pause preview');
    expect(
      find.descendant(of: button, matching: find.byIcon(Icons.pause)),
      findsOneWidget,
    );
    playerGateway.emit(
      PlayerState(
        isPlaying: true,
        positionMs: 12345,
        durationMs: 60000,
        trackPath: sourceFile.path,
      ),
    );
    await tester.pump();

    await tester.tap(button);
    await tester.pump();
    expect(playerGateway.pauseCalls, 1);
    expect(tester.widget<IconButton>(button).tooltip, 'Resume preview');

    await tester.tap(button);
    await tester.pump();
    expect(playerGateway.playCalls, hasLength(1));
    expect(playerGateway.resumeCalls, 1);
    expect(services.player.state.positionMs, 12345);
    expect(tester.widget<IconButton>(button).tooltip, 'Pause preview');

    playerGateway.emit(
      PlayerState(
        positionMs: 60000,
        durationMs: 60000,
        trackPath: sourceFile.path,
      ),
    );
    await tester.pump();
    expect(tester.widget<IconButton>(button).tooltip, 'Play selection');

    await tester.tap(button);
    await tester.pump();
    expect(playerGateway.playCalls, hasLength(2));
    expect(playerGateway.playCalls.last.startMs, 0);
    expect(playerGateway.playCalls.last.endMs, 60000);

    await services.player.play(
      const Track(
        id: 'other-track',
        filePath: '/some/other/audio.mp3',
        title: 'Other audio',
        durationMs: 60000,
        sizeBytes: 1,
      ),
    );
    await tester.pump();
    expect(tester.widget<IconButton>(button).tooltip, 'Play selection');
  });

  testWidgets('current playback seeks optimistically until Android confirms', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await tester.pump();
    playerGateway.emitSeekState = false;

    final waveformFinder = find.byKey(const Key('audioEditorDetailedWaveform'));
    final waveformRect = tester.getRect(waveformFinder);
    await tester.tapAt(
      Offset(
        waveformRect.left + waveformRect.width * 0.25,
        waveformRect.center.dy,
      ),
    );
    await tester.pump();

    expect(playerGateway.seekCalls.last, closeTo(15000, 100));
    expect(tester.widget<EditorWaveform>(waveformFinder).playheadMs, 15000);

    playerGateway.emit(
      PlayerState(
        isPlaying: true,
        positionMs: 0,
        durationMs: 60000,
        trackPath: sourceFile.path,
      ),
    );
    await tester.pump();
    expect(tester.widget<EditorWaveform>(waveformFinder).playheadMs, 15000);

    await tester.tapAt(
      Offset(
        waveformRect.left + waveformRect.width * 0.75,
        waveformRect.center.dy,
      ),
    );
    await tester.pump();
    expect(playerGateway.seekCalls.last, closeTo(45000, 100));
    expect(tester.widget<EditorWaveform>(waveformFinder).playheadMs, 45000);

    playerGateway.emit(
      PlayerState(
        isPlaying: true,
        positionMs: 15000,
        durationMs: 60000,
        trackPath: sourceFile.path,
        seekRequestId: 1,
      ),
    );
    await tester.pump();
    expect(tester.widget<EditorWaveform>(waveformFinder).playheadMs, 45000);

    playerGateway.emit(
      PlayerState(
        isPlaying: true,
        positionMs: 45000,
        durationMs: 60000,
        trackPath: sourceFile.path,
        seekRequestId: 2,
      ),
    );
    await tester.pump();
    expect(tester.widget<EditorWaveform>(waveformFinder).playheadMs, 45000);

    playerGateway.emit(
      PlayerState(
        isPlaying: true,
        positionMs: 15000,
        durationMs: 60000,
        trackPath: sourceFile.path,
        seekRequestId: 1,
      ),
    );
    await tester.pump();
    expect(tester.widget<EditorWaveform>(waveformFinder).playheadMs, 45000);
  });

  testWidgets('source-equivalent partial selection stays on direct source', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorForwardButton')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('audioEditorForwardButton')));
    await tester.pump();
    await tapTool(tester, 'Split');

    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await tester.pump();
    expect(playerGateway.playCalls.single.path, sourceFile.path);

    await setSelectionEnd(tester, '00:00:10.000');
    await setSelectionStart(tester, '00:00:05.000');
    expect(playerGateway.stopCalls, 1);
    expect(services.player.currentPath, isNull);

    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForPlayCount(tester, 2);

    expect(media.renderedProjects, isEmpty);
    expect(playerGateway.playCalls.last.path, sourceFile.path);
    expect(playerGateway.playCalls.last.startMs, 5000);
    expect(playerGateway.playCalls.last.endMs, 10000);

    await tester.tap(find.byKey(const Key('audioEditorBackButton')));
    await tester.pump();
    expect(playerGateway.seekCalls.last, 5000);
    playerGateway.emit(
      PlayerState(
        isPlaying: true,
        positionMs: 9000,
        durationMs: 60000,
        trackPath: sourceFile.path,
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('audioEditorForwardButton')));
    await tester.pump();
    expect(playerGateway.seekCalls.last, 10000);
  });

  testWidgets('loop changes update the active bounded player in place', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await tester.pump();
    playerGateway.emit(
      PlayerState(
        isPlaying: true,
        positionMs: 12345,
        durationMs: 60000,
        trackPath: sourceFile.path,
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Loop selection'));
    await tester.pump();

    expect(playerGateway.playCalls, hasLength(1));
    expect(playerGateway.setLoopCalls, [true]);
    expect(services.player.currentPath, sourceFile.path);
    expect(services.player.state.positionMs, 12345);
    expect(media.renderedProjects, isEmpty);
  });

  testWidgets(
    'edited project renders once and reuses cache across selections',
    (tester) async {
      await tester.runAsync(
        () => seedDraft(effects: const ClipEffects(gainDb: 3)),
      );
      await pumpEditor(tester);
      await setSelectionEnd(tester, '00:00:05.000');

      final blocker = Completer<void>();
      media.renderBlocker = blocker;
      await tester.tap(find.byTooltip('Loop selection'));
      await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
      await tester.pump();
      await waitForRenderCount(tester, 1);

      expect(find.textContaining('Rendering project'), findsOneWidget);
      expect(find.textContaining('50%'), findsOneWidget);
      expect(
        tester
            .widget<AbsorbPointer>(
              find.byKey(const Key('audioEditorInteractionBlocker')),
            )
            .absorbing,
        isFalse,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const Key('audioEditorExportButton')),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(
        find.byKey(const Key('audioEditorExportButton')),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(find.text('Export new audio'), findsNothing);
      final previewRecipe = media.renderedProjects.single;
      expect(previewRecipe, hasLength(1));
      expect(previewRecipe.single['sourceStartMs'], 0);
      expect(previewRecipe.single['sourceEndMs'], 60000);
      expect(previewRecipe.single['effectSourceStartMs'], 0);
      expect(previewRecipe.single['effectSourceEndMs'], 60000);
      expect(media.lastRenderDestination, endsWith('_0.mp3'));

      tester
          .widget<EditorWaveform>(
            find.byKey(const Key('audioEditorDetailedWaveform')),
          )
          .onSelectionChanged!(10000, 15000);
      await tester.pump();
      expect(find.textContaining('Rendering project'), findsOneWidget);
      expect(playerGateway.playCalls, isEmpty);

      blocker.complete();
      media.renderBlocker = null;
      await waitForPlayCount(tester, 1);
      final previewPath = playerGateway.playCalls.single.path;
      expect(previewPath, media.lastRenderDestination);
      expect(playerGateway.playCalls.single.startMs, 10000);
      expect(playerGateway.playCalls.single.endMs, 15000);
      expect(playerGateway.playCalls.single.loop, isTrue);
      await tester.pump();
      expect(find.byTooltip('Pause preview'), findsOneWidget);

      tester
          .widget<EditorWaveform>(
            find.byKey(const Key('audioEditorDetailedWaveform')),
          )
          .onSelectionChanged!(20000, 25000);
      await tester.pump();
      expect(playerGateway.stopCalls, 1);
      await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
      await waitForPlayCount(tester, 2);

      expect(media.renderedProjects, hasLength(1));
      expect(playerGateway.playCalls.last.path, previewPath);
      expect(playerGateway.playCalls.last.startMs, 20000);
      expect(playerGateway.playCalls.last.endMs, 25000);
    },
  );

  testWidgets('matching effect preview is promoted without a second render', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(effects: const ClipEffects(gainDb: 2)),
    );
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForRenderCount(tester, 1);
    await waitForPlayCount(tester, 1);
    final preview = File(playerGateway.playCalls.single.path);
    final previewBytes = (await tester.runAsync(preview.readAsBytes))!;

    final exported = await exportEditor(tester);

    expect(media.renderedProjects, hasLength(1));
    expect(media.lastRenderBitrateKbps, 192);
    expect(exported.status, TrackStatus.edited);
    expect(exported.durationMs, 60000);
    expect(exported.filePath, isNot(preview.path));
    expect(await tester.runAsync(preview.readAsBytes), previewBytes);
  });

  testWidgets(
    'export has no bitrate picker and reuses automatic-quality preview',
    (tester) async {
      await tester.runAsync(
        () => seedDraft(effects: const ClipEffects(gainDb: 2)),
      );
      await pumpEditor(tester);
      await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
      await waitForRenderCount(tester, 1);
      await waitForPlayCount(tester, 1);

      await exportEditor(tester);

      expect(find.textContaining('kbps'), findsNothing);
      expect(media.renderedProjects, hasLength(1));
      expect(media.lastRenderBitrateKbps, 192);
    },
  );

  testWidgets('audio edit invalidates cached artifact before export', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(effects: const ClipEffects(gainDb: 2)),
    );
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForRenderCount(tester, 1);
    await waitForPlayCount(tester, 1);

    await setSelectionEnd(tester, '00:00:05.000');
    await tapTool(tester, 'Crop');
    final exported = await exportEditor(tester);

    expect(media.renderedProjects, hasLength(2));
    expect(media.renderedProjects.last.single['sourceEndMs'], 5000);
    expect(exported.durationMs, 5000);
  });

  testWidgets('missing cached artifact falls back to a fresh export render', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(effects: const ClipEffects(gainDb: 2)),
    );
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForRenderCount(tester, 1);
    await waitForPlayCount(tester, 1);
    final preview = File(playerGateway.playCalls.single.path);
    await services.player.stop();
    await tester.runAsync(preview.delete);
    await tester.pump();

    await exportEditor(tester);

    expect(media.renderedProjects, hasLength(2));
    expect(services.library.tracks.first.status, TrackStatus.edited);
  });

  testWidgets('modified preview cache is replaced before playback', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(effects: const ClipEffects(gainDb: 2)),
    );
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForRenderCount(tester, 1);
    await waitForPlayCount(tester, 1);
    final preview = File(playerGateway.playCalls.single.path);
    await services.player.stop();
    await tester.runAsync(
      () => preview.writeAsBytes(const [9, 8, 7], flush: true),
    );

    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForRenderCount(tester, 2);
    await waitForPlayCount(tester, 2);

    expect(playerGateway.playCalls.last.path, preview.path);
    expect(await tester.runAsync(preview.length), 1000);
    expect(await tester.runAsync(preview.readAsBytes), List.filled(1000, 1));
  });

  testWidgets('neutral structural edit stays native across selection changes', (
    tester,
  ) async {
    await pumpEditor(tester);
    await setSelectionStart(tester, '00:00:05.000');
    await setSelectionEnd(tester, '00:00:15.000');
    await tapTool(tester, 'Delete');
    await setSelectionEnd(tester, '00:00:50.000');
    await setSelectionStart(tester, '00:00:00.000');
    await tester.tap(find.byTooltip('Loop selection'));
    await tester.pump();

    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await tester.pump();

    expect(media.renderedProjects, isEmpty);
    expect(media.renderCallCount, 0);
    expect(playerGateway.playCalls, isEmpty);
    expect(playerGateway.clipSequencePlayCalls, hasLength(1));
    final firstCall = playerGateway.clipSequencePlayCalls.single;
    expect(firstCall.sourcePath, sourceFile.path);
    expect(firstCall.playbackId, 'editor-project:editor-track:1');
    expect(firstCall.startMs, 0);
    expect(firstCall.endMs, 50000);
    expect(firstCall.loop, isTrue);
    expect(
      [
        for (final clip in firstCall.clips)
          (clip.sourceStartMs, clip.sourceEndMs),
      ],
      [(0, 5000), (15000, 60000)],
    );
    expect(services.player.currentPath, firstCall.playbackId);

    await setSelectionEnd(tester, '00:00:08.000');
    await setSelectionStart(tester, '00:00:02.000');
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await tester.pump();

    expect(media.renderedProjects, isEmpty);
    expect(media.renderCallCount, 0);
    expect(playerGateway.playCalls, isEmpty);
    expect(playerGateway.clipSequencePlayCalls, hasLength(2));
    final secondCall = playerGateway.clipSequencePlayCalls.last;
    expect(secondCall.playbackId, firstCall.playbackId);
    expect(secondCall.clips, hasLength(2));
    expect(secondCall.startMs, 2000);
    expect(secondCall.endMs, 8000);
    expect(secondCall.loop, isTrue);
  });

  testWidgets('disposing the editor stops its owned playback', (tester) async {
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await tester.pump();
    expect(services.player.currentPath, sourceFile.path);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(playerGateway.stopCalls, 1);
    expect(services.player.currentPath, isNull);
  });

  testWidgets('an audio edit advances preview revision exactly once', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(effects: const ClipEffects(gainDb: 2)),
    );
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForRenderCount(tester, 1);
    await waitForPlayCount(tester, 1);
    final firstPath = playerGateway.playCalls.single.path;

    await setSelectionEnd(tester, '00:00:05.000');
    await tapTool(tester, 'Crop');
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForRenderCount(tester, 2);
    await waitForPlayCount(tester, 2);
    final secondPath = playerGateway.playCalls.last.path;

    expect(secondPath, isNot(firstPath));
    expect(secondPath, endsWith('_1.mp3'));
    expect(media.renderedProjects.last.single['sourceEndMs'], 5000);

    await setSelectionEnd(tester, '00:00:04.000');
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForPlayCount(tester, 3);

    expect(media.renderedProjects, hasLength(2));
    expect(playerGateway.playCalls.last.path, secondPath);
    expect(playerGateway.playCalls.last.startMs, 0);
    expect(playerGateway.playCalls.last.endMs, 4000);
  });

  testWidgets('marker metadata and their undo redo retain preview cache', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(effects: const ClipEffects(gainDb: 2)),
    );
    await tester.runAsync(enableAdvancedTools);
    await pumpEditor(tester);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForRenderCount(tester, 1);
    await waitForPlayCount(tester, 1);
    final previewPath = playerGateway.playCalls.single.path;
    await services.player.stop();
    await tester.pump();

    await tapTool(tester, 'Marker');
    await tapTool(tester, 'Metadata');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Retitled edit');
    await tester.scrollUntilVisible(
      find.text('Save metadata'),
      250,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Save metadata'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Editor options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pump();
    await tester.tap(find.byTooltip('Editor options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Redo'));
    await tester.pump();

    expect(media.renderedProjects, hasLength(1));
    expect(await tester.runAsync(() => File(previewPath).exists()), isTrue);
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await waitForPlayCount(tester, 2);

    expect(media.renderedProjects, hasLength(1));
    expect(playerGateway.playCalls.last.path, previewPath);

    await setSelectionEnd(tester, '00:00:05.000');
    final exported = await exportEditor(tester);
    expect(media.renderedProjects, hasLength(1));
    expect(exported.title, 'Retitled edit');
    expect(exported.durationMs, 60000);
  });

  testWidgets('audio edit cancels stale render without losing next owner', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(effects: const ClipEffects(gainDb: 2)),
    );
    await pumpEditor(tester);
    final blocker = Completer<void>();
    media.renderBlocker = blocker;
    await tester.tap(find.byKey(const Key('audioEditorPlayButton')));
    await tester.pump();
    await waitForRenderCount(tester, 1);

    final waveform = tester.widget<EditorWaveform>(
      find.byKey(const Key('audioEditorDetailedWaveform')),
    );
    waveform.onSelectionChanged!(0, 5000);
    await tester.pump();
    expect(find.textContaining('Rendering project'), findsOneWidget);
    expect(playerGateway.playCalls, isEmpty);
    expect(
      tester
          .widget<AbsorbPointer>(
            find.byKey(const Key('audioEditorInteractionBlocker')),
          )
          .absorbing,
      isFalse,
    );

    await tester.scrollUntilVisible(
      find.text('Crop'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(find.text('Crop')),
      alignment: 0.55,
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Crop'));
    await tester.pump();
    final playButton = find.byKey(const Key('audioEditorPlayButton'));
    for (
      var i = 0;
      i < 80 && tester.widget<IconButton>(playButton).onPressed == null;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(tester.widget<IconButton>(playButton).onPressed, isNotNull);
    expect(playerGateway.playCalls, isEmpty);
    expect(
      find.text('Could not prepare an edited preview. Try again.'),
      findsNothing,
    );

    media.renderBlocker = null;
    await tester.tap(playButton);
    await waitForRenderCount(tester, 2);
    await waitForPlayCount(tester, 1);
    expect(playerGateway.playCalls.single.path, endsWith('_1.mp3'));
    expect(playerGateway.playCalls.single.startMs, 0);
    expect(playerGateway.playCalls.single.endMs, 5000);
  });

  testWidgets('export keeps navigation and editor interactions available', (
    tester,
  ) async {
    await tester.runAsync(
      () => seedDraft(effects: const ClipEffects(gainDb: 2)),
    );
    await pumpEditor(tester, size: const Size(800, 760));
    await tester.scrollUntilVisible(
      find.text('Crop'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('audioEditorExportButton')));
    await tester.pumpAndSettle();
    final blocker = Completer<void>();
    media.renderBlocker = blocker;
    await tester.tap(find.byKey(const Key('audioEditorStartExportButton')));
    await tester.pump();
    for (var i = 0; i < 30 && media.renderedProjects.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }

    expect(media.renderedProjects, hasLength(1));
    expect(
      tester
          .widget<PopScope<Object?>>(
            find.byKey(const Key('audioEditorPopScope')),
          )
          .canPop,
      isTrue,
    );
    expect(
      tester
          .widget<AbsorbPointer>(
            find.byKey(const Key('audioEditorInteractionBlocker')),
          )
          .absorbing,
      isFalse,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('audioEditorExportButton')),
          )
          .onPressed,
      isNull,
    );

    await tester.tap(
      find.byKey(const Key('audioEditorPlayButton')),
      warnIfMissed: false,
    );
    await tester.tap(find.text('Crop'), warnIfMissed: false);
    await tester.pump();
    expect(playerGateway.playCalls, isEmpty);

    blocker.complete();
    media.renderBlocker = null;
    for (var i = 0; i < 50 && services.library.tracks.length < 2; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    for (
      var i = 0;
      i < 50 &&
          tester
              .widget<AbsorbPointer>(
                find.byKey(const Key('audioEditorInteractionBlocker')),
              )
              .absorbing;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      tester
          .widget<AbsorbPointer>(
            find.byKey(const Key('audioEditorInteractionBlocker')),
          )
          .absorbing,
      isFalse,
    );
    expect(
      tester
          .widget<PopScope<Object?>>(
            find.byKey(const Key('audioEditorPopScope')),
          )
          .canPop,
      isTrue,
    );
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byTooltip('Undo last edit'),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('marker manager seeks, moves, and deletes exact markers', (
    tester,
  ) async {
    await tester.runAsync(enableAdvancedTools);
    await pumpEditor(tester);
    await tester.scrollUntilVisible(
      find.byKey(const Key('audioEditorMarkersButton')),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(find.byKey(const Key('audioEditorMarkersButton'))),
      alignment: 0.55,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Marker'));
    await tester.tap(find.byKey(const Key('audioEditorMarkersButton')));
    await tester.pumpAndSettle();

    expect(find.text('00:00:00.000'), findsWidgets);
    await tester.tap(find.byTooltip('Edit marker time'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '00:00:06.250');
    await tester.tap(find.text('Set'));
    await tester.pumpAndSettle();
    expect(find.text('00:00:06.250'), findsOneWidget);
    await tester.tap(find.text('Apply markers'));
    await tester.pumpAndSettle();

    for (
      var i = 0;
      i < 30 &&
          services.editorDrafts
                  .readProject('editor-track')
                  ?.markers
                  .singleOrNull
                  ?.timeMs !=
              6250;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(
      services.editorDrafts.readProject('editor-track')?.markers.single.timeMs,
      6250,
    );

    await tester.tap(find.byKey(const Key('audioEditorMarkersButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Marker 1'));
    await tester.pumpAndSettle();
    expect(find.text('00:00:06.250'), findsWidgets);

    await tester.tap(find.byKey(const Key('audioEditorMarkersButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete marker'));
    await tester.tap(find.text('Apply markers'));
    await tester.pumpAndSettle();
    for (
      var i = 0;
      i < 30 &&
          (services.editorDrafts
                  .readProject('editor-track')
                  ?.markers
                  .isNotEmpty ??
              true);
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(services.editorDrafts.readProject('editor-track')?.markers, isEmpty);
  });

  test(
    'split effect siblings coalesce without changing their render domain',
    () {
      const source = EditorSource(
        id: 'source',
        path: '/tmp/source.mp3',
        durationMs: 10000,
        sampleRateHz: 44100,
        channels: 2,
      );
      const effects = ClipEffects(
        fadeInMs: 2500,
        fadeOutMs: 1500,
        normalizeTargetDb: -1,
      );
      final project = EditorProject(
        id: 'split-fidelity',
        name: 'Split fidelity',
        sources: const [source],
        clips: const [
          TimelineClip(
            id: 'left',
            sourceId: 'source',
            sourceStartMs: 0,
            sourceEndMs: 4000,
            effectSourceStartMs: 0,
            effectSourceEndMs: 10000,
            renderGroupId: 'original-effect-region',
            effects: effects,
          ),
          TimelineClip(
            id: 'right',
            sourceId: 'source',
            sourceStartMs: 4000,
            sourceEndMs: 10000,
            effectSourceStartMs: 0,
            effectSourceEndMs: 10000,
            renderGroupId: 'original-effect-region',
            effects: effects,
          ),
        ],
      );

      project.validate();
      final wire = project.toRenderClips();
      expect(wire, hasLength(1));
      expect(wire.single['sourceStartMs'], 0);
      expect(wire.single['sourceEndMs'], 10000);
      expect(wire.single['effectSourceStartMs'], 0);
      expect(wire.single['effectSourceEndMs'], 10000);
      expect(wire.single['fadeInMs'], 2500);
      expect(wire.single['fadeOutMs'], 1500);
      expect(wire.single['normalizeTargetDb'], -1);
    },
  );
}
