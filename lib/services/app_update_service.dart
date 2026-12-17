import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../ui/theme.dart';
import 'app_platform.dart';
import 'app_update_installer_stub.dart'
    if (dart.library.io) 'app_update_installer_io.dart'
    as installer;

class AppUpdateInfo {
  final String currentVersion;
  final String latestVersion;
  final String tagName;
  final String releaseNotes;
  final String htmlUrl;
  final String? downloadUrl;
  final String? assetName;

  const AppUpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.tagName,
    required this.releaseNotes,
    required this.htmlUrl,
    this.downloadUrl,
    this.assetName,
  });

  bool get hasUpdate =>
      AppUpdateService.isVersionNewer(latestVersion, currentVersion);

  bool hasUpdateFor({required bool includeBeta}) =>
      AppUpdateService.isVersionNewer(
        latestVersion,
        currentVersion,
        includeBuildNumber: includeBeta,
      );
}

/// Checks GitHub Releases for `varunfri/TiViPlayer`, downloads `.apk`/`.dmg`
/// in-app with live progress, and triggers the native installer directly.
class AppUpdateService {
  static const String repoOwner = 'varunfri';
  static const String repoName = 'TiViPlayer';

  static Future<String> getCurrentVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final ver = info.version.trim();
      final build = info.buildNumber.trim();
      if (ver.isNotEmpty) {
        return build.isNotEmpty ? '$ver+$build' : ver;
      }
    } catch (_) {}
    return '1.0.8+2';
  }

  static (List<int>, int?) _parseVersionParts(String raw) {
    final clean = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final plusSplit = clean.split('+');
    final verStr = plusSplit.first.split('-').first;
    final parts = verStr.split('.').map((s) => int.tryParse(s) ?? 0).toList();
    final buildNum = plusSplit.length > 1
        ? int.tryParse(plusSplit[1].trim())
        : null;
    return (parts, buildNum);
  }

  /// Returns true if [candidate] is strictly newer than [current].
  /// Only compares `+buildNumber` when [includeBuildNumber] is true (Beta mode).
  static bool isVersionNewer(
    String candidate,
    String current, {
    bool includeBuildNumber = false,
  }) {
    final (a, aBuild) = _parseVersionParts(candidate);
    final (b, bBuild) = _parseVersionParts(current);

    final maxLen = a.length > b.length ? a.length : b.length;
    for (int i = 0; i < maxLen; i++) {
      final av = i < a.length ? a[i] : 0;
      final bv = i < b.length ? b[i] : 0;
      if (av > bv) return true;
      if (av < bv) return false;
    }

    if (includeBuildNumber && aBuild != null && bBuild != null) {
      return aBuild > bBuild;
    }
    return false;
  }

  static Future<AppUpdateInfo?> checkForUpdate({
    bool includeBeta = false,
  }) async {
    final currentVersion = await getCurrentVersion();
    final endpoint = includeBeta
        ? 'https://api.github.com/repos/$repoOwner/$repoName/releases?per_page=10'
        : 'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';
    final uri = Uri.parse(endpoint);
    final res = await http
        .get(uri, headers: {'Accept': 'application/vnd.github+json'})
        .timeout(const Duration(seconds: 8));

    if (res.statusCode != 200) {
      return null;
    }

    final decoded = jsonDecode(res.body);
    Map<String, dynamic>? data;
    if (decoded is List) {
      for (final item in decoded) {
        if (item is Map<String, dynamic> && item['draft'] != true) {
          data = item;
          break;
        }
      }
    } else if (decoded is Map<String, dynamic>) {
      data = decoded;
    }
    if (data == null) return null;
    final tagName = (data['tag_name'] as String?) ?? '';
    if (tagName.isEmpty) return null;

    final htmlUrl =
        (data['html_url'] as String?) ??
        'https://github.com/$repoOwner/$repoName/releases/latest';
    final releaseNotes = (data['body'] as String?)?.trim() ?? '';
    final assets = (data['assets'] as List<dynamic>?) ?? const [];

    String? downloadUrl;
    String? assetName;
    for (final raw in assets) {
      if (raw is! Map<String, dynamic>) continue;
      final rawName = (raw['name'] as String?) ?? '';
      final name = rawName.toLowerCase();
      final url = raw['browser_download_url'] as String?;
      if (url == null || url.isEmpty) continue;

      if (AppPlatform.isAndroid && name.endsWith('.apk')) {
        downloadUrl = url;
        assetName = rawName;
        break;
      }
      if (AppPlatform.isMacOS && name.endsWith('.dmg')) {
        downloadUrl = url;
        assetName = rawName;
        break;
      }
    }

    return AppUpdateInfo(
      currentVersion: currentVersion,
      latestVersion: tagName.trim().replaceFirst(RegExp(r'^[vV]'), ''),
      tagName: tagName,
      releaseNotes: releaseNotes,
      htmlUrl: htmlUrl,
      downloadUrl: downloadUrl,
      assetName: assetName,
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
      barrierDismissible: false,
      builder: (ctx) => _InAppUpdateDialog(info: info),
    );
  }
}

