import 'dart:io';
import 'dart:typed_data';
import 'package:path_provider/path_provider.dart';

Directory? _cacheDir;

Future<Directory?> _getCacheDir() async {
  if (_cacheDir != null) return _cacheDir;
  try {
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/logo_cache');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cacheDir = dir;
    return dir;
  } catch (_) {
    return null;
  }
}

Future<Uint8List?> readCachedLogo(String key) async {
  try {
    final dir = await _getCacheDir();
    if (dir == null) return null;
    final file = File('${dir.path}/$key.img');
    if (await file.exists()) {
      final bytes = await file.readAsBytes();
      if (bytes.isNotEmpty) return bytes;
    }
  } catch (_) {}
  return null;
}

Future<void> writeCachedLogo(String key, Uint8List bytes) async {
  try {
    final dir = await _getCacheDir();
    if (dir == null) return;
    final file = File('${dir.path}/$key.img');
    await file.writeAsBytes(bytes, flush: false);
  } catch (_) {}
}
