import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Active physical/logical Android audio output route.
enum AudioOutputRoute { speaker, wired, bluetooth, hdmi, unknown }

extension AudioOutputRouteX on AudioOutputRoute {
  String get displayName => switch (this) {
    AudioOutputRoute.speaker => 'Speaker',
    AudioOutputRoute.wired => 'Wired / USB',
    AudioOutputRoute.bluetooth => 'Bluetooth',
    AudioOutputRoute.hdmi => 'HDMI / eARC',
    AudioOutputRoute.unknown => 'Default Output',
  };

  /// True only for routes that can carry raw compressed bitstream passthrough
  /// (`AC-3`, `E-AC-3`, `DTS`, `TrueHD`). Headphones, Bluetooth, and built-in
  /// speakers must always receive PCM / Spatializer audio instead.
  bool get supportsRawPassthrough =>
      this == AudioOutputRoute.hdmi || this == AudioOutputRoute.unknown;

  static AudioOutputRoute fromWireName(String? value) {
    return switch (value?.toLowerCase()) {
      'speaker' => AudioOutputRoute.speaker,
      'wired' => AudioOutputRoute.wired,
      'bluetooth' => AudioOutputRoute.bluetooth,
      'hdmi' => AudioOutputRoute.hdmi,
      _ => AudioOutputRoute.unknown,
    };
  }
}

/// Snapshot of Android output audio capabilities relevant to Dolby Atmos,
/// surround passthrough (AC-3 / E-AC-3 / DTS / TrueHD), and Spatial Audio
/// for the **currently active output route**.
class AndroidAudioCapabilities {
  final AudioOutputRoute activeRoute;
  final String? activeDeviceName;
  final Set<String> encodings;
  final int maxChannelCount;
  final bool hasDolbyAtmosDecoder;
  final bool hasEac3Decoder;
  final bool hasAc3Decoder;
  final bool hasDtsDecoder;
  final bool spatializerAvailable;
  final bool spatializerEnabled;
  final bool canSpatialize;

