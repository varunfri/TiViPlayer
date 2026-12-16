import 'package:flutter/foundation.dart';
import 'package:volume_controller/volume_controller.dart';

/// Controls the OS / device media audio level directly (instead of software
/// in-app attenuation) on Android, iOS, macOS, Windows, and Linux.
class DeviceVolumeService {
  static Future<double> getVolume() async {
    if (kIsWeb) return 1.0;
    try {
      return (await VolumeController.instance.getVolume()).clamp(0.0, 1.0);
    } catch (_) {
      return 1.0;
    }
  }

  static Future<void> setVolume(
    double volume, {
    bool showSystemUI = false,
  }) async {
    if (kIsWeb) return;
    try {
      VolumeController.instance.showSystemUI = showSystemUI;
      await VolumeController.instance.setVolume(volume.clamp(0.0, 1.0));
    } catch (_) {}
  }
}
