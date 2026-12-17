import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/services/sync_service.dart';
import '../providers/sync_provider.dart';

/// Esegue la sincronizzazione completa e mostra un feedback sintetico.
/// Con [silent] = true (es. all'avvio) non mostra nulla se offline o non configurato.
Future<void> eseguiSincronizzazioneConFeedback(
  BuildContext context,
  WidgetRef ref, {
  bool silent = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final result =
      await ref.read(syncControllerProvider.notifier).sincronizzaCompleta();
  if (result == null || messenger == null) return;

  String? message;
  Color? color;

  switch (result.status) {
    case FullSyncStatus.success:
      if (silent) return;
      message = 'Sincronizzato: ↑${result.totaleInviati} inviati, '
          '↓${result.prelieviScaricati} schede ricevute';
      color = Colors.green.shade800;
      break;
    case FullSyncStatus.offline:
      if (silent) return;
      message = 'Offline: uso i dati locali. Sincronizzerò quando c\'è linea.';
      color = Colors.blueGrey.shade700;
      break;
    case FullSyncStatus.notConfigured:
      if (silent) return;
      message = 'Sincronizzazione non configurata: imposta l\'URL Google Sheets.';
      color = Colors.orange.shade800;
      break;
    case FullSyncStatus.error:
      message = 'Errore sincronizzazione: ${result.errorMessage ?? 'sconosciuto'}';
      color = Colors.red.shade800;
      break;
  }

  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        backgroundColor: color,
        duration: const Duration(seconds: 3),
        content: Text(message),
      ),
    );
}

/// Avvolge una lista scrollabile con lo "slide down" per sincronizzare
/// il database locale con il foglio Google remoto (se c'è linea).
class SyncRefreshWrapper extends ConsumerWidget {
  final Widget child;

  const SyncRefreshWrapper({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return RefreshIndicator(
      onRefresh: () => eseguiSincronizzazioneConFeedback(context, ref),
      child: child,
    );
  }
}

/// Contenitore scrollabile per stati vuoti, così lo slide down funziona anche senza elementi.
class ScrollableEmptyState extends StatelessWidget {
  final Widget child;

  const ScrollableEmptyState({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(child: child),
        ),
      ),
    );
  }
}
