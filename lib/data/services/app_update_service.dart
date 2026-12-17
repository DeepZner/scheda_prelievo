import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'google_sheets_client.dart';

/// Informazioni su una release disponibile su GitHub Releases.
@immutable
class AppReleaseInfo {
  final String version;
  final String tagName;
  final String releaseNotes;
  final String htmlUrl;
  final String? apkDownloadUrl;
  final String? apkFileName;
  final int? apkSizeBytes;
  final DateTime? publishedAt;

  const AppReleaseInfo({
    required this.version,
    required this.tagName,
    required this.releaseNotes,
    required this.htmlUrl,
    this.apkDownloadUrl,
    this.apkFileName,
    this.apkSizeBytes,
    this.publishedAt,
  });

  String? get formattedApkSize {
    final size = apkSizeBytes;
    if (size == null || size <= 0) return null;
    final mb = size / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }
}

enum UpdateCheckStatus {
  updateAvailable,
  upToDate,
  offline,
  error,
}

@immutable
class UpdateCheckResult {
  final UpdateCheckStatus status;
  final String currentVersion;
  final AppReleaseInfo? release;
  final String? errorMessage;

  const UpdateCheckResult({
    required this.status,
    required this.currentVersion,
    this.release,
    this.errorMessage,
  });

  bool get hasUpdate =>
      status == UpdateCheckStatus.updateAvailable && release != null;
}

/// Servizio per verificare, scaricare e avviare l'installazione di aggiornamenti APK
/// pubblicati sulle GitHub Releases del repository ufficiale.
class AppUpdateService {
  static const String githubOwner = 'DeepZner';
  static const String githubRepo = 'scheda_prelievo';
  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/$githubOwner/$githubRepo/releases/latest';
  static const Duration checkTimeout = Duration(seconds: 8);
  static const Duration downloadChunkTimeout = Duration(seconds: 30);

  final http.Client _client;
  final Future<Directory> Function()? tempDirProvider;
  final Future<OpenResult> Function(String filePath)? apkInstaller;

  AppUpdateService({
    http.Client? client,
    this.tempDirProvider,
    this.apkInstaller,
  }) : _client = client ?? http.Client();

  /// Normalizza una stringa di versione (es. "v0.1.5+6" -> "0.1.5").
  static String normalizeVersion(String raw) {
    var clean = raw.trim();
    if (clean.startsWith('v') || clean.startsWith('V')) {
      clean = clean.substring(1);
    }
    final plusIdx = clean.indexOf('+');
    if (plusIdx != -1) {
      clean = clean.substring(0, plusIdx);
    }
    final dashIdx = clean.indexOf('-');
    if (dashIdx != -1) {
      clean = clean.substring(0, dashIdx);
    }
    return clean.trim();
  }

  /// Confronta due versioni semantiche: restituisce > 0 se [remote] > [current],
  /// 0 se uguali, < 0 se [remote] < [current].
  static int compareVersions(String remote, String current) {
    final rParts = normalizeVersion(remote)
        .split('.')
        .map((s) => int.tryParse(s) ?? 0)
        .toList();
    final cParts = normalizeVersion(current)
        .split('.')
        .map((s) => int.tryParse(s) ?? 0)
        .toList();

    final maxLen = rParts.length > cParts.length ? rParts.length : cParts.length;
    for (var i = 0; i < maxLen; i++) {
      final r = i < rParts.length ? rParts[i] : 0;
      final c = i < cParts.length ? cParts[i] : 0;
      if (r != c) return r.compareTo(c);
    }
    return 0;
  }

  static bool isNewerVersion(String remote, String current) =>
      compareVersions(remote, current) > 0;

