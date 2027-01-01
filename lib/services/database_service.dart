import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';
import 'app_platform.dart';
import '../models/playlist.dart';
import '../models/channel_group.dart';
import '../models/channel.dart';
import '../models/epg_program.dart';
import '../models/media_history_entry.dart';
import '../models/recording_item.dart';

class DatabaseService {
  static final DatabaseService instance = DatabaseService._init();
  static Database? _database;

  DatabaseService._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('tv_player.db');
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    String path;
    if (AppPlatform.isWeb) {
      databaseFactory = databaseFactoryFfiWebNoWebWorker;
      path = filePath;
    } else {
      try {
        databaseFactory;
      } catch (_) {
        sqfliteFfiInit();
        databaseFactory = databaseFactoryFfi;
      }
      final dbPath = await getApplicationDocumentsDirectory();
      path = join(dbPath.path, filePath);
    }

    return await openDatabase(
      path,
      version: 3,
      onCreate: _createDB,
      onUpgrade: _upgradeDB,
      onOpen: (db) async {
        await _ensureColumnExists(db, 'channels', 'added_date', 'INTEGER');
      },
    );
  }

  Future<void> _ensureColumnExists(
    Database db,
    String table,
    String column,
    String columnDef,
  ) async {
    final cols = await db.rawQuery('PRAGMA table_info($table)');
    final exists = cols.any((row) => row['name'] == column);
    if (!exists) {
      await db.execute('ALTER TABLE $table ADD COLUMN $column $columnDef;');
    }
  }

  Future<void> _upgradeDB(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 3) {
      await _ensureColumnExists(db, 'channels', 'drm_type', 'TEXT');
      await _ensureColumnExists(db, 'channels', 'drm_license_url', 'TEXT');
      await _ensureColumnExists(db, 'channels', 'drm_headers', 'TEXT');
      await _ensureColumnExists(db, 'channels', 'is_live', 'INTEGER DEFAULT 1');
      await _ensureColumnExists(
        db,
        'channels',
        'duration_seconds',
        'INTEGER DEFAULT -1',
      );
      await _ensureColumnExists(
        db,
        'playlists',
        'last_epg_sync',
        'INTEGER DEFAULT 0',
      );
      await _ensureColumnExists(db, 'channels', 'added_date', 'INTEGER');
      await _createAuxiliaryTables(db);
    }
  }

  Future<void> _createAuxiliaryTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS playback_positions (
        stream_url TEXT PRIMARY KEY,
        position_ms INTEGER NOT NULL,
        duration_ms INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS media_history (
        stream_url TEXT PRIMARY KEY,
        channel_id INTEGER,
        playlist_id INTEGER,
        group_id INTEGER,
        channel_name TEXT NOT NULL,
        channel_logo TEXT,
        group_name TEXT,
        is_vod INTEGER NOT NULL DEFAULT 0,
        position_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        play_count INTEGER NOT NULL DEFAULT 1,
        last_played_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_media_history_last_played ON media_history(last_played_at DESC);',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS recordings (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        channel_id INTEGER NOT NULL,
        channel_name TEXT NOT NULL,
        channel_logo TEXT,
        stream_url TEXT NOT NULL,
        program_title TEXT NOT NULL,
        program_description TEXT,
        start_time INTEGER NOT NULL,
        end_time INTEGER NOT NULL,
        pre_roll_minutes INTEGER DEFAULT 2,
        post_roll_minutes INTEGER DEFAULT 5,
        file_path TEXT NOT NULL,
        status TEXT NOT NULL,
        bytes_recorded INTEGER DEFAULT 0,
        created_at INTEGER NOT NULL,
        FOREIGN KEY (channel_id) REFERENCES channels (id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_recordings_status ON recordings(status, start_time);',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  Future<void> _createDB(Database db, int version) async {
    // 1. Playlists Table
    await db.execute('''
      CREATE TABLE playlists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        type TEXT NOT NULL,
        url TEXT NOT NULL,
        username TEXT,
        password TEXT,
        epg_url TEXT,
        last_updated INTEGER NOT NULL,
        last_epg_sync INTEGER DEFAULT 0
      )
    ''');

    // 2. Channel Groups
    await db.execute('''
      CREATE TABLE channel_groups (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        playlist_id INTEGER NOT NULL,
        name TEXT NOT NULL,
        sort_order INTEGER DEFAULT 0,
        is_hidden INTEGER DEFAULT 0,
        FOREIGN KEY (playlist_id) REFERENCES playlists (id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_groups_playlist ON channel_groups(playlist_id, sort_order);',
    );

    // 3. Channels Table
    await db.execute('''
      CREATE TABLE channels (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        playlist_id INTEGER NOT NULL,
        group_id INTEGER NOT NULL,
        channel_number INTEGER DEFAULT 1,
        name TEXT NOT NULL,
        stream_url TEXT NOT NULL,
        logo_url TEXT,
        tvg_id TEXT,
        is_favorite INTEGER DEFAULT 0,
        is_hidden INTEGER DEFAULT 0,
        catchup_days INTEGER DEFAULT 0,
        sort_order INTEGER DEFAULT 0,
        drm_type TEXT,
        drm_license_url TEXT,
        drm_headers TEXT,
        is_live INTEGER DEFAULT 1,
        duration_seconds INTEGER DEFAULT -1,
        added_date INTEGER,
        FOREIGN KEY (playlist_id) REFERENCES playlists (id) ON DELETE CASCADE,
        FOREIGN KEY (group_id) REFERENCES channel_groups (id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_channels_group ON channels(group_id, is_hidden, sort_order);',
    );
    await db.execute('CREATE INDEX idx_channels_tvg_id ON channels(tvg_id);');

    // 4. EPG Programs Table
    await db.execute('''
      CREATE TABLE epg_programs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        channel_tvg_id TEXT NOT NULL,
        title TEXT NOT NULL,
        description TEXT,
        start_time INTEGER NOT NULL,
        end_time INTEGER NOT NULL,
        category TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_epg_timeline ON epg_programs(channel_tvg_id, start_time, end_time);',
    );

    // 5. Auxiliary Tables (Playback Positions, DVR Recordings, App Settings)
    await _createAuxiliaryTables(db);
  }

  // --- PLAYLIST OPERATIONS ---
  Future<List<Playlist>> getPlaylists() async {
    final db = await database;
    final result = await db.rawQuery('''
      SELECT p.*, COUNT(c.id) as channel_count
      FROM playlists p
      LEFT JOIN channels c ON c.playlist_id = p.id
      GROUP BY p.id
      ORDER BY p.id ASC
    ''');
    return result.map((m) => Playlist.fromMap(m)).toList();
  }

  Future<int> insertPlaylist(Playlist playlist) async {
    final db = await database;
    return await db.insert('playlists', playlist.toMap());
  }

  Future<void> deletePlaylist(int id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('channels', where: 'playlist_id = ?', whereArgs: [id]);
      await txn.delete(
        'channel_groups',
        where: 'playlist_id = ?',
        whereArgs: [id],
      );
      await txn.delete('playlists', where: 'id = ?', whereArgs: [id]);
      await txn.delete(
        'app_settings',
        where: 'key LIKE ?',
        whereArgs: ['playlist_${id}_%'],
      );

      // Only remove EPG entries no longer referenced by any remaining playlist's channels.
      final remaining = await txn.rawQuery(
        'SELECT COUNT(*) as count FROM playlists',
      );
      final remainingCount = (remaining.first['count'] as int?) ?? 0;
      if (remainingCount == 0) {
        await txn.delete('epg_programs');
      } else {
        await txn.rawDelete('''
          DELETE FROM epg_programs
          WHERE channel_tvg_id NOT IN (
            SELECT DISTINCT tvg_id FROM channels
            WHERE tvg_id IS NOT NULL AND tvg_id != ''
          )
          AND LOWER(channel_tvg_id) NOT IN (
            SELECT DISTINCT LOWER(tvg_id) FROM channels
            WHERE tvg_id IS NOT NULL AND tvg_id != ''
          )
          AND LOWER(channel_tvg_id) NOT IN (
            SELECT DISTINCT LOWER(name) FROM channels
          )
        ''');
      }
    });
    final lastPid = await getSetting('last_playlist_id');
    if (lastPid == id.toString()) {
      await deleteSetting('last_playlist_id');
      await deleteSetting('last_playlist_name');
      await deleteSetting('last_playlist_url');
    }
  }

  Future<void> renamePlaylist(int id, String newName) async {
    final db = await database;
    await db.update(
      'playlists',
      {'name': newName, 'last_updated': DateTime.now().millisecondsSinceEpoch},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> updatePlaylistEpgUrl(int id, String? epgUrl) async {
    final db = await database;
    await db.update(
      'playlists',
      {
        'epg_url': epgUrl,
        'last_updated': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> updatePlaylistEpgSyncTime(int id, int timestamp) async {
    final db = await database;
    await db.update(
      'playlists',
      {'last_epg_sync': timestamp},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<int> getFutureEpgProgramCountForPlaylist(int playlistId) async {
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final result = await db.rawQuery(
      '''
      SELECT COUNT(p.id) as count
      FROM epg_programs p
      WHERE p.end_time >= ?
        AND (
          p.channel_tvg_id IN (
            SELECT DISTINCT tvg_id FROM channels WHERE playlist_id = ? AND tvg_id IS NOT NULL AND tvg_id != ''
          )
          OR LOWER(p.channel_tvg_id) IN (
            SELECT DISTINCT LOWER(name) FROM channels WHERE playlist_id = ?
          )
        )
    ''',
      [now, playlistId, playlistId],
    );

    if (result.isNotEmpty && result.first['count'] != null) {
      return (result.first['count'] as int?) ?? 0;
    }
    return 0;
  }

  Future<int> getChannelCount(int playlistId) async {
    final db = await database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM channels WHERE playlist_id = ?',
      [playlistId],
    );
    if (result.isNotEmpty && result.first['count'] != null) {
      return (result.first['count'] as int?) ?? 0;
    }
    return 0;
  }

  // --- CHANNEL GROUP OPERATIONS ---
  static const String _seriesSqlCondition =
      "(LOWER(COALESCE(g.name, '')) LIKE '%series%' "
      "OR LOWER(COALESCE(g.name, '')) LIKE '%tv show%' "
      "OR LOWER(COALESCE(g.name, '')) LIKE '%season%' "
      "OR LOWER(c.stream_url) LIKE '%/series/%' "
      "OR LOWER(c.name) LIKE '%season %' "
      "OR LOWER(c.name) LIKE '%episode %')";

  String _contentFilterSql(String? contentFilter) {
    switch (contentFilter) {
      case 'live':
        return ' AND c.is_live = 1';
      case 'movies':
        return ' AND c.is_live = 0 AND NOT $_seriesSqlCondition';
      case 'series':
        return ' AND c.is_live = 0 AND $_seriesSqlCondition';
      default:
        return '';
    }
  }

  Future<List<ChannelGroup>> getGroups(
    int playlistId, {
    String? contentFilter,
  }) async {
    final db = await database;
    final filterSql = _contentFilterSql(contentFilter);
    final joinType = (contentFilter != null && contentFilter != 'all')
        ? 'INNER JOIN'
        : 'LEFT JOIN';
    final result = await db.rawQuery(
      '''
      SELECT g.*, COUNT(c.id) as channel_count
      FROM channel_groups g
      $joinType channels c ON c.group_id = g.id AND c.is_hidden = 0$filterSql
      WHERE g.playlist_id = ? AND g.is_hidden = 0
      GROUP BY g.id
      ORDER BY g.sort_order ASC, g.name ASC
    ''',
      [playlistId],
    );

    return result
        .map(
          (m) => ChannelGroup.fromMap(
            m,
            channelCount: (m['channel_count'] as int?) ?? 0,
          ),
        )
        .toList();
  }

  // --- CHANNEL OPERATIONS ---
  Future<List<Channel>> getChannels({
    required int playlistId,
    int? groupId,
    bool favoritesOnly = false,
    String? searchQuery,
    String? contentFilter,
  }) async {
    final db = await database;
    String whereClause = 'c.playlist_id = ? AND c.is_hidden = 0';
    List<dynamic> whereArgs = [playlistId];

    if (favoritesOnly) {
      whereClause += ' AND c.is_favorite = 1';
    } else if (groupId != null) {
      whereClause += ' AND c.group_id = ?';
      whereArgs.add(groupId);
    }

    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      final tokens = searchQuery
          .trim()
          .toLowerCase()
          .split(RegExp(r'\s+'))
          .where((t) => t.isNotEmpty);
      for (final token in tokens) {
        whereClause +=
            " AND (LOWER(c.name) LIKE ? OR LOWER(COALESCE(g.name, '')) LIKE ? OR LOWER(COALESCE(c.tvg_id, '')) LIKE ? OR LOWER(c.stream_url) LIKE ?)";
        final pattern = '%$token%';
        whereArgs.addAll([pattern, pattern, pattern, pattern]);
      }
    }

    final result = await db.rawQuery('''
      SELECT c.*, g.name as group_name
      FROM channels c
      LEFT JOIN channel_groups g ON g.id = c.group_id
      WHERE $whereClause${_contentFilterSql(contentFilter)}
      ORDER BY c.sort_order ASC, c.channel_number ASC, c.name ASC
    ''', whereArgs);

    return result.map((m) => Channel.fromMap(m)).toList();
  }

  Future<void> toggleFavorite(int channelId, bool isFavorite) async {
    final db = await database;
    await db.update(
      'channels',
      {'is_favorite': isFavorite ? 1 : 0},
      where: 'id = ?',
      whereArgs: [channelId],
    );
  }

  // --- EPG OPERATIONS ---
  Future<EpgProgram?> getCurrentProgram(String tvgId) async {
    if (tvgId.isEmpty) return null;
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final lower = tvgId.toLowerCase();

    final result = await db.query(
      'epg_programs',
      where:
          '(channel_tvg_id = ? OR LOWER(channel_tvg_id) = ?) AND start_time <= ? AND end_time >= ?',
      whereArgs: [tvgId, lower, now, now],
      limit: 1,
    );

    if (result.isNotEmpty) {
      return EpgProgram.fromMap(result.first);
    }
    return null;
  }

  Future<Map<String, EpgProgram>> getLivePrograms() async {
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final result = await db.query(
      'epg_programs',
      where: 'start_time <= ? AND end_time >= ?',
      whereArgs: [now, now],
    );

    final Map<String, EpgProgram> map = {};
    for (final row in result) {
      final prog = EpgProgram.fromMap(row);
      final key = prog.channelTvgId.trim().toLowerCase();
      if (key.isNotEmpty) {
        map[key] = prog;
      }
    }
    return map;
  }

  Future<List<EpgProgram>> getUpcomingPrograms(
    String tvgId, {
    int limit = 5,
  }) async {
    if (tvgId.isEmpty) return [];
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final lower = tvgId.toLowerCase();

    final result = await db.query(
      'epg_programs',
      where:
          '(channel_tvg_id = ? OR LOWER(channel_tvg_id) = ?) AND end_time >= ?',
      whereArgs: [tvgId, lower, now],
      orderBy: 'start_time ASC',
      limit: limit,
    );

    return result.map((m) => EpgProgram.fromMap(m)).toList();
  }

  Future<int> getEpgProgramsCount() async {
    final db = await database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM epg_programs',
    );
    if (result.isNotEmpty && result.first['count'] != null) {
      return (result.first['count'] as int?) ?? 0;
    }
    return 0;
  }

  Future<void> saveEpgPrograms(
    List<EpgProgram> epgList, {
    bool clearExisting = false,
  }) async {
    if (epgList.isEmpty) return;
    final db = await database;
    await db.transaction((txn) async {
      if (clearExisting) {
        await txn.delete('epg_programs');
      } else {
        // Clean expired programs older than 24 hours
        final cutoff = DateTime.now()
            .subtract(const Duration(hours: 24))
            .millisecondsSinceEpoch;
        await txn.delete(
          'epg_programs',
          where: 'end_time < ?',
          whereArgs: [cutoff],
        );
      }

      const chunkSize = 500;
      for (var i = 0; i < epgList.length; i += chunkSize) {
        final end = (i + chunkSize < epgList.length)
            ? i + chunkSize
            : epgList.length;
        final chunk = epgList.sublist(i, end);
        final batch = txn.batch();
        for (final prog in chunk) {
          batch.insert('epg_programs', prog.toMap());
        }
        await batch.commit(noResult: true);
      }
    });
  }

  // --- BATCH INSERTS ---
  Future<void> saveParsedPlaylistData({
    required int playlistId,
    required Map<String, List<Channel>> groupedChannels,
    List<EpgProgram>? epgList,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      int groupOrder = 0;
      int globalChannelNum = 1;

      for (final entry in groupedChannels.entries) {
        final groupName = entry.key;
        final channels = entry.value;

        // Insert group
        final groupId = await txn.insert('channel_groups', {
          'playlist_id': playlistId,
          'name': groupName,
          'sort_order': groupOrder++,
          'is_hidden': 0,
        });

        // Insert channels in batch (preserving DRM and Live/VOD metadata)
        final batch = txn.batch();
        for (final ch in channels) {
          batch.insert('channels', {
            'playlist_id': playlistId,
            'group_id': groupId,
            'channel_number': globalChannelNum++,
            'name': ch.name,
            'stream_url': ch.streamUrl,
            'logo_url': ch.logoUrl,
            'tvg_id': ch.tvgId,
            'is_favorite': 0,
            'is_hidden': 0,
            'catchup_days': ch.catchupDays,
            'sort_order': ch.sortOrder,
            'drm_type': ch.drmType,
            'drm_license_url': ch.drmLicenseUrl,
            'drm_headers': ch.drmHeaders,
            'is_live': ch.isLive ? 1 : 0,
            'duration_seconds': ch.durationSeconds ?? -1,
            'added_date': ch.addedDate?.millisecondsSinceEpoch,
          });
        }
        await batch.commit(noResult: true);
      }

      // Insert EPG programs
      if (epgList != null && epgList.isNotEmpty) {
        final epgBatch = txn.batch();
        for (final prog in epgList) {
          epgBatch.insert('epg_programs', prog.toMap());
        }
        await epgBatch.commit(noResult: true);
      }
    });
  }

  /// Atomically replaces groups and channels for an existing playlist while
  /// preserving favorite flags matched by stream URL.
  Future<int> replacePlaylistChannels({
    required int playlistId,
    required Map<String, List<Channel>> groupedChannels,
  }) async {
    final db = await database;
    int totalInserted = 0;
    await db.transaction((txn) async {
      final favRows = await txn.query(
        'channels',
        columns: ['stream_url'],
        where: 'playlist_id = ? AND is_favorite = 1',
        whereArgs: [playlistId],
      );
      final favoriteUrls = favRows
          .map((r) => r['stream_url'] as String?)
          .whereType<String>()
          .toSet();

      await txn.delete(
        'channels',
        where: 'playlist_id = ?',
        whereArgs: [playlistId],
      );
      await txn.delete(
        'channel_groups',
        where: 'playlist_id = ?',
        whereArgs: [playlistId],
      );

      int groupOrder = 0;
      int globalChannelNum = 1;

      for (final entry in groupedChannels.entries) {
        final groupId = await txn.insert('channel_groups', {
          'playlist_id': playlistId,
          'name': entry.key,
          'sort_order': groupOrder++,
          'is_hidden': 0,
        });

        final batch = txn.batch();
        for (final ch in entry.value) {
          final isFav = favoriteUrls.contains(ch.streamUrl) ? 1 : 0;
          batch.insert('channels', {
            'playlist_id': playlistId,
            'group_id': groupId,
            'channel_number': globalChannelNum++,
            'name': ch.name,
            'stream_url': ch.streamUrl,
            'logo_url': ch.logoUrl,
            'tvg_id': ch.tvgId,
            'is_favorite': isFav,
            'is_hidden': 0,
            'catchup_days': ch.catchupDays,
            'sort_order': ch.sortOrder,
            'drm_type': ch.drmType,
            'drm_license_url': ch.drmLicenseUrl,
            'drm_headers': ch.drmHeaders,
            'is_live': ch.isLive ? 1 : 0,
            'duration_seconds': ch.durationSeconds ?? -1,
            'added_date': ch.addedDate?.millisecondsSinceEpoch,
          });
          totalInserted++;
        }
        await batch.commit(noResult: true);
      }
    });
    return totalInserted;
  }

  // --- RECORDINGS OPERATIONS ---
  Future<int> insertRecording(RecordingItem item) async {
    final db = await database;
    return await db.insert('recordings', item.toMap());
  }

  Future<void> updateRecordingStatus(int id, String status) async {
    final db = await database;
    await db.update(
      'recordings',
      {'status': status},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> updateRecordingProgress(int id, int bytesRecorded) async {
    final db = await database;
    await db.update(
      'recordings',
      {'bytes_recorded': bytesRecorded},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> updateRecordingFileAndStatus(
    int id,
    String filePath,
    String status,
    int bytesRecorded,
  ) async {
    final db = await database;
    await db.update(
      'recordings',
      {
        'file_path': filePath,
        'status': status,
        'bytes_recorded': bytesRecorded,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<List<RecordingItem>> getAllRecordings() async {
    final db = await database;
    final result = await db.query('recordings', orderBy: 'start_time DESC');
    return result.map((m) => RecordingItem.fromMap(m)).toList();
  }

  Future<List<RecordingItem>> getActiveOrScheduledRecordings() async {
    final db = await database;
    final result = await db.query(
      'recordings',
      where: "status IN ('scheduled', 'recording')",
      orderBy: 'start_time ASC',
    );
    return result.map((m) => RecordingItem.fromMap(m)).toList();
  }

  Future<RecordingItem?> getRecordingById(int id) async {
    final db = await database;
    final result = await db.query(
      'recordings',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (result.isNotEmpty) {
      return RecordingItem.fromMap(result.first);
    }
    return null;
  }

  Future<void> deleteRecording(int id) async {
    final db = await database;
    await db.delete('recordings', where: 'id = ?', whereArgs: [id]);
  }

  // --- APP SETTINGS & RESUME STATE OPERATIONS ---
  Future<void> saveSetting(String key, String value) async {
    final db = await database;
    await db.insert('app_settings', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> savePlaybackPosition(
    String streamUrl,
    int positionMs,
    int durationMs,
  ) async {
    final db = await database;
    await db.insert('playback_positions', {
      'stream_url': streamUrl,
      'position_ms': positionMs,
      'duration_ms': durationMs,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Duration?> getPlaybackPosition(String streamUrl) async {
    final db = await database;
    final rows = await db.query(
      'playback_positions',
      columns: ['position_ms', 'duration_ms'],
      where: 'stream_url = ?',
      whereArgs: [streamUrl],
      limit: 1,
    );
    int posMs = 0;
    int durMs = 0;
    if (rows.isNotEmpty) {
      posMs = rows.first['position_ms'] as int? ?? 0;
      durMs = rows.first['duration_ms'] as int? ?? 0;
    } else {
      final historyRows = await db.query(
        'media_history',
        columns: ['position_ms', 'duration_ms'],
        where: 'stream_url = ?',
        whereArgs: [streamUrl],
        limit: 1,
      );
      if (historyRows.isEmpty) return null;
      posMs = historyRows.first['position_ms'] as int? ?? 0;
      durMs = historyRows.first['duration_ms'] as int? ?? 0;
    }
    if (posMs <= 3000) return null;
    if (durMs > 15000 && posMs >= durMs - 10000) return null;
    return Duration(milliseconds: posMs);
  }

  Future<void> clearPlaybackPosition(String streamUrl) async {
    final db = await database;
    await db.delete(
      'playback_positions',
      where: 'stream_url = ?',
      whereArgs: [streamUrl],
    );
  }

  /// Inserts or updates a playback history entry. When [incrementPlayCount] is
  /// true (explicit stream start), `play_count` is incremented and `last_played_at`
  /// is refreshed; existing VOD resume timestamps are preserved unless provided.
  Future<void> upsertMediaHistory({
    required String streamUrl,
    int? channelId,
    int? playlistId,
    int? groupId,
    required String channelName,
    String? channelLogo,
    String? groupName,
    required bool isVod,
    int? positionMs,
    int? durationMs,
    bool incrementPlayCount = true,
  }) async {
    if (streamUrl.isEmpty) return;
    final db = await database;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final existing = await db.query(
      'media_history',
      where: 'stream_url = ?',
      whereArgs: [streamUrl],
      limit: 1,
    );
    final prev = existing.isNotEmpty ? existing.first : null;
    final nextPlayCount = incrementPlayCount
        ? ((prev?['play_count'] as int? ?? 0) + 1)
        : (prev?['play_count'] as int? ?? 1);
    final nextPositionMs = positionMs ?? (prev?['position_ms'] as int? ?? 0);
    final nextDurationMs = durationMs ?? (prev?['duration_ms'] as int? ?? 0);
    final nextLastPlayedAt = incrementPlayCount
        ? nowMs
        : (prev?['last_played_at'] as int? ?? nowMs);

    await db.insert('media_history', {
      'stream_url': streamUrl,
      'channel_id': channelId ?? prev?['channel_id'],
      'playlist_id': playlistId ?? prev?['playlist_id'],
      'group_id': groupId ?? prev?['group_id'],
      'channel_name': channelName,
      'channel_logo': channelLogo ?? prev?['channel_logo'],
      'group_name': groupName ?? prev?['group_name'],
      'is_vod': isVod ? 1 : 0,
      'position_ms': nextPositionMs,
      'duration_ms': nextDurationMs,
      'play_count': nextPlayCount,
      'last_played_at': nextLastPlayedAt,
      'updated_at': nowMs,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> updateMediaHistoryPosition(
    String streamUrl,
    int positionMs,
    int durationMs,
  ) async {
    if (streamUrl.isEmpty) return;
    final db = await database;
    await db.update(
      'media_history',
      {
        'position_ms': positionMs,
        'duration_ms': durationMs,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'stream_url = ?',
      whereArgs: [streamUrl],
    );
  }

  Future<List<MediaHistoryEntry>> getMediaHistory({
    int limit = 50,
    bool? isVod,
  }) async {
    final db = await database;
    final rows = await db.query(
      'media_history',
      where: isVod == null ? null : 'is_vod = ?',
      whereArgs: isVod == null ? null : [isVod ? 1 : 0],
      orderBy: 'last_played_at DESC',
      limit: limit,
    );
    return rows.map(MediaHistoryEntry.fromMap).toList();
  }

  Future<MediaHistoryEntry?> getMediaHistoryEntry(String streamUrl) async {
    final db = await database;
    final rows = await db.query(
      'media_history',
      where: 'stream_url = ?',
      whereArgs: [streamUrl],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return MediaHistoryEntry.fromMap(rows.first);
  }

  Future<void> deleteMediaHistoryEntry(String streamUrl) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'media_history',
        where: 'stream_url = ?',
        whereArgs: [streamUrl],
      );
      await txn.delete(
        'playback_positions',
        where: 'stream_url = ?',
        whereArgs: [streamUrl],
      );
    });
  }

  /// Clears stored playback history, VOD resume positions, and last-played stream keys.
  Future<void> clearMediaHistory() async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('media_history');
      await txn.delete('playback_positions');
      await txn.delete(
        'app_settings',
        where:
            "key LIKE 'last_channel_%' OR key LIKE '%_last_channel_%' OR key LIKE 'last_group_%' OR key LIKE '%_last_group_%' OR key LIKE 'last_playlist_%'",
      );
    });
  }

  Future<void> saveSettings(Map<String, String> entries) async {
    if (entries.isEmpty) return;
    final db = await database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final entry in entries.entries) {
        batch.insert('app_settings', {
          'key': entry.key,
          'value': entry.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<String?> getSetting(String key) async {
    final db = await database;
    final result = await db.query(
      'app_settings',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (result.isNotEmpty) {
      return result.first['value'] as String?;
    }
    return null;
  }

  Future<Map<String, String>> getAllSettings() async {
    final db = await database;
    final result = await db.query('app_settings');
    final map = <String, String>{};
    for (final row in result) {
      final k = row['key'] as String?;
      final v = row['value'] as String?;
      if (k != null && v != null) {
        map[k] = v;
      }
    }
    return map;
  }

  Future<void> deleteSetting(String key) async {
    final db = await database;
    await db.delete('app_settings', where: 'key = ?', whereArgs: [key]);
  }

  Future<void> deleteSettingsWithPrefix(String prefix) async {
    final db = await database;
    await db.delete(
      'app_settings',
      where: 'key LIKE ?',
      whereArgs: ['$prefix%'],
    );
  }
}
