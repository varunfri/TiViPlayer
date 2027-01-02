import 'dart:async';
import '../../services/app_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';
import '../../models/channel.dart';
import '../../models/playlist.dart';
import '../../providers/tv_state_provider.dart';
import '../../ui/theme.dart';
import '../../ui/widgets/video_player_widget.dart';
import '../../ui/widgets/channel_tile_widget.dart';
import '../../ui/widgets/epg_detail_panel.dart';
import '../../ui/widgets/epg_grid_view.dart';
import '../../ui/widgets/player_controls_osd.dart';
import '../../services/system_pip_service.dart';
import '../../services/app_update_service.dart';
import '../../services/parental_lock_service.dart';
import '../../services/channel_filter_helper.dart';
import '../widgets/tv_toast.dart';
import '../widgets/bottom_channel_scroll_list.dart';
import 'playlist_manager_dialog.dart';
import 'recordings_screen.dart';
import 'settings_screen.dart';
import 'stream_settings_dialog.dart';
import '../widgets/desktop_pip_view.dart';
import '../widgets/smooth_pip_overlay.dart';
import '../widgets/vlc_mobile_player_overlay.dart';
import '../widgets/cached_logo_image.dart';
import '../widgets/marquee_text.dart';
import '../../utils/media_title_formatter.dart';
import '../widgets/tv_focusable.dart';
import '../widgets/tv_android_home_view.dart';

class TvHomeScreen extends StatefulWidget {
  const TvHomeScreen({super.key});

  @override
  State<TvHomeScreen> createState() => _TvHomeScreenState();
}

class _TvHomeScreenState extends State<TvHomeScreen> {
  final TextEditingController _searchController = TextEditingController();
  AppLifecycleListener? _lifecycleListener;
  final FocusNode _keyboardFocusNode = FocusNode();
  final FocusNode _searchFocusNode = FocusNode();
  final FocusNode _primaryPlayPauseFocusNode = FocusNode();
  final GlobalKey _playerGlobalKey = GlobalKey();

  bool _showOsdInFullscreen = false;
  double? _channelsPaneWidth;
  bool _isResizingChannelsPane = false;
  bool _isMobileSearchOpen = false;
  int _mobileNavIndex =
      0; // 0: Playlists, 1: Channels, 2: Guide, 3: Favorites, 4: Settings
  bool _autoPipForNav = false;
  bool _showDesktopSettingsOverlay = false;
  Playlist? _openedPlaylistInTab;
  Timer? _osdHideTimer;
  int? _lastPlayedChannelId;
  int? _lastSelectedGroupId;
  bool _hasPlayerError = false;
  bool _isExitDialogOpen = false;
  Channel? _previewChannel;
  Timer? _previewChannelTimer;

  String _numericChannelBuffer = '';
  Timer? _numericChannelTimer;

