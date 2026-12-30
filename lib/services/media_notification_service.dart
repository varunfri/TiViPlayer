import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'app_platform.dart';

/// Top-level background entry-point required by `flutter_local_notifications`
/// for non-Android platforms where local notifications are used.
@pragma('vm:entry-point')
void onBackgroundMediaNotificationResponse(NotificationResponse response) {
  MediaNotificationService.instance.handleActionId(response.actionId);
}

/// Cross-platform media playback notification controller.
///
/// - **Android**: Delegates to native Jetpack Media3 (`PlaybackSessionService`
///   extending `MediaSessionService` with `DefaultMediaNotificationProvider` and
///   `MediaStyleNotificationHelper`) over [mediaSessionChannelName] so Android
///   13–16+ System UI, lock screen, and connected devices render proper dynamic
///   controls (`-5s`, Play/Pause, `+5s`, Stop), artwork, and a scrub bar.
/// - **iOS / macOS**: Falls back to `flutter_local_notifications`.
/// - **Web / headless tests**: Safely no-ops without unhandled exceptions.
class MediaNotificationService {
  MediaNotificationService._();
  static final MediaNotificationService instance = MediaNotificationService._();

  static const String mediaSessionChannelName =
      'com.app.tvplayer/media_session';
  static const int mediaNotificationId = 1001;
  static const String androidChannelId = 'tiviplayer_media_playback';
  static const String androidChannelName = 'Media Playback';
  static const String androidChannelDescription =
      'Playback controls for the active live TV channel or VOD stream';

  static const String actionPlay = 'play';
  static const String actionPause = 'pause';
  static const String actionRewind5 = 'rewind_5';
  static const String actionPlayPause = 'play_pause';
  static const String actionForward5 = 'forward_5';
  static const String actionSeekTo = 'seek_to';
  static const String actionStop = 'stop';

  static const MethodChannel _mediaSessionChannel = MethodChannel(
    mediaSessionChannelName,
  );

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;
  bool _androidHandlerAttached = false;
  bool _permissionRequested = false;

  VoidCallback? _onPlay;
  VoidCallback? _onPause;
  VoidCallback? _onTogglePlayPause;
  VoidCallback? _onRewind5;
  VoidCallback? _onForward5;
  void Function(Duration target)? _onSeekTo;
  VoidCallback? _onStop;

  Future<void> initialize({
    VoidCallback? onPlay,
    VoidCallback? onPause,
    VoidCallback? onTogglePlayPause,
    VoidCallback? onRewind5,
    VoidCallback? onForward5,
    void Function(Duration target)? onSeekTo,
    VoidCallback? onStop,
  }) async {
    _onPlay = onPlay ?? _onPlay;
    _onPause = onPause ?? _onPause;
    _onTogglePlayPause = onTogglePlayPause ?? _onTogglePlayPause;
    _onRewind5 = onRewind5 ?? _onRewind5;
    _onForward5 = onForward5 ?? _onForward5;
    _onSeekTo = onSeekTo ?? _onSeekTo;
    _onStop = onStop ?? _onStop;

    if (AppPlatform.isWeb) return;

    if (AppPlatform.isAndroid) {
      if (!_androidHandlerAttached) {
        _androidHandlerAttached = true;
        _mediaSessionChannel.setMethodCallHandler((call) async {
          if (call.method == 'onMediaAction') {
            final args = call.arguments;
            if (args is Map) {
              final rawAction = args['action'] as String?;
              final rawPositionMs = args['positionMs'];
              final posMs = rawPositionMs is num ? rawPositionMs.toInt() : null;
              handleActionId(rawAction, positionMs: posMs);
            }
          }
        });
      }
      _initialized = true;
      return;
    }

    if (_initialized) return;
    _initialized = true;

    try {
      const darwinSettings = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      const linuxSettings = LinuxInitializationSettings(
        defaultActionName: 'Open TiViPlayer',
      );
      const initSettings = InitializationSettings(
        iOS: darwinSettings,
        macOS: darwinSettings,
        linux: linuxSettings,
      );

      await _plugin.initialize(
        settings: initSettings,
        onDidReceiveNotificationResponse: (response) {
          handleActionId(response.actionId);
        },
        onDidReceiveBackgroundNotificationResponse:
            onBackgroundMediaNotificationResponse,
      );
    } catch (e) {
      _initialized = false;
      debugPrint('[MediaNotificationService] initialize notice: $e');
    }
  }

