import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../models/channel.dart';
import '../../providers/tv_state_provider.dart';
import '../screens/playlist_manager_dialog.dart';
import '../screens/recordings_screen.dart';
import '../screens/settings_screen.dart';
import '../theme.dart';
import 'cached_logo_image.dart';
import 'epg_grid_view.dart';
import 'tv_focusable.dart';

/// Dedicated clean, minimal 10-foot Android TV home interface.
///
/// Features a compact left navigation rail, horizontal category chips, a
/// D-Pad-first channel card grid, and a right-hand Now Playing summary panel.
class TvAndroidHomeView extends StatelessWidget {
  final TvStateProvider tvState;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final VoidCallback onEnterFullscreen;

  const TvAndroidHomeView({
    super.key,
    required this.tvState,
    required this.searchController,
    required this.searchFocusNode,
    required this.onEnterFullscreen,
  });

  @override
  Widget build(BuildContext context) {
    final isGuide = tvState.viewMode == TvViewMode.epgGrid;
    final isFavorites = tvState.isFavoritesOnly && !isGuide;
    final isChannels = !isGuide && !isFavorites;
    final isLocked = tvState.isSelectedPlaylistLocked;

    return SafeArea(
      child: Row(
        children: [
          // 1. Minimal Left Navigation Rail
          _buildNavigationRail(
            context,
            isChannels: isChannels,
            isGuide: isGuide,
            isFavorites: isFavorites,
          ),

          const VerticalDivider(color: TvTheme.borderSubtle, width: 1),

          // 2. Main Content Workspace
          Expanded(
            child: Column(
              children: [
                _buildMinimalHeader(context),
                const Divider(color: TvTheme.borderSubtle, height: 1),
                Expanded(
                  child: isGuide
                      ? EpgGridView(tvState: tvState)
                      : _buildBrowseArea(context, isLocked: isLocked),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavigationRail(
    BuildContext context, {
    required bool isChannels,
    required bool isGuide,
    required bool isFavorites,
  }) {
    return Container(
      width: 84,
      color: TvTheme.surface.withValues(alpha: 0.94),
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
      child: Column(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [TvTheme.primary, TvTheme.accentGold],
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.live_tv_rounded,
              color: Colors.white,
              size: 22,
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  _RailItem(
                    icon: Icons.tv_rounded,
                    label: 'Channels',
                    selected: isChannels,
                    onTap: () {
                      if (tvState.isFavoritesOnly) {
                        tvState.toggleFavoritesFilter();
                      }
                      tvState.setViewMode(TvViewMode.quickOverlay);
                    },
                  ),
                  const SizedBox(height: 6),
                  _RailItem(
                    icon: Icons.calendar_view_day_rounded,
                    label: 'Guide',
                    selected: isGuide,
                    onTap: () => tvState.setViewMode(TvViewMode.epgGrid),
                  ),
                  const SizedBox(height: 6),
                  _RailItem(
                    icon: Icons.star_rounded,
                    label: 'Favorites',
                    selected: isFavorites,
                    onTap: () {
                      if (!tvState.isFavoritesOnly) {
                        tvState.toggleFavoritesFilter();
                      }
                      tvState.setViewMode(TvViewMode.quickOverlay);
                    },
                  ),
                  const SizedBox(height: 6),
                  _RailItem(
                    icon: Icons.fiber_smart_record_rounded,
                    label: 'DVR',
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const RecordingsScreen(),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 6),
                  _RailItem(
                    icon: Icons.playlist_play_rounded,
                    label: 'Playlists',
                    onTap: () => PlaylistManagerDialog.show(context),
                  ),
                  const SizedBox(height: 6),
                  _RailItem(
                    icon: Icons.settings_rounded,
                    label: 'Settings',
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const SettingsScreen(),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          _RailItem(
            icon: Icons.fullscreen_rounded,
            label: 'Watch',
            accentColor: TvTheme.primary,
            onTap: onEnterFullscreen,
          ),
        ],
      ),
    );
  }

  Widget _buildMinimalHeader(BuildContext context) {
    final nowStr = DateFormat('h:mm a').format(DateTime.now());
    final playlistName = tvState.selectedPlaylist?.name ?? 'TiViPlayer TV';
    final channelCount = tvState.channels.length;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  playlistName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                Text(
                  tvState.isFavoritesOnly
                      ? '$channelCount favorite channels'
                      : '$channelCount channels',
                  style: const TextStyle(
                    fontSize: 12,
                    color: TvTheme.textMuted,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 240,
            height: 40,
            child: TvAdaptiveTextField(
              controller: searchController,
              focusNode: searchFocusNode,
              textInputAction: TextInputAction.search,
              onChanged: tvState.setSearchQuery,
              style: const TextStyle(color: Colors.white, fontSize: 13),
              borderRadius: 18,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 8,
              ),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search channels...',
                hintStyle: const TextStyle(
                  fontSize: 12.5,
                  color: TvTheme.textMuted,
                ),
                prefixIcon: const Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: TvTheme.textMuted,
                ),
                suffixIcon: searchController.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear_rounded, size: 16),
                        onPressed: () {
                          searchController.clear();
                          tvState.setSearchQuery('');
                        },
                      )
                    : null,
                filled: true,
                fillColor: TvTheme.surfaceElevated.withValues(alpha: 0.85),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(color: TvTheme.borderSubtle),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(color: TvTheme.borderSubtle),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(color: Colors.white, width: 2),
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: TvTheme.surfaceElevated.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: TvTheme.borderSubtle),
            ),
            child: Text(
              nowStr,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBrowseArea(BuildContext context, {required bool isLocked}) {
    if (isLocked) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.lock_outline_rounded,
              size: 48,
              color: TvTheme.primaryAccent,
            ),
            const SizedBox(height: 12),
            const Text(
              'Playlist Locked',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Open Playlists to unlock with your PIN',
              style: TextStyle(fontSize: 13, color: TvTheme.textMuted),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: TvTheme.primary,
                foregroundColor: Colors.white,
              ),
              onPressed: () => PlaylistManagerDialog.show(context),
              icon: const Icon(Icons.lock_open_rounded, size: 18),
              label: const Text('Unlock Playlist'),
            ),
          ],
        ),
      );
    }

    final channels = tvState.channels;
    final previewChannel =
        tvState.selectedChannel ?? tvState.activePlayingChannel;

    return Column(
      children: [
        // Content Type Filter Strip (All / Live TV / Movies / Series)
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            children:
                const [
                  (TvContentFilter.all, 'All'),
                  (TvContentFilter.live, 'Live TV'),
                  (TvContentFilter.movies, 'Movies'),
                  (TvContentFilter.series, 'Series'),
                ].map((opt) {
                  final isSelected = tvState.contentFilter == opt.$1;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: TvFocusable(
                      borderRadius: BorderRadius.circular(999),
                      focusBackgroundColor: TvTheme.surfaceFocus,
                      onTap: () => tvState.setContentFilter(opt.$1),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: isSelected
                              ? TvTheme.primary
                              : TvTheme.surfaceElevated.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: isSelected
                                ? TvTheme.primaryAccent
                                : TvTheme.borderSubtle,
                          ),
                        ),
                        child: Text(
                          opt.$2,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isSelected ? Colors.white : Colors.white70,
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
          ),
        ),
        // Content Type Filter Strip (All / Live TV / Movies / Series)
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            children: const [
              (TvContentFilter.all, 'All'),
              (TvContentFilter.live, 'Live TV'),
              (TvContentFilter.movies, 'Movies'),
              (TvContentFilter.series, 'Series'),
            ].map((opt) {
              final isSelected = tvState.contentFilter == opt.$1;
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TvFocusable(
                  borderRadius: BorderRadius.circular(999),
                  focusBackgroundColor: TvTheme.surfaceFocus,
                  onTap: () => tvState.setContentFilter(opt.$1),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isSelected
                          ? TvTheme.primary
                          : TvTheme.surfaceElevated.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: isSelected
                            ? TvTheme.primaryAccent
                            : TvTheme.borderSubtle,
                      ),
                    ),
                    child: Text(
                      opt.$2,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: isSelected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: isSelected ? Colors.white : Colors.white70,
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        // Category Chips Strip
        if (tvState.groups.isNotEmpty)
          SizedBox(
            height: 46,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
              itemCount: tvState.groups.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final group = tvState.groups[index];
                final isSelected =
                    !tvState.isFavoritesOnly &&
                    tvState.selectedGroup?.id == group.id;
                return TvFocusable(
                  borderRadius: BorderRadius.circular(999),
                  focusBackgroundColor: TvTheme.surfaceFocus,
                  onTap: () => tvState.selectGroup(group),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isSelected
                          ? TvTheme.primary
                          : TvTheme.surfaceElevated.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: isSelected
                            ? TvTheme.primaryAccent
                            : TvTheme.borderSubtle,
                      ),
                    ),
                    child: Text(
                      group.name,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: isSelected
                            ? FontWeight.bold
                            : FontWeight.w500,
                        color: isSelected ? Colors.white : TvTheme.textMuted,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),

        // Channel Grid + Minimal Now Playing Panel
        Expanded(
          child: Row(
            children: [
              Expanded(
                flex: 7,
                child: channels.isEmpty
                    ? const Center(
                        child: Text(
                          'No channels found',
                          style: TextStyle(
                            color: TvTheme.textMuted,
                            fontSize: 15,
                          ),
                        ),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(20, 8, 12, 20),
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 230,
                              childAspectRatio: 1.48,
                              crossAxisSpacing: 12,
                              mainAxisSpacing: 12,
                            ),
                        itemCount: channels.length,
                        itemBuilder: (context, index) {
                          final channel = channels[index];
                          final isPlaying =
                              tvState.activePlayingChannel?.id == channel.id;
                          final isSelected =
                              tvState.selectedChannel?.id == channel.id;
                          final liveProg = tvState.getLiveProgramForChannel(
                            channel,
                          );

                          return _TvChannelCard(
                            channel: channel,
                            programTitle: liveProg?.title,
                            isPlaying: isPlaying,
                            isSelected: isSelected,
                            autofocus:
                                isSelected ||
                                (tvState.selectedChannel == null && index == 0),
                            onTap: () {
                              if (isPlaying) {
                                onEnterFullscreen();
                              } else {
                                tvState.playChannel(channel);
                              }
                            },
                            onDoubleTap: () {
                              tvState.playChannel(channel);
                              onEnterFullscreen();
                            },
                          );
                        },
                      ),
              ),

              // Minimal Right Info Panel
              if (previewChannel != null)
                SizedBox(
                  width: 300,
                  child: _buildChannelSummaryPanel(context, previewChannel),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildChannelSummaryPanel(BuildContext context, Channel channel) {
    final program =
        tvState.getLiveProgramForChannel(channel) ?? tvState.currentProgram;
    final isPlaying = tvState.activePlayingChannel?.id == channel.id;

    return Container(
      margin: const EdgeInsets.fromLTRB(4, 8, 20, 20),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: TvTheme.surface.withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: TvTheme.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: TvTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: TvTheme.borderSubtle),
                ),
                clipBehavior: Clip.antiAlias,
                child: channel.logoUrl != null
                    ? CachedLogoImage(
                        url: channel.logoUrl!,
                        fit: BoxFit.contain,
                        fallback: const Icon(
                          Icons.live_tv_rounded,
                          color: TvTheme.primaryAccent,
                          size: 26,
                        ),
                      )
                    : const Icon(
                        Icons.live_tv_rounded,
                        color: TvTheme.primaryAccent,
                        size: 26,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '#${channel.channelNumber} • ${channel.isVod ? 'VOD' : 'LIVE'}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: TvTheme.primaryAccent,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      channel.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Divider(color: TvTheme.borderSubtle, height: 24),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    program?.title ?? (channel.groupName ?? 'Live Broadcast'),
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  if (program != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      '${DateFormat('h:mm a').format(program.startTime)} - ${DateFormat('h:mm a').format(program.endTime)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: TvTheme.primaryAccent,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: program.progress,
                        minHeight: 4,
                        backgroundColor: Colors.white12,
                        color: TvTheme.primary,
                      ),
                    ),
                    if (program.description != null &&
                        program.description!.trim().isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        program.description!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: TvTheme.textMuted,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: TvTheme.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onPressed: () {
                if (!isPlaying) {
                  tvState.playChannel(channel);
                }
                onEnterFullscreen();
              },
              icon: const Icon(Icons.play_arrow_rounded, size: 20),
              label: Text(isPlaying ? 'Watch Fullscreen' : 'Play Channel'),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => tvState.toggleFavorite(channel),
              icon: Icon(
                channel.isFavorite
                    ? Icons.star_rounded
                    : Icons.star_outline_rounded,
                size: 18,
                color: channel.isFavorite
                    ? TvTheme.accentGold
                    : TvTheme.textMuted,
              ),
              label: Text(
                channel.isFavorite ? 'Remove Favorite' : 'Add to Favorites',
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final Color? accentColor;
  final VoidCallback onTap;

  const _RailItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      borderRadius: BorderRadius.circular(12),
      focusBackgroundColor: TvTheme.surfaceFocus,
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
        decoration: BoxDecoration(
          color: selected
              ? TvTheme.primary.withValues(alpha: 0.22)
              : (accentColor?.withValues(alpha: 0.16) ?? Colors.transparent),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 20,
              color: selected
                  ? TvTheme.primaryAccent
                  : (accentColor ?? Colors.white70),
            ),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                color: selected ? Colors.white : TvTheme.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TvChannelCard extends StatelessWidget {
  final Channel channel;
  final String? programTitle;
  final bool isPlaying;
  final bool isSelected;
  final bool autofocus;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;

  const _TvChannelCard({
    required this.channel,
    required this.isPlaying,
    required this.isSelected,
    required this.autofocus,
    required this.onTap,
    required this.onDoubleTap,
    this.programTitle,
  });

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      autofocus: autofocus,
      borderRadius: BorderRadius.circular(14),
      focusBackgroundColor: TvTheme.surfaceFocus,
      onTap: onTap,
      onLongPress: onDoubleTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected
              ? TvTheme.primary.withValues(alpha: 0.16)
              : TvTheme.surface.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isPlaying
                ? TvTheme.primaryAccent
                : (isSelected
                      ? TvTheme.primary.withValues(alpha: 0.5)
                      : TvTheme.borderSubtle),
            width: isPlaying ? 1.5 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: TvTheme.surfaceElevated,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: channel.logoUrl != null
                      ? CachedLogoImage(
                          url: channel.logoUrl!,
                          fit: BoxFit.contain,
                          fallback: const Icon(
                            Icons.live_tv_rounded,
                            color: TvTheme.primaryAccent,
                            size: 20,
                          ),
                        )
                      : const Icon(
                          Icons.live_tv_rounded,
                          color: TvTheme.primaryAccent,
                          size: 20,
                        ),
                ),
                const Spacer(),
                if (isPlaying)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: TvTheme.primary,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      'LIVE',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 9.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  )
                else
                  Text(
                    '#${channel.channelNumber}',
                    style: const TextStyle(
                      color: TvTheme.textMuted,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
              ],
            ),
            const Spacer(),
            Text(
              channel.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              programTitle ?? (channel.groupName ?? 'Live TV'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: TvTheme.textMuted, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}
