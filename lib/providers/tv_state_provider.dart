import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../ui/theme.dart';
import '../models/playlist.dart';
import '../models/channel_group.dart';
import '../models/channel.dart';
import '../models/epg_program.dart';
import '../models/media_history_entry.dart';
import '../models/recording_item.dart';
import '../services/database_service.dart';
import '../services/playlist_parser.dart';
import '../services/channel_filter_helper.dart';
import '../services/xtream_service.dart';
import 'package:media_kit/media_kit.dart' hide Playlist;
import '../services/stream_recording_service.dart';
import '../services/recording_scheduler.dart';
import '../services/system_pip_service.dart';
import '../services/media_notification_service.dart';
import '../services/epg_parser.dart';
import '../services/screen_wake_service.dart';
import '../services/desktop_pip_service.dart';
import '../services/app_platform.dart';
import '../services/app_update_service.dart';
import '../services/audio_capability_service.dart';
import '../services/device_volume_service.dart';
import '../services/http_overrides.dart';
import '../services/media_control_service.dart';
import '../services/playback_classifier.dart';
import '../utils/media_title_formatter.dart';

enum TvViewMode { quickOverlay, epgGrid, bottomScrollList }

enum TvContentFilter { all, live, movies, series }

enum MobilePlayerEngine { auto, libmpv, exoPlayer }

enum AudioOutputMode { auto, passthrough, stereo }

enum AudioEnhancementMode { off, dialogueBoost, nightMode, richSpatial }

enum ChannelSortMode {
  defaultOrder,
  nameAsc,
  nameDesc,
  numberAsc,
  newestFirst,
  oldestFirst,
  yearDesc,
  yearAsc,
  qualityDesc,
  durationDesc,
  durationAsc,
  favoritesFirst,
  groupAsc,
  customDate,
}

enum VideoScaleMode {
  cover,
  contain,
  fitWidth,
  fitHeight,
  fourThree,
  sixteenNine,
}

class TvStateProvider extends ChangeNotifier {
  final DatabaseService _db = DatabaseService.instance;

  List<Playlist> _playlists = [];
  Playlist? _selectedPlaylist;

  List<ChannelGroup> _groups = [];
  ChannelGroup? _selectedGroup;

  List<Channel> _channels = [];
  Channel? _selectedChannel;
  Channel? _activePlayingChannel;

  EpgProgram? _currentProgram;
  List<EpgProgram> _upcomingPrograms = [];
  Map<String, EpgProgram> _liveProgramsMap = {};
  final Map<String, List<EpgProgram>> _channelEpgCache = {};
  Timer? _epgRefreshTimer;
  Timer? _epgAutoSyncTimer;
  bool _isEpgSyncing = false;
  bool _isPlaylistSyncing = false;

  bool _isEpgOverlayVisible = true;
  bool _showBottomChannelList = false;
  bool _isFavoritesOnly = false;
  TvContentFilter _contentFilter = TvContentFilter.all;
  String _searchQuery = '';
  ChannelSearchFilters _searchFilters = ChannelSearchFilters.empty;
  ChannelFilterOptions _availableFilterOptions = const ChannelFilterOptions(
    qualities: [],
    languages: [],
    years: [],
    formats: [],
    hasAdultItems: false,
  );
  bool _isLoading = false;
  String? _errorMessage;

  TvViewMode _viewMode = TvViewMode.quickOverlay;
  VideoScaleMode _scaleMode = VideoScaleMode.cover;
  double _volume = 1.0;
  bool _isMuted = false;
  bool _isPlaying = false;
  bool _isPipMode = false;
  bool _isSystemPip = false;
  bool _hadInAppPipBeforeSystemPip = false;
  bool _isDesktopPip = false;
  Player? _activePlayer;
  int _bufferSizeBytes = 32 * 1024 * 1024;
  double _playbackRate = 1.0;
  MobilePlayerEngine _mobilePlayerEngine = MobilePlayerEngine.auto;
  AudioOutputMode _audioOutputMode = AudioOutputMode.auto;
  AudioEnhancementMode _audioEnhancementMode = AudioEnhancementMode.off;
  AndroidAudioCapabilities _audioCapabilities =
      AndroidAudioCapabilities.unsupported;
  bool _hardwareDecoding = true;
  bool _mobileGesturesEnabled = true;
  int _osdTimeoutSeconds = 4;
  bool _autoPipOnBack = true;
  bool _pipEnabled = true;
  bool _showChannelNumbers = true;
  bool _keepScreenAwake = true;
  Set<int> _lockedPlaylistIds = {};
  final Set<int> _sessionUnlockedPlaylistIds = {};
  String? _parentalPin;
  bool _useBiometricForLock = true;
  bool _autoCheckUpdates = true;
  bool _betaUpdatesEnabled = false;
  bool _isCheckingUpdate = false;
  AppUpdateInfo? _availableUpdate;
  String _appVersion = '1.0.0';
  ChannelSortMode _channelSortMode = ChannelSortMode.defaultOrder;
  DateTime? _customSortDate;
  bool _isChannelGridView = false;
  bool _storeMediaHistory = true;
  List<MediaHistoryEntry> _mediaHistory = [];
  Rect? _pipSourceRect;
  double _pipDevicePixelRatio = 1.0;
  DateTime? _lastSavedPositionAt;
  Map<String, String> _persistedSettings = {};

  Duration _playbackPosition = Duration.zero;
  Duration _playbackDuration = Duration.zero;
  Duration _playbackBuffer = Duration.zero;
  Future<void> Function(Duration target)? _seekCallback;

  // Getters
  List<Playlist> get playlists => _playlists;
  Playlist? get selectedPlaylist => _selectedPlaylist;
  List<ChannelGroup> get groups => _groups;
  ChannelGroup? get selectedGroup => _selectedGroup;
  List<Channel> get channels => _channels;
  Channel? get selectedChannel => _selectedChannel;
  Channel? get activePlayingChannel => _activePlayingChannel;
  Map<String, String> get persistedSettings => _persistedSettings;
  EpgProgram? get currentProgram => _currentProgram;
  List<EpgProgram> get upcomingPrograms => _upcomingPrograms;
  Map<String, EpgProgram> get liveProgramsMap => _liveProgramsMap;

  Duration get playbackPosition => _playbackPosition;
  Duration get playbackDuration => _playbackDuration;
  Duration get playbackBuffer => _playbackBuffer;

  double get playbackProgressFraction {
    if (_playbackDuration <= Duration.zero) return 0.0;
    return (_playbackPosition.inMilliseconds / _playbackDuration.inMilliseconds)
        .clamp(0.0, 1.0);
  }

  double get playbackBufferFraction {
    if (_playbackDuration <= Duration.zero) return 0.0;
    return (_playbackBuffer.inMilliseconds / _playbackDuration.inMilliseconds)
        .clamp(0.0, 1.0);
  }

  static String formatDuration(Duration d, {Duration? referenceDuration}) {
    return PlaybackClassifier.formatDuration(
      d,
      referenceDuration: referenceDuration,
    );
  }

  String get formattedPlaybackPosition =>
      formatDuration(_playbackPosition, referenceDuration: _playbackDuration);
  String get formattedPlaybackDuration => formatDuration(_playbackDuration);
  String get formattedPlaybackRemaining {
    final remaining = _playbackDuration - _playbackPosition;
    if (remaining.isNegative) {
      return _playbackDuration.inHours > 0 ? '-00:00:00' : '-00:00';
    }
    return '-${formatDuration(remaining, referenceDuration: _playbackDuration)}';
  }

  bool? _manifestIsVod;
  bool? get manifestIsVod => _manifestIsVod;

  bool get isVodStream => PlaybackClassifier.isVodStream(
    manifestIsVod: _manifestIsVod,
    playbackDuration: _playbackDuration,
    channel: _activePlayingChannel ?? _selectedChannel,
    playlist: _selectedPlaylist,
  );

  EpgProgram? getLiveProgramForChannel(Channel channel) {
    if (isPlaylistCurrentlyLocked(channel.playlistId) ||
        isSelectedPlaylistLocked) {
      return null;
    }
    if (_liveProgramsMap.isEmpty) return null;
    final tvgId = channel.tvgId?.trim().toLowerCase();
    if (tvgId != null &&
        tvgId.isNotEmpty &&
        _liveProgramsMap.containsKey(tvgId)) {
      return _liveProgramsMap[tvgId];
    }
    final name = channel.name.trim().toLowerCase();
    if (name.isNotEmpty && _liveProgramsMap.containsKey(name)) {
      return _liveProgramsMap[name];
    }
    return null;
  }

  /// Fetches and caches upcoming EPG programs for a specific [channel].
  Future<List<EpgProgram>> getUpcomingProgramsForChannel(
    Channel channel, {
    int limit = 8,
  }) async {
    if (isPlaylistCurrentlyLocked(channel.playlistId) ||
        isSelectedPlaylistLocked) {
      return const [];
    }
    final primaryKey =
        (channel.tvgId != null && channel.tvgId!.trim().isNotEmpty)
        ? channel.tvgId!.trim()
        : channel.name.trim();
    if (primaryKey.isEmpty) return const [];

    final cacheKey =
        '${primaryKey.toLowerCase()}|${channel.name.trim().toLowerCase()}|$limit';
    final cached = _channelEpgCache[cacheKey];
    if (cached != null) return cached;

    try {
      var programs = await _db.getUpcomingPrograms(primaryKey, limit: limit);
      if (programs.isEmpty &&
          channel.name.trim().isNotEmpty &&
          channel.name.trim() != primaryKey) {
        programs = await _db.getUpcomingPrograms(
          channel.name.trim(),
          limit: limit,
        );
      }
      _channelEpgCache[cacheKey] = programs;
      return programs;
    } catch (_) {
      return const [];
    }
  }

  bool get isEpgSyncing => _isEpgSyncing;
  bool get isPlaylistSyncing => _isPlaylistSyncing;
  bool get isEpgOverlayVisible => _isEpgOverlayVisible;
  bool get showBottomChannelList => _showBottomChannelList;
  bool get isFavoritesOnly => _isFavoritesOnly;
  TvContentFilter get contentFilter => _contentFilter;
  String get searchQuery => _searchQuery;
  ChannelSearchFilters get searchFilters => _searchFilters;
  ChannelFilterOptions get availableFilterOptions => _availableFilterOptions;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;

  TvViewMode get viewMode => _viewMode;
  VideoScaleMode get scaleMode => _scaleMode;
  double get volume => _volume;
  bool get isMuted => _isMuted;
  bool get isPlaying => _isPlaying;
  bool get isPipMode => _isPipMode;
  bool get isSystemPip => _isSystemPip;
  bool get isDesktopPip => _isDesktopPip;
  Player? get activePlayer => _activePlayer;
  int get bufferSizeBytes => _bufferSizeBytes;
  double get playbackRate => _playbackRate;
  MobilePlayerEngine get mobilePlayerEngine => _mobilePlayerEngine;
  AudioOutputMode get audioOutputMode => _audioOutputMode;
  AudioEnhancementMode get audioEnhancementMode => _audioEnhancementMode;
  AndroidAudioCapabilities get audioCapabilities => _audioCapabilities;
  bool get hardwareDecoding => _hardwareDecoding;
  bool get mobileGesturesEnabled =>
      AppPlatform.isAndroidTV ? false : _mobileGesturesEnabled;
  int get osdTimeoutSeconds => _osdTimeoutSeconds;
  bool get autoPipOnBack => AppPlatform.isAndroidTV ? false : _autoPipOnBack;
  bool get pipEnabled => AppPlatform.isAndroidTV ? false : _pipEnabled;
  bool get showChannelNumbers => _showChannelNumbers;
  bool get keepScreenAwake => _keepScreenAwake;
  bool get hasParentalPin => _parentalPin != null && _parentalPin!.length == 4;
  bool get useBiometricForLock => _useBiometricForLock;
  bool get hasAnyLockedPlaylists => _lockedPlaylistIds.isNotEmpty;
  bool get autoCheckUpdates => _autoCheckUpdates;
  bool get betaUpdatesEnabled => _betaUpdatesEnabled;
  bool get isCheckingUpdate => _isCheckingUpdate;
  AppUpdateInfo? get availableUpdate => _availableUpdate;
  String get appVersion => _appVersion;
  ChannelSortMode get channelSortMode => _channelSortMode;
  DateTime? get customSortDate => _customSortDate;
  bool get isChannelGridView => _isChannelGridView;
  bool get storeMediaHistory => _storeMediaHistory;
  List<MediaHistoryEntry> get mediaHistory =>
      _storeMediaHistory ? List.unmodifiable(_mediaHistory) : const [];
  MediaHistoryEntry? get lastPlayedMedia =>
      _storeMediaHistory && _mediaHistory.isNotEmpty
      ? _mediaHistory.first
      : null;

