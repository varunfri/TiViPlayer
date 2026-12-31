import 'package:flutter/material.dart';
import '../models/channel.dart';
import '../providers/tv_state_provider.dart';
import 'audio_capability_service.dart';

/// Next automatic Android decoder/engine fallback when playback or video rendering fails.
enum AndroidPlaybackFallback { none, libmpvSoftware, exoPlayer }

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
  /// Returns an empty string when passthrough should be disabled (including on
  /// speaker, wired headphones, or Bluetooth where raw bitstreams cause silence).
  static String resolveMpvAudioSpdif({
    required bool isAndroid,
    required AudioOutputMode outputMode,
    required AndroidAudioCapabilities capabilities,
    required bool isSoftwareFallback,
  }) {
    if (!isAndroid || outputMode == AudioOutputMode.stereo) return '';
    if (!capabilities.activeRoute.supportsRawPassthrough) return '';
    if (outputMode == AudioOutputMode.passthrough) return fullSpdifCodecs;
    if (isSoftwareFallback) return '';
    return capabilities.mpvSpdifValue;
  }

  /// Resolves libmpv's `audio-channels` value so Dolby/Spatializer-capable routes
  /// preserve multichannel beds while plain built-in speakers get clean stereo downmix.
  static String resolveMpvAudioChannels({
    required AudioOutputMode outputMode,
    required AndroidAudioCapabilities capabilities,
    required bool isSoftwareFallback,
  }) {
    if (outputMode == AudioOutputMode.stereo) return 'stereo';
    if (outputMode == AudioOutputMode.passthrough &&
        capabilities.activeRoute.supportsRawPassthrough) {
      return 'auto-safe';
    }
    if (capabilities.activeRoute == AudioOutputRoute.speaker &&
        !capabilities.canSpatialize) {
      return 'stereo';
    }
    if (isSoftwareFallback && !capabilities.supportsMultichannel) {
      return 'stereo';
    }
    return 'auto-safe';
  }

  /// Resolves libmpv's `af` audio filter chain for cross-platform audio enhancement.
  /// Automatically bypasses filtering during raw bitstream passthrough, bypasses
  /// [AudioEnhancementMode.richSpatial] when native Atmos / Spatializer is already active,
  /// and returns `''` whenever [supportsLavfiFilters] is false (the safe default) because
  /// both `media_kit_libs_android_video` (libmpv v1.1.7) and `media_kit_libs_macos_video`
  /// (libmpv-darwin-build 1.1.4) compile FFmpeg with `--disable-all` / `--disable-filters`
  /// and omit `highpass`, `dynaudnorm`, `extrastereo`, `aresample`, and `abuffer`/`abuffersink`.
  static String resolveMpvAudioFilters({
    required AudioEnhancementMode enhancementMode,
    required bool isPassthroughActive,
    required AndroidAudioCapabilities capabilities,
    bool isAndroid = false,
    bool supportsLavfiFilters = false,
  }) {
    if (isAndroid ||
        !supportsLavfiFilters ||
        isPassthroughActive ||
        enhancementMode == AudioEnhancementMode.off) {
      return '';
    }
    switch (enhancementMode) {
      case AudioEnhancementMode.off:
        return '';
      case AudioEnhancementMode.dialogueBoost:
        return 'lavfi=[highpass=f=80,equalizer=f=2200:t=q:w=1.2:g=4,equalizer=f=4500:t=q:w=1.5:g=2,dynaudnorm=f=150:g=5:p=0.92]';
      case AudioEnhancementMode.nightMode:
        return 'lavfi=[dynaudnorm=f=150:g=5:m=6:p=0.90:r=0.9]';
      case AudioEnhancementMode.richSpatial:
        if (capabilities.supportsDolbyAtmos) return '';
        return 'lavfi=[equalizer=f=90:t=q:w=1.0:g=3,equalizer=f=8000:t=q:w=1.0:g=2.5,extrastereo=m=1.25]';
    }
  }

  /// Resolves libmpv's native `audio-normalize-downmix` property (`yes`/`no`).
  /// Safe on all platforms including Android and macOS (uses libswresample, zero lavfi).
  static String resolveMpvAudioNormalizeDownmix({
    required AudioEnhancementMode enhancementMode,
    required bool isPassthroughActive,
  }) {
    if (isPassthroughActive) return 'no';
    return switch (enhancementMode) {
      AudioEnhancementMode.dialogueBoost ||
      AudioEnhancementMode.nightMode => 'yes',
      AudioEnhancementMode.off || AudioEnhancementMode.richSpatial => 'no',
    };
  }

  /// Safe gain multiplier applied on libmpv builds where lavfi DSP filters are
  /// unavailable (Android, macOS, iOS) so Dialogue Boost and Night Mode have an
  /// immediate, zero-latency audible effect without touching video or `af`.
  static double resolveMpvEnhancementVolumeScale({
    required AudioEnhancementMode enhancementMode,
    required bool isAndroid,
    required bool isPassthroughActive,
    bool supportsLavfiFilters = false,
  }) {
    if (isPassthroughActive) return 1.0;
    if (!isAndroid && supportsLavfiFilters) return 1.0;
    return switch (enhancementMode) {
      AudioEnhancementMode.dialogueBoost => 1.12,
      AudioEnhancementMode.nightMode => 0.85,
      AudioEnhancementMode.off || AudioEnhancementMode.richSpatial => 1.0,
    };
  }

  /// Suggests the best enhancement preset for the currently active route.
  static String recommendedEnhancementHint(
    AndroidAudioCapabilities capabilities,
  ) {
    if (capabilities.supportsPassthrough) {
      return 'Recommended: Original (keeps Atmos/surround bitstream intact)';
    }
    if (capabilities.supportsDolbyAtmos) {
      return 'Recommended: Original or Dialogue Boost (device Spatial Audio is active)';
    }
    if (capabilities.activeRoute == AudioOutputRoute.speaker) {
      return 'Recommended: Dialogue Boost or Night Mode for clearer speaker audio';
    }
    return 'Recommended: Dialogue Boost or Rich / Spatial';
  }

  /// Returns true when [pixelFormat] indicates a 10-bit or higher video format
  /// (e.g. `p010`, `yuv420p10le`, `p012`) that commonly fails on Android GLES `hwdec`.
  static bool isTenBitPixelFormat(String? pixelFormat) {
    if (pixelFormat == null || pixelFormat.isEmpty) return false;
    final lower = pixelFormat.toLowerCase();
    return lower.contains('p010') ||
        lower.contains('p012') ||
        lower.contains('p016') ||
        lower.contains('p10') ||
        lower.contains('10le') ||
        lower.contains('10be') ||
        lower.contains('p12') ||
        lower.contains('12le') ||
        lower.contains('12be');
  }

  /// Detects unambiguous fatal libmpv video decoder / HW uploader / chain errors.
  /// Intentionally ignores warnings and isolated single-frame decode hiccups so
  /// live streams and seeks never trigger unnecessary engine switching.
  static bool isVideoDecoderFailureLog({
    required String prefix,
    required String level,
    required String text,
  }) {
    final p = prefix.toLowerCase();
    final lvl = level.toLowerCase();
    final t = text.toLowerCase();

    if (lvl != 'error' && lvl != 'fatal') return false;

    final isVideoComponent =
        p.contains('vd') ||
        p.contains('vf') ||
        p.contains('vo') ||
        p.contains('autoconvert') ||
        p.contains('hwdec') ||
        p.contains('ffmpeg/video') ||
        p.contains('cplayer');
    if (!isVideoComponent) return false;

    return t.contains('failed to create hw uploader') ||
        t.contains('cannot convert decoder/filter output') ||
        t.contains('could not initialize video chain') ||
        t.contains("can't find video conversion") ||
        t.contains('failed to initialize decoder') ||
        t.contains('no video decoder') ||
        (t.contains('could not open codec') && !t.contains('audio'));
  }

  /// Picks the next automatic Android engine/decoder fallback so unsupported
  /// formats (e.g. 10-bit HEVC Main 10, AV1 p010, MKV) recover automatically:
  /// libmpv HW -> libmpv SW -> ExoPlayer/Media3 (or ExoPlayer -> libmpv SW).
  static AndroidPlaybackFallback nextAndroidFallback({
    required bool isAndroid,
    required bool currentlyUsingExoPlayer,
    required bool hasDrm,
    required bool triedMpvSoftware,
    required bool triedExoPlayer,
  }) {
    if (!isAndroid) return AndroidPlaybackFallback.none;
    if (currentlyUsingExoPlayer) {
      if (!hasDrm && !triedMpvSoftware) {
        return AndroidPlaybackFallback.libmpvSoftware;
      }
      return AndroidPlaybackFallback.none;
    }
    // Currently on libmpv
    if (!triedMpvSoftware) {
      return AndroidPlaybackFallback.libmpvSoftware;
    }
    if (!triedExoPlayer) {
      return AndroidPlaybackFallback.exoPlayer;
    }
    return AndroidPlaybackFallback.none;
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