  /// Dispatches a notification / Media3 session action to registered callbacks.
  void handleActionId(String? actionId, {int? positionMs}) {
    switch (actionId) {
      case actionPlay:
        if (_onPlay != null) {
          _onPlay!.call();
        } else {
          _onTogglePlayPause?.call();
        }
        break;
      case actionPause:
        if (_onPause != null) {
          _onPause!.call();
        } else {
          _onTogglePlayPause?.call();
        }
        break;
      case actionRewind5:
      case 'rewind5':
        _onRewind5?.call();
        break;
      case actionPlayPause:
        _onTogglePlayPause?.call();
        break;
      case actionForward5:
      case 'forward5':
        _onForward5?.call();
        break;
      case actionSeekTo:
      case 'seekTo':
        if (positionMs != null && positionMs >= 0) {
          _onSeekTo?.call(Duration(milliseconds: positionMs));
        }
        break;
      case actionStop:
        _onStop?.call();
        break;
    }
  }

  Future<void> _ensureAndroidNotificationPermission() async {
    if (_permissionRequested || !AppPlatform.isAndroid) return;
    _permissionRequested = true;
    try {
      const androidSettings = AndroidInitializationSettings(
        '@mipmap/ic_launcher',
      );
      await _plugin.initialize(
        settings: const InitializationSettings(android: androidSettings),
      );
      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await androidPlugin?.requestNotificationsPermission();
    } catch (e) {
      debugPrint('[MediaNotificationService] permission request notice: $e');
    }
  }

  /// Shows or updates the active media playback notification / Media3 session.
  Future<void> showOrUpdate({
    String? mediaId,
    required String title,
    required String subtitle,
    String? artworkUrl,
    required bool isPlaying,
    bool isBuffering = false,
    int positionMs = 0,
    int durationMs = 0,
    bool isLive = true,
  }) async {
    if (AppPlatform.isWeb) return;
    if (!_initialized) {
      await initialize();
      if (!_initialized) return;
    }

    if (AppPlatform.isAndroid) {
      await _ensureAndroidNotificationPermission();
      try {
        await _mediaSessionChannel.invokeMethod('showOrUpdate', {
          'mediaId': mediaId ?? title,
          'title': title,
          'subtitle': subtitle,
          'artworkUrl': artworkUrl,
          'isPlaying': isPlaying,
          'isBuffering': isBuffering,
          'positionMs': positionMs < 0 ? 0 : positionMs,
          'durationMs': durationMs < 0 ? 0 : durationMs,
          'isLive': isLive,
        });
      } catch (e) {
        debugPrint('[MediaNotificationService] media3 show notice: $e');
      }
      return;
    }

    const darwinDetails = DarwinNotificationDetails(
      presentAlert: false,
      presentBadge: false,
      presentSound: false,
    );

    const linuxDetails = LinuxNotificationDetails();

    const details = NotificationDetails(
      iOS: darwinDetails,
      macOS: darwinDetails,
      linux: linuxDetails,
    );

    try {
      await _plugin.show(
        id: mediaNotificationId,
        title: title,
        body: subtitle,
        notificationDetails: details,
        payload: 'media_playback',
      );
    } catch (e) {
      debugPrint('[MediaNotificationService] show notice: $e');
    }
  }

  /// Lightweight position/duration sync for Android's Media3 notification seek bar.
  Future<void> updatePosition({
    required int positionMs,
    required int durationMs,
  }) async {
    if (!AppPlatform.isAndroid || !_initialized) return;
    try {
      await _mediaSessionChannel.invokeMethod('updatePosition', {
        'positionMs': positionMs < 0 ? 0 : positionMs,
        'durationMs': durationMs < 0 ? 0 : durationMs,
      });
    } catch (e) {
      debugPrint('[MediaNotificationService] updatePosition notice: $e');
    }
  }

  /// Dismisses the active media playback notification / clears Media3 session.
  Future<void> cancel() async {
    if (AppPlatform.isWeb || !_initialized) return;
    if (AppPlatform.isAndroid) {
      try {
        await _mediaSessionChannel.invokeMethod('cancel');
      } catch (e) {
        debugPrint('[MediaNotificationService] media3 cancel notice: $e');
      }
      return;
    }
    try {
      await _plugin.cancel(id: mediaNotificationId);
    } catch (e) {
      debugPrint('[MediaNotificationService] cancel notice: $e');
    }
  }
}
