import 'dart:io';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'app_platform.dart';

const MethodChannel _updaterChannel = MethodChannel('com.app.tvplayer/updater');

Future<bool> isUpdateDownloaded(String fileName) async {
  final dir = await getTemporaryDirectory();
  final targetFile = File('${dir.path}/$fileName');
  return await targetFile.exists() && await targetFile.length() > 0;
}

Future<String> _installFile(File targetFile) async {
  if (AppPlatform.isAndroid) {
    final result = await _updaterChannel.invokeMethod<String>('installApk', {
      'path': targetFile.path,
    });
    return result ?? 'STARTED';
  } else if (AppPlatform.isMacOS) {
    await Process.run('open', [targetFile.path]);
    return 'STARTED';
  }
  return 'DOWNLOADED';
}

Future<String> downloadAndInstallUpdate({
  required String url,
  required String fileName,
  required void Function(int received, int total) onProgress,
}) async {
  final dir = await getTemporaryDirectory();
  final targetFile = File('${dir.path}/$fileName');

  // Reuse already-downloaded installer if present instead of downloading again.
  if (await targetFile.exists()) {
    final existingSize = await targetFile.length();
    if (existingSize > 0) {
      onProgress(existingSize, existingSize);
      return await _installFile(targetFile);
    }
  }

  final partFile = File('${targetFile.path}.part');
  if (await partFile.exists()) {
    await partFile.delete();
  }

  final client = http.Client();
  try {
    final request = http.Request('GET', Uri.parse(url));
    final response = await client.send(request);
    if (response.statusCode < 200 || response.statusCode >= 400) {
      throw Exception('Download failed (HTTP ${response.statusCode})');
    }

    final total = response.contentLength ?? 0;
    final sink = partFile.openWrite();
    int received = 0;
    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    if (total > 0 && received != total) {
      throw Exception('Incomplete download ($received / $total bytes)');
    }

    if (await targetFile.exists()) {
      await targetFile.delete();
    }
    await partFile.rename(targetFile.path);

    return await _installFile(targetFile);
  } catch (e) {
    if (await partFile.exists()) {
      try {
        await partFile.delete();
      } catch (_) {}
    }
    rethrow;
  } finally {
    client.close();
  }
}
