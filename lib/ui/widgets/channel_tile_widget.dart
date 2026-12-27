import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../../models/channel.dart';
import '../../models/epg_program.dart';
import '../../ui/theme.dart';
import '../../utils/media_title_formatter.dart';
import 'cached_logo_image.dart';
import 'marquee_text.dart';

class ChannelTileWidget extends StatefulWidget {
  final Channel channel;
  final EpgProgram? currentProgram;
  final bool isSelected;
  final bool isPlaying;
  final bool autofocus;
  final VoidCallback onTap;
  final VoidCallback onToggleFavorite;
  final VoidCallback? onInfoTap;
  final ValueChanged<bool>? onFocusChange;

  const ChannelTileWidget({
    super.key,
    required this.channel,
    this.currentProgram,
    this.isSelected = false,
    this.isPlaying = false,
    this.autofocus = false,
    required this.onTap,
    required this.onToggleFavorite,
    this.onInfoTap,
    this.onFocusChange,
  });

  @override
  State<ChannelTileWidget> createState() => _ChannelTileWidgetState();
}

class _ChannelTileWidgetState extends State<ChannelTileWidget> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    final isFocused = _isFocused;
    final hasHighlight = isFocused || widget.isSelected;

    return Focus(
      autofocus: widget.autofocus,
      onFocusChange: (focused) {
        setState(() => _isFocused = focused);
        if (focused) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            Scrollable.ensureVisible(
              context,
              alignment: 0.35,
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
            );
          });
        }
        widget.onFocusChange?.call(focused);
      },
      onKeyEvent: (node, event) {
        if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter ||
                event.logicalKey == LogicalKeyboardKey.gameButtonA)) {
          widget.onTap();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: InkWell(
        canRequestFocus: false,
        borderRadius: BorderRadius.circular(10),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isFocused
                ? TvTheme.surfaceFocus
                : (widget.isSelected
                      ? TvTheme.primary.withValues(alpha: 0.14)
                      : Colors.transparent),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isFocused
                  ? Colors.white
                  : (widget.isSelected
                        ? TvTheme.primaryAccent.withValues(alpha: 0.65)
                        : Colors.transparent),
              width: isFocused ? 2.2 : 1.2,
            ),
            boxShadow: isFocused
                ? [
                    BoxShadow(
                      color: TvTheme.primaryAccent.withValues(alpha: 0.5),
                      blurRadius: 12,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : [],
          ),
          child: Row(
            children: [
              // Channel Number
              Container(
                width: 38,
                alignment: Alignment.centerLeft,
                child: Text(
                  '${widget.channel.channelNumber}',
                  style: TextStyle(
                    color: hasHighlight
                        ? TvTheme.textBright
                        : TvTheme.textMuted,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),

              // Channel Logo or Placeholder Icon
              Container(
                width: 44,
                height: 44,
                margin: const EdgeInsets.only(right: 14),
                decoration: BoxDecoration(
                  color: TvTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                ),
                clipBehavior: Clip.antiAlias,
                child: widget.channel.logoUrl != null
                    ? CachedLogoImage(
                        url: widget.channel.logoUrl!,
                        fit: BoxFit.contain,
                        fallback: const Icon(
                          Icons.live_tv_rounded,
                          color: TvTheme.primaryAccent,
                          size: 24,
                        ),
                      )
                    : const Icon(
                        Icons.live_tv_rounded,
                        color: TvTheme.primaryAccent,
                        size: 24,
                      ),
              ),

              // Channel & EPG Info
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: MarqueeText(
                            MediaTitleFormatter.cleanTitle(widget.channel.name),
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(
                                  fontWeight: hasHighlight
                                      ? FontWeight.bold
                                      : FontWeight.w600,
                                  color: hasHighlight
                                      ? TvTheme.textBright
                                      : Colors.white,
                                ),
                          ),
                        ),
                        if (widget.isPlaying) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.redAccent.withValues(alpha: 0.8),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Text(
                              'LIVE',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),

                    if (widget.currentProgram != null) ...[
                      // Current Program Title
                      Text(
                        widget.currentProgram!.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: hasHighlight
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.9),
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 3),

                      // Timing row: Start - End • remaining min left
                      Builder(
                        builder: (context) {
                          final prog = widget.currentProgram!;
                          final startStr = DateFormat(
                            'h:mm a',
                          ).format(prog.startTime);
                          final endStr = DateFormat(
                            'h:mm a',
                          ).format(prog.endTime);
                          final remaining = prog.remainingMinutes;
                          final timingText = remaining > 0
                              ? '$startStr - $endStr • ${remaining}m left'
                              : '$startStr - $endStr';
                          return Text(
                            timingText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: hasHighlight
                                  ? TvTheme.primaryAccent
                                  : TvTheme.textMuted,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 5),

                      // Progress bar
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: widget.currentProgram!.progress,
                          backgroundColor: Colors.white12,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            hasHighlight
                                ? TvTheme.primaryAccent
                                : TvTheme.primary,
                          ),
                          minHeight: 3,
                        ),
                      ),
                    ] else ...[
                      // Category or fallback
                      Text(
                        widget.channel.groupName ?? 'Live Broadcast',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: hasHighlight
                              ? Colors.white70
                              : TvTheme.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              // Info / EPG Schedule Button (especially useful on mobile)
              if (widget.onInfoTap != null)
                IconButton(
                  tooltip: 'Details & Schedule',
                  icon: const Icon(
                    Icons.info_outline_rounded,
                    color: TvTheme.textMuted,
                    size: 20,
                  ),
                  onPressed: widget.onInfoTap,
                ),

              // Favorite Star Icon Button
              IconButton(
                icon: Icon(
                  widget.channel.isFavorite
                      ? Icons.star_rounded
                      : Icons.star_outline_rounded,
                  color: widget.channel.isFavorite
                      ? TvTheme.accentGold
                      : TvTheme.textMuted,
                  size: 22,
                ),
                onPressed: widget.onToggleFavorite,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
