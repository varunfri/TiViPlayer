import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import '../../providers/tv_state_provider.dart';

/// Mutually exclusive state machine for VLC-style touch gestures.
enum PlayerGestureState {
  idle,
  seeking,
  adjustingVolume,
  adjustingBrightness,
  pinching,
}

enum DoubleTapZone { left, center, right }

/// Snapshot of the transient double-tap ripple/arc feedback badge.
class DoubleTapFeedback {
  final DoubleTapZone zone;
  final int cumulativeDeltaMs;
  final int sequence;

  const DoubleTapFeedback({
    required this.zone,
    required this.cumulativeDeltaMs,
    required this.sequence,
  });
}

/// Decoupled, unit-testable controller implementing VLC-style touch gestures:
/// - Horizontal swipe variable-distance seeking (preview-only during drag, commits on release)
/// - Split-screen vertical swipe for window brightness (left) and media volume (right)
/// - Strict axis locking with orthogonal drift ignored until touch release
/// - Stacked double-tap zones (left -10s, center play/pause, right +10s) within 600ms
/// - Two-finger pinch aspect-ratio toggle (Cover / Contain) suppressing single-finger drags
/// - Edge dead zones (28dp) protecting system back and notification shade gestures
/// - Live-stream seek disabling, boundary clamping, and controls-lock flag (hides UI chrome and blocks timestamp seek gestures while keeping brightness/volume/pinch active)
class PlayerGestureController extends ChangeNotifier {
  static const double edgeDeadZone = 28.0;
  static const double touchSlop = 12.0;
  static const Duration doubleTapWindow = Duration(milliseconds: 600);
  static const Duration singleTapDelay = Duration(milliseconds: 260);
  static const int doubleTapSeekStepMs = 10000;
  static const double pinchZoomInThreshold = 1.15;
  static const double pinchZoomOutThreshold = 0.85;
  static const double verticalDragSensitivity = 0.72;
  static const double minBrightness = 0.01;

  final void Function(Duration targetPosition) onCommitSeek;
  final void Function(double volume) onVolumeChanged;
  final void Function(double brightness) onBrightnessChanged;
  final VoidCallback onTogglePlayPause;
  final void Function(VideoScaleMode mode, String badgeLabel)
  onScaleModeChanged;
  final VoidCallback onSingleTap;
  final VoidCallback? onInteractionStarted;
  final VoidCallback? onInteractionEnded;

  PlayerGestureState _state = PlayerGestureState.idle;
  bool _isControlsLocked = false;
  bool _gesturesEnabled = true;

  // Active pointer tracking
  int _activePointers = 0;
  Offset? _dragStartPosition;
  Offset? _lastFocalPoint;
  double _cumulativeDx = 0.0;
  double _cumulativeDy = 0.0;
  bool _gestureIgnoredInDeadZone = false;
  bool _pinchCommittedForCurrentGesture = false;

  // Seek preview state (updated at 60fps without calling player.seekTo)
  int _seekStartPositionMs = 0;
  int _seekTargetPositionMs = 0;
  int _seekDeltaMs = 0;
  int _seekDurationMs = 0;

  // Volume & brightness values (0.0..1.0)
  double _brightness = 0.7;
  double _volume = 0.5;
  double _dragStartBrightness = 0.7;
  double _dragStartVolume = 0.5;

  // Transient HUD badge state
  String? _zoomBadgeLabel;
  Timer? _hudClearTimer;
  Timer? _singleTapTimer;
  Timer? _doubleTapResetTimer;

  // Double-tap stacking state
  DateTime? _lastTapTime;
  DoubleTapZone? _lastTapZone;
  int _stackedSeekDeltaMs = 0;
  int _stackedSeekBasePositionMs = 0;
  int _doubleTapSequence = 0;
  DoubleTapFeedback? _doubleTapFeedback;

