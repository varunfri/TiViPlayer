import 'dart:async';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart' hide Playlist;
import '../../providers/tv_state_provider.dart';
import '../../services/device_volume_service.dart';
import '../../services/screen_brightness_service.dart';
import '../screens/stream_settings_dialog.dart';
import '../theme.dart';
import 'player_gesture_controller.dart';

/// Clean, VLC-inspired touch player overlay for mobile portrait and fullscreen.
///
/// Gesture handling is delegated to [PlayerGestureController] for strict axis
/// locking, zero mid-drag `seekTo()` spam, stacked double-tap seeking, pinch
/// aspect-ratio toggling, dead-zone protection, and controls-lock gating.
class VlcMobilePlayerOverlay extends StatefulWidget {
  final TvStateProvider tvState;
  final bool isFullscreen;
  final VoidCallback onToggleFullscreen;
  final VoidCallback? onOpenChannels;
  final VoidCallback? onEnterPip;

  const VlcMobilePlayerOverlay({
    super.key,
    required this.tvState,
    required this.isFullscreen,
    required this.onToggleFullscreen,
    this.onOpenChannels,
    this.onEnterPip,
  });

  @override
  State<VlcMobilePlayerOverlay> createState() => _VlcMobilePlayerOverlayState();
}

class _VlcMobilePlayerOverlayState extends State<VlcMobilePlayerOverlay> {
  bool _showControls = true;
  Timer? _hideTimer;
  double _softwareBrightness = 1.0;
  bool _hasOverriddenBrightness = false;
  late final PlayerGestureController _gestureController;

  @override
  void initState() {
    super.initState();
    _gestureController = PlayerGestureController(
      onCommitSeek: (target) {
        widget.tvState.seekTo(target);
      },
      onVolumeChanged: (volume) {
        if (volume > 0.01 && widget.tvState.isMuted) {
          widget.tvState.toggleMute();
        }
        DeviceVolumeService.setVolume(volume);
      },
      onBrightnessChanged: (brightness) {
        if (ScreenBrightnessService.supportsNativeWindowBrightness) {
          _hasOverriddenBrightness = true;
          ScreenBrightnessService.setBrightness(brightness);
        } else {
          setState(() {
            _softwareBrightness = brightness.clamp(0.15, 1.0);
          });
        }
      },
      onTogglePlayPause: () {
        widget.tvState.togglePlayPause();
      },
      onScaleModeChanged: (mode, _) {
        widget.tvState.setScaleMode(mode);
      },
      onSingleTap: _toggleControls,
      onInteractionStarted: () {
        _hideTimer?.cancel();
      },
      onInteractionEnded: () {
        if (_showControls) {
          _scheduleHide();
        }
      },
    );
    _gestureController.setGesturesEnabled(widget.tvState.mobileGesturesEnabled);
    _syncHardwareValues();
    _scheduleHide();
  }

  Future<void> _syncHardwareValues() async {
    final vol = await DeviceVolumeService.getVolume();
    final bri = await ScreenBrightnessService.getBrightness();
    if (!mounted) return;
    _gestureController.syncVolume(vol);
    if (ScreenBrightnessService.supportsNativeWindowBrightness) {
      _gestureController.syncBrightness(bri);
    } else {
      _gestureController.syncBrightness(_softwareBrightness);
    }
  }

  void _resetWindowBrightnessIfNeeded() {
    if (_hasOverriddenBrightness) {
      _hasOverriddenBrightness = false;
      ScreenBrightnessService.resetBrightness();
    }
  }

