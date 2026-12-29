import 'package:flutter/material.dart';
import '../models/channel.dart';
import '../providers/tv_state_provider.dart';
import 'audio_capability_service.dart';

/// Structured presentation metadata for a categorized playback error.
class PlaybackErrorInfo {
  final IconData icon;
  final Color color;
  final Color glowColor;
  final String badge;
  final String title;
  final String description;
  final bool isDrm;
  final bool isNoSignal;

  const PlaybackErrorInfo({
    required this.icon,
    required this.color,
    required this.glowColor,
    required this.badge,
    required this.title,
    required this.description,
    required this.isDrm,
    required this.isNoSignal,
  });
}

/// Encapsulates cross-platform video engine selection and error classification
/// extracted from VideoPlayerWidget for clean separation and unit testing.
class PlayerEngineRouter {
  static const String fullSpdifCodecs = 'ac3,eac3,dts,dts-hd,truehd';

  /// Determines whether Android playback should use ExoPlayer/Media3 rather than libmpv.
  static bool shouldUseAndroidExoPlayer({
    required bool isAndroid,
    required MobilePlayerEngine enginePreference,
    required Channel? channel,
  }) {
    if (!isAndroid) return false;
    if (enginePreference == MobilePlayerEngine.exoPlayer) return true;
    if (enginePreference == MobilePlayerEngine.libmpv) return false;

    if (channel == null) return false;
    if (channel.hasDrm) return true;

    final url = channel.streamUrl.toLowerCase();
    final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
    return path.endsWith('.mpd') ||
        path.contains('/dash') ||
        path.contains('/mpd/') ||
        path.endsWith('.ism');
  }

  /// Resolves libmpv's `audio-spdif` value for Android bitstream passthrough.
  /// Returns an empty string when passthrough should be disabled.
  static String resolveMpvAudioSpdif({
    required bool isAndroid,
    required AudioOutputMode outputMode,
    required AndroidAudioCapabilities capabilities,
    required bool isSoftwareFallback,
  }) {
    if (!isAndroid || outputMode == AudioOutputMode.stereo) return '';
    if (outputMode == AudioOutputMode.passthrough) return fullSpdifCodecs;
    if (isSoftwareFallback) return '';
    return capabilities.mpvSpdifValue;
  }

  /// Resolves libmpv's `audio-channels` value so Dolby/surround-capable Android
  /// devices are not unconditionally downmixed to stereo during fallback.
  static String resolveMpvAudioChannels({
    required AudioOutputMode outputMode,
    required AndroidAudioCapabilities capabilities,
    required bool isSoftwareFallback,
  }) {
    if (outputMode == AudioOutputMode.stereo) return 'stereo';
    if (outputMode == AudioOutputMode.passthrough) return 'auto-safe';
    if (isSoftwareFallback && !capabilities.supportsMultichannel) {
      return 'stereo';
    }
    return 'auto-safe';
  }

  /// Returns true when [error] looks like an HTTP/network transport failure
  /// rather than a local hardware/codec/decoder failure.
  static bool isNetworkOrHttpError(String error) {
    final lower = error.toLowerCase();
    return lower.contains('403') ||
        lower.contains('404') ||
        lower.contains('500') ||
        lower.contains('502') ||
        lower.contains('503') ||
        lower.contains('forbidden') ||
        lower.contains('not found') ||
        lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('connection reset') ||
        lower.contains('connection refused') ||
        lower.contains('failed to connect') ||
        lower.contains('ffurl_read') ||
        lower.contains('0xffffffc4');
  }

