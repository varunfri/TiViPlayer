import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'logo_cache_stub.dart' if (dart.library.io) 'logo_cache_io.dart' as disk;

/// Persistent + in-memory cache for channel and playlist logos.
///
/// Deduplicates concurrent requests for the same URL and caches fetched image
/// bytes on disk so scrolling or switching tabs never re-fetches logos.
class LogoCacheService {
  LogoCacheService._();

  static const int _maxMemoryEntries = 250;
  static final Map<String, Uint8List> _memoryCache = <String, Uint8List>{};
  static final Set<String> _failedUrls = <String>{};
  static final Map<String, Future<Uint8List?>> _inFlight =
      <String, Future<Uint8List?>>{};

  static Uint8List? getCachedMemoryBytes(String url) => _memoryCache[url];

  static String _cacheKey(String url) {
    // Stable FNV-1a 64-bit hash + length for collision-resistant filenames.
    int hash = 0xcbf29ce484222325;
    for (final byte in utf8.encode(url)) {
      hash ^= byte;
      hash = (hash * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return '${hash.toRadixString(16)}_${url.length}';
  }

  static void _putInMemory(String url, Uint8List bytes) {
    if (_memoryCache.length >= _maxMemoryEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
    _memoryCache[url] = bytes;
  }

  static Future<Uint8List?> getLogoBytes(String url) {
    final mem = _memoryCache[url];
    if (mem != null) return Future.value(mem);
    if (_failedUrls.contains(url)) return Future.value(null);

    final existing = _inFlight[url];
    if (existing != null) return existing;

    final future = _fetchAndCache(url);
    _inFlight[url] = future;
    future.whenComplete(() => _inFlight.remove(url));
    return future;
  }

  static Future<Uint8List?> _fetchAndCache(String url) async {
    final key = _cacheKey(url);
    final fromDisk = await disk.readCachedLogo(key);
    if (fromDisk != null && fromDisk.isNotEmpty) {
      _putInMemory(url, fromDisk);
      return fromDisk;
    }

    try {
      final response = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          response.bodyBytes.isNotEmpty) {
        final bytes = response.bodyBytes;
        _putInMemory(url, bytes);
        disk.writeCachedLogo(key, bytes);
        return bytes;
      }
    } catch (_) {}

    _failedUrls.add(url);
    return null;
  }
}
