import 'package:drive_tuner/src/ui/editor_waveform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const waveformKey = Key('waveform-under-test');
  const waveformWidth = 400.0;

  Future<ScrollController> pumpWaveform(
    WidgetTester tester, {
    required double viewportStartMs,
    required double viewportEndMs,
    required void Function(double startMs, double endMs) onViewportChanged,
    bool overview = false,
    int durationMs = 12000,
  }) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(500, 500);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            controller: scrollController,
            child: Column(
              children: [
                const SizedBox(height: 40),
                SizedBox(
                  width: waveformWidth,
                  height: 160,
                  child: EditorWaveform(
                    key: waveformKey,
                    envelope: List<double>.filled(200, -12),
                    durationMs: durationMs,
                    viewportStartMs: viewportStartMs,
                    viewportEndMs: viewportEndMs,
                    selectionStartMs: 500,
                    selectionEndMs: 1000,
                    playheadMs: 3200,
                    onSeek: (_) {},
                    onViewportChanged: onViewportChanged,
                    overview: overview,
                  ),
                ),
                const SizedBox(height: 800),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return scrollController;
  }

  test('display scale keeps the waveform slim without clipping peaks', () {
    expect(EditorWaveform.displayAmplitude(-60), 0);
    expect(EditorWaveform.displayAmplitude(0), 1);
    expect(
      EditorWaveform.displayAmplitude(-40),
      lessThan(0.01),
      reason: 'quiet audio should not thicken the waveform center',
    );
    expect(
      EditorWaveform.displayAmplitude(-20),
      greaterThan(EditorWaveform.displayAmplitude(-40)),
    );
    expect(
      EditorWaveform.displayAmplitude(-10),
      lessThan(0.1),
      reason: 'normal program levels should stay close to the center line',
    );
    expect(
      EditorWaveform.displayAmplitude(0.25, normalized: true),
      lessThan(0.25),
    );
  });

  testWidgets('vertical one-finger drag defers to the parent scroll view', (
    tester,
  ) async {
    final scrollController = await pumpWaveform(
      tester,
      viewportStartMs: 3000,
      viewportEndMs: 7000,
      onViewportChanged: (_, _) {},
    );
    final waveform = find.byKey(waveformKey);

    expect(scrollController.offset, 0);
    await tester.drag(waveform, const Offset(0, -140));
    await tester.pumpAndSettle();

    expect(scrollController.offset, greaterThan(0));
  });

  testWidgets(
    'horizontal drag while zoomed pans without vertically scrolling',
    (tester) async {
      (double, double)? viewport;
      final scrollController = await pumpWaveform(
        tester,
        viewportStartMs: 3000,
        viewportEndMs: 7000,
        onViewportChanged: (start, end) => viewport = (start, end),
      );
      final rect = tester.getRect(find.byKey(waveformKey));
      final gesture = await tester.createGesture();
      await gesture.down(Offset(rect.left + rect.width * 0.72, rect.top + 24));
      await gesture.moveBy(const Offset(-25, -2));
      await gesture.moveBy(const Offset(-75, -8));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(viewport, isNotNull);
      expect(viewport!.$1, greaterThan(3000));
      expect(viewport!.$2 - viewport!.$1, closeTo(4000, 0.001));
      expect(scrollController.offset, 0);
    },
  );

  testWidgets('symmetric pinch keeps the midpoint timeline time anchored', (
    tester,
  ) async {
    (double, double)? viewport;
    await pumpWaveform(
      tester,
      viewportStartMs: 2500,
      viewportEndMs: 8500,
      onViewportChanged: (start, end) => viewport = (start, end),
    );
    final rect = tester.getRect(find.byKey(waveformKey));
    final midpointY = rect.center.dy;
    final first = await tester.createGesture(pointer: 1);
    final second = await tester.createGesture(pointer: 2);

    await first.down(Offset(rect.left + rect.width * 0.4, midpointY));
    await second.down(Offset(rect.left + rect.width * 0.6, midpointY));
    await first.moveTo(Offset(rect.left + rect.width * 0.2, midpointY));
    await second.moveTo(Offset(rect.left + rect.width * 0.8, midpointY));
    await tester.pump();

    expect(viewport, isNotNull);
    final zoomedSpan = viewport!.$2 - viewport!.$1;
    expect(zoomedSpan, lessThan(6000));
    expect(
      viewport!.$1 + zoomedSpan * 0.5,
      closeTo(5500, 0.001),
      reason: 'the time under the stationary gesture midpoint must not move',
    );

    await first.up();
    await second.up();
  });

  testWidgets('overview drag preserves an off-center viewport grab offset', (
    tester,
  ) async {
    final viewports = <(double, double)>[];
    await pumpWaveform(
      tester,
      viewportStartMs: 2000,
      viewportEndMs: 4000,
      onViewportChanged: (start, end) => viewports.add((start, end)),
      overview: true,
      durationMs: 10000,
    );
    final rect = tester.getRect(find.byKey(waveformKey));
    final gesture = await tester.createGesture();
    await gesture.down(Offset(rect.left + rect.width * 0.72, rect.top + 24));

    await gesture.moveBy(const Offset(20, 0));
    await gesture.moveBy(const Offset(10, 0));
    expect(viewports, isNotEmpty);
    expect(viewports.last.$1, closeTo(2750, 0.001));
    expect(viewports.last.$2, closeTo(4750, 0.001));

    await gesture.moveBy(const Offset(40, 0));
    expect(viewports.last.$1, closeTo(3750, 0.001));
    expect(viewports.last.$2, closeTo(5750, 0.001));
    await gesture.up();
  });
}