  bool isPlaylistLocked(int? playlistId) =>
      playlistId != null && _lockedPlaylistIds.contains(playlistId);

  bool isPlaylistCurrentlyLocked(int? playlistId) =>
      isPlaylistLocked(playlistId) &&
      !_sessionUnlockedPlaylistIds.contains(playlistId);

  bool get isSelectedPlaylistLocked =>
      isPlaylistCurrentlyLocked(_selectedPlaylist?.id);

  bool verifyParentalPin(String pin) =>
      _parentalPin != null && _parentalPin == pin;

  /// Returns (numerator, denominator) for native OS PiP window aspect ratio
  (int, int) getAspectRatioForScaleMode() {
    switch (_scaleMode) {
      case VideoScaleMode.fourThree:
        return (4, 3);
      case VideoScaleMode.sixteenNine:
      case VideoScaleMode.contain:
      case VideoScaleMode.cover:
      case VideoScaleMode.fitWidth:
      case VideoScaleMode.fitHeight:
        return (16, 9);
    }
  }

  /// Triggers system-wide Picture-in-Picture on Android (floating outside app over other apps),
  /// or Desktop Picture-in-Picture on macOS / Windows / Linux (always-on-top compact window over other apps).
  Future<void> enterSystemPip({BuildContext? context}) async {
    if (AppPlatform.isAndroidTV || !_pipEnabled) return;
    if (_activePlayingChannel == null || !_isPlaying) return;

    // On Desktop (macOS, Windows, Linux), enter true OS-level floating PiP window
    // that stays strictly over other apps using window_manager setAlwaysOnTop
    if (AppPlatform.isDesktop) {
      final ratio = getAspectRatioForScaleMode();
      await toggleDesktopPip(aspectRatio: ratio);
      return;
    }

    final supported = await SystemPipService.isPipSupported();
    if (supported) {
      // Check whether Android OS Special App Access -> Picture-in-Picture is permitted
      final allowed = await SystemPipService.isPipAllowed();
      if (!allowed) {
        if (context != null && context.mounted) {
          final openSettings = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: TvTheme.surfaceElevated,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              title: const Row(
                children: [
                  Icon(
                    Icons.picture_in_picture_rounded,
                    color: TvTheme.primaryAccent,
                  ),
                  SizedBox(width: 10),
                  Text(
                    'Enable Picture-in-Picture',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              content: const Text(
                'To display video while using other apps, please allow Picture-in-Picture permission for TiviPlayer in Android Settings.',
                style: TextStyle(color: Colors.white70, fontSize: 14),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text(
                    'Cancel',
                    style: TextStyle(color: Colors.white60),
                  ),
                ),
                FilledButton.icon(
                  onPressed: () => Navigator.pop(ctx, true),
                  icon: const Icon(Icons.settings_rounded, size: 18),
                  label: const Text('Open Settings'),
                  style: FilledButton.styleFrom(
                    backgroundColor: TvTheme.primary,
                  ),
                ),
              ],
            ),
          );
          if (openSettings == true) {
            await SystemPipService.openPipSettings();
          }
        }
        return;
      }

      final ratio = getAspectRatioForScaleMode();
      final ok = await SystemPipService.enterPip(
        numerator: ratio.$1,
        denominator: ratio.$2,
        isPlaying: _isPlaying,
        sourceRect: _pipSourceRect,
        devicePixelRatio: _pipDevicePixelRatio,
      );
      if (ok) {
        _isPipMode = false;
        notifyListeners();
      } else {
        togglePipMode();
      }
    } else {
      togglePipMode();
    }
  }

  /// Updates the on-screen video rectangle used by Android PiP `sourceRectHint`
  /// so entering/exiting PiP smoothly morphs like YouTube.
  void updatePipSourceRect(Rect? rect, {double devicePixelRatio = 1.0}) {
    if (rect == null || rect.isEmpty) return;
    final changed =
        _pipSourceRect == null ||
        (_pipSourceRect!.left - rect.left).abs() > 2.0 ||
        (_pipSourceRect!.top - rect.top).abs() > 2.0 ||
        (_pipSourceRect!.width - rect.width).abs() > 2.0 ||
        (_pipSourceRect!.height - rect.height).abs() > 2.0 ||
        (_pipDevicePixelRatio - devicePixelRatio).abs() > 0.05;
    if (!changed) return;
    _pipSourceRect = rect;
    _pipDevicePixelRatio = devicePixelRatio > 0 ? devicePixelRatio : 1.0;
    if (AppPlatform.isAndroid &&
        !AppPlatform.isAndroidTV &&
        _pipEnabled &&
        _activePlayingChannel != null &&
        _isPlaying) {
      final ratio = getAspectRatioForScaleMode();
      SystemPipService.setAutoEnterPip(
        true,
        numerator: ratio.$1,
        denominator: ratio.$2,
        isPlaying: _isPlaying,
        sourceRect: _pipSourceRect,
        devicePixelRatio: _pipDevicePixelRatio,
      );
    }
  }

  void _updateNativePipAutoEnter() {
    final shouldKeepAwake = _activePlayingChannel != null && _isPlaying;
    ScreenWakeService.keepScreenOn(shouldKeepAwake);

    if (shouldKeepAwake &&
        _pipEnabled &&
        _autoPipOnBack &&
        !AppPlatform.isAndroidTV) {
      final ratio = getAspectRatioForScaleMode();
      SystemPipService.setAutoEnterPip(
        true,
        numerator: ratio.$1,
        denominator: ratio.$2,
        isPlaying: _isPlaying,
        sourceRect: _pipSourceRect,
        devicePixelRatio: _pipDevicePixelRatio,
      );
    } else {
      SystemPipService.setAutoEnterPip(false, isPlaying: _isPlaying);
    }
  }

  void enterInAppPip() {
    if (_activePlayingChannel == null || !_isPlaying) return;
    _isPipMode = true;
    _isEpgOverlayVisible = true;
    _updateNativePipAutoEnter();
    notifyListeners();
  }

  void togglePipMode() {
    _isPipMode = !_isPipMode;
    notifyListeners();
  }

  void setPipMode(bool val) {
    _isPipMode = val;
    notifyListeners();
  }

  /// Enters Desktop Picture-in-Picture mode (resizes window & floats over other apps)
  Future<void> enterDesktopPip({(int, int)? aspectRatio}) async {
    final ratio = aspectRatio ?? getAspectRatioForScaleMode();
    final ok = await DesktopPipService.enterPip(aspectRatio: ratio);
    if (ok) {
      _isDesktopPip = true;
      _isPipMode = false;
      notifyListeners();
    }
  }

  /// Exits Desktop Picture-in-Picture mode (restores window bounds & removes always-on-top)
  Future<void> exitDesktopPip() async {
    final ok = await DesktopPipService.exitPip();
    if (ok) {
      _isDesktopPip = false;
      notifyListeners();
    }
  }

  /// Toggles Desktop Picture-in-Picture mode
  Future<void> toggleDesktopPip({(int, int)? aspectRatio}) async {
    if (_isDesktopPip) {
      await exitDesktopPip();
    } else {
      await enterDesktopPip(aspectRatio: aspectRatio);
    }
  }

  void _onDesktopPipChanged() {
    if (_isDesktopPip != DesktopPipService.isInPip) {
      _isDesktopPip = DesktopPipService.isInPip;
      notifyListeners();
    }
  }

  void Function(double rate)? _playbackRateCallback;
  void Function(double volume, bool isMuted)? _volumeCallback;

  void registerPlayer(Player? player) {
    _activePlayer = player;
  }

  void registerPlaybackRateCallback(void Function(double rate)? cb) {
    _playbackRateCallback = cb;
  }

  void registerVolumeCallback(void Function(double volume, bool isMuted)? cb) {
    _volumeCallback = cb;
  }

  void registerSeekCallback(Future<void> Function(Duration target)? cb) {
    _seekCallback = cb;
  }

  void updatePlaybackProgress({
    required Duration position,
    required Duration duration,
    Duration? buffer,
  }) {
    bool notify = false;
    final previousDuration = _playbackDuration;
    if (_playbackDuration != duration) {
      _playbackDuration = duration;
      notify = true;
      if (_activePlayingChannel != null &&
          duration > Duration.zero &&
          (previousDuration <= Duration.zero ||
              (previousDuration - duration).abs() >=
                  const Duration(seconds: 2))) {
        _syncMediaNotification();
      }
    }
    if ((_playbackPosition - position).abs() >=
            const Duration(milliseconds: 300) ||
        position == Duration.zero) {
      _playbackPosition = position;
      notify = true;
    }
    if (buffer != null && _playbackBuffer != buffer) {
      _playbackBuffer = buffer;
      notify = true;
    }
    if (notify) {
      notifyListeners();
    }

    // Persist VOD playback timestamp periodically so playback can resume later
    final activeCh = _activePlayingChannel;
    if (_storeMediaHistory &&
        activeCh != null &&
        isVodStream &&
        duration > const Duration(seconds: 15)) {
      if (position >= duration - const Duration(seconds: 10)) {
        _db.clearPlaybackPosition(activeCh.streamUrl).ignore();
        _db
            .updateMediaHistoryPosition(
              activeCh.streamUrl,
              0,
              duration.inMilliseconds,
            )
            .ignore();
      } else if (position > const Duration(seconds: 3)) {
        final now = DateTime.now();
        if (_lastSavedPositionAt == null ||
            now.difference(_lastSavedPositionAt!) >=
                const Duration(seconds: 3)) {
          _lastSavedPositionAt = now;
          _persistPosition(activeCh, position, duration);
        }
      }
    }
  }

  void _persistPosition(Channel channel, Duration position, Duration duration) {
    if (!_storeMediaHistory) return;
    _db
        .savePlaybackPosition(
          channel.streamUrl,
          position.inMilliseconds,
          duration.inMilliseconds,
        )
        .ignore();
    _db
        .updateMediaHistoryPosition(
          channel.streamUrl,
          position.inMilliseconds,
          duration.inMilliseconds,
        )
        .ignore();
  }

  /// Flushes the current VOD timestamp immediately (e.g., on pause, background, or channel switch).
  void flushPlaybackPosition() {
    if (!_storeMediaHistory) return;
    final activeCh = _activePlayingChannel;
    if (activeCh == null || !isVodStream) return;
    if (_playbackDuration <= const Duration(seconds: 15)) return;
    if (_playbackPosition >= _playbackDuration - const Duration(seconds: 10)) {
      _db.clearPlaybackPosition(activeCh.streamUrl).ignore();
      _db
          .updateMediaHistoryPosition(
            activeCh.streamUrl,
            0,
            _playbackDuration.inMilliseconds,
          )
          .ignore();
      return;
    }
    if (_playbackPosition > const Duration(seconds: 3)) {
      _lastSavedPositionAt = DateTime.now();
      _persistPosition(activeCh, _playbackPosition, _playbackDuration);
    }
  }

