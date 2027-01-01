import 'dart:convert';
import '../models/channel.dart';
import '../models/playlist.dart';
import 'playlist_parser.dart';

/// Pure-Dart parser for JSON stream / movie feed playlists such as
/// `https://varfri.duckdns.org:8001/movies.json`.
///
/// Supports:
/// - Envelope objects (`{ "success": true, "stream_base": "...", "items": [...] }`)
/// - Alternate list wrappers (`channels`, `streams`, `movies`, `data`)
/// - Plain JSON arrays (`[{...}, ...]`)
/// - Automatic clean title formatting (strips video extensions, replaces `_` / scene dots)
/// - Separate `"18+"` category for items flagged with `is18` (`1`, `"1"`, or `true`)
class JsonPlaylistParser {
  static const String adultGroupName = '18+';
  static const String defaultGroupName = 'Movies';

  static final RegExp _videoExtRegex = RegExp(
    r'\.(mkv|mp4|avi|mov|webm|m4v|wmv|flv|ts|m2ts)$',
    caseSensitive: false,
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s+');
  static final RegExp _dotSeparatorRegex = RegExp(r'\.+');

  /// Returns true when the URL, HTTP content-type, or body prefix indicates JSON.
  static bool isJsonSource({String? url, String? contentType, String? body}) {
    final ct = (contentType ?? '').toLowerCase();
    if (ct.contains('application/json') || ct.contains('+json')) {
      return true;
    }

    if (body != null) {
      final trimmed = body.trimLeft();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        return true;
      }
      if (trimmed.startsWith('#EXTM3U')) {
        return false;
      }
    }

    if (url != null && url.trim().isNotEmpty) {
      final parsed = Uri.tryParse(url.trim());
      final path = (parsed?.path ?? url).toLowerCase();
      if (path.endsWith('.json')) {
        return true;
      }
    }

    return false;
  }

  /// Cleans raw filename-like titles for clean display in cards and player OSD.
  ///
  /// Examples:
  /// - `Alias Rukmini 2026 1080p Telugu.mkv` -> `Alias Rukmini 2026 1080p Telugu`
  /// - `Main_Actor_Nahin_Hoon_2025_Hindi_720p.mkv` -> `Main Actor Nahin Hoon 2025 Hindi 720p`
  /// - `Dhurandhar.The.Revenge.2026.1080p.NF.mkv` -> `Dhurandhar The Revenge 2026 1080p NF`
  static String formatMediaTitle(String raw) {
    var cleaned = raw.trim();
    if (cleaned.isEmpty) return 'Untitled';

    cleaned = cleaned.replaceAll(_videoExtRegex, '');
    cleaned = cleaned.replaceAll('_', ' ');

    // Convert dot-separated scene release names when the title has no spaces
    // (preserves normal titles like "Dr. Strange" or "Mr. Robot").
    if (!cleaned.contains(' ') && cleaned.split('.').length >= 3) {
      cleaned = cleaned.replaceAll(_dotSeparatorRegex, ' ');
    } else if (cleaned.contains('.') &&
        RegExp(
          r'\.(?:19|20)\d{2}\.|\.(?:480p|720p|1080p|2160p|4k|web|hdrip|bluray)\b',
          caseSensitive: false,
        ).hasMatch(cleaned)) {
      cleaned = cleaned.replaceAll(_dotSeparatorRegex, ' ');
    }

    cleaned = cleaned.replaceAll(_whitespaceRegex, ' ').trim();
    return cleaned.isEmpty ? raw.trim() : cleaned;
  }

