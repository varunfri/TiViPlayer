import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/channel.dart';
import 'playlist_parser.dart';

class XtreamService {
  final String serverUrl;
  final String username;
  final String password;
  final http.Client _client;

  XtreamService({
    required this.serverUrl,
    required this.username,
    required this.password,
    http.Client? client,
  }) : _client = client ?? http.Client();

  static const Map<String, String> _defaultHeaders = {
    'User-Agent':
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36',
    'Accept': 'application/json, text/plain, */*',
  };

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

  Iterable<dynamic> _asIterable(dynamic decoded) {
    if (decoded is List) return decoded;
    if (decoded is Map) return decoded.values;
    return const [];
  }

  Future<String?> _stalkerHandshake() async {
    try {
      final uri = Uri.parse(
        '$_stalkerEndpoint?type=stb&action=handshake&token=&JsHttpRequest=1-xml',
      );
      final res = await _client
          .get(uri, headers: _stalkerHeaders())
          .timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final data = json.decode(res.body);
        final js = data is Map ? data['js'] : null;
        final token = js is Map ? js['token']?.toString() : null;
        if (token != null && token.isNotEmpty) {
          // Some Stalker/Ministra portals require get_profile before VOD calls.
          try {
            await _client
                .get(
                  Uri.parse(
                    '$_stalkerEndpoint?type=stb&action=get_profile&hd=1&JsHttpRequest=1-xml',
                  ),
                  headers: _stalkerHeaders(token),
                )
                .timeout(const Duration(seconds: 10));
          } catch (_) {}
          return token;
        }
      }
    } catch (e) {
      debugPrint('[XtreamService] Stalker handshake error: $e');
    }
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
      final res = await _client
          .get(uri, headers: _defaultHeaders)
          .timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final data = json.decode(res.body);
        if (data is Map && data['user_info'] != null) {
          final auth = data['user_info']['auth'];
          return auth == 1 || auth == '1';
        }
      }
      return false;
    } catch (e) {
      debugPrint('[XtreamService] Auth error: $e');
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
      final genresRes = await _client
          .get(
            Uri.parse(
              '$_stalkerEndpoint?type=itv&action=get_genres&JsHttpRequest=1-xml',
            ),
            headers: headers,
          )
          .timeout(const Duration(seconds: 20));
      final Map<String, String> genreNames = {};
      if (genresRes.statusCode == 200) {
        final gData = json.decode(genresRes.body);
        final list = gData is Map ? gData['js'] : null;
        for (final g in _asIterable(list)) {
          if (g is! Map) continue;
          final id = g['id']?.toString() ?? '';
          final title = g['title']?.toString() ?? 'Live TV';
          if (id.isNotEmpty) genreNames[id] = title;
        }
      }

      final chRes = await _client
          .get(
            Uri.parse(
              '$_stalkerEndpoint?type=itv&action=get_all_channels&JsHttpRequest=1-xml',
            ),
            headers: headers,
          )
          .timeout(const Duration(seconds: 30));
      if (chRes.statusCode == 200) {
        final chData = json.decode(chRes.body);
        final js = chData is Map ? chData['js'] : null;
        final items = js is Map ? js['data'] : js;
        for (final item in _asIterable(items)) {
          if (item is! Map) continue;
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
    } catch (e) {
      debugPrint('[XtreamService] Stalker Live error: $e');
    }

    // 2. Fetch Stalker VOD categories & ordered list (movies/series)
    try {
      final vodCatRes = await _client
          .get(
            Uri.parse(
              '$_stalkerEndpoint?type=vod&action=get_categories&JsHttpRequest=1-xml',
            ),
            headers: headers,
          )
          .timeout(const Duration(seconds: 20));
      final Map<String, String> vodCats = {};
      if (vodCatRes.statusCode == 200) {
        final cData = json.decode(vodCatRes.body);
        final list = cData is Map ? cData['js'] : null;
        for (final c in _asIterable(list)) {
          if (c is! Map) continue;
          final id = c['id']?.toString() ?? '';
          final title = c['title']?.toString() ?? 'VOD';
          if (id.isNotEmpty && id != '*') vodCats[id] = title;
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
          final vodRes = await _client
              .get(
                Uri.parse(
                  '$_stalkerEndpoint?type=vod&action=get_ordered_list&category=$catId&p=$page&sortby=added&JsHttpRequest=1-xml',
                ),
                headers: headers,
              )
              .timeout(const Duration(seconds: 20));
          if (vodRes.statusCode != 200) break;
          final vData = json.decode(vodRes.body);
          final js = vData is Map ? vData['js'] : null;
          final items = js is Map ? js['data'] : js;
          final listItems = _asIterable(items).toList();
          if (listItems.isEmpty) break;

          for (final item in listItems) {
            if (item is! Map) continue;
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
                    addedDate: PlaylistParser.parseFlexibleDate(
                      item['added']?.toString(),
                    ),
                  ),
                );
          }

          final totalItems = js is Map
              ? (int.tryParse(js['total_items']?.toString() ?? '') ?? 0)
              : 0;
          final maxPageItems = js is Map
              ? (int.tryParse(js['max_page_items']?.toString() ?? '') ?? 14)
              : 14;
          if (totalItems == 0 || page * maxPageItems >= totalItems) break;
          page++;
        }
      }
    } catch (e) {
      debugPrint('[XtreamService] Stalker VOD error: $e');
    }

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
    if (cmd.startsWith('/')) {
      final uri = Uri.tryParse(_cleanServerUrl);
      if (uri != null) {
        cmd = '${uri.scheme}://${uri.authority}$cmd';
      }
    }
    return cmd;
  }

  Future<Map<String, List<Channel>>> fetchLiveStreams() async {
    final Map<String, List<Channel>> groupedChannels = {};
    try {
      final catUri = Uri.parse(
        '$_cleanServerUrl/player_api.php?username=$username&password=$password&action=get_live_categories',
      );
      final catRes = await _client
          .get(catUri, headers: _defaultHeaders)
          .timeout(const Duration(seconds: 20));
      final Map<String, String> categoryNames = {};

      if (catRes.statusCode == 200) {
        final catData = json.decode(catRes.body);
        for (final item in _asIterable(catData)) {
          if (item is! Map) continue;
          final catId = item['category_id']?.toString() ?? '';
          final catName = item['category_name']?.toString() ?? 'General';
          if (catId.isNotEmpty) {
            categoryNames[catId] = catName;
          }
        }
      }

      final streamUri = Uri.parse(
        '$_cleanServerUrl/player_api.php?username=$username&password=$password&action=get_live_streams',
      );
      final streamRes = await _client
          .get(streamUri, headers: _defaultHeaders)
          .timeout(const Duration(seconds: 45));

      if (streamRes.statusCode == 200) {
        final streamData = json.decode(streamRes.body);
        int index = 1;
        for (final item in _asIterable(streamData)) {
          if (item is! Map) continue;
          final streamId = (item['stream_id'] ?? item['id'])?.toString() ?? '';
          if (streamId.isEmpty) continue;
          final name =
              (item['name'] ?? item['title'])?.toString() ?? 'Channel $index';
          final catId = item['category_id']?.toString() ?? '';
          final logo = item['stream_icon']?.toString();
          final tvgId = item['epg_channel_id']?.toString();
          final groupName = categoryNames[catId] ?? 'All Channels';

          final streamUrl =
              '$_cleanServerUrl/live/$username/$password/$streamId.ts';

          final channel = Channel(
            playlistId: 1,
            groupId: 0,
            channelNumber:
                int.tryParse(item['num']?.toString() ?? '') ?? index++,
            name: name,
            streamUrl: streamUrl,
            logoUrl: (logo != null && logo.isNotEmpty) ? logo : null,
            tvgId: tvgId,
            isLive: true,
            addedDate: PlaylistParser.parseFlexibleDate(
              item['added']?.toString(),
            ),
          );

          groupedChannels.putIfAbsent(groupName, () => []).add(channel);
        }
      }
    } catch (e) {
      debugPrint('[XtreamService] fetchLiveStreams error: $e');
    }

    return groupedChannels;
  }

  Future<Map<String, List<Channel>>> fetchVodStreams() async {
    final Map<String, List<Channel>> groupedVod = {};
    try {
      final catUri = Uri.parse(
        '$_cleanServerUrl/player_api.php?username=$username&password=$password&action=get_vod_categories',
      );
      final catRes = await _client
          .get(catUri, headers: _defaultHeaders)
          .timeout(const Duration(seconds: 25));
      final Map<String, String> categoryNames = {};

      if (catRes.statusCode == 200) {
        final catData = json.decode(catRes.body);
        for (final item in _asIterable(catData)) {
          if (item is! Map) continue;
          final catId = item['category_id']?.toString() ?? '';
          final catName = item['category_name']?.toString() ?? 'Movies';
          if (catId.isNotEmpty) {
            categoryNames[catId] = catName;
          }
        }
      }

      final streamUri = Uri.parse(
        '$_cleanServerUrl/player_api.php?username=$username&password=$password&action=get_vod_streams',
      );
      final streamRes = await _client
          .get(streamUri, headers: _defaultHeaders)
          .timeout(const Duration(seconds: 60));

      if (streamRes.statusCode == 200) {
        final streamData = json.decode(streamRes.body);
        int index = 1;
        for (final item in _asIterable(streamData)) {
          if (item is! Map) continue;
          final streamId = (item['stream_id'] ?? item['id'])?.toString() ?? '';
          if (streamId.isEmpty) continue;
          final name =
              (item['name'] ?? item['title'])?.toString() ?? 'VOD $index';
          final catId = item['category_id']?.toString() ?? '';
          final logo = (item['stream_icon'] ?? item['cover'])?.toString();
          final rawExt = item['container_extension']?.toString().trim() ?? '';
          final ext = rawExt.isEmpty ? 'mp4' : rawExt;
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
                  channelNumber:
                      int.tryParse(item['num']?.toString() ?? '') ?? index++,
                  name: name,
                  streamUrl: streamUrl,
                  logoUrl: (logo != null && logo.isNotEmpty) ? logo : null,
                  isLive: false,
                  addedDate: PlaylistParser.parseFlexibleDate(
                    (item['added'] ?? item['releaseDate'])?.toString(),
                  ),
                ),
              );
        }
      }
    } catch (e) {
      debugPrint('[XtreamService] fetchVodStreams error: $e');
    }

    return groupedVod;
  }
}
