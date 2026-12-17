import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/services/app_update_service.dart';
import '../screens/credits_screen.dart';

final appUpdateServiceProvider = Provider<AppUpdateService>((ref) {
  return AppUpdateService();
});

enum AppUpdateStage {
  idle,
  checking,
  downloading,
  installing,
  error,
}

@immutable
class AppUpdateState {
  final AppUpdateStage stage;
  final UpdateCheckResult? lastCheck;
  final double downloadProgress;
  final int receivedBytes;
  final int totalBytes;
  final String? errorMessage;

  const AppUpdateState({
    this.stage = AppUpdateStage.idle,
    this.lastCheck,
    this.downloadProgress = 0.0,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.errorMessage,
  });

  bool get hasAvailableUpdate => lastCheck?.hasUpdate ?? false;
  AppReleaseInfo? get availableRelease =>
      hasAvailableUpdate ? lastCheck?.release : null;

  AppUpdateState copyWith({
    AppUpdateStage? stage,
    UpdateCheckResult? lastCheck,
    double? downloadProgress,
    int? receivedBytes,
    int? totalBytes,
    String? errorMessage,
    bool clearError = false,
  }) {
    return AppUpdateState(
      stage: stage ?? this.stage,
      lastCheck: lastCheck ?? this.lastCheck,
      downloadProgress: downloadProgress ?? this.downloadProgress,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class AppUpdateController extends StateNotifier<AppUpdateState> {
  final Ref _ref;

  AppUpdateController(this._ref) : super(const AppUpdateState());

  Future<UpdateCheckResult> checkForUpdates({String? currentVersion}) async {
    if (state.stage == AppUpdateStage.checking ||
        state.stage == AppUpdateStage.downloading) {
      return state.lastCheck ??
          UpdateCheckResult(
            status: UpdateCheckStatus.upToDate,
            currentVersion: currentVersion ?? CreditsScreen.appVersion,
          );
    }

    state = state.copyWith(stage: AppUpdateStage.checking, clearError: true);
    final service = _ref.read(appUpdateServiceProvider);
    final result = await service.checkForUpdate(
      currentVersion: currentVersion ?? CreditsScreen.appVersion,
    );

    if (mounted) {
      state = state.copyWith(
        stage: result.status == UpdateCheckStatus.error
            ? AppUpdateStage.error
            : AppUpdateStage.idle,
        lastCheck: result,
        errorMessage: result.errorMessage,
      );
    }
    return result;
  }

  /// Scarica l'APK (su Android) e apre il package installer di sistema.
  /// Su piattaforme non-Android o se l'APK non è allegato, apre la pagina GitHub Release.
  Future<bool> downloadAndInstall(AppReleaseInfo release) async {
    final service = _ref.read(appUpdateServiceProvider);

    final isAndroid = !kIsWeb && Platform.isAndroid;
    if (!isAndroid || release.apkDownloadUrl == null) {
      return service.openReleasePage(release);
    }

    state = state.copyWith(
      stage: AppUpdateStage.downloading,
      downloadProgress: 0.0,
      receivedBytes: 0,
      totalBytes: release.apkSizeBytes ?? 0,
      clearError: true,
    );

    try {
      final apkFile = await service.downloadApk(
        release,
        onProgress: (progress, received, total) {
          if (!mounted) return;
          state = state.copyWith(
            downloadProgress: progress,
            receivedBytes: received,
            totalBytes: total,
          );
        },
      );

      if (!mounted) return false;
      state = state.copyWith(
        stage: AppUpdateStage.installing,
        downloadProgress: 1.0,
      );

      final launched = await service.installApk(apkFile);
      if (!mounted) return launched;

      if (!launched) {
        // Fallback alla pagina web della release se il permesso installazione è stato negato
        await service.openReleasePage(release);
      }

      state = state.copyWith(stage: AppUpdateStage.idle);
      return true;
    } catch (e) {
      if (mounted) {
        state = state.copyWith(
          stage: AppUpdateStage.error,
          errorMessage: 'Download fallito: $e',
        );
      }
      return false;
    }
  }
}

final appUpdateControllerProvider =
    StateNotifierProvider<AppUpdateController, AppUpdateState>((ref) {
  return AppUpdateController(ref);
});
