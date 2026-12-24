import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

/// Multi-platform detection utility safe for Mobile, TV, Desktop, and Web.
/// Never throws `Unsupported operation: Platform._operatingSystem` on Web.
class AppPlatform {
  static const bool isTvBuild = bool.fromEnvironment('IS_TV_BUILD');
  static bool _isAndroidTV = false;
  static bool _initialized = false;

  /// Optional test override to simulate Android TV in headless widget tests.
  @visibleForTesting
  static bool? debugOverrideIsAndroidTV;

  static bool get isWeb => kIsWeb;
  static bool get isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get isIOS =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  static bool get isMacOS =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
  static bool get isWindows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
  static bool get isLinux =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;
  static bool get isAndroidTV =>
      debugOverrideIsAndroidTV ?? (isAndroid && (isTvBuild || _isAndroidTV));
  static bool get isTv => isAndroidTV;
  static bool get isMobile => isAndroid || isIOS;
  static bool get isHandheldMobile => isMobile && !isAndroidTV;
  static bool get isDesktop => isMacOS || isWindows || isLinux;

  /// Probes Android system features for `android.software.leanback` to detect
  /// Android TV / Google TV devices. Safe to call on all platforms and tests.
  static Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    if (!isAndroid) return;
    try {
      final deviceInfo = DeviceInfoPlugin();
      final androidInfo = await deviceInfo.androidInfo;
      _isAndroidTV = androidInfo.systemFeatures.contains(
        'android.software.leanback',
      );
    } catch (_) {
      _isAndroidTV = false;
    }
  }
}
