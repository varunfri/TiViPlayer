import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../ui/theme.dart';
import 'app_platform.dart';

class AppUpdateInfo {
  final String currentVersion;
  final String latestVersion;
  final String tagName;
  final String releaseNotes;
  final String htmlUrl;
  final String? downloadUrl;

  const AppUpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.tagName,
    required this.releaseNotes,
    required this.htmlUrl,
    this.downloadUrl,
  });

  bool get hasUpdate =>
      AppUpdateService.isVersionNewer(latestVersion, currentVersion);
}

/// Checks GitHub Releases for `varunfri/TiViPlayer` and launches
/// platform-specific installers (.apk on Android, .dmg on macOS).
class AppUpdateService {
  static const String repoOwner = 'varunfri';
  static const String repoName = 'TiViPlayer';

  static Future<String> getCurrentVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.trim().isNotEmpty) {
        return info.version.trim();
      }
    } catch (_) {}
    return '1.0.0';
  }

  static String _normalizeVersion(String raw) {
    final clean = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    return clean.split('+').first.split('-').first;
  }

  /// Returns true if [candidate] is strictly newer than [current].
  static bool isVersionNewer(String candidate, String current) {
    final a = _normalizeVersion(
      candidate,
    ).split('.').map((s) => int.tryParse(s) ?? 0).toList();
    final b = _normalizeVersion(
      current,
    ).split('.').map((s) => int.tryParse(s) ?? 0).toList();

    final maxLen = a.length > b.length ? a.length : b.length;
    for (int i = 0; i < maxLen; i++) {
      final av = i < a.length ? a[i] : 0;
      final bv = i < b.length ? b[i] : 0;
      if (av > bv) return true;
      if (av < bv) return false;
    }
    return false;
  }

  static Future<AppUpdateInfo?> checkForUpdate() async {
    final currentVersion = await getCurrentVersion();
    final uri = Uri.parse(
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest',
    );
    final res = await http
        .get(uri, headers: {'Accept': 'application/vnd.github+json'})
        .timeout(const Duration(seconds: 8));

    if (res.statusCode != 200) {
      return null;
    }

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final tagName = (data['tag_name'] as String?) ?? '';
    if (tagName.isEmpty) return null;

    final htmlUrl =
        (data['html_url'] as String?) ??
        'https://github.com/$repoOwner/$repoName/releases/latest';
    final releaseNotes = (data['body'] as String?)?.trim() ?? '';
    final assets = (data['assets'] as List<dynamic>?) ?? const [];

    String? downloadUrl;
    for (final raw in assets) {
      if (raw is! Map<String, dynamic>) continue;
      final name = ((raw['name'] as String?) ?? '').toLowerCase();
      final url = raw['browser_download_url'] as String?;
      if (url == null || url.isEmpty) continue;

      if (AppPlatform.isAndroid && name.endsWith('.apk')) {
        downloadUrl = url;
        break;
      }
      if (AppPlatform.isMacOS && name.endsWith('.dmg')) {
        downloadUrl = url;
        break;
      }
    }

    return AppUpdateInfo(
      currentVersion: currentVersion,
      latestVersion: _normalizeVersion(tagName),
      tagName: tagName,
      releaseNotes: releaseNotes,
      htmlUrl: htmlUrl,
      downloadUrl: downloadUrl,
    );
  }

  static Future<bool> launchUpdate(AppUpdateInfo info) async {
    final target = info.downloadUrl ?? info.htmlUrl;
    final uri = Uri.parse(target);
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  static Future<void> showUpdateDialog(
    BuildContext context,
    AppUpdateInfo info,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: TvTheme.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: TvTheme.borderSubtle),
        ),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: TvTheme.primary.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                Icons.system_update_rounded,
                color: TvTheme.primary,
                size: 22,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Update Available',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  Text(
                    '${info.tagName} (Current: v${info.currentVersion})',
                    style: const TextStyle(
                      fontSize: 12,
                      color: TvTheme.primaryAccent,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        content: info.releaseNotes.isEmpty
            ? const Text(
                'A new release is available on GitHub. Download and install the latest version now.',
                style: TextStyle(fontSize: 13, color: TvTheme.textMuted),
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: Text(
                    info.releaseNotes,
                    style: const TextStyle(
                      fontSize: 13,
                      color: TvTheme.textBright,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Later', style: TextStyle(color: Colors.white70)),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: TvTheme.primary,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              Navigator.of(ctx).pop();
              await launchUpdate(info);
            },
            icon: const Icon(Icons.download_rounded, size: 18),
            label: Text(
              info.downloadUrl != null ? 'Update Now' : 'View Release',
            ),
          ),
        ],
      ),
    );
  }
}
