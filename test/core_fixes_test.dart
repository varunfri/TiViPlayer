import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tv_player_app/models/channel.dart';
import 'package:tv_player_app/models/epg_program.dart';
import 'package:tv_player_app/models/playlist.dart';
import 'package:tv_player_app/providers/tv_state_provider.dart';
import 'package:tv_player_app/services/app_update_service.dart';
import 'package:tv_player_app/services/audio_capability_service.dart';
import 'package:tv_player_app/services/database_service.dart';
import 'package:tv_player_app/services/http_overrides.dart';
import 'package:tv_player_app/services/media_notification_service.dart';
import 'package:tv_player_app/services/playback_classifier.dart';
import 'package:tv_player_app/services/player_engine_router.dart';
import 'package:tv_player_app/ui/widgets/epg_grid_view.dart';
import 'package:tv_player_app/utils/media_title_formatter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Scoped TLS overrides', () {
    setUp(clearTrustedIptvHosts);
    tearDown(clearTrustedIptvHosts);

    test('allows local and RFC 1918 private LAN hosts', () {
      expect(isHostAllowedForSelfSignedCert('localhost'), isTrue);
      expect(isHostAllowedForSelfSignedCert('127.0.0.1'), isTrue);
      expect(isHostAllowedForSelfSignedCert('10.0.2.2'), isTrue);
      expect(isHostAllowedForSelfSignedCert('192.168.1.50'), isTrue);
      expect(isHostAllowedForSelfSignedCert('172.16.0.10'), isTrue);
      expect(isHostAllowedForSelfSignedCert('10.20.30.40'), isTrue);
      expect(isHostAllowedForSelfSignedCert('media.local'), isTrue);
    });

    test('blocks GitHub and public hosts by default', () {
      expect(isHostAllowedForSelfSignedCert('github.com'), isFalse);
      expect(isHostAllowedForSelfSignedCert('api.github.com'), isFalse);
      expect(
        isHostAllowedForSelfSignedCert('objects.githubusercontent.com'),
        isFalse,
      );
      expect(isHostAllowedForSelfSignedCert('public-cdn.invalid'), isFalse);
    });

    test('allows explicitly registered IPTV hosts but never GitHub', () {
      registerTrustedIptvHost('iptv.test.invalid');
      expect(isHostAllowedForSelfSignedCert('iptv.test.invalid'), isTrue);

      registerTrustedIptvHost('github.com');
      registerTrustedIptvHost('api.github.com');
      expect(isHostAllowedForSelfSignedCert('github.com'), isFalse);
      expect(isHostAllowedForSelfSignedCert('api.github.com'), isFalse);
    });
  });

  group('PlayerEngineRouter', () {
    test('routes DRM and DASH streams to ExoPlayer on Android auto mode', () {
      final drmChannel = Channel(
        playlistId: 1,
        groupId: 1,
        channelNumber: 1,
        name: 'DRM Sports',
        streamUrl: 'http://localhost:8080/live/101.m3u8',
        drmType: 'widevine',
        drmLicenseUrl: 'http://localhost:8080/license',
      );
      final dashChannel = Channel(
        playlistId: 1,
        groupId: 1,
        channelNumber: 2,
        name: 'DASH Live',
        streamUrl: 'http://localhost:8080/mpd/202.mpd',
      );
      final hlsChannel = Channel(
        playlistId: 1,
        groupId: 1,
        channelNumber: 3,
        name: 'HLS News',
        streamUrl: 'http://localhost:8080/live/news.m3u8',
      );

      expect(
        PlayerEngineRouter.shouldUseAndroidExoPlayer(
          isAndroid: true,
          enginePreference: MobilePlayerEngine.auto,
          channel: drmChannel,
        ),
        isTrue,
      );
      expect(
        PlayerEngineRouter.shouldUseAndroidExoPlayer(
          isAndroid: true,
          enginePreference: MobilePlayerEngine.auto,
          channel: dashChannel,
        ),
        isTrue,
      );
      expect(
        PlayerEngineRouter.shouldUseAndroidExoPlayer(
          isAndroid: true,
          enginePreference: MobilePlayerEngine.auto,
          channel: hlsChannel,
        ),
        isFalse,
      );
      expect(
        PlayerEngineRouter.shouldUseAndroidExoPlayer(
          isAndroid: false,
          enginePreference: MobilePlayerEngine.exoPlayer,
          channel: drmChannel,
        ),
        isFalse,
      );
    });

    test('categorizes HTTP and DRM playback errors accurately', () {
      final drmInfo = PlayerEngineRouter.categorizeError(
        error: 'Widevine CDM unavailable',
        channel: null,
        isMacOS: true,
      );
      expect(drmInfo.isDrm, isTrue);
      expect(drmInfo.badge, 'WIDEVINE DRM PROTECTED');

      final notFound = PlayerEngineRouter.categorizeError(
        error: 'HTTP 404 Not Found',
        channel: null,
        isMacOS: false,
      );
      expect(notFound.isNoSignal, isTrue);
      expect(notFound.badge, 'NO SIGNAL (404)');
    });

    test(
      'distinguishes network/HTTP errors from decoder/codec failures for software fallback',
      () {
        expect(
          PlayerEngineRouter.isNetworkOrHttpError('HTTP 404 Not Found'),
          isTrue,
        );
        expect(
          PlayerEngineRouter.isNetworkOrHttpError('Connection timed out'),
          isTrue,
        );
        expect(
          PlayerEngineRouter.isNetworkOrHttpError(
            'MediaCodecVideoRenderer error: DecoderInitializationException for video/av01',
          ),
          isFalse,
        );
        expect(
          PlayerEngineRouter.isNetworkOrHttpError(
            'AudioSink write failed: E-AC-3 5.1 unsupported',
          ),
          isFalse,
        );
      },
    );

    test(
      'detects 10-bit pixel formats, silent mpv video failures, and drives 3-tier Android fallback',
      () {
        expect(PlayerEngineRouter.isTenBitPixelFormat('p010'), isTrue);
        expect(PlayerEngineRouter.isTenBitPixelFormat('yuv420p10le'), isTrue);
        expect(PlayerEngineRouter.isTenBitPixelFormat('yuv420p'), isFalse);
        expect(PlayerEngineRouter.isTenBitPixelFormat(null), isFalse);

        expect(
          PlayerEngineRouter.isVideoDecoderFailureLog(
            prefix: 'autoconvert',
            level: 'error',
            text: 'Failed to create HW uploader for format p010',
          ),
          isTrue,
        );
        expect(
          PlayerEngineRouter.isVideoDecoderFailureLog(
            prefix: 'cplayer',
            level: 'fatal',
            text: 'Could not initialize video chain.',
          ),
          isTrue,
        );
        expect(
          PlayerEngineRouter.isVideoDecoderFailureLog(
            prefix: 'ao/audiotrack',
            level: 'error',
            text: 'Failed to create HW uploader',
          ),
          isFalse,
        );
        expect(
          PlayerEngineRouter.isVideoDecoderFailureLog(
            prefix: 'vd',
            level: 'warn',
            text: 'Error while decoding frame',
          ),
          isFalse,
        );
        expect(
          PlayerEngineRouter.isVideoDecoderFailureLog(
            prefix: 'vd',
            level: 'error',
            text: 'Error while decoding frame',
          ),
          isFalse,
        );
        expect(
          PlayerEngineRouter.isVideoDecoderFailureLog(
            prefix: 'ffmpeg/audio',
            level: 'error',
            text: 'Could not open codec',
          ),
          isFalse,
        );

        // libmpv HW -> libmpv SW -> ExoPlayer -> none
        expect(
          PlayerEngineRouter.nextAndroidFallback(
            isAndroid: true,
            currentlyUsingExoPlayer: false,
            hasDrm: false,
            triedMpvSoftware: false,
            triedExoPlayer: false,
          ),
          AndroidPlaybackFallback.libmpvSoftware,
        );
        expect(
          PlayerEngineRouter.nextAndroidFallback(
            isAndroid: true,
            currentlyUsingExoPlayer: false,
            hasDrm: false,
            triedMpvSoftware: true,
            triedExoPlayer: false,
          ),
          AndroidPlaybackFallback.exoPlayer,
        );
        expect(
          PlayerEngineRouter.nextAndroidFallback(
            isAndroid: true,
            currentlyUsingExoPlayer: true,
            hasDrm: false,
            triedMpvSoftware: true,
            triedExoPlayer: true,
          ),
          AndroidPlaybackFallback.none,
        );
        // ExoPlayer non-DRM -> libmpv SW
        expect(
          PlayerEngineRouter.nextAndroidFallback(
            isAndroid: true,
            currentlyUsingExoPlayer: true,
            hasDrm: false,
            triedMpvSoftware: false,
            triedExoPlayer: true,
          ),
          AndroidPlaybackFallback.libmpvSoftware,
        );
        // DRM stays on ExoPlayer
        expect(
          PlayerEngineRouter.nextAndroidFallback(
            isAndroid: true,
            currentlyUsingExoPlayer: true,
            hasDrm: true,
            triedMpvSoftware: false,
            triedExoPlayer: true,
          ),
          AndroidPlaybackFallback.none,
        );
      },
    );

    test(
      'parses AndroidAudioCapabilities and maps Dolby Atmos to mpv audio-spdif',
      () {
        final atmosCaps = AndroidAudioCapabilities.fromMap({
          'encodings': ['ac3', 'eac3-joc', 'dts'],
          'maxChannelCount': 8,
          'hasDolbyAtmosDecoder': true,
          'hasEac3Decoder': true,
          'hasAc3Decoder': true,
          'hasDtsDecoder': false,
          'spatializerAvailable': true,
          'spatializerEnabled': true,
        });

        expect(atmosCaps.supportsDolbyAtmos, isTrue);
        expect(atmosCaps.supportsPassthrough, isTrue);
        expect(atmosCaps.supportsMultichannel, isTrue);
        expect(atmosCaps.mpvSpdifValue, 'ac3,eac3,dts');
        expect(atmosCaps.summaryLabel, contains('Dolby Atmos'));

        final stereoCaps = AndroidAudioCapabilities.fromMap({
          'encodings': <String>[],
          'maxChannelCount': 2,
          'spatializerAvailable': true,
          'spatializerEnabled': false,
        });
        expect(stereoCaps.supportsDolbyAtmos, isFalse);
        expect(stereoCaps.supportsPassthrough, isFalse);
        expect(stereoCaps.supportsMultichannel, isFalse);
        expect(stereoCaps.mpvSpdifValue, isEmpty);
        expect(stereoCaps.summaryLabel, 'Stereo PCM output');
      },
    );

    test('resolves mpv audio-spdif and audio-channels from output mode', () {
      const atmosCaps = AndroidAudioCapabilities(
        encodings: {'ac3', 'eac3', 'eac3-joc'},
        maxChannelCount: 6,
        hasDolbyAtmosDecoder: true,
      );
      const stereoCaps = AndroidAudioCapabilities.unsupported;

      // Auto enables only advertised codecs normally, and disables spdif on fallback.
      expect(
        PlayerEngineRouter.resolveMpvAudioSpdif(
          isAndroid: true,
          outputMode: AudioOutputMode.auto,
          capabilities: atmosCaps,
          isSoftwareFallback: false,
        ),
        'ac3,eac3',
      );
      expect(
        PlayerEngineRouter.resolveMpvAudioSpdif(
          isAndroid: true,
          outputMode: AudioOutputMode.auto,
          capabilities: atmosCaps,
          isSoftwareFallback: true,
        ),
        '',
      );
      expect(
        PlayerEngineRouter.resolveMpvAudioSpdif(
          isAndroid: true,
          outputMode: AudioOutputMode.auto,
          capabilities: stereoCaps,
          isSoftwareFallback: false,
        ),
        '',
      );
      expect(
        PlayerEngineRouter.resolveMpvAudioSpdif(
          isAndroid: false,
          outputMode: AudioOutputMode.passthrough,
          capabilities: atmosCaps,
          isSoftwareFallback: false,
        ),
        '',
      );
      expect(
        PlayerEngineRouter.resolveMpvAudioSpdif(
          isAndroid: true,
          outputMode: AudioOutputMode.passthrough,
          capabilities: stereoCaps,
          isSoftwareFallback: false,
        ),
        PlayerEngineRouter.fullSpdifCodecs,
      );
      expect(
        PlayerEngineRouter.resolveMpvAudioSpdif(
          isAndroid: true,
          outputMode: AudioOutputMode.stereo,
          capabilities: atmosCaps,
          isSoftwareFallback: false,
        ),
        '',
      );

      // Channels: preserve auto-safe on multichannel-capable devices even in fallback.
      expect(
        PlayerEngineRouter.resolveMpvAudioChannels(
          outputMode: AudioOutputMode.auto,
          capabilities: atmosCaps,
          isSoftwareFallback: true,
        ),
        'auto-safe',
      );
      expect(
        PlayerEngineRouter.resolveMpvAudioChannels(
          outputMode: AudioOutputMode.auto,
          capabilities: stereoCaps,
          isSoftwareFallback: true,
        ),
        'stereo',
      );
      expect(
        PlayerEngineRouter.resolveMpvAudioChannels(
          outputMode: AudioOutputMode.passthrough,
          capabilities: stereoCaps,
          isSoftwareFallback: true,
        ),
        'auto-safe',
      );
      expect(
        PlayerEngineRouter.resolveMpvAudioChannels(
          outputMode: AudioOutputMode.stereo,
          capabilities: atmosCaps,
          isSoftwareFallback: false,
        ),
        'stereo',
      );
    });

    test(
      'guards raw passthrough by route and resolves audio enhancement filters',
      () {
        final speakerCaps = AndroidAudioCapabilities.fromMap({
          'activeRoute': 'speaker',
          'activeDeviceName': 'Built-in Speaker',
          'encodings': ['ac3', 'eac3-joc'],
          'maxChannelCount': 2,
          'hasDolbyAtmosDecoder': true,
          'spatializerAvailable': true,
          'spatializerEnabled': true,
          'canSpatialize': false,
        });
        expect(speakerCaps.activeRoute, AudioOutputRoute.speaker);
        expect(speakerCaps.supportsDolbyAtmos, isFalse);
        expect(speakerCaps.supportsPassthrough, isFalse);
        expect(
          speakerCaps.summaryLabel,
          contains('Atmos unavailable on speaker'),
        );
        // Never send raw spdif to speaker even when forced to passthrough.
        expect(
          PlayerEngineRouter.resolveMpvAudioSpdif(
            isAndroid: true,
            outputMode: AudioOutputMode.passthrough,
            capabilities: speakerCaps,
            isSoftwareFallback: false,
          ),
          '',
        );
        expect(
          PlayerEngineRouter.resolveMpvAudioChannels(
            outputMode: AudioOutputMode.auto,
            capabilities: speakerCaps,
            isSoftwareFallback: false,
          ),
          'stereo',
        );

        final btSpatialCaps = AndroidAudioCapabilities.fromMap({
          'activeRoute': 'bluetooth',
          'activeDeviceName': 'Pixel Buds Pro',
          'encodings': <String>[],
          'maxChannelCount': 2,
          'spatializerAvailable': true,
          'spatializerEnabled': true,
          'canSpatialize': true,
        });
        expect(btSpatialCaps.supportsDolbyAtmos, isTrue);
        expect(btSpatialCaps.supportsPassthrough, isFalse);
        expect(
          PlayerEngineRouter.resolveMpvAudioSpdif(
            isAndroid: true,
            outputMode: AudioOutputMode.passthrough,
            capabilities: btSpatialCaps,
            isSoftwareFallback: false,
          ),
          '',
        );
        expect(
          PlayerEngineRouter.resolveMpvAudioChannels(
            outputMode: AudioOutputMode.auto,
            capabilities: btSpatialCaps,
            isSoftwareFallback: false,
          ),
          'auto-safe',
        );

        // Filters bypass during passthrough, richSpatial bypasses active Atmos,
        // and bundled media_kit builds (Android & macOS) default to no lavfi filters.
        expect(
          PlayerEngineRouter.resolveMpvAudioFilters(
            enhancementMode: AudioEnhancementMode.dialogueBoost,
            isPassthroughActive: true,
            capabilities: speakerCaps,
            isAndroid: false,
            supportsLavfiFilters: true,
          ),
          '',
        );
        expect(
          PlayerEngineRouter.resolveMpvAudioFilters(
            enhancementMode: AudioEnhancementMode.dialogueBoost,
            isPassthroughActive: false,
            capabilities: speakerCaps,
            isAndroid: false,
            supportsLavfiFilters: true,
          ),
          contains('dynaudnorm=f=150:g=5'),
        );
        expect(
          PlayerEngineRouter.resolveMpvAudioFilters(
            enhancementMode: AudioEnhancementMode.nightMode,
            isPassthroughActive: false,
            capabilities: speakerCaps,
            isAndroid: false,
            supportsLavfiFilters: true,
          ),
          contains('dynaudnorm=f=150:g=5'),
        );
        expect(
          PlayerEngineRouter.resolveMpvAudioFilters(
            enhancementMode: AudioEnhancementMode.richSpatial,
            isPassthroughActive: false,
            capabilities: btSpatialCaps,
            isAndroid: false,
            supportsLavfiFilters: true,
          ),
          '',
        );
        expect(
          PlayerEngineRouter.resolveMpvAudioFilters(
            enhancementMode: AudioEnhancementMode.richSpatial,
            isPassthroughActive: false,
            capabilities: speakerCaps,
            isAndroid: false,
            supportsLavfiFilters: true,
          ),
          contains('extrastereo'),
        );

        // Bundled libmpv guard: zero lavfi filters on Android AND macOS/default
        for (final mode in AudioEnhancementMode.values) {
          expect(
            PlayerEngineRouter.resolveMpvAudioFilters(
              enhancementMode: mode,
              isPassthroughActive: false,
              capabilities: speakerCaps,
              isAndroid: true,
            ),
            '',
          );
          expect(
            PlayerEngineRouter.resolveMpvAudioFilters(
              enhancementMode: mode,
              isPassthroughActive: false,
              capabilities: speakerCaps,
              isAndroid: false,
            ),
            '',
          );
        }

        // Native downmix normalization & safe leveling (Android + macOS default)
        expect(
          PlayerEngineRouter.resolveMpvAudioNormalizeDownmix(
            enhancementMode: AudioEnhancementMode.dialogueBoost,
            isPassthroughActive: false,
          ),
          'yes',
        );
        expect(
          PlayerEngineRouter.resolveMpvAudioNormalizeDownmix(
            enhancementMode: AudioEnhancementMode.nightMode,
            isPassthroughActive: false,
          ),
          'yes',
        );
        expect(
          PlayerEngineRouter.resolveMpvAudioNormalizeDownmix(
            enhancementMode: AudioEnhancementMode.nightMode,
            isPassthroughActive: true,
          ),
          'no',
        );
        expect(
          PlayerEngineRouter.resolveMpvEnhancementVolumeScale(
            enhancementMode: AudioEnhancementMode.dialogueBoost,
            isAndroid: true,
            isPassthroughActive: false,
          ),
          1.12,
        );
        expect(
          PlayerEngineRouter.resolveMpvEnhancementVolumeScale(
            enhancementMode: AudioEnhancementMode.nightMode,
            isAndroid: true,
            isPassthroughActive: false,
          ),
          0.85,
        );
        expect(
          PlayerEngineRouter.resolveMpvEnhancementVolumeScale(
            enhancementMode: AudioEnhancementMode.dialogueBoost,
            isAndroid: false,
            isPassthroughActive: false,
          ),
          1.12,
        );
        expect(
          PlayerEngineRouter.resolveMpvEnhancementVolumeScale(
            enhancementMode: AudioEnhancementMode.dialogueBoost,
            isAndroid: false,
            isPassthroughActive: false,
            supportsLavfiFilters: true,
          ),
          1.0,
        );
      },
    );

    test(
      'AppUpdateService compares CI-encoded Android versionCode against GitHub tag suffixes',
      () {
        // CI-encoded v1.1.12+2 (1011202) -> v1.1.12+3
        expect(
          AppUpdateService.isVersionNewer(
            'v1.1.12+3',
            '1.1.12+1011202',
            includeBuildNumber: true,
          ),
          isTrue,
        );
        expect(
          AppUpdateService.isVersionNewer(
            'v1.1.12+3',
            '1.1.12+1011202',
            includeBuildNumber: false,
          ),
          isFalse,
        );
        // Same build number
        expect(
          AppUpdateService.isVersionNewer(
            'v1.1.12+3',
            '1.1.12+1011203',
            includeBuildNumber: true,
          ),
          isFalse,
        );
        // Downgrade rejected
        expect(
          AppUpdateService.isVersionNewer(
            'v1.1.12+2',
            '1.1.12+1011203',
            includeBuildNumber: true,
          ),
          isFalse,
        );
        // Legacy CI build without +suffix (10112) -> v1.1.12+3
        expect(
          AppUpdateService.isVersionNewer(
            'v1.1.12+3',
            '1.1.12+10112',
            includeBuildNumber: true,
          ),
          isTrue,
        );
        // No build suffix -> +1
        expect(
          AppUpdateService.isVersionNewer(
            'v1.1.12+1',
            '1.1.12',
            includeBuildNumber: true,
          ),
          isTrue,
        );
        // Semantic version bump works regardless of beta flag
        expect(
          AppUpdateService.isVersionNewer(
            'v1.1.12',
            '1.1.11+1011101',
            includeBuildNumber: false,
          ),
          isTrue,
        );
        // AppUpdateInfo.hasUpdateFor respects beta toggle
        const info = AppUpdateInfo(
          currentVersion: '1.1.12+1011202',
          latestVersion: '1.1.12+3',
          tagName: 'v1.1.12+3',
          releaseNotes: '',
          htmlUrl: 'https://example.com',
        );
        expect(info.hasUpdate, isFalse);
        expect(info.hasUpdateFor(includeBeta: true), isTrue);
      },
    );

    test(
      'MediaTitleFormatter cleans special chars and extracts VOD badges',
      () {
        final parsed = MediaTitleFormatter.parse(
          'Baby.Driver.2017.1080p.AMZN.WEB-DL.AV1.English.DDP.5.1.512K-.mkv',
        );
        expect(parsed.displayTitle, 'Baby Driver');
        expect(parsed.year, '2017');
        expect(parsed.quality, '1080P');
        expect(parsed.codec, 'AV1');
        expect(parsed.audio, 'DDP 5.1');

        expect(
          MediaTitleFormatter.cleanTitle('Hi_Nanna_2023_Telugu_HQ_HDRip'),
          'Hi Nanna 2023 Telugu HQ HDRip',
        );
        expect(MediaTitleFormatter.cleanTitle('BBC-Brit'), 'BBC-Brit');
      },
    );

    test(
      'MediaTitleFormatter cleans special chars and extracts VOD badges',
      () {
        final parsed = MediaTitleFormatter.parse(
          'Baby.Driver.2017.1080p.AMZN.WEB-DL.AV1.English.DDP.5.1.512K-.mkv',
        );
        expect(parsed.displayTitle, 'Baby Driver');
        expect(parsed.year, '2017');
        expect(parsed.quality, '1080P');
        expect(parsed.codec, 'AV1');
        expect(parsed.audio, 'DDP 5.1');

        expect(
          MediaTitleFormatter.cleanTitle('Hi_Nanna_2023_Telugu_HQ_HDRip'),
          'Hi Nanna 2023 Telugu HQ HDRip',
        );
        expect(MediaTitleFormatter.cleanTitle('BBC-Brit'), 'BBC-Brit');
      },
    );
  });

  group('PlaybackClassifier', () {
    test('formats durations with and without hours', () {
      expect(
        PlaybackClassifier.formatDuration(
          const Duration(minutes: 5, seconds: 7),
        ),
        '05:07',
      );
      expect(
        PlaybackClassifier.formatDuration(
          const Duration(minutes: 5, seconds: 7),
          referenceDuration: const Duration(hours: 1),
        ),
        '00:05:07',
      );
      expect(
        PlaybackClassifier.formatDuration(const Duration(seconds: -5)),
        '00:00',
      );
    });
  });

  group('DatabaseService data integrity fixes', () {
    late Directory tempDir;

    setUpAll(() async {
      tempDir = await Directory.systemTemp.createTemp('tiviplayer_db_test_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (MethodCall methodCall) async => tempDir.path,
          );
    });

    tearDownAll(() async {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    });

    test(
      'saveParsedPlaylistData and replacePlaylistChannels preserve DRM and VOD fields',
      () async {
        final db = DatabaseService.instance;
        final pid = await db.insertPlaylist(
          Playlist(
            name: 'Integrity Test Playlist',
            type: PlaylistType.m3u,
            url: 'http://localhost:8080/integrity.m3u',
          ),
        );

        final drmVodChannel = Channel(
          playlistId: pid,
          groupId: 0,
          channelNumber: 1,
          name: 'Protected Movie',
          streamUrl: 'http://localhost:8080/movies/protected.mpd',
          tvgId: 'protected_movie_1',
          drmType: 'widevine',
          drmLicenseUrl: 'http://localhost:8080/widevine/license',
          drmHeaders: '{"Authorization":"Bearer token123"}',
          isLive: false,
          durationSeconds: 5400,
        );

        await db.saveParsedPlaylistData(
          playlistId: pid,
          groupedChannels: {
            'Movies': [drmVodChannel],
          },
        );

        var loaded = await db.getChannels(playlistId: pid);
        expect(loaded.length, 1);
        expect(loaded.first.drmType, 'widevine');
        expect(
          loaded.first.drmLicenseUrl,
          'http://localhost:8080/widevine/license',
        );
        expect(loaded.first.drmHeaders, '{"Authorization":"Bearer token123"}');
        expect(loaded.first.isLive, isFalse);
        expect(loaded.first.isVod, isTrue);
        expect(loaded.first.durationSeconds, 5400);

        // Verify replacePlaylistChannels preserves the same metadata + favorites
        await db.toggleFavorite(loaded.first.id!, true);
        final replacedCount = await db.replacePlaylistChannels(
          playlistId: pid,
          groupedChannels: {
            'Movies': [drmVodChannel],
          },
        );
        expect(replacedCount, 1);

        loaded = await db.getChannels(playlistId: pid);
        expect(loaded.first.isFavorite, isTrue);
        expect(loaded.first.drmType, 'widevine');
        expect(
          loaded.first.drmLicenseUrl,
          'http://localhost:8080/widevine/license',
        );
        expect(loaded.first.isLive, isFalse);
        expect(loaded.first.durationSeconds, 5400);

        await db.deletePlaylist(pid);
      },
    );

    test(
      'deletePlaylist preserves EPG programs belonging to other playlists',
      () async {
        final db = DatabaseService.instance;
        final pid1 = await db.insertPlaylist(
          Playlist(
            name: 'Playlist One',
            type: PlaylistType.m3u,
            url: 'http://localhost:8080/p1.m3u',
          ),
        );
        final pid2 = await db.insertPlaylist(
          Playlist(
            name: 'Playlist Two',
            type: PlaylistType.m3u,
            url: 'http://localhost:8080/p2.m3u',
          ),
        );

        await db.saveParsedPlaylistData(
          playlistId: pid1,
          groupedChannels: {
            'General': [
              Channel(
                playlistId: pid1,
                groupId: 0,
                channelNumber: 1,
                name: 'Channel One',
                streamUrl: 'http://localhost:8080/ch1.m3u8',
                tvgId: 'epg_ch_1',
              ),
            ],
          },
        );
        await db.saveParsedPlaylistData(
          playlistId: pid2,
          groupedChannels: {
            'General': [
              Channel(
                playlistId: pid2,
                groupId: 0,
                channelNumber: 1,
                name: 'Channel Two',
                streamUrl: 'http://localhost:8080/ch2.m3u8',
                tvgId: 'epg_ch_2',
              ),
            ],
          },
        );

        final now = DateTime.now();
        await db.saveEpgPrograms([
          EpgProgram(
            channelTvgId: 'epg_ch_1',
            title: 'Show One',
            startTime: now.subtract(const Duration(minutes: 10)),
            endTime: now.add(const Duration(minutes: 50)),
          ),
          EpgProgram(
            channelTvgId: 'epg_ch_2',
            title: 'Show Two',
            startTime: now.subtract(const Duration(minutes: 10)),
            endTime: now.add(const Duration(minutes: 50)),
          ),
        ]);

        // Delete Playlist One -> Playlist Two's EPG must survive, Playlist One's EPG removed
        await db.deletePlaylist(pid1);

        final p1Prog = await db.getCurrentProgram('epg_ch_1');
        final p2Prog = await db.getCurrentProgram('epg_ch_2');
        expect(p1Prog, isNull);
        expect(p2Prog, isNotNull);
        expect(p2Prog!.title, 'Show Two');

        await db.deletePlaylist(pid2);
      },
    );

    test(
      'media_history persists play counts, VOD resume positions, and clears cleanly',
      () async {
        final db = DatabaseService.instance;
        const vodUrl = 'http://localhost:8080/movie/demo.mp4';
        const liveUrl = 'http://localhost:8080/live/news.m3u8';

        await db.clearMediaHistory();
        await db.saveSetting('last_channel_name', 'Old Channel');
        await db.saveSetting('volume', '0.75');

        await db.upsertMediaHistory(
          streamUrl: vodUrl,
          channelId: 42,
          playlistId: 1,
          groupId: 2,
          channelName: 'Demo Movie',
          groupName: 'Movies',
          isVod: true,
        );
        await db.savePlaybackPosition(vodUrl, 125000, 3600000);
        await db.updateMediaHistoryPosition(vodUrl, 125000, 3600000);
        await db.upsertMediaHistory(
          streamUrl: vodUrl,
          channelName: 'Demo Movie',
          isVod: true,
        );
        await db.upsertMediaHistory(
          streamUrl: liveUrl,
          channelName: 'News Live',
          isVod: false,
        );

        final history = await db.getMediaHistory();
        expect(history.length, 2);

        final vodEntry = await db.getMediaHistoryEntry(vodUrl);
        expect(vodEntry, isNotNull);
        expect(vodEntry!.playCount, 2);
        expect(vodEntry.positionMs, 125000);
        expect(vodEntry.resumePosition, const Duration(milliseconds: 125000));
        expect(vodEntry.progress, closeTo(125000 / 3600000, 0.0001));
        expect(vodEntry.formattedPosition, '2:05');

        // Clear removes history, playback_positions, and last_channel_* keys,
        // while keeping unrelated preferences like volume intact.
        await db.clearMediaHistory();
        expect(await db.getMediaHistory(), isEmpty);
        expect(await db.getPlaybackPosition(vodUrl), isNull);
        expect(await db.getSetting('last_channel_name'), isNull);
        expect(await db.getSetting('volume'), '0.75');
      },
    );

    test(
      'getPlaybackPosition falls back to media_history when playback_positions misses',
      () async {
        final db = DatabaseService.instance;
        const url = 'https://vod.test.invalid/movie-fallback.mp4';
        await db.clearPlaybackPosition(url);
        await db.upsertMediaHistory(
          streamUrl: url,
          channelName: 'Fallback Movie',
          isVod: true,
          positionMs: 125000,
          durationMs: 3600000,
        );

        final resumed = await db.getPlaybackPosition(url);
        expect(resumed, const Duration(milliseconds: 125000));

        // Near-end timestamp in media_history should not resume
        await db.updateMediaHistoryPosition(url, 3595000, 3600000);
        expect(await db.getPlaybackPosition(url), isNull);

        await db.deleteMediaHistoryEntry(url);
      },
    );

    testWidgets(
      'EpgGridView hides channels and EPG timeline when playlist is locked',
      (WidgetTester tester) async {
        late int pid;
        late TvStateProvider tvState;

        await tester.runAsync(() async {
          final db = DatabaseService.instance;
          pid = await db.insertPlaylist(
            Playlist(
              name: 'Private Channels',
              type: PlaylistType.m3u,
              url: 'http://localhost:8080/private.m3u',
            ),
          );
          await db.saveParsedPlaylistData(
            playlistId: pid,
            groupedChannels: {
              'Secret': [
                Channel(
                  playlistId: pid,
                  groupId: 0,
                  channelNumber: 7,
                  name: 'Secret Channel HD',
                  streamUrl: 'http://localhost:8080/secret.m3u8',
                  tvgId: 'secret_ch_7',
                ),
              ],
            },
          );

          tvState = TvStateProvider();
          final playlist = (await db.getPlaylists()).firstWhere(
            (p) => p.id == pid,
          );
          await tvState.switchPlaylist(playlist);
          tvState.setPlaylistLocked(pid, true);

          expect(tvState.isSelectedPlaylistLocked, isTrue);
          expect(
            tvState.getLiveProgramForChannel(tvState.channels.first),
            isNull,
          );
          expect(
            await tvState.getUpcomingProgramsForChannel(tvState.channels.first),
            isEmpty,
          );
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: EpgGridView(tvState: tvState)),
          ),
        );
        await tester.pump();

        expect(find.text('"Private Channels" is Locked'), findsOneWidget);
        expect(find.text('Unlock Playlist'), findsOneWidget);
        expect(find.text('Secret Channel HD'), findsNothing);
        expect(find.text('CHANNEL'), findsNothing);

        // Unlocking the playlist restores the EPG guide
        tvState.markPlaylistUnlocked(pid);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: EpgGridView(tvState: tvState)),
          ),
        );
        await tester.pump();

        expect(find.text('"Private Channels" is Locked'), findsNothing);
        expect(find.text('Secret Channel HD'), findsWidgets);

        await tester.runAsync(() async {
          await DatabaseService.instance.deletePlaylist(pid);
        });
        await tester.pump(const Duration(seconds: 11));
        await tester.pumpWidget(const SizedBox.shrink());
        tvState.dispose();
      },
    );
  });

  group('TvStateProvider refreshPlaylist URL guards', () {
    test(
      'handles built-in demo and memory:// playlists without network call',
      () async {
        final tvState = TvStateProvider();

        final demoPlaylist = Playlist(
          id: 901,
          name: 'Demo Public TV',
          type: PlaylistType.m3u,
          url: 'https://demo-iptv.internal/playlist.m3u',
        );
        final demoCount = await tvState.refreshPlaylist(demoPlaylist);
        expect(demoCount, 0);

        final memoryPlaylist = Playlist(
          id: 902,
          name: 'Imported Playlist',
          type: PlaylistType.m3u,
          url: 'memory://playlist.m3u',
        );
        await expectLater(
          () => tvState.refreshPlaylist(memoryPlaylist),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'message',
              contains('In-memory local playlists cannot be re-fetched'),
            ),
          ),
        );

        tvState.dispose();
      },
    );
  });

  group('MediaNotificationService', () {
    test(
      'dispatches transport notification actions to registered callbacks',
      () async {
        final calls = <String>[];
        await MediaNotificationService.instance.initialize(
          onPlay: () => calls.add('play'),
          onPause: () => calls.add('pause'),
          onRewind5: () => calls.add('rewind5'),
          onTogglePlayPause: () => calls.add('playPause'),
          onForward5: () => calls.add('forward5'),
          onSeekTo: (target) => calls.add('seek:${target.inSeconds}'),
          onStop: () => calls.add('stop'),
        );

        MediaNotificationService.instance.handleActionId(
          MediaNotificationService.actionPlay,
        );
        MediaNotificationService.instance.handleActionId(
          MediaNotificationService.actionPause,
        );
        MediaNotificationService.instance.handleActionId(
          MediaNotificationService.actionRewind5,
        );
        MediaNotificationService.instance.handleActionId('rewind5');
        MediaNotificationService.instance.handleActionId(
          MediaNotificationService.actionPlayPause,
        );
        MediaNotificationService.instance.handleActionId(
          MediaNotificationService.actionForward5,
        );
        MediaNotificationService.instance.handleActionId('forward5');
        MediaNotificationService.instance.handleActionId(
          MediaNotificationService.actionSeekTo,
          positionMs: 42000,
        );
        MediaNotificationService.instance.handleActionId(
          'seekTo',
          positionMs: 9000,
        );
        MediaNotificationService.instance.handleActionId(
          MediaNotificationService.actionStop,
        );
        MediaNotificationService.instance.handleActionId('unknown');

        expect(calls, [
          'play',
          'pause',
          'rewind5',
          'rewind5',
          'playPause',
          'forward5',
          'forward5',
          'seek:42',
          'seek:9',
          'stop',
        ]);
      },
    );
  });
}