  PlayerGestureController({
    required this.onCommitSeek,
    required this.onVolumeChanged,
    required this.onBrightnessChanged,
    required this.onTogglePlayPause,
    required this.onScaleModeChanged,
    required this.onSingleTap,
    this.onInteractionStarted,
    this.onInteractionEnded,
  });

  PlayerGestureState get state => _state;
  bool get isControlsLocked => _isControlsLocked;
  bool get gesturesEnabled => _gesturesEnabled;
  int get activePointers => _activePointers;

  int get seekStartPositionMs => _seekStartPositionMs;
  int get seekTargetPositionMs => _seekTargetPositionMs;
  int get seekDeltaMs => _seekDeltaMs;
  int get seekDurationMs => _seekDurationMs;
  double get seekProgress => _seekDurationMs > 0
      ? (_seekTargetPositionMs / _seekDurationMs).clamp(0.0, 1.0)
      : 0.0;

  double get brightness => _brightness;
  double get volume => _volume;
  String? get zoomBadgeLabel => _zoomBadgeLabel;
  DoubleTapFeedback? get doubleTapFeedback => _doubleTapFeedback;

  void setControlsLocked(bool locked) {
    if (_isControlsLocked == locked) return;
    _isControlsLocked = locked;
    notifyListeners();
  }

  void setGesturesEnabled(bool enabled) {
    if (_gesturesEnabled == enabled) return;
    _gesturesEnabled = enabled;
    if (!enabled) {
      cancelActiveGesture();
    }
    notifyListeners();
  }

  void syncBrightness(double value) {
    _brightness = value.clamp(minBrightness, 1.0);
  }

  void syncVolume(double value) {
    _volume = value.clamp(0.0, 1.0);
  }

  void onPointerDown() {
    _activePointers++;
    if (_activePointers > 1 &&
        _state != PlayerGestureState.idle &&
        _state != PlayerGestureState.pinching) {
      _transitionToPinching();
    }
  }

  void onPointerUpOrCancel() {
    if (_activePointers > 0) _activePointers--;
  }

  /// Returns true when [pos] lies inside the top/bottom/left/right edge dead zones.
  static bool isInEdgeDeadZone(
    Offset pos,
    Size viewport, {
    double deadZone = edgeDeadZone,
  }) {
    if (viewport.width <= deadZone * 2 || viewport.height <= deadZone * 2) {
      return false;
    }
    return pos.dx < deadZone ||
        pos.dx > viewport.width - deadZone ||
        pos.dy < deadZone ||
        pos.dy > viewport.height - deadZone;
  }

  /// Classifies horizontal tap position into left (<35%), center (35–65%), or right (>65%).
  static DoubleTapZone classifyDoubleTapZone(double x, double width) {
    if (width <= 0) return DoubleTapZone.center;
    if (x < width * 0.35) return DoubleTapZone.left;
    if (x > width * 0.65) return DoubleTapZone.right;
    return DoubleTapZone.center;
  }

  /// Dynamic VLC-style horizontal seek window scaled to stream length:
  /// short clips (<=60s) map 1:1 to full clip duration; longer streams scale at
  /// 15% of duration clamped between 60s and 180s (3 min).
  static int computeMaxSwipeSeekWindowMs(int durationMs) {
    if (durationMs <= 0) return 0;
    if (durationMs <= 60000) return durationMs;
    return (durationMs * 0.15).round().clamp(60000, 180000);
  }

  /// Computes a variable-distance seek delta using a gentle non-linear curve so
  /// tiny drags give second-level precision and wide drags cover more timeline.
  static int computeSwipeSeekDeltaMs({
    required double dragDeltaX,
    required double screenWidth,
    required int durationMs,
  }) {
    if (screenWidth <= 0 || durationMs <= 0) return 0;
    final windowMs = computeMaxSwipeSeekWindowMs(durationMs);
    final normalized = (dragDeltaX / screenWidth).clamp(-1.0, 1.0);
    final absN = normalized.abs();
    // Linear base + mild quadratic acceleration for natural VLC feel.
    final curved = absN * 0.85 + (absN * absN) * 0.5;
    final signed = normalized.isNegative ? -curved : curved;
    return (signed * windowMs).round();
  }

