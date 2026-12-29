import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/tv_state_provider.dart';
import '../../services/app_platform.dart';
import '../../services/app_update_service.dart';
import '../../services/parental_lock_service.dart';
import '../../services/player_engine_router.dart';
import '../theme.dart';
import '../widgets/tv_toast.dart';
import 'playlist_manager_dialog.dart';
import 'recordings_screen.dart';

/// Dedicated full-screen Settings page with clean categorized sections.
class SettingsScreen extends StatelessWidget {
  final VoidCallback? onClose;

  const SettingsScreen({super.key, this.onClose});

  String _scaleModeLabel(VideoScaleMode mode) {
    switch (mode) {
      case VideoScaleMode.contain:
        return 'Best Fit (Original)';
      case VideoScaleMode.cover:
        return 'Fill Screen (Crop)';
      case VideoScaleMode.fitWidth:
        return 'Fit Width';
      case VideoScaleMode.fitHeight:
        return 'Fit Height';
      case VideoScaleMode.fourThree:
        return '4:3 Classic';
      case VideoScaleMode.sixteenNine:
        return '16:9 Widescreen';
    }
  }

  String _bufferLabel(int bytes) {
    final mb = (bytes / (1024 * 1024)).round();
    if (mb <= 8) return '$mb MB (Low Latency)';
    if (mb <= 32) return '$mb MB (Standard)';
    if (mb <= 64) return '$mb MB (Large)';
    return '$mb MB (Maximum)';
  }

  String _viewModeLabel(TvViewMode mode) {
    switch (mode) {
      case TvViewMode.quickOverlay:
        return 'Channel List';
      case TvViewMode.epgGrid:
        return 'EPG Timeline Grid';
      case TvViewMode.bottomScrollList:
        return 'Bottom Quick Bar';
    }
  }