  /// Categorizes raw player/network error strings into user-facing diagnostics.
  static PlaybackErrorInfo categorizeError({
    required String error,
    required Channel? channel,
    required bool isMacOS,
  }) {
    final lower = error.toLowerCase();
    final bool isDrmStream =
        channel?.hasDrm == true ||
        lower.contains('drm') ||
        lower.contains('widevine') ||
        lower.contains('playready') ||
        lower.contains('clearkey') ||
        lower.contains('fairplay') ||
        (channel?.streamUrl.contains('/mpd') == true &&
            (lower.contains('404') ||
                lower.contains('mediacodec') ||
                lower.contains('playback failure') ||
                lower.contains('source error') ||
                lower.contains('failed to initialize')));

    if (isDrmStream) {
      return PlaybackErrorInfo(
        icon: Icons.security_rounded,
        color: const Color(0xFF06B6D4),
        glowColor: const Color(0xFF00E5FF),
        badge: 'WIDEVINE DRM PROTECTED',
        title: 'DRM Encrypted Broadcast',
        description: isMacOS
            ? 'Channel #${channel?.channelNumber ?? ""} (${channel?.name ?? ""}) requires Google Widevine CDM. macOS libmpv does not bundle Widevine; click below to launch in Chrome/Edge with hardware DRM or use an external player.'
            : 'Channel #${channel?.channelNumber ?? ""} (${channel?.name ?? ""}) requires hardware DRM decryption. Native hardware pipeline initializing.',
        isDrm: true,
        isNoSignal: false,
      );
    }

    if (lower.contains('500') ||
        lower.contains('internal server error') ||
        lower.contains('target vector')) {
      return const PlaybackErrorInfo(
        icon: Icons.dns_rounded,
        color: Color(0xFFEF4444),
        glowColor: Color(0xFFF87171),
        badge: 'HTTP 500 SERVER ERROR',
        title: 'Upstream Ingest Server Error',
        description:
            'The stream proxy or broadcaster server returned an internal 500 error while parsing upstream target streams.',
        isDrm: false,
        isNoSignal: false,
      );
    }

    if (lower.contains('502') ||
        lower.contains('503') ||
        lower.contains('bad gateway') ||
        lower.contains('service unavailable') ||
        lower.contains('host offline')) {
      return const PlaybackErrorInfo(
        icon: Icons.cloud_sync_rounded,
        color: Color(0xFFF59E0B),
        glowColor: Color(0xFFFBBF24),
        badge: 'HTTP 503 SERVICE UNAVAILABLE',
        title: 'Transponder Warming Up',
        description:
            'The remote streaming host is warming up upstream sessions or temporarily unreachable. Automatic retry in progress...',
        isDrm: false,
        isNoSignal: false,
      );
    }

    if (lower.contains('403') ||
        lower.contains('forbidden') ||
        lower.contains('access denied')) {
      return const PlaybackErrorInfo(
        icon: Icons.block_rounded,
        color: Color(0xFFF97316),
        glowColor: Color(0xFFFB923C),
        badge: 'HTTP 403 FORBIDDEN',
        title: 'Access Forbidden / Token Expired',
        description:
            'The broadcast CDN server rejected this session. The streaming token, key signature, or user-agent has expired.',
        isDrm: false,
        isNoSignal: false,
      );
    }

    if (lower.contains('404') || lower.contains('not found')) {
      return const PlaybackErrorInfo(
        icon: Icons.satellite_alt_rounded,
        color: Color(0xFFEF4444),
        glowColor: Color(0xFFF87171),
        badge: 'NO SIGNAL (404)',
        title: 'Signal Lost / Feed Offline',
        description:
            'The streaming transponder returned 404 Not Found. This channel feed is temporarily offline or relocated.',
        isDrm: false,
        isNoSignal: true,
      );
    }

    if (lower.contains('codec') ||
        lower.contains('unsupported') ||
        lower.contains('format') ||
        lower.contains('demux')) {
      return const PlaybackErrorInfo(
        icon: Icons.video_file_rounded,
        color: Color(0xFFA855F7),
        glowColor: Color(0xFFC084FC),
        badge: 'FORMAT UNSUPPORTED',
        title: 'Incompatible Stream Codec',
        description:
            'The audio/video container or encoding profile is not supported by the platform AV demuxer.',
        isDrm: false,
        isNoSignal: false,
      );
    }

    if (lower.contains('timeout') ||
        lower.contains('timed out') ||
        lower.contains('connection refused') ||
        lower.contains('socket') ||
        lower.contains('failed to open')) {
      return const PlaybackErrorInfo(
        icon: Icons.satellite_alt_rounded,
        color: Color(0xFFEF4444),
        glowColor: Color(0xFFF87171),
        badge: 'NO SIGNAL',
        title: 'No Broadcast Signal',
        description:
            'No broadcast signal received from the transponder. Checking alternative stream feeds or re-establishing connection.',
        isDrm: false,
        isNoSignal: true,
      );
    }

    return const PlaybackErrorInfo(
      icon: Icons.tv_off_rounded,
      color: Color(0xFFEF4444),
      glowColor: Color(0xFFF87171),
      badge: 'NO SIGNAL',
      title: 'Playback Interrupted',
      description:
          'Unable to receive broadcast packets. Check your network connection or zap to an alternate channel.',
      isDrm: false,
      isNoSignal: true,
    );
  }
}
