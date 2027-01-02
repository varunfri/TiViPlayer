import 'dart:async';
import 'package:flutter/material.dart';
import '../../providers/tv_state_provider.dart';
import '../../ui/theme.dart';
import 'tv_focusable.dart';

/// Desktop volume icon that reveals a smooth inline volume slider on hover.
class DesktopHoverVolumeControl extends StatefulWidget {
  final TvStateProvider tvState;
  final VoidCallback? onUserInteraction;

  const DesktopHoverVolumeControl({
    super.key,
    required this.tvState,
    this.onUserInteraction,
  });

  @override
  State<DesktopHoverVolumeControl> createState() =>
      _DesktopHoverVolumeControlState();
}

class _DesktopHoverVolumeControlState extends State<DesktopHoverVolumeControl> {
  bool _isHovered = false;
  bool _isDragging = false;
  Timer? _hideTimer;

  void _setHovered(bool hovered) {
    _hideTimer?.cancel();
    if (hovered) {
      if (!_isHovered) setState(() => _isHovered = true);
    } else {
      _hideTimer = Timer(const Duration(milliseconds: 180), () {
        if (mounted && !_isDragging && _isHovered) {
          setState(() => _isHovered = false);
        }
      });
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tvState = widget.tvState;
    final bool expanded = _isHovered || _isDragging;
    final double vol = tvState.isMuted ? 0.0 : tvState.volume.clamp(0.0, 1.0);
    final IconData icon = tvState.isMuted || vol == 0
        ? Icons.volume_off_rounded
        : vol < 0.5
        ? Icons.volume_down_rounded
        : Icons.volume_up_rounded;

    return MouseRegion(
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.only(right: expanded ? 8 : 0),
        decoration: BoxDecoration(
          color: expanded
              ? Colors.white.withValues(alpha: 0.1)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TvFocusable(
              borderRadius: BorderRadius.circular(8),
              focusBackgroundColor: TvTheme.surfaceFocus,
              tooltip: tvState.isMuted
                  ? 'Unmute (M)'
                  : 'Mute (M) • ${(vol * 100).round()}%',
              onTap: () {
                widget.onUserInteraction?.call();
                tvState.toggleMute();
              },
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(
                  icon,
                  color: tvState.isMuted ? Colors.redAccent : Colors.white70,
                  size: 20,
                ),
              ),
            ),
            ClipRect(
              child: AnimatedSize(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                child: expanded
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 92,
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 3.5,
                                activeTrackColor: TvTheme.primaryAccent,
                                inactiveTrackColor: Colors.white24,
                                thumbColor: Colors.white,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 5.5,
                                ),
                                overlayShape: const RoundSliderOverlayShape(
                                  overlayRadius: 11,
                                ),
                              ),
                              child: Slider(
                                value: vol,
                                min: 0.0,
                                max: 1.0,
                                onChangeStart: (_) {
                                  _hideTimer?.cancel();
                                  setState(() => _isDragging = true);
                                  widget.onUserInteraction?.call();
                                },
                                onChanged: (val) {
                                  widget.onUserInteraction?.call();
                                  tvState.setVolume(val);
                                },
                                onChangeEnd: (_) {
                                  setState(() => _isDragging = false);
                                },
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 30,
                            child: Text(
                              '${(vol * 100).round()}%',
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        ],
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
