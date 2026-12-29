import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Snapshot of Android output audio capabilities relevant to Dolby Atmos,
/// surround passthrough (AC-3 / E-AC-3 / DTS / TrueHD), and Spatial Audio.
class AndroidAudioCapabilities {
  final Set<String> encodings;
  final int maxChannelCount;
  final bool hasDolbyAtmosDecoder;
  final bool hasEac3Decoder;
  final bool hasAc3Decoder;
  final bool hasDtsDecoder;
  final bool spatializerAvailable;
  final bool spatializerEnabled;

  const AndroidAudioCapabilities({
    this.encodings = const {},
    this.maxChannelCount = 2,
    this.hasDolbyAtmosDecoder = false,
    this.hasEac3Decoder = false,
    this.hasAc3Decoder = false,
    this.hasDtsDecoder = false,
    this.spatializerAvailable = false,
    this.spatializerEnabled = false,
  });

  static const AndroidAudioCapabilities unsupported =
      AndroidAudioCapabilities();

  factory AndroidAudioCapabilities.fromMap(Map<Object?, Object?> map) {
    final rawEncodings = map['encodings'];
    final encodings = <String>{};
    if (rawEncodings is Iterable) {
      for (final item in rawEncodings) {
        if (item is String && item.isNotEmpty) {
          encodings.add(item.toLowerCase());
        }
      }
    }

    final rawMaxChannels = map['maxChannelCount'];
    final maxChannelCount = rawMaxChannels is int && rawMaxChannels > 0
        ? rawMaxChannels
        : 2;

    return AndroidAudioCapabilities(
      encodings: Set.unmodifiable(encodings),
      maxChannelCount: maxChannelCount,
      hasDolbyAtmosDecoder: map['hasDolbyAtmosDecoder'] == true,
      hasEac3Decoder: map['hasEac3Decoder'] == true,
      hasAc3Decoder: map['hasAc3Decoder'] == true,
      hasDtsDecoder: map['hasDtsDecoder'] == true,
      spatializerAvailable: map['spatializerAvailable'] == true,
      spatializerEnabled: map['spatializerEnabled'] == true,
    );
  }

  /// True if the device/output supports Dolby Atmos directly (E-AC-3 JOC),
  /// has a platform Dolby Atmos decoder, or has Android Spatializer enabled.
  bool get supportsDolbyAtmos =>
      encodings.contains('eac3-joc') ||
      hasDolbyAtmosDecoder ||
      (spatializerAvailable && spatializerEnabled);

  /// True if any compressed surround bitstream passthrough encoding is advertised.
  bool get supportsPassthrough => encodings.isNotEmpty;

  /// True if the device supports more than 2 output channels or compressed surround codecs.
  bool get supportsMultichannel =>
      maxChannelCount > 2 ||
      encodings.contains('ac3') ||
      encodings.contains('eac3') ||
      encodings.contains('eac3-joc') ||
      encodings.contains('dts') ||
      encodings.contains('dts-hd') ||
      encodings.contains('truehd');

  /// Comma-separated codec list suitable for libmpv's `audio-spdif` property.
  /// Maps `eac3-joc` to `eac3` since libmpv passes Atmos JOC inside the E-AC-3 stream.
  String get mpvSpdifValue {
    final codecs = <String>[];
    if (encodings.contains('ac3')) codecs.add('ac3');
    if (encodings.contains('eac3') || encodings.contains('eac3-joc')) {
      codecs.add('eac3');
    }
    if (encodings.contains('dts')) codecs.add('dts');
    if (encodings.contains('dts-hd')) codecs.add('dts-hd');
    if (encodings.contains('truehd')) codecs.add('truehd');
    return codecs.join(',');
  }

  /// Concise human-readable description for Settings UI.
  String get summaryLabel {
    if (encodings.contains('eac3-joc')) {
      return 'Dolby Atmos (E-AC-3 JOC) passthrough supported';
    }
    if (hasDolbyAtmosDecoder) {
      return 'Dolby Atmos decoder detected';
    }
    if (encodings.contains('truehd') || encodings.contains('dts-hd')) {
      return 'HD surround passthrough supported (${mpvSpdifValue.toUpperCase()})';
    }
    if (encodings.contains('eac3') ||
        encodings.contains('ac3') ||
        encodings.contains('dts')) {
      return 'Surround passthrough supported (${mpvSpdifValue.toUpperCase()})';
    }
    if (spatializerAvailable && spatializerEnabled) {
      return 'Spatial Audio active';
    }
    if (hasEac3Decoder || hasAc3Decoder || hasDtsDecoder) {
      return 'Native Dolby/DTS decoder available';
    }
    if (maxChannelCount > 2) {
      return 'Multichannel PCM ($maxChannelCount ch)';
    }
    return 'Stereo PCM output';
  }
}

/// Queries Android output audio capabilities over the native MethodChannel.
/// Returns [AndroidAudioCapabilities.unsupported] safely on non-Android platforms
/// or headless test environments without platform channels.
class AudioCapabilityService {
  static const MethodChannel _channel = MethodChannel('com.app.tvplayer/pip');
  static AndroidAudioCapabilities? _cached;

  /// Returns cached capabilities (or queries native Android once).
  static Future<AndroidAudioCapabilities> getCapabilities({
    bool forceRefresh = false,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return AndroidAudioCapabilities.unsupported;
    }
    if (!forceRefresh && _cached != null) {
      return _cached!;
    }
    try {
      final result = await _channel.invokeMethod<Map<Object?, Object?>>(
        'getAudioCapabilities',
      );
      if (result != null) {
        _cached = AndroidAudioCapabilities.fromMap(result);
        return _cached!;
      }
    } catch (e) {
      debugPrint('[AudioCapabilityService] getAudioCapabilities error: $e');
    }
    return _cached ?? AndroidAudioCapabilities.unsupported;
  }

  /// Last cached capabilities snapshot without invoking a platform call.
  static AndroidAudioCapabilities get cachedCapabilities =>
      _cached ?? AndroidAudioCapabilities.unsupported;

  @visibleForTesting
  static void setCachedForTesting(AndroidAudioCapabilities? value) {
    _cached = value;
  }
}