  static bool _parseIsAdult(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      return lower == '1' || lower == 'true' || lower == 'yes';
    }
    return false;
  }

  static String? _resolveUrl(dynamic raw, {String? baseUrl}) {
    if (raw == null) return null;
    final trimmed = raw.toString().trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (baseUrl != null && baseUrl.trim().isNotEmpty) {
      final base = Uri.tryParse(baseUrl.trim());
      if (base != null && base.hasScheme) {
        return base.resolve(trimmed).toString();
      }
    }
    return trimmed;
  }

  static String? _extractOrigin(String? url) {
    if (url == null || url.isEmpty) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
    return uri.origin;
  }

  static bool _inferIsLive(
    Map<String, dynamic> item,
    String streamUrl,
    String groupName,
  ) {
    final explicitLive = item['is_live'] ?? item['isLive'];
    if (explicitLive is bool) return explicitLive;
    if (explicitLive is num) return explicitLive != 0;

    final mime = (item['mime_type'] ?? item['mimeType'] ?? '')
        .toString()
        .toLowerCase();
    if (mime.startsWith('video/')) return false;

    final lowerUrl = streamUrl.toLowerCase();
    if (lowerUrl.contains('/teleplay/stream/') ||
        lowerUrl.contains('/movie/') ||
        lowerUrl.contains('/series/') ||
        lowerUrl.contains('/vod/') ||
        _videoExtRegex.hasMatch(Uri.tryParse(lowerUrl)?.path ?? lowerUrl)) {
      return false;
    }

    final lowerGroup = groupName.toLowerCase();
    if (PlaylistParser.vodKeywords.any(lowerGroup.contains) ||
        groupName == adultGroupName) {
      return false;
    }

    return true;
  }

  static String _resolveGroupName(Map<String, dynamic> item, bool isAdult) {
    if (isAdult) return adultGroupName;

    final rawGroup = (item['group'] ?? item['group_title'] ?? item['category'])
        ?.toString()
        .trim();
    if (rawGroup != null && rawGroup.isNotEmpty) {
      return rawGroup;
    }

    final rawFolder = item['folder']?.toString().trim();
    if (rawFolder != null &&
        rawFolder.isNotEmpty &&
        rawFolder.toLowerCase() != 'root') {
      return rawFolder;
    }

    return defaultGroupName;
  }

  /// Parses a JSON playlist string into a [ParsedPlaylistBundle] with
  /// `detectedType: PlaylistType.json`.
  static ParsedPlaylistBundle parseJsonBundleFromString(
    String raw, {
    String? sourceUrl,
  }) {
    final dynamic decoded = jsonDecode(raw);
    String? streamBase;
    List<dynamic> rawItems;

    if (decoded is List) {
      rawItems = decoded;
    } else if (decoded is Map) {
      final map = Map<String, dynamic>.from(decoded);
      if (map['success'] == false) {
        final message =
            map['error']?.toString() ??
            map['message']?.toString() ??
            'JSON feed reported failure (success: false)';
        throw FormatException(message);
      }
      streamBase = (map['stream_base'] ?? map['streamBase'])?.toString().trim();
      final candidate =
          map['items'] ??
          map['channels'] ??
          map['streams'] ??
          map['movies'] ??
          map['data'];
      if (candidate is List) {
        rawItems = candidate;
      } else {
        throw const FormatException(
          'JSON playlist must contain an "items" array (or be a top-level list).',
        );
      }
    } else {
      throw const FormatException(
        'Unsupported JSON playlist format (expected object or array).',
      );
    }

    final grouped = <String, List<Channel>>{};
    final origins = <String>{};
    final sourceOrigin = _extractOrigin(sourceUrl);
    if (sourceOrigin != null) origins.add(sourceOrigin);
    final baseOrigin = _extractOrigin(streamBase);
    if (baseOrigin != null) origins.add(baseOrigin);

    var channelNumber = 1;
    var sortOrder = 0;

    for (final entry in rawItems) {
      if (entry is! Map) continue;
      final item = Map<String, dynamic>.from(entry);

      final rawId = item['id']?.toString().trim();
      var streamUrl = _resolveUrl(
        item['stream_url'] ?? item['streamUrl'] ?? item['url'],
        baseUrl: streamBase ?? sourceUrl,
      );
      if ((streamUrl == null || streamUrl.isEmpty) &&
          streamBase != null &&
          streamBase.isNotEmpty &&
          rawId != null &&
          rawId.isNotEmpty) {
        final cleanBase = streamBase.endsWith('/')
            ? streamBase.substring(0, streamBase.length - 1)
            : streamBase;
        streamUrl = '$cleanBase/$rawId';
      }
      if (streamUrl == null || streamUrl.isEmpty) continue;

      final streamOrigin = _extractOrigin(streamUrl);
      if (streamOrigin != null) origins.add(streamOrigin);

      final posterUrl = _resolveUrl(
        item['poster'] ?? item['logo'] ?? item['logo_url'] ?? item['cover'],
        baseUrl: streamBase ?? sourceUrl,
      );
      final posterOrigin = _extractOrigin(posterUrl);
      if (posterOrigin != null) origins.add(posterOrigin);

      final rawTitle =
          (item['title'] ?? item['name'] ?? item['file_name'] ?? '')
              .toString()
              .trim();
      final displayTitle = formatMediaTitle(
        rawTitle.isNotEmpty
            ? rawTitle
            : (item['file_name']?.toString() ?? 'Item $channelNumber'),
      );

      final isAdult = _parseIsAdult(item['is18'] ?? item['is_adult']);
      final groupName = _resolveGroupName(item, isAdult);
      final isLive = _inferIsLive(item, streamUrl, groupName);

      int? durationSeconds;
      final rawDuration = item['duration'];
      if (rawDuration is num && rawDuration > 0) {
        durationSeconds = rawDuration.round();
      } else if (rawDuration is String) {
        final parsed = int.tryParse(rawDuration.trim());
        if (parsed != null && parsed > 0) durationSeconds = parsed;
      }

      final addedDate = PlaylistParser.parseFlexibleDate(
        (item['created_at'] ?? item['added_date'] ?? item['updated_at'])
            ?.toString(),
      );

      final channel = Channel(
        playlistId: 0,
        groupId: 0,
        groupName: groupName,
        channelNumber: channelNumber++,
        name: displayTitle,
        streamUrl: streamUrl,
        logoUrl: posterUrl,
        tvgId: (rawId != null && rawId.isNotEmpty)
            ? rawId
            : item['tvg_id']?.toString(),
        sortOrder: sortOrder++,
        isLive: isLive,
        durationSeconds: durationSeconds,
        addedDate: addedDate,
      );

      grouped.putIfAbsent(groupName, () => []).add(channel);
    }

    return ParsedPlaylistBundle(
      groups: grouped,
      detectedType: PlaylistType.json,
      discoveredOrigins: origins,
    );
  }
}