class _InAppUpdateDialog extends StatefulWidget {
  final AppUpdateInfo info;

  const _InAppUpdateDialog({required this.info});

  @override
  State<_InAppUpdateDialog> createState() => _InAppUpdateDialogState();
}

class _InAppUpdateDialogState extends State<_InAppUpdateDialog> {
  bool _isDownloading = false;
  int _received = 0;
  int _total = 0;
  String? _statusMessage;
  String? _error;

  String _formatMb(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  Future<void> _startUpdate() async {
    final info = widget.info;
    if (AppPlatform.isWeb || info.downloadUrl == null) {
      await AppUpdateService.launchUpdate(info);
      if (mounted) Navigator.of(context).pop();
      return;
    }

    setState(() {
      _isDownloading = true;
      _received = 0;
      _total = 0;
      _error = null;
      _statusMessage = 'Downloading ${info.tagName}...';
    });

    try {
      final fileName =
          info.assetName ??
          (AppPlatform.isAndroid
              ? 'TiviPlayer-${info.tagName}.apk'
              : 'TiviPlayer-${info.tagName}.dmg');
      final result = await installer.downloadAndInstallUpdate(
        url: info.downloadUrl!,
        fileName: fileName,
        onProgress: (received, total) {
          if (mounted) {
            setState(() {
              _received = received;
              _total = total;
            });
          }
        },
      );

      if (!mounted) return;
      if (result == 'PERMISSION_REQUIRED') {
        setState(() {
          _isDownloading = false;
          _statusMessage =
              'Please allow "Install unknown apps" for TiviPlayer, then tap Update Now again.';
        });
      } else {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isDownloading = false;
          _error = 'Update failed: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final progress = (_total > 0) ? (_received / _total).clamp(0.0, 1.0) : null;

    return AlertDialog(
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
                  '${info.tagName} (Installed: v${info.currentVersion})',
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
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_isDownloading) ...[
            Text(
              _statusMessage ?? 'Downloading...',
              style: const TextStyle(fontSize: 13, color: Colors.white),
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 7,
                backgroundColor: Colors.white12,
                color: TvTheme.primary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _total > 0
                  ? '${_formatMb(_received)} / ${_formatMb(_total)} (${(progress! * 100).round()}%)'
                  : _formatMb(_received),
              style: const TextStyle(fontSize: 12, color: TvTheme.textMuted),
            ),
          ] else ...[
            if (_error != null) ...[
              Text(
                _error!,
                style: const TextStyle(fontSize: 12, color: Colors.redAccent),
              ),
              const SizedBox(height: 8),
            ] else if (_statusMessage != null) ...[
              Text(
                _statusMessage!,
                style: const TextStyle(fontSize: 12, color: Colors.amberAccent),
              ),
              const SizedBox(height: 8),
            ],
            if (info.releaseNotes.isEmpty)
              const Text(
                'A new release is available. Tap Update Now to download and install directly in-app.',
                style: TextStyle(fontSize: 13, color: TvTheme.textMuted),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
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
          ],
        ],
      ),
      actions: [
        if (!_isDownloading)
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Later', style: TextStyle(color: Colors.white70)),
          ),
        if (!_isDownloading)
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: TvTheme.primary,
              foregroundColor: Colors.white,
            ),
            onPressed: _startUpdate,
            icon: const Icon(Icons.download_rounded, size: 18),
            label: Text(
              info.downloadUrl != null ? 'Update Now' : 'View Release',
            ),
          ),
      ],
    );
  }
}