  /// Controlla l'ultima release pubblicata su GitHub Releases e la confronta con [currentVersion].
  Future<UpdateCheckResult> checkForUpdate({
    required String currentVersion,
    String apiUrl = latestReleaseApiUrl,
  }) async {
    try {
      final response = await _client.get(
        Uri.parse(apiUrl),
        headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'MagazzinoSpeleo-App',
        },
      ).timeout(checkTimeout);

      if (response.statusCode == 404) {
        // Nessuna release pubblicata sul repository
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
        );
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.error,
          currentVersion: currentVersion,
          errorMessage: 'GitHub API HTTP ${response.statusCode}',
        );
      }

      final dynamic decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.error,
          currentVersion: currentVersion,
          errorMessage: 'Risposta GitHub Releases non valida.',
        );
      }

      if (decoded['draft'] == true || decoded['prerelease'] == true) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
        );
      }

      final tagName = (decoded['tag_name'] ?? '').toString().trim();
      if (tagName.isEmpty) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
        );
      }

      final remoteVersion = normalizeVersion(tagName);
      final htmlUrl = (decoded['html_url'] ??
              'https://github.com/$githubOwner/$githubRepo/releases/latest')
          .toString();
      final body = (decoded['body'] ?? '').toString().trim();
      final publishedRaw = decoded['published_at']?.toString();
      final publishedAt =
          publishedRaw != null ? DateTime.tryParse(publishedRaw) : null;

      String? apkUrl;
      String? apkName;
      int? apkSize;

      final assets = decoded['assets'];
      if (assets is List) {
        // Preferisci l'APK universale (senza suffissi ABI) se presente
        Map<String, dynamic>? selectedAsset;
        for (final item in assets) {
          if (item is Map<String, dynamic>) {
            final name = (item['name'] ?? '').toString();
            if (name.toLowerCase().endsWith('.apk')) {
              selectedAsset ??= item;
              final lower = name.toLowerCase();
              if (!lower.contains('arm64') &&
                  !lower.contains('armeabi') &&
                  !lower.contains('x86')) {
                selectedAsset = item;
                break;
              }
            }
          }
        }
        if (selectedAsset != null) {
          apkUrl = selectedAsset['browser_download_url']?.toString();
          apkName = selectedAsset['name']?.toString();
          apkSize = (selectedAsset['size'] as num?)?.toInt();
        }
      }

      final releaseInfo = AppReleaseInfo(
        version: remoteVersion,
        tagName: tagName,
        releaseNotes: body,
        htmlUrl: htmlUrl,
        apkDownloadUrl: apkUrl,
        apkFileName: apkName,
        apkSizeBytes: apkSize,
        publishedAt: publishedAt,
      );

      if (isNewerVersion(remoteVersion, currentVersion)) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.updateAvailable,
          currentVersion: currentVersion,
          release: releaseInfo,
        );
      }

      return UpdateCheckResult(
        status: UpdateCheckStatus.upToDate,
        currentVersion: currentVersion,
        release: releaseInfo,
      );
    } catch (e) {
      if (GoogleSheetsClient.isNetworkError(e)) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.offline,
          currentVersion: currentVersion,
          errorMessage: 'Nessuna connessione a Internet.',
        );
      }
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        errorMessage: e.toString(),
      );
    }
  }

  /// Scarica l'APK dell'aggiornamento nella directory temporanea dell'app
  /// riportando l'avanzamento (0.0 .. 1.0) tramite [onProgress].
  Future<File> downloadApk(
    AppReleaseInfo release, {
    void Function(double progress, int receivedBytes, int totalBytes)?
        onProgress,
  }) async {
    final downloadUrl = release.apkDownloadUrl;
    if (downloadUrl == null || downloadUrl.isEmpty) {
      throw StateError('Nessun file APK allegato alla release ${release.tagName}.');
    }

    final baseDir = await (tempDirProvider != null
        ? tempDirProvider!()
        : getTemporaryDirectory());
    final updatesDir = Directory(p.join(baseDir.path, 'app_updates'));
    if (await updatesDir.exists()) {
      // Rimuove eventuali APK scaricati in precedenza per non occupare spazio
      await for (final entity in updatesDir.list()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.apk')) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } else {
      await updatesDir.create(recursive: true);
    }

    final safeFileName = (release.apkFileName != null &&
            release.apkFileName!.trim().isNotEmpty)
        ? release.apkFileName!.replaceAll(RegExp(r'[^\w.\-]'), '_')
        : 'MagazzinoSpeleo-v${release.version}.apk';
    final targetFile = File(p.join(updatesDir.path, safeFileName));

    final request = http.Request('GET', Uri.parse(downloadUrl))
      ..headers['User-Agent'] = 'MagazzinoSpeleo-App';
    final streamed = await _client.send(request).timeout(downloadChunkTimeout);

    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      throw HttpException(
        'Download APK fallito (HTTP ${streamed.statusCode})',
        uri: Uri.parse(downloadUrl),
      );
    }

    final total = streamed.contentLength ?? release.apkSizeBytes ?? 0;
    var received = 0;
    final sink = targetFile.openWrite();

    try {
      await for (final chunk
          in streamed.stream.timeout(downloadChunkTimeout)) {
        sink.add(chunk);
        received += chunk.length;
        if (onProgress != null) {
          final progress = total > 0 ? (received / total).clamp(0.0, 1.0) : 0.0;
          onProgress(progress, received, total);
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    return targetFile;
  }

  /// Avvia l'installer nativo di Android per l'APK scaricato.
  /// Restituisce `true` se l'intent di installazione è stato aperto con successo.
  Future<bool> installApk(File apkFile) async {
    final installer = apkInstaller;
    if (installer != null) {
      final res = await installer(apkFile.path);
      return res.type == ResultType.done;
    }

    if (!kIsWeb && Platform.isAndroid) {
      final result = await OpenFilex.open(
        apkFile.path,
        type: 'application/vnd.android.package-archive',
      );
      return result.type == ResultType.done;
    }
    return false;
  }

  /// Fallback (o piattaforme non-Android): apre la pagina web della GitHub Release nel browser.
  Future<bool> openReleasePage(AppReleaseInfo release) async {
    final uri = Uri.parse(release.htmlUrl);
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}
