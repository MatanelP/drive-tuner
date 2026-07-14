import 'dart:convert';

import 'package:drive_tuner/src/editor/editor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late EditorProject project;
  late int nextId;
  late EditorEngine editor;

  setUp(() {
    nextId = 0;
    project = EditorProject.fromSource(
      id: 'project-1',
      name: 'Episode',
      source: const EditorSource(
        id: 'source-1',
        path: '/audio/episode.mp3',
        durationMs: 10000,
        sampleRateHz: 44100,
        channels: 2,
        sizeBytes: 1234,
        fingerprint: 'fingerprint',
      ),
      clipId: 'clip-1',
      metadata: const EditorMetadata(title: 'Episode', artist: 'Station'),
    );
    editor = EditorEngine(
      project: project,
      historyLimit: 3,
      idFactory: (prefix) => '$prefix-${nextId++}',
    );
  });

  test('project JSON round-trips the versioned edit recipe', () {
    editor.addMarker(timeMs: 2500, label: 'Chapter');
    editor.updateExportSettings(
      const EditorExportSettings(bitrateKbps: 192, writeId3v1: true),
    );

    final decoded = EditorEngine.decodeProject(editor.encodeProject());

    expect(decoded.schemaVersion, editorProjectSchemaVersion);
    expect(decoded.sources.single.path, '/audio/episode.mp3');
    expect(decoded.clips.single.sourceEndMs, 10000);
    expect(decoded.metadata.artist, 'Station');
    expect(decoded.markers.single.label, 'Chapter');
    expect(decoded.exportSettings.bitrateKbps, 192);
    expect(jsonEncode(decoded.toJson()), jsonEncode(editor.project.toJson()));
    expect(
      () => decoded.clips.add(decoded.clips.single),
      throwsUnsupportedError,
    );
  });

  test('split and delete are non-destructive and undoable', () {
    expect(editor.split(atMs: 4000), isTrue);
    expect(editor.project.clips, hasLength(2));
    expect(editor.project.clips[0].sourceEndMs, 4000);
    expect(editor.project.clips[1].sourceStartMs, 4000);

    editor.select(2000, 6000);
    expect(editor.deleteSelection(), isTrue);
    expect(editor.project.durationMs, 6000);
    expect(editor.project.clips.first.sourceStartMs, 0);
    expect(editor.project.clips.last.sourceEndMs, 10000);
    expect(editor.project.sources.single.durationMs, 10000);

    expect(editor.undo(), isTrue);
    expect(editor.project.durationMs, 10000);
    expect(editor.redo(), isTrue);
    expect(editor.project.durationMs, 6000);
  });

  test('copy, paste, crop, and effects compose an ordered timeline', () {
    editor.select(1000, 3000);
    expect(editor.copySelection(), isTrue);
    expect(editor.paste(atMs: 5000), isTrue);
    expect(editor.project.durationMs, 12000);
    expect(editor.selection, const EditorSelection(startMs: 5000, endMs: 7000));

    expect(editor.applyEffects(const ClipEffects(gainDb: 3, speed: 2)), isTrue);
    expect(editor.selection!.durationMs, 1000);
    expect(editor.project.durationMs, 11000);
    expect(
      editor.project.clips.where((clip) => clip.effects.gainDb == 3),
      hasLength(1),
    );

    editor.select(4000, 7000);
    expect(editor.cropToSelection(), isTrue);
    expect(editor.project.durationMs, 3000);
    expect(editor.project.clips, isNotEmpty);
    expect(editor.project.sources.single.path, '/audio/episode.mp3');
  });

  test('slices preserve the original effect domain until effects change', () {
    editor.select(0, 10000);
    expect(
      editor.applyEffects(
        const ClipEffects(
          fadeInMs: 2000,
          fadeOutMs: 1500,
          normalizeTargetDb: -3,
        ),
      ),
      isTrue,
    );
    expect(editor.split(atMs: 4000), isTrue);

    final split = editor.project.clips;
    expect(split, hasLength(2));
    expect(split.map((clip) => clip.effectDomainStartMs), everyElement(0));
    expect(split.map((clip) => clip.effectDomainEndMs), everyElement(10000));
    expect(split.map((clip) => clip.effects.fadeInMs), everyElement(2000));
    expect(split.map((clip) => clip.effects.fadeOutMs), everyElement(1500));
    expect(split[0].renderGroupId, split[1].renderGroupId);

    editor.select(2000, 7000);
    expect(editor.deleteSelection(), isTrue);
    expect(
      editor.project.clips.map((clip) => clip.effectDomainStartMs),
      everyElement(0),
    );
    expect(
      editor.project.clips.map((clip) => clip.effectDomainEndMs),
      everyElement(10000),
    );
  });

  test('new effects and pasted audio receive independent render domains', () {
    editor.select(1000, 3000);
    expect(editor.copySelection(), isTrue);
    final copiedGroup = editor.clipboard.single.renderGroupId;
    expect(editor.paste(atMs: 5000), isTrue);
    final pasted = editor.project.clips.firstWhere(
      (clip) => clip.sourceStartMs == 1000 && clip.sourceEndMs == 3000,
    );
    expect(pasted.renderGroupId, isNot(copiedGroup));

    expect(
      editor.applyEffects(const ClipEffects(gainDb: 2, fadeInMs: 250)),
      isTrue,
    );
    final effected = editor.project.clips.singleWhere(
      (clip) => clip.effects.gainDb == 2,
    );
    expect(effected.effectDomainStartMs, effected.sourceStartMs);
    expect(effected.effectDomainEndMs, effected.sourceEndMs);
    expect(effected.renderGroupId, isNot(copiedGroup));
  });

  test('history is bounded and a new command clears redo', () {
    editor.split(atMs: 1000);
    editor.split(atMs: 2000);
    editor.split(atMs: 3000);
    editor.split(atMs: 4000);

    expect(editor.undo(), isTrue);
    expect(editor.undo(), isTrue);
    expect(editor.undo(), isTrue);
    expect(editor.undo(), isFalse);
    expect(editor.canRedo, isTrue);

    editor.insertSilence(atMs: 0, durationMs: 500);
    expect(editor.canRedo, isFalse);
  });

  test('invalid projects fail before reaching a renderer', () {
    final json = project.toJson();
    (json['clips'] as List).first['sourceEndMs'] = 999999;

    expect(
      () => EditorProject.fromJson(Map<String, dynamic>.from(json)),
      throwsFormatException,
    );

    final invalidNormalization = project.toJson();
    ((invalidNormalization['clips'] as List).first['effects']
            as Map)['normalizeTargetDb'] =
        3;
    expect(
      () => EditorProject.fromJson(
        Map<String, dynamic>.from(invalidNormalization),
      ),
      throwsFormatException,
    );
  });
}
