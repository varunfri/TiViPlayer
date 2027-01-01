import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:tv_player_app/models/channel.dart';
import 'package:tv_player_app/models/playlist.dart';
import 'package:tv_player_app/services/channel_filter_helper.dart';
import 'package:tv_player_app/services/json_playlist_parser.dart';

void main() {
  group('JsonPlaylistParser', () {
    test('detects JSON sources via url, content-type, and body prefix', () {
      expect(
        JsonPlaylistParser.isJsonSource(
          url: 'https://varfri.duckdns.org:8001/movies.json',
        ),
        isTrue,
      );
      expect(
        JsonPlaylistParser.isJsonSource(
          contentType: 'application/json; charset=utf-8',
        ),
        isTrue,
      );
      expect(JsonPlaylistParser.isJsonSource(body: '  {"items": []}'), isTrue);
      expect(
        JsonPlaylistParser.isJsonSource(
          url: 'https://example.com/list.m3u8',
          contentType: 'application/vnd.apple.mpegurl',
          body: '#EXTM3U\n#EXTINF:-1,Test\nhttp://a/b.m3u8',
        ),
        isFalse,
      );
    });

    test(
      'formats filename-style titles cleanly without breaking normal names',
      () {
        expect(
          JsonPlaylistParser.formatMediaTitle(
            'Alias Rukmini 2026 1080p Telugu.mkv',
          ),
          'Alias Rukmini 2026 1080p Telugu',
        );
        expect(
          JsonPlaylistParser.formatMediaTitle(
            'Main_Actor_Nahin_Hoon_2025_Hindi_720p_WEB_DL_ESub.mkv',
          ),
          'Main Actor Nahin Hoon 2025 Hindi 720p WEB DL ESub',
        );
        expect(
          JsonPlaylistParser.formatMediaTitle(
            'Dhurandhar.The.Revenge.2026.1080p.NF.mkv',
          ),
          'Dhurandhar The Revenge 2026 1080p NF',
        );
        expect(
          JsonPlaylistParser.formatMediaTitle('Dr. Strange'),
          'Dr. Strange',
        );
      },
    );

    test(
      'parses movies.json envelope, separates 18+, and discovers origins',
      () {
        final raw = jsonEncode({
          'success': true,
          'total': 3,
          'stream_base': 'https://varfri.duckdns.org:8000/teleplay/stream',
          'folders': ['root'],
          'items': [
            {
              'id': 1581,
              'title': 'Alias Rukmini 2026 1080p Telugu.mkv',
              'file_name': 'Alias Rukmini 2026 1080p Telugu.mkv',
              'folder': 'root',
              'group': 'Movies',
              'duration': 0,
              'poster': 'https://varfri.duckdns.org:8000/teleplay/poster/1581',
              'mime_type': 'video/x-matroska',
              'is18': 0,
              'stream_url':
                  'https://varfri.duckdns.org:8000/teleplay/stream/1581',
              'created_at': '2026-12-31 08:32:30',
            },
            {
              'id': 999,
              'title': 'Fallback_Movie_2025_Hindi_720p.mp4',
              'group': 'Movies',
              'duration': 5400,
              'mime_type': 'video/mp4',
              'is18': 0,
              'created_at': '2025-05-01 10:00:00',
            },
            {
              'id': 777,
              'title': 'Late_Night_Special_2024_English_1080p.mkv',
              'group': 'Movies',
              'duration': 0,
              'mime_type': 'video/x-matroska',
              'is18': 1,
              'stream_url':
                  'https://varfri.duckdns.org:8000/teleplay/stream/777',
              'created_at': '2024-02-15 00:00:00',
            },
          ],
        });

        final bundle = JsonPlaylistParser.parseJsonBundleFromString(
          raw,
          sourceUrl: 'https://varfri.duckdns.org:8001/movies.json',
        );

        expect(bundle.detectedType, PlaylistType.json);
        expect(
          bundle.discoveredOrigins,
          containsAll([
            'https://varfri.duckdns.org:8001',
            'https://varfri.duckdns.org:8000',
          ]),
        );
        expect(bundle.groups.keys, containsAll(['Movies', '18+']));
        expect(bundle.groups['Movies'], hasLength(2));
        expect(bundle.groups['18+'], hasLength(1));

        final first = bundle.groups['Movies']!.first;
        expect(first.name, 'Alias Rukmini 2026 1080p Telugu');
        expect(first.isLive, isFalse);
        expect(first.durationSeconds, isNull);
        expect(first.tvgId, '1581');
        expect(
          first.logoUrl,
          'https://varfri.duckdns.org:8000/teleplay/poster/1581',
        );
        expect(first.addedDate?.year, 2026);

        final fallback = bundle.groups['Movies']![1];
        expect(fallback.name, 'Fallback Movie 2025 Hindi 720p');
        expect(
          fallback.streamUrl,
          'https://varfri.duckdns.org:8000/teleplay/stream/999',
        );
        expect(fallback.durationSeconds, 5400);

        final adult = bundle.groups['18+']!.first;
        expect(adult.name, 'Late Night Special 2024 English 1080p');
        expect(adult.groupName, '18+');
      },
    );

    test('throws FormatException when success is false', () {
      expect(
        () => JsonPlaylistParser.parseJsonBundleFromString(
          '{"success": false, "error": "Feed offline"}',
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('PlaylistType.json round-trips cleanly in Playlist map', () {
      final pl = Playlist(
        id: 1,
        name: 'Movies JSON',
        type: PlaylistType.json,
        url: 'https://varfri.duckdns.org:8001/movies.json',
      );
      final restored = Playlist.fromMap(pl.toMap());
      expect(restored.type, PlaylistType.json);
    });
  });

  group('ChannelFilterHelper', () {
    final samples = [
      Channel(
        id: 1,
        playlistId: 1,
        groupId: 1,
        groupName: 'Movies',
        channelNumber: 1,
        name: 'Alias Rukmini 2026 1080p Telugu',
        streamUrl: 'https://host/movie1.mkv',
        tvgId: '1581',
        isLive: false,
        addedDate: DateTime(2026, 12, 31),
      ),
      Channel(
        id: 2,
        playlistId: 1,
        groupId: 1,
        groupName: 'Movies',
        channelNumber: 2,
        name: 'Main Actor Nahin Hoon 2025 720p Hindi',
        streamUrl: 'https://host/movie2.mp4',
        tvgId: '251',
        isLive: false,
        addedDate: DateTime(2025, 12, 1),
      ),
      Channel(
        id: 3,
        playlistId: 1,
        groupId: 2,
        groupName: '18+',
        channelNumber: 3,
        name: 'Late Night 2024 4K English',
        streamUrl: 'https://host/adult.mkv',
        tvgId: '777',
        isLive: false,
        addedDate: DateTime(2024, 2, 15),
      ),
    ];

    test(
      'matches multi-token search across title, year, quality, language, and id',
      () {
        expect(
          samples
              .where(
                (c) => ChannelFilterHelper.matchesSearchQuery(c, '2026 telugu'),
              )
              .map((c) => c.id),
          [1],
        );
        expect(
          samples
              .where(
                (c) => ChannelFilterHelper.matchesSearchQuery(c, '720p mp4'),
              )
              .map((c) => c.id),
          [2],
        );
        expect(
          samples
              .where((c) => ChannelFilterHelper.matchesSearchQuery(c, '777 4k'))
              .map((c) => c.id),
          [3],
        );
      },
    );

    test('filters by quality, language, year, format, and hideAdult', () {
      expect(
        samples
            .where(
              (c) => ChannelFilterHelper.matchesFilters(
                c,
                const ChannelSearchFilters(
                  quality: '1080p',
                  language: 'Telugu',
                ),
              ),
            )
            .map((c) => c.id),
        [1],
      );
      expect(
        samples
            .where(
              (c) => ChannelFilterHelper.matchesFilters(
                c,
                const ChannelSearchFilters(hideAdult: true),
              ),
            )
            .map((c) => c.id),
        [1, 2],
      );
      expect(
        samples
            .where(
              (c) => ChannelFilterHelper.matchesFilters(
                c,
                const ChannelSearchFilters(year: 2025, format: 'MP4'),
              ),
            )
            .map((c) => c.id),
        [2],
      );
    });

    test('extracts sorted dynamic filter options', () {
      final opts = ChannelFilterHelper.extractOptions(samples);
      expect(opts.qualities, ['4K', '1080p', '720p']);
      expect(opts.languages, ['English', 'Hindi', 'Telugu']);
      expect(opts.years, [2026, 2025, 2024]);
      expect(opts.formats, ['MKV', 'MP4']);
      expect(opts.hasAdultItems, isTrue);
    });
  });
}
