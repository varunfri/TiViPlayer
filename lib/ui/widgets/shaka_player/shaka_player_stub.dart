import 'package:flutter/material.dart';

Widget buildShakaPlayer({
  Key? key,
  required String url,
  required bool isPlaying,
  required bool isMuted,
  String? drmLicenseUrl,
  Map<String, String>? headers,
  BoxFit fit = BoxFit.contain,
  VoidCallback? onPlay,
  VoidCallback? onPause,
  ValueChanged<String>? onError,
  VoidCallback? onLoaded,
  void Function(Duration position, Duration duration)? onProgress,
  void Function(Future<void> Function(Duration target) seekFn)? onSeekReady,
}) {
  return const SizedBox.shrink();
}
