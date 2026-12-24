import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/channel.dart';

class XtreamService {
  final String serverUrl;
  final String username;
  final String password;

  XtreamService({
    required this.serverUrl,
    required this.username,
    required this.password,
  });

  String get _cleanServerUrl {
    var url = serverUrl.trim();
    if (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'http://$url';
    }
    return url;
  }

  /// Detects Stalker / Ministra portal URLs or MAC-address credentials.
  bool get isStalkerPortal {
    final lower = _cleanServerUrl.toLowerCase();
    final macRegex = RegExp(r'^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$');
    return macRegex.hasMatch(username.trim()) ||
        lower.contains('stalker_portal') ||
        lower.contains('portal.php') ||
        lower.endsWith('/c');
  }

  String get _stalkerEndpoint {
    var base = _cleanServerUrl;
    if (base.endsWith('/c')) {
      base = base.substring(0, base.length - 2);
    }
    if (base.endsWith('portal.php') || base.endsWith('load.php')) {
      return base;
    }
    if (base.contains('stalker_portal')) {
      return '$base/server/load.php';
    }
    return '$base/portal.php';
  }

  Map<String, String> _stalkerHeaders([String? token]) {
    final mac = username.trim();
    return {
      'User-Agent':
          'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 250 Safari/533.3',
      'X-User-Agent': 'Model: MAG250; Link: WiFi',
      'Cookie': 'mac=$mac; stb_lang=en; timezone=UTC',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  String get epgUrl =>
      '$_cleanServerUrl/xmltv.php?username=$username&password=$password';

  Future<String?> _stalkerHandshake() async {
    try {
      final uri = Uri.parse(
        '$_stalkerEndpoint?type=stb&action=handshake&token=&JsHttpRequest=1-xml',
      );
      final res = await http
          .get(uri, headers: _stalkerHeaders())
          .timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final data = json.decode(res.body);
        final js = data is Map ? data['js'] : null;
        final token = js is Map ? js['token']?.toString() : null;
        if (token != null && token.isNotEmpty) return token;
      }
    } catch (_) {}
    return null;
  }

  Future<bool> authenticate() async {
    if (isStalkerPortal) {
      final token = await _stalkerHandshake();
      return token != null;
    }
    try {
      final uri = Uri.parse(
        '$_cleanServerUrl/player_api.php?username=$username&password=$password',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final data = json.decode(res.body);
        if (data is Map && data['user_info'] != null) {
          final auth = data['user_info']['auth'];
          return auth == 1 || auth == '1';
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Fetches both Live TV and VOD streams (supporting Xtream Codes & Stalker Portal).
  Future<Map<String, List<Channel>>> fetchAllStreams() async {
    if (isStalkerPortal) {
      return _fetchStalkerAllStreams();
    }
    final liveFuture = fetchLiveStreams();
    final vodFuture = fetchVodStreams();
    final results = await Future.wait([liveFuture, vodFuture]);
    final Map<String, List<Channel>> merged = {...results[0]};
    for (final entry in results[1].entries) {
      merged.putIfAbsent(entry.key, () => []).addAll(entry.value);
    }
    return merged;
  }

  Future<Map<String, List<Channel>>> _fetchStalkerAllStreams() async {
    final token = await _stalkerHandshake();
    if (token == null) return {};
    final headers = _stalkerHeaders(token);
    final Map<String, List<Channel>> grouped = {};
    int channelIndex = 1;

    // 1. Fetch Stalker Live TV genres & channels
    try {
      final genresRes = await http
          .get(
            Uri.parse('$_stalkerEndpoint?type=itv&action=get_genres'),
            headers: headers,
          )
          .timeout(const Duration(seconds: 20));
      final Map<String, String> genreNames = {};
      if (genresRes.statusCode == 200) {
        final gData = json.decode(genresRes.body);
        final list = gData is Map ? gData['js'] : null;
        if (list is List) {
          for (final g in list) {
            final id = g['id']?.toString() ?? '';
            final title = g['title']?.toString() ?? 'Live TV';
            if (id.isNotEmpty) genreNames[id] = title;
          }
        }
      }

      final chRes = await http
          .get(
            Uri.parse('$_stalkerEndpoint?type=itv&action=get_all_channels'),
            headers: headers,
          )
          .timeout(const Duration(seconds: 30));
      if (chRes.statusCode == 200) {
        final chData = json.decode(chRes.body);
        final js = chData is Map ? chData['js'] : null;
        final items = js is Map ? js['data'] : null;
        if (items is List) {
          for (final item in items) {
            final cmd = _extractStalkerCmd(item['cmd']?.toString() ?? '');
            if (cmd.isEmpty) continue;
            final name = item['name']?.toString() ?? 'Channel $channelIndex';
            final genreId = item['tv_genre_id']?.toString() ?? '';
            final groupName = genreNames[genreId] ?? 'Live TV';
            final logo = item['logo']?.toString();
            final numVal = int.tryParse(item['number']?.toString() ?? '');
            grouped
                .putIfAbsent(groupName, () => [])
                .add(
                  Channel(
                    playlistId: 1,
                    groupId: 0,
                    channelNumber: numVal ?? channelIndex++,
                    name: name,
                    streamUrl: cmd,
                    logoUrl: (logo != null && logo.isNotEmpty) ? logo : null,
                    isLive: true,
                  ),
                );
          }
        }
      }
    } catch (_) {}

    // 2. Fetch Stalker VOD categories & ordered list (movies/series)
    try {
      final vodCatRes = await http
          .get(
            Uri.parse('$_stalkerEndpoint?type=vod&action=get_categories'),
            headers: headers,
          )
          .timeout(const Duration(seconds: 20));
      final Map<String, String> vodCats = {};
      if (vodCatRes.statusCode == 200) {
        final cData = json.decode(vodCatRes.body);
        final list = cData is Map ? cData['js'] : null;
        if (list is List) {
          for (final c in list) {
            final id = c['id']?.toString() ?? '';
            final title = c['title']?.toString() ?? 'VOD';
            if (id.isNotEmpty && id != '*') vodCats[id] = title;
          }
        }
      }
      if (vodCats.isEmpty) {
        vodCats['*'] = 'Movies & VOD';
      }

      for (final entry in vodCats.entries) {
        final catId = entry.key;
        final catName =
            entry.value.toLowerCase().contains('vod') ||
                entry.value.toLowerCase().contains('movie')
            ? entry.value
            : '${entry.value} (VOD)';
        int page = 1;
        while (page <= 10) {
          final vodRes = await http
              .get(
                Uri.parse(
                  '$_stalkerEndpoint?type=vod&action=get_ordered_list&category=$catId&p=$page&sortby=added',
                ),
                headers: headers,
              )
              .timeout(const Duration(seconds: 20));
          if (vodRes.statusCode != 200) break;
          final vData = json.decode(vodRes.body);
          final js = vData is Map ? vData['js'] : null;
          final items = js is Map ? js['data'] : null;
          if (items is! List || items.isEmpty) break;

          for (final item in items) {
            var cmd = _extractStalkerCmd(item['cmd']?.toString() ?? '');
            if (cmd.isEmpty) continue;
            final name = item['name']?.toString() ?? 'Movie $channelIndex';
            final logo =
                item['screenshot_uri']?.toString() ?? item['logo']?.toString();
            grouped
                .putIfAbsent(catName, () => [])
                .add(
                  Channel(
                    playlistId: 1,
                    groupId: 0,
                    channelNumber: channelIndex++,
                    name: name,
                    streamUrl: cmd,
                    logoUrl: (logo != null && logo.isNotEmpty) ? logo : null,
                    isLive: false,
                  ),
                );
          }

          final totalItems =
              int.tryParse(js['total_items']?.toString() ?? '') ?? 0;
          final maxPageItems =
              int.tryParse(js['max_page_items']?.toString() ?? '') ?? 14;
          if (page * maxPageItems >= totalItems) break;
          page++;
        }
      }
    } catch (_) {}

    return grouped;
  }

  String _extractStalkerCmd(String raw) {
    var cmd = raw.trim();
    if (cmd.startsWith('ffmpeg ')) {
      cmd = cmd.substring(7).trim();
    } else if (cmd.startsWith('ffrt ')) {
      cmd = cmd.substring(5).trim();
    } else if (cmd.startsWith('auto ')) {
      cmd = cmd.substring(5).trim();
    }
    return cmd;
  }

  Future<Map<String, List<Channel>>> fetchLiveStreams() async {
    // 1. Fetch Categories
    final catUri = Uri.parse(
      '$_cleanServerUrl/player_api.php?username=$username&password=$password&action=get_live_categories',
    );
    final catRes = await http.get(catUri).timeout(const Duration(seconds: 20));
    final Map<String, String> categoryNames = {};

    if (catRes.statusCode == 200) {
      final catData = json.decode(catRes.body);
      if (catData is List) {
        for (final item in catData) {
          final catId = item['category_id']?.toString() ?? '';
          final catName = item['category_name']?.toString() ?? 'General';
          if (catId.isNotEmpty) {
            categoryNames[catId] = catName;
          }
        }
      }
    }

    // 2. Fetch Streams
    final streamUri = Uri.parse(
      '$_cleanServerUrl/player_api.php?username=$username&password=$password&action=get_live_streams',
    );
    final streamRes = await http
        .get(streamUri)
        .timeout(const Duration(seconds: 30));
    final Map<String, List<Channel>> groupedChannels = {};

    if (streamRes.statusCode == 200) {
      final streamData = json.decode(streamRes.body);
      if (streamData is List) {
        int index = 1;
        for (final item in streamData) {
          final streamId = item['stream_id']?.toString() ?? '';
          final name = item['name']?.toString() ?? 'Channel $index';
          final catId = item['category_id']?.toString() ?? '';
          final logo = item['stream_icon']?.toString();
          final tvgId = item['epg_channel_id']?.toString();
          final groupName = categoryNames[catId] ?? 'All Channels';

          final streamUrl =
              '$_cleanServerUrl/live/$username/$password/$streamId.ts';

          final channel = Channel(
            playlistId: 1,
            groupId: 0,
            channelNumber: item['num'] is int ? item['num'] : index++,
            name: name,
            streamUrl: streamUrl,
            logoUrl: (logo != null && logo.isNotEmpty) ? logo : null,
            tvgId: tvgId,
            isLive: true,
          );

          groupedChannels.putIfAbsent(groupName, () => []).add(channel);
        }
      }
    }

    return groupedChannels;
  }

  Future<Map<String, List<Channel>>> fetchVodStreams() async {
    final Map<String, List<Channel>> groupedVod = {};
    try {
      final catUri = Uri.parse(
        '$_cleanServerUrl/player_api.php?username=$username&password=$password&action=get_vod_categories',
      );
      final catRes = await http
          .get(catUri)
          .timeout(const Duration(seconds: 20));
      final Map<String, String> categoryNames = {};

      if (catRes.statusCode == 200) {
        final catData = json.decode(catRes.body);
        if (catData is List) {
          for (final item in catData) {
            final catId = item['category_id']?.toString() ?? '';
            final catName = item['category_name']?.toString() ?? 'Movies';
            if (catId.isNotEmpty) {
              categoryNames[catId] = catName;
            }
          }
        }
      }

      final streamUri = Uri.parse(
        '$_cleanServerUrl/player_api.php?username=$username&password=$password&action=get_vod_streams',
      );
      final streamRes = await http
          .get(streamUri)
          .timeout(const Duration(seconds: 30));

      if (streamRes.statusCode == 200) {
        final streamData = json.decode(streamRes.body);
        if (streamData is List) {
          int index = 1;
          for (final item in streamData) {
            final streamId = item['stream_id']?.toString() ?? '';
            if (streamId.isEmpty) continue;
            final name = item['name']?.toString() ?? 'VOD $index';
            final catId = item['category_id']?.toString() ?? '';
            final logo = item['stream_icon']?.toString();
            final ext = item['container_extension']?.toString() ?? 'mp4';
            final rawGroup = categoryNames[catId] ?? 'Movies & VOD';
            final groupName =
                rawGroup.toLowerCase().contains('vod') ||
                    rawGroup.toLowerCase().contains('movie')
                ? rawGroup
                : '$rawGroup (VOD)';

            final streamUrl =
                '$_cleanServerUrl/movie/$username/$password/$streamId.$ext';

            groupedVod
                .putIfAbsent(groupName, () => [])
                .add(
                  Channel(
                    playlistId: 1,
                    groupId: 0,
                    channelNumber: item['num'] is int ? item['num'] : index++,
                    name: name,
                    streamUrl: streamUrl,
                    logoUrl: (logo != null && logo.isNotEmpty) ? logo : null,
                    isLive: false,
                  ),
                );
          }
        }
      }
    } catch (_) {}

    return groupedVod;
  }
}