  @override
  void didUpdateWidget(covariant VlcMobilePlayerOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    _gestureController.setGesturesEnabled(widget.tvState.mobileGesturesEnabled);
    if (oldWidget.isFullscreen && !widget.isFullscreen) {
      _resetWindowBrightnessIfNeeded();
      if (!ScreenBrightnessService.supportsNativeWindowBrightness &&
          _softwareBrightness != 1.0) {
        _softwareBrightness = 1.0;
        _gestureController.syncBrightness(1.0);
      }
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _resetWindowBrightnessIfNeeded();
    _gestureController.dispose();
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    final timeout = Duration(seconds: widget.tvState.osdTimeoutSeconds);
    _hideTimer = Timer(timeout, () {
      if (mounted &&
          widget.tvState.isPlaying &&
          _gestureController.state == PlayerGestureState.idle) {
        setState(() => _showControls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() {
      _showControls = !_showControls;
    });
    if (_showControls) {
      _scheduleHide();
    } else {
      _hideTimer?.cancel();
    }
  }

  void _keepControlsAlive() {
    if (!_showControls) {
      setState(() => _showControls = true);
    }
    _scheduleHide();
  }

  String _qualityBadge(Player? player) {
    if (player == null) return 'HD';
    final h =
        player.state.height ??
        player.state.videoParams.h ??
        player.state.track.video.h;
    if (h == null || h <= 0) return 'AUTO';
    if (h >= 2160) return '4K';
    if (h >= 1080) return '1080p';
    if (h >= 720) return '720p';
    return '${h}p';
  }

  String _scaleLabel(VideoScaleMode mode) {
    switch (mode) {
      case VideoScaleMode.contain:
        return 'FIT';
      case VideoScaleMode.cover:
        return 'FILL';
      case VideoScaleMode.fitWidth:
        return 'WIDTH';
      case VideoScaleMode.fitHeight:
        return 'HEIGHT';
      case VideoScaleMode.fourThree:
        return '4:3';
      case VideoScaleMode.sixteenNine:
        return '16:9';
    }
  }

  @override
  Widget build(BuildContext context) {
    final tvState = widget.tvState;
    final channel = tvState.activePlayingChannel;
    if (channel == null) return const SizedBox.shrink();

    final isLive =
        !tvState.isVodStream || tvState.playbackDuration <= Duration.zero;
    final dimAlpha = ScreenBrightnessService.supportsNativeWindowBrightness
        ? 0.0
        : (1.0 - _softwareBrightness).clamp(0.0, 0.85);

    return ListenableBuilder(
      listenable: _gestureController,
      builder: (context, _) {
        final isLocked = _gestureController.isControlsLocked;
        final gestureState = _gestureController.state;
        final doubleTapFeedback = _gestureController.doubleTapFeedback;
        final zoomBadge = _gestureController.zoomBadgeLabel;

        return Stack(
          fit: StackFit.expand,
          children: [
            // Software brightness dimming fallback for non-Android platforms
            if (dimAlpha > 0.01)
              IgnorePointer(
                child: Container(
                  color: Colors.black.withValues(alpha: dimAlpha),
                ),
              ),

            // Unified conflict-free gesture layer (always active underneath buttons)
            LayoutBuilder(
              builder: (context, constraints) {
                final viewport = Size(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                return Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (_) => _gestureController.onPointerDown(),
                  onPointerUp: (_) => _gestureController.onPointerUpOrCancel(),
                  onPointerCancel: (_) =>
                      _gestureController.onPointerUpOrCancel(),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (details) {
                      _gestureController.handleTapUp(
                        localPosition: details.localPosition,
                        viewport: viewport,
                        isLive: isLive,
                        currentPositionMs:
                            tvState.playbackPosition.inMilliseconds,
                        durationMs: tvState.playbackDuration.inMilliseconds,
                      );
                    },
                    onScaleStart: (details) {
                      if (tvState.mobileGesturesEnabled) {
                        _syncHardwareValues();
                      }
                      _gestureController.handleScaleStart(
                        localFocalPoint: details.localFocalPoint,
                        viewport: viewport,
                        pointerCount: details.pointerCount,
                        currentPositionMs:
                            tvState.playbackPosition.inMilliseconds,
                        durationMs: tvState.playbackDuration.inMilliseconds,
                      );
                    },
                    onScaleUpdate: (details) {
                      _gestureController.handleScaleUpdate(
                        localFocalPoint: details.localFocalPoint,
                        viewport: viewport,
                        pointerCount: details.pointerCount,
                        scale: details.scale,
                        isLive: isLive,
                        durationMs: tvState.playbackDuration.inMilliseconds,
                      );
                    },
                    onScaleEnd: (_) => _gestureController.handleScaleEnd(),
                    child: const SizedBox.expand(),
                  ),
                );
              },
            ),

            // Main VLC-Style Controls Overlay (IgnorePointer on scrim so drags pass through)
            IgnorePointer(
              ignoring: !(_showControls && !isLocked),
              child: AnimatedOpacity(
                opacity: (_showControls && !isLocked) ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 180),
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.78),
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.85),
                      ],
                      stops: const [0.0, 0.45, 1.0],
                    ),
                  ),
                  child: SafeArea(
                    bottom: widget.isFullscreen,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _buildTopBar(context, tvState, channel),
                        _buildCenterTransport(tvState),
                        _buildBottomBar(context, tvState),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // Double-Tap Stacked Ripple / Arc Feedback
            if (doubleTapFeedback != null)
              _buildDoubleTapOverlay(doubleTapFeedback),

            // VLC-Style Center Seek Preview Pill
            if (gestureState == PlayerGestureState.seeking)
              _buildSeekPreviewPill(),

            // Vertical Brightness Bar (opposite side of left-half drag)
            if (gestureState == PlayerGestureState.adjustingBrightness)
              _buildVerticalHudBar(
                alignment: Alignment.centerRight,
                icon: _gestureController.brightness < 0.35
                    ? Icons.brightness_low_rounded
                    : _gestureController.brightness < 0.75
                    ? Icons.brightness_medium_rounded
                    : Icons.brightness_high_rounded,
                value: _gestureController.brightness,
                color: Colors.amberAccent,
              ),

            // Vertical Volume Bar (opposite side of right-half drag)
            if (gestureState == PlayerGestureState.adjustingVolume)
              _buildVerticalHudBar(
                alignment: Alignment.centerLeft,
                icon: _gestureController.volume <= 0.01
                    ? Icons.volume_off_rounded
                    : _gestureController.volume < 0.5
                    ? Icons.volume_down_rounded
                    : Icons.volume_up_rounded,
                value: _gestureController.volume,
                color: TvTheme.primaryAccent,
              ),

            // Pinch Zoom Badge ("Zoom: Fill" / "Zoom: Fit")
            if (zoomBadge != null && gestureState != PlayerGestureState.seeking)
              Center(
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          zoomBadge.contains('Fill')
                              ? Icons.zoom_out_map_rounded
                              : Icons.fit_screen_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          zoomBadge,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Locked Screen Minimal Unlock Button
            if (isLocked && _showControls)
              Positioned(
                left: 16,
                bottom: 16,
                child: SafeArea(
                  child: Material(
                    color: Colors.black.withValues(alpha: 0.76),
                    borderRadius: BorderRadius.circular(24),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(24),
                      onTap: () {
                        _gestureController.setControlsLocked(false);
                        _keepControlsAlive();
                      },
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.lock_open_rounded,
                              color: TvTheme.primaryAccent,
                              size: 18,
                            ),
                            SizedBox(width: 6),
                            Text(
                              'Unlock',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildSeekPreviewPill() {
    final isForward = _gestureController.seekDeltaMs >= 0;
    return Center(
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.80),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white12),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isForward
                        ? Icons.fast_forward_rounded
                        : Icons.fast_rewind_rounded,
                    color: TvTheme.primaryAccent,
                    size: 22,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _gestureController.seekPreviewLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: 170,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: _gestureController.seekProgress,
                    minHeight: 4,
                    backgroundColor: Colors.white24,
                    color: TvTheme.primaryAccent,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVerticalHudBar({
    required Alignment alignment,
    required IconData icon,
    required double value,
    required Color color,
  }) {
    return Align(
      alignment: alignment,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: IgnorePointer(
          child: Container(
            width: 44,
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: Colors.white, size: 20),
                const SizedBox(height: 10),
                SizedBox(
                  height: 96,
                  width: 6,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Stack(
                      alignment: Alignment.bottomCenter,
                      children: [
                        Container(color: Colors.white24),
                        FractionallySizedBox(
                          heightFactor: value.clamp(0.0, 1.0),
                          child: Container(
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '${(value * 100).round()}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDoubleTapOverlay(DoubleTapFeedback feedback) {
    if (feedback.zone == DoubleTapZone.center) {
      return Center(
        child: IgnorePointer(
          child: TweenAnimationBuilder<double>(
            key: ValueKey('dt_center_${feedback.sequence}'),
            tween: Tween(begin: 0.85, end: 1.05),
            duration: const Duration(milliseconds: 220),
            builder: (context, scale, child) {
              return Transform.scale(scale: scale, child: child);
            },
            child: Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.62),
                shape: BoxShape.circle,
              ),
              child: Icon(
                widget.tvState.isPlaying
                    ? Icons.play_arrow_rounded
                    : Icons.pause_rounded,
                color: Colors.white,
                size: 40,
              ),
            ),
          ),
        ),
      );
    }

    final isLeft = feedback.zone == DoubleTapZone.left;
    final seconds = (feedback.cumulativeDeltaMs.abs() / 1000).round();
    final label = isLeft ? '-${seconds}s' : '+${seconds}s';

    return Align(
      alignment: isLeft ? Alignment.centerLeft : Alignment.centerRight,
      child: FractionallySizedBox(
        widthFactor: 0.36,
        heightFactor: 1.0,
        child: IgnorePointer(
          child: TweenAnimationBuilder<double>(
            key: ValueKey('dt_${feedback.zone.name}_${feedback.sequence}'),
            tween: Tween(begin: 0.45, end: 1.0),
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            builder: (context, opacity, child) {
              return Opacity(opacity: opacity, child: child);
            },
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.16),
                borderRadius: isLeft
                    ? const BorderRadius.horizontal(right: Radius.circular(180))
                    : const BorderRadius.horizontal(left: Radius.circular(180)),
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isLeft
                          ? Icons.fast_rewind_rounded
                          : Icons.fast_forward_rounded,
                      color: Colors.white,
                      size: 32,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        fontFeatures: [FontFeature.tabularFigures()],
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

  Widget _buildTopBar(
    BuildContext context,
    TvStateProvider tvState,
    dynamic channel,
  ) {
    final titleText = tvState.showChannelNumbers
        ? '#${channel.channelNumber} ${channel.name}'
        : channel.name;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: widget.isFullscreen ? 14 : 8,
        vertical: widget.isFullscreen ? 8 : 4,
      ),
      child: Row(
        children: [
          if (widget.isFullscreen)
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
              tooltip: 'Exit Fullscreen',
              onPressed: () {
                _resetWindowBrightnessIfNeeded();
                widget.onToggleFullscreen();
              },
            ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: tvState.isVodStream
                  ? const Color(0xFF8B5CF6)
                  : Colors.redAccent,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              tvState.isVodStream ? 'VOD' : 'LIVE',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 9,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  titleText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: widget.isFullscreen ? 15 : 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (widget.isFullscreen && tvState.currentProgram != null)
                  Text(
                    tvState.currentProgram!.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: TvTheme.primaryAccent,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
              ],
            ),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: () {
              _keepControlsAlive();
              _showTrackSheet(context, tvState, initialTab: 0);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: Colors.white24),
              ),
              child: Text(
                _qualityBadge(tvState.activePlayer),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(
              Icons.picture_in_picture_alt_rounded,
              color: Colors.white,
              size: 20,
            ),
            tooltip: 'In-App Picture-in-Picture',
            onPressed: () {
              if (widget.onEnterPip != null) {
                widget.onEnterPip!();
              } else {
                tvState.enterInAppPip();
              }
            },
          ),
          if (widget.isFullscreen)
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(
                Icons.settings_rounded,
                color: Colors.white,
                size: 20,
              ),
              tooltip: 'Stream Settings',
              onPressed: () {
                _keepControlsAlive();
                _showTrackSheet(context, tvState, initialTab: 0);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildCenterTransport(TvStateProvider tvState) {
    final iconSize = widget.isFullscreen ? 34.0 : 28.0;
    final playSize = widget.isFullscreen ? 52.0 : 42.0;

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          icon: Icon(
            tvState.isVodStream
                ? Icons.replay_10_rounded
                : Icons.skip_previous_rounded,
            color: Colors.white,
            size: iconSize,
          ),
          onPressed: () {
            _keepControlsAlive();
            if (tvState.isVodStream) {
              tvState.seekRelative(const Duration(seconds: -10));
            } else {
              tvState.playPreviousChannel();
            }
          },
        ),
        SizedBox(width: widget.isFullscreen ? 28 : 16),
        Container(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.45),
            shape: BoxShape.circle,
          ),
          child: IconButton(
            iconSize: playSize,
            icon: Icon(
              tvState.isPlaying
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
              color: Colors.white,
            ),
            onPressed: () {
              tvState.togglePlayPause();
              _keepControlsAlive();
            },
          ),
        ),
        SizedBox(width: widget.isFullscreen ? 28 : 16),
        IconButton(
          icon: Icon(
            tvState.isVodStream
                ? Icons.forward_10_rounded
                : Icons.skip_next_rounded,
            color: Colors.white,
            size: iconSize,
          ),
          onPressed: () {
            _keepControlsAlive();
            if (tvState.isVodStream) {
              tvState.seekRelative(const Duration(seconds: 10));
            } else {
              tvState.playNextChannel();
            }
          },
        ),
      ],
    );
  }

  Widget _buildBottomBar(BuildContext context, TvStateProvider tvState) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.isFullscreen ? 14 : 10,
        0,
        widget.isFullscreen ? 14 : 10,
        widget.isFullscreen ? 10 : 6,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (tvState.isVodStream) _buildVodSlider(tvState),
          Row(
            children: [
              // Lock Screen
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.lock_outline_rounded,
                  color: Colors.white70,
                  size: 20,
                ),
                tooltip: 'Lock Controls',
                onPressed: () {
                  _gestureController.setControlsLocked(true);
                  setState(() => _showControls = true);
                  _scheduleHide();
                },
              ),
              // Audio & Subtitles
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.subtitles_rounded,
                  color: Colors.white70,
                  size: 20,
                ),
                tooltip: 'Audio, Subtitles & Quality',
                onPressed: () {
                  _keepControlsAlive();
                  _showTrackSheet(context, tvState, initialTab: 2);
                },
              ),
              // Mute
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  tvState.isMuted
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  color: tvState.isMuted ? Colors.redAccent : Colors.white70,
                  size: 20,
                ),
                onPressed: () {
                  tvState.toggleMute();
                  _keepControlsAlive();
                },
              ),
              const Spacer(),
              // Aspect Ratio Pill
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  tvState.cycleScaleMode();
                  _keepControlsAlive();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    _scaleLabel(tvState.scaleMode),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              if (widget.isFullscreen && widget.onOpenChannels != null) ...[
                const SizedBox(width: 6),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.view_carousel_rounded,
                    color: tvState.showBottomChannelList
                        ? TvTheme.primaryAccent
                        : Colors.white70,
                    size: 20,
                  ),
                  tooltip: 'Channels',
                  onPressed: widget.onOpenChannels,
                ),
              ],
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  widget.isFullscreen
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  color: Colors.white,
                  size: 22,
                ),
                tooltip: widget.isFullscreen ? 'Exit Fullscreen' : 'Fullscreen',
                onPressed: () {
                  if (widget.isFullscreen) {
                    _resetWindowBrightnessIfNeeded();
                  }
                  widget.onToggleFullscreen();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildVodSlider(TvStateProvider tvState) {
    final totalMs = tvState.playbackDuration.inMilliseconds;
    final posMs = tvState.playbackPosition.inMilliseconds;
    final sliderValue = totalMs > 0 ? (posMs / totalMs).clamp(0.0, 1.0) : 0.0;

    return Row(
      children: [
        Text(
          tvState.formattedPlaybackPosition,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              value: sliderValue,
              activeColor: TvTheme.primaryAccent,
              inactiveColor: Colors.white24,
              onChanged: totalMs > 0
                  ? (val) {
                      _keepControlsAlive();
                      final target = Duration(
                        milliseconds: (val * totalMs).round(),
                      );
                      tvState.seekTo(target);
                    }
                  : null,
            ),
          ),
        ),
        Text(
          tvState.formattedPlaybackDuration,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  void _showTrackSheet(
    BuildContext context,
    TvStateProvider tvState, {
    int initialTab = 0,
  }) {
    showDialog(
      context: context,
      builder: (_) => StreamSettingsDialog(initialTabIndex: initialTab),
    );
  }
}
