import 'dart:async';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart' hide Playlist;
import '../../providers/tv_state_provider.dart';
import '../../services/device_volume_service.dart';
import '../screens/stream_settings_dialog.dart';
import '../theme.dart';

/// Clean, VLC-inspired touch player overlay for mobile portrait and fullscreen.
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
  bool _isLocked = false;
  Timer? _hideTimer;

  // VLC-style gesture state
  double _softwareBrightness = 1.0; // 0.15 .. 1.0
  double _deviceVolume = 0.5;
  bool _loadingVolume = false;
  String? _gestureLabel;
  IconData? _gestureIcon;
  double? _gestureValue;
  Timer? _gestureHudTimer;

  @override
  void initState() {
    super.initState();
    _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _gestureHudTimer?.cancel();
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    final timeout = Duration(seconds: widget.tvState.osdTimeoutSeconds);
    _hideTimer = Timer(timeout, () {
      if (mounted && widget.tvState.isPlaying) {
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

  void _showGestureHud(IconData icon, String label, [double? value]) {
    _gestureHudTimer?.cancel();
    setState(() {
      _gestureIcon = icon;
      _gestureLabel = label;
      _gestureValue = value;
    });
    _gestureHudTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) {
        setState(() {
          _gestureIcon = null;
          _gestureLabel = null;
          _gestureValue = null;
        });
      }
    });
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

    final dimAlpha = (1.0 - _softwareBrightness).clamp(0.0, 0.85);

    return Stack(
      fit: StackFit.expand,
      children: [
        // Software brightness dimming layer
        if (dimAlpha > 0.01)
          IgnorePointer(
            child: Container(color: Colors.black.withValues(alpha: dimAlpha)),
          ),

        // Full-surface tap & gesture detector (works even when paused!)
        LayoutBuilder(
          builder: (context, constraints) {
            return GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _toggleControls,
              onDoubleTap: () {
                if (_isLocked) return;
                widget.onToggleFullscreen();
              },
              onVerticalDragStart: (details) async {
                if (_isLocked || !tvState.mobileGesturesEnabled) return;
                final isRight =
                    details.localPosition.dx >= constraints.maxWidth / 2;
                if (isRight && !_loadingVolume) {
                  _loadingVolume = true;
                  _deviceVolume = await DeviceVolumeService.getVolume();
                  _loadingVolume = false;
                }
              },
              onVerticalDragUpdate: (details) {
                if (_isLocked || !tvState.mobileGesturesEnabled) return;
                final h = constraints.maxHeight;
                if (h <= 0) return;
                final delta = -details.delta.dy / (h * 0.8);
                final isLeft =
                    details.localPosition.dx < constraints.maxWidth / 2;

                if (isLeft) {
                  _softwareBrightness = (_softwareBrightness + delta).clamp(
                    0.15,
                    1.0,
                  );
                  _showGestureHud(
                    Icons.brightness_6_rounded,
                    '${(_softwareBrightness * 100).round()}%',
                    _softwareBrightness,
                  );
                } else {
                  _deviceVolume = (_deviceVolume + delta).clamp(0.0, 1.0);
                  if (_deviceVolume > 0.01 && tvState.isMuted) {
                    tvState.toggleMute();
                  }
                  DeviceVolumeService.setVolume(_deviceVolume);
                  _showGestureHud(
                    _deviceVolume <= 0.01
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    '${(_deviceVolume * 100).round()}%',
                    _deviceVolume,
                  );
                }
              },
              child: const SizedBox.expand(),
            );
          },
        ),

        // Locked Screen Minimal Unlock Button
        if (_isLocked && _showControls)
          Positioned(
            left: 16,
            bottom: 16,
            child: SafeArea(
              child: Material(
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(24),
                child: InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: () {
                    setState(() => _isLocked = false);
                    _keepControlsAlive();
                  },
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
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

        // VLC-Style Center Gesture HUD (Brightness / Volume / Seek)
        if (_gestureLabel != null)
          Center(
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.75),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white12),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(_gestureIcon, color: Colors.white, size: 28),
                    const SizedBox(height: 6),
                    Text(
                      _gestureLabel!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (_gestureValue != null) ...[
                      const SizedBox(height: 6),
                      SizedBox(
                        width: 72,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: _gestureValue,
                            minHeight: 4,
                            backgroundColor: Colors.white24,
                            color: TvTheme.primaryAccent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),

        // Main VLC-Style Controls Overlay
        if (_showControls && !_isLocked)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _toggleControls,
              onDoubleTap: widget.onToggleFullscreen,
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.78),
                      Colors.black.withValues(alpha: 0.18),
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
      ],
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
              onPressed: widget.onToggleFullscreen,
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
    final prog = tvState.currentProgram;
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
          if (tvState.isVodStream)
            _buildVodSlider(tvState)
          else if (prog != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: prog.progress,
                  minHeight: 3,
                  backgroundColor: Colors.white24,
                  color: TvTheme.primaryAccent,
                ),
              ),
            ),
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
                  setState(() {
                    _isLocked = true;
                    _showControls = true;
                  });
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
                onPressed: widget.onToggleFullscreen,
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