  final ScrollController _channelsScrollController = ScrollController();
  final ScrollController _groupsScrollController = ScrollController();
  final ScrollController _mobileCategoriesScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
    if (AppPlatform.isAndroidTV) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else if (AppPlatform.isHandheldMobile) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final tvState = context.read<TvStateProvider>();
      await tvState.initialize();
      if (mounted && tvState.autoCheckUpdates && !AppPlatform.isWeb) {
        final update = await tvState.checkForAppUpdates(silent: true);
        if (mounted &&
            update != null &&
            update.hasUpdateFor(includeBeta: tvState.betaUpdatesEnabled)) {
          AppUpdateService.showUpdateDialog(context, update);
        }
      }
    });
    SystemPipService.addPipListener(_onPipChanged);
    _lifecycleListener = AppLifecycleListener(
      onPause: _flushPlaybackPosition,
      onInactive: _flushPlaybackPosition,
      onHide: _flushPlaybackPosition,
      onDetach: _flushPlaybackPosition,
    );
  }

  void _flushPlaybackPosition() {
    if (!mounted) return;
    try {
      context.read<TvStateProvider>().flushPlaybackPosition();
    } catch (_) {}
  }

  void _onPipChanged(bool inPip) {
    if (!mounted) return;
    if (inPip) {
      _flushPlaybackPosition();
      if (_showDesktopSettingsOverlay) {
        setState(() => _showDesktopSettingsOverlay = false);
      }
      if (AppPlatform.isHandheldMobile) {
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
      // Pop open dialogs when entering system PiP so only the video shows
      Navigator.of(
        context,
        rootNavigator: true,
      ).popUntil((route) => route.isFirst);
    } else {
      final tvState = context.read<TvStateProvider>();
      if (AppPlatform.isHandheldMobile &&
          tvState.activePlayingChannel != null &&
          tvState.isEpgOverlayVisible &&
          _mobileNavIndex != 1 &&
          !tvState.isPipMode) {
        _autoPipForNav = true;
        tvState.setPipMode(true);
      }
    }
  }

  Future<void> _enterFullscreenLandscape(TvStateProvider tvState) async {
    if (tvState.activePlayingChannel == null &&
        tvState.selectedChannel != null) {
      tvState.playChannel(tvState.selectedChannel!);
    } else if (tvState.activePlayingChannel != null && !tvState.isPlaying) {
      tvState.resumePlayback();
    }
    if (tvState.isEpgOverlayVisible) {
      tvState.toggleEpgOverlay();
    }
    if (AppPlatform.isHandheldMobile) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  Future<void> _exitFullscreenPortrait(TvStateProvider tvState) async {
    if (!tvState.isEpgOverlayVisible) {
      tvState.toggleEpgOverlay();
    }
    if (AppPlatform.isHandheldMobile) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void _toggleFullscreenOrientation(TvStateProvider tvState) {
    if (tvState.isEpgOverlayVisible) {
      _enterFullscreenLandscape(tvState);
    } else {
      _exitFullscreenPortrait(tvState);
    }
  }

  Future<void> _toggleWindowFullscreen(TvStateProvider tvState) async {
    if (!AppPlatform.isDesktop) {
      _toggleFullscreenOrientation(tvState);
      return;
    }
    if (tvState.isDesktopPip) {
      await tvState.exitDesktopPip();
    }
    try {
      final isFullScreen = await windowManager.isFullScreen();
      await windowManager.setFullScreen(!isFullScreen);
    } catch (e) {
      debugPrint('[TvHomeScreen] Window fullscreen toggle failed: $e');
    }
  }

  @override
  void dispose() {
    if (AppPlatform.isHandheldMobile) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    SystemPipService.removePipListener(_onPipChanged);
    _lifecycleListener?.dispose();
    _searchController.dispose();
    _keyboardFocusNode.dispose();
    _searchFocusNode.dispose();
    _primaryPlayPauseFocusNode.dispose();
    _channelsScrollController.dispose();
    _groupsScrollController.dispose();
    _mobileCategoriesScrollController.dispose();
    _osdHideTimer?.cancel();
    _previewChannelTimer?.cancel();
    _numericChannelTimer?.cancel();
    super.dispose();
  }

  void _scrollToActiveChannel(TvStateProvider tvState) {
    if (!_channelsScrollController.hasClients) return;
    final activeId =
        tvState.activePlayingChannel?.id ?? tvState.selectedChannel?.id;
    if (activeId == null) return;
    final index = tvState.channels.indexWhere((c) => c.id == activeId);
    if (index >= 0) {
      const itemHeight = 72.0;
      final target = (index * itemHeight - 80.0).clamp(
        0.0,
        _channelsScrollController.position.maxScrollExtent,
      );
      _channelsScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _scrollToSelectedGroup(TvStateProvider tvState) {
    final groupId = tvState.selectedGroup?.id;
    if (groupId == null) return;
    final index = tvState.groups.indexWhere((g) => g.id == groupId);
    if (index < 0) return;

    if (_groupsScrollController.hasClients) {
      const itemHeight = 48.0;
      final target = (index * itemHeight - 60.0).clamp(
        0.0,
        _groupsScrollController.position.maxScrollExtent,
      );
      _groupsScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }

    if (_mobileCategoriesScrollController.hasClients) {
      const chipWidth = 110.0;
      final target = (index * chipWidth - 40.0).clamp(
        0.0,
        _mobileCategoriesScrollController.position.maxScrollExtent,
      );
      _mobileCategoriesScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _handleBackNavigation(
    TvStateProvider tvState, {
    required bool isMobilePortrait,
    required bool isMobile,
  }) {
    if (_previewChannel != null) {
      _previewChannelTimer?.cancel();
      setState(() => _previewChannel = null);
      return;
    }
    if (tvState.showBottomChannelList) {
      tvState.setBottomChannelList(false);
      return;
    }
    if (_showOsdInFullscreen) {
      _osdHideTimer?.cancel();
      setState(() => _showOsdInFullscreen = false);
      if (AppPlatform.isAndroidTV) {
        _keyboardFocusNode.requestFocus();
      }
      return;
    }
    if (_showDesktopSettingsOverlay) {
      setState(() => _showDesktopSettingsOverlay = false);
      if (_autoPipForNav) {
        _autoPipForNav = false;
        tvState.setPipMode(false);
      }
      return;
    }
    if (tvState.isDesktopPip) {
      tvState.exitDesktopPip();
      return;
    }
    if (isMobilePortrait &&
        _mobileNavIndex == 0 &&
        _openedPlaylistInTab != null) {
      setState(() => _openedPlaylistInTab = null);
      return;
    }
    if (isMobilePortrait && _isMobileSearchOpen) {
      setState(() {
        _isMobileSearchOpen = false;
        if (_searchController.text.isNotEmpty) {
          _searchController.clear();
          tvState.setSearchQuery('');
        }
      });
      return;
    }
    if (AppPlatform.isAndroidTV) {
      // On Android TV:
      // - In Fullscreen Player (overlays/HUD already hidden), Back returns to TV Home / Channels.
      // - In TV Home / Channels, Back opens the Exit Confirmation Dialog (never loops back to Player).
      if (!tvState.isEpgOverlayVisible) {
        tvState.toggleEpgOverlay();
        return;
      }
      if (tvState.viewMode == TvViewMode.epgGrid) {
        tvState.setViewMode(TvViewMode.quickOverlay);
        return;
      }
      _showExitConfirmationDialog();
      return;
    }

    if (isMobile) {
      // On Mobile:
      // - In Fullscreen Landscape (!isEpgOverlayVisible), Back exits to Portrait browse UI.
      // - In Portrait browse UI (isEpgOverlayVisible), Back returns from sub-tabs or shows Exit dialog (never jumps into fullscreen!).
      if (!tvState.isEpgOverlayVisible) {
        _exitFullscreenPortrait(tvState);
        return;
      }
      if (tvState.isPipMode) {
        _autoPipForNav = false;
        tvState.setPipMode(false);
        return;
      }
      if (_mobileNavIndex != 0 && _mobileNavIndex != 1) {
        setState(() => _mobileNavIndex = 1);
        if (_autoPipForNav) {
          _autoPipForNav = false;
          tvState.setPipMode(false);
        }
        tvState.setViewMode(TvViewMode.quickOverlay);
        return;
      }
      _showExitConfirmationDialog();
      return;
    }

    if (tvState.isDesktopPip) {
      tvState.exitDesktopPip();
      return;
    }

    // In Guide or EPG UI (Desktop), pressing Back returns directly to the Player UI.
    if (tvState.isEpgOverlayVisible) {
      if (tvState.isPipMode) {
        tvState.setPipMode(false);
      }
      if (tvState.viewMode == TvViewMode.epgGrid ||
          tvState.activePlayingChannel != null ||
          tvState.selectedChannel != null) {
        _enterFullscreenLandscape(tvState);
        return;
      }
    } else {
      if (tvState.activePlayingChannel != null &&
          tvState.isPlaying &&
          tvState.pipEnabled &&
          tvState.autoPipOnBack) {
        tvState.enterSystemPip(context: context);
        return;
      }
    }
    _showExitConfirmationDialog();
  }

  Future<void> _showExitConfirmationDialog() async {
    if (_isExitDialogOpen || !mounted) return;
    _isExitDialogOpen = true;
    try {
      final shouldExit = await showDialog<bool>(
        context: context,
        useRootNavigator: true,
        builder: (ctx) => AlertDialog(
          backgroundColor: TvTheme.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: TvTheme.borderSubtle),
          ),
          title: const Row(
            children: [
              Icon(Icons.exit_to_app_rounded, color: TvTheme.primaryAccent),
              SizedBox(width: 10),
              Text(
                'Exit TiViPlayer?',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          content: const Text(
            'Are you sure you want to stop playback and exit the app?',
            style: TextStyle(color: TvTheme.textMuted, fontSize: 13.5),
          ),
          actions: [
            TvFocusable(
              autofocus: true,
              borderRadius: BorderRadius.circular(10),
              focusBackgroundColor: TvTheme.surfaceFocus,
              onTap: () => Navigator.of(ctx).pop(false),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Text(
                  'Cancel',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            TvFocusable(
              borderRadius: BorderRadius.circular(10),
              focusBackgroundColor: TvTheme.primary,
              onTap: () => Navigator.of(ctx).pop(true),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: TvTheme.primary,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  'Exit',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      if (shouldExit == true) {
        SystemNavigator.pop();
      }
    } finally {
      _isExitDialogOpen = false;
    }
  }

  void _triggerOsd({bool focusPlayPause = false}) {
    if (!_showOsdInFullscreen) {
      setState(() => _showOsdInFullscreen = true);
    }
    _osdHideTimer?.cancel();
    final timeout = AppPlatform.isAndroidTV
        ? 4
        : context.read<TvStateProvider>().osdTimeoutSeconds;
    _osdHideTimer = Timer(Duration(seconds: timeout), () {
      if (mounted) {
        setState(() => _showOsdInFullscreen = false);
        if (AppPlatform.isAndroidTV &&
            !context.read<TvStateProvider>().isEpgOverlayVisible) {
          _keyboardFocusNode.requestFocus();
        }
      }
    });
    if (focusPlayPause && AppPlatform.isAndroidTV) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _showOsdInFullscreen) {
          _primaryPlayPauseFocusNode.requestFocus();
        }
      });
    }
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    if (!mounted) return false;

    // Check if another route/dialog is currently active on top of TvHomeScreen
    final modalRoute = ModalRoute.of(context);
    if (modalRoute != null && !modalRoute.isCurrent) {
      return false;
    }

    // Check if an editable text field (such as search or modal input) has focus
    if (_isEditableFocused()) {
      // In text fields, handle Escape to clear and dismiss focus
      if (event is KeyDownEvent &&
          (event.logicalKey == LogicalKeyboardKey.escape ||
              event.logicalKey == LogicalKeyboardKey.goBack)) {
        if (_searchFocusNode.hasFocus) {
          _searchController.clear();
          context.read<TvStateProvider>().setSearchQuery('');
          _searchFocusNode.unfocus();
          return true;
        }
      }
      return false;
    }

    // Only process KeyDown and KeyRepeat events for triggering shortcuts
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      if (_isShortcutKey(event.logicalKey)) {
        return true;
      }
      return false;
    }

    final tvState = context.read<TvStateProvider>();
    final key = event.logicalKey;

    // If player is currently in error state (No Signal / DRM Error),
    // allow navigation keys (Arrows, Tab) and action keys (Enter, Space, Select)
    // to pass directly through to the error card buttons for remote / keyboard control!
    if (_hasPlayerError) {
      if (key == LogicalKeyboardKey.space ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight ||
          key == LogicalKeyboardKey.tab) {
        return false;
      }
    }

    // 1. BACK / ESCAPE DISMISSAL HIERARCHY
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (event is KeyDownEvent) {
        final size = MediaQuery.sizeOf(context);
        final orientation = MediaQuery.orientationOf(context);
        final isMobile = !AppPlatform.isAndroidTV && size.shortestSide < 600;
        final isMobilePortrait =
            isMobile && orientation == Orientation.portrait;
        _handleBackNavigation(
          tvState,
          isMobilePortrait: isMobilePortrait,
          isMobile: isMobile,
        );
      }
      return true;
    }

    // 2. PLAY / PAUSE / STOP / MEDIA TRACK KEYS
    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.keyK ||
        key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause ||
        key == LogicalKeyboardKey.mediaStop) {
      final hasActivePlayer = tvState.activePlayingChannel != null;
      if (!hasActivePlayer &&
          (key == LogicalKeyboardKey.mediaPlayPause ||
              key == LogicalKeyboardKey.mediaPlay ||
              key == LogicalKeyboardKey.mediaPause ||
              key == LogicalKeyboardKey.mediaStop)) {
        return false;
      }
      if (key == LogicalKeyboardKey.mediaPlay) {
        tvState.resumePlayback();
      } else if (key == LogicalKeyboardKey.mediaPause ||
          key == LogicalKeyboardKey.mediaStop) {
        tvState.stopPlayback();
      } else {
        tvState.playOrPause();
      }
      if (!AppPlatform.isAndroidTV ||
          key != LogicalKeyboardKey.mediaPlayPause) {
        _triggerOsd();
      }
      return true;
    }

    if (tvState.activePlayingChannel != null) {
      if (key == LogicalKeyboardKey.mediaTrackNext) {
        tvState.playNextChannel();
        _triggerOsd();
        return true;
      }
      if (key == LogicalKeyboardKey.mediaTrackPrevious) {
        tvState.playPreviousChannel();
        _triggerOsd();
        return true;
      }
    }

    // 3. MUTE / UNMUTE
    if (key == LogicalKeyboardKey.keyM ||
        key == LogicalKeyboardKey.audioVolumeMute) {
      tvState.toggleMute();
      _triggerOsd();
      return true;
    }

    // 4. VOLUME UP
    if (key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.numpadAdd ||
        key == LogicalKeyboardKey.audioVolumeUp ||
        key == LogicalKeyboardKey.bracketRight) {
      _adjustVolume(tvState, 0.05);
      return true;
    }

    // 5. VOLUME DOWN
    if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract ||
        key == LogicalKeyboardKey.audioVolumeDown ||
        key == LogicalKeyboardKey.bracketLeft) {
      _adjustVolume(tvState, -0.05);
      return true;
    }

    // 6. APP WINDOW FULLSCREEN TOGGLE (F, Cmd+F / Win+F / Ctrl+F, or F11)
    if ((key == LogicalKeyboardKey.keyF &&
            !HardwareKeyboard.instance.isAltPressed) ||
        key == LogicalKeyboardKey.f11) {
      if (event is KeyDownEvent) {
        _toggleWindowFullscreen(tvState);
      }
      return true;
    }

    // 6.1 VIDEO / THEATER FULLSCREEN TOGGLE (T)
    if (key == LogicalKeyboardKey.keyT &&
        !HardwareKeyboard.instance.isMetaPressed &&
        !HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isAltPressed) {
      if (event is KeyDownEvent) {
        _toggleFullscreenOrientation(tvState);
      }
      return true;
    }

    // 7. BOTTOM CHANNEL DRAWER / QUICK SWITCHER
    if (key == LogicalKeyboardKey.keyC) {
      tvState.toggleBottomChannelList();
      return true;
    }

    // 8. GUIDE / EPG OVERLAY TOGGLE
    if (key == LogicalKeyboardKey.keyG ||
        key == LogicalKeyboardKey.keyE ||
        key == LogicalKeyboardKey.tab) {
      tvState.toggleEpgOverlay();
      return true;
    }

    // 9. CYCLE VIEW MODE
    if (key == LogicalKeyboardKey.keyV) {
      tvState.cycleViewMode();
      _triggerOsd();
      return true;
    }

    // 10. CYCLE ASPECT RATIO / SCALE MODE
    if (key == LogicalKeyboardKey.keyA) {
      tvState.cycleScaleMode();
      _triggerOsd();
      return true;
    }

    // 11. RECORDINGS SCREEN
    if (key == LogicalKeyboardKey.keyR) {
      showDialog(context: context, builder: (_) => const RecordingsScreen());
      return true;
    }

    // 12. SETTINGS / STREAM OPTIONS
    if (key == LogicalKeyboardKey.keyO ||
        (key == LogicalKeyboardKey.comma &&
            (HardwareKeyboard.instance.isMetaPressed ||
                HardwareKeyboard.instance.isControlPressed))) {
      showDialog(
        context: context,
        builder: (_) => const StreamSettingsDialog(initialTabIndex: 0),
      );
      return true;
    }

    // 13. PICTURE-IN-PICTURE (PiP)
    if (key == LogicalKeyboardKey.keyP &&
        !AppPlatform.isAndroidTV &&
        event is KeyDownEvent) {
      if (AppPlatform.isDesktop) {
        tvState.toggleDesktopPip();
      } else {
        if (!tvState.isEpgOverlayVisible) {
          _exitFullscreenPortrait(tvState);
        }
        tvState.enterSystemPip(context: context);
      }
      return true;
    }

    // 14. TOGGLE FAVORITE / BOOKMARK
    if (key == LogicalKeyboardKey.keyB || key == LogicalKeyboardKey.keyD) {
      final ch = tvState.activePlayingChannel ?? tvState.selectedChannel;
      if (ch != null) {
        tvState.toggleFavorite(ch);
        TvToast.info(
          context,
          ch.isFavorite ? 'Added to favorites' : 'Removed from favorites',
        );
      }
      return true;
    }

    // 15. SEARCH ACTIVATION (/ or Cmd+S / Win+S / Ctrl+S)
    if (key == LogicalKeyboardKey.slash ||
        (key == LogicalKeyboardKey.keyS &&
            (HardwareKeyboard.instance.isMetaPressed ||
                HardwareKeyboard.instance.isControlPressed))) {
      if (!tvState.isEpgOverlayVisible) {
        tvState.toggleEpgOverlay();
      }
      _searchFocusNode.requestFocus();
      return true;
    }

    // 16. CHANNEL UP / DOWN (PageUp / PageDown, ChannelUp / ChannelDown)
    if (key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.channelUp) {
      tvState.playPreviousChannel();
      _triggerOsd();
      return true;
    }
    if (key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.channelDown) {
      tvState.playNextChannel();
      _triggerOsd();
      return true;
    }

    // 17. VOD DEDICATED SEEK KEYS (J / L / MediaRewind / MediaFastForward) - works in all views!
    if (tvState.isVodStream) {
      if (key == LogicalKeyboardKey.keyJ ||
          key == LogicalKeyboardKey.mediaRewind) {
        tvState.seekRelative(const Duration(seconds: -10));
        _triggerOsd();
        TvToast.info(context, '<< 10s (${tvState.formattedPlaybackPosition})');
        return true;
      } else if (key == LogicalKeyboardKey.keyL ||
          key == LogicalKeyboardKey.mediaFastForward) {
        tvState.seekRelative(const Duration(seconds: 10));
        _triggerOsd();
        TvToast.info(context, '>> 10s (${tvState.formattedPlaybackPosition})');
        return true;
      }
    }

    // 18. ANDROID TV FULLSCREEN D-PAD & HUD INTERCEPTION
    if (AppPlatform.isAndroidTV &&
        !tvState.isEpgOverlayVisible &&
        !tvState.showBottomChannelList &&
        !_hasPlayerError) {
      if (_showOsdInFullscreen) {
        // Any key press while HUD is visible resets the 4s auto-hide timer
        _triggerOsd();
        return false;
      }

      // HUD is hidden:
      if (key == LogicalKeyboardKey.arrowLeft) {
        tvState.seekRelative(const Duration(seconds: -10));
        _triggerOsd();
        return true;
      } else if (key == LogicalKeyboardKey.arrowRight) {
        tvState.seekRelative(const Duration(seconds: 10));
        _triggerOsd();
        return true;
      } else if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        if (event is KeyDownEvent) {
          if (_previewChannel != null &&
              (key == LogicalKeyboardKey.select ||
                  key == LogicalKeyboardKey.enter ||
                  key == LogicalKeyboardKey.numpadEnter)) {
            _confirmPreviewChannel(tvState);
          } else {
            // Wake HUD and focus primary Play/Pause without toggling playback
            _triggerOsd(focusPlayPause: true);
          }
        }
        return true;
      }
    }

    // 18b. DESKTOP/NON-TV FULLSCREEN ARROW KEYS & ENTER (only when OSD and bottom channel bar are hidden)
    if (!AppPlatform.isAndroidTV &&
        !tvState.isEpgOverlayVisible &&
        !_showOsdInFullscreen &&
        !tvState.showBottomChannelList) {
      if (key == LogicalKeyboardKey.arrowUp) {
        _stepPreviewChannel(tvState, -1);
        return true;
      } else if (key == LogicalKeyboardKey.arrowDown) {
        _stepPreviewChannel(tvState, 1);
        return true;
      } else if (key == LogicalKeyboardKey.arrowLeft) {
        if (tvState.isVodStream) {
          tvState.seekRelative(const Duration(seconds: -10));
          _triggerOsd();
          TvToast.info(
            context,
            '<< 10s (${tvState.formattedPlaybackPosition})',
          );
        } else if (!AppPlatform.isAndroidTV) {
          _adjustVolume(tvState, -0.05);
        }
        return true;
      } else if (key == LogicalKeyboardKey.arrowRight) {
        if (tvState.isVodStream) {
          tvState.seekRelative(const Duration(seconds: 10));
          _triggerOsd();
          TvToast.info(
            context,
            '>> 10s (${tvState.formattedPlaybackPosition})',
          );
        } else if (!AppPlatform.isAndroidTV) {
          _adjustVolume(tvState, 0.05);
        }
        return true;
      } else if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.keyI) {
        if (_previewChannel != null && key != LogicalKeyboardKey.keyI) {
          _confirmPreviewChannel(tvState);
        } else {
          _triggerOsd();
        }
        return true;
      }
    }

    // 18. DIRECT NUMERIC CHANNEL TUNING (0-9)
    final digit = _getDigitFromKey(key);
    if (digit != null) {
      _handleNumericInput(digit, tvState);
      return true;
    }

    return false;
  }

  bool _isEditableFocused() {
    if (_searchFocusNode.hasFocus ||
        TvAdaptiveTextField.isAnyNativeFieldFocused) {
      return true;
    }
    if (mounted && TvTextFieldFocus.isSoftKeyboardVisible(context)) {
      return true;
    }
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    if (ctx.findAncestorWidgetOfExactType<EditableText>() != null) return true;
    if (ctx.findAncestorStateOfType<EditableTextState>() != null) return true;
    return false;
  }

  bool _isShortcutKey(LogicalKeyboardKey key) {
    if (_hasPlayerError) {
      if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.tab) {
        return false;
      }
    }
    return key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.keyK ||
        key == LogicalKeyboardKey.keyM ||
        key == LogicalKeyboardKey.keyF ||
        key == LogicalKeyboardKey.f11 ||
        key == LogicalKeyboardKey.keyT ||
        key == LogicalKeyboardKey.keyC ||
        key == LogicalKeyboardKey.keyG ||
        key == LogicalKeyboardKey.keyE ||
        key == LogicalKeyboardKey.tab ||
        key == LogicalKeyboardKey.keyV ||
        key == LogicalKeyboardKey.keyA ||
        key == LogicalKeyboardKey.keyR ||
        key == LogicalKeyboardKey.keyO ||
        key == LogicalKeyboardKey.keyP ||
        key == LogicalKeyboardKey.keyB ||
        key == LogicalKeyboardKey.keyD ||
        key == LogicalKeyboardKey.slash ||
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.bracketLeft ||
        key == LogicalKeyboardKey.bracketRight ||
        key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.pageDown ||
        (key == LogicalKeyboardKey.keyS &&
            (HardwareKeyboard.instance.isMetaPressed ||
                HardwareKeyboard.instance.isControlPressed)) ||
        key == LogicalKeyboardKey.keyJ ||
        key == LogicalKeyboardKey.keyL ||
        key == LogicalKeyboardKey.keyI ||
        key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause ||
        key == LogicalKeyboardKey.mediaStop ||
        key == LogicalKeyboardKey.mediaTrackNext ||
        key == LogicalKeyboardKey.mediaTrackPrevious ||
        key == LogicalKeyboardKey.mediaRewind ||
        key == LogicalKeyboardKey.mediaFastForward ||
        key == LogicalKeyboardKey.audioVolumeUp ||
        key == LogicalKeyboardKey.audioVolumeDown ||
        key == LogicalKeyboardKey.audioVolumeMute ||
        key == LogicalKeyboardKey.channelUp ||
        key == LogicalKeyboardKey.channelDown ||
        key == LogicalKeyboardKey.numpadAdd ||
        key == LogicalKeyboardKey.numpadSubtract;
  }

  void _stepPreviewChannel(TvStateProvider tvState, int delta) {
    final channels = tvState.channels;
    if (channels.isEmpty) return;

    final current =
        _previewChannel ??
        tvState.activePlayingChannel ??
        tvState.selectedChannel;
    int idx = current != null
        ? channels.indexWhere((c) => c.id == current.id)
        : -1;
    if (idx < 0) idx = 0;

    final nextIdx = (idx + delta) % channels.length;
    final wrappedIdx = nextIdx < 0 ? nextIdx + channels.length : nextIdx;

    _previewChannelTimer?.cancel();
    setState(() {
      _previewChannel = channels[wrappedIdx];
    });
    _previewChannelTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) {
        setState(() => _previewChannel = null);
      }
    });
  }

  void _confirmPreviewChannel(TvStateProvider tvState) {
    final target = _previewChannel;
    if (target == null) return;
    _previewChannelTimer?.cancel();
    setState(() => _previewChannel = null);
    tvState.playChannel(target);
    _triggerOsd();
  }

  void _adjustVolume(TvStateProvider tvState, double delta) {
    final newVol = (tvState.volume + delta).clamp(0.0, 1.0);
    tvState.setVolume(newVol);
    _triggerOsd();
    TvToast.info(context, 'Volume: ${(newVol * 100).round()}%');
  }

  int? _getDigitFromKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0) {
      return 0;
    }
    if (key == LogicalKeyboardKey.digit1 || key == LogicalKeyboardKey.numpad1) {
      return 1;
    }
    if (key == LogicalKeyboardKey.digit2 || key == LogicalKeyboardKey.numpad2) {
      return 2;
    }
    if (key == LogicalKeyboardKey.digit3 || key == LogicalKeyboardKey.numpad3) {
      return 3;
    }
    if (key == LogicalKeyboardKey.digit4 || key == LogicalKeyboardKey.numpad4) {
      return 4;
    }
    if (key == LogicalKeyboardKey.digit5 || key == LogicalKeyboardKey.numpad5) {
      return 5;
    }
    if (key == LogicalKeyboardKey.digit6 || key == LogicalKeyboardKey.numpad6) {
      return 6;
    }
    if (key == LogicalKeyboardKey.digit7 || key == LogicalKeyboardKey.numpad7) {
      return 7;
    }
    if (key == LogicalKeyboardKey.digit8 || key == LogicalKeyboardKey.numpad8) {
      return 8;
    }
    if (key == LogicalKeyboardKey.digit9 || key == LogicalKeyboardKey.numpad9) {
      return 9;
    }
    return null;
  }

  void _handleNumericInput(int digit, TvStateProvider tvState) {
    _numericChannelBuffer += digit.toString();
    _numericChannelTimer?.cancel();

    TvToast.info(context, 'Channel: $_numericChannelBuffer');

    _numericChannelTimer = Timer(const Duration(milliseconds: 1200), () {
      if (!mounted) return;
      final targetNum = int.tryParse(_numericChannelBuffer);
      _numericChannelBuffer = '';
      if (targetNum != null) {
        final found = tvState.channels.cast<Channel?>().firstWhere(
          (c) => c?.channelNumber == targetNum,
          orElse: () => null,
        );
        if (found != null) {
          tvState.playChannel(found);
          TvToast.info(
            context,
            'Tuned to #${found.channelNumber} ${found.name}',
          );
        } else {
          TvToast.warning(context, 'Channel #$targetNum not found');
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tvState = context.watch<TvStateProvider>();
    final isFloatingPip =
        tvState.isPipMode &&
        (tvState.isEpgOverlayVisible || _showDesktopSettingsOverlay);
    final size = MediaQuery.sizeOf(context);
    final orientation = MediaQuery.orientationOf(context);
    final isTv = AppPlatform.isAndroidTV;
    final isMobile = !isTv && !AppPlatform.isDesktop && size.shortestSide < 600;
    final isMobilePortrait = isMobile && orientation == Orientation.portrait;
    final isTablet =
        !isTv && size.shortestSide >= 600 && size.shortestSide < 900;

    final isPlaylistLocked = tvState.isPlaylistCurrentlyLocked(
      tvState.selectedPlaylist?.id,
    );

    final playerWidget = VideoPlayerWidget(
      key: _playerGlobalKey,
      channel: isPlaylistLocked ? null : tvState.activePlayingChannel,
      isMuted: tvState.isMuted,
      scaleMode: tvState.scaleMode,
      isPlaying: !isPlaylistLocked && tvState.isPlaying,
      onErrorChanged: (hasError) {
        if (mounted && _hasPlayerError != hasError) {
          setState(() {
            _hasPlayerError = hasError;
          });
        }
      },
    );

    // Keep PopScope/Scaffold/Stack mounted across Desktop PiP transitions so
    // playerWidget is never reparented or broken on macOS.

    final currentChannelId = tvState.activePlayingChannel?.id;
    final currentGroupId = tvState.selectedGroup?.id;
    if (!tvState.isSystemPip &&
        currentChannelId != null &&
        currentChannelId != _lastPlayedChannelId) {
      _lastPlayedChannelId = currentChannelId;
      _hasPlayerError = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          if (!tvState.isEpgOverlayVisible) {
            _triggerOsd();
          }
          if (!isMobile) {
            _scrollToActiveChannel(tvState);
          }
        }
      });
    }
    if (!tvState.isSystemPip &&
        currentGroupId != null &&
        currentGroupId != _lastSelectedGroupId) {
      _lastSelectedGroupId = currentGroupId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _scrollToSelectedGroup(tvState);
        }
      });
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleBackNavigation(
          tvState,
          isMobilePortrait: isMobilePortrait,
          isMobile: isMobile,
        );
      },
      child: Focus(
        focusNode: _keyboardFocusNode,
        autofocus: AppPlatform.isAndroidTV,
        canRequestFocus: AppPlatform.isAndroidTV,
        skipTraversal: true,
        descendantsAreFocusable: true,
        child: FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(),
          child: Scaffold(
            backgroundColor: tvState.isSystemPip
                ? Colors.black
                : TvTheme.background,
            body: tvState.isSystemPip
                ? SizedBox.expand(child: playerWidget)
                : (!tvState.isDesktopPip &&
                      isMobile &&
                      (orientation == Orientation.portrait ||
                          tvState.isEpgOverlayVisible))
                ? _buildMobilePortraitBody(context, tvState, playerWidget)
                : _buildWidescreenBody(
                    context,
                    tvState,
                    playerWidget,
                    isFloatingPip,
                    isMobile,
                    isTablet,
                    size,
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobilePortraitBody(
    BuildContext context,
    TvStateProvider tvState,
    Widget playerWidget,
  ) {
    if (tvState.isEpgOverlayVisible) {
      final isMobileFloatingPip =
          tvState.isPipMode && tvState.isEpgOverlayVisible;
      return Stack(
        children: [
          SafeArea(
            bottom: _mobileNavIndex != 1 || isMobileFloatingPip,
            child: Column(
              children: [
                // 1. TOP VIDEO PLAYER (Split view ONLY on Channels tab when not in floating PiP)
                if (_mobileNavIndex == 1 && !isMobileFloatingPip)
                  Container(
                    color: Colors.black,
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: Stack(
                        children: [
                          Positioned.fill(child: playerWidget),
                          if (!_hasPlayerError)
                            VlcMobilePlayerOverlay(
                              tvState: tvState,
                              isFullscreen: false,
                              onToggleFullscreen: () =>
                                  _enterFullscreenLandscape(tvState),
                              onEnterPip: () => _enterInAppPip(tvState),
                            ),
                        ],
                      ),
                    ),
                  ),

                // 2. TAB CONTENT (Full screen for Playlists, Guide, Favorites, DVR)
                Expanded(
                  child: Container(
                    color: TvTheme.background,
                    child: Column(
                      children: [
                        if (_mobileNavIndex == 1 || _mobileNavIndex == 3) ...[
                          _buildTopBar(context, tvState, true),
                          if (_mobileNavIndex == 1)
                            _buildMobileCategoriesRow(context, tvState),
                          const Divider(color: TvTheme.borderSubtle, height: 1),
                        ],
                        Expanded(child: _buildMobileTabBody(context, tvState)),
                        _buildMobileBottomNav(context, tvState),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (isMobileFloatingPip)
            _buildFloatingPipCard(
              context,
              tvState,
              playerWidget,
              true,
              MediaQuery.sizeOf(context),
              bottomOffset: 72.0,
            ),
        ],
      );
    }

    // Fullscreen Mobile Video View
    return Stack(
      children: [
        Positioned.fill(child: playerWidget),
        if (!tvState.showBottomChannelList && !_hasPlayerError)
          VlcMobilePlayerOverlay(
            tvState: tvState,
            isFullscreen: true,
            onToggleFullscreen: () => _exitFullscreenPortrait(tvState),
            onOpenChannels: () => tvState.toggleBottomChannelList(),
            onEnterPip: () => _enterInAppPip(tvState),
          ),
        if (tvState.showBottomChannelList)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: BottomChannelScrollListWidget(
              tvState: tvState,
              onClose: () => tvState.setBottomChannelList(false),
            ),
          ),
      ],
    );
  }

  Widget _buildMobileTabBody(BuildContext context, TvStateProvider tvState) {
    if (_mobileNavIndex == 0) {
      return _buildMobilePlaylistsTab(context, tvState);
    }
    if (_mobileNavIndex == 2) {
      return EpgGridView(tvState: tvState);
    }
    if (_mobileNavIndex == 4) {
      return const SettingsScreen();
    }
    return Column(
      children: [
        Expanded(child: _buildChannelsColumn(context, tvState, isMobile: true)),
        if (tvState.showBottomChannelList)
          BottomChannelScrollListWidget(
            tvState: tvState,
            onClose: () => tvState.setBottomChannelList(false),
          ),
      ],
    );
  }

  Widget _buildMobilePlaylistsTab(
    BuildContext context,
    TvStateProvider tvState,
  ) {
    if (_openedPlaylistInTab != null) {
      final pl = _openedPlaylistInTab!;
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(
                    Icons.arrow_back_rounded,
                    color: Colors.white,
                  ),
                  onPressed: () => setState(() => _openedPlaylistInTab = null),
                ),
                Expanded(
                  child: Text(
                    pl.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ),
                _buildFilterMenuButton(tvState, isMobile: true),
                _buildSortMenuButton(tvState, isMobile: true),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    tvState.isChannelGridView
                        ? Icons.view_list_rounded
                        : Icons.grid_view_rounded,
                    size: 20,
                    color: tvState.isChannelGridView
                        ? TvTheme.primaryAccent
                        : Colors.white70,
                  ),
                  onPressed: () => tvState.toggleChannelGridView(),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    _isMobileSearchOpen
                        ? Icons.search_off_rounded
                        : Icons.search_rounded,
                    size: 20,
                    color: _isMobileSearchOpen
                        ? TvTheme.primaryAccent
                        : Colors.white70,
                  ),
                  onPressed: () {
                    setState(() {
                      _isMobileSearchOpen = !_isMobileSearchOpen;
                      if (!_isMobileSearchOpen) {
                        _searchFocusNode.unfocus();
                        if (_searchController.text.isNotEmpty) {
                          _searchController.clear();
                          tvState.setSearchQuery('');
                        }
                      } else {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) _searchFocusNode.requestFocus();
                        });
                      }
                    });
                  },
                ),
              ],
            ),
          ),
          if (_isMobileSearchOpen || _searchController.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: SizedBox(
                height: 38,
                child: TvAdaptiveTextField(
                  controller: _searchController,
                  focusNode: _searchFocusNode,
                  onTapOutside: AppPlatform.isAndroidTV
                      ? null
                      : (_) => _searchFocusNode.unfocus(),
                  onChanged: (val) => tvState.setSearchQuery(val),
                  decoration: InputDecoration(
                    hintText: 'Search in ${pl.name}...',
                    hintStyle: const TextStyle(
                      fontSize: 13,
                      color: TvTheme.textMuted,
                    ),
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      size: 18,
                      color: TvTheme.textMuted,
                    ),
                    filled: true,
                    fillColor: TvTheme.surfaceElevated,
                    contentPadding: EdgeInsets.zero,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            ),
          _buildMobileCategoriesRow(context, tvState),
          const Divider(color: TvTheme.borderSubtle, height: 1),
          Expanded(
            child: _buildChannelsColumn(
              context,
              tvState,
              isMobile: true,
              playFullscreenOnTap: true,
            ),
          ),
        ],
      );
    }

    // Playlists overview screen
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
          child: Row(
            children: [
              const Icon(
                Icons.playlist_play_rounded,
                color: TvTheme.primary,
                size: 24,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Playlists',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.add_rounded, color: TvTheme.primary),
                tooltip: 'Add / Manage Playlists',
                onPressed: () {
                  PlaylistManagerDialog.show(context);
                },
              ),
            ],
          ),
        ),
        const Divider(color: TvTheme.borderSubtle, height: 1),
        Expanded(
          child: tvState.playlists.isEmpty
              ? Center(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: TvTheme.primary,
                    ),
                    onPressed: () {
                      PlaylistManagerDialog.show(context);
                    },
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('Add Playlist'),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(14),
                  itemCount: tvState.playlists.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final pl = tvState.playlists[index];
                    final isActive = tvState.selectedPlaylist?.id == pl.id;
                    final isLocked = tvState.isPlaylistLocked(pl.id);
                    return TvFocusable(
                      borderRadius: BorderRadius.circular(14),
                      focusBackgroundColor: TvTheme.surfaceFocus,
                      onTap: () async {
                        if (tvState.isPlaylistCurrentlyLocked(pl.id)) {
                          final ok = await ParentalLockService.promptUnlock(
                            context,
                            tvState,
                            title: pl.name,
                          );
                          if (!ok || !mounted) return;
                          tvState.markPlaylistUnlocked(pl.id!);
                        }
                        if (!isActive) {
                          await tvState.switchPlaylist(pl);
                        }
                        if (mounted) {
                          setState(() => _openedPlaylistInTab = pl);
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: isActive
                              ? TvTheme.primary.withValues(alpha: 0.12)
                              : TvTheme.surface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isActive
                                ? TvTheme.primary
                                : TvTheme.borderSubtle,
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                color: TvTheme.primary.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                isLocked
                                    ? Icons.lock_rounded
                                    : Icons.playlist_play_rounded,
                                color: isLocked
                                    ? Colors.amberAccent
                                    : TvTheme.primary,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    pl.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${pl.type.name.toUpperCase()} • ${pl.channelCount} channels',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: TvTheme.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.refresh_rounded,
                                color: TvTheme.primaryAccent,
                                size: 20,
                              ),
                              tooltip: 'Sync Playlist',
                              onPressed: () async {
                                try {
                                  final count = await tvState.refreshPlaylist(
                                    pl,
                                  );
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
                            const Icon(
                              Icons.chevron_right_rounded,
                              color: TvTheme.textMuted,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildMobileBottomNav(BuildContext context, TvStateProvider tvState) {
    return Container(
      decoration: const BoxDecoration(
        color: TvTheme.surface,
        border: Border(top: BorderSide(color: TvTheme.borderSubtle)),
      ),
      child: NavigationBar(
        height: 58,
        backgroundColor: TvTheme.surface,
        indicatorColor: TvTheme.primary.withValues(alpha: 0.22),
        selectedIndex: _mobileNavIndex,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        onDestinationSelected: (idx) {
          setState(() {
            _mobileNavIndex = idx;
            if (idx != 0) _openedPlaylistInTab = null;
          });
          if (idx != 1 &&
              tvState.activePlayingChannel != null &&
              !tvState.isPipMode) {
            _autoPipForNav = true;
            tvState.setPipMode(true);
          } else if (idx == 1 && _autoPipForNav) {
            _autoPipForNav = false;
            tvState.setPipMode(false);
          }
          if (idx == 1) {
            if (tvState.isFavoritesOnly) tvState.toggleFavoritesFilter();
            tvState.setViewMode(TvViewMode.quickOverlay);
          } else if (idx == 2) {
            tvState.setViewMode(TvViewMode.epgGrid);
          } else if (idx == 3) {
            if (!tvState.isFavoritesOnly) tvState.toggleFavoritesFilter();
            tvState.setViewMode(TvViewMode.quickOverlay);
          }
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.playlist_play_outlined, size: 21),
            selectedIcon: Icon(
              Icons.playlist_play_rounded,
              size: 21,
              color: TvTheme.primary,
            ),
            label: 'Playlists',
          ),
          NavigationDestination(
            icon: Icon(Icons.live_tv_outlined, size: 20),
            selectedIcon: Icon(
              Icons.live_tv_rounded,
              size: 20,
              color: TvTheme.primaryAccent,
            ),
            label: 'Player',
          ),
          NavigationDestination(
            icon: Icon(Icons.grid_view_outlined, size: 20),
            selectedIcon: Icon(
              Icons.grid_view_rounded,
              size: 20,
              color: TvTheme.primaryAccent,
            ),
            label: 'Guide',
          ),
          NavigationDestination(
            icon: Icon(Icons.star_outline_rounded, size: 20),
            selectedIcon: Icon(
              Icons.star_rounded,
              size: 20,
              color: Colors.amberAccent,
            ),
            label: 'Favorites',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined, size: 20),
            selectedIcon: Icon(
              Icons.settings_rounded,
              size: 20,
              color: TvTheme.primaryAccent,
            ),
            label: 'Settings',
          ),
        ],
      ),
    );
  }

  Widget _buildWidescreenBody(
    BuildContext context,
    TvStateProvider tvState,
    Widget playerWidget,
    bool isFloatingPip,
    bool isMobile,
    bool isTablet,
    Size size,
  ) {
    return MouseRegion(
      onHover: (_) {
        if (!tvState.isEpgOverlayVisible && !_hasPlayerError) {
          _triggerOsd();
        }
      },
      child: Stack(
        children: [
          // 1. FULL BACKGROUND VIDEO PLAYER (when not in floating PiP mode)
          if (!isFloatingPip) Positioned.fill(child: playerWidget),
          // 1.1 TRANSPARENT GESTURE DETECTOR ON TOP OF VIDEO (Desktop / TV / Tablet)
          if (!tvState.isDesktopPip &&
              !isMobile &&
              !isFloatingPip &&
              !tvState.isEpgOverlayVisible &&
              !_hasPlayerError)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () {
                  if (!tvState.isPlaying &&
                      tvState.activePlayingChannel != null) {
                    tvState.playOrPause();
                    _triggerOsd();
                    return;
                  }
                  if (_showOsdInFullscreen) {
                    _osdHideTimer?.cancel();
                    setState(() => _showOsdInFullscreen = false);
                  } else {
                    _triggerOsd();
                  }
                },
                onDoubleTap: () => _toggleFullscreenOrientation(tvState),
              ),
            ),

          // 1.2 VLC-STYLE MOBILE FULLSCREEN OVERLAY (Phone Landscape)
          if (isMobile &&
              !isFloatingPip &&
              !tvState.isEpgOverlayVisible &&
              !tvState.showBottomChannelList &&
              !_hasPlayerError)
            VlcMobilePlayerOverlay(
              tvState: tvState,
              isFullscreen: true,
              onToggleFullscreen: () => _exitFullscreenPortrait(tvState),
              onOpenChannels: () => tvState.toggleBottomChannelList(),
              onEnterPip: () => _enterInAppPip(tvState),
            ),

          // 2. OVERLAY HUD & TV GUIDE
          if (!tvState.isDesktopPip && tvState.isEpgOverlayVisible) ...[
            Positioned.fill(
              child: isFloatingPip
                  ? Container(color: const Color(0xFF0C0E14))
                  : Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.88),
                            Colors.black.withValues(alpha: 0.72),
                            Colors.black.withValues(alpha: 0.92),
                          ],
                        ),
                      ),
                    ),
            ),

            // Main Application Layout
            if (AppPlatform.isAndroidTV)
              TvAndroidHomeView(
                tvState: tvState,
                searchController: _searchController,
                searchFocusNode: _searchFocusNode,
                onEnterFullscreen: () => _enterFullscreenLandscape(tvState),
              )
            else
              SafeArea(
                child: Column(
                  children: [
                    // TOP BAR (Responsive for Mobile and Desktop)
                    _buildTopBar(context, tvState, isMobile),

                    const Divider(color: TvTheme.borderSubtle, height: 1),

                    // VIEW MODE: QUICK OVERLAY vs FULL EPG GRID vs BOTTOM SCROLL LIST
                    Expanded(
                      child: tvState.viewMode == TvViewMode.epgGrid
                          ? EpgGridView(tvState: tvState)
                          : tvState.viewMode == TvViewMode.bottomScrollList
                          ? Column(
                              children: [
                                const Spacer(),
                                BottomChannelScrollListWidget(
                                  tvState: tvState,
                                  isStandalone: true,
                                ),
                              ],
                            )
                          : (isTablet || isMobile)
                          ? Column(
                              children: [
                                // Mobile / Tablet Category Chips Row
                                _buildMobileCategoriesRow(context, tvState),

                                const Divider(
                                  color: TvTheme.borderSubtle,
                                  height: 1,
                                ),

                                Expanded(
                                  child: isMobile
                                      ? _buildChannelsColumn(
                                          context,
                                          tvState,
                                          isMobile: true,
                                        )
                                      : LayoutBuilder(
                                          builder: (context, constraints) {
                                            final minW = 200.0;
                                            final maxW =
                                                (constraints.maxWidth - 260.0)
                                                    .clamp(
                                                      260.0,
                                                      constraints.maxWidth *
                                                          0.65,
                                                    );
                                            final channelsWidth =
                                                (_channelsPaneWidth ?? 330.0)
                                                    .clamp(minW, maxW);
                                            return Row(
                                              children: [
                                                _buildChannelsColumn(
                                                  context,
                                                  tvState,
                                                  width: channelsWidth,
                                                  isMobile: false,
                                                ),
                                                _buildChannelsResizeHandle(
                                                  channelsWidth,
                                                  minW: minW,
                                                  maxW: maxW,
                                                ),
                                                Expanded(
                                                  child: EpgDetailPanel(
                                                    channel:
                                                        tvState
                                                            .isSelectedPlaylistLocked
                                                        ? null
                                                        : tvState
                                                              .selectedChannel,
                                                    currentProgram:
                                                        tvState
                                                            .isSelectedPlaylistLocked
                                                        ? null
                                                        : tvState
                                                              .currentProgram,
                                                    upcomingPrograms:
                                                        tvState
                                                            .isSelectedPlaylistLocked
                                                        ? const []
                                                        : tvState
                                                              .upcomingPrograms,
                                                    onToggleFavorite: () {
                                                      if (tvState
                                                              .selectedChannel !=
                                                          null) {
                                                        tvState.toggleFavorite(
                                                          tvState
                                                              .selectedChannel!,
                                                        );
                                                      }
                                                    },
                                                    onToggleFullscreen: () =>
                                                        _enterFullscreenLandscape(
                                                          tvState,
                                                        ),
                                                  ),
                                                ),
                                              ],
                                            );
                                          },
                                        ),
                                ),
                              ],
                            )
                          : Row(
                              children: [
                                // Col 1: Groups / Categories
                                _buildGroupsColumn(
                                  context,
                                  tvState,
                                  width: AppPlatform.isAndroidTV ? 185 : 210,
                                ),

                                const VerticalDivider(
                                  color: TvTheme.borderSubtle,
                                  width: 1,
                                ),

                                // Col 2: Resizable Channel List / Grid
                                ...() {
                                  final minW = 220.0;
                                  final maxW = (size.width - 420.0).clamp(
                                    300.0,
                                    size.width * 0.65,
                                  );
                                  final channelsWidth =
                                      (_channelsPaneWidth ??
                                              (AppPlatform.isAndroidTV
                                                  ? 290.0
                                                  : 360.0))
                                          .clamp(minW, maxW);
                                  return [
                                    _buildChannelsColumn(
                                      context,
                                      tvState,
                                      width: channelsWidth,
                                      isMobile: false,
                                    ),
                                    _buildChannelsResizeHandle(
                                      channelsWidth,
                                      minW: minW,
                                      maxW: maxW,
                                    ),
                                  ];
                                }(),

                                // Col 3: EPG Details & Schedule
                                Expanded(
                                  child: EpgDetailPanel(
                                    channel: tvState.isSelectedPlaylistLocked
                                        ? null
                                        : tvState.selectedChannel,
                                    currentProgram:
                                        tvState.isSelectedPlaylistLocked
                                        ? null
                                        : tvState.currentProgram,
                                    upcomingPrograms:
                                        tvState.isSelectedPlaylistLocked
                                        ? const []
                                        : tvState.upcomingPrograms,
                                    onToggleFavorite: () {
                                      if (tvState.selectedChannel != null) {
                                        tvState.toggleFavorite(
                                          tvState.selectedChannel!,
                                        );
                                      }
                                    },
                                    onToggleFullscreen: () =>
                                        _enterFullscreenLandscape(tvState),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
          ],

          // 2.5 INLINE APP SETTINGS OVERLAY (keeps player mounted & PiP floating on top)
          if (!tvState.isDesktopPip && _showDesktopSettingsOverlay)
            Positioned.fill(
              child: SettingsScreen(
                onClose: () {
                  setState(() => _showDesktopSettingsOverlay = false);
                  if (_autoPipForNav) {
                    _autoPipForNav = false;
                    tvState.setPipMode(false);
                  }
                },
              ),
            ),

          // 3. FLOATING PiP WINDOW (when browsing guide or settings in PiP mode)
          if (!tvState.isDesktopPip && isFloatingPip)
            _buildFloatingPipCard(
              context,
              tvState,
              playerWidget,
              isMobile,
              size,
            ),

          // 4. BOTTOM CHANNEL SCROLL LIST OVERLAY
          if (!tvState.isDesktopPip && tvState.showBottomChannelList)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: BottomChannelScrollListWidget(
                tvState: tvState,
                onClose: () => tvState.setBottomChannelList(false),
              ),
            ),

          // 5. ON-SCREEN DISPLAY (OSD) IN FULLSCREEN MODE (Desktop / TV / Tablet)
          // On Android TV, keep PlayerControlsOsd mounted inside AnimatedOpacity +
          // IgnorePointer + FocusScope so FocusNodes are never destroyed when hidden.
          if (AppPlatform.isAndroidTV &&
              !tvState.isEpgOverlayVisible &&
              !tvState.showBottomChannelList &&
              !_hasPlayerError)
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: _showOsdInFullscreen ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 180),
                child: IgnorePointer(
                  ignoring: !_showOsdInFullscreen,
                  child: FocusScope(
                    canRequestFocus: _showOsdInFullscreen,
                    child: PlayerControlsOsd(
                      channel: tvState.activePlayingChannel,
                      currentProgram: tvState.currentProgram,
                      tvState: tvState,
                      primaryPlayPauseFocusNode: _primaryPlayPauseFocusNode,
                      onUserInteraction: () => _triggerOsd(),
                      onOpenGuide: () => _exitFullscreenPortrait(tvState),
                    ),
                  ),
                ),
              ),
            )
          else if (!tvState.isDesktopPip &&
              !AppPlatform.isAndroidTV &&
              !isMobile &&
              !tvState.isEpgOverlayVisible &&
              _showOsdInFullscreen &&
              !tvState.showBottomChannelList &&
              !_hasPlayerError)
            Positioned.fill(
              child: PlayerControlsOsd(
                channel: tvState.activePlayingChannel,
                currentProgram: tvState.currentProgram,
                tvState: tvState,
                onOpenGuide: () => _exitFullscreenPortrait(tvState),
              ),
            ),

          // 5.1 SUBTLE VOD PROGRESS LINE WHEN OSD IS HIDDEN
          if (!tvState.isDesktopPip &&
              !isMobile &&
              !tvState.isEpgOverlayVisible &&
              !_showOsdInFullscreen &&
              !tvState.showBottomChannelList &&
              !_hasPlayerError &&
              tvState.isVodStream)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 3,
              child: LinearProgressIndicator(
                value: tvState.playbackProgressFraction,
                backgroundColor: Colors.black.withValues(alpha: 0.4),
                valueColor: const AlwaysStoppedAnimation<Color>(
                  TvTheme.primaryAccent,
                ),
              ),
            ),

          // 5.2 D-PAD UP/DOWN CHANNEL PREVIEW BANNER (Press OK to switch)
          if (!tvState.isDesktopPip &&
              !isMobile &&
              !tvState.isEpgOverlayVisible &&
              !_showOsdInFullscreen &&
              !tvState.showBottomChannelList &&
              !_hasPlayerError &&
              _previewChannel != null)
            Positioned(
              left: 32,
              right: 32,
              bottom: 28,
              child: _buildChannelPreviewBanner(
                context,
                tvState,
                _previewChannel!,
              ),
            ),

          // 6. DESKTOP PiP OVERLAY CHROME (video stays unmoved at Stack index 0)
          if (tvState.isDesktopPip)
            const Positioned.fill(child: DesktopPipView()),

          // 6. MINIMAL QUICK GUIDE & CHANNELS BUTTON WHEN IN FULLSCREEN
          // if (!tvState.isEpgOverlayVisible &&
          //     !_showOsdInFullscreen &&
          //     !tvState.showBottomChannelList)
          //   Positioned(
          //     top: isMobile ? 12 : 24,
          //     left: isMobile ? 12 : 24,
          //     child: SafeArea(
          //       child: Row(
          //         mainAxisSize: MainAxisSize.min,
          //         children: [
          //           InkWell(
          //             onTap: () {
          //               _exitFullscreenPortrait(tvState);
          //             },
          //             child: Container(
          //               padding: EdgeInsets.symmetric(
          //                 horizontal: isMobile ? 10 : 14,
          //                 vertical: isMobile ? 6 : 8,
          //               ),
          //               decoration: BoxDecoration(
          //                 color: Colors.black.withValues(alpha: 0.2),
          //                 borderRadius: BorderRadius.circular(20),
          //                 border: Border.all(color: Colors.white24, width: 1),
          //               ),
          //               child: Row(
          //                 mainAxisSize: MainAxisSize.min,
          //                 children: [
          //                   Icon(
          //                     isMobile
          //                         ? Icons.arrow_back_rounded
          //                         : Icons.menu_rounded,
          //                     size: 18,
          //                     color: Colors.white,
          //                   ),
          //                 ],
          //               ),
          //             ),
          //           ),
          //           const SizedBox(width: 8),
          //           InkWell(
          //             onTap: () => tvState.toggleBottomChannelList(),
          //             child: Container(
          //               padding: EdgeInsets.symmetric(
          //                 horizontal: isMobile ? 10 : 14,
          //                 vertical: isMobile ? 6 : 8,
          //               ),
          //               decoration: BoxDecoration(
          //                 color: Colors.black.withValues(alpha: 0.2),
          //                 borderRadius: BorderRadius.circular(20),
          //                 border: Border.all(
          //                   color: tvState.showBottomChannelList
          //                       ? TvTheme.primaryAccent
          //                       : Colors.white24,
          //                   width: 1,
          //                 ),
          //               ),
          //               child: Row(
          //                 mainAxisSize: MainAxisSize.min,
          //                 children: [
          //                   Icon(
          //                     Icons.view_carousel_rounded,
          //                     size: 18,
          //                     color: tvState.showBottomChannelList
          //                         ? TvTheme.primaryAccent
          //                         : Colors.white,
          //                   ),
          //                 ],
          //               ),
          //             ),
          //           ),
          //           InkWell(
          //             onTap: () => {},
          //             child: Container(
          //               padding: EdgeInsets.symmetric(
          //                 horizontal: isMobile ? 10 : 14,
          //                 vertical: isMobile ? 6 : 8,
          //               ),
          //               decoration: BoxDecoration(
          //                 color: Colors.black.withValues(alpha: 0.2),
          //                 borderRadius: BorderRadius.circular(20),
          //                 border: Border.all(
          //                   color: tvState.showBottomChannelList
          //                       ? TvTheme.primaryAccent
          //                       : Colors.white24,
          //                   width: 1,
          //                 ),
          //               ),
          //               child: Icon(Icons.aspect_ratio_outlined, size: 18),
          //             ),
          //           ),
          //         ],
          //       ),
          //     ),
          //   ),
        ],
      ),
    );
  }

  Widget _buildChannelPreviewBanner(
    BuildContext context,
    TvStateProvider tvState,
    Channel preview,
  ) {
    final liveProgram = tvState.getLiveProgramForChannel(preview);
    final isCurrentlyPlaying = tvState.activePlayingChannel?.id == preview.id;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => _confirmPreviewChannel(tvState),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              decoration: BoxDecoration(
                color: const Color(0xEE12151F),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: TvTheme.primaryAccent, width: 1.8),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.75),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    width: 50,
                    height: 50,
                    decoration: BoxDecoration(
                      color: TvTheme.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: TvTheme.borderSubtle),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: preview.logoUrl != null
                        ? CachedLogoImage(
                            url: preview.logoUrl!,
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
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: TvTheme.primary,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                '#${preview.channelNumber}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                preview.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          liveProgram != null
                              ? 'Now: ${liveProgram.title}'
                              : (preview.groupName ??
                                    (preview.isVod ? 'VOD' : 'Live TV')),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: TvTheme.textMuted,
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: isCurrentlyPlaying
                          ? TvTheme.surfaceElevated
                          : TvTheme.primary,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isCurrentlyPlaying
                              ? Icons.check_circle_rounded
                              : Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: 16,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          isCurrentlyPlaying ? 'Playing' : 'Press OK',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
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
      ),
    );
  }

  void _enterInAppPip(TvStateProvider tvState) {
    if (!tvState.isEpgOverlayVisible) {
      _exitFullscreenPortrait(tvState);
    }
    tvState.enterInAppPip();
  }

  Widget _buildFloatingPipCard(
    BuildContext context,
    TvStateProvider tvState,
    Widget playerWidget,
    bool isMobile,
    Size size, {
    double? bottomOffset,
  }) {
    return SmoothPipOverlay(
      tvState: tvState,
      playerWidget: playerWidget,
      isMobile: isMobile,
      viewportSize: size,
      bottomOffset: bottomOffset ?? (isMobile ? 16.0 : 24.0),
      onExpand: () {
        _autoPipForNav = false;
        if (_showDesktopSettingsOverlay) {
          setState(() => _showDesktopSettingsOverlay = false);
        }
        tvState.setPipMode(false);
        _enterFullscreenLandscape(tvState);
      },
      onClose: () {
        _autoPipForNav = false;
        tvState.setPipMode(false);
      },
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    TvStateProvider tvState,
    bool isMobile,
  ) {
    if (!AppPlatform.isAndroidTV &&
        (isMobile || MediaQuery.sizeOf(context).width < 950)) {
      return _buildMobileTopBar(context, tvState);
    }
    return _buildDesktopTopBar(context, tvState);
  }

  Widget _buildMobileTopBar(BuildContext context, TvStateProvider tvState) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              // Active Playlist display / quick tap
              Expanded(
                child: TvFocusable(
                  borderRadius: BorderRadius.circular(8),
                  focusBackgroundColor: TvTheme.surfaceFocus,
                  onTap: () {
                    PlaylistManagerDialog.show(context);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: TvTheme.surfaceElevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: TvTheme.borderSubtle),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (tvState.isEpgSyncing)
                          const Padding(
                            padding: EdgeInsets.only(right: 4),
                            child: SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: TvTheme.primaryAccent,
                              ),
                            ),
                          )
                        else
                          const Icon(
                            Icons.playlist_play_rounded,
                            size: 16,
                            color: TvTheme.primaryAccent,
                          ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            tvState.selectedPlaylist?.name ?? 'Playlists',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        const Icon(
                          Icons.arrow_drop_down_rounded,
                          size: 16,
                          color: TvTheme.textMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 6),

              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // ignore logo
                  // Container(
                  //   padding: const EdgeInsets.all(5),
                  //   decoration: BoxDecoration(
                  //     color: TvTheme.primary,
                  //     borderRadius: BorderRadius.circular(8),
                  //   ),
                  //   child: const Icon(
                  //     Icons.live_tv_rounded,
                  //     color: Colors.white,
                  //     size: 18,
                  //   ),
                  // ),
                  // const SizedBox(width: 2),
                  // Search Toggle Icon
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    icon: Icon(
                      _isMobileSearchOpen
                          ? Icons.search_off_rounded
                          : Icons.search_rounded,
                      size: 20,
                      color:
                          _isMobileSearchOpen ||
                              _searchController.text.isNotEmpty
                          ? TvTheme.primaryAccent
                          : Colors.white70,
                    ),
                    tooltip: 'Search',
                    onPressed: () {
                      setState(() {
                        _isMobileSearchOpen = !_isMobileSearchOpen;
                        if (!_isMobileSearchOpen) {
                          _searchFocusNode.unfocus();
                          if (_searchController.text.isNotEmpty) {
                            _searchController.clear();
                            tvState.setSearchQuery('');
                          }
                        } else {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) _searchFocusNode.requestFocus();
                          });
                        }
                      });
                    },
                  ),

                  // Multi-parameter Filter Sheet
                  _buildFilterMenuButton(tvState, isMobile: true),

                  // Sort Channels Menu
                  _buildSortMenuButton(tvState, isMobile: true),

                  // Grid / List View Toggle
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    icon: Icon(
                      tvState.isChannelGridView
                          ? Icons.view_list_rounded
                          : Icons.grid_view_rounded,
                      size: 20,
                      color: tvState.isChannelGridView
                          ? TvTheme.primaryAccent
                          : Colors.white70,
                    ),
                    tooltip: tvState.isChannelGridView
                        ? 'Switch to List View'
                        : 'Switch to Grid View',
                    onPressed: () => tvState.toggleChannelGridView(),
                  ),

                  // Settings Screen
                  // IconButton(
                  //   padding: EdgeInsets.zero,
                  //   constraints: const BoxConstraints(
                  //     minWidth: 36,
                  //     minHeight: 36,
                  //   ),
                  //   icon: const Icon(
                  //     Icons.settings_outlined,
                  //     size: 20,
                  //     color: Colors.white70,
                  //   ),
                  //   tooltip: 'Settings',
                  //   onPressed: () {
                  //     Navigator.of(context).push(
                  //       MaterialPageRoute(
                  //         builder: (_) => const SettingsScreen(),
                  //       ),
                  //     );
                  //   },
                  // ),

                  // Fullscreen Video Toggle
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    icon: const Icon(
                      Icons.fullscreen_rounded,
                      size: 22,
                      color: Colors.white,
                    ),
                    tooltip: 'Fullscreen Video',
                    onPressed: () => _enterFullscreenLandscape(tvState),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Collapsible Mobile Search Field
        if (_isMobileSearchOpen || _searchController.text.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: SizedBox(
              height: 38,
              child: TvAdaptiveTextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                textInputAction: TextInputAction.search,
                onTapOutside: AppPlatform.isAndroidTV
                    ? null
                    : (_) => _searchFocusNode.unfocus(),
                onChanged: (val) => tvState.setSearchQuery(val),
                decoration: InputDecoration(
                  hintText: 'Search title, year, quality, language...',
                  hintStyle: const TextStyle(
                    fontSize: 13,
                    color: TvTheme.textMuted,
                  ),
                  prefixIcon: const Icon(
                    Icons.search_rounded,
                    size: 18,
                    color: TvTheme.textMuted,
                  ),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () {
                      _searchController.clear();
                      tvState.setSearchQuery('');
                      setState(() => _isMobileSearchOpen = false);
                    },
                  ),
                  filled: true,
                  fillColor: TvTheme.surfaceElevated,
                  contentPadding: EdgeInsets.zero,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCompactTopBarAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color iconColor = Colors.white,
    bool isActive = false,
    Color? activeColor,
  }) {
    final highlight = activeColor ?? TvTheme.primaryAccent;
    return TvFocusable(
      tooltip: tooltip,
      borderRadius: BorderRadius.circular(8),
      focusBackgroundColor: TvTheme.surfaceFocus,
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: isActive
              ? highlight.withValues(alpha: 0.22)
              : TvTheme.surfaceElevated.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isActive ? highlight : TvTheme.borderSubtle,
          ),
        ),
        child: Icon(icon, size: 18, color: isActive ? highlight : iconColor),
      ),
    );
  }

  Widget _buildDesktopTopBar(BuildContext context, TvStateProvider tvState) {
    final isEpgGrid = tvState.viewMode == TvViewMode.epgGrid;
    return Container(
      color: Colors.transparent,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: [
          // Compact Brand Logo & Title
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: TvTheme.primary,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: const Icon(
                  Icons.live_tv_rounded,
                  color: Colors.white,
                  size: 18,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'TiviPlayer',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.3,
                ),
              ),
            ],
          ),

          const SizedBox(width: 14),

          // Compact Search Bar
          Expanded(
            child: SizedBox(
              height: 34,
              child: TvAdaptiveTextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                textInputAction: TextInputAction.search,
                onTapOutside: AppPlatform.isAndroidTV
                    ? null
                    : (_) => _searchFocusNode.unfocus(),
                onChanged: (val) => tvState.setSearchQuery(val),
                style: const TextStyle(fontSize: 12.5, color: Colors.white),
                borderRadius: 18,
                decoration: InputDecoration(
                  hintText: 'Search channels or genres...',
                  hintStyle: const TextStyle(
                    fontSize: 12,
                    color: TvTheme.textMuted,
                  ),
                  prefixIcon: const Icon(
                    Icons.search_rounded,
                    size: 16,
                    color: TvTheme.textMuted,
                  ),
                  prefixIconConstraints: const BoxConstraints(
                    minWidth: 34,
                    minHeight: 34,
                  ),
                  suffixIcon: _searchController.text.isNotEmpty
                      ? IconButton(
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 30,
                            minHeight: 30,
                          ),
                          icon: const Icon(Icons.clear_rounded, size: 16),
                          onPressed: () {
                            _searchController.clear();
                            tvState.setSearchQuery('');
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: TvTheme.surfaceElevated.withValues(alpha: 0.8),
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
          ),

          const SizedBox(width: 10),

          // Compact Mode Selector: List View vs EPG Grid
          Container(
            height: 34,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: TvTheme.surfaceElevated.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: TvTheme.borderSubtle),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TvFocusable(
                  tooltip: 'List View',
                  borderRadius: BorderRadius.circular(7),
                  focusBackgroundColor: TvTheme.surfaceFocus,
                  onTap: () => tvState.setViewMode(TvViewMode.quickOverlay),
                  child: Container(
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      color: !isEpgGrid ? TvTheme.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.view_list_rounded,
                          size: 16,
                          color: !isEpgGrid ? Colors.white : TvTheme.textMuted,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'List',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: !isEpgGrid
                                ? FontWeight.bold
                                : FontWeight.w500,
                            color: !isEpgGrid
                                ? Colors.white
                                : TvTheme.textBright,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                TvFocusable(
                  tooltip: 'EPG Guide Grid',
                  borderRadius: BorderRadius.circular(7),
                  focusBackgroundColor: TvTheme.surfaceFocus,
                  onTap: () => tvState.setViewMode(TvViewMode.epgGrid),
                  child: Container(
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      color: isEpgGrid ? TvTheme.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.calendar_view_day_rounded,
                          size: 15,
                          color: isEpgGrid ? Colors.white : TvTheme.textMuted,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'EPG',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: isEpgGrid
                                ? FontWeight.bold
                                : FontWeight.w500,
                            color: isEpgGrid
                                ? Colors.white
                                : TvTheme.textBright,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(width: 6),

          // Compact Channel List / Grid View Toggle
          _buildCompactTopBarAction(
            icon: tvState.isChannelGridView
                ? Icons.view_list_rounded
                : Icons.grid_view_rounded,
            tooltip: tvState.isChannelGridView
                ? 'Switch Channels to List View'
                : 'Switch Channels to Grid View',
            isActive: tvState.isChannelGridView,
            onTap: () => tvState.toggleChannelGridView(),
          ),

          const SizedBox(width: 6),

          // Compact Filter Button
          _buildFilterMenuButton(tvState, isMobile: true),

          const SizedBox(width: 4),

          // Compact Sort Menu Button
          _buildSortMenuButton(tvState, isMobile: true),

          const SizedBox(width: 6),

          // Compact Favorites Toggle
          _buildCompactTopBarAction(
            icon: tvState.isFavoritesOnly
                ? Icons.star_rounded
                : Icons.star_outline_rounded,
            tooltip: 'Favorites (B)',
            isActive: tvState.isFavoritesOnly,
            activeColor: TvTheme.accentGold,
            iconColor: Colors.white70,
            onTap: () => tvState.toggleFavoritesFilter(),
          ),

          const SizedBox(width: 6),

          // Compact Active Playlist Switcher Pill
          TvFocusable(
            tooltip: 'Manage / Switch Playlists',
            borderRadius: BorderRadius.circular(8),
            focusBackgroundColor: TvTheme.surfaceFocus,
            onTap: () => PlaylistManagerDialog.show(context),
            child: Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              decoration: BoxDecoration(
                color: TvTheme.surfaceElevated.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: TvTheme.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (tvState.isEpgSyncing)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: TvTheme.primaryAccent,
                      ),
                    )
                  else
                    const Icon(
                      Icons.playlist_play_rounded,
                      size: 17,
                      color: TvTheme.primaryAccent,
                    ),
                  const SizedBox(width: 5),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 120),
                    child: Text(
                      tvState.selectedPlaylist?.name ?? 'Playlists',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  const Icon(
                    Icons.expand_more_rounded,
                    size: 15,
                    color: TvTheme.textMuted,
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(width: 6),

          // Compact Recordings (DVR) Button
          _buildCompactTopBarAction(
            icon: Icons.fiber_smart_record_rounded,
            tooltip: 'Recordings (R)',
            iconColor: Colors.redAccent,
            onTap: () {
              showDialog(
                context: context,
                builder: (_) => const RecordingsScreen(),
              );
            },
          ),

          const SizedBox(width: 6),

          // Compact Picture-in-Picture Toggle
          if (tvState.pipEnabled) ...[
            _buildCompactTopBarAction(
              icon: tvState.isPipMode
                  ? Icons.picture_in_picture_alt_rounded
                  : Icons.picture_in_picture_rounded,
              tooltip: 'Picture-in-Picture (P)',
              isActive: tvState.isPipMode,
              onTap: () => tvState.enterSystemPip(context: context),
            ),
            const SizedBox(width: 6),
          ],

          // Compact Stream & Video Settings
          _buildCompactTopBarAction(
            icon: Icons.tune_rounded,
            tooltip: 'Stream Settings (O)',
            onTap: () {
              showDialog(
                context: context,
                builder: (_) => const StreamSettingsDialog(initialTabIndex: 0),
              );
            },
          ),

          const SizedBox(width: 6),

          // Compact App Settings
          _buildCompactTopBarAction(
            icon: Icons.settings_outlined,
            tooltip: 'App Settings',
            onTap: () {
              setState(() => _showDesktopSettingsOverlay = true);
              if (tvState.activePlayingChannel != null && !tvState.isPipMode) {
                _autoPipForNav = true;
                tvState.setPipMode(true);
              }
            },
          ),

          const SizedBox(width: 6),

          // Compact Player / Video Fullscreen Toggle
          _buildCompactTopBarAction(
            icon: Icons.fullscreen_rounded,
            tooltip: 'Video Fullscreen (T)',
            onTap: () => _toggleFullscreenOrientation(tvState),
          ),
        ],
      ),
    );
  }

  Widget _buildContentTypeFilterBar(
    TvStateProvider tvState, {
    EdgeInsetsGeometry padding = const EdgeInsets.fromLTRB(12, 10, 12, 4),
  }) {
    const options = <(TvContentFilter, String)>[
      (TvContentFilter.all, 'All'),
      (TvContentFilter.live, 'Live TV'),
      (TvContentFilter.movies, 'Movies'),
      (TvContentFilter.series, 'Series'),
    ];
    return Padding(
      padding: padding,
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: options.map((opt) {
          final isSelected = tvState.contentFilter == opt.$1;
          return TvFocusable(
            borderRadius: BorderRadius.circular(14),
            focusBackgroundColor: TvTheme.surfaceFocus,
            onTap: () => tvState.setContentFilter(opt.$1),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: isSelected
                    ? TvTheme.primary
                    : Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isSelected
                      ? TvTheme.primaryAccent
                      : TvTheme.borderSubtle,
                ),
              ),
              child: Text(
                opt.$2,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  color: isSelected ? Colors.white : Colors.white70,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildGroupsColumn(
    BuildContext context,
    TvStateProvider tvState, {
    double width = 210,
  }) {
    if (tvState.isSelectedPlaylistLocked) {
      return SizedBox(width: width);
    }
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildContentTypeFilterBar(tvState),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: Text(
              'CATEGORIES',
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.2,
                color: TvTheme.textMuted,
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _groupsScrollController,
              itemCount: tvState.groups.length,
              itemBuilder: (context, index) {
                final group = tvState.groups[index];
                final isSelected =
                    !tvState.isFavoritesOnly &&
                    tvState.selectedGroup?.id == group.id;

                return TvFocusable(
                  margin: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  borderRadius: BorderRadius.circular(8),
                  focusBackgroundColor: TvTheme.surfaceFocus,
                  onTap: () => tvState.selectGroup(group),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? TvTheme.primary.withValues(alpha: 0.22)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.folder_rounded,
                          size: 17,
                          color: isSelected
                              ? TvTheme.primaryAccent
                              : TvTheme.textMuted,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            group.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: isSelected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              color: isSelected
                                  ? TvTheme.textBright
                                  : Colors.white70,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: TvTheme.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${group.channelCount}',
                            style: const TextStyle(
                              fontSize: 10,
                              color: TvTheme.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileCategoriesRow(
    BuildContext context,
    TvStateProvider tvState,
  ) {
    if (tvState.isSelectedPlaylistLocked) {
      return const SizedBox.shrink();
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          color: Colors.black.withValues(alpha: 0.25),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: _buildContentTypeFilterBar(
              tvState,
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
            ),
          ),
        ),
        if (tvState.groups.isNotEmpty)
          Container(
            height: 44,
            color: Colors.black.withValues(alpha: 0.25),
            child: ListView.separated(
              controller: _mobileCategoriesScrollController,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              itemCount: tvState.groups.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final group = tvState.groups[index];
                final isSelected =
                    !tvState.isFavoritesOnly &&
                    tvState.selectedGroup?.id == group.id;

                return TvFocusable(
                  borderRadius: BorderRadius.circular(16),
                  focusBackgroundColor: TvTheme.surfaceFocus,
                  onTap: () => tvState.selectGroup(group),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected ? TvTheme.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isSelected
                            ? TvTheme.primaryAccent
                            : TvTheme.borderSubtle,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          group.name,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: isSelected
                                ? FontWeight.bold
                                : FontWeight.w500,
                            color: isSelected
                                ? Colors.white
                                : TvTheme.textBright,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected ? Colors.white24 : Colors.black26,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '${group.channelCount}',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: isSelected
                                  ? Colors.white
                                  : TvTheme.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  void _showChannelEpgSheet(
    BuildContext context,
    Channel channel,
    TvStateProvider tvState,
  ) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        height: MediaQuery.sizeOf(context).height * 0.78,
        decoration: BoxDecoration(
          color: TvTheme.surfaceElevated,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          border: Border.all(color: TvTheme.borderSubtle),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.8),
              blurRadius: 24,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 10, bottom: 6),
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Expanded(
              child: EpgDetailPanel(
                channel: channel,
                currentProgram: tvState.selectedChannel?.id == channel.id
                    ? tvState.currentProgram
                    : null,
                upcomingPrograms: tvState.selectedChannel?.id == channel.id
                    ? tvState.upcomingPrograms
                    : const [],
                onToggleFavorite: () => tvState.toggleFavorite(channel),
                onToggleFullscreen: () {
                  Navigator.of(ctx).pop();
                  tvState.playChannel(channel);
                  _enterFullscreenLandscape(tvState);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChannelsResizeHandle(
    double channelsWidth, {
    required double minW,
    required double maxW,
  }) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) =>
            setState(() => _isResizingChannelsPane = true),
        onHorizontalDragUpdate: (details) {
          setState(() {
            _channelsPaneWidth = (channelsWidth + details.delta.dx).clamp(
              minW,
              maxW,
            );
          });
        },
        onHorizontalDragEnd: (_) =>
            setState(() => _isResizingChannelsPane = false),
        onDoubleTap: () => setState(() => _channelsPaneWidth = null),
        child: Container(
          width: 10,
          color: Colors.transparent,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: _isResizingChannelsPane ? 2 : 1,
                color: _isResizingChannelsPane
                    ? TvTheme.primaryAccent
                    : TvTheme.borderSubtle,
              ),
              Container(
                width: 4,
                height: 32,
                decoration: BoxDecoration(
                  color: _isResizingChannelsPane
                      ? TvTheme.primaryAccent
                      : Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChannelsColumn(
    BuildContext context,
    TvStateProvider tvState, {
    double? width,
    bool isMobile = false,
    bool playFullscreenOnTap = false,
  }) {
    Widget content;
    if (tvState.selectedPlaylist != null &&
        tvState.isPlaylistCurrentlyLocked(tvState.selectedPlaylist!.id)) {
      final pl = tvState.selectedPlaylist!;
      content = Center(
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
                '"${pl.name}" is Locked',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Authenticate with biometrics or your Parental PIN to view channels.',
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
                    tvState,
                    title: pl.name,
                  );
                  if (ok) {
                    tvState.markPlaylistUnlocked(pl.id!);
                  }
                },
                icon: const Icon(Icons.lock_open_rounded, size: 18),
                label: const Text('Unlock Playlist'),
              ),
            ],
          ),
        ),
      );
    } else if (tvState.isLoading) {
      content = const Center(
        child: CircularProgressIndicator(color: TvTheme.primary),
      );
    } else if (tvState.channels.isEmpty) {
      content = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.search_off_rounded,
              size: 48,
              color: TvTheme.textMuted,
            ),
            const SizedBox(height: 12),
            Text(
              'No channels found',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(color: TvTheme.textMuted),
            ),
          ],
        ),
      );
    } else if (tvState.isChannelGridView) {
      content = GridView.builder(
        controller: _channelsScrollController,
        key: const PageStorageKey('my_grid_view'),
        padding: EdgeInsets.all(isMobile ? 10 : 14),
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: isMobile ? 140 : 175,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 0.92,
        ),
        itemCount: tvState.channels.length,
        itemBuilder: (context, index) {
          final channel = tvState.channels[index];
          final isSelected = tvState.selectedChannel?.id == channel.id;
          final isPlaying = tvState.activePlayingChannel?.id == channel.id;
          return _buildChannelGridCard(
            context,
            tvState,
            channel,
            isSelected: isSelected,
            isPlaying: isPlaying,
            isMobile: isMobile,
            playFullscreenOnTap: playFullscreenOnTap,
            autofocus:
                AppPlatform.isAndroidTV &&
                (isSelected || (tvState.selectedChannel == null && index == 0)),
          );
        },
      );
    } else {
      content = ListView.builder(
        controller: _channelsScrollController,
        key: const PageStorageKey('my_list_view'),
        itemCount: tvState.channels.length,
        itemBuilder: (context, index) {
          final channel = tvState.channels[index];
          final isSelected = tvState.selectedChannel?.id == channel.id;
          final isPlaying = tvState.activePlayingChannel?.id == channel.id;
          final liveProgram = isSelected
              ? (tvState.currentProgram ??
                    tvState.getLiveProgramForChannel(channel))
              : tvState.getLiveProgramForChannel(channel);

          return ChannelTileWidget(
            channel: channel,
            currentProgram: liveProgram,
            isSelected: isSelected,
            isPlaying: isPlaying,
            autofocus:
                AppPlatform.isAndroidTV &&
                (isSelected || (tvState.selectedChannel == null && index == 0)),
            onFocusChange: (focused) {
              if (focused) tvState.selectChannel(channel);
            },
            onTap: () async {
              tvState.playChannel(channel);
              if (playFullscreenOnTap) {
                _enterFullscreenLandscape(tvState);
              } else if (!isMobile) {
                await Future.delayed(const Duration(milliseconds: 300));
                tvState.toggleEpgOverlay();
              }
            },
            onToggleFavorite: () => tvState.toggleFavorite(channel),
            onInfoTap: isMobile
                ? () {
                    tvState.selectChannel(channel);
                    _showChannelEpgSheet(context, channel, tvState);
                  }
                : null,
          );
        },
      );
    }

    if (width != null) {
      return SizedBox(width: width, child: content);
    }
    return content;
  }

  Widget _buildFilterMenuButton(
    TvStateProvider tvState, {
    required bool isMobile,
  }) {
    final activeCount = tvState.searchFilters.activeCount;
    final hasFilters = activeCount > 0;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        IconButton(
          padding: EdgeInsets.zero,
          constraints: isMobile
              ? const BoxConstraints(minWidth: 36, minHeight: 36)
              : null,
          tooltip: 'Filter Streams',
          icon: Icon(
            hasFilters ? Icons.filter_alt_rounded : Icons.filter_alt_outlined,
            size: isMobile ? 20 : 22,
            color: hasFilters ? TvTheme.primaryAccent : Colors.white70,
          ),
          onPressed: () => _showFilterSheet(tvState),
        ),
        if (hasFilters)
          Positioned(
            right: 4,
            top: 4,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  color: TvTheme.primaryAccent,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$activeCount',
                  style: const TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    color: Colors.black,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _showFilterSheet(TvStateProvider tvState) async {
    final options = tvState.availableFilterOptions;
    var draft = tvState.searchFilters;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: TvTheme.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            Widget buildSection<T>({
              required String title,
              required List<T> values,
              required T? selected,
              required String Function(T) labelOf,
              required void Function(T?) onPick,
            }) {
              if (values.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: TvTheme.textMuted,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final val in values)
                          ChoiceChip(
                            label: Text(
                              labelOf(val),
                              style: TextStyle(
                                fontSize: 12,
                                color: selected == val
                                    ? Colors.black
                                    : Colors.white70,
                                fontWeight: selected == val
                                    ? FontWeight.bold
                                    : FontWeight.w500,
                              ),
                            ),
                            selected: selected == val,
                            selectedColor: TvTheme.primaryAccent,
                            backgroundColor: const Color(0xFF1F2433),
                            side: BorderSide(
                              color: selected == val
                                  ? TvTheme.primaryAccent
                                  : TvTheme.borderSubtle,
                            ),
                            onSelected: (isSel) {
                              setSheetState(() {
                                onPick(isSel ? val : null);
                              });
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              );
            }

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.filter_alt_rounded,
                            color: TvTheme.primaryAccent,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Filter Streams',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              setSheetState(() {
                                draft = ChannelSearchFilters.empty;
                              });
                            },
                            child: const Text('Clear All'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      buildSection<String>(
                        title: 'QUALITY',
                        values: options.qualities,
                        selected: draft.quality,
                        labelOf: (v) => v,
                        onPick: (v) => draft = draft.copyWith(
                          quality: v,
                          clearQuality: v == null,
                        ),
                      ),
                      buildSection<String>(
                        title: 'LANGUAGE',
                        values: options.languages,
                        selected: draft.language,
                        labelOf: (v) => v,
                        onPick: (v) => draft = draft.copyWith(
                          language: v,
                          clearLanguage: v == null,
                        ),
                      ),
                      buildSection<int>(
                        title: 'YEAR',
                        values: options.years,
                        selected: draft.year,
                        labelOf: (v) => '$v',
                        onPick: (v) => draft = draft.copyWith(
                          year: v,
                          clearYear: v == null,
                        ),
                      ),
                      buildSection<String>(
                        title: 'FORMAT',
                        values: options.formats,
                        selected: draft.format,
                        labelOf: (v) => v,
                        onPick: (v) => draft = draft.copyWith(
                          format: v,
                          clearFormat: v == null,
                        ),
                      ),
                      if (options.hasAdultItems || draft.hideAdult)
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Hide 18+ items',
                            style: TextStyle(
                              fontSize: 13.5,
                              color: Colors.white,
                            ),
                          ),
                          activeThumbColor: TvTheme.primaryAccent,
                          value: draft.hideAdult,
                          onChanged: (v) => setSheetState(() {
                            draft = draft.copyWith(hideAdult: v);
                          }),
                        ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        height: 44,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: TvTheme.primary,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: () {
                            tvState.setSearchFilters(draft);
                            Navigator.of(ctx).pop();
                          },
                          child: Text(
                            draft.isEmpty
                                ? 'Show All'
                                : 'Apply Filters (${draft.activeCount})',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSortMenuButton(
    TvStateProvider tvState, {
    required bool isMobile,
  }) {
    final isSorted = tvState.channelSortMode != ChannelSortMode.defaultOrder;
    final customDate = tvState.customSortDate;
    final customLabel = customDate != null
        ? 'Date (${customDate.year}-${customDate.month.toString().padLeft(2, '0')}-${customDate.day.toString().padLeft(2, '0')})'
        : 'Custom Date...';
    return PopupMenuButton<ChannelSortMode>(
      padding: EdgeInsets.zero,
      constraints: isMobile
          ? const BoxConstraints(minWidth: 36, minHeight: 36)
          : null,
      tooltip: 'Sort Channels',
      icon: Icon(
        Icons.sort_rounded,
        size: isMobile ? 20 : 22,
        color: isSorted ? TvTheme.primaryAccent : Colors.white70,
      ),
      color: TvTheme.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: TvTheme.borderSubtle),
      ),
      onSelected: (mode) async {
        if (mode == ChannelSortMode.customDate) {
          final now = DateTime.now();
          final picked = await showDatePicker(
            context: context,
            initialDate: tvState.customSortDate ?? now,
            firstDate: DateTime(1950),
            lastDate: DateTime(now.year + 2),
          );
          if (picked != null) {
            tvState.setCustomSortDate(picked);
          }
        } else {
          tvState.setChannelSortMode(mode);
        }
      },
      itemBuilder: (ctx) => [
        for (final entry in [
          (ChannelSortMode.defaultOrder, 'Default Order'),
          (ChannelSortMode.nameAsc, 'Name (A → Z)'),
          (ChannelSortMode.nameDesc, 'Name (Z → A)'),
          (ChannelSortMode.numberAsc, 'Channel Number'),
          (ChannelSortMode.favoritesFirst, 'Favorites First'),
          (ChannelSortMode.groupAsc, 'Group (A → Z)'),
          (ChannelSortMode.qualityDesc, 'Quality (4K → SD)'),
          (ChannelSortMode.yearDesc, 'Release Year (Newest)'),
          (ChannelSortMode.yearAsc, 'Release Year (Oldest)'),
          (ChannelSortMode.durationDesc, 'Duration (Longest)'),
          (ChannelSortMode.durationAsc, 'Duration (Shortest)'),
          (ChannelSortMode.newestFirst, 'Date Added (Newest)'),
          (ChannelSortMode.oldestFirst, 'Date Added (Oldest)'),
          (ChannelSortMode.customDate, customLabel),
        ])
          PopupMenuItem(
            value: entry.$1,
            child: Row(
              children: [
                Icon(
                  tvState.channelSortMode == entry.$1
                      ? Icons.check_circle_rounded
                      : Icons.circle_outlined,
                  size: 16,
                  color: tvState.channelSortMode == entry.$1
                      ? TvTheme.primaryAccent
                      : TvTheme.textMuted,
                ),
                const SizedBox(width: 10),
                Text(
                  entry.$2,
                  style: TextStyle(
                    fontSize: 13,
                    color: tvState.channelSortMode == entry.$1
                        ? Colors.white
                        : Colors.white70,
                    fontWeight: tvState.channelSortMode == entry.$1
                        ? FontWeight.bold
                        : FontWeight.normal,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildChannelGridCard(
    BuildContext context,
    TvStateProvider tvState,
    Channel channel, {
    required bool isSelected,
    required bool isPlaying,
    required bool isMobile,
    bool playFullscreenOnTap = false,
    bool autofocus = false,
  }) {
    return TvFocusable(
      autofocus: autofocus,
      borderRadius: BorderRadius.circular(12),
      focusBackgroundColor: TvTheme.surfaceFocus,
      onFocusChange: (focused) {
        if (focused) tvState.selectChannel(channel);
      },
      onTap: () async {
        tvState.playChannel(channel);
        if (playFullscreenOnTap) {
          _enterFullscreenLandscape(tvState);
        } else if (!isMobile) {
          await Future.delayed(const Duration(milliseconds: 300));
          tvState.toggleEpgOverlay();
        }
      },
      onLongPress: isMobile
          ? () {
              tvState.selectChannel(channel);
              _showChannelEpgSheet(context, channel, tvState);
            }
          : null,
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: isPlaying
              ? TvTheme.primary.withValues(alpha: 0.16)
              : isSelected
              ? TvTheme.surfaceFocus
              : TvTheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isPlaying
                ? TvTheme.primary
                : isSelected
                ? TvTheme.primaryAccent
                : TvTheme.borderSubtle,
            width: isPlaying ? 1.5 : 1.0,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  tvState.showChannelNumbers ? '#${channel.channelNumber}' : '',
                  style: const TextStyle(
                    fontSize: 10,
                    color: TvTheme.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                InkWell(
                  canRequestFocus: false,
                  onTap: () => tvState.toggleFavorite(channel),
                  child: Icon(
                    channel.isFavorite
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    size: 15,
                    color: channel.isFavorite
                        ? TvTheme.accentGold
                        : TvTheme.textMuted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: TvTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                ),
                clipBehavior: Clip.antiAlias,
                padding: channel.isVod
                    ? EdgeInsets.zero
                    : const EdgeInsets.all(6),
                child: channel.logoUrl != null
                    ? CachedLogoImage(
                        url: channel.logoUrl!,
                        fit: channel.isVod ? BoxFit.cover : BoxFit.contain,
                        fallback: Icon(
                          channel.isVod
                              ? Icons.movie_rounded
                              : Icons.live_tv_rounded,
                          color: TvTheme.primaryAccent,
                          size: 26,
                        ),
                      )
                    : Icon(
                        channel.isVod
                            ? Icons.movie_rounded
                            : Icons.live_tv_rounded,
                        color: TvTheme.primaryAccent,
                        size: 26,
                      ),
              ),
            ),
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final cleanName = MediaTitleFormatter.cleanTitle(channel.name);
                final titleStyle = TextStyle(
                  fontSize: 11.5,
                  height: 1.2,
                  fontWeight: isPlaying ? FontWeight.bold : FontWeight.w600,
                  color: isPlaying ? Colors.white : TvTheme.textBright,
                );
                if (isSelected || isPlaying) {
                  return MarqueeText(
                    cleanName,
                    textAlign: TextAlign.center,
                    style: titleStyle,
                  );
                }
                return Text(
                  cleanName,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: titleStyle,
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
