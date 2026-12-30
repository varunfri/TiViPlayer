import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'app_platform.dart';

/// Top-level background entry-point required by `flutter_local_notifications`
/// so notification action taps in the background do not get tree-shaken.
@pragma('vm:entry-point')
void onBackgroundMediaNotificationResponse(NotificationResponse response) {
  MediaNotificationService.instance.handleActionId(response.actionId);
}

/// Cross-platform local notification controller for active media playback.
///
/// Displays a silent, ongoing media notification (with Android `MediaStyle`
/// transport controls: `-5s`, `Play/Pause`, `+5s`, and `Stop`) and routes
/// button taps back into [TvStateProvider]. Safely no-ops on Web and inside
/// headless `flutter test` runners where platform channels are unavailable.
class MediaNotificationService {
  MediaNotificationService._();
  static final MediaNotificationService instance = MediaNotificationService._();

  static const int mediaNotificationId = 1001;
  static const String androidChannelId = 'tiviplayer_media_playback';
  static const String androidChannelName = 'Media Playback';
  static const String androidChannelDescription =
      'Playback controls for the active live TV channel or VOD stream';

  static const String actionRewind5 = 'rewind_5';
  static const String actionPlayPause = 'play_pause';
  static const String actionForward5 = 'forward_5';
  static const String actionStop = 'stop';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;
  bool _permissionRequested = false;

  VoidCallback? _onTogglePlayPause;
  VoidCallback? _onRewind5;
  VoidCallback? _onForward5;
  VoidCallback? _onStop;

  Future<void> initialize({
    VoidCallback? onTogglePlayPause,
    VoidCallback? onRewind5,
    VoidCallback? onForward5,
    VoidCallback? onStop,
  }) async {
    _onTogglePlayPause = onTogglePlayPause ?? _onTogglePlayPause;
    _onRewind5 = onRewind5 ?? _onRewind5;
    _onForward5 = onForward5 ?? _onForward5;
    _onStop = onStop ?? _onStop;

    if (_initialized || AppPlatform.isWeb) return;
    _initialized = true;

    try {
      const androidSettings = AndroidInitializationSettings(
        '@mipmap/ic_launcher',
      );
      const darwinSettings = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      const linuxSettings = LinuxInitializationSettings(
        defaultActionName: 'Open TiViPlayer',
      );
      const initSettings = InitializationSettings(
        android: androidSettings,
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

  /// Dispatches a notification action ID to the registered playback callbacks.
  void handleActionId(String? actionId) {
    switch (actionId) {
      case actionRewind5:
        _onRewind5?.call();
        break;
      case actionPlayPause:
        _onTogglePlayPause?.call();
        break;
      case actionForward5:
        _onForward5?.call();
        break;
      case actionStop:
        _onStop?.call();
        break;
    }
  }

  Future<void> _ensureAndroidPermission() async {
    if (_permissionRequested || !AppPlatform.isAndroid) return;
    _permissionRequested = true;
    try {
      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await androidPlugin?.requestNotificationsPermission();
    } catch (e) {
      debugPrint('[MediaNotificationService] permission request notice: $e');
    }
  }

  /// Shows or updates the ongoing media playback notification.
  Future<void> showOrUpdate({
    required String title,
    required String subtitle,
    required bool isPlaying,
  }) async {
    if (AppPlatform.isWeb) return;
    if (!_initialized) {
      await initialize();
      if (!_initialized) return;
    }
    await _ensureAndroidPermission();

    final androidDetails = AndroidNotificationDetails(
      androidChannelId,
      androidChannelName,
      channelDescription: androidChannelDescription,
      icon: '@mipmap/ic_launcher',
      importance: Importance.low,
      priority: Priority.low,
      category: AndroidNotificationCategory.transport,
      styleInformation: const MediaStyleInformation(),
      visibility: NotificationVisibility.public,
      playSound: false,
      enableVibration: false,
      silent: true,
      onlyAlertOnce: true,
      showWhen: false,
      ongoing: isPlaying,
      autoCancel: !isPlaying,
      actions: <AndroidNotificationAction>[
        const AndroidNotificationAction(
          actionRewind5,
          '-5s',
          cancelNotification: false,
          showsUserInterface: false,
        ),
        AndroidNotificationAction(
          actionPlayPause,
          isPlaying ? 'Pause' : 'Play',
          cancelNotification: false,
          showsUserInterface: false,
        ),
        const AndroidNotificationAction(
          actionForward5,
          '+5s',
          cancelNotification: false,
          showsUserInterface: false,
        ),
        const AndroidNotificationAction(
          actionStop,
          'Stop',
          cancelNotification: true,
          showsUserInterface: false,
        ),
      ],
    );

    const darwinDetails = DarwinNotificationDetails(
      presentAlert: false,
      presentBadge: false,
      presentSound: false,
    );

    const linuxDetails = LinuxNotificationDetails();

    final details = NotificationDetails(
      android: androidDetails,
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

  /// Dismisses the active media playback notification.
  Future<void> cancel() async {
    if (AppPlatform.isWeb || !_initialized) return;
    try {
      await _plugin.cancel(id: mediaNotificationId);
    } catch (e) {
      debugPrint('[MediaNotificationService] cancel notice: $e');
    }
  }
}
