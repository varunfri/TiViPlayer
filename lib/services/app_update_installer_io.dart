import 'dart:io';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'app_platform.dart';

const MethodChannel _updaterChannel = MethodChannel('com.app.tvplayer/updater');

Future<String> downloadAndInstallUpdate({
  required String url,
  required String fileName,
  required void Function(int received, int total) onProgress,
}) async {
  final client = http.Client();
  try {
    final request = http.Request('GET', Uri.parse(url));
    final response = await client.send(request);
    if (response.statusCode < 200 || response.statusCode >= 400) {
      throw Exception('Download failed (HTTP ${response.statusCode})');
    }

    final total = response.contentLength ?? 0;
    final dir = await getTemporaryDirectory();
    final targetFile = File('${dir.path}/$fileName');
    if (await targetFile.exists()) {
      await targetFile.delete();
    }

    final sink = targetFile.openWrite();
    int received = 0;
    await for (final chunk in response.stream) {
      sink.add(chunk);
      received += chunk.length;
      onProgress(received, total);
    }
    await sink.flush();
    await sink.close();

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
  } finally {
    client.close();
  }
}
