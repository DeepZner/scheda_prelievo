import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/services/app_update_service.dart';
import '../providers/app_update_provider.dart';

/// Esegue un controllo aggiornamenti manuale mostrando feedback con SnackBar o il dialog se c'è una nuova versione.
Future<void> verificaAggiornamentiConFeedback(
  BuildContext context,
  WidgetRef ref,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final result =
      await ref.read(appUpdateControllerProvider.notifier).checkForUpdates();
  if (!context.mounted) return;

  switch (result.status) {
    case UpdateCheckStatus.updateAvailable:
      if (result.release != null) {
        await AppUpdateDialog.show(context, release: result.release!);
      }
      break;
    case UpdateCheckStatus.upToDate:
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            backgroundColor: Colors.green.shade800,
            behavior: SnackBarBehavior.floating,
            content: Text(
              'Hai già l\'ultima versione disponibile (v${result.currentVersion}).',
            ),
          ),
        );
      break;
    case UpdateCheckStatus.offline:
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            backgroundColor: Colors.blueGrey.shade700,
            behavior: SnackBarBehavior.floating,
            content: const Text(
              'Offline: impossibile controllare gli aggiornamenti ora.',
            ),
          ),
        );
      break;
    case UpdateCheckStatus.error:
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            backgroundColor: Colors.red.shade800,
            behavior: SnackBarBehavior.floating,
            content: Text(
              'Errore verifica aggiornamenti: ${result.errorMessage ?? 'sconosciuto'}',
            ),
          ),
        );
      break;
  }
}

/// Dialog che presenta le note di rilascio, scarica l'APK firmato con barra di progresso
/// e avvia l'installazione sopra l'app corrente mantenendo il database SQLite locale.
class AppUpdateDialog extends ConsumerWidget {
  final AppReleaseInfo release;

  const AppUpdateDialog({super.key, required this.release});

  static Future<void> show(
    BuildContext context, {
    required AppReleaseInfo release,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AppUpdateDialog(release: release),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final updateState = ref.watch(appUpdateControllerProvider);
    final isDownloading = updateState.stage == AppUpdateStage.downloading;
    final isInstalling = updateState.stage == AppUpdateStage.installing;
    final isBusy = isDownloading || isInstalling;
    final isAndroid = !kIsWeb && Platform.isAndroid;
    final canDirectInstall = isAndroid && release.apkDownloadUrl != null;

    final pct = (updateState.downloadProgress * 100).round();
    final receivedMb = updateState.receivedBytes / (1024 * 1024);
    final totalMb = updateState.totalBytes / (1024 * 1024);

    return AlertDialog(
      title: Row(
        children: [
          Icon(
            Icons.system_update_rounded,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Aggiornamento v${release.version}',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Chip(
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(Icons.new_releases_outlined, size: 16),
                  label: Text(release.tagName),
                ),
                if (release.formattedApkSize != null)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    avatar: const Icon(Icons.android_rounded, size: 16),
                    label: Text(release.formattedApkSize!),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            const Text(
              'I dati locali e le schede salvate in SQLite verranno mantenuti durante l\'aggiornamento.',
              style: TextStyle(fontSize: 12.5, color: Colors.black87),
            ),
            if (release.releaseNotes.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'Novità della versione:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 6),
              Container(
                width: double.maxFinite,
                constraints: const BoxConstraints(maxHeight: 160),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: SingleChildScrollView(
                  child: Text(
                    release.releaseNotes,
                    style: const TextStyle(fontSize: 12.5, height: 1.35),
                  ),
                ),
              ),
            ],
            if (isBusy) ...[
              const SizedBox(height: 16),
              LinearProgressIndicator(
                value: isInstalling || updateState.totalBytes <= 0
                    ? null
                    : updateState.downloadProgress,
              ),
              const SizedBox(height: 8),
              Text(
                isInstalling
                    ? 'Avvio installazione Android...'
                    : (updateState.totalBytes > 0
                        ? 'Download APK: $pct% (${receivedMb.toStringAsFixed(1)} / ${totalMb.toStringAsFixed(1)} MB)'
                        : 'Download APK in corso (${receivedMb.toStringAsFixed(1)} MB)...'),
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
              ),
            ],
            if (updateState.stage == AppUpdateStage.error &&
                updateState.errorMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.shade300),
                ),
                child: Text(
                  updateState.errorMessage!,
                  style: TextStyle(fontSize: 12, color: Colors.red.shade900),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: isBusy ? null : () => Navigator.of(context).pop(),
          child: const Text('Più tardi'),
        ),
        FilledButton.icon(
          onPressed: isBusy
              ? null
              : () async {
                  final ok = await ref
                      .read(appUpdateControllerProvider.notifier)
                      .downloadAndInstall(release);
                  if (ok && context.mounted) {
                    Navigator.of(context).pop();
                  }
                },
          icon: Icon(
            canDirectInstall
                ? Icons.download_rounded
                : Icons.open_in_new_rounded,
          ),
          label: Text(canDirectInstall ? 'Scarica e installa' : 'Apri Release'),
        ),
      ],
    );
  }
}
