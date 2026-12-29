import 'dart:async';
import 'package:flutter/material.dart';
import '../../providers/tv_state_provider.dart';
import '../theme.dart';

/// Smooth YouTube-style in-app floating PiP overlay used across all platforms
/// (Android Mobile, iOS, Desktop in-app mode, and Web).
///
/// Features:
/// - Spring-like entrance animation (scale + fade)
/// - Free drag with velocity-based 4-corner snapping
/// - Swipe sideways past the edge to dismiss
/// - Pinch to resize (0.8x .. 1.4x)
/// - Tap to toggle minimal controls (Play/Pause, Expand, Close) with auto-hide
/// - Double-tap to expand back to full player
class SmoothPipOverlay extends StatefulWidget {
  final TvStateProvider tvState;
  final Widget playerWidget;
  final bool isMobile;
  final Size viewportSize;
  final double bottomOffset;
  final VoidCallback onExpand;
  final VoidCallback onClose;

  const SmoothPipOverlay({
    super.key,
    required this.tvState,
    required this.playerWidget,
    required this.isMobile,
    required this.viewportSize,
    required this.onExpand,
    required this.onClose,
    this.bottomOffset = 16.0,
  });

  @override
  State<SmoothPipOverlay> createState() => _SmoothPipOverlayState();
}

