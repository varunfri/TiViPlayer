/// Persistent playback history entry stored in SQLite (`media_history`).
/// Works uniformly across Android, Android TV, macOS, Windows, Linux, and iOS.
class MediaHistoryEntry {
  final String streamUrl;
  final int? channelId;
  final int? playlistId;
  final int? groupId;
  final String channelName;
  final String? channelLogo;
  final String? groupName;
  final bool isVod;
  final int positionMs;
  final int durationMs;
  final int playCount;
  final DateTime lastPlayedAt;
  final DateTime updatedAt;

  const MediaHistoryEntry({
    required this.streamUrl,
    this.channelId,
    this.playlistId,
    this.groupId,
    required this.channelName,
    this.channelLogo,
    this.groupName,
    required this.isVod,
    this.positionMs = 0,
    this.durationMs = 0,
    this.playCount = 1,
    required this.lastPlayedAt,
    required this.updatedAt,
  });

  /// Resume position if meaningful (ignores first 3s and final 10s).
  Duration? get resumePosition {
    if (!isVod || positionMs <= 3000) return null;
    if (durationMs > 15000 && positionMs >= durationMs - 10000) return null;
    return Duration(milliseconds: positionMs);
  }

  /// Fractional playback progress for VOD entries (`0.0` .. `1.0`).
  double get progress {
    if (!isVod || durationMs <= 0 || positionMs <= 0) return 0.0;
    return (positionMs / durationMs).clamp(0.0, 1.0);
  }

  String get formattedPosition => _formatMs(positionMs);
  String get formattedDuration => _formatMs(durationMs);

  static String _formatMs(int ms) {
    if (ms <= 0) return '0:00';
    final totalSeconds = ms ~/ 1000;
    final h = totalSeconds ~/ 3600;
    final m = (totalSeconds % 3600) ~/ 60;
    final s = totalSeconds % 60;
    final mm = m.toString().padLeft(h > 0 ? 2 : 1, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  Map<String, dynamic> toMap() {
    return {
      'stream_url': streamUrl,
      'channel_id': channelId,
      'playlist_id': playlistId,
      'group_id': groupId,
      'channel_name': channelName,
      'channel_logo': channelLogo,
      'group_name': groupName,
      'is_vod': isVod ? 1 : 0,
      'position_ms': positionMs,
      'duration_ms': durationMs,
      'play_count': playCount,
      'last_played_at': lastPlayedAt.millisecondsSinceEpoch,
      'updated_at': updatedAt.millisecondsSinceEpoch,
    };
  }

  factory MediaHistoryEntry.fromMap(Map<String, dynamic> map) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    return MediaHistoryEntry(
      streamUrl: (map['stream_url'] as String?) ?? '',
      channelId: map['channel_id'] as int?,
      playlistId: map['playlist_id'] as int?,
      groupId: map['group_id'] as int?,
      channelName: (map['channel_name'] as String?) ?? 'Unknown',
      channelLogo: map['channel_logo'] as String?,
      groupName: map['group_name'] as String?,
      isVod: (map['is_vod'] as int? ?? 0) == 1,
      positionMs: map['position_ms'] as int? ?? 0,
      durationMs: map['duration_ms'] as int? ?? 0,
      playCount: map['play_count'] as int? ?? 1,
      lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(
        map['last_played_at'] as int? ?? nowMs,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        map['updated_at'] as int? ?? nowMs,
      ),
    );
  }
}
