import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:video_player/video_player.dart' as vp;
import '../../models/channel.dart';
import '../../providers/tv_state_provider.dart';
import '../../services/screen_wake_service.dart';
import '../../services/system_pip_service.dart';
import '../../services/app_platform.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../services/external_player_service.dart';
import '../../ui/theme.dart';
import 'tv_toast.dart';
import 'cached_logo_image.dart';
import 'shaka_player/shaka_player_view.dart';
import '../../services/audio_capability_service.dart';
import '../../services/hls_manifest_prober.dart';
import '../../services/player_engine_router.dart';

class VideoPlayerWidget extends StatefulWidget {
  final Channel? channel;
  final bool isMuted;
  final VideoScaleMode scaleMode;
  final bool isPlaying;
  final ValueChanged<bool>? onErrorChanged;

  const VideoPlayerWidget({
    super.key,
    required this.channel,
    this.isMuted = false,
    this.scaleMode = VideoScaleMode.cover,
    this.isPlaying = true,
    this.onErrorChanged,
  });

  @override
  State<VideoPlayerWidget> createState() => _VideoPlayerWidgetState();
}

class _VideoPlayerWidgetState extends State<VideoPlayerWidget> {
  static final http.Client _httpClient = http.Client();

  // Desktop / macOS playback engine (libmpv)
  Player? _player;
  VideoController? _videoController;

  // Android playback engine (Google ExoPlayer / Media3 via video_player)
  vp.VideoPlayerController? _androidController;

  // Web playback engine (Google Shaka Player via flutter_shaka)
  String? _webStreamUrl;

  // In-App Web Player Engine (HTML5 Shaka Player + Widevine CDM for DRM streams on Mobile/Desktop WebView)
  WebViewController? _webViewController;
  bool _isUsingWebPlayer = false;

  bool _isInitializing = false;
  bool _isInitialized = false;
  String? _errorMessage;