class _SmoothPipOverlayState extends State<SmoothPipOverlay>
    with SingleTickerProviderStateMixin {
  Offset? _offset;
  double _scaleFactor = 1.0;
  double _baseScaleFactor = 1.0;
  bool _isDragging = false;
  bool _isDismissing = false;
  bool _showControls = true;
  Timer? _hideControlsTimer;
  late final AnimationController _entranceController;
  late final Animation<double> _entranceScale;
  late final Animation<double> _entranceOpacity;

  @override
  void initState() {
    super.initState();
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _entranceScale = Tween<double>(begin: 0.86, end: 1.0).animate(
      CurvedAnimation(parent: _entranceController, curve: Curves.easeOutBack),
    );
    _entranceOpacity = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _entranceController, curve: Curves.easeOutCubic),
    );
    _entranceController.forward();
    _scheduleHideControls();
  }

  void _scheduleHideControls() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _showControls && !_isDragging) {
        setState(() => _showControls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) {
      _scheduleHideControls();
    } else {
      _hideControlsTimer?.cancel();
    }
  }

  void _dismissWithSlide(double targetLeft) {
    if (_isDismissing) return;
    _hideControlsTimer?.cancel();
    setState(() {
      _isDragging = false;
      _isDismissing = true;
      _offset = Offset(targetLeft, _offset?.dy ?? 0);
    });
    Future.delayed(const Duration(milliseconds: 200), () {
      if (mounted) widget.onClose();
    });
  }

  @override
  void dispose() {
    _hideControlsTimer?.cancel();
    _entranceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tvState = widget.tvState;
    final channel = tvState.activePlayingChannel;
    final size = widget.viewportSize;
    final padding = MediaQuery.paddingOf(context);
    final baseWidth = widget.isMobile
        ? (size.width * 0.56).clamp(192.0, 260.0)
        : 360.0;
    final pipWidth = (baseWidth * _scaleFactor).clamp(
      widget.isMobile ? 160.0 : 260.0,
      (size.width - padding.horizontal - 24).clamp(180.0, 520.0),
    );
    final pipHeight = pipWidth * 9 / 16;
    final margin = widget.isMobile ? 12.0 : 24.0;

    final minLeft = padding.left + margin;
    final maxLeft = (size.width - pipWidth - padding.right - margin).clamp(
      minLeft,
      double.infinity,
    );
    final minTop = padding.top + margin;
    final maxTop =
        (size.height - pipHeight - padding.bottom - widget.bottomOffset).clamp(
          minTop,
          double.infinity,
        );

    final Offset rawPos = _offset ?? Offset(maxLeft, maxTop);
    final Offset pos = _isDismissing || _isDragging
        ? rawPos
        : Offset(
            rawPos.dx.clamp(minLeft, maxLeft),
            rawPos.dy.clamp(minTop, maxTop),
          );

    final double progress =
        (tvState.isVodStream && tvState.playbackDuration > Duration.zero)
        ? (tvState.playbackPosition.inMilliseconds /
                  tvState.playbackDuration.inMilliseconds)
              .clamp(0.0, 1.0)
        : 0.0;

    return AnimatedPositioned(
      duration: _isDragging ? Duration.zero : const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      left: pos.dx,
      top: pos.dy,
      width: pipWidth,
      height: pipHeight,
      child: FadeTransition(
        opacity: _entranceOpacity,
        child: ScaleTransition(
          scale: _entranceScale,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 180),
            opacity: _isDismissing ? 0.0 : 1.0,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleControls,
              onDoubleTap: widget.onExpand,
              onScaleStart: (_) {
                _hideControlsTimer?.cancel();
                setState(() {
                  _isDragging = true;
                  _baseScaleFactor = _scaleFactor;
                  _offset ??= Offset(maxLeft, maxTop);
                });
              },
              onScaleUpdate: (details) {
                setState(() {
                  if (details.pointerCount >= 2) {
                    _scaleFactor = (_baseScaleFactor * details.scale).clamp(
                      0.8,
                      1.4,
                    );
                  }
                  final current = _offset ?? Offset(maxLeft, maxTop);
                  _offset = Offset(
                    current.dx + details.focalPointDelta.dx,
                    (current.dy + details.focalPointDelta.dy).clamp(
                      minTop,
                      maxTop,
                    ),
                  );
                });
              },
              onScaleEnd: (details) {
                final current = _offset ?? Offset(maxLeft, maxTop);
                final vx = details.velocity.pixelsPerSecond.dx;
                final vy = details.velocity.pixelsPerSecond.dy;

                // Dismiss if flung sideways or dragged past 38% off-screen.
                final draggedOffLeft = current.dx < minLeft - pipWidth * 0.38;
                final draggedOffRight = current.dx > maxLeft + pipWidth * 0.38;
                if (draggedOffLeft || vx < -950) {
                  _dismissWithSlide(-pipWidth - 40);
                  return;
                }
                if (draggedOffRight || vx > 950) {
                  _dismissWithSlide(size.width + 40);
                  return;
                }

                // Predict resting corner using momentum (YouTube-style physics feel).
                final predictedCenterX = current.dx + pipWidth / 2 + vx * 0.16;
                final predictedCenterY = current.dy + pipHeight / 2 + vy * 0.16;
                final snapLeft = predictedCenterX < size.width / 2
                    ? minLeft
                    : maxLeft;
                final snapTop = predictedCenterY < size.height / 2
                    ? minTop
                    : maxTop;

                setState(() {
                  _isDragging = false;
                  _offset = Offset(snapLeft, snapTop);
                });
                if (_showControls) _scheduleHideControls();
              },
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.18),
                    width: 1,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.65),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    widget.playerWidget,
                    // Minimal translucent controls overlay
                    AnimatedOpacity(
                      duration: const Duration(milliseconds: 180),
                      opacity: _showControls ? 1.0 : 0.0,
                      child: IgnorePointer(
                        ignoring: !_showControls,
                        child: Container(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Color(0x99000000),
                                Color(0x33000000),
                                Color(0x99000000),
                              ],
                            ),
                          ),
                          child: Stack(
                            children: [
                              Positioned(
                                top: 2,
                                left: 8,
                                right: 2,
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        channel?.name ?? 'TiViPlayer',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    _PipIconButton(
                                      icon: Icons.open_in_full_rounded,
                                      tooltip: 'Expand',
                                      onPressed: widget.onExpand,
                                    ),
                                    _PipIconButton(
                                      icon: Icons.close_rounded,
                                      tooltip: 'Close',
                                      onPressed: widget.onClose,
                                    ),
                                  ],
                                ),
                              ),
                              Center(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Material(
                                      color: Colors.black.withValues(
                                        alpha: 0.48,
                                      ),
                                      shape: const CircleBorder(),
                                      child: InkWell(
                                        customBorder: const CircleBorder(),
                                        onTap: () {
                                          tvState.seekRelative(
                                            const Duration(seconds: -5),
                                          );
                                          _scheduleHideControls();
                                        },
                                        child: const Padding(
                                          padding: EdgeInsets.all(6),
                                          child: Icon(
                                            Icons.replay_5_rounded,
                                            color: Colors.white,
                                            size: 20,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Material(
                                      color: Colors.black.withValues(
                                        alpha: 0.48,
                                      ),
                                      shape: const CircleBorder(),
                                      child: InkWell(
                                        customBorder: const CircleBorder(),
                                        onTap: () {
                                          tvState.togglePlayPause();
                                          _scheduleHideControls();
                                        },
                                        child: Padding(
                                          padding: const EdgeInsets.all(8),
                                          child: Icon(
                                            tvState.isPlaying
                                                ? Icons.pause_rounded
                                                : Icons.play_arrow_rounded,
                                            color: Colors.white,
                                            size: 26,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Material(
                                      color: Colors.black.withValues(
                                        alpha: 0.48,
                                      ),
                                      shape: const CircleBorder(),
                                      child: InkWell(
                                        customBorder: const CircleBorder(),
                                        onTap: () {
                                          tvState.seekRelative(
                                            const Duration(seconds: 5),
                                          );
                                          _scheduleHideControls();
                                        },
                                        child: const Padding(
                                          padding: EdgeInsets.all(6),
                                          child: Icon(
                                            Icons.forward_5_rounded,
                                            color: Colors.white,
                                            size: 20,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // Subtle VOD progress indicator along bottom edge
                    if (progress > 0)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 2.5,
                          backgroundColor: Colors.white24,
                          color: TvTheme.primary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PipIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  const _PipIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: 17, color: Colors.white),
      padding: const EdgeInsets.all(4),
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      onPressed: onPressed,
    );
  }
}
