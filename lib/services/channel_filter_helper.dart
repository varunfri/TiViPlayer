import '../models/channel.dart';

/// Immutable multi-parameter filter specification for channel/movie browsing.
class ChannelSearchFilters {
  final String? quality; // e.g. '4K', '1080p', '720p', '480p'
  final String? language; // e.g. 'Hindi', 'Telugu', 'English'
  final int? year; // e.g. 2026, 2025
  final String? format; // e.g. 'MKV', 'MP4', 'HLS', 'TS', 'MPD'
  final bool hideAdult;

  const ChannelSearchFilters({
    this.quality,
    this.language,
    this.year,
    this.format,
    this.hideAdult = false,
  });

  static const ChannelSearchFilters empty = ChannelSearchFilters();

  bool get isEmpty =>
      quality == null &&
      language == null &&
      year == null &&
      format == null &&
      !hideAdult;

  int get activeCount {
    var count = 0;
    if (quality != null) count++;
    if (language != null) count++;
    if (year != null) count++;
    if (format != null) count++;
    if (hideAdult) count++;
    return count;
  }

  ChannelSearchFilters copyWith({
    String? quality,
    bool clearQuality = false,
    String? language,
    bool clearLanguage = false,
    int? year,
    bool clearYear = false,
    String? format,
    bool clearFormat = false,
    bool? hideAdult,
  }) {
    return ChannelSearchFilters(
      quality: clearQuality ? null : (quality ?? this.quality),
      language: clearLanguage ? null : (language ?? this.language),
      year: clearYear ? null : (year ?? this.year),
      format: clearFormat ? null : (format ?? this.format),
      hideAdult: hideAdult ?? this.hideAdult,
    );
  }
}

/// Available filter chip options dynamically derived from a playlist's items.
class ChannelFilterOptions {
  final List<String> qualities;
  final List<String> languages;
  final List<int> years;
  final List<String> formats;
  final bool hasAdultItems;

  const ChannelFilterOptions({
    required this.qualities,
    required this.languages,
    required this.years,
    required this.formats,
    required this.hasAdultItems,
  });
}

/// Pure-Dart metadata extractors, multi-token search matching, and multi-parameter
/// filtering helpers shared across M3U, Xtream, and JSON playlists.
class ChannelFilterHelper {
  static final RegExp _yearRegex = RegExp(r'\b(19\d{2}|20[0-3]\d)\b');
  static final RegExp _adultGroupRegex = RegExp(
    r'(?:^|\b)(18\+|adult|nsfw|xxx)(?:\b|$)',
    caseSensitive: false,
  );
  static final RegExp _splitTokensRegex = RegExp(r'\s+');

  static const List<String> knownLanguages = [
    'Hindi',
    'Telugu',
    'Tamil',
    'Malayalam',
    'Kannada',
    'English',
    'Punjabi',
    'Bengali',
    'Marathi',
    'Gujarati',
    'Korean',
    'Japanese',
    'Spanish',
    'French',
    'Dual Audio',
    'Multi Audio',
  ];

  static const List<String> qualityOrder = ['4K', '1080p', '720p', '480p'];

  static bool isAdultChannel(Channel channel) {
    final g = (channel.groupName ?? '').trim();
    if (g == '18+') return true;
    return _adultGroupRegex.hasMatch(g);
  }

  /// Extracts a 4-digit release year from the title, falling back to `addedDate?.year`.
  static int? extractYear(Channel channel) {
    final match = _yearRegex.firstMatch(channel.name);
    if (match != null) {
      return int.tryParse(match.group(1)!);
    }
    return channel.addedDate?.year;
  }

  /// Extracts normalized quality tag (`4K`, `1080p`, `720p`, `480p`) from title or URL.
  static String? extractQuality(Channel channel) {
    final hay =
        '${channel.name} ${channel.groupName ?? ''} ${channel.streamUrl}'
            .toLowerCase();
    if (hay.contains('2160p') ||
        RegExp(r'\b4k\b').hasMatch(hay) ||
        RegExp(r'\buhd\b').hasMatch(hay)) {
      return '4K';
    }
    if (hay.contains('1080p') || RegExp(r'\bfhd\b').hasMatch(hay)) {
      return '1080p';
    }
    if (hay.contains('720p') || RegExp(r'\bhd\b').hasMatch(hay)) {
      return '720p';
    }
    if (hay.contains('480p') ||
        hay.contains('360p') ||
        RegExp(r'\bsd\b').hasMatch(hay)) {
      return '480p';
    }
    return null;
  }

  static int qualityRank(Channel channel) {
    return switch (extractQuality(channel)) {
      '4K' => 4,
      '1080p' => 3,
      '720p' => 2,
      '480p' => 1,
      _ => 0,
    };
  }

