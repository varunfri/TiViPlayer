/// Parsed metadata extracted from a media/channel title string.
class ParsedMediaTitle {
  final String displayTitle;
  final String? year;
  final String? quality;
  final String? codec;
  final String? audio;

  const ParsedMediaTitle({
    required this.displayTitle,
    this.year,
    this.quality,
    this.codec,
    this.audio,
  });

  List<String> get badges => [?year, ?quality, ?codec, ?audio];
}

/// Cleans noisy release filenames and special characters from channel/VOD titles
/// while preserving readable names and extracting structured metadata badges.
class MediaTitleFormatter {
  static final RegExp _extRegex = RegExp(
    r'\.(mkv|mp4|avi|mov|webm|ts|m3u8|mpd|flv|wmv)$',
    caseSensitive: false,
  );

  // Leading index tags like "#3 " or "[HD] "
  static final RegExp _bracketNoiseRegex = RegExp(r'[\[\]{}]+');
  static final RegExp _separatorRegex = RegExp(r'[._|~^]+');
  static final RegExp _trailingDashRegex = RegExp(r'[\s\-–—]+$');
  static final RegExp _multiSpaceRegex = RegExp(r'\s{2,}');

  static final RegExp _qualityRegex = RegExp(
    r'\b(2160p|4K|1080p|720p|480p|HDRip|WEB-?DL|WEBRip|BluRay|HQ)\b',
    caseSensitive: false,
  );
  static final RegExp _codecRegex = RegExp(
    r'\b(AV1|HEVC|H\.?265|x265|H\.?264|x264|10bit|p010)\b',
    caseSensitive: false,
  );
  static final RegExp _audioRegex = RegExp(
    r'\b(DDP[\s.]?5[\s.]?1|E-?AC-?3|AC-?3|DTS(?:-HD)?|AAC|5\.1(?:ch)?|7\.1(?:ch)?)\b',
    caseSensitive: false,
  );
  static final RegExp _yearRegex = RegExp(r'\b(19\d{2}|20\d{2})\b');

  /// Removes file extensions and replaces special separator characters (`.`, `_`,
  /// brackets, trailing `-`) with clean single spaces.
  static String cleanTitle(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return raw;

    s = s.replaceAll(_extRegex, '');
    s = s.replaceAll(_bracketNoiseRegex, ' ');
    // Keep decimal dots inside 5.1 / 7.1, replace other dots/underscores with spaces
    s = s.replaceAllMapped(RegExp(r'(\d)\.(\d)'), (m) => '${m[1]}·${m[2]}');
    s = s.replaceAll(_separatorRegex, ' ');
    s = s.replaceAll('·', '.');
    s = s.replaceAll(_trailingDashRegex, '');
    s = s.replaceAll(_multiSpaceRegex, ' ').trim();
    return s.isEmpty ? raw.trim() : s;
  }

  /// Cleans the title and extracts release metadata (year, quality, codec, audio)
  /// when present—stripping trailing technical release tags from [displayTitle]
  /// for VOD filenames while leaving normal Live TV channel names intact.
  static ParsedMediaTitle parse(String raw) {
    final cleaned = cleanTitle(raw);

    final qualityMatch = _qualityRegex.firstMatch(cleaned);
    final codecMatch = _codecRegex.firstMatch(cleaned);
    final audioMatch = _audioRegex.firstMatch(cleaned);
    final yearMatch = _yearRegex.firstMatch(cleaned);

    String display = cleaned;
    // Only trim technical suffix if the title looks like a release filename
    // (contains a resolution/codec/source tag).
    if (qualityMatch != null || codecMatch != null) {
      final cutIndices = <int>[
        if (yearMatch != null) yearMatch.start,
        if (qualityMatch != null) qualityMatch.start,
        if (codecMatch != null) codecMatch.start,
        if (audioMatch != null) audioMatch.start,
      ]..sort();

      final firstTagIdx = cutIndices.firstWhere(
        (idx) => idx > 2,
        orElse: () => -1,
      );
      if (firstTagIdx > 2) {
        final candidate = cleaned
            .substring(0, firstTagIdx)
            .replaceAll(RegExp(r'[\s\-–—(]+$'), '')
            .trim();
        if (candidate.isNotEmpty) {
          display = candidate;
        }
      }
    }

    return ParsedMediaTitle(
      displayTitle: display,
      year: yearMatch?.group(1),
      quality: qualityMatch?.group(1)?.toUpperCase(),
      codec: codecMatch?.group(1)?.toUpperCase(),
      audio: audioMatch?.group(1)?.toUpperCase(),
    );
  }
}