  Future<Duration?> getSavedPlaybackPosition(String streamUrl) async {
    if (!_storeMediaHistory) return null;
    try {
      return await _db.getPlaybackPosition(streamUrl);
    } catch (_) {
      return null;
    }
  }

  void setManifestStreamType({required bool isVod, Duration? probedDuration}) {
    bool notify = false;
    if (_manifestIsVod != isVod) {
      _manifestIsVod = isVod;
      notify = true;
    }
    if (isVod) {
      if (probedDuration != null && probedDuration > Duration.zero) {
        if (_playbackDuration == Duration.zero) {
          _playbackDuration = probedDuration;
          notify = true;
        }
      }
    } else {
      if (_playbackDuration > Duration.zero) {
        _playbackDuration = Duration.zero;
        notify = true;
      }
    }
    if (notify) {
      notifyListeners();
    }
  }

  void resetPlaybackProgress() {
    _playbackPosition = Duration.zero;
    _playbackDuration = Duration.zero;
    _playbackBuffer = Duration.zero;
    _manifestIsVod = null;
    notifyListeners();
  }

  Future<void> seekTo(Duration targetPosition) async {
    var target = targetPosition;
    if (target < Duration.zero) target = Duration.zero;
    if (_playbackDuration > Duration.zero && target > _playbackDuration) {
      target = _playbackDuration;
    }
    _playbackPosition = target;
    MediaNotificationService.instance
        .updatePosition(
          positionMs: target.inMilliseconds,
          durationMs: _playbackDuration.inMilliseconds,
        )
        .ignore();
    notifyListeners();

    if (_seekCallback != null) {
      await _seekCallback!(target);
    } else if (_activePlayer != null) {
      await _activePlayer!.seek(target);
    }
  }

  Future<void> seekRelative(Duration delta) async {
    final target = _playbackPosition + delta;
    await seekTo(target);
  }

  void _saveCurrentPlaybackState() {
    final updates = <String, String>{};
    if (_storeMediaHistory && _activePlayingChannel != null) {
      final ch = _activePlayingChannel!;
      if (ch.id != null) {
        updates['last_channel_id'] = ch.id.toString();
      }
      updates['last_channel_name'] = ch.name;
      updates['last_channel_stream_url'] = ch.streamUrl;

      if (_selectedPlaylist?.id != null) {
        final pid = _selectedPlaylist!.id!;
        updates['last_playlist_id'] = pid.toString();
        updates['last_playlist_name'] = _selectedPlaylist!.name;
        updates['last_playlist_url'] = _selectedPlaylist!.url;

        if (ch.id != null) {
          updates['playlist_${pid}_last_channel_id'] = ch.id.toString();
        }
        updates['playlist_${pid}_last_channel_name'] = ch.name;
        updates['playlist_${pid}_last_channel_stream_url'] = ch.streamUrl;

        if (_isFavoritesOnly) {
          updates['playlist_${pid}_is_favorites_only'] = '1';
          if (ch.id != null) {
            updates['playlist_${pid}_fav_last_channel_id'] = ch.id.toString();
          }
        } else {
          updates['playlist_${pid}_is_favorites_only'] = '0';
        }

        if (_selectedGroup?.id != null) {
          final gid = _selectedGroup!.id!;
          updates['last_group_id'] = gid.toString();
          updates['last_group_name'] = _selectedGroup!.name;

          updates['playlist_${pid}_last_group_id'] = gid.toString();
          updates['playlist_${pid}_last_group_name'] = _selectedGroup!.name;

          if (ch.id != null) {
            updates['group_${gid}_last_channel_id'] = ch.id.toString();
          }
          updates['group_${gid}_last_channel_name'] = ch.name;
          updates['group_${gid}_last_channel_stream_url'] = ch.streamUrl;
        }
      }
    }

    updates['is_favorites_only'] = _isFavoritesOnly ? '1' : '0';
    updates['video_scale_mode'] = _scaleMode.name;
    updates['volume'] = _volume.toString();
    updates['is_muted'] = _isMuted ? '1' : '0';
    updates['buffer_size_bytes'] = _bufferSizeBytes.toString();
    updates['view_mode'] = _viewMode.name;
    updates['playback_rate'] = _playbackRate.toString();

    _persistedSettings.addAll(updates);
    _db.saveSettings(updates).catchError((e) {
      debugPrint('[TvStateProvider] Failed to persist playback state: $e');
    });
  }

  void setBufferSize(int bytes) {
    _bufferSizeBytes = bytes;
    _persistedSettings['buffer_size_bytes'] = bytes.toString();
    _db.saveSetting('buffer_size_bytes', bytes.toString()).ignore();
    notifyListeners();
  }

  void setPlaybackRate(double rate) {
    _playbackRate = rate;
    _activePlayer?.setRate(rate);
    _playbackRateCallback?.call(rate);
    _persistedSettings['playback_rate'] = rate.toString();
    _db.saveSetting('playback_rate', rate.toString()).ignore();
    notifyListeners();
  }

  void setScaleMode(VideoScaleMode mode) {
    _scaleMode = mode;
    _updateNativePipAutoEnter();
    _persistedSettings['video_scale_mode'] = mode.name;
    _db.saveSetting('video_scale_mode', mode.name).ignore();
    notifyListeners();
  }

  void setMobilePlayerEngine(MobilePlayerEngine engine) {
    if (_mobilePlayerEngine == engine) return;
    _mobilePlayerEngine = engine;
    _persistedSettings['mobile_player_engine'] = engine.name;
    _db.saveSetting('mobile_player_engine', engine.name).ignore();
    notifyListeners();
  }

  void setAudioOutputMode(AudioOutputMode mode) {
    if (_audioOutputMode == mode) return;
    _audioOutputMode = mode;
    _persistedSettings['audio_output_mode'] = mode.name;
    _db.saveSetting('audio_output_mode', mode.name).ignore();
    notifyListeners();
  }

  void setAudioEnhancementMode(AudioEnhancementMode mode) {
    if (_audioEnhancementMode == mode) return;
    _audioEnhancementMode = mode;
    _persistedSettings['audio_enhancement_mode'] = mode.name;
    _db.saveSetting('audio_enhancement_mode', mode.name).ignore();
    notifyListeners();
  }

  void _onAudioCapabilitiesChanged(AndroidAudioCapabilities caps) {
    _audioCapabilities = caps;
    notifyListeners();
  }

  Future<void> refreshAudioCapabilities({bool forceRefresh = false}) async {
    if (!AppPlatform.isAndroid) return;
    final caps = await AudioCapabilityService.getCapabilities(
      forceRefresh: forceRefresh,
    );
    _audioCapabilities = caps;
    notifyListeners();
  }

  void setHardwareDecoding(bool enabled) {
    _hardwareDecoding = enabled;
    _persistedSettings['hardware_decoding'] = enabled ? '1' : '0';
    _db.saveSetting('hardware_decoding', enabled ? '1' : '0').ignore();
    notifyListeners();
  }

  void setMobileGesturesEnabled(bool enabled) {
    _mobileGesturesEnabled = enabled;
    _persistedSettings['mobile_gestures_enabled'] = enabled ? '1' : '0';
    _db.saveSetting('mobile_gestures_enabled', enabled ? '1' : '0').ignore();
    notifyListeners();
  }

  void setOsdTimeoutSeconds(int seconds) {
    _osdTimeoutSeconds = seconds.clamp(2, 15);
    _persistedSettings['osd_timeout_seconds'] = _osdTimeoutSeconds.toString();
    _db
        .saveSetting('osd_timeout_seconds', _osdTimeoutSeconds.toString())
        .ignore();
    notifyListeners();
  }

  void setAutoPipOnBack(bool enabled) {
    _autoPipOnBack = enabled;
    _updateNativePipAutoEnter();
    _persistedSettings['auto_pip_on_back'] = enabled ? '1' : '0';
    _db.saveSetting('auto_pip_on_back', enabled ? '1' : '0').ignore();
    notifyListeners();
  }

  void setPipEnabled(bool enabled) {
    _pipEnabled = enabled;
    if (!enabled) {
      _isPipMode = false;
      if (_isDesktopPip && AppPlatform.isDesktop) {
        toggleDesktopPip().ignore();
      }
    }
    _updateNativePipAutoEnter();
    _persistedSettings['pip_enabled'] = enabled ? '1' : '0';
    _db.saveSetting('pip_enabled', enabled ? '1' : '0').ignore();
    notifyListeners();
  }

  void setShowChannelNumbers(bool show) {
    _showChannelNumbers = show;
    _persistedSettings['show_channel_numbers'] = show ? '1' : '0';
    _db.saveSetting('show_channel_numbers', show ? '1' : '0').ignore();
    notifyListeners();
  }

  void setKeepScreenAwake(bool keep) {
    _keepScreenAwake = keep;
    _persistedSettings['keep_screen_awake'] = keep ? '1' : '0';
    _db.saveSetting('keep_screen_awake', keep ? '1' : '0').ignore();
    ScreenWakeService.keepScreenOn(keep && _isPlaying);
    notifyListeners();
  }

  void setParentalPin(String? pin) {
    _parentalPin = (pin != null && pin.isNotEmpty) ? pin : null;
    if (_parentalPin != null) {
      _persistedSettings['parental_pin'] = _parentalPin!;
      _db.saveSetting('parental_pin', _parentalPin!).ignore();
    } else {
      _persistedSettings.remove('parental_pin');
      _db.saveSetting('parental_pin', '').ignore();
    }
    notifyListeners();
  }

  void setUseBiometricForLock(bool enabled) {
    _useBiometricForLock = enabled;
    _persistedSettings['parental_use_biometric'] = enabled ? '1' : '0';
    _db.saveSetting('parental_use_biometric', enabled ? '1' : '0').ignore();
    notifyListeners();
  }

  void setChannelSortMode(ChannelSortMode mode) {
    if (_channelSortMode == mode && mode != ChannelSortMode.customDate) return;
    _channelSortMode = mode;
    _persistedSettings['channel_sort_mode'] = mode.name;
    _db.saveSetting('channel_sort_mode', mode.name).ignore();
    _applyChannelSort();
    notifyListeners();
  }

  void setCustomSortDate(DateTime? date) {
    _customSortDate = date;
    if (date != null) {
      _channelSortMode = ChannelSortMode.customDate;
      _persistedSettings['channel_sort_mode'] = _channelSortMode.name;
      _persistedSettings['custom_sort_date'] = date.toIso8601String();
      _db.saveSettings({
        'channel_sort_mode': _channelSortMode.name,
        'custom_sort_date': date.toIso8601String(),
      }).ignore();
    }
    _applyChannelSort();
    notifyListeners();
  }

  void toggleChannelGridView() {
    _isChannelGridView = !_isChannelGridView;
    _persistedSettings['is_channel_grid_view'] = _isChannelGridView ? '1' : '0';
    _db
        .saveSetting('is_channel_grid_view', _isChannelGridView ? '1' : '0')
        .ignore();
    notifyListeners();
  }