  void _setErrorMessage(String? error) {
    final hadError = _errorMessage != null;
    _errorMessage = error;
    final hasError = _errorMessage != null;
    if (hadError != hasError) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          widget.onErrorChanged?.call(hasError);
        }
      });
    }
  }

  bool _isBuffering = false;

  Timer? _bufferingDebounceTimer;
  Timer? _bufferingWatchdogTimer;
  StreamSubscription? _bufferingSubscription;
  StreamSubscription? _errorSubscription;
  StreamSubscription? _playingSubscription;
  StreamSubscription? _positionSubscription;
  StreamSubscription? _durationSubscription;
  StreamSubscription? _bufferSubscription;
  StreamSubscription? _logSubscription;
  bool _mpvConfigured = false;
  String? _lastAppliedMpvSpdif;
  String? _lastAppliedMpvChannels;
  String? _lastAppliedMpvAf;
  String? _lastAppliedMpvNormalizeDownmix;

  // Auto-retry & diagnostics state
  Timer? _autoRetryTimer;
  int _autoRetryCountdown = 5;
  int _retryCount = 0;
  bool _isAutoRetrying = false;
  bool _showTechnicalDetails = false;
  MobilePlayerEngine? _lastMobileEngine;
  AudioOutputMode? _lastAudioOutputMode;
  AudioEnhancementMode? _lastAudioEnhancementMode;
  AudioOutputRoute? _lastAudioRoute;
  Duration? _pendingResumePosition;
  bool _fallbackToLibmpvSoftware = false;
  bool _forceSoftwareDecoding = false;
  bool _forceAndroidExoPlayer = false;
  bool _triedMpvSoftware = false;
  bool _triedAndroidExoPlayer = false;
  bool _isSwitchingFallback = false;
  Timer? _videoHealthTimer;
  int _streamGeneration = 0;
  int _androidControllerGeneration = 0;

  bool get _useAndroidExoPlayer =>
      _forceAndroidExoPlayer ||
      (!_fallbackToLibmpvSoftware &&
          PlayerEngineRouter.shouldUseAndroidExoPlayer(
            isAndroid: AppPlatform.isAndroid,
            enginePreference: context
                .read<TvStateProvider>()
                .mobilePlayerEngine,
            channel: widget.channel,
          ));

  /// On mobile, hardware media volume (STREAM_MUSIC) controls loudness, so keep
  /// internal player gain at full (100 / 1.0) unless explicitly muted.
  double _effectiveMpvVolume(
    double volume,
    bool isMuted, {
    double enhancementScale = 1.0,
  }) {
    if (isMuted) return 0.0;
    final base = AppPlatform.isMobile
        ? 100.0
        : (volume.clamp(0.0, 1.0)) * 100.0;
    return (base * enhancementScale).clamp(0.0, 115.0);
  }

  double _effectiveExoVolume(double volume, bool isMuted) {
    if (isMuted) return 0.0;
    if (AppPlatform.isMobile) return 1.0;
    return volume.clamp(0.0, 1.0);
  }

  @override
  void initState() {
    super.initState();
    final tvState = context.read<TvStateProvider>();
    _lastMobileEngine = tvState.mobilePlayerEngine;
    _lastAudioOutputMode = tvState.audioOutputMode;
    _lastAudioEnhancementMode = tvState.audioEnhancementMode;
    _lastAudioRoute = tvState.audioCapabilities.activeRoute;
    if (_useAndroidExoPlayer) {
      try {
        tvState.registerPlaybackRateCallback((rate) {
          _androidController?.setPlaybackSpeed(rate);
        });
        tvState.registerVolumeCallback((volume, isMuted) {
          _androidController?.setVolume(_effectiveExoVolume(volume, isMuted));
        });
        tvState.registerSeekCallback((target) async {
          await _androidController?.seekTo(target);
        });
      } catch (_) {}
    } else if (!AppPlatform.isWeb) {
      _ensurePlayerInitialized();
    }
    if (widget.channel != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.channel != null) {
          _openStream(widget.channel!.streamUrl);
        }
      });
    }
  }

  void _onAndroidControllerUpdate() {
    if (!mounted ||
        _androidController == null ||
        _androidControllerGeneration != _streamGeneration) {
      return;
    }
    final val = _androidController!.value;
    if (val.hasError) {
      _cancelVideoHealthWatchdog();
      final err = val.errorDescription ?? 'Android ExoPlayer playback failure';
      debugPrint('[VideoPlayerWidget] Android ExoPlayer error: $err');
      if (AppPlatform.isMacOS &&
          widget.channel?.inAppWebPlayerUrl != null &&
          !_isUsingWebPlayer) {
        debugPrint(
          '[VideoPlayerWidget] ExoPlayer error, switching to In-App Web Player...',
        );
        _initInAppWebPlayer(widget.channel!.inAppWebPlayerUrl!);
        return;
      }
      final currentUrl = widget.channel?.streamUrl;
      if (AppPlatform.isAndroid &&
          currentUrl != null &&
          !PlayerEngineRouter.isNetworkOrHttpError(err) &&
          _triggerAndroidFallback(
            currentUrl,
            reason: 'ExoPlayer error: $err',
          )) {
        return;
      }
      if (_errorMessage == null) {
        setState(() {
          _setErrorMessage(err);
          _isInitializing = false;
          _isBuffering = false;
        });
        _startAutoRetry();
      }
    } else {
      if (val.isBuffering != _isBuffering) {
        setState(() {
          _isBuffering = val.isBuffering;
        });
      }
      if (val.isInitialized) {
        if (val.size.width > 0 && val.size.height > 0) {
          _cancelVideoHealthWatchdog();
        }
        final tvState = context.read<TvStateProvider>();
        Duration buf = Duration.zero;
        if (val.buffered.isNotEmpty) {
          buf = val.buffered.last.end;
        }
        tvState.updatePlaybackProgress(
          position: val.position,
          duration: val.duration,
          buffer: buf,
        );
      }
    }
  }

  void _resetAppliedMpvAudioState() {
    _lastAppliedMpvSpdif = null;
    _lastAppliedMpvChannels = null;
    _lastAppliedMpvAf = null;
    _lastAppliedMpvNormalizeDownmix = null;
  }

  Future<void> _applyLiveMpvAudioSettings({
    required AudioOutputMode outputMode,
    required AudioEnhancementMode enhancementMode,
    required AndroidAudioCapabilities capabilities,
    required bool hwDecodingEnabled,
    required bool applyOutputMode,
    required double volume,
    required bool isMuted,
  }) async {
    if (_player == null || _useAndroidExoPlayer) return;
    try {
      final dynamic platform = _player!.platform;
      final bool useSoftware = _forceSoftwareDecoding || !hwDecodingEnabled;
      final String spdif = PlayerEngineRouter.resolveMpvAudioSpdif(
        isAndroid: AppPlatform.isAndroid,
        outputMode: outputMode,
        capabilities: capabilities,
        isSoftwareFallback: useSoftware,
      );
      final String channels = PlayerEngineRouter.resolveMpvAudioChannels(
        outputMode: outputMode,
        capabilities: capabilities,
        isSoftwareFallback: useSoftware,
      );
      final bool isPassthroughActive = spdif.isNotEmpty;
      final String filters = PlayerEngineRouter.resolveMpvAudioFilters(
        enhancementMode: enhancementMode,
        isPassthroughActive: isPassthroughActive,
        capabilities: capabilities,
        isAndroid: AppPlatform.isAndroid,
      );
      final String normalizeDownmix =
          PlayerEngineRouter.resolveMpvAudioNormalizeDownmix(
            enhancementMode: enhancementMode,
            isPassthroughActive: isPassthroughActive,
          );
      final double volumeScale =
          PlayerEngineRouter.resolveMpvEnhancementVolumeScale(
            enhancementMode: enhancementMode,
            isAndroid: AppPlatform.isAndroid,
            isPassthroughActive: isPassthroughActive,
          );
      if (AppPlatform.isAndroid && applyOutputMode) {
        if (spdif != _lastAppliedMpvSpdif) {
          try {
            await platform?.setProperty('audio-spdif', spdif);
            _lastAppliedMpvSpdif = spdif;
          } catch (e) {
            debugPrint('[VideoPlayerWidget] audio-spdif update failed: $e');
          }
        }
        if (channels != _lastAppliedMpvChannels) {
          try {
            await platform?.setProperty('audio-channels', channels);
            _lastAppliedMpvChannels = channels;
          } catch (e) {
            debugPrint('[VideoPlayerWidget] audio-channels update failed: $e');
          }
        }
      }
      if (normalizeDownmix != _lastAppliedMpvNormalizeDownmix) {
        try {
          await platform?.setProperty(
            'audio-normalize-downmix',
            normalizeDownmix,
          );
          _lastAppliedMpvNormalizeDownmix = normalizeDownmix;
        } catch (e) {
          debugPrint(
            '[VideoPlayerWidget] audio-normalize-downmix update failed: $e',
          );
        }
      }
      if (filters != (_lastAppliedMpvAf ?? '')) {
        try {
          await platform?.setProperty('af', filters);
          _lastAppliedMpvAf = filters;
        } catch (e) {
          debugPrint(
            '[VideoPlayerWidget] af filter unsupported ("$filters"): $e',
          );
          try {
            await platform?.setProperty('af', '');
            _lastAppliedMpvAf = '';
          } catch (_) {}
        }
      }
      await _player?.setVolume(
        _effectiveMpvVolume(volume, isMuted, enhancementScale: volumeScale),
      );
      debugPrint(
        '[VideoPlayerWidget][mpv] liveAudio route=${capabilities.activeRoute.name} mode=${outputMode.name} spdif="$spdif" channels=$channels downmix=$normalizeDownmix enhance=${enhancementMode.name} scale=$volumeScale af="$filters"',
      );
    } catch (e) {
      debugPrint('[VideoPlayerWidget] Failed to update live mpv audio: $e');
    }
  }

  Future<void> _configureMpvProperties() async {
    if (_player == null || _mpvConfigured) return;
    _mpvConfigured = true;
    final tvState = mounted ? context.read<TvStateProvider>() : null;
    final bool hwDecodingEnabled = tvState?.hardwareDecoding ?? true;
    final AudioOutputMode audioOutputMode =
        tvState?.audioOutputMode ?? AudioOutputMode.auto;
    final AudioEnhancementMode audioEnhancementMode =
        tvState?.audioEnhancementMode ?? AudioEnhancementMode.off;
    try {
      final dynamic platform = _player!.platform;
      AndroidAudioCapabilities capabilities =
          AndroidAudioCapabilities.unsupported;
      String spdif = '';
      if (AppPlatform.isAndroid) {
        capabilities = await AudioCapabilityService.getCapabilities();
        // media_kit defaults to ao=opensles on Android, which is deprecated on
        // Android 11+ and often produces no audio on modern phones, Android TV,
        // and Bluetooth routes. Prefer Android's native AudioTrack with OpenSL ES fallback.
        await platform?.setProperty('ao', 'audiotrack,opensles');
        await platform?.setProperty('audio-fallback-to-null', 'yes');
        await platform?.setProperty('mute', 'no');
        await platform?.setProperty('aid', 'auto');
        final bool useSoftware = _forceSoftwareDecoding || !hwDecodingEnabled;
        spdif = PlayerEngineRouter.resolveMpvAudioSpdif(
          isAndroid: AppPlatform.isAndroid,
          outputMode: audioOutputMode,
          capabilities: capabilities,
          isSoftwareFallback: useSoftware,
        );
        final String channels = PlayerEngineRouter.resolveMpvAudioChannels(
          outputMode: audioOutputMode,
          capabilities: capabilities,
          isSoftwareFallback: useSoftware,
        );
        await platform?.setProperty('audio-spdif', spdif);
        await platform?.setProperty('audio-channels', channels);
        _lastAppliedMpvSpdif = spdif;
        _lastAppliedMpvChannels = channels;
        debugPrint(
          '[VideoPlayerWidget][mpv] audioMode=${audioOutputMode.name} spdif="$spdif" channels=$channels caps=${capabilities.summaryLabel}',
        );
        if (useSoftware) {
          // Software FFmpeg/dav1d decoding for 10-bit AV1 (p010) and unsupported HW codecs
          await platform?.setProperty('hwdec', 'no');
          await platform?.setProperty('vd-lavc-threads', '4');
        } else {
          await platform?.setProperty('hwdec', 'auto-safe');
        }
      }
      final bool isPassthroughActive = spdif.isNotEmpty;
      final String normalizeDownmix =
          PlayerEngineRouter.resolveMpvAudioNormalizeDownmix(
            enhancementMode: audioEnhancementMode,
            isPassthroughActive: isPassthroughActive,
          );
      try {
        await platform?.setProperty(
          'audio-normalize-downmix',
          normalizeDownmix,
        );
        _lastAppliedMpvNormalizeDownmix = normalizeDownmix;
      } catch (e) {
        debugPrint(
          '[VideoPlayerWidget] audio-normalize-downmix init failed: $e',
        );
      }
      final String filters = PlayerEngineRouter.resolveMpvAudioFilters(
        enhancementMode: audioEnhancementMode,
        isPassthroughActive: isPassthroughActive,
        capabilities: capabilities,
        isAndroid: AppPlatform.isAndroid,
      );
      if (filters.isNotEmpty || (_lastAppliedMpvAf ?? '').isNotEmpty) {
        try {
          await platform?.setProperty('af', filters);
          _lastAppliedMpvAf = filters;
        } catch (e) {
          debugPrint(
            '[VideoPlayerWidget] af filter unsupported ("$filters"): $e',
          );
          try {
            await platform?.setProperty('af', '');
            _lastAppliedMpvAf = '';
          } catch (_) {}
        }
      } else {
        _lastAppliedMpvAf = '';
      }
      await platform?.setProperty(
        'user-agent',
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36',
      );
      await platform?.setProperty('network-timeout', '20');
      await platform?.setProperty(
        'demuxer-lavf-o',
        'seg_max_retry=5,strict=experimental,allowed_extensions=ALL,reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
      );
    } catch (e) {
      _mpvConfigured = false;
      debugPrint('[VideoPlayerWidget] Failed to configure mpv properties: $e');
    }
  }

  void _ensurePlayerInitialized() {
    if (_player != null && _videoController != null) return;

    try {
      final tvState = context.read<TvStateProvider>();
      _mpvConfigured = false;
      _resetAppliedMpvAudioState();
      _player = Player(
        configuration: PlayerConfiguration(
          bufferSize: tvState.bufferSizeBytes,
          logLevel: MPVLogLevel.warn,
        ),
      );

      _videoController = VideoController(
        _player!,
        configuration: VideoControllerConfiguration(
          enableHardwareAcceleration:
              tvState.hardwareDecoding && !_forceSoftwareDecoding,
        ),
      );

      final playerRef = _player!;
      _logSubscription = playerRef.stream.log.listen((log) {
        if (!mounted || _player != playerRef) return;
        final prefix = log.prefix.toLowerCase();
        final level = log.level.toLowerCase();
        if (level == 'error' ||
            level == 'fatal' ||
            prefix.contains('ao') ||
            prefix.contains('ad') ||
            prefix.contains('af') ||
            prefix.contains('lavfi') ||
            prefix.contains('audio') ||
            prefix.contains('vo') ||
            prefix.contains('vd') ||
            prefix.contains('autoconvert') ||
            prefix.contains('cplayer')) {
          debugPrint(
            '[VideoPlayerWidget][mpv:${log.prefix}][${log.level}] ${log.text}',
          );
        }
        final currentUrl = widget.channel?.streamUrl;
        if (AppPlatform.isAndroid &&
            currentUrl != null &&
            !_isSwitchingFallback &&
            PlayerEngineRouter.isVideoDecoderFailureLog(
              prefix: log.prefix,
              level: log.level,
              text: log.text,
            )) {
          _triggerAndroidFallback(
            currentUrl,
            reason: 'mpv ${log.prefix}: ${log.text}',
          );
        }
      });

      try {
        playerRef.setVolume(
          _effectiveMpvVolume(tvState.volume, tvState.isMuted),
        );
        playerRef.setRate(tvState.playbackRate);
        tvState.registerPlayer(playerRef);
        tvState.registerSeekCallback((target) async {
          await _player?.seek(target);
        });
      } catch (_) {}

      _bufferingSubscription = playerRef.stream.buffering.listen((isBuffering) {
        if (!mounted || _player != playerRef) return;
        if (isBuffering) {
          _bufferingDebounceTimer?.cancel();
          _bufferingDebounceTimer = Timer(const Duration(milliseconds: 400), () {
            if (mounted && _player == playerRef && playerRef.state.buffering) {
              setState(() {
                _isBuffering = true;
              });
              // Safety watchdog: prevent indefinite spinner if stream events desync
              _bufferingWatchdogTimer?.cancel();
              _bufferingWatchdogTimer = Timer(const Duration(seconds: 5), () {
                if (mounted && _isBuffering) {
                  setState(() {
                    _isBuffering = false;
                  });
                }
              });
            }
          });
        } else {
          _bufferingDebounceTimer?.cancel();
          _bufferingWatchdogTimer?.cancel();
          if (_isBuffering) {
            setState(() {
              _isBuffering = false;
            });
          }
        }
      });

      _playingSubscription = playerRef.stream.playing.listen((isPlaying) {
        if (!mounted || _player != playerRef) return;
        if (isPlaying && _isBuffering) {
          _bufferingDebounceTimer?.cancel();
          _bufferingWatchdogTimer?.cancel();
          setState(() {
            _isBuffering = false;
          });
        }
      });

      _durationSubscription = playerRef.stream.duration.listen((dur) {
        if (!mounted || _player != playerRef) return;
        final tvState = context.read<TvStateProvider>();
        if (_pendingResumePosition != null &&
            dur > const Duration(seconds: 15) &&
            _pendingResumePosition! < dur - const Duration(seconds: 10)) {
          final target = _pendingResumePosition!;
          _pendingResumePosition = null;
          playerRef.seek(target);
        }
        tvState.updatePlaybackProgress(
          position: playerRef.state.position,
          duration: dur,
          buffer: playerRef.state.buffer,
        );
      });

      _bufferSubscription = playerRef.stream.buffer.listen((buf) {
        if (!mounted || _player != playerRef) return;
        final tvState = context.read<TvStateProvider>();
        tvState.updatePlaybackProgress(
          position: playerRef.state.position,
          duration: playerRef.state.duration,
          buffer: buf,
        );
      });

      _positionSubscription = playerRef.stream.position.listen((pos) {
        if (!mounted || _player != playerRef) return;
        if (pos > Duration.zero && _isBuffering) {
          _bufferingDebounceTimer?.cancel();
          _bufferingWatchdogTimer?.cancel();
          setState(() {
            _isBuffering = false;
          });
        }
        final w = playerRef.state.width ?? 0;
        final h = playerRef.state.height ?? 0;
        if (w > 0 && h > 0) {
          _cancelVideoHealthWatchdog();
        }
        final tvState = context.read<TvStateProvider>();
        tvState.updatePlaybackProgress(
          position: pos,
          duration: playerRef.state.duration,
          buffer: playerRef.state.buffer,
        );
      });

      _errorSubscription = playerRef.stream.error.listen((error) {
        if (!mounted || _player != playerRef || _errorMessage != null) return;
        debugPrint('[VideoPlayerWidget] stream.error: $error');

        // Ignore transient browser DOM play interruptions on Web
        final lower = error.toLowerCase();
        if (lower.contains('interrupted because the media was removed') ||
            lower.contains('play() request was interrupted') ||
            lower.contains('notallowederror') ||
            lower.contains('user didn\'t interact') ||
            lower.contains('abort_err')) {
          debugPrint(
            '[VideoPlayerWidget] Ignored transient Web DOM play interruption: $error',
          );
          return;
        }

        // If it's a TCP timeout (0xffffffc4 / -60 / ETIMEDOUT) or temporary connection stall,
        // retry the desktop stream automatically rather than falling back to webview
        if (lower.contains('ffurl_read') ||
            lower.contains('0xffffffc4') ||
            lower.contains('connection reset') ||
            lower.contains('connection refused') ||
            lower.contains('timed out') ||
            lower.contains('timeout')) {
          debugPrint(
            '[VideoPlayerWidget] Transient network read timeout ($error), initiating auto-reconnect...',
          );
          setState(() {
            _setErrorMessage(error);
            _isInitializing = false;
            _isBuffering = false;
          });
          _startAutoRetry();
          return;
        }

        final currentUrl = widget.channel?.streamUrl;
        if (AppPlatform.isAndroid &&
            currentUrl != null &&
            !PlayerEngineRouter.isNetworkOrHttpError(error) &&
            _triggerAndroidFallback(currentUrl, reason: 'mpv error: $error')) {
          return;
        }

        if (!AppPlatform.isWeb &&
            widget.channel?.inAppWebPlayerUrl != null &&
            !(currentUrl?.contains('/teleplay/stream/') ?? false) &&
            !_isUsingWebPlayer) {
          debugPrint(
            '[VideoPlayerWidget] Desktop stream error ($error), switching to In-App Web Player: ${widget.channel!.inAppWebPlayerUrl}',
          );
          _initInAppWebPlayer(widget.channel!.inAppWebPlayerUrl!);
          return;
        }
        setState(() {
          _setErrorMessage(error);
          _isInitializing = false;
          _isBuffering = false;
        });
        _startAutoRetry();
      });
    } catch (e) {
      debugPrint('[VideoPlayerWidget] Native player init notice: $e');
    }
  }

  @override
  void activate() {
    super.activate();
    if (widget.isPlaying && _player != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.isPlaying &&
            _player != null &&
            !_player!.state.playing &&
            !_player!.state.completed) {
          _player!.play();
        }
      });
      Future.delayed(const Duration(milliseconds: 200), () {
        if (mounted &&
            widget.isPlaying &&
            _player != null &&
            !_player!.state.playing &&
            !_player!.state.completed) {
          _player!.play();
        }
      });
    }
  }

  @override
  void didUpdateWidget(VideoPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.channel?.streamUrl != oldWidget.channel?.streamUrl) {
      _cancelAutoRetry();
      _bufferingDebounceTimer?.cancel();
      _retryCount = 0;
      _showTechnicalDetails = false;
      _isBuffering = false;
      _resetFallbackFlags();
      if (widget.channel != null) {
        _openStream(widget.channel!.streamUrl);
      } else {
        if (_useAndroidExoPlayer) {
          _androidController?.pause();
        } else if (AppPlatform.isWeb) {
          _webStreamUrl = null;
        } else {
          _player?.stop();
        }
        setState(() {
          _isInitialized = false;
        });
      }
    } else {
      // 1. Dynamic Mute / Unmute reactive handler
      if (widget.isMuted != oldWidget.isMuted) {
        if (_isUsingWebPlayer && _webViewController != null) {
          _webViewController!.runJavaScript('''
            (function() {
              const v = document.getElementById("jiotv_go_player") || document.querySelector("video");
              if (v) v.muted = ${widget.isMuted};
            })();
          ''');
        } else if (_useAndroidExoPlayer) {
          final tvState = context.read<TvStateProvider>();
          _androidController?.setVolume(
            _effectiveExoVolume(tvState.volume, widget.isMuted),
          );
        } else if (_player != null) {
          final tvState = context.read<TvStateProvider>();
          _player!.setVolume(
            _effectiveMpvVolume(tvState.volume, widget.isMuted),
          );
        }
      }
      // 2. Dynamic Play / Stop reactive handler
      if (widget.isPlaying != oldWidget.isPlaying) {
        if (!widget.isPlaying) _cancelVideoHealthWatchdog();
        ScreenWakeService.keepScreenOn(widget.isPlaying);
        if (_isUsingWebPlayer && _webViewController != null) {
          _webViewController!.runJavaScript('''
            (function() {
              const v = document.getElementById("jiotv_go_player") || document.querySelector("video");
              if (v) {
                if (${widget.isPlaying}) {
                  v.play().catch(function() {});
                } else {
                  v.pause();
                }
              }
            })();
          ''');
        } else if (_useAndroidExoPlayer) {
          if (widget.isPlaying) {
            _androidController?.play();
          } else {
            _androidController?.pause();
          }
        } else if (_player != null) {
          if (widget.isPlaying) {
            if (AppPlatform.isAndroid) {
              SystemPipService.requestAudioFocus().ignore();
            }
            _player!.play();
          } else {
            _player!.pause();
          }
        }
      }
    }
  }

  void _cancelVideoHealthWatchdog() {
    _videoHealthTimer?.cancel();
    _videoHealthTimer = null;
  }

  /// Starts a single wall-clock 8s check after a player finishes opening.
  /// Only triggers fallback when audio/playback has genuinely advanced >= 2s
  /// while video dimensions remain 0x0 (prevents false swaps on resumed VODs).
  void _startVideoHealthWatchdog(String streamUrl, int generation) {
    _cancelVideoHealthWatchdog();
    if (!AppPlatform.isAndroid || !widget.isPlaying || _isSwitchingFallback) {
      return;
    }
    final startPos = _currentLivePosition() ?? Duration.zero;
    _videoHealthTimer = Timer(const Duration(seconds: 8), () {
      if (!mounted ||
          generation != _streamGeneration ||
          widget.channel?.streamUrl != streamUrl ||
          !widget.isPlaying ||
          _isSwitchingFallback ||
          !_isInitialized ||
          _isBuffering) {
        return;
      }
      final currentPos = _currentLivePosition() ?? Duration.zero;
      if (currentPos - startPos < const Duration(seconds: 2)) {
        return;
      }
      if (_useAndroidExoPlayer) {
        final sz = _androidController?.value.size ?? Size.zero;
        if (sz.width > 0 && sz.height > 0) return;
        _triggerAndroidFallback(
          streamUrl,
          reason:
              'ExoPlayer audio advancing (${currentPos.inSeconds}s) for 8s with zero video size',
        );
      } else {
        final w = _player?.state.width ?? 0;
        final h = _player?.state.height ?? 0;
        if (w > 0 && h > 0) return;
        _triggerAndroidFallback(
          streamUrl,
          reason:
              'mpv audio advancing (${currentPos.inSeconds}s) for 8s with zero video frames (${w}x$h)',
        );
      }
    });
  }

  void _resetFallbackFlags() {
    _cancelVideoHealthWatchdog();
    _fallbackToLibmpvSoftware = false;
    _forceSoftwareDecoding = false;
    _forceAndroidExoPlayer = false;
    _triedMpvSoftware = false;
    _triedAndroidExoPlayer = false;
    _isSwitchingFallback = false;
  }

  /// Automatically transitions across Android decoders/engines when a codec or
  /// format fails to render video frames (e.g. 10-bit HEVC Main 10 / AV1 p010):
  /// `libmpv HW -> libmpv SW -> ExoPlayer/Media3` (or `ExoPlayer -> libmpv SW`).
  bool _triggerAndroidFallback(String streamUrl, {required String reason}) {
    if (!mounted ||
        widget.channel?.streamUrl != streamUrl ||
        _isSwitchingFallback ||
        !AppPlatform.isAndroid) {
      return false;
    }
    final currentlyUsingExo = _useAndroidExoPlayer;
    final tvState = context.read<TvStateProvider>();
    final next = PlayerEngineRouter.nextAndroidFallback(
      isAndroid: AppPlatform.isAndroid,
      currentlyUsingExoPlayer: currentlyUsingExo,
      hasDrm: widget.channel?.hasDrm == true,
      triedMpvSoftware: _triedMpvSoftware,
      triedExoPlayer: _triedAndroidExoPlayer,
    );
    if (next == AndroidPlaybackFallback.none) return false;

    _cancelVideoHealthWatchdog();
    final livePos = _currentLivePosition();
    final liveDur = currentlyUsingExo
        ? _androidController?.value.duration
        : _player?.state.duration;
    if (livePos != null && liveDur != null && liveDur > Duration.zero) {
      tvState.updatePlaybackProgress(position: livePos, duration: liveDur);
    }
    tvState.flushPlaybackPosition();

    _isSwitchingFallback = true;
    switch (next) {
      case AndroidPlaybackFallback.libmpvSoftware:
        _triedMpvSoftware = true;
        _fallbackToLibmpvSoftware = true;
        _forceSoftwareDecoding = true;
        _forceAndroidExoPlayer = false;
        debugPrint(
          '[VideoPlayerWidget] Fallback -> libmpv software decoding ($reason)',
        );
        TvToast.show(
          context,
          'Compatibility mode',
          duration: const Duration(seconds: 2),
        );
        break;
      case AndroidPlaybackFallback.exoPlayer:
        _triedAndroidExoPlayer = true;
        _forceAndroidExoPlayer = true;
        _fallbackToLibmpvSoftware = false;
        _forceSoftwareDecoding = false;
        debugPrint(
          '[VideoPlayerWidget] Fallback -> Android ExoPlayer/Media3 ($reason)',
        );
        TvToast.show(
          context,
          'Alternate player',
          duration: const Duration(seconds: 2),
        );
        break;
      case AndroidPlaybackFallback.none:
        _isSwitchingFallback = false;
        return false;
    }

    _openStream(
      streamUrl,
      preserveFallbackFlags: true,
      overrideResumePosition: livePos,
      awaitEngineDisposal: true,
    ).whenComplete(() {
      _isSwitchingFallback = false;
    });
    return true;
  }

  Duration? _currentLivePosition() {
    if (_useAndroidExoPlayer && _androidController != null) {
      return _androidController!.value.position;
    }
    if (_player != null) {
      return _player!.state.position;
    }
    return null;
  }

  Future<void> _openStream(
    String streamUrl, {
    bool preserveFallbackFlags = false,
    Duration? overrideResumePosition,
    bool awaitEngineDisposal = false,
  }) async {
    final int generation = ++_streamGeneration;
    _cancelVideoHealthWatchdog();
    if (!preserveFallbackFlags) {
      _resetFallbackFlags();
    }
    _disposeWebPlayer();
    _cancelAutoRetry();
    _bufferingDebounceTimer?.cancel();
    _pendingResumePosition = null;
    final tvState = context.read<TvStateProvider>();
    if (!preserveFallbackFlags) {
      if (_useAndroidExoPlayer) {
        _triedAndroidExoPlayer = true;
      } else if (!tvState.hardwareDecoding) {
        _triedMpvSoftware = true;
      }
    }
    final double initialVolume = tvState.volume;
    final double initialPlaybackRate = tvState.playbackRate;
    if (overrideResumePosition != null &&
        overrideResumePosition > const Duration(seconds: 3)) {
      _pendingResumePosition = overrideResumePosition;
    } else {
      try {
        _pendingResumePosition = await tvState.getSavedPlaybackPosition(
          streamUrl,
        );
      } catch (_) {}
    }
    if (!mounted || generation != _streamGeneration) return;
    if (_useAndroidExoPlayer) {
      // Dispose inactive libmpv engine before initializing ExoPlayer to prevent TV memory leaks.
      if (awaitEngineDisposal) {
        await _disposePlayerAsync();
      } else {
        _disposePlayer();
      }
      if (!mounted) return;
      tvState.registerPlaybackRateCallback((rate) {
        _androidController?.setPlaybackSpeed(rate);
      });
      tvState.registerVolumeCallback((volume, isMuted) {
        _androidController?.setVolume(_effectiveExoVolume(volume, isMuted));
      });
      tvState.registerSeekCallback((target) async {
        await _androidController?.seekTo(target);
      });
    } else if (!AppPlatform.isWeb) {
      if (awaitEngineDisposal) {
        await _disposeAndroidPlayerAsync();
        await _disposePlayerAsync();
      } else {
        _disposeAndroidPlayer();
      }
      if (!mounted) return;
      _ensurePlayerInitialized();
    }

    setState(() {
      _isInitializing = true;
      _isInitialized = false;
      _setErrorMessage(null);
    });

    try {
      final List<String> candidateUrls = [];

      final Map<String, String> requestHeaders = {
        'User-Agent':
            'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36',
        'Accept': '*/*',
        'Connection': 'keep-alive',
      };

      // Extract numeric channelId if available:
      String? channelId;
      if (widget.channel?.tvgId != null &&
          RegExp(r'^\d+$').hasMatch(widget.channel!.tvgId!)) {
        channelId = widget.channel!.tvgId;
      } else {
        final match = RegExp(
          r'/(?:live/)?(?:mpd/)?(\d+)(?:\.m3u8|\.mpd)?(?:\?|$)',
        ).firstMatch(streamUrl);
        channelId = match?.group(1);
      }

      // DRM License and Headers setup for ExoPlayer (Android) & Shaka Player:
      String? drmLicenseUrl = widget.channel?.drmLicenseUrl;
      if (drmLicenseUrl == null || drmLicenseUrl.isEmpty) {
        if (channelId != null &&
            (streamUrl.contains('/mpd') || widget.channel?.hasDrm == true)) {
          try {
            final u = Uri.parse(streamUrl);
            drmLicenseUrl = '${u.origin}/live/key/$channelId';
          } catch (_) {}
        }
      }

      if (drmLicenseUrl != null && drmLicenseUrl.isNotEmpty) {
        requestHeaders['x-drm-license-url'] = drmLicenseUrl;
      }

      if (widget.channel?.drmHeaders != null) {
        try {
          final decoded = jsonDecode(widget.channel!.drmHeaders!);
          if (decoded is Map) {
            decoded.forEach((key, value) {
              requestHeaders[key.toString()] = value.toString();
              requestHeaders['x-drm-header-${key.toString()}'] = value
                  .toString();
            });
          }
        } catch (_) {}
      }

      // Smart Stream Adaptation:
      // JioTV Go exports both DASH (/mpd/{id} or /live/mpd/{id}) and unencrypted AES-128 HLS (/live/{id}.m3u8).
      // Many channels (such as 143, 144, 154, 762) have an unencrypted AES-128 HLS stream at /live/{id}.m3u8
      // which plays directly in ExoPlayer (Android) and media_kit (macOS, Windows, Web) without Widevine CDM.

      if (channelId != null &&
          (streamUrl.contains('/mpd') || streamUrl.contains('/live/'))) {
        try {
          final u = Uri.parse(streamUrl);
          final hlsCandidate = '${u.origin}/live/$channelId.m3u8';
          if (hlsCandidate != streamUrl) {
            final isHlsValid = await _isStreamUrlReachable(
              hlsCandidate,
              requestHeaders,
            );
            if (isHlsValid) {
              candidateUrls.add(hlsCandidate);
              debugPrint(
                '[VideoPlayerWidget] Found working unencrypted HLS stream: $hlsCandidate',
              );
            } else {
              debugPrint(
                '[VideoPlayerWidget] HLS candidate is unavailable (404) for $hlsCandidate',
              );
            }
          }
        } catch (_) {}
      }

      // Always ensure the streamUrl is present in candidates
      if (!candidateUrls.contains(streamUrl)) {
        candidateUrls.add(streamUrl);
      }

      // Android Candidate Fallback Extensions:
      if (AppPlatform.isAndroid) {
        // 1. Android Emulator Host loopback mapping:
        if (streamUrl.contains('localhost') ||
            streamUrl.contains('127.0.0.1')) {
          final emulatorUrl = streamUrl
              .replaceAll('localhost', '10.0.2.2')
              .replaceAll('127.0.0.1', '10.0.2.2');
          if (!candidateUrls.contains(emulatorUrl)) {
            candidateUrls.add(emulatorUrl);
          }
        }
        // 2. HTTPS to HTTP cleartext fallback (for local media servers with optional SSL):
        if (streamUrl.startsWith('https://')) {
          final httpFallback = 'http://${streamUrl.substring(8)}';
          if (!candidateUrls.contains(httpFallback)) {
            candidateUrls.add(httpFallback);
          }
        }
      }

      // Probe HLS manifest headers to differentiate RFC 8216 VOD vs Live stream
      final probeCandidate = candidateUrls.firstWhere(
        (u) => u.toLowerCase().contains('.m3u8'),
        orElse: () => candidateUrls.first,
      );
      final isDirectMediaFile =
          probeCandidate.toLowerCase().contains('.mp4') ||
          probeCandidate.toLowerCase().contains('.mkv') ||
          probeCandidate.toLowerCase().contains('.avi') ||
          probeCandidate.toLowerCase().contains('.mov') ||
          probeCandidate.toLowerCase().contains('.ts');

      if (!isDirectMediaFile &&
          (probeCandidate.toLowerCase().contains('.m3u8') ||
              probeCandidate.toLowerCase().contains('/hls') ||
              (widget.channel?.isLive != false &&
                  !probeCandidate.toLowerCase().contains('/stream/')))) {
        HlsManifestProber.probeStream(
              probeCandidate,
              customHeaders: requestHeaders,
            )
            .then((probe) {
              if (!mounted || widget.channel?.streamUrl != streamUrl) return;
              if (probe.isInconclusive) return;
              final tvState = context.read<TvStateProvider>();
              if (probe.isVod) {
                tvState.setManifestStreamType(
                  isVod: true,
                  probedDuration: probe.totalDuration,
                );
              } else if (probe.isLive) {
                tvState.setManifestStreamType(isVod: false);
              }
            })
            .catchError((_) {});
      }

      // If no working unencrypted HLS stream was found on macOS desktop DRM stream:
      if (AppPlatform.isMacOS &&
          candidateUrls.length == 1 &&
          widget.channel?.hasDrm == true) {
        debugPrint(
          '[VideoPlayerWidget] macOS DRM stream detected with no unencrypted HLS variant.',
        );
        if (mounted) {
          setState(() {
            _isInitializing = false;
            _isInitialized = false;
            _isUsingWebPlayer = false;
            _setErrorMessage(
              'Channel #${widget.channel?.channelNumber ?? ""} is protected with Google Widevine DRM.\nmacOS WebKit does not include Widevine CDM. Launch the external player in Chrome/Edge or default browser to watch this broadcast.',
            );
          });
        }
        return;
      }

      if (AppPlatform.isWeb) {
        // Web Platform Engine: Google Shaka Player (flutter_shaka)
        _webStreamUrl = candidateUrls.isNotEmpty
            ? candidateUrls.first
            : streamUrl;
        debugPrint(
          '[VideoPlayerWidget] Web Engine selected Shaka Player stream: $_webStreamUrl',
        );
        if (mounted) {
          setState(() {
            _isInitializing = false;
            _isInitialized = true;
            _setErrorMessage(null);
            _retryCount = 0;
          });
          ScreenWakeService.keepScreenOn(widget.isPlaying);
        }
        return;
      }

      if (_useAndroidExoPlayer) {
        // Android Engine: Native Google ExoPlayer / Media3 via video_player
        if (_androidController != null) {
          final old = _androidController!;
          _androidController = null;
          old.removeListener(_onAndroidControllerUpdate);
          old
              .pause()
              .then((_) => old.dispose())
              .catchError((_) => old.dispose());
        }

        Object? lastError;
        bool initializedSuccessfully = false;

        List<vp.VideoFormat?> getFormatHintsForUrl(String url) {
          final lower = url.toLowerCase();
          if (lower.contains('.mpd') ||
              lower.contains('/dash') ||
              lower.contains('/mpd/')) {
            return [vp.VideoFormat.dash];
          }
          if (lower.contains('.ism')) {
            return [vp.VideoFormat.ss];
          }
          if (lower.contains('.m3u8') ||
              lower.contains('/hls') ||
              lower.contains('format=m3u8') ||
              lower.contains('type=m3u8')) {
            return [vp.VideoFormat.hls, vp.VideoFormat.other];
          }
          if (lower.contains('.mp4') ||
              lower.contains('.mkv') ||
              lower.contains('.avi') ||
              lower.contains('.ts') ||
              lower.contains('/stream/') ||
              lower.contains('/movie/') ||
              lower.contains('/series/') ||
              widget.channel?.isVod == true) {
            return [vp.VideoFormat.other, vp.VideoFormat.hls];
          }
          return [vp.VideoFormat.hls, vp.VideoFormat.other];
        }

        candidateLoop:
        for (int i = 0; i < candidateUrls.length; i++) {
          final currentUrl = candidateUrls[i];
          final formatHints = getFormatHintsForUrl(currentUrl);

          for (final formatHint in formatHints) {
            final uri = Uri.parse(currentUrl);
            final controller = vp.VideoPlayerController.networkUrl(
              uri,
              formatHint: formatHint,
              httpHeaders: requestHeaders,
            );
            _androidController = controller;
            _androidControllerGeneration = generation;
            controller.addListener(_onAndroidControllerUpdate);

            try {
              await controller.initialize();
              initializedSuccessfully = true;
              if (_pendingResumePosition != null &&
                  controller.value.duration > const Duration(seconds: 15) &&
                  _pendingResumePosition! <
                      controller.value.duration - const Duration(seconds: 10)) {
                await controller.seekTo(_pendingResumePosition!);
              }
              _pendingResumePosition = null;
              await controller.setVolume(
                _effectiveExoVolume(initialVolume, widget.isMuted),
              );
              await controller.setPlaybackSpeed(initialPlaybackRate);
              if (widget.isPlaying) {
                await controller.play();
              }
              break candidateLoop;
            } catch (initErr) {
              lastError = initErr;
              debugPrint(
                '[VideoPlayerWidget] Candidate failed ($currentUrl, hint: $formatHint): $initErr',
              );
              controller.removeListener(_onAndroidControllerUpdate);
              await controller.dispose();
              _androidController = null;
            }
          }
        }

        if (!initializedSuccessfully) {
          if (AppPlatform.isAndroid &&
              !PlayerEngineRouter.isNetworkOrHttpError('${lastError ?? ''}') &&
              _triggerAndroidFallback(
                streamUrl,
                reason: 'ExoPlayer open failed: ${lastError ?? ''}',
              )) {
            return;
          }
          if (AppPlatform.isMacOS &&
              widget.channel?.inAppWebPlayerUrl != null) {
            debugPrint(
              '[VideoPlayerWidget] All Android ExoPlayer candidates failed. Seamlessly launching In-App Web Player...',
            );
            await _initInAppWebPlayer(widget.channel!.inAppWebPlayerUrl!);
            return;
          }
          throw lastError ?? Exception('Failed to initialize playback');
        }

        if (mounted && generation == _streamGeneration) {
          setState(() {
            _isInitializing = false;
            _isInitialized = true;
            _retryCount = 0;
          });
          ScreenWakeService.keepScreenOn(widget.isPlaying);
          _startVideoHealthWatchdog(streamUrl, generation);
        }
      } else {
        // media_kit (libmpv) Engine: Desktop & Android (Auto / LibMPV)
        await _configureMpvProperties();
        if (AppPlatform.isAndroid && widget.isPlaying) {
          await SystemPipService.requestAudioFocus();
        }
        if (_isInitialized) {
          await _player!.stop();
        }

        bool openedSuccessfully = false;
        Object? lastError;

        final userAgents = [
          requestHeaders['User-Agent'] ??
              'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36',
          'AppleCoreMedia/1.0.0.19G71 (Apple TV; U; CPU OS 15_6 like Mac OS X)',
          'VLC/3.0.18 LibVLC/3.0.18',
        ];

        for (final currentUrl in candidateUrls) {
          for (final ua in userAgents) {
            try {
              final headers = Map<String, String>.from(requestHeaders);
              headers['User-Agent'] = ua;
              try {
                await (_player!.platform as dynamic)?.setProperty(
                  'user-agent',
                  ua,
                );
              } catch (_) {}

              await _player!.open(
                Media(currentUrl, httpHeaders: headers),
                play: widget.isPlaying,
              );
              await _player!.setVolume(
                _effectiveMpvVolume(
                  initialVolume,
                  widget.isMuted,
                  enhancementScale:
                      PlayerEngineRouter.resolveMpvEnhancementVolumeScale(
                        enhancementMode:
                            _lastAudioEnhancementMode ??
                            AudioEnhancementMode.off,
                        isAndroid: AppPlatform.isAndroid,
                        isPassthroughActive:
                            (_lastAppliedMpvSpdif ?? '').isNotEmpty,
                      ),
                ),
              );
              await _player!.setRate(initialPlaybackRate);
              final openDuration = _player!.state.duration;
              if (_pendingResumePosition != null &&
                  openDuration > const Duration(seconds: 15) &&
                  _pendingResumePosition! <
                      openDuration - const Duration(seconds: 10)) {
                final target = _pendingResumePosition!;
                _pendingResumePosition = null;
                try {
                  await _player!.seek(target);
                } catch (_) {}
              }
              openedSuccessfully = true;
              break;
            } catch (desktopErr) {
              lastError = desktopErr;
              debugPrint(
                '[VideoPlayerWidget] Desktop stream candidate error on $currentUrl (UA: $ua): $desktopErr',
              );
            }
          }
          if (openedSuccessfully) break;
        }

        if (!openedSuccessfully) {
          if (AppPlatform.isAndroid &&
              !PlayerEngineRouter.isNetworkOrHttpError('${lastError ?? ''}') &&
              _triggerAndroidFallback(
                streamUrl,
                reason: 'libmpv open failed: ${lastError ?? ''}',
              )) {
            return;
          }
          if (!AppPlatform.isWeb &&
              widget.channel?.inAppWebPlayerUrl != null &&
              !streamUrl.contains('/teleplay/stream/')) {
            debugPrint(
              '[VideoPlayerWidget] Desktop playback engine failed. Seamlessly launching In-App Web Player...',
            );
            await _initInAppWebPlayer(widget.channel!.inAppWebPlayerUrl!);
            return;
          }
          throw lastError ?? Exception('Desktop playback engine failed');
        }

        if (mounted && generation == _streamGeneration) {
          setState(() {
            _isInitializing = false;
            _isInitialized = true;
            _retryCount = 0;
          });
          ScreenWakeService.keepScreenOn(widget.isPlaying);
          _startVideoHealthWatchdog(streamUrl, generation);
        }
      }
    } catch (e) {
      if (AppPlatform.isMacOS &&
          widget.channel?.inAppWebPlayerUrl != null &&
          !_isUsingWebPlayer) {
        debugPrint(
          '[VideoPlayerWidget] Stream initialization error: $e. Seamlessly falling back to In-App Web Player...',
        );
        await _initInAppWebPlayer(widget.channel!.inAppWebPlayerUrl!);
        return;
      }
      if (mounted && generation == _streamGeneration) {
        // Cold-start seamless recovery: for proxies warming up, silently retry up to 2 times
        // keeping the loading spinner active before splashing an error screen
        if (_retryCount < 2 &&
            widget.channel?.hasDrm != true &&
            !streamUrl.contains('/mpd/')) {
          _retryCount++;
          await Future.delayed(const Duration(milliseconds: 1200));
          if (mounted &&
              generation == _streamGeneration &&
              widget.channel?.streamUrl == streamUrl) {
            _openStream(streamUrl, preserveFallbackFlags: true);
          }
          return;
        }

        String msg = '$e';
        if (widget.channel?.hasDrm == true || streamUrl.contains('/mpd/')) {
          msg =
              'Protected DRM Stream (${widget.channel!.drmType?.toUpperCase() ?? "WIDEVINE"}). Hardware CDM required: $e';
        }
        setState(() {
          _isInitializing = false;
          _isInitialized = false;
          _setErrorMessage(msg);
        });
        _startAutoRetry();
      }
    }
  }

  void _startAutoRetry() {
    _autoRetryTimer?.cancel();
    if (_retryCount >= 4 || widget.channel?.hasDrm == true) {
      ScreenWakeService.keepScreenOn(false);
      setState(() {
        _isAutoRetrying = false;
      });
      return;
    }

    setState(() {
      _autoRetryCountdown = 5;
      _isAutoRetrying = true;
    });

    _autoRetryTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_autoRetryCountdown <= 1) {
        timer.cancel();
        _isAutoRetrying = false;
        _retryCount++;
        if (widget.channel != null) {
          _openStream(widget.channel!.streamUrl, preserveFallbackFlags: true);
        }
      } else {
        setState(() {
          _autoRetryCountdown--;
        });
      }
    });
  }

  void _cancelAutoRetry() {
    _autoRetryTimer?.cancel();
    if (_isAutoRetrying && mounted) {
      setState(() {
        _isAutoRetrying = false;
      });
    }
  }

  Future<bool> _isStreamUrlReachable(
    String url,
    Map<String, String> headers,
  ) async {
    try {
      final req = http.Request('GET', Uri.parse(url))
        ..headers.addAll(headers)
        ..followRedirects = true
        ..maxRedirects = 3;
      final streamedResponse = await _httpClient
          .send(req)
          .timeout(const Duration(milliseconds: 3500));
      streamedResponse.stream.listen((_) {}).cancel();
      return streamedResponse.statusCode >= 200 &&
          streamedResponse.statusCode < 400;
    } catch (_) {
      return false;
    }
  }

  Future<void> _initInAppWebPlayer(String url) async {
    if (AppPlatform.isWeb) {
      debugPrint(
        '[VideoPlayerWidget] In-App webview not supported on Flutter Web.',
      );
      return;
    }
    final lowerUrl = url.toLowerCase();
    if (lowerUrl.contains('.m3u8') ||
        lowerUrl.contains('.ts') ||
        lowerUrl.contains('.mpd')) {
      debugPrint(
        '[VideoPlayerWidget] In-App Web Player cannot load raw media stream ($url). Aborting web fallback.',
      );
      return;
    }
    await _stopNativePlayback();
    _cancelAutoRetry();

    setState(() {
      _isInitializing = true;
      _isInitialized = false;
      _isUsingWebPlayer = true;
      _setErrorMessage(null);
    });

    try {
      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted);

      if (AppPlatform.isMobile) {
        try {
          controller.setBackgroundColor(Colors.black);
        } catch (_) {}
      }

      controller.setOnConsoleMessage((message) {
        debugPrint(
          '[InAppWebPlayer JS] ${message.level.name}: ${message.message}',
        );
        final lower = message.message.toLowerCase();
        if (lower.contains('widevine not supported') ||
            lower.contains('requested_key_system_config_unsupported') ||
            lower.contains('shaka player critical error 6001') ||
            lower.contains('widevine drm error: 6001')) {
          if (AppPlatform.isMacOS && mounted && _errorMessage == null) {
            setState(() {
              _isInitializing = false;
              _isInitialized = false;
              _isUsingWebPlayer = false;
              _setErrorMessage(
                'Widevine DRM is not supported on macOS WebKit.\nThis channel requires Google Widevine CDM (supported on Android TV & Android devices).',
              );
            });
          }
        }
      });

      controller.addJavaScriptChannel(
        'FlutterHost',
        onMessageReceived: (JavaScriptMessage msg) {
          debugPrint('[InAppWebPlayer FlutterHost] ${msg.message}');
          final text = msg.message;
          if (text.startsWith('WIDEVINE_UNSUPPORTED')) {
            if (mounted && AppPlatform.isMacOS) {
              setState(() {
                _isInitializing = false;
                _isInitialized = false;
                _isUsingWebPlayer = false;
                _setErrorMessage(
                  'Widevine DRM stream detected.\nmacOS WebKit does not support Google Widevine CDM. This channel will play seamlessly on Android TV and Android devices.',
                );
              });
            }
          } else if (text == 'PLAYING') {
            if (mounted) {
              setState(() {
                _isInitializing = false;
                _isInitialized = true;
                _isBuffering = false;
                _setErrorMessage(null);
              });
              ScreenWakeService.keepScreenOn(widget.isPlaying);
            }
          }
        },
      );

      if (AppPlatform.isAndroid &&
          controller.platform is AndroidWebViewController) {
        final androidController =
            controller.platform as AndroidWebViewController;
        androidController.setOnPlatformPermissionRequest((request) {
          debugPrint(
            '[VideoPlayerWidget] In-app Web Player granting permission: ${request.types}',
          );
          request.grant();
        });
        androidController.setMediaPlaybackRequiresUserGesture(false);
      }

      final navigationDelegate = NavigationDelegate(
        onNavigationRequest: (NavigationRequest request) {
          if (request.url.contains('/player/')) {
            debugPrint(
              '[VideoPlayerWidget] Blocked redirect to broken /player/ endpoint: ${request.url}',
            );
            if (AppPlatform.isMacOS && mounted) {
              setState(() {
                _isInitializing = false;
                _isInitialized = false;
                _isUsingWebPlayer = false;
                _setErrorMessage(
                  'Widevine DRM stream detected.\nmacOS WebKit does not support Google Widevine CDM. This channel will play seamlessly on Android TV and Android devices.',
                );
              });
            }
            return NavigationDecision.prevent;
          }
          return NavigationDecision.navigate;
        },
        onPageStarted: (pageUrl) {
          debugPrint('[VideoPlayerWidget] In-app Web Player loading: $pageUrl');
          if (pageUrl.contains('/player/')) {
            debugPrint(
              '[VideoPlayerWidget] Caught redirect to /player/, restoring /mpd/ URL...',
            );
            controller.loadRequest(Uri.parse(url));
          }
        },
        onPageFinished: (pageUrl) {
          debugPrint(
            '[VideoPlayerWidget] In-app Web Player finished loading: $pageUrl',
          );
          if (pageUrl == 'about:blank') return;
          controller.runJavaScript('''
            (function() {
              try {
                // Prevent JavaScript inside player_drm.html from redirecting to /player/
                const origReplace = window.location.replace;
                window.location.replace = function(u) {
                  if (typeof u === "string" && u.includes("/player/")) {
                    console.warn("Prevented redirect to /player/:", u);
                    if (window.FlutterHost) {
                      window.FlutterHost.postMessage("WIDEVINE_UNSUPPORTED:redirect_to_player");
                    }
                    return;
                  }
                  origReplace.call(window.location, u);
                };

                const style = document.createElement("style");
                style.innerHTML = ".shaka-controls-container { display: none !important; } .unmute-overlay { display: none !important; } body { overflow: hidden !important; background-color: black !important; }";
                document.head.appendChild(style);

                const v = document.getElementById("jiotv_go_player") || document.querySelector("video");
                if (v) {
                  v.muted = ${widget.isMuted};
                  v.addEventListener("playing", function() {
                    if (window.FlutterHost) window.FlutterHost.postMessage("PLAYING");
                  });
                  v.play().catch(function() {});
                }
                const btn = document.getElementById("unmute-btn");
                if (btn) btn.click();

                // Proactively detect Widevine CDM support
                if (!window.navigator.requestMediaKeySystemAccess) {
                  if (window.FlutterHost) window.FlutterHost.postMessage("WIDEVINE_UNSUPPORTED:no_eme");
                } else {
                  window.navigator.requestMediaKeySystemAccess("com.widevine.alpha", [
                    { initDataTypes: ["cenc"], videoCapabilities: [{ contentType: 'video/mp4; codecs="avc1.42E01E"' }] }
                  ]).catch(function(err) {
                    if (window.FlutterHost) window.FlutterHost.postMessage("WIDEVINE_UNSUPPORTED:" + err);
                  });
                }
              } catch(e) {}
            })();
          ''');
          if (mounted && _errorMessage == null) {
            setState(() {
              _isInitializing = false;
              _isInitialized = true;
              _retryCount = 0;
            });
            ScreenWakeService.keepScreenOn(widget.isPlaying);
          }
        },
        onWebResourceError: (err) {
          debugPrint(
            '[VideoPlayerWidget] In-app Web Player resource error: ${err.description} (${err.errorCode})',
          );
        },
      );

      if (AppPlatform.isAndroid &&
          navigationDelegate.platform is AndroidNavigationDelegate) {
        final androidDelegate =
            navigationDelegate.platform as AndroidNavigationDelegate;
        androidDelegate.setOnSSlAuthError((error) => error.proceed());
      }

      controller.setNavigationDelegate(navigationDelegate);
      _webViewController = controller;
      await controller.loadRequest(Uri.parse(url));
    } catch (e) {
      debugPrint(
        '[VideoPlayerWidget] Failed to initialize in-app web player: $e',
      );
      if (mounted) {
        setState(() {
          _setErrorMessage('In-app player failed: $e');
          _isInitializing = false;
          _isUsingWebPlayer = false;
        });
        _startAutoRetry();
      }
    }
  }

  void _disposeWebPlayer() {
    if (_webViewController != null) {
      try {
        _webViewController!.loadRequest(Uri.parse('about:blank'));
      } catch (_) {}
      _webViewController = null;
    }
    _isUsingWebPlayer = false;
  }

  void _disposeAndroidPlayer() {
    _disposeWebPlayer();
    _cancelVideoHealthWatchdog();
    _bufferingDebounceTimer?.cancel();
    _bufferingWatchdogTimer?.cancel();
    try {
      final provider = context.read<TvStateProvider>();
      provider.registerVolumeCallback(null);
      provider.registerSeekCallback(null);
    } catch (_) {}
    if (_androidController != null) {
      final old = _androidController!;
      _androidController = null;
      old.removeListener(_onAndroidControllerUpdate);
      old.pause().then((_) => old.dispose()).catchError((_) => old.dispose());
    }
    _isBuffering = false;
    _isInitialized = false;
  }

  Future<void> _disposeAndroidPlayerAsync() async {
    _disposeWebPlayer();
    _cancelVideoHealthWatchdog();
    _bufferingDebounceTimer?.cancel();
    _bufferingWatchdogTimer?.cancel();
    try {
      final provider = context.read<TvStateProvider>();
      provider.registerVolumeCallback(null);
      provider.registerSeekCallback(null);
    } catch (_) {}
    final old = _androidController;
    _androidController = null;
    if (old != null) {
      old.removeListener(_onAndroidControllerUpdate);
      try {
        await old.pause().timeout(const Duration(milliseconds: 500));
      } catch (_) {}
      try {
        await old.dispose().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    _isBuffering = false;
    _isInitialized = false;
  }

  Future<void> _stopNativePlayback() async {
    _cancelVideoHealthWatchdog();
    _bufferingDebounceTimer?.cancel();
    _bufferingWatchdogTimer?.cancel();
    if (_useAndroidExoPlayer) {
      if (_androidController != null) {
        try {
          await _androidController!.pause();
        } catch (_) {}
      }
    } else if (AppPlatform.isWeb) {
      _webStreamUrl = null;
    } else {
      if (_player != null) {
        try {
          await _player!.stop();
        } catch (_) {}
      }
      if (AppPlatform.isAndroid) {
        SystemPipService.abandonAudioFocus().ignore();
      }
    }
    _isBuffering = false;
  }

  void _disposePlayer() {
    _disposeWebPlayer();
    _cancelVideoHealthWatchdog();
    _bufferingDebounceTimer?.cancel();
    _bufferingWatchdogTimer?.cancel();
    _bufferingSubscription?.cancel();
    _errorSubscription?.cancel();
    _playingSubscription?.cancel();
    _positionSubscription?.cancel();
    _durationSubscription?.cancel();
    _bufferSubscription?.cancel();
    _logSubscription?.cancel();
    _bufferingSubscription = null;
    _errorSubscription = null;
    _playingSubscription = null;
    _positionSubscription = null;
    _durationSubscription = null;
    _bufferSubscription = null;
    _logSubscription = null;
    _mpvConfigured = false;
    _resetAppliedMpvAudioState();
    if (_player != null) {
      try {
        final provider = context.read<TvStateProvider>();
        if (provider.activePlayer == _player) {
          provider.registerPlayer(null);
          provider.registerSeekCallback(null);
        }
      } catch (_) {}
      final playerToDispose = _player;
      _player = null;
      _videoController = null;
      try {
        playerToDispose?.stop();
        playerToDispose?.dispose();
      } catch (_) {}
    }
    _isBuffering = false;
    _isInitialized = false;
  }

  Future<void> _disposePlayerAsync() async {
    _disposeWebPlayer();
    _cancelVideoHealthWatchdog();
    _bufferingDebounceTimer?.cancel();
    _bufferingWatchdogTimer?.cancel();
    _bufferingSubscription?.cancel();
    _errorSubscription?.cancel();
    _playingSubscription?.cancel();
    _positionSubscription?.cancel();
    _durationSubscription?.cancel();
    _bufferSubscription?.cancel();
    _logSubscription?.cancel();
    _bufferingSubscription = null;
    _errorSubscription = null;
    _playingSubscription = null;
    _positionSubscription = null;
    _durationSubscription = null;
    _bufferSubscription = null;
    _logSubscription = null;
    _mpvConfigured = false;
    _resetAppliedMpvAudioState();
    final playerToDispose = _player;
    _player = null;
    _videoController = null;
    if (playerToDispose != null) {
      try {
        final provider = context.read<TvStateProvider>();
        if (provider.activePlayer == playerToDispose) {
          provider.registerPlayer(null);
          provider.registerSeekCallback(null);
        }
      } catch (_) {}
      try {
        await playerToDispose.stop().timeout(const Duration(milliseconds: 500));
      } catch (_) {}
      try {
        await playerToDispose.dispose().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    _isBuffering = false;
    _isInitialized = false;
  }

  @override
  void dispose() {
    try {
      final provider = context.read<TvStateProvider>();
      final livePos = _currentLivePosition();
      final liveDur = _useAndroidExoPlayer
          ? _androidController?.value.duration
          : _player?.state.duration;
      if (livePos != null && liveDur != null && liveDur > Duration.zero) {
        provider.updatePlaybackProgress(position: livePos, duration: liveDur);
      }
      provider.flushPlaybackPosition();
    } catch (_) {}
    ScreenWakeService.keepScreenOn(false);
    if (AppPlatform.isAndroid) {
      SystemPipService.abandonAudioFocus().ignore();
    }
    _disposeWebPlayer();
    try {
      final provider = context.read<TvStateProvider>();
      provider.registerPlaybackRateCallback(null);
      provider.registerVolumeCallback(null);
      provider.registerSeekCallback(null);
    } catch (_) {}
    _disposeAndroidPlayer();
    _disposePlayer();
    _cancelAutoRetry();
    widget.onErrorChanged?.call(false);
    super.dispose();
  }

  Widget _buildErrorView(BuildContext context, BoxConstraints constraints) {
    final tvState = context.read<TvStateProvider>();
    final channel = widget.channel;
    final errorInfo = PlayerEngineRouter.categorizeError(
      error: _errorMessage ?? '',
      channel: channel,
      isMacOS: AppPlatform.isMacOS,
    );
    final Color accentColor = errorInfo.color;
    final Color glowColor = errorInfo.glowColor;
    final bool isDrm = errorInfo.isDrm;

    final double width = constraints.maxWidth;
    final double height = constraints.maxHeight;

    // Responsive Tiers:
    // 1. Ultra-Compact: PiP / mini tiles (<160h or <260w)
    // 2. Mobile / Compact: Mobile portrait 16:9 & mobile landscape (<420h or <600w)
    // 3. Full: Standard TV / Desktop / Widescreen
    final bool isUltraCompact = height < 160 || width < 260;
    final bool isMobileClean = !isUltraCompact && (height < 420 || width < 600);
    final bool isCompact =
        !isUltraCompact && !isMobileClean && (height < 560 || width < 760);

    // ==========================================
    // TIER 1: ULTRA-COMPACT (PiP / Mini Grid Tiles)
    // ==========================================
    if (isUltraCompact) {
      return Container(
        color: const Color(0xFF090A0F),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: accentColor,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: glowColor.withValues(alpha: 0.9),
                          blurRadius: 6,
                          spreadRadius: 1,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(errorInfo.icon, size: 13, color: accentColor),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      errorInfo.badge,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                        color: accentColor,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              if (channel != null) ...[
                const SizedBox(height: 3),
                Text(
                  '#${channel.channelNumber}  ${channel.name}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: TvTheme.textBright,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              const SizedBox(height: 6),
              // Mini Action Buttons
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () {
                        if (channel != null) {
                          _openStream(channel.streamUrl);
                        }
                      },
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: TvTheme.primary.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.refresh_rounded,
                              size: 11,
                              color: Colors.white,
                            ),
                            SizedBox(width: 3),
                            Text(
                              'Retry',
                              style: TextStyle(
                                fontSize: 10,
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () => tvState.playNextChannel(),
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.arrow_downward_rounded,
                              size: 11,
                              color: TvTheme.textBright,
                            ),
                            SizedBox(width: 3),
                            Text(
                              'CH+',
                              style: TextStyle(
                                fontSize: 10,
                                color: TvTheme.textBright,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (isDrm && AppPlatform.isMacOS && channel != null) ...[
                    const SizedBox(width: 6),
                    Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () => ExternalPlayerService.launchDrmPlayer(
                          context: context,
                          channel: channel,
                        ),
                        borderRadius: BorderRadius.circular(4),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(
                              0xFF10B981,
                            ).withValues(alpha: 0.85),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.open_in_browser_rounded,
                                size: 11,
                                color: Colors.white,
                              ),
                              SizedBox(width: 3),
                              Text(
                                'Chrome',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      );
    }

    // ==========================================
    // TIER 2: CLEAN VLC-STYLE MOBILE ERROR VIEW
    // ==========================================
    if (isMobileClean) {
      return Container(
        color: const Color(0xFF0A0C10),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: width - 32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(errorInfo.icon, size: 22, color: accentColor),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    errorInfo.title,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _isAutoRetrying
                        ? 'Reconnecting in ${_autoRetryCountdown}s (${_retryCount + 1}/3)...'
                        : errorInfo.description,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: TvTheme.textMuted,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: TvTheme.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          visualDensity: VisualDensity.compact,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        onPressed: () {
                          if (channel != null) {
                            _openStream(channel.streamUrl);
                          }
                        },
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text(
                          'Retry',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white70,
                          side: const BorderSide(color: TvTheme.borderSubtle),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          visualDensity: VisualDensity.compact,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        onPressed: () => tvState.playNextChannel(),
                        icon: const Icon(Icons.skip_next_rounded, size: 16),
                        label: const Text(
                          'Next',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (!AppPlatform.isMacOS &&
                          !AppPlatform.isWeb &&
                          channel?.inAppWebPlayerUrl != null &&
                          !_isUsingWebPlayer)
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: TvTheme.primaryAccent,
                            side: BorderSide(
                              color: TvTheme.primaryAccent.withValues(
                                alpha: 0.5,
                              ),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            visualDensity: VisualDensity.compact,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                            ),
                          ),
                          onPressed: () =>
                              _initInAppWebPlayer(channel!.inAppWebPlayerUrl!),
                          icon: const Icon(Icons.public_rounded, size: 15),
                          label: const Text(
                            'Web',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // ==========================================
    // TIER 3: CLEAN MODERN STREAM ERROR UI (TV / DESKTOP)
    // ==========================================
    return Stack(
      children: [
        // 1. Clean Dark Ambient Background
        Positioned.fill(
          child: IgnorePointer(
            child: Container(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment.center,
                  radius: 1.15,
                  colors: [
                    glowColor.withValues(alpha: 0.10),
                    const Color(0xFF0E1018),
                    const Color(0xFF08090D),
                  ],
                  stops: const [0.0, 0.5, 1.0],
                ),
              ),
            ),
          ),
        ),

        // 2. Main Clean Error Card
        Positioned.fill(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: isCompact ? 16 : 28,
                vertical: isCompact ? 14 : 24,
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Container(
                  constraints: BoxConstraints(maxWidth: isCompact ? 420 : 480),
                  padding: EdgeInsets.symmetric(
                    horizontal: isCompact ? 20 : 28,
                    vertical: isCompact ? 18 : 24,
                  ),
                  decoration: BoxDecoration(
                    color: TvTheme.surfaceElevated.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.10),
                      width: 1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.65),
                        blurRadius: 28,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // A. Compact Status Pill
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: accentColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: accentColor.withValues(alpha: 0.45),
                                width: 1,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: accentColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 7),
                                Text(
                                  errorInfo.badge,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.8,
                                    color: accentColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (channel?.groupName != null) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: isCompact ? 8 : 10,
                                vertical: isCompact ? 4 : 6,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.12),
                                ),
                              ),
                              child: Text(
                                channel!.groupName!.toUpperCase(),
                                style: TextStyle(
                                  fontSize: isCompact ? 10 : 11,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.8,
                                  color: TvTheme.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),

                      SizedBox(height: isCompact ? 14 : 20),

                      // B. Hero Circular Icon with Pulsing Ambient Aura
                      Container(
                        width: isCompact ? 60 : 76,
                        height: isCompact ? 60 : 76,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              accentColor.withValues(alpha: 0.25),
                              accentColor.withValues(alpha: 0.04),
                            ],
                          ),
                          border: Border.all(
                            color: accentColor.withValues(alpha: 0.55),
                            width: 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: glowColor.withValues(alpha: 0.35),
                              blurRadius: 24,
                              spreadRadius: 2,
                            ),
                          ],
                        ),
                        child: Icon(
                          errorInfo.icon,
                          size: isCompact ? 30 : 38,
                          color: accentColor,
                        ),
                      ),

                      SizedBox(height: isCompact ? 12 : 18),

                      // C. Channel Identity Badge (Logo + Name)
                      if (channel != null) ...[
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (channel.logoUrl != null) ...[
                              Container(
                                width: isCompact ? 32 : 40,
                                height: isCompact ? 32 : 40,
                                decoration: BoxDecoration(
                                  color: TvTheme.surfaceFocus,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: TvTheme.borderSubtle,
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: CachedLogoImage(
                                  url: channel.logoUrl!,
                                  fit: BoxFit.contain,
                                  fallback: const Icon(
                                    Icons.live_tv_rounded,
                                    size: 20,
                                    color: TvTheme.primaryAccent,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                            ],
                            Flexible(
                              child: Text(
                                '#${channel.channelNumber}  ${channel.name}',
                                style: TextStyle(
                                  fontSize: isCompact ? 16 : 20,
                                  fontWeight: FontWeight.bold,
                                  color: TvTheme.textBright,
                                  letterSpacing: 0.3,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                      ],

                      // D. Primary Title
                      Text(
                        errorInfo.title,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: isCompact ? 16 : 20,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          letterSpacing: 0.2,
                        ),
                      ),
                      const SizedBox(height: 6),

                      // E. Informative Description
                      Text(
                        errorInfo.description,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: isCompact ? 12 : 13.5,
                          color: TvTheme.textMuted,
                          height: 1.45,
                        ),
                      ),

                      // F. Auto-Retry Indicator Pill
                      if (_isAutoRetrying) ...[
                        SizedBox(height: isCompact ? 12 : 16),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: TvTheme.primary.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: TvTheme.primary.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: TvTheme.primaryAccent,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                'Auto-reconnecting in ${_autoRetryCountdown}s... (Attempt ${_retryCount + 1}/3)',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: TvTheme.primaryAccent,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  onTap: _cancelAutoRetry,
                                  borderRadius: BorderRadius.circular(4),
                                  child: const Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      'Cancel',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.white70,
                                        decoration: TextDecoration.underline,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],

                      SizedBox(height: isCompact ? 18 : 24),

                      // G. Responsive Action Buttons (D-Pad Focusable)
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        alignment: WrapAlignment.center,
                        children: [
                          // macOS Widevine Helper Buttons
                          if (AppPlatform.isMacOS &&
                              channel != null &&
                              isDrm) ...[
                            Builder(
                              builder: (context) {
                                final ch = channel;
                                return ElevatedButton.icon(
                                  autofocus: true,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF10B981),
                                    foregroundColor: Colors.white,
                                    padding: EdgeInsets.symmetric(
                                      horizontal: isCompact ? 14 : 20,
                                      vertical: isCompact ? 10 : 13,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    elevation: 5,
                                    shadowColor: const Color(
                                      0xFF10B981,
                                    ).withValues(alpha: 0.4),
                                  ),
                                  onPressed: () =>
                                      ExternalPlayerService.launchDrmPlayer(
                                        context: context,
                                        channel: ch,
                                      ),
                                  icon: const Icon(
                                    Icons.open_in_browser_rounded,
                                    size: 18,
                                  ),
                                  label: const Text(
                                    'Launch Chrome / Edge (Widevine CDM)',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                );
                              },
                            ),
                            Builder(
                              builder: (context) {
                                final ch = channel;
                                return OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    side: BorderSide(
                                      color: Colors.white.withValues(
                                        alpha: 0.25,
                                      ),
                                    ),
                                    padding: EdgeInsets.symmetric(
                                      horizontal: isCompact ? 12 : 16,
                                      vertical: isCompact ? 10 : 13,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  onPressed: () async {
                                    final url =
                                        ch.inAppWebPlayerUrl ??
                                        ch.webPlayerUrl ??
                                        ch.streamUrl;
                                    await launchUrl(
                                      Uri.parse(url),
                                      mode: LaunchMode.externalApplication,
                                    );
                                  },
                                  icon: const Icon(
                                    Icons.open_in_new_rounded,
                                    size: 16,
                                  ),
                                  label: const Text(
                                    'Default Browser',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                );
                              },
                            ),
                            Builder(
                              builder: (context) {
                                final ch = channel;
                                return OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.orangeAccent,
                                    side: const BorderSide(
                                      color: Colors.orangeAccent,
                                    ),
                                    padding: EdgeInsets.symmetric(
                                      horizontal: isCompact ? 12 : 16,
                                      vertical: isCompact ? 10 : 13,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  onPressed: () async {
                                    await ExternalPlayerService.launchInVlc(
                                      context: context,
                                      streamUrl: ch.streamUrl,
                                    );
                                  },
                                  icon: const Icon(
                                    Icons.play_circle_outline_rounded,
                                    size: 16,
                                  ),
                                  label: const Text(
                                    'VLC Player',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ],

                          // Standard In-App Web Engine for Mobile / Other
                          if (!AppPlatform.isMacOS &&
                              !AppPlatform.isWeb &&
                              channel != null &&
                              channel.inAppWebPlayerUrl != null &&
                              !_isUsingWebPlayer) ...[
                            Builder(
                              builder: (context) {
                                final ch = channel;
                                return ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: TvTheme.primary,
                                    foregroundColor: Colors.white,
                                    padding: EdgeInsets.symmetric(
                                      horizontal: isCompact ? 14 : 18,
                                      vertical: isCompact ? 10 : 12,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  onPressed: () => _initInAppWebPlayer(
                                    ch.inAppWebPlayerUrl!,
                                  ),
                                  icon: const Icon(
                                    Icons.play_circle_fill_rounded,
                                    size: 18,
                                  ),
                                  label: Text(
                                    'In-App Web Engine (#${ch.channelNumber})',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ],

                          // Standard Retry Reconnect
                          ElevatedButton.icon(
                            autofocus: !isDrm,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: TvTheme.primary,
                              foregroundColor: Colors.white,
                              padding: EdgeInsets.symmetric(
                                horizontal: isCompact ? 14 : 18,
                                vertical: isCompact ? 10 : 12,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              elevation: 4,
                            ),
                            onPressed: () {
                              if (widget.channel != null) {
                                _openStream(widget.channel!.streamUrl);
                              }
                            },
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text(
                              'Retry Connection',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),

                          // Channel Switcher (Previous Channel)
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: TvTheme.textBright,
                              side: const BorderSide(
                                color: TvTheme.borderSubtle,
                              ),
                              padding: EdgeInsets.symmetric(
                                horizontal: isCompact ? 12 : 14,
                                vertical: isCompact ? 10 : 12,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () => tvState.playPreviousChannel(),
                            icon: const Icon(
                              Icons.arrow_upward_rounded,
                              size: 16,
                            ),
                            label: const Text('CH -'),
                          ),

                          // Channel Switcher (Next Channel)
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: TvTheme.textBright,
                              side: const BorderSide(
                                color: TvTheme.borderSubtle,
                              ),
                              padding: EdgeInsets.symmetric(
                                horizontal: isCompact ? 12 : 14,
                                vertical: isCompact ? 10 : 12,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () => tvState.playNextChannel(),
                            icon: const Icon(
                              Icons.arrow_downward_rounded,
                              size: 16,
                            ),
                            label: const Text('CH +'),
                          ),

                          // Channel Guide EPG Toggle
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: TvTheme.textBright,
                              side: const BorderSide(
                                color: TvTheme.borderSubtle,
                              ),
                              padding: EdgeInsets.symmetric(
                                horizontal: isCompact ? 12 : 14,
                                vertical: isCompact ? 10 : 12,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () => tvState.toggleEpgOverlay(),
                            icon: const Icon(Icons.menu_rounded, size: 16),
                            label: const Text('Guide'),
                          ),
                        ],
                      ),

                      SizedBox(height: isCompact ? 10 : 14),

                      // H. Technical Diagnostics Accordion Toggle
                      TextButton.icon(
                        onPressed: () {
                          setState(() {
                            _showTechnicalDetails = !_showTechnicalDetails;
                          });
                        },
                        icon: Icon(
                          _showTechnicalDetails
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 16,
                          color: TvTheme.textMuted,
                        ),
                        label: Text(
                          _showTechnicalDetails
                              ? 'Hide Diagnostics'
                              : 'Show Technical Diagnostics',
                          style: const TextStyle(
                            fontSize: 12,
                            color: TvTheme.textMuted,
                          ),
                        ),
                      ),

                      // Expanded Technical Diagnostics Panel
                      if (_showTechnicalDetails && channel != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: TvTheme.borderSubtle),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Text(
                                    'Stream URL:',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: TvTheme.primaryAccent,
                                    ),
                                  ),
                                  const Spacer(),
                                  InkWell(
                                    onTap: () {
                                      Clipboard.setData(
                                        ClipboardData(text: channel.streamUrl),
                                      );
                                      TvToast.info(
                                        context,
                                        'Stream URL copied to clipboard',
                                      );
                                    },
                                    child: const Row(
                                      children: [
                                        Icon(
                                          Icons.copy_rounded,
                                          size: 12,
                                          color: TvTheme.primaryAccent,
                                        ),
                                        SizedBox(width: 4),
                                        Text(
                                          'Copy',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: TvTheme.primaryAccent,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              SelectableText(
                                channel.streamUrl,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.white70,
                                  fontFamily: 'monospace',
                                ),
                              ),
                              if (channel.hasDrm) ...[
                                const SizedBox(height: 8),
                                Text(
                                  'DRM Scheme: ${channel.drmType?.toUpperCase() ?? "WIDEVINE"}',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFF06B6D4),
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                if (channel.drmLicenseUrl != null)
                                  SelectableText(
                                    'License Server: ${channel.drmLicenseUrl}',
                                    style: const TextStyle(
                                      fontSize: 10,
                                      color: Colors.white60,
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                              ],
                              if (channel.inAppWebPlayerUrl != null) ...[
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    const Text(
                                      'In-App Player URL:',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                        color: TvTheme.primaryAccent,
                                      ),
                                    ),
                                    const Spacer(),
                                    InkWell(
                                      onTap: () {
                                        Clipboard.setData(
                                          ClipboardData(
                                            text: channel.inAppWebPlayerUrl!,
                                          ),
                                        );
                                        TvToast.info(
                                          context,
                                          'In-App Player URL copied to clipboard',
                                        );
                                      },
                                      child: const Row(
                                        children: [
                                          Icon(
                                            Icons.copy_rounded,
                                            size: 12,
                                            color: TvTheme.primaryAccent,
                                          ),
                                          SizedBox(width: 4),
                                          Text(
                                            'Copy',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: TvTheme.primaryAccent,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                SelectableText(
                                  channel.inAppWebPlayerUrl!,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Colors.white70,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ],
                              const SizedBox(height: 8),
                              const Text(
                                'Error Trace:',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.redAccent,
                                ),
                              ),
                              const SizedBox(height: 2),
                              SelectableText(
                                _errorMessage ?? 'Unknown playback error',
                                style: const TextStyle(
                                  fontSize: 10,
                                  color: Colors.white60,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildVideoSurface(BoxFit fit, double? forcedAspectRatio) {
    if (_isUsingWebPlayer && _webViewController != null) {
      final webWidget = IgnorePointer(
        ignoring: true,
        child: Focus(
          canRequestFocus: false,
          descendantsAreFocusable: false,
          skipTraversal: true,
          child: WebViewWidget(controller: _webViewController!),
        ),
      );
      if (forcedAspectRatio != null) {
        return Center(
          child: AspectRatio(aspectRatio: forcedAspectRatio, child: webWidget),
        );
      }
      return SizedBox.expand(child: webWidget);
    }

    if (_useAndroidExoPlayer) {
      if (_androidController != null &&
          _androidController!.value.isInitialized) {
        final val = _androidController!.value;
        final actualAspect = val.aspectRatio > 0 ? val.aspectRatio : (16 / 9);

        Widget rawPlayer = vp.VideoPlayer(_androidController!);

        if (forcedAspectRatio != null) {
          return Center(
            child: AspectRatio(
              aspectRatio: forcedAspectRatio,
              child: FittedBox(
                fit: fit,
                child: SizedBox(
                  width: val.size.width > 0 ? val.size.width : 1920,
                  height: val.size.height > 0 ? val.size.height : 1080,
                  child: rawPlayer,
                ),
              ),
            ),
          );
        }

        switch (widget.scaleMode) {
          case VideoScaleMode.contain:
            return Center(
              child: AspectRatio(aspectRatio: actualAspect, child: rawPlayer),
            );
          case VideoScaleMode.cover:
          case VideoScaleMode.fitWidth:
          case VideoScaleMode.fitHeight:
            return SizedBox.expand(
              child: FittedBox(
                fit: fit,
                child: SizedBox(
                  width: val.size.width > 0 ? val.size.width : 1920,
                  height: val.size.height > 0 ? val.size.height : 1080,
                  child: rawPlayer,
                ),
              ),
            );
          default:
            return Center(
              child: AspectRatio(aspectRatio: actualAspect, child: rawPlayer),
            );
        }
      } else {
        return const SizedBox.shrink();
      }
    } else if (AppPlatform.isWeb) {
      if (_webStreamUrl == null) return const SizedBox.shrink();
      final shakaWidget = ShakaPlayerView(
        url: _webStreamUrl!,
        isPlaying: widget.isPlaying,
        isMuted: widget.isMuted,
        drmLicenseUrl: widget.channel?.drmLicenseUrl,
        fit: fit,
        onSeekReady: (seekFn) {
          if (mounted) {
            context.read<TvStateProvider>().registerSeekCallback(seekFn);
          }
        },
        onProgress: (pos, dur) {
          if (!mounted) return;
          final tvState = context.read<TvStateProvider>();
          if (_pendingResumePosition != null &&
              dur > const Duration(seconds: 15) &&
              _pendingResumePosition! < dur - const Duration(seconds: 10)) {
            final target = _pendingResumePosition!;
            _pendingResumePosition = null;
            tvState.seekTo(target);
          }
          tvState.updatePlaybackProgress(position: pos, duration: dur);
        },
        onLoaded: () {
          if (mounted) {
            setState(() {
              _isBuffering = false;
              _isInitializing = false;
              _isInitialized = true;
            });
          }
        },
        onError: (err) {
          if (mounted) {
            setState(() {
              _setErrorMessage(err);
              _isInitializing = false;
              _isBuffering = false;
            });
            _startAutoRetry();
          }
        },
      );

      return forcedAspectRatio != null
          ? Center(
              child: AspectRatio(
                aspectRatio: forcedAspectRatio,
                child: shakaWidget,
              ),
            )
          : SizedBox.expand(child: shakaWidget);
    } else {
      if (_videoController == null) return const SizedBox.shrink();
      return forcedAspectRatio != null
          ? Center(
              child: AspectRatio(
                aspectRatio: forcedAspectRatio,
                child: Video(
                  controller: _videoController!,
                  fit: fit,
                  controls: NoVideoControls,
                  pauseUponEnteringBackgroundMode: false,
                  resumeUponEnteringForegroundMode: false,
                ),
              ),
            )
          : Video(
              controller: _videoController!,
              fit: fit,
              controls: NoVideoControls,
              pauseUponEnteringBackgroundMode: false,
              resumeUponEnteringForegroundMode: false,
            );
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentEngine = context.select<TvStateProvider, MobilePlayerEngine>(
      (s) => s.mobilePlayerEngine,
    );
    final currentAudioMode = context.select<TvStateProvider, AudioOutputMode>(
      (s) => s.audioOutputMode,
    );
    final currentEnhanceMode = context
        .select<TvStateProvider, AudioEnhancementMode>(
          (s) => s.audioEnhancementMode,
        );
    final currentAudioCaps = context
        .select<TvStateProvider, AndroidAudioCapabilities>(
          (s) => s.audioCapabilities,
        );
    final bool engineChanged =
        _lastMobileEngine != null && _lastMobileEngine != currentEngine;
    final bool audioModeChanged =
        _lastAudioOutputMode != null &&
        _lastAudioOutputMode != currentAudioMode;
    final bool enhanceChanged =
        _lastAudioEnhancementMode != null &&
        _lastAudioEnhancementMode != currentEnhanceMode;
    final bool routeChanged =
        AppPlatform.isAndroid &&
        _lastAudioRoute != null &&
        _lastAudioRoute != currentAudioCaps.activeRoute;
    if (engineChanged && AppPlatform.isAndroid) {
      _lastMobileEngine = currentEngine;
      _lastAudioOutputMode = currentAudioMode;
      _lastAudioEnhancementMode = currentEnhanceMode;
      _lastAudioRoute = currentAudioCaps.activeRoute;
      if (widget.channel != null) {
        final streamUrl = widget.channel!.streamUrl;
        final livePos = _currentLivePosition();
        final liveDur = _useAndroidExoPlayer
            ? _androidController?.value.duration
            : _player?.state.duration;
        final tvState = context.read<TvStateProvider>();
        if (livePos != null && liveDur != null && liveDur > Duration.zero) {
          tvState.updatePlaybackProgress(position: livePos, duration: liveDur);
        }
        tvState.flushPlaybackPosition();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.channel?.streamUrl == streamUrl) {
            _resetFallbackFlags();
            _openStream(
              streamUrl,
              overrideResumePosition: livePos,
              awaitEngineDisposal: true,
            );
          }
        });
      }
    } else if (audioModeChanged || enhanceChanged || routeChanged) {
      _lastAudioOutputMode = currentAudioMode;
      _lastAudioEnhancementMode = currentEnhanceMode;
      _lastAudioRoute = currentAudioCaps.activeRoute;
      if (widget.channel != null) {
        final tvState = context.read<TvStateProvider>();
        final hwEnabled = tvState.hardwareDecoding;
        final currentVolume = tvState.volume;
        final currentMuted = widget.isMuted;
        final shouldApplyOutputMode = audioModeChanged || routeChanged;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (!_useAndroidExoPlayer && _player != null) {
            _applyLiveMpvAudioSettings(
              outputMode: currentAudioMode,
              enhancementMode: currentEnhanceMode,
              capabilities: currentAudioCaps,
              hwDecodingEnabled: hwEnabled,
              applyOutputMode: shouldApplyOutputMode,
              volume: currentVolume,
              isMuted: currentMuted,
            );
          }
          if (routeChanged &&
              currentAudioCaps.activeRoute != AudioOutputRoute.unknown) {
            TvToast.show(context, currentAudioCaps.summaryLabel);
          }
        });
      }
    }
    _lastMobileEngine ??= currentEngine;
    _lastAudioOutputMode ??= currentAudioMode;
    _lastAudioEnhancementMode ??= currentEnhanceMode;
    _lastAudioRoute ??= currentAudioCaps.activeRoute;

    if (AppPlatform.isAndroid &&
        !AppPlatform.isAndroidTV &&
        widget.channel != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final tvState = context.read<TvStateProvider>();
        if (tvState.isSystemPip) return;
        final renderObj = context.findRenderObject();
        if (renderObj is RenderBox && renderObj.hasSize && renderObj.attached) {
          final origin = renderObj.localToGlobal(Offset.zero);
          final rect = origin & renderObj.size;
          final dpr = MediaQuery.devicePixelRatioOf(context);
          tvState.updatePipSourceRect(rect, devicePixelRatio: dpr);
        }
      });
    }

    if (widget.channel == null) {
      return Container(
        color: TvTheme.background,
        child: const Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: EdgeInsets.all(12.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.tv_rounded, size: 48, color: TvTheme.borderSubtle),
                  SizedBox(height: 8),
                  Text(
                    'No channel selected',
                    style: TextStyle(color: TvTheme.textMuted, fontSize: 13),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (_errorMessage != null) {
      return LayoutBuilder(
        builder: (context, constraints) =>
            _buildErrorView(context, constraints),
      );
    }

    final hasPlayer = _isUsingWebPlayer
        ? (_webViewController != null)
        : (AppPlatform.isWeb
              ? (_webStreamUrl != null)
              : (_useAndroidExoPlayer
                    ? (_androidController != null)
                    : (_player != null && _videoController != null)));

    if (hasPlayer) {
      BoxFit fit;
      double? forcedAspectRatio;
      switch (widget.scaleMode) {
        case VideoScaleMode.contain:
          fit = BoxFit.contain;
          break;
        case VideoScaleMode.fitWidth:
          fit = BoxFit.fitWidth;
          break;
        case VideoScaleMode.fitHeight:
          fit = BoxFit.fitHeight;
          break;
        case VideoScaleMode.cover:
          fit = BoxFit.cover;
          break;
        case VideoScaleMode.fourThree:
          fit = BoxFit.fill;
          forcedAspectRatio = 4 / 3;
          break;
        case VideoScaleMode.sixteenNine:
          fit = BoxFit.fill;
          forcedAspectRatio = 16 / 9;
          break;
      }

      return SizedBox.expand(
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildVideoSurface(fit, forcedAspectRatio),
            // Loading / Tuning Overlay (keeps underlying Video texture mounted)
            if (_isInitializing || !_isInitialized)
              Positioned.fill(
                child: Container(
                  color: TvTheme.background,
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Padding(
                        padding: const EdgeInsets.all(12.0),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(
                              color: TvTheme.primary,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Tuning into ${widget.channel!.name}...',
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            // Live Recording Badge
            Consumer<TvStateProvider>(
              builder: (context, tvState, _) {
                if (!tvState.isCurrentChannelRecording || tvState.isSystemPip) {
                  return const SizedBox.shrink();
                }
                final bytes = tvState.currentChannelBytesRecorded;
                final mb = (bytes / (1024 * 1024)).toStringAsFixed(1);

                return Positioned(
                  top: 24,
                  right: 24,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.red.withValues(alpha: 0.90),
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.red.withValues(alpha: 0.5),
                          blurRadius: 16,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'REC $mb MB',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            // Buffering Circle Indicator
            if (_isBuffering && widget.isPlaying)
              Center(
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.5),
                        blurRadius: 20,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  child: const SizedBox(
                    width: 48,
                    height: 48,
                    child: CircularProgressIndicator(
                      strokeWidth: 4.0,
                      color: TvTheme.primaryAccent,
                    ),
                  ),
                ),
              ),
            if (!widget.isPlaying &&
                MediaQuery.sizeOf(context).shortestSide >= 600)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () =>
                      context.read<TvStateProvider>().togglePlayPause(),
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.65),
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Material(
                            color: TvTheme.surfaceElevated.withValues(
                              alpha: 0.9,
                            ),
                            shape: const CircleBorder(
                              side: BorderSide(
                                color: TvTheme.borderSubtle,
                                width: 2,
                              ),
                            ),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () => context
                                  .read<TvStateProvider>()
                                  .togglePlayPause(),
                              child: Padding(
                                padding: const EdgeInsets.all(18),
                                child: Icon(
                                  widget.isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  size: 46,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return Container(color: TvTheme.background);
  }
}