  /// Extracts the primary language / audio label found in title or group name.
  static String? extractLanguage(Channel channel) {
    final hay = '${channel.name} ${channel.groupName ?? ''}'.toLowerCase();
    for (final lang in knownLanguages) {
      final token = lang.toLowerCase();
      if (RegExp(r'\b' + RegExp.escape(token) + r'\b').hasMatch(hay)) {
        return lang;
      }
    }
    if (RegExp(r'\bhin\b').hasMatch(hay)) return 'Hindi';
    if (RegExp(r'\btel\b').hasMatch(hay)) return 'Telugu';
    if (RegExp(r'\btam\b').hasMatch(hay)) return 'Tamil';
    if (RegExp(r'\bmal\b').hasMatch(hay)) return 'Malayalam';
    if (RegExp(r'\bkan\b').hasMatch(hay)) return 'Kannada';
    if (RegExp(r'\beng\b').hasMatch(hay)) return 'English';
    return null;
  }

  /// Extracts all matching languages (supports multi-language titles like `"Hindi Telugu"`).
  static Set<String> extractLanguages(Channel channel) {
    final hay = '${channel.name} ${channel.groupName ?? ''}'.toLowerCase();
    final found = <String>{};
    for (final lang in knownLanguages) {
      final token = lang.toLowerCase();
      if (RegExp(r'\b' + RegExp.escape(token) + r'\b').hasMatch(hay)) {
        found.add(lang);
      }
    }
    if (found.isEmpty) {
      final fallback = extractLanguage(channel);
      if (fallback != null) found.add(fallback);
    }
    return found;
  }

  /// Extracts container / stream format (`MKV`, `MP4`, `HLS`, `TS`, `MPD`, `AVI`, `WEBM`).
  static String? extractFormat(Channel channel) {
    final path = (Uri.tryParse(channel.streamUrl)?.path ?? channel.streamUrl)
        .toLowerCase();
    final title = channel.name.toLowerCase();
    if (path.endsWith('.mkv') || title.endsWith('.mkv')) return 'MKV';
    if (path.endsWith('.mp4') || title.endsWith('.mp4')) return 'MP4';
    if (path.endsWith('.m3u8') || path.contains('/hls')) return 'HLS';
    if (path.endsWith('.mpd') ||
        path.contains('/dash') ||
        path.contains('/mpd/')) {
      return 'MPD';
    }
    if (path.endsWith('.ts') || path.endsWith('.m2ts')) return 'TS';
    if (path.endsWith('.avi') || title.endsWith('.avi')) return 'AVI';
    if (path.endsWith('.webm') || title.endsWith('.webm')) return 'WEBM';
    return null;
  }

  /// Returns true if [channel] matches every whitespace-separated token in [query]
  /// across `name`, `groupName`, `tvgId`, `streamUrl`, year, quality, and format.
  static bool matchesSearchQuery(Channel channel, String query) {
    final trimmed = query.trim().toLowerCase();
    if (trimmed.isEmpty) return true;
    final tokens = trimmed
        .split(_splitTokensRegex)
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return true;

    final haystack = [
      channel.name,
      channel.groupName ?? '',
      channel.tvgId ?? '',
      channel.streamUrl,
      extractYear(channel)?.toString() ?? '',
      extractQuality(channel) ?? '',
      extractFormat(channel) ?? '',
      ...extractLanguages(channel),
    ].join(' ').toLowerCase();

    return tokens.every(haystack.contains);
  }

  /// Returns true if [channel] satisfies every active criterion in [filters].
  static bool matchesFilters(Channel channel, ChannelSearchFilters filters) {
    if (filters.hideAdult && isAdultChannel(channel)) {
      return false;
    }
    if (filters.quality != null && extractQuality(channel) != filters.quality) {
      return false;
    }
    if (filters.language != null &&
        !extractLanguages(channel).contains(filters.language)) {
      return false;
    }
    if (filters.year != null && extractYear(channel) != filters.year) {
      return false;
    }
    if (filters.format != null && extractFormat(channel) != filters.format) {
      return false;
    }
    return true;
  }

  /// Computes available filter chip values present in [channels].
  static ChannelFilterOptions extractOptions(List<Channel> channels) {
    final qualities = <String>{};
    final languages = <String>{};
    final years = <int>{};
    final formats = <String>{};
    var hasAdult = false;

    for (final ch in channels) {
      if (isAdultChannel(ch)) hasAdult = true;
      final q = extractQuality(ch);
      if (q != null) qualities.add(q);
      languages.addAll(extractLanguages(ch));
      final y = extractYear(ch);
      if (y != null) years.add(y);
      final f = extractFormat(ch);
      if (f != null) formats.add(f);
    }

    final sortedQualities = qualities.toList()
      ..sort(
        (a, b) => qualityOrder.indexOf(a).compareTo(qualityOrder.indexOf(b)),
      );
    final sortedLanguages = languages.toList()..sort();
    final sortedYears = years.toList()..sort((a, b) => b.compareTo(a));
    final sortedFormats = formats.toList()..sort();

    return ChannelFilterOptions(
      qualities: sortedQualities,
      languages: sortedLanguages,
      years: sortedYears,
      formats: sortedFormats,
      hasAdultItems: hasAdult,
    );
  }
}