  /// Formats milliseconds into `MM:SS` or `HH:MM:SS`.
  static String formatTimestamp(int ms) {
    final safeSeconds = math.max(0, ms) ~/ 1000;
    final h = safeSeconds ~/ 3600;
    final m = (safeSeconds % 3600) ~/ 60;
    final s = safeSeconds % 60;
    final mm = m.toString().padLeft(h > 0 ? 2 : 1, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  /// Formats signed millisecond delta into `(+00:45)` / `(-00:10)` style inner text.
  static String formatSignedDelta(int deltaMs) {
    final sign = deltaMs >= 0 ? '+' : '-';
    final totalSeconds = deltaMs.abs() ~/ 1000;
    final h = totalSeconds ~/ 3600;
    final m = (totalSeconds % 3600) ~/ 60;
    final s = totalSeconds % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$sign$h:$mm:$ss' : '$sign$mm:$ss';
  }

  String get seekPreviewLabel =>
      '${formatTimestamp(_seekTargetPositionMs)} (${formatSignedDelta(_seekDeltaMs)})';

  /// Handles single/double tap with 600ms stacking window on left/right zones.
  void handleTapUp({
    required Offset localPosition,
    required Size viewport,
    required bool isLive,
    required int currentPositionMs,
    required int durationMs,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final zone = classifyDoubleTapZone(localPosition.dx, viewport.width);
    final withinWindow =
        _lastTapTime != null &&
        timestamp.difference(_lastTapTime!) <= doubleTapWindow &&
        _lastTapZone == zone;

    final bool isSeekZone =
        zone == DoubleTapZone.left || zone == DoubleTapZone.right;
    final bool canSeek = !isLive && durationMs > 0;

    if (withinWindow) {
      _singleTapTimer?.cancel();
      _singleTapTimer = null;
      _lastTapTime = timestamp;
      _lastTapZone = zone;

      if (zone == DoubleTapZone.center) {
        _stackedSeekDeltaMs = 0;
        _doubleTapSequence++;
        _doubleTapFeedback = DoubleTapFeedback(
          zone: DoubleTapZone.center,
          cumulativeDeltaMs: 0,
          sequence: _doubleTapSequence,
        );
        onTogglePlayPause();
        _scheduleDoubleTapClear();
        notifyListeners();
        return;
      }

      if (!canSeek || !isSeekZone || _isControlsLocked) {
        return;
      }

      final step = zone == DoubleTapZone.left
          ? -doubleTapSeekStepMs
          : doubleTapSeekStepMs;
      if (_stackedSeekDeltaMs == 0) {
        _stackedSeekBasePositionMs = currentPositionMs;
      }
      _stackedSeekDeltaMs += step;
      final rawTarget = _stackedSeekBasePositionMs + _stackedSeekDeltaMs;
      final clampedTarget = rawTarget.clamp(0, durationMs);
      final actualDelta = clampedTarget - _stackedSeekBasePositionMs;

      _doubleTapSequence++;
      _doubleTapFeedback = DoubleTapFeedback(
        zone: zone,
        cumulativeDeltaMs: actualDelta != 0 ? actualDelta : _stackedSeekDeltaMs,
        sequence: _doubleTapSequence,
      );
      onCommitSeek(Duration(milliseconds: clampedTarget));
      _scheduleDoubleTapClear();
      notifyListeners();
      return;
    }

    // First tap: record timestamp/zone and wait briefly to distinguish single vs double tap.
    _lastTapTime = timestamp;
    _lastTapZone = zone;
    _stackedSeekDeltaMs = 0;
    _singleTapTimer?.cancel();
    _singleTapTimer = Timer(singleTapDelay, () {
      _singleTapTimer = null;
      onSingleTap();
    });
  }

  /// Begins a scale/pan gesture (handles both single-finger drags and 2-finger pinch).
  void handleScaleStart({
    required Offset localFocalPoint,
    required Size viewport,
    required int pointerCount,
    required int currentPositionMs,
    required int durationMs,
  }) {
    if (!_gesturesEnabled) {
      _gestureIgnoredInDeadZone = true;
      return;
    }
    _hudClearTimer?.cancel();
    _pinchCommittedForCurrentGesture = false;
    _dragStartPosition = localFocalPoint;
    _lastFocalPoint = localFocalPoint;
    _cumulativeDx = 0.0;
    _cumulativeDy = 0.0;
    _seekStartPositionMs = currentPositionMs.clamp(
      0,
      durationMs > 0 ? durationMs : 0,
    );
    _seekTargetPositionMs = _seekStartPositionMs;
    _seekDeltaMs = 0;
    _seekDurationMs = durationMs;
    _dragStartBrightness = _brightness;
    _dragStartVolume = _volume;

    if (pointerCount > 1 || _activePointers > 1) {
      _gestureIgnoredInDeadZone = false;
      _transitionToPinching();
      return;
    }

    _gestureIgnoredInDeadZone = isInEdgeDeadZone(localFocalPoint, viewport);
  }

  /// Processes drag / pinch updates with strict axis locking and no mid-drag seek spam.
  void handleScaleUpdate({
    required Offset localFocalPoint,
    required Size viewport,
    required int pointerCount,
    required double scale,
    required bool isLive,
    required int durationMs,
  }) {
    if (!_gesturesEnabled) return;

    // Two-finger pinch suppresses all single-finger gestures immediately.
    if (pointerCount > 1 || _activePointers > 1) {
      if (_state != PlayerGestureState.pinching) {
        _transitionToPinching();
      }
      if (!_pinchCommittedForCurrentGesture) {
        if (scale > pinchZoomInThreshold) {
          _pinchCommittedForCurrentGesture = true;
          _zoomBadgeLabel = 'Zoom: Fill';
          onScaleModeChanged(VideoScaleMode.cover, 'Zoom: Fill');
          notifyListeners();
        } else if (scale < pinchZoomOutThreshold) {
          _pinchCommittedForCurrentGesture = true;
          _zoomBadgeLabel = 'Zoom: Fit';
          onScaleModeChanged(VideoScaleMode.contain, 'Zoom: Fit');
          notifyListeners();
        }
      }
      return;
    }

    if (_state == PlayerGestureState.pinching) return;
    if (_gestureIgnoredInDeadZone || _dragStartPosition == null) return;

    final prev = _lastFocalPoint ?? localFocalPoint;
    final stepDy = localFocalPoint.dy - prev.dy;
    _lastFocalPoint = localFocalPoint;

    _cumulativeDx = localFocalPoint.dx - _dragStartPosition!.dx;
    _cumulativeDy = localFocalPoint.dy - _dragStartPosition!.dy;

    // Lock axis on first movement past touch slop.
    if (_state == PlayerGestureState.idle) {
      final absDx = _cumulativeDx.abs();
      final absDy = _cumulativeDy.abs();
      if (absDx < touchSlop && absDy < touchSlop) return;

      _singleTapTimer?.cancel();
      _singleTapTimer = null;
      onInteractionStarted?.call();

      if (absDx >= absDy) {
        if (_isControlsLocked || isLive || durationMs <= 0) {
          _gestureIgnoredInDeadZone = true;
          return;
        }
        _seekDurationMs = durationMs;
        _state = PlayerGestureState.seeking;
      } else {
        final isLeft = _dragStartPosition!.dx < viewport.width * 0.5;
        _state = isLeft
            ? PlayerGestureState.adjustingBrightness
            : PlayerGestureState.adjustingVolume;
      }
    }

    switch (_state) {
      case PlayerGestureState.seeking:
        final deltaMs = computeSwipeSeekDeltaMs(
          dragDeltaX: _cumulativeDx,
          screenWidth: viewport.width,
          durationMs: _seekDurationMs,
        );
        final clamped = (_seekStartPositionMs + deltaMs).clamp(
          0,
          _seekDurationMs,
        );
        _seekTargetPositionMs = clamped;
        _seekDeltaMs = clamped - _seekStartPositionMs;
        notifyListeners();
        break;
      case PlayerGestureState.adjustingBrightness:
        if (viewport.height <= 0) return;
        final totalDelta =
            -_cumulativeDy / (viewport.height * verticalDragSensitivity);
        final next = (_dragStartBrightness + totalDelta).clamp(
          minBrightness,
          1.0,
        );
        if ((next - _brightness).abs() > 0.002 || stepDy != 0) {
          _brightness = next;
          onBrightnessChanged(_brightness);
          notifyListeners();
        }
        break;
      case PlayerGestureState.adjustingVolume:
        if (viewport.height <= 0) return;
        final totalDelta =
            -_cumulativeDy / (viewport.height * verticalDragSensitivity);
        final next = (_dragStartVolume + totalDelta).clamp(0.0, 1.0);
        if ((next - _volume).abs() > 0.002 || stepDy != 0) {
          _volume = next;
          onVolumeChanged(_volume);
          notifyListeners();
        }
        break;
      case PlayerGestureState.idle:
      case PlayerGestureState.pinching:
        break;
    }
  }

  /// Ends active gesture, committing final seek ONCE on release for zero decoder stutter.
  void handleScaleEnd() {
    final finishedState = _state;
    final targetMs = _seekTargetPositionMs;
    final deltaMs = _seekDeltaMs;

    if (finishedState == PlayerGestureState.seeking && deltaMs != 0) {
      onCommitSeek(Duration(milliseconds: targetMs));
    }

    _state = PlayerGestureState.idle;
    _dragStartPosition = null;
    _lastFocalPoint = null;
    _cumulativeDx = 0.0;
    _cumulativeDy = 0.0;
    _gestureIgnoredInDeadZone = false;
    _pinchCommittedForCurrentGesture = false;

    if (finishedState != PlayerGestureState.idle) {
      onInteractionEnded?.call();
      _hudClearTimer?.cancel();
      _hudClearTimer = Timer(const Duration(milliseconds: 650), () {
        _zoomBadgeLabel = null;
        notifyListeners();
      });
      notifyListeners();
    }
  }

  void cancelActiveGesture() {
    if (_state == PlayerGestureState.idle) return;
    _state = PlayerGestureState.idle;
    _dragStartPosition = null;
    _lastFocalPoint = null;
    _cumulativeDx = 0.0;
    _cumulativeDy = 0.0;
    _gestureIgnoredInDeadZone = false;
    _pinchCommittedForCurrentGesture = false;
    onInteractionEnded?.call();
    notifyListeners();
  }

  void _transitionToPinching() {
    _singleTapTimer?.cancel();
    _singleTapTimer = null;
    _state = PlayerGestureState.pinching;
    _seekDeltaMs = 0;
    notifyListeners();
  }

  void _scheduleDoubleTapClear() {
    _doubleTapResetTimer?.cancel();
    _doubleTapResetTimer = Timer(doubleTapWindow, () {
      _clearDoubleTapTracking();
      notifyListeners();
    });
  }

  void _clearDoubleTapTracking() {
    _doubleTapResetTimer?.cancel();
    _doubleTapResetTimer = null;
    _lastTapTime = null;
    _lastTapZone = null;
    _stackedSeekDeltaMs = 0;
    _doubleTapFeedback = null;
  }

  @override
  void dispose() {
    _hudClearTimer?.cancel();
    _singleTapTimer?.cancel();
    _doubleTapResetTimer?.cancel();
    super.dispose();
  }
}
