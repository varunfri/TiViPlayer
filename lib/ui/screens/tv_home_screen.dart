import 'dart:async';
import 'dart:ui';
import '../../services/app_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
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
import '../widgets/tv_toast.dart';
import '../widgets/bottom_channel_scroll_list.dart';
import 'playlist_manager_dialog.dart';
import 'recordings_screen.dart';
import 'settings_screen.dart';
import 'stream_settings_dialog.dart';
import '../widgets/desktop_pip_view.dart';
import '../widgets/vlc_mobile_player_overlay.dart';
import '../widgets/cached_logo_image.dart';

class TvHomeScreen extends StatefulWidget {
  const TvHomeScreen({super.key});

  @override
  State<TvHomeScreen> createState() => _TvHomeScreenState();
}

class _TvHomeScreenState extends State<TvHomeScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _mobilePipController;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _keyboardFocusNode = FocusNode();
  final FocusNode _searchFocusNode = FocusNode();
  final GlobalKey _playerGlobalKey = GlobalKey();

  bool _showOsdInFullscreen = false;
  bool _isMobileSearchOpen = false;
  int _mobileNavIndex =
      0; // 0: Playlists, 1: Channels, 2: Guide, 3: Favorites, 4: DVR
  Playlist? _openedPlaylistInTab;
  DateTime? _lastBackPressAt;
  Timer? _osdHideTimer;
  int? _lastPlayedChannelId;
  int? _lastSelectedGroupId;
  bool _hasPlayerError = false;

  String _numericChannelBuffer = '';
  Timer? _numericChannelTimer;

  final ScrollController _channelsScrollController = ScrollController();
  final ScrollController _groupsScrollController = ScrollController();
  final ScrollController _mobileCategoriesScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _mobilePipController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
    if (AppPlatform.isMobile) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final tvState = context.read<TvStateProvider>();
      await tvState.initialize();
      if (mounted && tvState.autoCheckUpdates && !AppPlatform.isWeb) {
        final update = await tvState.checkForAppUpdates(silent: true);
        if (mounted && update != null && update.hasUpdate) {
          AppUpdateService.showUpdateDialog(context, update);
        }
      }
    });
    SystemPipService.addPipListener(_onPipChanged);
  }

  void _onPipChanged(bool inPip) {
    if (inPip && mounted) {
      if (AppPlatform.isMobile) {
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
    }
  }

  Future<void> _enterFullscreenLandscape(TvStateProvider tvState) async {
    if (AppPlatform.isMobile) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    if (tvState.isEpgOverlayVisible) {
      tvState.toggleEpgOverlay();
    }
  }

  Future<void> _exitFullscreenPortrait(TvStateProvider tvState) async {
    if (AppPlatform.isMobile) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    if (!tvState.isEpgOverlayVisible) {
      tvState.toggleEpgOverlay();
    }
  }

  void _toggleFullscreenOrientation(TvStateProvider tvState) {
    if (tvState.isEpgOverlayVisible) {
      _enterFullscreenLandscape(tvState);
    } else {
      _exitFullscreenPortrait(tvState);
    }
  }

  @override
  void dispose() {
    if (AppPlatform.isMobile) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    SystemPipService.removePipListener(_onPipChanged);
    _mobilePipController.dispose();
    _searchController.dispose();
    _keyboardFocusNode.dispose();
    _searchFocusNode.dispose();
    _channelsScrollController.dispose();
    _groupsScrollController.dispose();
    _mobileCategoriesScrollController.dispose();
    _osdHideTimer?.cancel();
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

  void _triggerOsd() {
    setState(() => _showOsdInFullscreen = true);
    _osdHideTimer?.cancel();
    final timeout = context.read<TvStateProvider>().osdTimeoutSeconds;
    _osdHideTimer = Timer(Duration(seconds: timeout), () {
      if (mounted) {
        setState(() => _showOsdInFullscreen = false);
      }
    });
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    if (!mounted) return false;

    // Check if another route/dialog is currently active on top of TvHomeScreen
    final modalRoute = ModalRoute.of(context);
    if (modalRoute != null && !modalRoute.isCurrent) {
      return false;
    }

    // Check if an editable text field (such as search) currently has input focus
    final primaryFocus = FocusManager.instance.primaryFocus;
    final isTextFieldFocused =
        primaryFocus?.context?.widget is EditableText ||
        _searchFocusNode.hasFocus;

    if (isTextFieldFocused) {
      // In text fields, handle Escape to clear and dismiss focus
      if (event is KeyDownEvent &&
          (event.logicalKey == LogicalKeyboardKey.escape ||
              event.logicalKey == LogicalKeyboardKey.goBack)) {
        _searchController.clear();
        context.read<TvStateProvider>().setSearchQuery('');
        _searchFocusNode.unfocus();
        _keyboardFocusNode.requestFocus();
        return true;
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
      if (tvState.showBottomChannelList) {
        tvState.setBottomChannelList(false);
        return true;
      } else if (_showOsdInFullscreen) {
        setState(() => _showOsdInFullscreen = false);
        return true;
      } else if (!tvState.isEpgOverlayVisible) {
        _exitFullscreenPortrait(tvState);
        return true;
      } else if (tvState.isDesktopPip) {
        tvState.exitDesktopPip();
        return true;
      } else if (tvState.isPlaying) {
        if (AppPlatform.isDesktop) {
          tvState.toggleDesktopPip();
        } else {
          tvState.enterSystemPip(context: context);
        }
        return true;
      }
      return true;
    }

    // 2. PLAY / PAUSE
    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.keyK ||
        key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause) {
      tvState.togglePlayPause();
      _triggerOsd();
      return true;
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

    // 6. FULLSCREEN TOGGLE (F or F11, without Command/Control modifiers)
    if ((key == LogicalKeyboardKey.keyF &&
            !HardwareKeyboard.instance.isMetaPressed &&
            !HardwareKeyboard.instance.isControlPressed) ||
        key == LogicalKeyboardKey.f11) {
      _toggleFullscreenOrientation(tvState);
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
    if (key == LogicalKeyboardKey.keyP) {
      if (AppPlatform.isDesktop) {
        tvState.toggleDesktopPip();
      } else {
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

    // 15. SEARCH ACTIVATION
    if (key == LogicalKeyboardKey.slash ||
        (key == LogicalKeyboardKey.keyF &&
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
        key == LogicalKeyboardKey.channelDown ||
        key == LogicalKeyboardKey.keyN) {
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

    // 18. FULLSCREEN ARROW KEYS & ENTER
    if (!tvState.isEpgOverlayVisible) {
      if (key == LogicalKeyboardKey.arrowUp) {
        tvState.playPreviousChannel();
        _triggerOsd();
        return true;
      } else if (key == LogicalKeyboardKey.arrowDown) {
        tvState.playNextChannel();
        _triggerOsd();
        return true;
      } else if (key == LogicalKeyboardKey.arrowLeft) {
        if (tvState.isVodStream) {
          tvState.seekRelative(const Duration(seconds: -10));
          _triggerOsd();
          TvToast.info(
            context,
            '<< 10s (${tvState.formattedPlaybackPosition})',
          );
        } else {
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
        } else {
          _adjustVolume(tvState, 0.05);
        }
        return true;
      } else if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.keyI) {
        _triggerOsd();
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
        key == LogicalKeyboardKey.keyN ||
        key == LogicalKeyboardKey.keyJ ||
        key == LogicalKeyboardKey.keyL ||
        key == LogicalKeyboardKey.keyI ||
        key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause ||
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
    final isFloatingPip = tvState.isPipMode && tvState.isEpgOverlayVisible;
    final size = MediaQuery.sizeOf(context);
    final orientation = MediaQuery.orientationOf(context);
    final isMobile = size.shortestSide < 600;
    final isMobilePortrait = isMobile && orientation == Orientation.portrait;
    final isTablet = size.shortestSide >= 600 && size.shortestSide < 900;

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

    // When desktop floating PiP is active (always-on-top window over other apps)
    if (tvState.isDesktopPip) {
      return DesktopPipView(playerWidget: playerWidget);
    }

    // When system-wide PiP is active, render only the clean video stream
    // filling 100% of the native Android PiP floating window
    if (tvState.isSystemPip) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SizedBox.expand(child: playerWidget),
      );
    }

    final currentChannelId = tvState.activePlayingChannel?.id;
    final currentGroupId = tvState.selectedGroup?.id;
    if (currentChannelId != null && currentChannelId != _lastPlayedChannelId) {
      _lastPlayedChannelId = currentChannelId;
      _hasPlayerError = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          if (!tvState.isEpgOverlayVisible) {
            _triggerOsd();
          }
          _scrollToActiveChannel(tvState);
        }
      });
    }
    if (currentGroupId != null && currentGroupId != _lastSelectedGroupId) {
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
        if (tvState.showBottomChannelList) {
          tvState.setBottomChannelList(false);
          return;
        }
        if (_showOsdInFullscreen) {
          setState(() => _showOsdInFullscreen = false);
          return;
        }
        if (!tvState.isEpgOverlayVisible) {
          // Exit fullscreen, return to portrait split view
          _exitFullscreenPortrait(tvState);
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
        if (isMobilePortrait &&
            tvState.isPipMode &&
            _mobilePipController.value > 0.5) {
          _mobilePipController.animateTo(0.0, curve: Curves.easeOutCubic);
          return;
        }
        if (tvState.isPlaying &&
            tvState.pipEnabled &&
            (tvState.isPipMode || tvState.autoPipOnBack)) {
          // When Background PiP is enabled, leaving via Back from In-App PiP
          // transitions smoothly into OS-level PiP over other apps.
          tvState.enterSystemPip(context: context);
          return;
        }
        if (tvState.isPipMode) {
          tvState.setPipMode(false);
          return;
        }
        final now = DateTime.now();
        if (_lastBackPressAt != null &&
            now.difference(_lastBackPressAt!) < const Duration(seconds: 2)) {
          SystemNavigator.pop();
          return;
        }
        _lastBackPressAt = now;
        TvToast.info(context, 'Press back again to exit');
      },
      child: Shortcuts(
        shortcuts: <ShortcutActivator, Intent>{
          const SingleActivator(LogicalKeyboardKey.space):
              const DoNothingAndStopPropagationIntent(),
        },
        child: Focus(
          focusNode: _keyboardFocusNode,
          autofocus: true,
          canRequestFocus: true,
          descendantsAreFocusable: true,
          child: Scaffold(
            backgroundColor: TvTheme.background,
            body: isMobilePortrait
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
            _buildMobileDraggablePipOverlay(context, tvState, playerWidget),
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
      return const RecordingsScreen(isEmbedded: true);
    }

    if (_mobileNavIndex == 5) {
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
                child: TextField(
                  controller: _searchController,
                  focusNode: _searchFocusNode,
                  onTapOutside: (_) => _searchFocusNode.unfocus(),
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
                    return Material(
                      color: isActive
                          ? TvTheme.primary.withValues(alpha: 0.12)
                          : TvTheme.surface,
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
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
                                  color: TvTheme.primary.withValues(
                                    alpha: 0.15,
                                  ),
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
            label: 'Channels',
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
            icon: Icon(Icons.fiber_smart_record_outlined, size: 20),
            selectedIcon: Icon(
              Icons.fiber_smart_record_rounded,
              size: 20,
              color: Colors.redAccent,
            ),
            label: 'DVR',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined, size: 20),
            selectedIcon: Icon(
              Icons.settings_rounded,
              size: 20,
              color: Colors.redAccent,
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
          if (!isMobile &&
              !isFloatingPip &&
              !tvState.isEpgOverlayVisible &&
              !_hasPlayerError)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () {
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
          if (tvState.isEpgOverlayVisible) ...[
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
                                    : Row(
                                        children: [
                                          // Channels Column
                                          _buildChannelsColumn(
                                            context,
                                            tvState,
                                            width: 330,
                                            isMobile: false,
                                          ),

                                          const VerticalDivider(
                                            color: TvTheme.borderSubtle,
                                            width: 1,
                                          ),

                                          // EPG Details & Schedule
                                          Expanded(
                                            child: EpgDetailPanel(
                                              channel: tvState.selectedChannel,
                                              currentProgram:
                                                  tvState.currentProgram,
                                              upcomingPrograms:
                                                  tvState.upcomingPrograms,
                                              onToggleFavorite: () {
                                                if (tvState.selectedChannel !=
                                                    null) {
                                                  tvState.toggleFavorite(
                                                    tvState.selectedChannel!,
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
                                      ),
                              ),
                            ],
                          )
                        : Row(
                            children: [
                              // Col 1: Groups / Categories
                              _buildGroupsColumn(context, tvState),

                              const VerticalDivider(
                                color: TvTheme.borderSubtle,
                                width: 1,
                              ),

                              // Col 2: Channel List
                              _buildChannelsColumn(
                                context,
                                tvState,
                                width: 360,
                                isMobile: false,
                              ),

                              // Col 3: EPG Details & Schedule
                              Expanded(
                                child: EpgDetailPanel(
                                  channel: tvState.selectedChannel,
                                  currentProgram: tvState.currentProgram,
                                  upcomingPrograms: tvState.upcomingPrograms,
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

          // 3. FLOATING PiP WINDOW (when browsing guide in PiP mode)
          if (isFloatingPip)
            _buildFloatingPipCard(
              context,
              tvState,
              playerWidget,
              isMobile,
              size,
            ),

          // 4. BOTTOM CHANNEL SCROLL LIST OVERLAY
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

          // 5. ON-SCREEN DISPLAY (OSD) IN FULLSCREEN MODE (Desktop / TV / Tablet)
          if (!isMobile &&
              !tvState.isEpgOverlayVisible &&
              _showOsdInFullscreen &&
              !tvState.showBottomChannelList &&
              !_hasPlayerError)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: PlayerControlsOsd(
                channel: tvState.activePlayingChannel,
                currentProgram: tvState.currentProgram,
                tvState: tvState,
                onOpenGuide: () => _exitFullscreenPortrait(tvState),
              ),
            ),

          // 5.1 SUBTLE VOD PROGRESS LINE WHEN OSD IS HIDDEN
          if (!isMobile &&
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

  void _enterInAppPip(TvStateProvider tvState) {
    if (!tvState.isEpgOverlayVisible) {
      _exitFullscreenPortrait(tvState);
    }
    _mobilePipController.value = 1.0;
    tvState.enterInAppPip();
    _mobilePipController.animateTo(0.0, curve: Curves.easeOutCubic);
  }

  Widget _buildMobileDraggablePipOverlay(
    BuildContext context,
    TvStateProvider tvState,
    Widget playerWidget,
  ) {
    const double miniHeight = 64.0;
    const double miniVideoWidth = 114.0;
    final size = MediaQuery.sizeOf(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final expandedTop = mediaPadding.top;
    final bottomNavHeight = 59.0 + mediaPadding.bottom;
    final expandedVideoHeight = size.width * (9 / 16);
    final collapsedTop = size.height - bottomNavHeight - miniHeight;
    final maxDragDistance = (collapsedTop - expandedTop).clamp(
      1.0,
      double.infinity,
    );
    final channel = tvState.activePlayingChannel;
    final currentProgram = channel != null
        ? tvState.getLiveProgramForChannel(channel)
        : null;

    return AnimatedBuilder(
      animation: _mobilePipController,
      child: playerWidget,
      builder: (context, child) {
        final t = _mobilePipController.value;
        final currentTop = lerpDouble(collapsedTop, expandedTop, t)!;
        final currentHeight = lerpDouble(
          miniHeight,
          size.height - expandedTop,
          t,
        )!;
        final videoWidth = lerpDouble(miniVideoWidth, size.width, t)!;
        final videoHeight = lerpDouble(miniHeight, expandedVideoHeight, t)!;
        final miniControlsOpacity = (1.0 - (t * 2.5)).clamp(0.0, 1.0);
        final fullDetailsOpacity = ((t - 0.3) / 0.7).clamp(0.0, 1.0);

        return Positioned(
          top: currentTop,
          left: 0,
          right: 0,
          height: currentHeight,
          child: Material(
            elevation: lerpDouble(10, 0, t)!,
            color: TvTheme.background,
            child: Container(
              decoration: BoxDecoration(
                color: TvTheme.background,
                border: t < 0.95
                    ? const Border(top: BorderSide(color: TvTheme.borderSubtle))
                    : null,
              ),
              child: Column(
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragUpdate: (details) {
                      final delta =
                          -(details.primaryDelta ?? 0.0) / maxDragDistance;
                      _mobilePipController.value =
                          (_mobilePipController.value + delta).clamp(0.0, 1.0);
                    },
                    onVerticalDragEnd: (details) {
                      final velocity = details.primaryVelocity ?? 0.0;
                      if (velocity < -500) {
                        _mobilePipController.animateTo(
                          1.0,
                          curve: Curves.easeOutCubic,
                        );
                      } else if (velocity > 500) {
                        _mobilePipController.animateTo(
                          0.0,
                          curve: Curves.easeOutCubic,
                        );
                      } else if (_mobilePipController.value >= 0.5) {
                        _mobilePipController.animateTo(
                          1.0,
                          curve: Curves.easeOutCubic,
                        );
                      } else {
                        _mobilePipController.animateTo(
                          0.0,
                          curve: Curves.easeOutCubic,
                        );
                      }
                    },
                    onTap: t < 0.5
                        ? () => _mobilePipController.animateTo(
                            1.0,
                            curve: Curves.easeOutCubic,
                          )
                        : null,
                    onDoubleTap: () {
                      tvState.setPipMode(false);
                      _enterFullscreenLandscape(tvState);
                    },
                    child: Container(
                      height: videoHeight,
                      color: Colors.black,
                      child: Row(
                        children: [
                          SizedBox(
                            width: videoWidth,
                            height: videoHeight,
                            child: Stack(
                              children: [
                                Positioned.fill(child: child!),
                                if (t > 0.85 && !_hasPlayerError)
                                  VlcMobilePlayerOverlay(
                                    tvState: tvState,
                                    isFullscreen: false,
                                    onToggleFullscreen: () {
                                      tvState.setPipMode(false);
                                      _enterFullscreenLandscape(tvState);
                                    },
                                    onEnterPip: () =>
                                        _mobilePipController.animateTo(
                                          0.0,
                                          curve: Curves.easeOutCubic,
                                        ),
                                  ),
                              ],
                            ),
                          ),
                          if (miniControlsOpacity > 0)
                            Expanded(
                              child: Opacity(
                                opacity: miniControlsOpacity,
                                child: Container(
                                  height: videoHeight,
                                  color: TvTheme.surface,
                                  padding: const EdgeInsets.only(left: 12),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              channel?.name ?? 'Playing',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              currentProgram?.title ??
                                                  (!tvState.isVodStream
                                                      ? 'Live TV • Swipe up to expand'
                                                      : 'VOD • Swipe up to expand'),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: TvTheme.textMuted,
                                                fontSize: 11,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        icon: Icon(
                                          tvState.isPlaying
                                              ? Icons.pause_rounded
                                              : Icons.play_arrow_rounded,
                                          color: Colors.white,
                                        ),
                                        tooltip: tvState.isPlaying
                                            ? 'Pause'
                                            : 'Play',
                                        onPressed: () =>
                                            tvState.togglePlayPause(),
                                      ),
                                      IconButton(
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          color: TvTheme.textMuted,
                                        ),
                                        tooltip: 'Close Mini-Player',
                                        onPressed: () =>
                                            tvState.setPipMode(false),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (fullDetailsOpacity > 0)
                    Expanded(
                      child: Opacity(
                        opacity: fullDetailsOpacity,
                        child: ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: TvTheme.surface,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: TvTheme.borderSubtle,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: channel?.logoUrl != null
                                      ? CachedLogoImage(
                                          url: channel!.logoUrl!,
                                          fit: BoxFit.contain,
                                          fallback: const Icon(
                                            Icons.live_tv_rounded,
                                            color: TvTheme.primaryAccent,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.live_tv_rounded,
                                          color: TvTheme.primaryAccent,
                                        ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        channel?.name ?? 'Live Stream',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        currentProgram?.title ??
                                            'Drag video down to minimize',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          color: TvTheme.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: TvTheme.primary,
                                    foregroundColor: Colors.white,
                                  ),
                                  onPressed: () {
                                    tvState.setPipMode(false);
                                    _enterFullscreenLandscape(tvState);
                                  },
                                  icon: const Icon(
                                    Icons.fullscreen_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('Fullscreen'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () =>
                                      _mobilePipController.animateTo(
                                        0.0,
                                        curve: Curves.easeOutCubic,
                                      ),
                                  icon: const Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('Minimize'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () => tvState.setPipMode(false),
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('Close PiP'),
                                ),
                              ],
                            ),
                            if (currentProgram != null) ...[
                              const Divider(
                                color: TvTheme.borderSubtle,
                                height: 28,
                              ),
                              const Text(
                                'Now Playing',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                  color: TvTheme.primaryAccent,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                currentProgram.description ??
                                    currentProgram.title,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: TvTheme.textMuted,
                                  height: 1.4,
                                ),
                              ),
                            ],
                          ],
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
  }

  Widget _buildFloatingPipCard(
    BuildContext context,
    TvStateProvider tvState,
    Widget playerWidget,
    bool isMobile,
    Size size, {
    double? bottomOffset,
  }) {
    final channel = tvState.activePlayingChannel;
    final pipWidth = isMobile ? (size.width * 0.54).clamp(180.0, 240.0) : 360.0;
    final pipHeight = pipWidth * 9 / 16;
    final pipRight = isMobile ? 12.0 : 24.0;
    final pipBottom = bottomOffset ?? (isMobile ? 16.0 : 24.0);

    return Positioned(
      bottom: pipBottom,
      right: pipRight,
      width: pipWidth,
      height: pipHeight,
      child: GestureDetector(
        onDoubleTap: () {
          tvState.setPipMode(false);
          _enterFullscreenLandscape(tvState);
        },
        child: Container(
          decoration: BoxDecoration(
            color: Colors.black,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: TvTheme.primaryAccent.withValues(alpha: 0.8),
              width: 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.85),
                blurRadius: 28,
                spreadRadius: 2,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              Positioned.fill(child: playerWidget),

              // Overlay Top Bar with Channel name & Quick PiP controls
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.85),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: Row(
                    children: [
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
                          'PiP',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          channel != null
                              ? '#${channel.channelNumber} ${channel.name}'
                              : 'Live Playback',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      IconButton(
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        tooltip: tvState.isMuted ? 'Unmute' : 'Mute',
                        icon: Icon(
                          tvState.isMuted
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                          color: tvState.isMuted
                              ? Colors.redAccent
                              : Colors.white,
                          size: 16,
                        ),
                        onPressed: () => tvState.toggleMute(),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        tooltip: 'Expand Fullscreen',
                        icon: const Icon(
                          Icons.fullscreen_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                        onPressed: () {
                          tvState.setPipMode(false);
                          _enterFullscreenLandscape(tvState);
                        },
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        tooltip: 'Exit PiP (Return to Background)',
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white70,
                          size: 16,
                        ),
                        onPressed: () => tvState.setPipMode(false),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    TvStateProvider tvState,
    bool isMobile,
  ) {
    if (isMobile || MediaQuery.sizeOf(context).width < 950) {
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
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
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
              child: TextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                onTapOutside: (_) => _searchFocusNode.unfocus(),
                onChanged: (val) => tvState.setSearchQuery(val),
                decoration: InputDecoration(
                  hintText: 'Search channels or genres...',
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

  Widget _buildDesktopTopBar(BuildContext context, TvStateProvider tvState) {
    return Container(
      color: Colors.transparent,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: Row(
        children: [
          // Brand Logo & Title
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: TvTheme.primary,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.live_tv_rounded,
                  color: Colors.white,
                  size: 22,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'TiviPlayer',
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),

          const SizedBox(width: 28),

          // Search Bar
          Expanded(
            child: SizedBox(
              height: 40,
              child: TextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                onTapOutside: (_) => _searchFocusNode.unfocus(),
                onChanged: (val) => tvState.setSearchQuery(val),
                decoration: InputDecoration(
                  hintText: 'Search channels or genres...',
                  hintStyle: const TextStyle(
                    fontSize: 13,
                    color: TvTheme.textMuted,
                  ),
                  prefixIcon: const Icon(
                    Icons.search_rounded,
                    size: 18,
                    color: TvTheme.textMuted,
                  ),
                  suffixIcon: _searchController.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear_rounded, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            tvState.setSearchQuery('');
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: TvTheme.surfaceElevated.withValues(alpha: 0.8),
                  contentPadding: EdgeInsets.zero,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(20),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
          ),

          const SizedBox(width: 20),

          // Mode Selector: List vs EPG Grid
          SegmentedButton<TvViewMode>(
            segments: const [
              ButtonSegment(
                value: TvViewMode.quickOverlay,
                icon: Icon(Icons.view_list_rounded, size: 18),
                label: Text('List View', style: TextStyle(fontSize: 12)),
              ),
              ButtonSegment(
                value: TvViewMode.epgGrid,
                icon: Icon(Icons.grid_view_rounded, size: 18),
                label: Text('EPG Grid', style: TextStyle(fontSize: 12)),
              ),
            ],
            selected: {tvState.viewMode},
            onSelectionChanged: (newVal) {
              tvState.setViewMode(newVal.first);
            },
            style: ButtonStyle(
              backgroundColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.selected)) {
                  return TvTheme.primary;
                }
                return TvTheme.surfaceElevated;
              }),
            ),
          ),

          const SizedBox(width: 14),

          // Favorites Toggle
          FilterChip(
            selected: tvState.isFavoritesOnly,
            onSelected: (_) => tvState.toggleFavoritesFilter(),
            label: const Text('Favorites'),
            avatar: Icon(
              tvState.isFavoritesOnly
                  ? Icons.star_rounded
                  : Icons.star_outline_rounded,
              size: 18,
              color: tvState.isFavoritesOnly
                  ? TvTheme.accentGold
                  : TvTheme.textMuted,
            ),
            backgroundColor: Colors.transparent,
            selectedColor: TvTheme.accentGold.withValues(alpha: 0.2),
            labelStyle: TextStyle(
              color: tvState.isFavoritesOnly
                  ? TvTheme.accentGold
                  : TvTheme.textBright,
              fontSize: 12,
            ),
          ),

          const SizedBox(width: 12),

          // Active Playlist Display & Quick Switcher
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () {
              PlaylistManagerDialog.show(context);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
              decoration: BoxDecoration(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: TvTheme.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (tvState.isEpgSyncing)
                    const Padding(
                      padding: EdgeInsets.only(right: 4),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: TvTheme.primaryAccent,
                        ),
                      ),
                    )
                  else
                    const Icon(
                      Icons.playlist_play_rounded,
                      size: 20,
                      color: TvTheme.primaryAccent,
                    ),
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // const Text(
                        //   'PLAYLIST',
                        //   style: TextStyle(
                        //     fontSize: 9,
                        //     fontWeight: FontWeight.bold,
                        //     letterSpacing: 0.8,
                        //     color: TvTheme.textMuted,
                        //   ),
                        // ),
                        Text(
                          tvState.selectedPlaylist?.name ?? 'Playlists',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (tvState.playlists.length > 1)
                    PopupMenuButton<Playlist?>(
                      tooltip: 'Switch Playlist',
                      icon: const Icon(
                        Icons.arrow_drop_down_rounded,
                        color: TvTheme.primaryAccent,
                        size: 20,
                      ),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      color: TvTheme.surfaceElevated,
                      onSelected: (p) async {
                        if (p != null) {
                          if (tvState.isPlaylistCurrentlyLocked(p.id)) {
                            final ok = await ParentalLockService.promptUnlock(
                              context,
                              tvState,
                              title: p.name,
                            );
                            if (!ok || !context.mounted) return;
                            tvState.markPlaylistUnlocked(p.id!);
                          }
                          await tvState.switchPlaylist(p);
                          if (context.mounted) {
                            TvToast.success(context, 'Switched to "${p.name}"');
                          }
                        }
                      },
                      itemBuilder: (context) => [
                        ...tvState.playlists.map(
                          (p) => PopupMenuItem<Playlist?>(
                            value: p,
                            child: Row(
                              children: [
                                Icon(
                                  tvState.selectedPlaylist?.id == p.id
                                      ? Icons.check_circle_rounded
                                      : Icons.playlist_play_rounded,
                                  size: 16,
                                  color: tvState.selectedPlaylist?.id == p.id
                                      ? const Color(0xFF10B981)
                                      : TvTheme.textMuted,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    p.name,
                                    style: TextStyle(
                                      fontWeight:
                                          tvState.selectedPlaylist?.id == p.id
                                          ? FontWeight.bold
                                          : FontWeight.normal,
                                      color:
                                          tvState.selectedPlaylist?.id == p.id
                                          ? Colors.white
                                          : TvTheme.textBright,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${p.channelCount} ch',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: TvTheme.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const PopupMenuDivider(),
                        if (tvState.selectedPlaylist != null)
                          PopupMenuItem(
                            onTap: () {
                              final pl = tvState.selectedPlaylist!;
                              Future.delayed(Duration.zero, () async {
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
                              });
                            },
                            child: const Row(
                              children: [
                                Icon(
                                  Icons.refresh_rounded,
                                  size: 16,
                                  color: Colors.greenAccent,
                                ),
                                SizedBox(width: 8),
                                Text(
                                  'Sync Active Playlist',
                                  style: TextStyle(
                                    color: Colors.greenAccent,
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        PopupMenuItem(
                          onTap: () {
                            Future.delayed(Duration.zero, () {
                              if (context.mounted) {
                                PlaylistManagerDialog.show(context);
                              }
                            });
                          },
                          child: const Row(
                            children: [
                              Icon(
                                Icons.settings_rounded,
                                size: 16,
                                color: TvTheme.primaryAccent,
                              ),
                              SizedBox(width: 8),
                              Text(
                                'Manage Playlists...',
                                style: TextStyle(
                                  color: TvTheme.primaryAccent,
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    )
                  else
                    const Icon(
                      Icons.tune_rounded,
                      size: 14,
                      color: TvTheme.textMuted,
                    ),
                ],
              ),
            ),
          ),

          const SizedBox(width: 12),

          // Sort & Grid/List View Toggle
          const SizedBox(width: 8),
          _buildSortMenuButton(tvState, isMobile: false),
          IconButton(
            tooltip: tvState.isChannelGridView
                ? 'Switch to List View'
                : 'Switch to Grid View',
            icon: Icon(
              tvState.isChannelGridView
                  ? Icons.view_list_rounded
                  : Icons.grid_view_rounded,
              color: tvState.isChannelGridView
                  ? TvTheme.primaryAccent
                  : Colors.white,
              size: 22,
            ),
            onPressed: () => tvState.toggleChannelGridView(),
          ),

          // Recordings Screen
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: TvTheme.surfaceElevated,
              foregroundColor: TvTheme.textBright,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () {
              showDialog(
                context: context,
                builder: (_) => const RecordingsScreen(),
              );
            },
            icon: const Icon(
              Icons.fiber_smart_record_rounded,
              size: 18,
              color: Colors.redAccent,
            ),
            label: const Text('Recordings (R)', style: TextStyle(fontSize: 13)),
          ),

          const SizedBox(width: 8),

          // Picture-in-Picture Toggle
          if (tvState.pipEnabled)
            IconButton(
              tooltip: 'Picture-in-Picture (P)',
              icon: Icon(
                tvState.isPipMode
                    ? Icons.picture_in_picture_alt_rounded
                    : Icons.picture_in_picture_rounded,
                color: tvState.isPipMode ? TvTheme.primaryAccent : Colors.white,
                size: 24,
              ),
              onPressed: () => tvState.enterSystemPip(context: context),
            ),

          // Stream & Video Settings
          IconButton(
            tooltip: 'Video Quality & Stream Settings (S/O)',
            icon: const Icon(Icons.tune_rounded, color: Colors.white, size: 24),
            onPressed: () {
              showDialog(
                context: context,
                builder: (_) => const StreamSettingsDialog(initialTabIndex: 0),
              );
            },
          ),

          // Dedicated App Settings
          IconButton(
            tooltip: 'App Settings',
            icon: const Icon(
              Icons.settings_outlined,
              color: Colors.white,
              size: 23,
            ),
            onPressed: () {
              Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
            },
          ),

          const SizedBox(width: 4),

          // Fullscreen Toggle button
          IconButton(
            tooltip: 'Fullscreen (F)',
            icon: const Icon(
              Icons.fullscreen_rounded,
              color: Colors.white,
              size: 26,
            ),
            onPressed: () => _toggleFullscreenOrientation(tvState),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupsColumn(BuildContext context, TvStateProvider tvState) {
    return SizedBox(
      width: 210,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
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

                return ListTile(
                  dense: true,
                  selected: isSelected,
                  selectedTileColor: TvTheme.primary.withValues(alpha: 0.2),
                  leading: Icon(
                    Icons.folder_rounded,
                    size: 18,
                    color: isSelected
                        ? TvTheme.primaryAccent
                        : TvTheme.textMuted,
                  ),
                  title: Text(
                    group.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: isSelected
                          ? FontWeight.bold
                          : FontWeight.normal,
                      color: isSelected ? TvTheme.textBright : Colors.white70,
                    ),
                  ),
                  trailing: Container(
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
                  onTap: () => tvState.selectGroup(group),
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
    if (tvState.groups.isEmpty) return const SizedBox.shrink();

    return Container(
      height: 48,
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
              !tvState.isFavoritesOnly && tvState.selectedGroup?.id == group.id;

          return ChoiceChip(
            selected: isSelected,
            onSelected: (_) => tvState.selectGroup(group),
            backgroundColor: Colors.transparent,
            selectedColor: TvTheme.primary,
            showCheckmark: false,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            label: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  group.name,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    color: isSelected ? Colors.white : TvTheme.textBright,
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
                      color: isSelected ? Colors.white : TvTheme.textMuted,
                    ),
                  ),
                ),
              ],
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: isSelected
                    ? TvTheme.primaryAccent
                    : TvTheme.borderSubtle,
              ),
            ),
          );
        },
      ),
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

  Widget _buildSortMenuButton(
    TvStateProvider tvState, {
    required bool isMobile,
  }) {
    final isSorted = tvState.channelSortMode != ChannelSortMode.defaultOrder;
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
      onSelected: (mode) => tvState.setChannelSortMode(mode),
      itemBuilder: (ctx) => [
        for (final entry in const [
          (ChannelSortMode.defaultOrder, 'Default Order'),
          (ChannelSortMode.nameAsc, 'Name (A → Z)'),
          (ChannelSortMode.nameDesc, 'Name (Z → A)'),
          (ChannelSortMode.numberAsc, 'Channel Number'),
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
  }) {
    return Material(
      color: isPlaying
          ? TvTheme.primary.withValues(alpha: 0.16)
          : isSelected
          ? TvTheme.surfaceFocus
          : TvTheme.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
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
                    tvState.showChannelNumbers
                        ? '#${channel.channelNumber}'
                        : '',
                    style: const TextStyle(
                      fontSize: 10,
                      color: TvTheme.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  InkWell(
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
                  padding: const EdgeInsets.all(6),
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
              ),
              const SizedBox(height: 8),
              Text(
                channel.name,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.2,
                  fontWeight: isPlaying ? FontWeight.bold : FontWeight.w600,
                  color: isPlaying ? Colors.white : TvTheme.textBright,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