  const AndroidAudioCapabilities({
    this.activeRoute = AudioOutputRoute.unknown,
    this.activeDeviceName,
    this.encodings = const {},
    this.maxChannelCount = 2,
    this.hasDolbyAtmosDecoder = false,
    this.hasEac3Decoder = false,
    this.hasAc3Decoder = false,
    this.hasDtsDecoder = false,
    this.spatializerAvailable = false,
    this.spatializerEnabled = false,
    this.canSpatialize = false,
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
    final rawName = map['activeDeviceName'];
    final activeDeviceName = rawName is String && rawName.trim().isNotEmpty
        ? rawName.trim()
        : null;

    return AndroidAudioCapabilities(
      activeRoute: AudioOutputRouteX.fromWireName(
        map['activeRoute'] as String?,
      ),
      activeDeviceName: activeDeviceName,
      encodings: Set.unmodifiable(encodings),
      maxChannelCount: maxChannelCount,
      hasDolbyAtmosDecoder: map['hasDolbyAtmosDecoder'] == true,
      hasEac3Decoder: map['hasEac3Decoder'] == true,
      hasAc3Decoder: map['hasAc3Decoder'] == true,
      hasDtsDecoder: map['hasDtsDecoder'] == true,
      spatializerAvailable: map['spatializerAvailable'] == true,
      spatializerEnabled: map['spatializerEnabled'] == true,
      canSpatialize: map['canSpatialize'] == true,
    );
  }

  /// True when the **active route** genuinely supports Dolby Atmos or
  /// Android Spatializer spatialization for multichannel content.
  bool get supportsDolbyAtmos {
    if (activeRoute == AudioOutputRoute.hdmi) {
      return encodings.contains('eac3-joc') ||
          (canSpatialize && spatializerEnabled);
    }
    if (activeRoute == AudioOutputRoute.wired ||
        activeRoute == AudioOutputRoute.bluetooth) {
      return canSpatialize || (spatializerAvailable && spatializerEnabled);
    }
    if (activeRoute == AudioOutputRoute.speaker) {
      return canSpatialize;
    }
    return encodings.contains('eac3-joc') ||
        hasDolbyAtmosDecoder ||
        canSpatialize ||
        (spatializerAvailable && spatializerEnabled);
  }

  /// True if the active route advertises compressed surround bitstream passthrough.
  bool get supportsPassthrough =>
      activeRoute.supportsRawPassthrough && encodings.isNotEmpty;

  /// True if the active route supports multichannel PCM, Spatializer, or surround passthrough.
  bool get supportsMultichannel =>
      maxChannelCount > 2 ||
      canSpatialize ||
      ((activeRoute == AudioOutputRoute.wired ||
              activeRoute == AudioOutputRoute.bluetooth) &&
          spatializerAvailable &&
          spatializerEnabled) ||
      (activeRoute.supportsRawPassthrough &&
          (encodings.contains('ac3') ||
              encodings.contains('eac3') ||
              encodings.contains('eac3-joc') ||
              encodings.contains('dts') ||
              encodings.contains('dts-hd') ||
              encodings.contains('truehd')));

  /// Comma-separated codec list suitable for libmpv's `audio-spdif` property.
  /// Maps `eac3-joc` to `eac3` since libmpv passes Atmos JOC inside the E-AC-3 stream.
  String get mpvSpdifValue {
    if (!activeRoute.supportsRawPassthrough) return '';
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

  /// Concise human-readable description including active route & capability status.
  String get summaryLabel {
    final prefix = activeRoute == AudioOutputRoute.unknown
        ? ''
        : '${activeRoute.displayName} • ';
    if (activeRoute == AudioOutputRoute.hdmi &&
        encodings.contains('eac3-joc')) {
      return '${prefix}Dolby Atmos (E-AC-3 JOC) passthrough supported';
    }
    if (activeRoute == AudioOutputRoute.unknown &&
        encodings.contains('eac3-joc')) {
      return 'Dolby Atmos (E-AC-3 JOC) passthrough supported';
    }
    if (activeRoute == AudioOutputRoute.speaker && !canSpatialize) {
      return '${prefix}Stereo PCM (Atmos unavailable on speaker)';
    }
    if (canSpatialize ||
        (spatializerAvailable &&
            spatializerEnabled &&
            (activeRoute == AudioOutputRoute.wired ||
                activeRoute == AudioOutputRoute.bluetooth))) {
      return '${prefix}Spatial Audio / Atmos active';
    }
    if (encodings.contains('truehd') || encodings.contains('dts-hd')) {
      return '${prefix}HD surround passthrough (${mpvSpdifValue.toUpperCase()})';
    }
    if (encodings.contains('eac3') ||
        encodings.contains('ac3') ||
        encodings.contains('dts')) {
      return '${prefix}Surround passthrough (${mpvSpdifValue.toUpperCase()})';
    }
    if (hasDolbyAtmosDecoder && activeRoute == AudioOutputRoute.unknown) {
      return 'Dolby Atmos decoder detected';
    }
    if (hasEac3Decoder || hasAc3Decoder || hasDtsDecoder) {
      return '${prefix}Native Dolby/DTS decoder available';
    }
    if (maxChannelCount > 2) {
      return '${prefix}Multichannel PCM ($maxChannelCount ch)';
    }
    return '${prefix}Stereo PCM output';
  }
}

/// Queries Android output audio capabilities over the native MethodChannel and
/// dispatches live route/Spatializer changes. Returns [AndroidAudioCapabilities.unsupported]
/// safely on non-Android platforms or headless test environments.
class AudioCapabilityService {
  static const MethodChannel _channel = MethodChannel('com.app.tvplayer/pip');
  static AndroidAudioCapabilities? _cached;
  static final List<void Function(AndroidAudioCapabilities)> _listeners = [];

  static void addCapabilitiesListener(
    void Function(AndroidAudioCapabilities) listener,
  ) {
    if (!_listeners.contains(listener)) {
      _listeners.add(listener);
    }
  }

  static void removeCapabilitiesListener(
    void Function(AndroidAudioCapabilities) listener,
  ) {
    _listeners.remove(listener);
  }

  /// Called by [SystemPipService]'s shared MethodChannel handler when Android
  /// detects headphones, Bluetooth, HDMI, or Spatializer state changes.
  static void handleNativeCapabilitiesUpdate(Map<Object?, Object?> raw) {
    final next = AndroidAudioCapabilities.fromMap(raw);
    _cached = next;
    for (final listener in List.of(_listeners)) {
      listener(next);
    }
  }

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
