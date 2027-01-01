import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_update_model.dart';
import '../utils/markdown_helper.dart';
import 'database_service.dart';

enum InstallResult {
  installerStarted,
  permissionRequired,
  installerUnavailable,
  failed,
}

class UpdateService {
  static final UpdateService _instance = UpdateService._internal();
  factory UpdateService() => _instance;
  UpdateService._internal();

  final DatabaseService _dbService = DatabaseService();
  static const platform = MethodChannel('com.attendmate.app/update');

  // GitHub raw URL for update.json
  static const String updateJsonUrl =
      'https://raw.githubusercontent.com/YTFL/AttendMate-Bunk-Calculator-Attendance-Tracker/main/update.json';

  // Reminder period: 24 hours
  static const Duration reminderPeriod = Duration(hours: 24);

  static const String _installResultStarted = 'installer_started';
  static const String _installResultPermissionRequired = 'permission_required';
  static const String _installResultInstallerNotFound = 'installer_not_found';

  /// Check if update is available and not deferred
  /// Returns null if no update needed, otherwise returns AppUpdate
  /// Checks on every call (no 24-hour throttling for foreground checks)
  Future<AppUpdate?> checkForUpdate({bool respectDeferral = true}) async {
    try {
      // Check if deferred
      if (respectDeferral) {
        final deferredUntil = await _dbService.getDeferredUntil();
        if (deferredUntil != null && DateTime.now().isBefore(deferredUntil)) {
          return null;
        }
      }

      // Fetch remote update info
      final remoteUpdate = await fetchRemoteUpdate();
      if (remoteUpdate == null) return null;

      // Get current app version
      final packageInfo = await PackageInfo.fromPlatform();
      final currentVersion = packageInfo.version;
      final currentBuildNumber = AppUpdate.normalizeBuildNumber(int.tryParse(packageInfo.buildNumber) ?? 0);

      final versionComparison = AppUpdate.compareVersions(
        remoteUpdate.version,
        currentVersion,
      );
      final hasUpdateAvailable =
          versionComparison > 0 ||
          (versionComparison == 0 && remoteUpdate.buildNumber > currentBuildNumber);

      // Compare versions and build numbers
      if (hasUpdateAvailable) {
        // Update last check date
        await _dbService.updateLastCheckDate(DateTime.now());
        return remoteUpdate;
      }

      // App is on latest version - delete any downloaded APKs
      await deleteDownloadedAPK();
      return null;
    } catch (e) {
      debugPrint('Error checking for update: $e');
      return null;
    }
  }