  void _applyChannelSort() {
    switch (_channelSortMode) {
      case ChannelSortMode.defaultOrder:
        _channels.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
        break;
      case ChannelSortMode.nameAsc:
        _channels.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
        break;
      case ChannelSortMode.nameDesc:
        _channels.sort(
          (a, b) => b.name.toLowerCase().compareTo(a.name.toLowerCase()),
        );
        break;
      case ChannelSortMode.numberAsc:
        _channels.sort((a, b) => a.channelNumber.compareTo(b.channelNumber));
        break;
      case ChannelSortMode.newestFirst:
        _channels.sort((a, b) {
          final da = a.addedDate;
          final db = b.addedDate;
          if (da == null && db == null) {
            return a.sortOrder.compareTo(b.sortOrder);
          }
          if (da == null) return 1;
          if (db == null) return -1;
          final cmp = db.compareTo(da);
          return cmp != 0 ? cmp : a.sortOrder.compareTo(b.sortOrder);
        });
        break;
      case ChannelSortMode.oldestFirst:
        _channels.sort((a, b) {
          final da = a.addedDate;
          final db = b.addedDate;
          if (da == null && db == null) {
            return a.sortOrder.compareTo(b.sortOrder);
          }
          if (da == null) return 1;
          if (db == null) return -1;
          final cmp = da.compareTo(db);
          return cmp != 0 ? cmp : a.sortOrder.compareTo(b.sortOrder);
        });
        break;
      case ChannelSortMode.yearDesc:
        _channels.sort((a, b) {
          final ya = ChannelFilterHelper.extractYear(a);
          final yb = ChannelFilterHelper.extractYear(b);
          if (ya == null && yb == null) {
            return a.sortOrder.compareTo(b.sortOrder);
          }
          if (ya == null) return 1;
          if (yb == null) return -1;
          final cmp = yb.compareTo(ya);
          return cmp != 0
              ? cmp
              : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        break;
      case ChannelSortMode.yearAsc:
        _channels.sort((a, b) {
          final ya = ChannelFilterHelper.extractYear(a);
          final yb = ChannelFilterHelper.extractYear(b);
          if (ya == null && yb == null) {
            return a.sortOrder.compareTo(b.sortOrder);
          }
          if (ya == null) return 1;
          if (yb == null) return -1;
          final cmp = ya.compareTo(yb);
          return cmp != 0
              ? cmp
              : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        break;
      case ChannelSortMode.qualityDesc:
        _channels.sort((a, b) {
          final qa = ChannelFilterHelper.qualityRank(a);
          final qb = ChannelFilterHelper.qualityRank(b);
          final cmp = qb.compareTo(qa);
          return cmp != 0
              ? cmp
              : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        break;
      case ChannelSortMode.durationDesc:
        _channels.sort((a, b) {
          final da = a.durationSeconds ?? -1;
          final db = b.durationSeconds ?? -1;
          if (da <= 0 && db <= 0) return a.sortOrder.compareTo(b.sortOrder);
          if (da <= 0) return 1;
          if (db <= 0) return -1;
          final cmp = db.compareTo(da);
          return cmp != 0
              ? cmp
              : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        break;
      case ChannelSortMode.durationAsc:
        _channels.sort((a, b) {
          final da = a.durationSeconds ?? -1;
          final db = b.durationSeconds ?? -1;
          if (da <= 0 && db <= 0) return a.sortOrder.compareTo(b.sortOrder);
          if (da <= 0) return 1;
          if (db <= 0) return -1;
          final cmp = da.compareTo(db);
          return cmp != 0
              ? cmp
              : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        break;
      case ChannelSortMode.favoritesFirst:
        _channels.sort((a, b) {
          if (a.isFavorite != b.isFavorite) {
            return a.isFavorite ? -1 : 1;
          }
          return a.sortOrder.compareTo(b.sortOrder);
        });
        break;
      case ChannelSortMode.groupAsc:
        _channels.sort((a, b) {
          final ga = (a.groupName ?? '').toLowerCase();
          final gb = (b.groupName ?? '').toLowerCase();
          final cmp = ga.compareTo(gb);
          return cmp != 0
              ? cmp
              : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        break;
      case ChannelSortMode.customDate:
        final target = _customSortDate;
        if (target == null) {
          _channels.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
          break;
        }
        final targetDay = DateTime(target.year, target.month, target.day);
        _channels.sort((a, b) {
          final da = a.addedDate;
          final db = b.addedDate;
          if (da == null && db == null) {
            return a.sortOrder.compareTo(b.sortOrder);
          }
          if (da == null) return 1;
          if (db == null) return -1;
          final aDay = DateTime(da.year, da.month, da.day);
          final bDay = DateTime(db.year, db.month, db.day);
          final aExact = aDay == targetDay;
          final bExact = bDay == targetDay;
          if (aExact != bExact) return aExact ? -1 : 1;
          final aDiff = aDay.difference(targetDay).abs();
          final bDiff = bDay.difference(targetDay).abs();
          final cmp = aDiff.compareTo(bDiff);
          return cmp != 0 ? cmp : b.addedDate!.compareTo(a.addedDate!);
        });
        break;
    }
  }

  void setAutoCheckUpdates(bool enabled) {
    _autoCheckUpdates = enabled;
    _persistedSettings['auto_check_updates'] = enabled ? '1' : '0';
    _db.saveSetting('auto_check_updates', enabled ? '1' : '0').ignore();
    notifyListeners();
  }

  void setBetaUpdatesEnabled(bool enabled) {
    if (_betaUpdatesEnabled == enabled) return;
    _betaUpdatesEnabled = enabled;
    if (_availableUpdate != null &&
        !_availableUpdate!.hasUpdateFor(includeBeta: enabled)) {
      _availableUpdate = null;
    }
    _persistedSettings['beta_updates_enabled'] = enabled ? '1' : '0';
    _db.saveSetting('beta_updates_enabled', enabled ? '1' : '0').ignore();
    notifyListeners();
  }

  void setStoreMediaHistory(bool enabled) {
    if (_storeMediaHistory == enabled) return;
    _storeMediaHistory = enabled;
    _persistedSettings['store_media_history'] = enabled ? '1' : '0';
    _db.saveSetting('store_media_history', enabled ? '1' : '0').ignore();
    if (enabled) {
      refreshMediaHistory().ignore();
      if (_activePlayingChannel != null) {
        _recordMediaHistory(_activePlayingChannel!, incrementPlayCount: false);
        flushPlaybackPosition();
        _saveCurrentPlaybackState();
      }
    }
    notifyListeners();
  }

  Future<void> refreshMediaHistory({int limit = 50}) async {
    try {
      _mediaHistory = await _db.getMediaHistory(limit: limit);
      notifyListeners();
    } catch (_) {}
  }

  Future<void> removeMediaHistoryEntry(String streamUrl) async {
    try {
      await _db.deleteMediaHistoryEntry(streamUrl);
      _mediaHistory = _mediaHistory
          .where((e) => e.streamUrl != streamUrl)
          .toList();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> clearMediaHistory() async {
    try {
      await _db.clearMediaHistory();
      _mediaHistory = [];
      _persistedSettings.removeWhere(
        (key, _) =>
            key.startsWith('last_channel_') ||
            key.contains('_last_channel_') ||
            key.startsWith('last_group_') ||
            key.contains('_last_group_') ||
            key.startsWith('last_playlist_'),
      );
      notifyListeners();
    } catch (_) {}
  }

  void _recordMediaHistory(Channel channel, {bool incrementPlayCount = true}) {
    if (!_storeMediaHistory) return;
    final isVod = PlaybackClassifier.isVodStream(
      channel: channel,
      playlist: _selectedPlaylist,
      manifestIsVod: _manifestIsVod,
      playbackDuration: _playbackDuration,
    );
    _db
        .upsertMediaHistory(
          streamUrl: channel.streamUrl,
          channelId: channel.id,
          playlistId: channel.playlistId,
          groupId: _selectedGroup?.id ?? channel.groupId,
          channelName: channel.name,
          channelLogo: channel.logoUrl,
          groupName: _selectedGroup?.name,
          isVod: isVod,
          incrementPlayCount: incrementPlayCount,
        )
        .then((_) => refreshMediaHistory())
        .ignore();
  }

  Future<AppUpdateInfo?> checkForAppUpdates({bool silent = false}) async {
    if (_isCheckingUpdate) return _availableUpdate;
    _isCheckingUpdate = true;
    if (!silent) notifyListeners();
    try {
      _appVersion = await AppUpdateService.getCurrentVersion();
      final info = await AppUpdateService.checkForUpdate(
        includeBeta: _betaUpdatesEnabled,
      );
      if (info != null && info.hasUpdateFor(includeBeta: _betaUpdatesEnabled)) {
        _availableUpdate = info;
      } else {
        _availableUpdate = null;
      }
      return _availableUpdate;
    } catch (_) {
      return null;
    } finally {
      _isCheckingUpdate = false;
      notifyListeners();
    }
  }

  void setPlaylistLocked(int playlistId, bool lock) {
    if (lock) {
      _lockedPlaylistIds.add(playlistId);
      _sessionUnlockedPlaylistIds.remove(playlistId);
      if (_selectedPlaylist?.id == playlistId) {
        _isPlaying = false;
        _currentProgram = null;
        _upcomingPrograms = [];
        _showBottomChannelList = false;
      }
    } else {
      _lockedPlaylistIds.remove(playlistId);
      _sessionUnlockedPlaylistIds.remove(playlistId);
    }
    final encoded = _lockedPlaylistIds.join(',');
    _persistedSettings['locked_playlist_ids'] = encoded;
    _db.saveSetting('locked_playlist_ids', encoded).ignore();
    notifyListeners();
  }

  void markPlaylistUnlocked(int playlistId) {
    _sessionUnlockedPlaylistIds.add(playlistId);
    if (_selectedPlaylist?.id == playlistId && _selectedChannel != null) {
      _loadEpgForSelectedChannel();
    }
    notifyListeners();
  }

  void lockAllPlaylists() {
    _sessionUnlockedPlaylistIds.clear();
    if (isPlaylistCurrentlyLocked(_selectedPlaylist?.id)) {
      _isPlaying = false;
      _currentProgram = null;
      _upcomingPrograms = [];
      _showBottomChannelList = false;
    }
    notifyListeners();
  }

  TvStateProvider() {
    StreamRecordingService.instance.activeRecordingsCount.addListener(
      notifyListeners,
    );
    StreamRecordingService.instance.activeBytesProgress.addListener(
      notifyListeners,
    );
    if (AppPlatform.isDesktop) {
      DesktopPipService.isPipNotifier.addListener(_onDesktopPipChanged);
    }
    if (AppPlatform.isMacOS) {
      MediaControlService.setHandler(_handleNativeMediaCommand);
    }
    _epgRefreshTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _loadLivePrograms(),
    );
    _epgAutoSyncTimer = Timer.periodic(
      const Duration(hours: 6),
      (_) => autoSyncEpgIfNeeded().ignore(),
    );
  }

  @override
  void dispose() {
    ScreenWakeService.releaseWakeLock();
    AudioCapabilityService.removeCapabilitiesListener(
      _onAudioCapabilitiesChanged,
    );
    _epgRefreshTimer?.cancel();
    _epgAutoSyncTimer?.cancel();
    RecordingScheduler.instance.dispose();
    StreamRecordingService.instance.activeRecordingsCount.removeListener(
      notifyListeners,
    );
    StreamRecordingService.instance.activeBytesProgress.removeListener(
      notifyListeners,
    );
    if (AppPlatform.isDesktop) {
      DesktopPipService.isPipNotifier.removeListener(_onDesktopPipChanged);
    }
    if (AppPlatform.isMacOS) {
      MediaControlService.setHandler(null);
      MediaControlService.updateNowPlaying(active: false);
    }
    super.dispose();
  }

  Future<void> initialize() async {
    _isLoading = true;
    notifyListeners();

    try {
      SystemPipService.initialize(
        onPipChanged: (inPip) {
          _isSystemPip = inPip;
          if (inPip) {
            _hadInAppPipBeforeSystemPip = _isPipMode;
            _isPipMode = false;
          } else {
            if (_hadInAppPipBeforeSystemPip && _activePlayingChannel != null) {
              _isPipMode = true;
            }
            _hadInAppPipBeforeSystemPip = false;
            _updateNativePipAutoEnter();
          }
          notifyListeners();
        },
        onTogglePlayPause: () {
          togglePlayPause();
        },
        onNextChannel: () {
          playNextChannel();
        },
        onRewind5: () {
          seekRelative(const Duration(seconds: -5));
        },
        onForward5: () {
          seekRelative(const Duration(seconds: 5));
        },
      );
      await MediaNotificationService.instance.initialize(
        onPlay: resumePlayback,
        onPause: () {
          if (_isPlaying) {
            togglePlayPause();
          }
        },
        onTogglePlayPause: togglePlayPause,
        onRewind5: () => seekRelative(const Duration(seconds: -5)),
        onForward5: () => seekRelative(const Duration(seconds: 5)),
        onSeekTo: seekTo,
        onStop: stopPlayback,
      );
      await RecordingScheduler.instance.initialize();
      _persistedSettings = await _db.getAllSettings();

      // Restore persisted player and view settings
      if (_persistedSettings.containsKey('video_scale_mode')) {
        try {
          _scaleMode = VideoScaleMode.values.firstWhere(
            (m) => m.name == _persistedSettings['video_scale_mode'],
            orElse: () => VideoScaleMode.cover,
          );
        } catch (_) {}
      }
      if (_persistedSettings.containsKey('volume')) {
        final v = double.tryParse(_persistedSettings['volume'] ?? '');
        if (v != null) _volume = v.clamp(0.0, 1.0);
      }
      if (_persistedSettings.containsKey('is_muted')) {
        _isMuted = _persistedSettings['is_muted'] == '1';
      }
      if (_persistedSettings.containsKey('buffer_size_bytes')) {
        final b = int.tryParse(_persistedSettings['buffer_size_bytes'] ?? '');
        if (b != null && b > 0) _bufferSizeBytes = b;
      }
      if (_persistedSettings.containsKey('view_mode')) {
        try {
          _viewMode = TvViewMode.values.firstWhere(
            (v) => v.name == _persistedSettings['view_mode'],
            orElse: () => TvViewMode.quickOverlay,
          );
        } catch (_) {}
      }
      if (_persistedSettings.containsKey('playback_rate')) {
        final r = double.tryParse(_persistedSettings['playback_rate'] ?? '');
        if (r != null && r > 0) _playbackRate = r;
      }
      if (_persistedSettings.containsKey('is_favorites_only')) {
        _isFavoritesOnly = _persistedSettings['is_favorites_only'] == '1';
      }
      if (_persistedSettings.containsKey('mobile_player_engine')) {
        _mobilePlayerEngine = MobilePlayerEngine.values.firstWhere(
          (e) => e.name == _persistedSettings['mobile_player_engine'],
          orElse: () => MobilePlayerEngine.auto,
        );
      }
      if (_persistedSettings.containsKey('audio_output_mode')) {
        _audioOutputMode = AudioOutputMode.values.firstWhere(
          (e) => e.name == _persistedSettings['audio_output_mode'],
          orElse: () => AudioOutputMode.auto,
        );
      }
      if (_persistedSettings.containsKey('audio_enhancement_mode')) {
        _audioEnhancementMode = AudioEnhancementMode.values.firstWhere(
          (e) => e.name == _persistedSettings['audio_enhancement_mode'],
          orElse: () => AudioEnhancementMode.off,
        );
      }
      if (AppPlatform.isAndroid) {
        AudioCapabilityService.addCapabilitiesListener(
          _onAudioCapabilitiesChanged,
        );
        refreshAudioCapabilities().ignore();
      }
      if (_persistedSettings.containsKey('hardware_decoding')) {
        _hardwareDecoding = _persistedSettings['hardware_decoding'] != '0';
      }
      if (_persistedSettings.containsKey('mobile_gestures_enabled')) {
        _mobileGesturesEnabled =
            _persistedSettings['mobile_gestures_enabled'] != '0';
      }
      if (_persistedSettings.containsKey('osd_timeout_seconds')) {
        final t = int.tryParse(_persistedSettings['osd_timeout_seconds'] ?? '');
        if (t != null && t >= 2 && t <= 15) _osdTimeoutSeconds = t;
      }
      if (_persistedSettings.containsKey('auto_pip_on_back')) {
        _autoPipOnBack = _persistedSettings['auto_pip_on_back'] != '0';
      }
      if (_persistedSettings.containsKey('pip_enabled')) {
        _pipEnabled = _persistedSettings['pip_enabled'] != '0';
      }
      if (_persistedSettings.containsKey('show_channel_numbers')) {
        _showChannelNumbers = _persistedSettings['show_channel_numbers'] != '0';
      }
      if (_persistedSettings.containsKey('keep_screen_awake')) {
        _keepScreenAwake = _persistedSettings['keep_screen_awake'] != '0';
      }
      if (_persistedSettings.containsKey('parental_pin')) {
        final pin = _persistedSettings['parental_pin'];
        if (pin != null && pin.length == 4) _parentalPin = pin;
      }
      if (_persistedSettings.containsKey('parental_use_biometric')) {
        _useBiometricForLock =
            _persistedSettings['parental_use_biometric'] != '0';
      }
      if (_persistedSettings.containsKey('auto_check_updates')) {
        _autoCheckUpdates = _persistedSettings['auto_check_updates'] != '0';
      }
      if (_persistedSettings.containsKey('beta_updates_enabled')) {
        _betaUpdatesEnabled = _persistedSettings['beta_updates_enabled'] == '1';
      }
      if (_persistedSettings.containsKey('store_media_history')) {
        _storeMediaHistory = _persistedSettings['store_media_history'] != '0';
      }
      if (_storeMediaHistory) {
        refreshMediaHistory().ignore();
      }
      if (_persistedSettings.containsKey('channel_sort_mode')) {
        _channelSortMode = ChannelSortMode.values.firstWhere(
          (m) => m.name == _persistedSettings['channel_sort_mode'],
          orElse: () => ChannelSortMode.defaultOrder,
        );
      }
      if (_persistedSettings.containsKey('is_channel_grid_view')) {
        _isChannelGridView = _persistedSettings['is_channel_grid_view'] == '1';
      }
      AppUpdateService.getCurrentVersion().then((v) {
        _appVersion = v;
        notifyListeners();
      }).ignore();
      if (_persistedSettings.containsKey('locked_playlist_ids')) {
        final raw = _persistedSettings['locked_playlist_ids'] ?? '';
        _lockedPlaylistIds = raw
            .split(',')
            .map((e) => int.tryParse(e.trim()))
            .whereType<int>()
            .toSet();
      }

      _playlists = await _db.getPlaylists();
      for (final p in _playlists) {
        registerTrustedIptvUrl(p.url);
        registerTrustedIptvUrl(p.epgUrl);
      }

      if (_playlists.isEmpty) {
        // Automatically scaffold with rich demo channels on first run
        await loadDemoPlaylist();
      } else {
        // Locate last played playlist if persisted
        Playlist? targetPlaylist;
        final savedPidStr = _persistedSettings['last_playlist_id'];
        if (savedPidStr != null) {
          final savedPid = int.tryParse(savedPidStr);
          if (savedPid != null) {
            targetPlaylist = _playlists
                .where((p) => p.id == savedPid)
                .firstOrNull;
          }
        }
        if (targetPlaylist == null &&
            _persistedSettings.containsKey('last_playlist_url')) {
          final url = _persistedSettings['last_playlist_url'];
          targetPlaylist = _playlists.where((p) => p.url == url).firstOrNull;
        }
        if (targetPlaylist == null &&
            _persistedSettings.containsKey('last_playlist_name')) {
          final name = _persistedSettings['last_playlist_name'];
          targetPlaylist = _playlists.where((p) => p.name == name).firstOrNull;
        }

        _selectedPlaylist = targetPlaylist ?? _playlists.first;
        await _loadGroupsAndChannels(isInitialResume: true);

        // Self-heal: If existing demo playlist has deprecated dead streams (Bloomberg/France24), refresh with active streams
        final hasDeadDemoUrls = _channels.any(
          (c) =>
              c.streamUrl.contains('liveprodupmx.akamaized.net') ||
              c.streamUrl.contains('static.france24.com') ||
              c.streamUrl.contains('live-hls-web-aje.getaj.net'),
        );
        if (hasDeadDemoUrls &&
            _selectedPlaylist?.url ==
                'https://demo-iptv.internal/playlist.m3u') {
          if (_selectedPlaylist?.id != null) {
            await _db.deletePlaylist(_selectedPlaylist!.id!);
          }
          await loadDemoPlaylist();
        } else if (_channels.isNotEmpty &&
            _activePlayingChannel == null &&
            !isPlaylistCurrentlyLocked(_selectedPlaylist?.id)) {
          playChannel(_channels.first);
        } else if (isPlaylistCurrentlyLocked(_selectedPlaylist?.id)) {
          _isPlaying = false;
        }
        // Auto-sync EPG in background if missing, expired, or stale (never blocks video playback)
        autoSyncEpgIfNeeded().ignore();
      }
    } catch (e) {
      _errorMessage = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> loadDemoPlaylist() async {
    _isLoading = true;
    notifyListeners();

    try {
      final playlist = Playlist(
        name: 'Demo Public TV',
        type: PlaylistType.m3u,
        url: 'https://demo-iptv.internal/playlist.m3u',
      );

      final playlistId = await _db.insertPlaylist(playlist);
      _playlists = await _db.getPlaylists();
      _selectedPlaylist = _playlists.firstWhere((p) => p.id == playlistId);

      // Insert Demo channels & EPG
      final demoGroups = PlaylistParser.getDemoPlaylists();
      final demoEpg = PlaylistParser.generateDemoEpg();

      await _db.saveParsedPlaylistData(
        playlistId: playlistId,
        groupedChannels: demoGroups,
        epgList: demoEpg,
      );

      await _loadGroupsAndChannels();

      // Start playing the first channel by default
      if (_channels.isNotEmpty) {
        playChannel(_channels.first);
      }
    } catch (e) {
      _errorMessage = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> addM3uPlaylist(
    String name,
    String url, {
    String? customEpgUrl,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      registerTrustedIptvUrl(url);
      registerTrustedIptvUrl(customEpgUrl);
      final bundle = await PlaylistParser.parseM3uBundleFromUrl(url);
      for (final origin in bundle.discoveredOrigins) {
        registerTrustedIptvUrl(origin);
      }
      final effectiveEpgUrl =
          (customEpgUrl != null && customEpgUrl.trim().isNotEmpty)
          ? customEpgUrl.trim()
          : bundle.epgUrl;

      final playlist = Playlist(
        name: name,
        type: bundle.detectedType,
        url: url,
        epgUrl: effectiveEpgUrl,
      );

      final playlistId = await _db.insertPlaylist(playlist);
      await _db.saveParsedPlaylistData(
        playlistId: playlistId,
        groupedChannels: bundle.groups,
      );

      _playlists = await _db.getPlaylists();
      _selectedPlaylist = _playlists.firstWhere((p) => p.id == playlistId);
      await _loadGroupsAndChannels();

      if (effectiveEpgUrl != null && effectiveEpgUrl.isNotEmpty) {
        syncEpgForPlaylist(playlistId, effectiveEpgUrl).ignore();
      }
    } catch (e) {
      _errorMessage = 'Failed to load M3U: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> addLocalFilePlaylist(
    String name,
    String filePath, {
    String? customEpgUrlOrPath,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final bundle = await PlaylistParser.parseM3uBundleFromFile(filePath);
      final effectiveEpg =
          (customEpgUrlOrPath != null && customEpgUrlOrPath.trim().isNotEmpty)
          ? customEpgUrlOrPath.trim()
          : bundle.epgUrl;

      final playlist = Playlist(
        name: name.isNotEmpty ? name : 'Local Playlist',
        type: PlaylistType.m3u,
        url: filePath,
        epgUrl: effectiveEpg,
      );

      final playlistId = await _db.insertPlaylist(playlist);
      await _db.saveParsedPlaylistData(
        playlistId: playlistId,
        groupedChannels: bundle.groups,
      );

      _playlists = await _db.getPlaylists();
      _selectedPlaylist = _playlists.firstWhere((p) => p.id == playlistId);
      await _loadGroupsAndChannels();

      if (effectiveEpg != null && effectiveEpg.isNotEmpty) {
        syncEpgForPlaylist(playlistId, effectiveEpg).ignore();
      }
    } catch (e) {
      _errorMessage = 'Failed to read local file: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<int> syncEpgForPlaylist(int playlistId, String epgUrlOrPath) async {
    try {
      registerTrustedIptvUrl(epgUrlOrPath);
      final result = await EpgParser.fetchAndParseEpgWithResult(epgUrlOrPath);
      final programs = result.programs;
      if (programs.isNotEmpty) {
        await _db.saveEpgPrograms(programs);
        await _db.updatePlaylistEpgUrl(playlistId, result.effectiveUrlOrPath);
        await _db.updatePlaylistEpgSyncTime(
          playlistId,
          DateTime.now().millisecondsSinceEpoch,
        );

        _playlists = await _db.getPlaylists();
        await _loadLivePrograms();
        if (_selectedPlaylist?.id == playlistId) {
          _selectedPlaylist = _playlists.firstWhere((p) => p.id == playlistId);
          await _loadEpgForSelectedChannel();
        }
        notifyListeners();
      }
      return programs.length;
    } catch (e) {
      debugPrint('[TvStateProvider] EPG sync error: $e');
      rethrow;
    }
  }

  Future<int?> autoSyncEpgIfNeeded({bool force = false}) async {
    final playlist = _selectedPlaylist;
    if (playlist == null) return null;
    final epgUrl = playlist.epgUrl?.trim();
    if (epgUrl == null || epgUrl.isEmpty) return null;

    final pid = playlist.id;
    if (pid == null) return null;

    if (_isEpgSyncing) return null; // Avoid concurrent duplicate syncs

    final futureCount = await _db.getFutureEpgProgramCountForPlaylist(pid);
    final isStale = playlist.isEpgStale;

    if (force || isStale || futureCount == 0) {
      _isEpgSyncing = true;
      notifyListeners();

      try {
        final count = await syncEpgForPlaylist(pid, epgUrl);
        debugPrint(
          '[TvStateProvider] Auto-synced $count EPG programs for "${playlist.name}"',
        );
        return count;
      } catch (e) {
        debugPrint('[TvStateProvider] Auto-sync EPG non-critical error: $e');
        return null;
      } finally {
        _isEpgSyncing = false;
        notifyListeners();
      }
    }
    return null;
  }

  Future<void> updatePlaylistEpgUrl(int playlistId, String? epgUrl) async {
    await _db.updatePlaylistEpgUrl(playlistId, epgUrl);
    _playlists = await _db.getPlaylists();
    if (_selectedPlaylist?.id == playlistId) {
      _selectedPlaylist = _playlists.firstWhere((p) => p.id == playlistId);
    }
    notifyListeners();

    if (epgUrl != null && epgUrl.trim().isNotEmpty) {
      await syncEpgForPlaylist(playlistId, epgUrl.trim());
    }
  }

  Future<void> addLocalBytesPlaylist(String name, Uint8List bytes) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final parsed = PlaylistParser.parseM3uFromBytes(bytes);
      final playlist = Playlist(
        name: name.isNotEmpty ? name : 'Imported Playlist',
        type: PlaylistType.m3u,
        url: 'memory://playlist.m3u',
      );

      final playlistId = await _db.insertPlaylist(playlist);
      await _db.saveParsedPlaylistData(
        playlistId: playlistId,
        groupedChannels: parsed,
      );

      _playlists = await _db.getPlaylists();
      _selectedPlaylist = _playlists.firstWhere((p) => p.id == playlistId);
      await _loadGroupsAndChannels();
    } catch (e) {
      _errorMessage = 'Failed to parse file: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> addXtreamPlaylist(
    String name,
    String serverUrl,
    String username,
    String password,
  ) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      registerTrustedIptvUrl(serverUrl);
      final xtream = XtreamService(
        serverUrl: serverUrl,
        username: username,
        password: password,
      );

      final isValid = await xtream.authenticate();
      if (!isValid) {
        throw Exception(
          'Xtream Authentication failed. Please verify credentials.',
        );
      }

      final parsed = await xtream.fetchAllStreams();
      final playlist = Playlist(
        name: name,
        type: PlaylistType.xtream,
        url: serverUrl,
        username: username,
        password: password,
        epgUrl: xtream.epgUrl,
      );

      final playlistId = await _db.insertPlaylist(playlist);
      await _db.saveParsedPlaylistData(
        playlistId: playlistId,
        groupedChannels: parsed,
      );

      _playlists = await _db.getPlaylists();
      _selectedPlaylist = _playlists.firstWhere((p) => p.id == playlistId);
      await _loadGroupsAndChannels();

      syncEpgForPlaylist(playlistId, xtream.epgUrl).ignore();
    } catch (e) {
      _errorMessage = 'Xtream error: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Manually re-fetches and updates channels/groups for an existing playlist
  /// while preserving user favorites.
  Future<int> refreshPlaylist(Playlist playlist) async {
    final pid = playlist.id;
    if (pid == null) throw Exception('Invalid playlist ID');

    _isPlaylistSyncing = true;
    _errorMessage = null;
    notifyListeners();

    try {
      Map<String, List<Channel>> grouped;
      String? discoveredEpgUrl;

      registerTrustedIptvUrl(playlist.url);
      registerTrustedIptvUrl(playlist.epgUrl);

      switch (playlist.type) {
        case PlaylistType.m3u:
        case PlaylistType.json:
          if (playlist.url == 'demo://builtin' ||
              playlist.url == 'https://demo-iptv.internal/playlist.m3u') {
            return _channels.length;
          }
          if (playlist.url.startsWith('local://') ||
              playlist.url.startsWith('memory://')) {
            throw Exception(
              'In-memory local playlists cannot be re-fetched automatically. Please re-import the file.',
            );
          }
          final isRemote =
              playlist.url.startsWith('http://') ||
              playlist.url.startsWith('https://');
          final bundle = isRemote
              ? await PlaylistParser.parseM3uBundleFromUrl(playlist.url)
              : await PlaylistParser.parseM3uBundleFromFile(playlist.url);
          for (final origin in bundle.discoveredOrigins) {
            registerTrustedIptvUrl(origin);
          }
          grouped = bundle.groups;
          discoveredEpgUrl = bundle.epgUrl;
          break;
        case PlaylistType.xtream:
          final xtream = XtreamService(
            serverUrl: playlist.url,
            username: playlist.username ?? '',
            password: playlist.password ?? '',
          );
          final ok = await xtream.authenticate();
          if (!ok) {
            throw Exception('Xtream authentication failed.');
          }
          grouped = await xtream.fetchAllStreams();
          discoveredEpgUrl = xtream.epgUrl;
          break;
      }

      final count = await _db.replacePlaylistChannels(
        playlistId: pid,
        groupedChannels: grouped,
      );

      final effectiveEpg =
          (playlist.epgUrl != null && playlist.epgUrl!.isNotEmpty)
          ? playlist.epgUrl
          : discoveredEpgUrl;
      if (discoveredEpgUrl != null &&
          discoveredEpgUrl.isNotEmpty &&
          (playlist.epgUrl == null || playlist.epgUrl!.isEmpty)) {
        await _db.updatePlaylistEpgUrl(pid, discoveredEpgUrl);
      }

      _playlists = await _db.getPlaylists();
      if (_selectedPlaylist?.id == pid) {
        _selectedPlaylist = _playlists.where((p) => p.id == pid).firstOrNull;
        await _loadGroupsAndChannels();
      }

      if (effectiveEpg != null && effectiveEpg.isNotEmpty) {
        syncEpgForPlaylist(pid, effectiveEpg).ignore();
      }

      return count;
    } finally {
      _isPlaylistSyncing = false;
      notifyListeners();
    }
  }

  Future<void> switchPlaylist(Playlist playlist) async {
    if (_selectedPlaylist?.id == playlist.id) return;
    _isLoading = true;
    _errorMessage = null;
    _selectedPlaylist = playlist;
    _selectedGroup = null;
    _selectedChannel = null;
    _activePlayingChannel = null;
    _isPlaying = false;
    _updateNativePipAutoEnter();

    // Persist switched playlist immediately
    final pid = playlist.id;
    if (pid != null) {
      final updates = {
        'last_playlist_id': pid.toString(),
        'last_playlist_name': playlist.name,
        'last_playlist_url': playlist.url,
      };
      _persistedSettings.addAll(updates);
      _db.saveSettings(updates).ignore();
    }
    notifyListeners();

    try {
      await _loadGroupsAndChannels(isInitialResume: false);
      // Auto-sync EPG in background for the newly loaded playlist if needed
      autoSyncEpgIfNeeded().ignore();
    } catch (e) {
      _errorMessage = 'Failed to switch playlist: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> renamePlaylist(int playlistId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    try {
      await _db.renamePlaylist(playlistId, trimmed);
      _playlists = await _db.getPlaylists();
      if (_selectedPlaylist?.id == playlistId) {
        _selectedPlaylist = _playlists.firstWhere((p) => p.id == playlistId);
        _persistedSettings['last_playlist_name'] = trimmed;
        _db.saveSetting('last_playlist_name', trimmed).ignore();
      }
      notifyListeners();
    } catch (e) {
      _errorMessage = 'Failed to rename playlist: $e';
      notifyListeners();
    }
  }

  Future<void> deletePlaylist(int playlistId) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      await _db.deletePlaylist(playlistId);
      _persistedSettings.removeWhere(
        (k, _) => k.startsWith('playlist_${playlistId}_'),
      );
      if (_persistedSettings['last_playlist_id'] == playlistId.toString()) {
        _persistedSettings.remove('last_playlist_id');
        _persistedSettings.remove('last_playlist_name');
        _persistedSettings.remove('last_playlist_url');
      }

      _playlists = await _db.getPlaylists();
      if (_selectedPlaylist?.id == playlistId) {
        if (_playlists.isNotEmpty) {
          _selectedPlaylist = _playlists.first;
          _selectedGroup = null;
          await _loadGroupsAndChannels();
          if (_channels.isNotEmpty) {
            playChannel(_channels.first);
          }
        } else {
          _selectedPlaylist = null;
          _groups = [];
          _channels = [];
          _selectedChannel = null;
          _activePlayingChannel = null;
          await loadDemoPlaylist();
        }
      }
    } catch (e) {
      _errorMessage = 'Failed to delete playlist: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<int> getPlaylistChannelCount(int playlistId) async {
    return await _db.getChannelCount(playlistId);
  }

  Future<void> _loadGroupsAndChannels({bool isInitialResume = false}) async {
    if (_selectedPlaylist?.id == null) return;
    final pid = _selectedPlaylist!.id!;

    _groups = await _db.getGroups(pid, contentFilter: _contentFilter.name);

    // Check if favorites mode was saved for this playlist
    final favKey = 'playlist_${pid}_is_favorites_only';
    if (_persistedSettings.containsKey(favKey)) {
      _isFavoritesOnly = _persistedSettings[favKey] == '1';
    } else if (isInitialResume &&
        _persistedSettings.containsKey('is_favorites_only')) {
      _isFavoritesOnly = _persistedSettings['is_favorites_only'] == '1';
    }

    if (!_isFavoritesOnly && _groups.isNotEmpty) {
      ChannelGroup? targetGroup;
      final savedGidStr =
          _persistedSettings['playlist_${pid}_last_group_id'] ??
          (isInitialResume ? _persistedSettings['last_group_id'] : null);
      if (savedGidStr != null) {
        final savedGid = int.tryParse(savedGidStr);
        if (savedGid != null) {
          targetGroup = _groups.where((g) => g.id == savedGid).firstOrNull;
        }
      }
      if (targetGroup == null) {
        final savedGroupName =
            _persistedSettings['playlist_${pid}_last_group_name'] ??
            (isInitialResume ? _persistedSettings['last_group_name'] : null);
        if (savedGroupName != null) {
          targetGroup = _groups
              .where(
                (g) => g.name.toLowerCase() == savedGroupName.toLowerCase(),
              )
              .firstOrNull;
        }
      }
      _selectedGroup = targetGroup ?? _groups.first;
    } else if (!_isFavoritesOnly &&
        _groups.isNotEmpty &&
        _selectedGroup == null) {
      _selectedGroup = _groups.first;
    }

    await _refreshChannels(isInitialResume: isInitialResume);
  }

  Future<void> _refreshChannels({
    bool isInitialResume = false,
    int? preferredChannelId,
  }) async {
    if (_selectedPlaylist?.id == null) return;
    final pid = _selectedPlaylist!.id!;

    final rawChannels = await _db.getChannels(
      playlistId: pid,
      groupId: _isFavoritesOnly ? null : _selectedGroup?.id,
      favoritesOnly: _isFavoritesOnly,
      contentFilter: _contentFilter.name,
    );
    _availableFilterOptions = ChannelFilterHelper.extractOptions(rawChannels);
    _channels = rawChannels.where((ch) {
      if (_searchQuery.trim().isNotEmpty &&
          !ChannelFilterHelper.matchesSearchQuery(ch, _searchQuery)) {
        return false;
      }
      if (!_searchFilters.isEmpty &&
          !ChannelFilterHelper.matchesFilters(ch, _searchFilters)) {
        return false;
      }
      return true;
    }).toList();
    _applyChannelSort();

    await _loadLivePrograms();

    if (_channels.isNotEmpty) {
      Channel? targetChannel;

      if (_searchQuery.trim().isNotEmpty) {
        if (_activePlayingChannel != null) {
          targetChannel = _channels
              .where((c) => c.id == _activePlayingChannel!.id)
              .firstOrNull;
        }
        targetChannel ??= _channels.first;
        _selectedChannel = targetChannel;
        await _loadEpgForSelectedChannel();
      } else {
        if (preferredChannelId != null) {
          targetChannel = _channels
              .where((c) => c.id == preferredChannelId)
              .firstOrNull;
        }

        // 1. Try per-group last channel if a specific group is selected
        if (targetChannel == null &&
            !_isFavoritesOnly &&
            _selectedGroup?.id != null) {
          final gid = _selectedGroup!.id!;
          final gidStr = _persistedSettings['group_${gid}_last_channel_id'];
          if (gidStr != null) {
            final chId = int.tryParse(gidStr);
            if (chId != null) {
              targetChannel = _channels.where((c) => c.id == chId).firstOrNull;
            }
          }
          if (targetChannel == null) {
            final sUrl =
                _persistedSettings['group_${gid}_last_channel_stream_url'];
            if (sUrl != null) {
              targetChannel = _channels
                  .where((c) => c.streamUrl == sUrl)
                  .firstOrNull;
            }
          }
          if (targetChannel == null) {
            final sName = _persistedSettings['group_${gid}_last_channel_name'];
            if (sName != null) {
              targetChannel = _channels
                  .where((c) => c.name.toLowerCase() == sName.toLowerCase())
                  .firstOrNull;
            }
          }
        }

        // 2. Try favorites last channel if favorites mode is active
        if (targetChannel == null && _isFavoritesOnly) {
          final favChIdStr =
              _persistedSettings['playlist_${pid}_fav_last_channel_id'];
          if (favChIdStr != null) {
            final chId = int.tryParse(favChIdStr);
            if (chId != null) {
              targetChannel = _channels.where((c) => c.id == chId).firstOrNull;
            }
          }
        }

        // 3. Try playlist last channel
        if (targetChannel == null) {
          final playChIdStr =
              _persistedSettings['playlist_${pid}_last_channel_id'] ??
              (isInitialResume ? _persistedSettings['last_channel_id'] : null);
          if (playChIdStr != null) {
            final chId = int.tryParse(playChIdStr);
            if (chId != null) {
              targetChannel = _channels.where((c) => c.id == chId).firstOrNull;
            }
          }
          if (targetChannel == null) {
            final sUrl =
                _persistedSettings['playlist_${pid}_last_channel_stream_url'] ??
                (isInitialResume
                    ? _persistedSettings['last_channel_stream_url']
                    : null);
            if (sUrl != null) {
              targetChannel = _channels
                  .where((c) => c.streamUrl == sUrl)
                  .firstOrNull;
            }
          }
          if (targetChannel == null) {
            final sName =
                _persistedSettings['playlist_${pid}_last_channel_name'] ??
                (isInitialResume
                    ? _persistedSettings['last_channel_name']
                    : null);
            if (sName != null) {
              targetChannel = _channels
                  .where((c) => c.name.toLowerCase() == sName.toLowerCase())
                  .firstOrNull;
            }
          }
        }

        // 4. Try current active playing channel if still present in this filtered list
        if (targetChannel == null && _activePlayingChannel != null) {
          targetChannel = _channels
              .where((c) => c.id == _activePlayingChannel!.id)
              .firstOrNull;
        }

        // 5. Fallback to first channel in list
        _selectedChannel = targetChannel ?? _channels.first;

        if (isSelectedPlaylistLocked) {
          _currentProgram = null;
          _upcomingPrograms = [];
        } else {
          // Never autoplay on initial app open or group selection; load EPG only.
          await _loadEpgForSelectedChannel();
        }
      }
    } else {
      _selectedChannel = null;
      _currentProgram = null;
      _upcomingPrograms = [];
    }
    notifyListeners();
  }

  Future<void> _loadLivePrograms() async {
    try {
      _channelEpgCache.clear();
      final live = await _db.getLivePrograms();
      _liveProgramsMap = live;
      notifyListeners();
    } catch (e) {
      debugPrint('[TvStateProvider] Failed to load live programs: $e');
    }
  }

  Future<void> _loadEpgForSelectedChannel() async {
    final channel = _selectedChannel;
    if (channel == null) {
      _currentProgram = null;
      _upcomingPrograms = [];
      return;
    }

    final candidateId =
        (channel.tvgId != null && channel.tvgId!.trim().isNotEmpty)
        ? channel.tvgId!.trim()
        : channel.name.trim();

    if (candidateId.isEmpty) {
      _currentProgram = null;
      _upcomingPrograms = [];
      return;
    }

    try {
      var current = await _db.getCurrentProgram(candidateId);
      var upcoming = await _db.getUpcomingPrograms(candidateId, limit: 4);

      // If candidateId was tvgId and yielded no program, try channel.name as fallback
      if (current == null &&
          channel.name.trim().isNotEmpty &&
          channel.name.trim() != candidateId) {
        current = await _db.getCurrentProgram(channel.name.trim());
        if (upcoming.isEmpty) {
          upcoming = await _db.getUpcomingPrograms(
            channel.name.trim(),
            limit: 4,
          );
        }
      }

      _currentProgram = current;
      _upcomingPrograms = upcoming;
      notifyListeners();
    } catch (e) {
      debugPrint('[TvStateProvider] Failed to load EPG for channel: $e');
    }
  }

  void selectGroup(ChannelGroup? group) {
    _isFavoritesOnly = false;
    _selectedGroup = group;
    final updates = <String, String>{'is_favorites_only': '0'};
    if (group?.id != null) {
      final gid = group!.id!;
      updates['last_group_id'] = gid.toString();
      updates['last_group_name'] = group.name;
    }
    if (_selectedPlaylist?.id != null && group?.id != null) {
      final pid = _selectedPlaylist!.id!;
      final gid = group!.id!;
      updates['playlist_${pid}_last_group_id'] = gid.toString();
      updates['playlist_${pid}_last_group_name'] = group.name;
      updates['playlist_${pid}_is_favorites_only'] = '0';
    }
    _persistedSettings.addAll(updates);
    _db.saveSettings(updates).ignore();
    _refreshChannels();
  }

  void toggleFavoritesFilter() {
    _isFavoritesOnly = !_isFavoritesOnly;
    final val = _isFavoritesOnly ? '1' : '0';
    final updates = <String, String>{'is_favorites_only': val};
    if (_selectedPlaylist?.id != null) {
      final pid = _selectedPlaylist!.id!;
      updates['playlist_${pid}_is_favorites_only'] = val;
    }
    _persistedSettings.addAll(updates);
    _db.saveSettings(updates).ignore();
    _refreshChannels();
  }

  Future<void> setContentFilter(TvContentFilter filter) async {
    if (_contentFilter == filter) return;
    _contentFilter = filter;
    if (_selectedPlaylist?.id != null) {
      final pid = _selectedPlaylist!.id!;
      _groups = await _db.getGroups(pid, contentFilter: _contentFilter.name);
      if (!_isFavoritesOnly) {
        final keepCurrent =
            _selectedGroup != null &&
            _groups.any((g) => g.id == _selectedGroup!.id);
        if (!keepCurrent) {
          _selectedGroup = _groups.isNotEmpty ? _groups.first : null;
        }
      }
    }
    await _refreshChannels();
  }

  void selectChannel(Channel channel) {
    _selectedChannel = channel;
    _loadEpgForSelectedChannel();
    if (_storeMediaHistory &&
        _selectedPlaylist?.id != null &&
        channel.id != null) {
      final pid = _selectedPlaylist!.id!;
      final updates = <String, String>{
        'playlist_${pid}_last_channel_id': channel.id.toString(),
        'playlist_${pid}_last_channel_name': channel.name,
        'playlist_${pid}_last_channel_stream_url': channel.streamUrl,
      };
      if (_selectedGroup?.id != null) {
        final gid = _selectedGroup!.id!;
        updates['group_${gid}_last_channel_id'] = channel.id.toString();
        updates['group_${gid}_last_channel_name'] = channel.name;
        updates['group_${gid}_last_channel_stream_url'] = channel.streamUrl;
      }
      _persistedSettings.addAll(updates);
      _db.saveSettings(updates).ignore();
    }
  }

  void playChannel(Channel channel, {bool saveState = true}) {
    if (isPlaylistCurrentlyLocked(channel.playlistId)) return;
    flushPlaybackPosition();
    registerTrustedIptvUrl(channel.streamUrl);
    registerTrustedIptvUrl(channel.drmLicenseUrl);
    registerTrustedIptvUrl(channel.logoUrl);
    _selectedChannel = channel;
    _activePlayingChannel = channel;
    _manifestIsVod = null;
    _lastSavedPositionAt = null;
    _playbackPosition = Duration.zero;
    _playbackDuration = Duration.zero;
    _playbackBuffer = Duration.zero;
    _isPlaying = true;
    _loadEpgForSelectedChannel();
    _updateNativePipAutoEnter();
    _syncMediaNotification();
    _syncNativeMediaControls();
    if (saveState) {
      _saveCurrentPlaybackState();
      _recordMediaHistory(channel, incrementPlayCount: true);
    }
    notifyListeners();
  }

  void playNextChannel() {
    if (isSelectedPlaylistLocked) return;
    if (_channels.isEmpty || _activePlayingChannel == null) return;
    final currentIndex = _channels.indexWhere(
      (c) => c.id == _activePlayingChannel!.id,
    );
    if (currentIndex != -1 && currentIndex + 1 < _channels.length) {
      playChannel(_channels[currentIndex + 1]);
    } else if (_channels.isNotEmpty) {
      playChannel(_channels.first);
    }
  }

  void playPreviousChannel() {
    if (isSelectedPlaylistLocked) return;
    if (_channels.isEmpty || _activePlayingChannel == null) return;
    final currentIndex = _channels.indexWhere(
      (c) => c.id == _activePlayingChannel!.id,
    );
    if (currentIndex > 0) {
      playChannel(_channels[currentIndex - 1]);
    } else if (_channels.isNotEmpty) {
      playChannel(_channels.last);
    }
  }

  Future<void> toggleFavorite(Channel channel) async {
    if (channel.id == null) return;
    final newFav = !channel.isFavorite;
    await _db.toggleFavorite(channel.id!, newFav);

    // Update in memory
    final index = _channels.indexWhere((c) => c.id == channel.id);
    if (index != -1) {
      _channels[index] = channel.copyWith(isFavorite: newFav);
    }
    if (_selectedChannel?.id == channel.id) {
      _selectedChannel = _selectedChannel!.copyWith(isFavorite: newFav);
    }
    if (_activePlayingChannel?.id == channel.id) {
      _activePlayingChannel = _activePlayingChannel!.copyWith(
        isFavorite: newFav,
      );
    }
    notifyListeners();
  }

  void toggleEpgOverlay() {
    _isEpgOverlayVisible = !_isEpgOverlayVisible;
    notifyListeners();
  }

  void setViewMode(TvViewMode mode) {
    _viewMode = mode;
    _persistedSettings['view_mode'] = mode.name;
    _db.saveSetting('view_mode', mode.name).ignore();
    notifyListeners();
  }

  void toggleBottomChannelList() {
    _showBottomChannelList = !_showBottomChannelList;
    notifyListeners();
  }

  void setBottomChannelList(bool show) {
    if (_showBottomChannelList != show) {
      _showBottomChannelList = show;
      notifyListeners();
    }
  }

  void cycleViewMode() {
    switch (_viewMode) {
      case TvViewMode.quickOverlay:
        _viewMode = TvViewMode.epgGrid;
        break;
      case TvViewMode.epgGrid:
        _viewMode = TvViewMode.bottomScrollList;
        break;
      case TvViewMode.bottomScrollList:
        _viewMode = TvViewMode.quickOverlay;
        break;
    }
    _persistedSettings['view_mode'] = _viewMode.name;
    _db.saveSetting('view_mode', _viewMode.name).ignore();
    notifyListeners();
  }

  void cycleScaleMode() {
    switch (_scaleMode) {
      case VideoScaleMode.cover:
        _scaleMode = VideoScaleMode.contain;
        break;
      case VideoScaleMode.contain:
        _scaleMode = VideoScaleMode.fitWidth;
        break;
      case VideoScaleMode.fitWidth:
        _scaleMode = VideoScaleMode.fitHeight;
        break;
      case VideoScaleMode.fitHeight:
        _scaleMode = VideoScaleMode.fourThree;
        break;
      case VideoScaleMode.fourThree:
        _scaleMode = VideoScaleMode.sixteenNine;
        break;
      case VideoScaleMode.sixteenNine:
        _scaleMode = VideoScaleMode.cover;
        break;
    }
    _updateNativePipAutoEnter();
    _persistedSettings['video_scale_mode'] = _scaleMode.name;
    _db.saveSetting('video_scale_mode', _scaleMode.name).ignore();
    notifyListeners();
  }

  void togglePlayPause() {
    if (_isPlaying) {
      flushPlaybackPosition();
    }
    _isPlaying = !_isPlaying;
    _updateNativePipAutoEnter();
    _syncMediaNotification();
    _syncNativeMediaControls();
    notifyListeners();
  }

  /// Unified play/pause entrypoint for TV remote & OSD controls.
  void playOrPause() => togglePlayPause();

  /// Unified video quality badge independent of underlying player engine.
  String get videoQualityBadge {
    final player = _activePlayer;
    if (player == null) return 'HD';
    final h =
        player.state.height ??
        player.state.videoParams.h ??
        player.state.track.video.h;
    if (h != null && h >= 2160) return '4K';
    if (h != null && h >= 1440) return '2K';
    if (h != null && h >= 1080) return '1080p';
    if (h != null && h >= 720) return '720p';
    if (h != null && h >= 480) return '480p';
    if (h != null && h > 0) return '${h}p';
    return 'HD';
  }

  /// Unified audio track selection entrypoint (opens Audio tab if no ID given).
  Future<void> selectAudioTrack([String? trackId]) async {
    final player = _activePlayer;
    if (player == null || trackId == null) return;
    final match = player.state.tracks.audio.where((t) => t.id == trackId);
    if (match.isNotEmpty) {
      await player.setAudioTrack(match.first);
    }
  }

  /// Unified subtitle track selection entrypoint.
  Future<void> selectSubtitleTrack([String? trackId]) async {
    final player = _activePlayer;
    if (player == null || trackId == null) return;
    final match = player.state.tracks.subtitle.where((t) => t.id == trackId);
    if (match.isNotEmpty) {
      await player.setSubtitleTrack(match.first);
    }
  }

  void _syncMediaNotification() {
    final ch = _activePlayingChannel;
    if (ch == null) {
      MediaNotificationService.instance.cancel().ignore();
      return;
    }
    final subtitle =
        _currentProgram?.title ??
        ch.groupName ??
        (isVodStream ? 'VOD Playback' : 'Live TV');
    final durMs = _playbackDuration.inMilliseconds;
    MediaNotificationService.instance
        .showOrUpdate(
          mediaId: ch.streamUrl,
          title: ch.name,
          subtitle: subtitle,
          artworkUrl: ch.logoUrl,
          isPlaying: _isPlaying,
          positionMs: _playbackPosition.inMilliseconds,
          durationMs: durMs,
          isLive: !isVodStream || durMs <= 0,
        )
        .ignore();
  }

  void stopPlayback() {
    _isPlaying = false;
    _updateNativePipAutoEnter();
    MediaNotificationService.instance.cancel().ignore();
    _syncNativeMediaControls();
    notifyListeners();
  }

  void resumePlayback() {
    _isPlaying = true;
    _updateNativePipAutoEnter();
    _syncMediaNotification();
    _syncNativeMediaControls();
    notifyListeners();
  }

  void _syncNativeMediaControls() {
    if (!AppPlatform.isMacOS) return;
    final ch = _activePlayingChannel;
    if (ch == null) {
      MediaControlService.updateNowPlaying(active: false);
      return;
    }
    MediaControlService.updateNowPlaying(
      active: true,
      title: MediaTitleFormatter.cleanTitle(ch.name),
      subtitle: _currentProgram?.title ?? ch.groupName ?? '',
      isPlaying: _isPlaying,
    );
  }

  void _handleNativeMediaCommand(String command) {
    if (_activePlayingChannel == null) return;
    switch (command) {
      case 'play':
        resumePlayback();
        break;
      case 'pause':
      case 'stop':
        stopPlayback();
        break;
      case 'togglePlayPause':
        togglePlayPause();
        break;
      case 'next':
        playNextChannel();
        break;
      case 'previous':
        playPreviousChannel();
        break;
      case 'seekForward':
        seekRelative(const Duration(seconds: 10));
        break;
      case 'seekBackward':
        seekRelative(const Duration(seconds: -10));
        break;
    }
  }

  void toggleMute() {
    _isMuted = !_isMuted;
    final double targetMpvVolume = _isMuted
        ? 0.0
        : (AppPlatform.isMobile ? 100.0 : (_volume * 100.0));
    _activePlayer?.setVolume(targetMpvVolume);
    _volumeCallback?.call(_volume, _isMuted);
    _persistedSettings['is_muted'] = _isMuted ? '1' : '0';
    _db.saveSetting('is_muted', _isMuted ? '1' : '0').ignore();
    notifyListeners();
  }

  void setVolume(double val) {
    _volume = val.clamp(0.0, 1.0);
    _isMuted = _volume == 0;
    if (AppPlatform.isMobile) {
      DeviceVolumeService.setVolume(_volume);
      _activePlayer?.setVolume(_isMuted ? 0.0 : 100.0);
    } else {
      _activePlayer?.setVolume(_isMuted ? 0.0 : (_volume * 100.0));
    }
    _volumeCallback?.call(_volume, _isMuted);
    _persistedSettings['volume'] = _volume.toString();
    _persistedSettings['is_muted'] = _isMuted ? '1' : '0';
    _db.saveSettings({
      'volume': _volume.toString(),
      'is_muted': _isMuted ? '1' : '0',
    }).ignore();
    notifyListeners();
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    _refreshChannels();
  }

  void setSearchFilters(ChannelSearchFilters filters) {
    _searchFilters = filters;
    _refreshChannels();
  }

  void clearSearchFilters() {
    if (_searchFilters.isEmpty) return;
    _searchFilters = ChannelSearchFilters.empty;
    _refreshChannels();
  }

  // --- DVR RECORDING OPERATIONS ---
  bool isRecordingChannel(int channelId) {
    return StreamRecordingService.instance.isRecordingChannel(channelId);
  }

  bool get isCurrentChannelRecording {
    if (_activePlayingChannel?.id == null) return false;
    return isRecordingChannel(_activePlayingChannel!.id!);
  }

  RecordingItem? get currentChannelRecordingItem {
    if (_activePlayingChannel?.id == null) return null;
    return StreamRecordingService.instance.getActiveJobForChannel(
      _activePlayingChannel!.id!,
    );
  }

  int get currentChannelBytesRecorded {
    final item = currentChannelRecordingItem;
    if (item?.id == null) return 0;
    return StreamRecordingService.instance.activeBytesProgress.value[item!
            .id!] ??
        item.bytesRecorded;
  }

  Future<void> toggleRecordActiveChannel({
    Duration duration = const Duration(minutes: 60),
  }) async {
    if (_activePlayingChannel == null) return;
    final chId = _activePlayingChannel!.id ?? 0;
    if (isRecordingChannel(chId)) {
      await RecordingScheduler.instance.stopRecordingForChannel(chId);
    } else {
      await RecordingScheduler.instance.startInstantRecording(
        channel: _activePlayingChannel!,
        currentProgram: _currentProgram,
        duration: duration,
      );
    }
    notifyListeners();
  }

  Future<void> startInstantRecording({
    Duration duration = const Duration(minutes: 60),
  }) async {
    if (_activePlayingChannel == null) return;
    await RecordingScheduler.instance.startInstantRecording(
      channel: _activePlayingChannel!,
      currentProgram: _currentProgram,
      duration: duration,
    );
    notifyListeners();
  }

  Future<void> stopActiveChannelRecording() async {
    if (_activePlayingChannel?.id == null) return;
    await RecordingScheduler.instance.stopRecordingForChannel(
      _activePlayingChannel!.id!,
    );
    notifyListeners();
  }

  Future<RecordingItem?> scheduleProgramRecording(
    Channel channel,
    EpgProgram program, {
    int preRoll = 2,
    int postRoll = 5,
  }) async {
    final item = await RecordingScheduler.instance.scheduleProgramRecording(
      channel: channel,
      program: program,
      preRollMinutes: preRoll,
      postRollMinutes: postRoll,
    );
    notifyListeners();
    return item;
  }

  Future<List<RecordingItem>> fetchAllRecordings() async {
    return await _db.getAllRecordings();
  }

  Future<void> deleteRecording(RecordingItem item) async {
    await RecordingScheduler.instance.deleteRecordingWithFile(item);
    notifyListeners();
  }

  Future<void> cancelRecording(int recordingId) async {
    await RecordingScheduler.instance.cancelRecording(recordingId);
    notifyListeners();
  }
}
