import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Controls local player window screen brightness on Android (overriding
/// system auto-brightness for the player window only) with clean reset support.
/// Safe on non-Android platforms and headless tests.
class ScreenBrightnessService {
  static const MethodChannel _channel = MethodChannel('com.app.tvplayer/pip');

  static bool get supportsNativeWindowBrightness =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Returns current window override brightness (`0.0..1.0`), falling back to
  /// system brightness (`Settings.System.SCREEN_BRIGHTNESS / 255`).
  static Future<double> getBrightness() async {
    if (!supportsNativeWindowBrightness) return 1.0;
    try {
      final value = await _channel.invokeMethod<double>('getWindowBrightness');
      if (value != null && value >= 0.0) {
        return value.clamp(0.05, 1.0);
      }
    } catch (e) {
      debugPrint('[ScreenBrightnessService] getWindowBrightness error: $e');
    }
    return 0.7;
  }

  /// Sets local window brightness override (`0.01..1.0`).
  static Future<void> setBrightness(double brightness) async {
    if (!supportsNativeWindowBrightness) return;
    try {
      await _channel.invokeMethod('setWindowBrightness', {
        'brightness': brightness.clamp(0.01, 1.0),
      });
    } catch (e) {
      debugPrint('[ScreenBrightnessService] setWindowBrightness error: $e');
    }
  }

  /// Resets window brightness override back to system / auto brightness.
  static Future<void> resetBrightness() async {
    if (!supportsNativeWindowBrightness) return;
    try {
      await _channel.invokeMethod('setWindowBrightness', {'brightness': -1.0});
    } catch (e) {
      debugPrint('[ScreenBrightnessService] resetBrightness error: $e');
    }
  }
}