  /// Fetch update metadata from GitHub
  Future<AppUpdate?> fetchRemoteUpdate() async {
    try {
      final response = await http.get(Uri.parse(updateJsonUrl)).timeout(
        const Duration(seconds: 10),
      );

      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>;
        final update = AppUpdate.fromJson(json);
        
        // Fetch release notes from GitHub API
        final releaseNotes = await fetchReleaseNotes(update.version);
        return update.copyWith(changelog: releaseNotes);
      }
      return null;
    } catch (e) {
      debugPrint('Error fetching remote update: $e');
      return null;
    }
  }

  /// Fetch release notes from GitHub releases API
  Future<String> fetchReleaseNotes(String version) async {
    try {
      final releaseUrl =
          'https://api.github.com/repos/YTFL/AttendMate-Bunk-Calculator-Attendance-Tracker/releases/tags/v$version';
      
      final response = await http.get(Uri.parse(releaseUrl)).timeout(
        const Duration(seconds: 10),
      );

      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>;
        final body = json['body'] as String? ?? '';
        if (body.isEmpty) {
          return 'No release notes available';
        }

        final sanitizedBody = sanitizeReleaseNotes(body);
        return sanitizedBody.isNotEmpty ? sanitizedBody : 'No release notes available';
      }
      return 'Release notes not found';
    } catch (e) {
      debugPrint('Error fetching release notes: $e');
      return 'Unable to fetch release notes';
    }
  }

  /// Sanitize markdown release notes for clean in-app display.
  static String sanitizeReleaseNotes(String markdown) {
    final normalized = markdown.replaceAll('\r\n', '\n').trim();
    if (normalized.isEmpty) return normalized;

    var lines = normalized.split('\n');
    lines = _removeTopMetadataBlock(lines);
    lines = _removeInstallationSection(lines);
    lines = _removeTrailingDividersAndFooters(lines);

    final sanitized = lines.join('\n').trim();
    return MarkdownHelper.prepareMarkdown(sanitized);
  }

  static List<String> _removeTopMetadataBlock(List<String> lines) {
    if (lines.isEmpty) return lines;

    final firstNonEmptyIndex = lines.indexWhere((line) => line.trim().isNotEmpty);
    if (firstNonEmptyIndex == -1) return lines;

    final firstNonEmpty = lines[firstNonEmptyIndex].trim();
    if (!firstNonEmpty.startsWith('# ')) {
      return lines;
    }

    final separatorIndex = lines.indexWhere(
      (line) => line.trim() == '---',
      firstNonEmptyIndex,
    );

    if (separatorIndex == -1) {
      return lines;
    }

    return lines.sublist(separatorIndex + 1);
  }

  static List<String> _removeInstallationSection(List<String> lines) {
    if (lines.isEmpty) return lines;

    final installationHeaderRegex = RegExp(r'^##\s+.*installation', caseSensitive: false);
    final sectionHeaderRegex = RegExp(r'^##\s+');

    final startIndex = lines.indexWhere(
      (line) => installationHeaderRegex.hasMatch(line.trim()),
    );

    if (startIndex == -1) {
      return lines;
    }

    var endIndex = lines.length;
    for (var index = startIndex + 1; index < lines.length; index++) {
      if (sectionHeaderRegex.hasMatch(lines[index].trim())) {
        endIndex = index;
        break;
      }
    }

    return [
      ...lines.sublist(0, startIndex),
      ...lines.sublist(endIndex),
    ];
  }

  static List<String> _removeTrailingDividersAndFooters(List<String> lines) {
    final copy = List<String>.from(lines);
    while (copy.isNotEmpty) {
      final trimmed = copy.last.trim();
      final lower = trimmed.toLowerCase();
      if (trimmed.isEmpty ||
          trimmed == '---' ||
          trimmed == '***' ||
          trimmed == '___' ||
          lower.startsWith('for full history') ||
          lower.startsWith('see [changelog.md]') ||
          lower.startsWith('for full details')) {
        copy.removeLast();
      } else {
        break;
      }
    }
    return copy;
  }

  /// Fetch latest release from GitHub for simulation in Developer Options
  Future<AppUpdate> fetchLatestReleaseForSimulation() async {
    try {
      const latestReleaseUrl =
          'https://api.github.com/repos/YTFL/AttendMate-Bunk-Calculator-Attendance-Tracker/releases/latest';

      final response = await http.get(Uri.parse(latestReleaseUrl)).timeout(
        const Duration(seconds: 10),
      );

      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>;
        final tagName = json['tag_name'] as String? ?? 'v2.0.0';
        final cleanVersion = tagName.replaceFirst(RegExp(r'^v'), '');
        final body = json['body'] as String? ?? '';
        final sanitizedNotes = sanitizeReleaseNotes(body);

        return AppUpdate(
          version: cleanVersion.isNotEmpty ? cleanVersion : '2.0.0',
          buildNumber: 99,
          changelog: sanitizedNotes.isNotEmpty
              ? sanitizedNotes
              : '## ✨ Simulated Release Notes\n\n- Improved download progress bar with percentage indicator\n- Clean release notes presentation without trailing dividers',
        );
      }
    } catch (e) {
      debugPrint('Error fetching latest release for simulation: $e');
    }

    // Fallback simulated update
    return AppUpdate(
      version: '2.0.0',
      buildNumber: 99,
      changelog: '## ✨ Simulated Release Notes (v2.0.0)\n\n### Added\n- Full animated white download progress bar with percentage indicator.\n- Developer option simulation for testing update UI.\n\n### Changed\n- Cleaned up trailing lines and dividers from release notes display.',
    );
  }

  /// Fetch the published date of the latest GitHub release
  Future<DateTime?> fetchLatestReleaseDate() async {
    try {
      const latestReleaseUrl =
          'https://api.github.com/repos/YTFL/AttendMate-Bunk-Calculator-Attendance-Tracker/releases/latest';

      final response = await http.get(Uri.parse(latestReleaseUrl)).timeout(
        const Duration(seconds: 10),
      );

      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>;
        final publishedAt = json['published_at'] as String?;
        if (publishedAt == null || publishedAt.isEmpty) {
          return null;
        }
        return DateTime.tryParse(publishedAt);
      }

      return null;
    } catch (e) {
      debugPrint('Error fetching latest release date: $e');
      return null;
    }
  }

  static const String _downloadedApkVersionKey = 'downloaded_apk_version';

  Future<File> _getApkFile() async {
    // Use cacheDir so it matches <cache-path> in android/app/src/main/res/xml/file_paths.xml
    // (getApplicationDocumentsDirectory() points to app_flutter/, which FileProvider rejects).
    final directory = await getTemporaryDirectory();
    return File('${directory.path}/attendmate-update.apk');
  }

  /// Returns the previously downloaded APK file if it exists, is non-empty,
  /// and matches [remoteVersion].
  Future<File?> getDownloadedAPK(String remoteVersion) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedVersion = prefs.getString(_downloadedApkVersionKey);
      if (savedVersion != remoteVersion) {
        return null;
      }

      final file = await _getApkFile();
      if (await file.exists() && await file.length() > 0) {
        return file;
      }
      return null;
    } catch (e) {
      debugPrint('Error checking cached APK: $e');
      return null;
    }
  }

  /// Download APK file from GitHub releases (reuses cached APK for the same version).
  /// URL pattern: https://github.com/YTFL/AttendMate-Bunk-Calculator-Attendance-Tracker/releases/download/v{version}/AttendMate-v{version}.apk
  Future<File?> downloadAPK(
    String remoteVersion, {
    void Function(double progress)? onProgress,
  }) async {
    try {
      final cachedFile = await getDownloadedAPK(remoteVersion);
      if (cachedFile != null) {
        onProgress?.call(1.0);
        return cachedFile;
      }

      final apkUrl =
          'https://github.com/YTFL/AttendMate-Bunk-Calculator-Attendance-Tracker/releases/download/v$remoteVersion/AttendMate-v$remoteVersion.apk';

      final client = http.Client();
      final request = http.Request('GET', Uri.parse(apkUrl));
      final response = await client.send(request).timeout(
        const Duration(seconds: 60),
      );

      if (response.statusCode == 200) {
        final contentLength = response.contentLength ?? 0;
        final List<int> bytes = [];
        int downloaded = 0;

        await for (final chunk in response.stream) {
          bytes.addAll(chunk);
          downloaded += chunk.length;
          if (contentLength > 0 && onProgress != null) {
            onProgress(downloaded / contentLength);
          }
        }

        final file = await _getApkFile();
        await file.writeAsBytes(bytes, flush: true);

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_downloadedApkVersionKey, remoteVersion);

        if (onProgress != null) {
          onProgress(1.0);
        }
        return file;
      }
      return null;
    } catch (e) {
      debugPrint('Error downloading APK: $e');
      return null;
    }
  }

  /// Delete the downloaded APK file
  Future<void> deleteDownloadedAPK() async {
    try {
      final file = await _getApkFile();

      if (await file.exists()) {
        await file.delete();
        debugPrint('Deleted downloaded APK: ${file.path}');
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_downloadedApkVersionKey);
    } catch (e) {
      debugPrint('Error deleting downloaded APK: $e');
    }
  }

  /// Install APK using Android system installer via native method channel
  Future<InstallResult> installAPK(File apkFile) async {
    try {
      if (!Platform.isAndroid) {
        return InstallResult.failed;
      }

      final result = await platform.invokeMethod<String>(
        'installAPK',
        {'apkPath': apkFile.path},
      );

      if (result == _installResultStarted) {
        return InstallResult.installerStarted;
      }
      if (result == _installResultPermissionRequired) {
        return InstallResult.permissionRequired;
      }
      if (result == _installResultInstallerNotFound) {
        return InstallResult.installerUnavailable;
      }
      return InstallResult.failed;
    } catch (e) {
      debugPrint('Error installing APK: $e');
      return InstallResult.failed;
    }
  }

  /// Defer update for 7 days
  Future<void> deferUpdate() async {
    try {
      final deferUntil = DateTime.now().add(reminderPeriod);
      await _dbService.setDeferredUntil(deferUntil);
    } catch (e) {
      debugPrint('Error deferring update: $e');
    }
  }

  /// Clear deferral
  Future<void> clearDeferral() async {
    try {
      await _dbService.clearDeferral();
    } catch (e) {
      debugPrint('Error clearing deferral: $e');
    }
  }

  /// Get last update check date
  Future<DateTime?> getLastCheckDate() async {
    try {
      return await _dbService.getLastCheckDate();
    } catch (e) {
      return null;
    }
  }

  /// Check if 24 hours have passed since last check
  Future<bool> shouldCheckForUpdate() async {
    try {
      final lastCheck = await getLastCheckDate();
      if (lastCheck == null) return true;

      final now = DateTime.now();
      final difference = now.difference(lastCheck);
      return difference.inHours >= 24;
    } catch (e) {
      return true;
    }
  }
}
