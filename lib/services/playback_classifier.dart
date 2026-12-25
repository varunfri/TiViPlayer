import '../models/channel.dart';
import '../models/playlist.dart';

/// Pure playback classification and timestamp formatting helpers
/// shared across state management and player UI components.
class PlaybackClassifier {
  /// Formats [d] as `MM:SS` or `HH:MM:SS` when hours are present in [d] or [referenceDuration].
  static String formatDuration(Duration d, {Duration? referenceDuration}) {
    if (d.isNegative) return '00:00';
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60);
    final seconds = d.inSeconds.remainder(60);
    final showHours =
        hours > 0 ||
        (referenceDuration != null && referenceDuration.inHours > 0);
    if (showHours) {
      return '${hours.toString().padLeft(2, '0')}:'
          '${minutes.toString().padLeft(2, '0')}:'
          '${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  /// Determines whether the current stream should be treated as VOD rather than Live TV.
  static bool isVodStream({
    required bool? manifestIsVod,
    required Duration playbackDuration,
    required Channel? channel,
    required Playlist? playlist,
  }) {
    if (manifestIsVod != null) return manifestIsVod;

    if (channel != null) {
      if (channel.isVod) return true;
      final url = channel.streamUrl.toLowerCase();
      final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
      final isDirectVodFile =
          path.contains('/movie/') ||
          path.contains('/series/') ||
          path.contains('/vod/') ||
          path.endsWith('.mp4') ||
          path.endsWith('.mkv') ||
          path.endsWith('.avi') ||
          path.endsWith('.mov') ||
          path.endsWith('.m4v') ||
          path.endsWith('.webm');
      if (isDirectVodFile) return true;

      // Xtream Live TV streams (/live/ or .ts) in categories like "Movies"
      // must remain Live TV and not be reclassified as VOD by group name or duration.
      final isExplicitLiveUrl = path.contains('/live/') || path.endsWith('.ts');
      if (channel.isLive && isExplicitLiveUrl) {
        return false;
      }

      final grp = (channel.groupName ?? '').toLowerCase();
      final name = channel.name.toLowerCase();
      if (grp.contains('vod') ||
          grp.contains('movie') ||
          grp.contains('series') ||
          grp.contains('cinema') ||
          grp.contains('films')) {
        return true;
      }
      if (name.contains('vod')) {
        return true;
      }
    }

    // Live HLS sliding windows often report 10s-300s durations while buffering;
    // only treat an unprobed stream as VOD by duration alone if >= 10 minutes.
    if (playbackDuration >= const Duration(minutes: 10)) return true;

    if (playlist != null) {
      final plName = playlist.name.toLowerCase();
      final plUrl = playlist.url.toLowerCase();
      if (plName.contains('vod') || plUrl.contains('vod')) {
        return true;
      }
    }

    return false;
  }
}
