import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../models/channel.dart';
import '../../models/epg_program.dart';
import '../../providers/tv_state_provider.dart';
import '../../services/parental_lock_service.dart';
import '../../ui/theme.dart';
import 'cached_logo_image.dart';
import 'tv_focusable.dart';

class EpgGridView extends StatefulWidget {
  final TvStateProvider tvState;

  const EpgGridView({super.key, required this.tvState});

  @override
  State<EpgGridView> createState() => _EpgGridViewState();
}

class _EpgGridViewState extends State<EpgGridView> {
  final ScrollController _horizontalTimelineController = ScrollController();
  final ScrollController _verticalChannelsController = ScrollController();

  int _selectedDayOffset = 0; // -1 = Yesterday, 0 = Today, 1..3 = upcoming days
  late DateTime _timelineStart;
  final int _totalHours = 12;
  final double _hourWidth = 320.0;
  final Map<String, List<EpgProgram>> _channelPrograms = {};
  final Set<String> _loadingKeys = {};

  String _channelCacheKey(Channel channel) =>
      '${channel.id ?? ''}|${channel.tvgId ?? ''}|${channel.name}';

  void _updateTimelineStartForDay(int dayOffset) {
    final now = DateTime.now();
    final targetDate = DateTime(
      now.year,
      now.month,
      now.day,
    ).add(Duration(days: dayOffset));
    _selectedDayOffset = dayOffset;
    if (dayOffset == 0) {
      _timelineStart = DateTime(now.year, now.month, now.day, now.hour - 1);
    } else {
      _timelineStart = DateTime(
        targetDate.year,
        targetDate.month,
        targetDate.day,
        now.hour,
      );
    }
  }

