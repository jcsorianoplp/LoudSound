import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:loudsound_app/core/config/app_config.dart';

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.currentVersion,
    required this.latestVersion,
    required this.hasUpdate,
    required this.downloadUrl,
    required this.releaseUrl,
    required this.releaseNotes,
  });

  final String currentVersion;
  final String latestVersion;
  final bool hasUpdate;
  final String downloadUrl;
  final String releaseUrl;
  final String releaseNotes;
}

class UpdateCheckerService {
  UpdateCheckerService({http.Client? httpClient})
      : _http = httpClient ?? http.Client();

  final http.Client _http;

  static bool isNewerVersion(String latest, String current) {
    final latestParts = _parseVersionParts(latest);
    final currentParts = _parseVersionParts(current);
    final maxLen = latestParts.length > currentParts.length
        ? latestParts.length
        : currentParts.length;

    for (var i = 0; i < maxLen; i++) {
      final l = i < latestParts.length ? latestParts[i] : 0;
      final c = i < currentParts.length ? currentParts[i] : 0;
      if (l != c) return l > c;
    }
    return false;
  }

  static List<int> _parseVersionParts(String version) {
    var cleaned = version.trim();
    if (cleaned.startsWith('v') || cleaned.startsWith('V')) {
      cleaned = cleaned.substring(1);
    }
    final plusIndex = cleaned.indexOf('+');
    if (plusIndex != -1) cleaned = cleaned.substring(0, plusIndex);
    final dashIndex = cleaned.indexOf('-');
    if (dashIndex != -1) cleaned = cleaned.substring(0, dashIndex);

    return cleaned
        .split('.')
        .map((segment) => int.tryParse(segment.trim()) ?? 0)
        .toList();
  }

  Future<UpdateCheckResult> checkForUpdate() async {
    final uri = Uri.https(
      'api.github.com',
      '/repos/${AppBuildConfig.githubRepo}/releases/latest',
    );
    final resp = await _http.get(
      uri,
      headers: const {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'LoudSound-App',
      },
    ).timeout(const Duration(seconds: 15));

    if (resp.statusCode != 200) {
      throw StateError('Failed to check updates (HTTP ${resp.statusCode}).');
    }

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final rawTag = (data['tag_name'] as String? ?? '').trim();
    final latestVersion = rawTag.replaceFirst(RegExp(r'^[vV]'), '');
    final releaseUrl = (data['html_url'] as String? ?? '').trim();
    final releaseNotes = (data['body'] as String? ?? '').trim();

    String? downloadUrl;
    final assets = (data['assets'] as List?) ?? const [];
    for (final asset in assets.whereType<Map>()) {
      if (asset['name'] == AppBuildConfig.apkAssetName &&
          asset['browser_download_url'] is String) {
        downloadUrl = asset['browser_download_url'] as String;
        break;
      }
    }
    if (downloadUrl == null) {
      for (final asset in assets.whereType<Map>()) {
        final name = asset['name'];
        if (name is String &&
            name.toLowerCase().endsWith('.apk') &&
            asset['browser_download_url'] is String) {
          downloadUrl = asset['browser_download_url'] as String;
          break;
        }
      }
    }

    return UpdateCheckResult(
      currentVersion: AppBuildConfig.appVersion,
      latestVersion:
          latestVersion.isEmpty ? AppBuildConfig.appVersion : latestVersion,
      hasUpdate: latestVersion.isNotEmpty &&
          isNewerVersion(latestVersion, AppBuildConfig.appVersion),
      downloadUrl: downloadUrl ?? releaseUrl,
      releaseUrl: releaseUrl,
      releaseNotes: releaseNotes,
    );
  }
}
