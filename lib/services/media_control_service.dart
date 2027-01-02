import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'app_platform.dart';

typedef MediaCommandHandler = void Function(String command);

/// Bridges OS-level hardware media buttons & Now Playing controls (macOS
/// `MPRemoteCommandCenter` / `MPNowPlayingInfoCenter`) to [TvStateProvider].
class MediaControlService {
  static const MethodChannel _channel = MethodChannel(
    'com.app.tvplayer/media_controls',
  );

  static bool _initialized = false;
  static MediaCommandHandler? _handler;

  static void setHandler(MediaCommandHandler? handler) {
    _handler = handler;
    if (!_initialized && handler != null) {
      _initialized = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onMediaCommand') {
          final cmd = call.arguments as String?;
          if (cmd != null && cmd.isNotEmpty) {
            _handler?.call(cmd);
          }
        }
      });
    }
  }

  static Future<void> updateNowPlaying({
    required bool active,
    String title = '',
    String subtitle = '',
    bool isPlaying = false,
  }) async {
    if (!AppPlatform.isMacOS) return;
    try {
      await _channel.invokeMethod('updateNowPlaying', {
        'active': active,
        'title': title,
        'subtitle': subtitle,
        'isPlaying': isPlaying,
      });
    } on MissingPluginException {
      // Headless unit tests lack native channels.
    } catch (e) {
      debugPrint('[MediaControlService] updateNowPlaying error: $e');
    }
  }
}