  void _ensureChannelProgramsLoaded(Channel channel) {
    final key = _channelCacheKey(channel);
    if (_channelPrograms.containsKey(key) || _loadingKeys.contains(key)) return;
    _loadingKeys.add(key);
    widget.tvState.getUpcomingProgramsForChannel(channel, limit: 8).then((
      programs,
    ) {
      _loadingKeys.remove(key);
      if (mounted) {
        setState(() {
          _channelPrograms[key] = programs;
        });
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _updateTimelineStartForDay(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToActiveChannel();
    });
  }

  @override
  void didUpdateWidget(covariant EpgGridView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tvState.activePlayingChannel?.id !=
        widget.tvState.activePlayingChannel?.id) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToActiveChannel();
      });
    }
  }

  void _scrollToActiveChannel() {
    if (!_verticalChannelsController.hasClients) return;
    final activeId =
        widget.tvState.activePlayingChannel?.id ??
        widget.tvState.selectedChannel?.id;
    if (activeId == null) return;
    final index = widget.tvState.channels.indexWhere((c) => c.id == activeId);
    if (index >= 0) {
      const itemHeight = 68.0;
      final target = (index * itemHeight - 120.0).clamp(
        0.0,
        _verticalChannelsController.position.maxScrollExtent,
      );
      _verticalChannelsController.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  String _formatLastUpdated(DateTime? syncTime) {
    if (syncTime == null) return 'Updated just now';
    final diff = DateTime.now().difference(syncTime);
    if (diff.inSeconds < 60) {
      final secs = diff.inSeconds <= 0 ? 1 : diff.inSeconds;
      return 'Updated $secs seconds ago';
    }
    if (diff.inMinutes < 60) {
      return 'Updated ${diff.inMinutes}m ago';
    }
    return 'Updated ${diff.inHours}h ago';
  }

  @override
  void dispose() {
    _horizontalTimelineController.dispose();
    _verticalChannelsController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selectedPlaylist = widget.tvState.selectedPlaylist;
    if (selectedPlaylist != null &&
        widget.tvState.isPlaylistCurrentlyLocked(selectedPlaylist.id)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  color: Colors.amberAccent.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.lock_rounded,
                  size: 30,
                  color: Colors.amberAccent,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '"${selectedPlaylist.name}" is Locked',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Authenticate with biometrics or your Parental PIN to view the EPG guide.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: TvTheme.textMuted),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: TvTheme.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
                onPressed: () async {
                  final ok = await ParentalLockService.promptUnlock(
                    context,
                    widget.tvState,
                    title: selectedPlaylist.name,
                  );
                  if (ok && selectedPlaylist.id != null) {
                    widget.tvState.markPlaylistUnlocked(selectedPlaylist.id!);
                  }
                },
                icon: const Icon(Icons.lock_open_rounded, size: 18),
                label: const Text('Unlock Playlist'),
              ),
            ],
          ),
        ),
      );
    }

    final channels = widget.tvState.channels;
    final now = DateTime.now();
    final timeFormatter = DateFormat('HH:mm');
    final isMobile = MediaQuery.sizeOf(context).width < 700;
    final channelColWidth = isMobile ? 138.0 : 210.0;
    final totalTimelineWidth = _totalHours * _hourWidth;
    final minutesSinceStart = now.difference(_timelineStart).inMinutes;
    final nowOffsetPx = (minutesSinceStart / 60.0) * _hourWidth;
    final showNowLine =
        _selectedDayOffset == 0 &&
        nowOffsetPx >= 0 &&
        nowOffsetPx <= totalTimelineWidth;

    return Container(
      color: TvTheme.background,
      child: Column(
        children: [
          // 1. Top Date Selector Pills (Yesterday, Today, Tomorrow, +2 days)
          _buildDateSelectorBar(now),

          // 2. Meta Status Row ("N channels with EPG" | "Updated X ago")
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${channels.length} channels with EPG',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: TvTheme.textMuted,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  _formatLastUpdated(selectedPlaylist?.lastEpgSync),
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: TvTheme.textMuted,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),

          // 3. Channel Header + Synchronized Timeline Header & Matrix
          Expanded(
            child: Row(
              children: [
                // Left Fixed Channel Column (Header + Rows)
                SizedBox(
                  width: channelColWidth,
                  child: Column(
                    children: [
                      Container(
                        height: 36,
                        alignment: Alignment.centerLeft,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: const BoxDecoration(
                          border: Border(
                            top: BorderSide(
                              color: TvTheme.borderSubtle,
                              width: 0.7,
                            ),
                            bottom: BorderSide(
                              color: TvTheme.borderSubtle,
                              width: 0.7,
                            ),
                          ),
                        ),
                        child: const Text(
                          'Channel',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: TvTheme.textMuted,
                          ),
                        ),
                      ),
                      Expanded(
                        child: ListView.builder(
                          controller: _verticalChannelsController,
                          itemCount: channels.length,
                          itemBuilder: (context, channelIndex) =>
                              _buildChannelCell(
                                channels[channelIndex],
                                channelIndex,
                                isMobile,
                              ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Right Synchronized Horizontal Timeline + Program Rows + Purple Now Line
                Expanded(
                  child: SingleChildScrollView(
                    controller: _horizontalTimelineController,
                    scrollDirection: Axis.horizontal,
                    physics: const ClampingScrollPhysics(),
                    child: SizedBox(
                      width: totalTimelineWidth,
                      child: Stack(
                        children: [
                          Column(
                            children: [
                              // Timeline Ruler Header
                              Container(
                                height: 36,
                                decoration: const BoxDecoration(
                                  border: Border(
                                    top: BorderSide(
                                      color: TvTheme.borderSubtle,
                                      width: 0.7,
                                    ),
                                    bottom: BorderSide(
                                      color: TvTheme.borderSubtle,
                                      width: 0.7,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  children: List.generate(_totalHours * 2, (i) {
                                    final slotTime = _timelineStart.add(
                                      Duration(minutes: i * 30),
                                    );
                                    return Container(
                                      width: _hourWidth / 2,
                                      alignment: Alignment.centerLeft,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                      decoration: const BoxDecoration(
                                        border: Border(
                                          left: BorderSide(
                                            color: TvTheme.borderSubtle,
                                            width: 0.6,
                                          ),
                                        ),
                                      ),
                                      child: Text(
                                        timeFormatter.format(slotTime),
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: TvTheme.textMuted,
                                        ),
                                      ),
                                    );
                                  }),
                                ),
                              ),

                              // Program Rows (Synced with vertical list)
                              Expanded(
                                child: ListView.builder(
                                  itemCount: channels.length,
                                  itemBuilder: (context, channelIndex) =>
                                      SizedBox(
                                        height: 68,
                                        child: _buildProgramBlocks(
                                          channels[channelIndex],
                                          timeFormatter,
                                        ),
                                      ),
                                ),
                              ),
                            ],
                          ),

                          // Continuous Vertical Purple "Now" Indicator Line
                          if (showNowLine)
                            Positioned(
                              left: nowOffsetPx,
                              top: 0,
                              bottom: 0,
                              child: IgnorePointer(
                                child: Container(
                                  width: 2,
                                  color: TvTheme.primaryAccent,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDateSelectorBar(DateTime now) {
    final dayOffsets = const [-1, 0, 1, 2, 3];
    return SizedBox(
      height: 62,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        itemCount: dayOffsets.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final offset = dayOffsets[i];
          final date = now.add(Duration(days: offset));
          final isSelected = _selectedDayOffset == offset;
          final topLabel = offset == -1
              ? 'Yesterday'
              : offset == 0
              ? 'Today'
              : offset == 1
              ? 'Tomorrow'
              : DateFormat('EEE').format(date);
          final subLabel = DateFormat('d MMM').format(date);

          return TvFocusable(
            borderRadius: BorderRadius.circular(24),
            onTap: () {
              setState(() {
                _updateTimelineStartForDay(offset);
              });
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
              decoration: BoxDecoration(
                color: isSelected
                    ? TvTheme.primary
                    : TvTheme.surfaceElevated.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: isSelected
                      ? TvTheme.primaryAccent
                      : TvTheme.borderSubtle,
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    topLabel,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: isSelected ? Colors.white : Colors.white70,
                      height: 1.15,
                    ),
                  ),
                  Text(
                    subLabel,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: isSelected ? Colors.white70 : TvTheme.textMuted,
                      height: 1.15,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildChannelCell(Channel channel, int channelIndex, bool isMobile) {
    final isPlaying = widget.tvState.activePlayingChannel?.id == channel.id;
    final isSelected = widget.tvState.selectedChannel?.id == channel.id;

    return TvFocusable(
      autofocus:
          isSelected ||
          (widget.tvState.selectedChannel == null && channelIndex == 0),
      borderRadius: BorderRadius.circular(6),
      focusBackgroundColor: TvTheme.surfaceFocus,
      onFocusChange: (focused) {
        if (focused) {
          widget.tvState.selectChannel(channel);
        }
      },
      onTap: () => widget.tvState.playChannel(channel),
      child: Container(
        height: 68,
        padding: EdgeInsets.symmetric(horizontal: isMobile ? 10 : 14),
        decoration: BoxDecoration(
          color: isPlaying
              ? TvTheme.primary.withValues(alpha: 0.14)
              : isSelected
              ? TvTheme.surfaceFocus.withValues(alpha: 0.65)
              : Colors.transparent,
          border: const Border(
            bottom: BorderSide(color: TvTheme.borderSubtle, width: 0.5),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: isMobile ? 34 : 38,
              height: isMobile ? 34 : 38,
              decoration: BoxDecoration(
                color: TvTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(8),
              ),
              clipBehavior: Clip.antiAlias,
              child: channel.logoUrl != null
                  ? CachedLogoImage(
                      url: channel.logoUrl!,
                      fit: BoxFit.contain,
                      fallback: const Icon(
                        Icons.live_tv_rounded,
                        size: 18,
                        color: TvTheme.primaryAccent,
                      ),
                    )
                  : const Icon(
                      Icons.live_tv_rounded,
                      size: 18,
                      color: TvTheme.primaryAccent,
                    ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                channel.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: (isSelected || isPlaying)
                      ? FontWeight.w700
                      : FontWeight.w500,
                  fontSize: 12.5,
                  color: (isSelected || isPlaying)
                      ? Colors.white
                      : Colors.white.withValues(alpha: 0.85),
                  height: 1.2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProgramBlocks(Channel channel, DateFormat timeFormatter) {
    _ensureChannelProgramsLoaded(channel);
    final key = _channelCacheKey(channel);
    final programs = _channelPrograms[key] ?? const <EpgProgram>[];
    final liveProgram = widget.tvState.getLiveProgramForChannel(channel);
    final allPrograms = <EpgProgram>[
      ?liveProgram,
      ...programs.where(
        (p) =>
            liveProgram == null ||
            p.startTime != liveProgram.startTime ||
            p.title != liveProgram.title,
      ),
    ];

    return Container(
      decoration: const BoxDecoration(
        border: Border(
          bottom: BorderSide(color: TvTheme.borderSubtle, width: 0.5),
        ),
      ),
      child: Row(
        children: List.generate(_totalHours ~/ 2, (i) {
          final blockStart = _timelineStart.add(Duration(hours: i * 2));
          final blockEnd = blockStart.add(const Duration(hours: 2));
          final blockWidth = _hourWidth * 2;
          final now = DateTime.now();
          final isNow =
              _selectedDayOffset == 0 &&
              now.isAfter(blockStart) &&
              now.isBefore(blockEnd);

          EpgProgram? matched;
          for (final p in allPrograms) {
            if (p.startTime.isBefore(blockEnd) &&
                p.endTime.isAfter(blockStart)) {
              matched = p;
              break;
            }
          }
          if (matched == null && isNow && liveProgram != null) {
            matched = liveProgram;
          }

          final title = matched != null
              ? matched.title
              : '${channel.name} Broadcast';
          final displayStart = matched?.startTime ?? blockStart;
          final displayEnd = matched?.endTime ?? blockEnd;

          return TvFocusable(
            margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
            borderRadius: BorderRadius.circular(8),
            focusBackgroundColor: TvTheme.primary.withValues(alpha: 0.32),
            onFocusChange: (focused) {
              if (focused) {
                widget.tvState.selectChannel(channel);
              }
            },
            onTap: () {
              widget.tvState.selectChannel(channel);
              widget.tvState.playChannel(channel);
            },
            child: Container(
              width: blockWidth - 4,
              height: 60,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: isNow
                    ? TvTheme.primary.withValues(alpha: 0.18)
                    : TvTheme.surfaceElevated.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isNow
                      ? TvTheme.primary.withValues(alpha: 0.65)
                      : TvTheme.borderSubtle,
                  width: isNow ? 1.2 : 0.8,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: isNow
                          ? Colors.white
                          : Colors.white.withValues(alpha: 0.9),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${timeFormatter.format(displayStart)} - ${timeFormatter.format(displayEnd)}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: TvTheme.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ),
    );
  }
}
