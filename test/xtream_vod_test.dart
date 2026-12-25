import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tv_player_app/models/channel.dart';
import 'package:tv_player_app/services/playback_classifier.dart';
import 'package:tv_player_app/services/playlist_parser.dart';
import 'package:tv_player_app/services/xtream_service.dart';

void main() {
  group('XtreamService Live + VOD & Stalker Portal', () {
    test(
      'fetchAllStreams merges Xtream live and VOD streams (including Map-shaped VOD JSON)',
      () async {
        final mockClient = MockClient((request) async {
          final action = request.url.queryParameters['action'];
          switch (action) {
            case 'get_live_categories':
              return http.Response(
                jsonEncode([
                  {'category_id': '1', 'category_name': 'Sports'},
                ]),
                200,
              );
            case 'get_live_streams':
              return http.Response(
                jsonEncode([
                  {
                    'stream_id': 101,
                    'name': 'Sports HD',
                    'category_id': '1',
                    'num': '1',
                  },
                ]),
                200,
              );
            case 'get_vod_categories':
              return http.Response(
                jsonEncode([
                  {'category_id': '10', 'category_name': 'Action'},
                ]),
                200,
              );
            case 'get_vod_streams':
              return http.Response(
                jsonEncode({
                  '0': {
                    'stream_id': 501,
                    'name': 'Inception (2010)',
                    'category_id': '10',
                    'container_extension': '',
                  },
                }),
                200,
              );
            default:
              return http.Response('[]', 200);
          }
        });

        final service = XtreamService(
          serverUrl: 'http://demo.xtream.test',
          username: 'user1',
          password: 'pw1',
          client: mockClient,
        );

        final grouped = await service.fetchAllStreams();
        expect(grouped.containsKey('Sports'), isTrue);
        expect(grouped['Sports']!.single.isLive, isTrue);

        expect(grouped.containsKey('Action (VOD)'), isTrue);
        final vod = grouped['Action (VOD)']!.single;
        expect(vod.isLive, isFalse);
        expect(
          vod.streamUrl,
          'http://demo.xtream.test/movie/user1/pw1/501.mp4',
        );
      },
    );

    test(
      'fetchAllStreams supports Stalker Portal handshake + Live + VOD',
      () async {
        final mockClient = MockClient((request) async {
          final type = request.url.queryParameters['type'];
          final action = request.url.queryParameters['action'];
          if (type == 'stb' && action == 'handshake') {
            return http.Response(
              jsonEncode({
                'js': {'token': 'tok123'},
              }),
              200,
            );
          }
          if (type == 'stb' && action == 'get_profile') {
            return http.Response(
              jsonEncode({
                'js': {'id': 1},
              }),
              200,
            );
          }
          if (type == 'itv' && action == 'get_genres') {
            return http.Response(
              jsonEncode({
                'js': [
                  {'id': '1', 'title': 'News'},
                ],
              }),
              200,
            );
          }
          if (type == 'itv' && action == 'get_all_channels') {
            return http.Response(
              jsonEncode({
                'js': {
                  'data': [
                    {
                      'name': 'News 24',
                      'tv_genre_id': '1',
                      'cmd': 'ffmpeg http://cdn.test/live/1.ts',
                    },
                  ],
                },
              }),
              200,
            );
          }
          if (type == 'vod' && action == 'get_categories') {
            return http.Response(
              jsonEncode({
                'js': [
                  {'id': '20', 'title': 'Cinema'},
                ],
              }),
              200,
            );
          }
          if (type == 'vod' && action == 'get_ordered_list') {
            return http.Response(
              jsonEncode({
                'js': {
                  'total_items': 1,
                  'max_page_items': 14,
                  'data': [
                    {
                      'name': 'Dune (2021)',
                      'cmd': 'http://cdn.test/vod/dune.mkv',
                    },
                  ],
                },
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        });

        final service = XtreamService(
          serverUrl: 'http://stalker.test/c/',
          username: '00:1A:79:AA:BB:CC',
          password: '',
          client: mockClient,
        );

        expect(service.isStalkerPortal, isTrue);
        final grouped = await service.fetchAllStreams();
        expect(grouped['News']!.single.isLive, isTrue);
        expect(grouped['Cinema (VOD)']!.single.isLive, isFalse);
        expect(
          grouped['Cinema (VOD)']!.single.streamUrl,
          'http://cdn.test/vod/dune.mkv',
        );
      },
    );

    test(
      'PlaybackClassifier keeps Xtream Live TV channels in Movies category as Live',
      () {
        final liveInMoviesGroup = Channel(
          id: 1,
          playlistId: 1,
          groupId: 1,
          groupName: 'Movies',
          channelNumber: 145,
          name: 'Sun Gemini Movies HD',
          streamUrl: 'http://demo.xtream.test/live/user/pw/145.ts',
          isLive: true,
        );
        expect(
          PlaybackClassifier.isVodStream(
            manifestIsVod: null,
            playbackDuration: const Duration(minutes: 25),
            channel: liveInMoviesGroup,
            playlist: null,
          ),
          isFalse,
        );

        final vodMovie = Channel(
          id: 2,
          playlistId: 1,
          groupId: 2,
          groupName: 'Movies (VOD)',
          channelNumber: 501,
          name: 'Inception (2010)',
          streamUrl: 'http://demo.xtream.test/movie/user/pw/501.mp4',
          isLive: false,
        );
        expect(
          PlaybackClassifier.isVodStream(
            manifestIsVod: null,
            playbackDuration: Duration.zero,
            channel: vodMovie,
            playlist: null,
          ),
          isTrue,
        );
      },
    );

    test(
      'PlaylistParser extracts M3U date attributes into Channel.addedDate',
      () {
        const m3u = '''#EXTM3U
#EXTINF:-1 tvg-id="m1" tvg-date="2025-12-24" group-title="Movies",Latest Movie
http://cdn.test/movie/latest.mp4
#EXTINF:-1 tvg-id="m2" added="2024-05-10" group-title="Movies",Older Movie
http://cdn.test/movie/older.mp4
''';
        final bundle = PlaylistParser.parseM3uWithMetadata(m3u);
        final movies = bundle.groups['Movies']!;
        expect(movies.length, 2);
        expect(movies[0].addedDate, DateTime(2025, 12, 24));
        expect(movies[1].addedDate, DateTime(2024, 5, 10));
      },
    );
  });
}
