import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tv_player_app/providers/tv_state_provider.dart';
import 'package:tv_player_app/ui/widgets/player_gesture_controller.dart';

void main() {
  const viewport = Size(800, 400);
  const tenMinMs = 600000;
  const twoHourMs = 7200000;

  late List<Duration> committedSeeks;
  late List<double> volumeEvents;
  late List<double> brightnessEvents;
  late int playPauseCount;
  late List<(VideoScaleMode, String)> scaleEvents;
  late int singleTapCount;
  late int interactionStarts;
  late int interactionEnds;
  late PlayerGestureController controller;

  setUp(() {
    committedSeeks = [];
    volumeEvents = [];
    brightnessEvents = [];
    playPauseCount = 0;
    scaleEvents = [];
    singleTapCount = 0;
    interactionStarts = 0;
    interactionEnds = 0;

    controller = PlayerGestureController(
      onCommitSeek: committedSeeks.add,
      onVolumeChanged: volumeEvents.add,
      onBrightnessChanged: brightnessEvents.add,
      onTogglePlayPause: () => playPauseCount++,
      onScaleModeChanged: (mode, label) => scaleEvents.add((mode, label)),
      onSingleTap: () => singleTapCount++,
      onInteractionStarted: () => interactionStarts++,
      onInteractionEnded: () => interactionEnds++,
    );
  });

  tearDown(() {
    controller.dispose();
  });

  group('PlayerGestureController math & formatting', () {
    test('scales swipe seek window dynamically with floor and cap', () {
      expect(PlayerGestureController.computeMaxSwipeSeekWindowMs(0), 0);
      expect(PlayerGestureController.computeMaxSwipeSeekWindowMs(40000), 40000);
      expect(
        PlayerGestureController.computeMaxSwipeSeekWindowMs(tenMinMs),
        90000,
      );
      expect(
        PlayerGestureController.computeMaxSwipeSeekWindowMs(twoHourMs),
        180000,
      );
    });

    test('formats timestamps and signed deltas cleanly', () {
      expect(PlayerGestureController.formatTimestamp(45000), '0:45');
      expect(PlayerGestureController.formatTimestamp(4462000), '1:14:22');
      expect(PlayerGestureController.formatSignedDelta(45000), '+00:45');
      expect(PlayerGestureController.formatSignedDelta(-10000), '-00:10');
    });

    test('detects edge dead zones and double-tap spatial zones', () {
      expect(
        PlayerGestureController.isInEdgeDeadZone(
          const Offset(10, 200),
          viewport,
        ),
        isTrue,
      );
      expect(
        PlayerGestureController.isInEdgeDeadZone(
          const Offset(790, 200),
          viewport,
        ),
        isTrue,
      );
      expect(
        PlayerGestureController.isInEdgeDeadZone(
          const Offset(400, 12),
          viewport,
        ),
        isTrue,
      );
      expect(
        PlayerGestureController.isInEdgeDeadZone(
          const Offset(400, 390),
          viewport,
        ),
        isTrue,
      );
      expect(
        PlayerGestureController.isInEdgeDeadZone(
          const Offset(400, 200),
          viewport,
        ),
        isFalse,
      );

      expect(
        PlayerGestureController.classifyDoubleTapZone(100, 800),
        DoubleTapZone.left,
      );
      expect(
        PlayerGestureController.classifyDoubleTapZone(400, 800),
        DoubleTapZone.center,
      );
      expect(
        PlayerGestureController.classifyDoubleTapZone(700, 800),
        DoubleTapZone.right,
      );
    });
  });

  group('Horizontal swipe seeking & axis locking', () {
    test('previews seek without spamming seekTo and commits once on release', () {
      controller.handleScaleStart(
        localFocalPoint: const Offset(300, 200),
        viewport: viewport,
        pointerCount: 1,
        currentPositionMs: 120000,
        durationMs: tenMinMs,
      );

      // Move right by 200px (25% of screen)
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(500, 200),
        viewport: viewport,
        pointerCount: 1,
        scale: 1.0,
        isLive: false,
        durationMs: tenMinMs,
      );
      expect(controller.state, PlayerGestureState.seeking);
      expect(controller.seekDeltaMs, greaterThan(0));
      expect(committedSeeks, isEmpty);
      expect(interactionStarts, 1);

      // Drift vertically while locked on horizontal axis — volume/brightness stay untouched
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(500, 60),
        viewport: viewport,
        pointerCount: 1,
        scale: 1.0,
        isLive: false,
        durationMs: tenMinMs,
      );
      expect(controller.state, PlayerGestureState.seeking);
      expect(volumeEvents, isEmpty);
      expect(brightnessEvents, isEmpty);

      // Reverse direction mid-drag before release
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(100, 60),
        viewport: viewport,
        pointerCount: 1,
        scale: 1.0,
        isLive: false,
        durationMs: tenMinMs,
      );
      expect(controller.seekDeltaMs, lessThan(0));
      expect(committedSeeks, isEmpty);

      final expectedTarget = controller.seekTargetPositionMs;
      controller.handleScaleEnd();

      expect(committedSeeks, [Duration(milliseconds: expectedTarget)]);
      expect(controller.state, PlayerGestureState.idle);
      expect(interactionEnds, 1);
    });

    test('clamps seek target strictly within [0, durationMs]', () {
      controller.handleScaleStart(
        localFocalPoint: const Offset(100, 200),
        viewport: viewport,
        pointerCount: 1,
        currentPositionMs: 5000,
        durationMs: 30000,
      );
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(-400, 200),
        viewport: viewport,
        pointerCount: 1,
        scale: 1.0,
        isLive: false,
        durationMs: 30000,
      );
      expect(controller.seekTargetPositionMs, 0);
      controller.handleScaleEnd();
      expect(committedSeeks.last, Duration.zero);
    });

    test('disables horizontal seeking cleanly for live streams', () {
      controller.handleScaleStart(
        localFocalPoint: const Offset(300, 200),
        viewport: viewport,
        pointerCount: 1,
        currentPositionMs: 0,
        durationMs: 0,
      );
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(550, 200),
        viewport: viewport,
        pointerCount: 1,
        scale: 1.0,
        isLive: true,
        durationMs: 0,
      );
      controller.handleScaleEnd();

      expect(controller.state, PlayerGestureState.idle);
      expect(committedSeeks, isEmpty);
    });

    test('ignores drags starting inside system edge dead zones', () {
      controller.handleScaleStart(
        localFocalPoint: const Offset(8, 200),
        viewport: viewport,
        pointerCount: 1,
        currentPositionMs: 60000,
        durationMs: tenMinMs,
      );
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(300, 200),
        viewport: viewport,
        pointerCount: 1,
        scale: 1.0,
        isLive: false,
        durationMs: tenMinMs,
      );
      controller.handleScaleEnd();

      expect(controller.state, PlayerGestureState.idle);
      expect(committedSeeks, isEmpty);
      expect(brightnessEvents, isEmpty);
    });
  });

  group('Vertical brightness/volume, double-tap, pinch & lock', () {
    test('adjusts brightness on left half and volume on right half', () {
      controller.syncBrightness(0.5);
      controller.handleScaleStart(
        localFocalPoint: const Offset(150, 250),
        viewport: viewport,
        pointerCount: 1,
        currentPositionMs: 0,
        durationMs: tenMinMs,
      );
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(150, 150),
        viewport: viewport,
        pointerCount: 1,
        scale: 1.0,
        isLive: false,
        durationMs: tenMinMs,
      );
      expect(controller.state, PlayerGestureState.adjustingBrightness);
      expect(brightnessEvents.last, greaterThan(0.5));
      expect(volumeEvents, isEmpty);
      controller.handleScaleEnd();

      controller.syncVolume(0.5);
      controller.handleScaleStart(
        localFocalPoint: const Offset(650, 150),
        viewport: viewport,
        pointerCount: 1,
        currentPositionMs: 0,
        durationMs: tenMinMs,
      );
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(650, 250),
        viewport: viewport,
        pointerCount: 1,
        scale: 1.0,
        isLive: false,
        durationMs: tenMinMs,
      );
      expect(controller.state, PlayerGestureState.adjustingVolume);
      expect(volumeEvents.last, lessThan(0.5));
      controller.handleScaleEnd();
    });

    test(
      'stacks consecutive double-taps within 600ms and toggles center play/pause',
      () {
        final t0 = DateTime(2026, 12, 29, 12, 0, 0);

        // Right zone: +10s -> +20s -> +30s
        for (int i = 0; i < 4; i++) {
          controller.handleTapUp(
            localPosition: const Offset(700, 200),
            viewport: viewport,
            isLive: false,
            currentPositionMs: 100000,
            durationMs: tenMinMs,
            now: t0.add(Duration(milliseconds: i * 200)),
          );
        }
        expect(committedSeeks, [
          const Duration(milliseconds: 110000),
          const Duration(milliseconds: 120000),
          const Duration(milliseconds: 130000),
        ]);
        expect(controller.doubleTapFeedback?.cumulativeDeltaMs, 30000);

        // Center zone double-tap toggles play/pause
        final tCenter = t0.add(const Duration(seconds: 2));
        controller.handleTapUp(
          localPosition: const Offset(400, 200),
          viewport: viewport,
          isLive: false,
          currentPositionMs: 130000,
          durationMs: tenMinMs,
          now: tCenter,
        );
        controller.handleTapUp(
          localPosition: const Offset(400, 200),
          viewport: viewport,
          isLive: false,
          currentPositionMs: 130000,
          durationMs: tenMinMs,
          now: tCenter.add(const Duration(milliseconds: 220)),
        );
        expect(playPauseCount, 1);

        // Live streams disable left/right double-tap seek
        final prevSeeks = committedSeeks.length;
        final tLive = tCenter.add(const Duration(seconds: 2));
        controller.handleTapUp(
          localPosition: const Offset(100, 200),
          viewport: viewport,
          isLive: true,
          currentPositionMs: 0,
          durationMs: 0,
          now: tLive,
        );
        controller.handleTapUp(
          localPosition: const Offset(100, 200),
          viewport: viewport,
          isLive: true,
          currentPositionMs: 0,
          durationMs: 0,
          now: tLive.add(const Duration(milliseconds: 200)),
        );
        expect(committedSeeks.length, prevSeeks);
      },
    );

    test('pinch cancels single-finger seek and toggles Cover/Contain', () {
      controller.handleScaleStart(
        localFocalPoint: const Offset(300, 200),
        viewport: viewport,
        pointerCount: 1,
        currentPositionMs: 100000,
        durationMs: tenMinMs,
      );
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(420, 200),
        viewport: viewport,
        pointerCount: 1,
        scale: 1.0,
        isLive: false,
        durationMs: tenMinMs,
      );
      expect(controller.state, PlayerGestureState.seeking);

      // Second finger arrives and pinches outward (>1.15)
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(420, 200),
        viewport: viewport,
        pointerCount: 2,
        scale: 1.25,
        isLive: false,
        durationMs: tenMinMs,
      );
      controller.handleScaleEnd();
      expect(committedSeeks, isEmpty);
      expect(scaleEvents, [(VideoScaleMode.cover, 'Zoom: Fill')]);

      // Pinch inward (<0.85) restores Contain
      controller.handleScaleStart(
        localFocalPoint: const Offset(400, 200),
        viewport: viewport,
        pointerCount: 2,
        currentPositionMs: 100000,
        durationMs: tenMinMs,
      );
      controller.handleScaleUpdate(
        localFocalPoint: const Offset(400, 200),
        viewport: viewport,
        pointerCount: 2,
        scale: 0.78,
        isLive: false,
        durationMs: tenMinMs,
      );
      controller.handleScaleEnd();
      expect(scaleEvents.last, (VideoScaleMode.contain, 'Zoom: Fit'));
    });

    test(
      'controls lock blocks timestamp seek gestures while keeping volume, brightness, and pinch active',
      () {
        controller.setControlsLocked(true);
        expect(controller.isControlsLocked, isTrue);

        // Horizontal swipe seeking must be blocked when locked
        controller.handleScaleStart(
          localFocalPoint: const Offset(300, 200),
          viewport: viewport,
          pointerCount: 1,
          currentPositionMs: 100000,
          durationMs: tenMinMs,
        );
        controller.handleScaleUpdate(
          localFocalPoint: const Offset(500, 200),
          viewport: viewport,
          pointerCount: 1,
          scale: 1.0,
          isLive: false,
          durationMs: tenMinMs,
        );
        expect(controller.state, isNot(PlayerGestureState.seeking));
        controller.handleScaleEnd();
        expect(committedSeeks, isEmpty);

        // Double-tap right (+10s) seek must be blocked when locked
        final t0 = DateTime(2026, 12, 29, 12, 5, 0);
        controller.handleTapUp(
          localPosition: const Offset(700, 200),
          viewport: viewport,
          isLive: false,
          currentPositionMs: 100000,
          durationMs: tenMinMs,
          now: t0,
        );
        controller.handleTapUp(
          localPosition: const Offset(700, 200),
          viewport: viewport,
          isLive: false,
          currentPositionMs: 100000,
          durationMs: tenMinMs,
          now: t0.add(const Duration(milliseconds: 200)),
        );
        expect(committedSeeks, isEmpty);
        expect(controller.doubleTapFeedback, isNull);

        // Vertical volume drag still works while locked
        controller.handleScaleStart(
          localFocalPoint: const Offset(650, 250),
          viewport: viewport,
          pointerCount: 1,
          currentPositionMs: 100000,
          durationMs: tenMinMs,
        );
        controller.handleScaleUpdate(
          localFocalPoint: const Offset(650, 150),
          viewport: viewport,
          pointerCount: 1,
          scale: 1.0,
          isLive: false,
          durationMs: tenMinMs,
        );
        controller.handleScaleEnd();
        expect(volumeEvents, isNotEmpty);

        // Two-finger pinch zoom still works while locked
        controller.handleScaleStart(
          localFocalPoint: const Offset(300, 200),
          viewport: viewport,
          pointerCount: 2,
          currentPositionMs: 100000,
          durationMs: tenMinMs,
        );
        controller.handleScaleUpdate(
          localFocalPoint: const Offset(400, 200),
          viewport: viewport,
          pointerCount: 2,
          scale: 1.3,
          isLive: false,
          durationMs: tenMinMs,
        );
        controller.handleScaleEnd();
        expect(scaleEvents, [(VideoScaleMode.cover, 'Zoom: Fill')]);
        expect(controller.isControlsLocked, isTrue);
      },
    );
  });
}