  @override
  Widget build(BuildContext context) {
    final tvState = context.watch<TvStateProvider>();

    return Scaffold(
      backgroundColor: TvTheme.background,
      appBar: AppBar(
        backgroundColor: TvTheme.surface,
        elevation: 0,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: onClose == null,
        leading: onClose != null
            ? IconButton(
                icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                tooltip: 'Back',
                onPressed: onClose,
              )
            : null,
        title: const Text(
          'Settings',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(color: TvTheme.borderSubtle, height: 1),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            children: [
              _buildSectionHeader('SOURCES & GUIDE'),
              _buildCard([
                _buildTile(
                  icon: Icons.playlist_play_rounded,
                  iconColor: TvTheme.primaryAccent,
                  title: 'Playlists & Sources',
                  subtitle:
                      tvState.selectedPlaylist?.name ?? 'Manage M3U & Xtream',
                  autofocus: AppPlatform.isAndroidTV,
                  onTap: () {
                    PlaylistManagerDialog.show(context);
                  },
                ),
                _divider(),
                _buildTile(
                  icon: Icons.refresh_rounded,
                  iconColor: Colors.greenAccent,
                  title: 'Sync Active Playlist',
                  subtitle: tvState.isPlaylistSyncing
                      ? 'Refreshing channels...'
                      : 'Re-fetch channels for ${tvState.selectedPlaylist?.name ?? 'active playlist'}',
                  trailing: tvState.isPlaylistSyncing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: TvTheme.primaryAccent,
                          ),
                        )
                      : null,
                  onTap:
                      (tvState.isPlaylistSyncing ||
                          tvState.selectedPlaylist == null)
                      ? null
                      : () async {
                          final pl = tvState.selectedPlaylist!;
                          try {
                            final count = await tvState.refreshPlaylist(pl);
                            if (context.mounted) {
                              TvToast.success(
                                context,
                                'Synced "${pl.name}" ($count channels)',
                              );
                            }
                          } catch (e) {
                            if (context.mounted) {
                              TvToast.error(context, 'Sync failed: $e');
                            }
                          }
                        },
                ),
                _divider(),
                _buildTile(
                  icon: Icons.sync_rounded,
                  iconColor: Colors.greenAccent,
                  title: 'Sync EPG Program Guide',
                  subtitle: tvState.isEpgSyncing
                      ? 'Syncing program guide...'
                      : 'Refresh XMLTV / Xtream EPG data',
                  trailing: tvState.isEpgSyncing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: TvTheme.primaryAccent,
                          ),
                        )
                      : null,
                  onTap: tvState.isEpgSyncing
                      ? null
                      : () => tvState.autoSyncEpgIfNeeded(force: true),
                ),
                _divider(),
                _buildTile(
                  icon: Icons.view_quilt_rounded,
                  iconColor: Colors.amberAccent,
                  title: 'Default Guide Layout',
                  subtitle: _viewModeLabel(tvState.viewMode),
                  onTap: () => _pickViewMode(context, tvState),
                ),
              ]),

              const SizedBox(height: 20),
              _buildSectionHeader('PLAYBACK & ENGINE'),
              _buildCard([
                if (AppPlatform.isAndroid) ...[
                  _buildTile(
                    icon: Icons.memory_rounded,
                    iconColor: TvTheme.primaryAccent,
                    title: 'Player Engine',
                    subtitle: switch (tvState.mobilePlayerEngine) {
                      MobilePlayerEngine.auto =>
                        'Auto (ExoPlayer for DRM/DASH, libmpv for HLS/VOD)',
                      MobilePlayerEngine.libmpv =>
                        'libmpv (Quality, Audio Tracks & Subtitles)',
                      MobilePlayerEngine.exoPlayer =>
                        'ExoPlayer (Widevine DRM Compatibility)',
                    },
                    onTap: () => _pickPlayerEngine(context, tvState),
                  ),
                  _divider(),
                  _buildTile(
                    icon: Icons.surround_sound_rounded,
                    iconColor: Colors.tealAccent,
                    title: 'Audio Output (Dolby / Surround)',
                    subtitle:
                        '${_audioOutputModeLabel(tvState.audioOutputMode)} • ${tvState.audioCapabilities.summaryLabel}',
                    onTap: () => _pickAudioOutputMode(context, tvState),
                  ),
                  _divider(),
                ],
                _buildTile(
                  icon: Icons.graphic_eq_rounded,
                  iconColor: Colors.lightBlueAccent,
                  title: 'Audio Enhancement',
                  subtitle:
                      '${_audioEnhancementLabel(tvState.audioEnhancementMode)}${AppPlatform.isAndroid ? ' • ${PlayerEngineRouter.recommendedEnhancementHint(tvState.audioCapabilities)}' : ''}',
                  onTap: () => _pickAudioEnhancementMode(context, tvState),
                ),
                _divider(),
                _buildSwitchTile(
                  icon: Icons.developer_board_rounded,
                  iconColor: Colors.cyanAccent,
                  title: 'Hardware Decoding',
                  subtitle: 'Use GPU acceleration for smoother video',
                  value: tvState.hardwareDecoding,
                  onChanged: tvState.setHardwareDecoding,
                ),
                _divider(),
                _buildTile(
                  icon: Icons.aspect_ratio_rounded,
                  iconColor: Colors.white70,
                  title: 'Video Aspect Ratio',
                  subtitle: _scaleModeLabel(tvState.scaleMode),
                  onTap: () => _pickScaleMode(context, tvState),
                ),
                _divider(),
                _buildTile(
                  icon: Icons.speed_rounded,
                  iconColor: Colors.white70,
                  title: 'Playback Speed',
                  subtitle:
                      '${tvState.playbackRate}x${tvState.playbackRate == 1.0 ? ' (Normal)' : ''}',
                  onTap: () => _pickPlaybackSpeed(context, tvState),
                ),
                _divider(),
                _buildTile(
                  icon: Icons.storage_rounded,
                  iconColor: Colors.white70,
                  title: 'Stream Buffer Size',
                  subtitle: _bufferLabel(tvState.bufferSizeBytes),
                  onTap: () => _pickBufferSize(context, tvState),
                ),
              ]),

              const SizedBox(height: 20),
              _buildSectionHeader('PLAYER CONTROLS & BEHAVIOR'),
              _buildCard([
                if (AppPlatform.isHandheldMobile) ...[
                  _buildSwitchTile(
                    icon: Icons.touch_app_rounded,
                    iconColor: TvTheme.primaryAccent,
                    title: 'Touch Gestures',
                    subtitle:
                        'Swipe left for brightness, right for device volume',
                    value: tvState.mobileGesturesEnabled,
                    onChanged: tvState.setMobileGesturesEnabled,
                  ),
                  _divider(),
                ],
                _buildTile(
                  icon: Icons.timer_outlined,
                  iconColor: Colors.white70,
                  title: 'Controls Auto-Hide',
                  subtitle:
                      'Hide player HUD after ${tvState.osdTimeoutSeconds}s',
                  onTap: () => _pickOsdTimeout(context, tvState),
                ),
                if (!AppPlatform.isAndroidTV) ...[
                  _divider(),
                  _buildSwitchTile(
                    icon: Icons.picture_in_picture_rounded,
                    iconColor: TvTheme.primaryAccent,
                    title: 'Background PiP (Over Other Apps)',
                    subtitle:
                        'Float video over other apps when leaving TiViPlayer',
                    value: tvState.pipEnabled,
                    onChanged: tvState.setPipEnabled,
                  ),
                ],
                if (AppPlatform.isHandheldMobile && tvState.pipEnabled) ...[
                  _divider(),
                  _buildSwitchTile(
                    icon: Icons.picture_in_picture_alt_rounded,
                    iconColor: Colors.white70,
                    title: 'Auto PiP on Back',
                    subtitle: 'Float player when pressing Back while playing',
                    value: tvState.autoPipOnBack,
                    onChanged: tvState.setAutoPipOnBack,
                  ),
                ],
                _divider(),
                _buildSwitchTile(
                  icon: Icons.wb_sunny_outlined,
                  iconColor: Colors.amberAccent,
                  title: 'Keep Screen Awake',
                  subtitle: 'Prevent screen sleep during active playback',
                  value: tvState.keepScreenAwake,
                  onChanged: tvState.setKeepScreenAwake,
                ),
              ]),

              const SizedBox(height: 20),
              _buildSectionHeader('MEDIA HISTORY & PRIVACY'),
              _buildCard([
                _buildSwitchTile(
                  icon: Icons.history_rounded,
                  iconColor: TvTheme.primaryAccent,
                  title: 'Store Media History & Resume Data',
                  subtitle:
                      'Save last played stream, watch history, play counts & VOD timestamps',
                  value: tvState.storeMediaHistory,
                  onChanged: tvState.setStoreMediaHistory,
                ),
                _divider(),
                _buildTile(
                  icon: Icons.video_library_outlined,
                  iconColor: Colors.white70,
                  title: 'Recently Played',
                  subtitle: tvState.lastPlayedMedia != null
                      ? '${tvState.mediaHistory.length} saved • Last: ${tvState.lastPlayedMedia!.channelName}'
                      : (tvState.storeMediaHistory
                            ? 'No playback history yet'
                            : 'History storage is disabled'),
                  onTap: () => _showMediaHistoryDialog(context, tvState),
                ),
                _divider(),
                _buildTile(
                  icon: Icons.delete_sweep_outlined,
                  iconColor: Colors.redAccent,
                  title: 'Clear Media History',
                  subtitle:
                      'Delete watch history, resume timestamps & last played stream',
                  onTap: () => _confirmClearMediaHistory(context, tvState),
                ),
              ]),

              const SizedBox(height: 20),
              _buildSectionHeader('INTERFACE & DVR'),
              _buildCard([
                _buildSwitchTile(
                  icon: Icons.tag_rounded,
                  iconColor: Colors.white70,
                  title: 'Show Channel Numbers',
                  subtitle: 'Display channel numbers in lists and OSD',
                  value: tvState.showChannelNumbers,
                  onChanged: tvState.setShowChannelNumbers,
                ),
                _divider(),
                _buildTile(
                  icon: Icons.fiber_smart_record_rounded,
                  iconColor: Colors.redAccent,
                  title: 'DVR & Recordings',
                  subtitle: 'View recorded streams and scheduled timers',
                  onTap: () {
                    showDialog(
                      context: context,
                      builder: (_) => const RecordingsScreen(),
                    );
                  },
                ),
              ]),

              const SizedBox(height: 20),
              _buildSectionHeader('PARENTAL CONTROL'),
              _buildCard([
                _buildTile(
                  icon: Icons.pin_outlined,
                  iconColor: Colors.amberAccent,
                  title: tvState.hasParentalPin
                      ? 'Change Parental PIN'
                      : 'Set 4-Digit Parental PIN',
                  subtitle: tvState.hasParentalPin
                      ? 'PIN configured (••••)'
                      : 'Protect locked playlists with a PIN',
                  onTap: () async {
                    final pin = await ParentalLockService.promptSetPin(
                      context,
                      isChanging: tvState.hasParentalPin,
                    );
                    if (pin != null && context.mounted) {
                      tvState.setParentalPin(pin);
                      TvToast.success(context, 'Parental PIN saved');
                    }
                  },
                ),
                if (!AppPlatform.isAndroidTV) ...[
                  _divider(),
                  _buildSwitchTile(
                    icon: Icons.fingerprint_rounded,
                    iconColor: TvTheme.primaryAccent,
                    title: 'Biometric / Device Unlock',
                    subtitle: 'Use Fingerprint, Face ID, or system lock',
                    value: tvState.useBiometricForLock,
                    onChanged: tvState.setUseBiometricForLock,
                  ),
                ],
                if (tvState.hasAnyLockedPlaylists) ...[
                  _divider(),
                  _buildTile(
                    icon: Icons.lock_reset_rounded,
                    iconColor: Colors.orangeAccent,
                    title: 'Lock Protected Playlists Now',
                    subtitle: 'Require authentication again on next access',
                    onTap: () {
                      tvState.lockAllPlaylists();
                      TvToast.info(context, 'Protected playlists locked');
                    },
                  ),
                ],
              ]),

              const SizedBox(height: 20),
              _buildSectionHeader('ABOUT & UPDATES'),
              _buildCard([
                _buildTile(
                  icon: Icons.system_update_rounded,
                  iconColor: tvState.availableUpdate != null
                      ? TvTheme.primary
                      : TvTheme.primaryAccent,
                  title: 'Check for Updates',
                  subtitle: tvState.isCheckingUpdate
                      ? 'Checking GitHub Releases...'
                      : tvState.availableUpdate != null
                      ? 'Update available: ${tvState.availableUpdate!.tagName}'
                      : 'Current version: v${tvState.appVersion}',
                  trailing: tvState.isCheckingUpdate
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: TvTheme.primaryAccent,
                          ),
                        )
                      : null,
                  onTap: tvState.isCheckingUpdate
                      ? null
                      : () async {
                          final info = await tvState.checkForAppUpdates();
                          if (!context.mounted) return;
                          if (info != null &&
                              info.hasUpdateFor(
                                includeBeta: tvState.betaUpdatesEnabled,
                              )) {
                            await AppUpdateService.showUpdateDialog(
                              context,
                              info,
                            );
                          } else {
                            TvToast.success(
                              context,
                              'You are on the latest version (v${tvState.appVersion})',
                            );
                          }
                        },
                ),
                if (tvState.availableUpdate != null) ...[
                  _divider(),
                  _buildTile(
                    icon: Icons.download_rounded,
                    iconColor: Colors.greenAccent,
                    title: 'Update Now (${tvState.availableUpdate!.tagName})',
                    subtitle: 'Download & install latest release from GitHub',
                    onTap: () => AppUpdateService.showUpdateDialog(
                      context,
                      tvState.availableUpdate!,
                    ),
                  ),
                ],
                _divider(),
                _buildSwitchTile(
                  icon: Icons.autorenew_rounded,
                  iconColor: Colors.white70,
                  title: 'Auto-Check Updates',
                  subtitle: 'Check GitHub Releases automatically on startup',
                  value: tvState.autoCheckUpdates,
                  onChanged: tvState.setAutoCheckUpdates,
                ),
                _divider(),
                _buildSwitchTile(
                  icon: Icons.science_outlined,
                  iconColor: TvTheme.accentGold,
                  title: 'Enable Beta Updates',
                  subtitle: 'Include minor build-number & pre-release updates',
                  value: tvState.betaUpdatesEnabled,
                  onChanged: tvState.setBetaUpdatesEnabled,
                ),
                _divider(),
                _buildTile(
                  icon: Icons.live_tv_rounded,
                  iconColor: TvTheme.primary,
                  title: 'TiviPlayer TV',
                  subtitle:
                      'v${tvState.appVersion} • Engine: ${tvState.activePlayer != null ? 'libmpv' : (AppPlatform.isWeb ? 'Shaka' : 'ExoPlayer')}',
                ),
              ]),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
          color: TvTheme.textMuted,
        ),
      ),
    );
  }

  Widget _buildCard(List<Widget> children) {
    return Container(
      decoration: BoxDecoration(
        color: TvTheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: TvTheme.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }

  Widget _divider() =>
      const Divider(color: TvTheme.borderSubtle, height: 1, indent: 52);

  Widget _buildTile({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    Widget? trailing,
    bool autofocus = false,
    VoidCallback? onTap,
  }) {
    return _TvFocusableContainer(
      child: ListTile(
        autofocus: autofocus,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        leading: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: iconColor.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, color: iconColor, size: 19),
        ),
        title: Text(
          title,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, color: TvTheme.textMuted),
        ),
        trailing:
            trailing ??
            (onTap != null
                ? const Icon(
                    Icons.chevron_right_rounded,
                    color: TvTheme.textMuted,
                    size: 20,
                  )
                : null),
        onTap: onTap,
      ),
    );
  }

  Widget _buildSwitchTile({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return _TvFocusableContainer(
      child: SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        secondary: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: iconColor.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, color: iconColor, size: 19),
        ),
        title: Text(
          title,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, color: TvTheme.textMuted),
        ),
        value: value,
        activeThumbColor: TvTheme.primaryAccent,
        onChanged: onChanged,
      ),
    );
  }

  void _showOptionSheet<T>({
    required BuildContext context,
    required String title,
    required List<(T value, String label, String? subtitle)> options,
    required T currentValue,
    required ValueChanged<T> onSelected,
  }) {
    showModalBottomSheet(
      context: context,
      backgroundColor: TvTheme.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
            ),
            const Divider(color: TvTheme.borderSubtle, height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: options.map((opt) {
                  final selected = opt.$1 == currentValue;
                  return ListTile(
                    leading: Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      color: selected
                          ? TvTheme.primaryAccent
                          : TvTheme.textMuted,
                    ),
                    title: Text(
                      opt.$2,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: selected
                            ? FontWeight.bold
                            : FontWeight.w500,
                        color: selected ? Colors.white : Colors.white70,
                      ),
                    ),
                    subtitle: opt.$3 != null
                        ? Text(
                            opt.$3!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: TvTheme.textMuted,
                            ),
                          )
                        : null,
                    onTap: () {
                      onSelected(opt.$1);
                      Navigator.of(ctx).pop();
                    },
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _pickPlayerEngine(BuildContext context, TvStateProvider tvState) {
    _showOptionSheet<MobilePlayerEngine>(
      context: context,
      title: 'Android Player Engine',
      currentValue: tvState.mobilePlayerEngine,
      options: const [
        (
          MobilePlayerEngine.auto,
          'Auto (Recommended)',
          'ExoPlayer for DRM/DASH (.mpd), libmpv for HLS/TS/VOD',
        ),
        (
          MobilePlayerEngine.libmpv,
          'libmpv (Force)',
          'Full support for Video Quality, Audio Tracks, Subtitles & Buffer',
        ),
        (
          MobilePlayerEngine.exoPlayer,
          'ExoPlayer (Force)',
          'Best for Widevine DRM streams & hardware compatibility',
        ),
      ],
      onSelected: tvState.setMobilePlayerEngine,
    );
  }

  String _audioOutputModeLabel(AudioOutputMode mode) {
    return switch (mode) {
      AudioOutputMode.auto => 'Auto',
      AudioOutputMode.passthrough => 'Passthrough',
      AudioOutputMode.stereo => 'Stereo PCM',
    };
  }

  Future<void> _pickAudioOutputMode(
    BuildContext context,
    TvStateProvider tvState,
  ) async {
    await tvState.refreshAudioCapabilities(forceRefresh: true);
    if (!context.mounted) return;
    _showOptionSheet<AudioOutputMode>(
      context: context,
      title: 'Audio Output (${tvState.audioCapabilities.summaryLabel})',
      currentValue: tvState.audioOutputMode,
      options: const [
        (
          AudioOutputMode.auto,
          'Auto (Recommended)',
          'Enables Dolby Atmos / surround passthrough only for codecs advertised by this device',
        ),
        (
          AudioOutputMode.passthrough,
          'Passthrough (Dolby / DTS)',
          'Passes raw AC-3 / E-AC-3 / DTS / TrueHD bitstream to AVR or soundbar (volume controlled by TV/receiver)',
        ),
        (
          AudioOutputMode.stereo,
          'Stereo PCM',
          'Forces 2.0 stereo downmix (best for headphones or basic speakers)',
        ),
      ],
      onSelected: tvState.setAudioOutputMode,
    );
  }

  String _audioEnhancementLabel(AudioEnhancementMode mode) {
    return switch (mode) {
      AudioEnhancementMode.off => 'Original (Off)',
      AudioEnhancementMode.dialogueBoost => 'Dialogue Boost',
      AudioEnhancementMode.nightMode => 'Night Mode',
      AudioEnhancementMode.richSpatial => 'Rich / Spatial',
    };
  }

  void _pickAudioEnhancementMode(
    BuildContext context,
    TvStateProvider tvState,
  ) {
    _showOptionSheet<AudioEnhancementMode>(
      context: context,
      title: 'Audio Enhancement',
      currentValue: tvState.audioEnhancementMode,
      options: [
        const (
          AudioEnhancementMode.off,
          'Original (Off)',
          'Untouched stream audio (best for HDMI Dolby Atmos passthrough)',
        ),
        (
          AudioEnhancementMode.dialogueBoost,
          'Dialogue Boost',
          AppPlatform.isAndroid
              ? 'Safe normalized downmix with gentle vocal lift (zero video impact)'
              : 'Enhances speech clarity and levels quiet voices on speakers or headphones',
        ),
        (
          AudioEnhancementMode.nightMode,
          'Night Mode',
          AppPlatform.isAndroid
              ? 'Safe normalized downmix at softer peak level for late-night viewing'
              : 'Smooth dynamic range compression to soften loud peaks and keep dialogue audible',
        ),
        const (
          AudioEnhancementMode.richSpatial,
          'Rich / Spatial',
          'Subtle warmth and stereo widening on supported platforms (auto-bypassed for Atmos)',
        ),
      ],
      onSelected: tvState.setAudioEnhancementMode,
    );
  }

  Future<void> _showMediaHistoryDialog(
    BuildContext context,
    TvStateProvider tvState,
  ) async {
    await tvState.refreshMediaHistory();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => Consumer<TvStateProvider>(
        builder: (context, state, _) {
          final entries = state.mediaHistory;
          return AlertDialog(
            backgroundColor: TvTheme.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: TvTheme.borderSubtle),
            ),
            title: const Text(
              'Recently Played',
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
            content: SizedBox(
              width: 420,
              height: 360,
              child: entries.isEmpty
                  ? Center(
                      child: Text(
                        state.storeMediaHistory
                            ? 'No streams played yet.'
                            : 'Media history storage is turned off.',
                        style: const TextStyle(color: TvTheme.textMuted),
                      ),
                    )
                  : ListView.separated(
                      itemCount: entries.length,
                      separatorBuilder: (_, _) =>
                          const Divider(color: TvTheme.borderSubtle, height: 1),
                      itemBuilder: (context, index) {
                        final entry = entries[index];
                        final subtitleParts = <String>[
                          entry.isVod ? 'VOD' : 'Live',
                          if (entry.groupName != null &&
                              entry.groupName!.isNotEmpty)
                            entry.groupName!,
                          '${entry.playCount}x',
                          if (entry.isVod && entry.positionMs > 0)
                            entry.durationMs > 0
                                ? '${entry.formattedPosition} / ${entry.formattedDuration}'
                                : entry.formattedPosition,
                        ];
                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          leading: Icon(
                            entry.isVod
                                ? Icons.movie_outlined
                                : Icons.live_tv_rounded,
                            color: TvTheme.primaryAccent,
                            size: 20,
                          ),
                          title: Text(
                            entry.channelName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                subtitleParts.join(' • '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: TvTheme.textMuted,
                                  fontSize: 11,
                                ),
                              ),
                              if (entry.progress > 0) ...[
                                const SizedBox(height: 4),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(2),
                                  child: LinearProgressIndicator(
                                    value: entry.progress,
                                    minHeight: 2.5,
                                    backgroundColor: Colors.white12,
                                    color: TvTheme.primary,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          trailing: IconButton(
                            tooltip: 'Remove',
                            icon: const Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: Colors.white54,
                            ),
                            onPressed: () =>
                                state.removeMediaHistoryEntry(entry.streamUrl),
                          ),
                        );
                      },
                    ),
            ),
            actions: [
              if (entries.isNotEmpty)
                TextButton(
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    await _confirmClearMediaHistory(context, state);
                  },
                  child: const Text(
                    'Clear All',
                    style: TextStyle(color: Colors.redAccent),
                  ),
                ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text(
                  'Close',
                  style: TextStyle(color: Colors.white70),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _confirmClearMediaHistory(
    BuildContext context,
    TvStateProvider tvState,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: TvTheme.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: TvTheme.borderSubtle),
        ),
        title: const Text(
          'Clear Media History?',
          style: TextStyle(color: Colors.white, fontSize: 16),
        ),
        content: const Text(
          'This removes all recently played streams, saved VOD resume timestamps, and last played channel data.',
          style: TextStyle(color: TvTheme.textMuted, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: Colors.white70),
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await tvState.clearMediaHistory();
      if (context.mounted) {
        TvToast.success(context, 'Media history cleared');
      }
    }
  }

  void _pickScaleMode(BuildContext context, TvStateProvider tvState) {
    _showOptionSheet<VideoScaleMode>(
      context: context,
      title: 'Video Aspect Ratio',
      currentValue: tvState.scaleMode,
      options: [
        for (final m in VideoScaleMode.values) (m, _scaleModeLabel(m), null),
      ],
      onSelected: tvState.setScaleMode,
    );
  }

  void _pickPlaybackSpeed(BuildContext context, TvStateProvider tvState) {
    _showOptionSheet<double>(
      context: context,
      title: 'Playback Speed',
      currentValue: tvState.playbackRate,
      options: const [
        (0.75, '0.75x', null),
        (1.0, '1.0x (Normal)', null),
        (1.25, '1.25x', null),
        (1.5, '1.5x', null),
        (2.0, '2.0x', null),
      ],
      onSelected: tvState.setPlaybackRate,
    );
  }

  void _pickBufferSize(BuildContext context, TvStateProvider tvState) {
    _showOptionSheet<int>(
      context: context,
      title: 'Stream Buffer Size',
      currentValue: tvState.bufferSizeBytes,
      options: const [
        (8 * 1024 * 1024, '8 MB (Low Latency)', 'Fast channel switching'),
        (32 * 1024 * 1024, '32 MB (Standard)', 'Balanced for most streams'),
        (64 * 1024 * 1024, '64 MB (Large)', 'Helps prevent buffering'),
        (128 * 1024 * 1024, '128 MB (Maximum)', 'Best for unstable networks'),
      ],
      onSelected: tvState.setBufferSize,
    );
  }

  void _pickOsdTimeout(BuildContext context, TvStateProvider tvState) {
    _showOptionSheet<int>(
      context: context,
      title: 'Controls Auto-Hide Delay',
      currentValue: tvState.osdTimeoutSeconds,
      options: const [
        (3, '3 seconds', null),
        (4, '4 seconds (Default)', null),
        (6, '6 seconds', null),
        (10, '10 seconds', null),
      ],
      onSelected: tvState.setOsdTimeoutSeconds,
    );
  }

  void _pickViewMode(BuildContext context, TvStateProvider tvState) {
    _showOptionSheet<TvViewMode>(
      context: context,
      title: 'Default Guide Layout',
      currentValue: tvState.viewMode,
      options: const [
        (
          TvViewMode.quickOverlay,
          'Channel List',
          'Clean vertical channel list',
        ),
        (
          TvViewMode.epgGrid,
          'EPG Timeline Grid',
          'Horizontal program schedule',
        ),
        (
          TvViewMode.bottomScrollList,
          'Bottom Quick Bar',
          'Program info + horizontal channel strip',
        ),
      ],
      onSelected: tvState.setViewMode,
    );
  }
}

class _TvFocusableContainer extends StatefulWidget {
  final Widget child;

  const _TvFocusableContainer({required this.child});

  @override
  State<_TvFocusableContainer> createState() => _TvFocusableContainerState();
}

class _TvFocusableContainerState extends State<_TvFocusableContainer> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (hasFocus) {
        if (mounted && _focused != hasFocus) {
          setState(() => _focused = hasFocus);
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          color: _focused ? TvTheme.surfaceFocus : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: _focused ? Colors.white : Colors.transparent,
            width: 2,
          ),
        ),
        child: widget.child,
      ),
    );
  }
}
