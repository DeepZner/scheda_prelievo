import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../providers/app_update_provider.dart';
import '../providers/prelievi_provider.dart';
import '../widgets/app_update_dialog.dart';
import '../widgets/prelievo_card.dart';
import '../widgets/storico_raggruppato_view.dart';
import '../widgets/sync_refresh_wrapper.dart';
import '../widgets/sync_status_button.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  static bool _startupSyncExecuted = false;
  int _selectedTab = 0; // 0: Storico, 1: Spunta Rientro

  @override
  void initState() {
    super.initState();
    if (!_startupSyncExecuted) {
      _startupSyncExecuted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        eseguiSincronizzazioneConFeedback(context, ref, silent: true);
        ref.read(appUpdateControllerProvider.notifier).checkForUpdates();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final availableRelease =
        ref.watch(appUpdateControllerProvider).availableRelease;

    return Scaffold(
      appBar: AppBar(
        title: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => context.go('/credits'),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Image.asset(
                  'assets/images/app_logo.png',
                  height: 28,
                  width: 28,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    _selectedTab == 0 ? 'Storico Prelievi' : 'Spunta Rientro',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
        centerTitle: false,
        actions: [
          if (availableRelease != null)
            IconButton(
              icon: Badge(
                backgroundColor: Colors.green.shade700,
                child: Icon(
                  Icons.system_update_rounded,
                  color: colorScheme.primary,
                ),
              ),
              tooltip: 'Aggiornamento v${availableRelease.version} disponibile',
              onPressed: () => AppUpdateDialog.show(
                context,
                release: availableRelease,
              ),
            ),
          IconButton(
            icon: const Icon(Icons.info_outline_rounded),
            tooltip: 'Info & Credits',
            onPressed: () => context.go('/credits'),
          ),
          const SyncStatusButton(),
          const SizedBox(width: 8),
        ],
      ),
      body: _selectedTab == 0
          ? const _StoricoTab()
          : const _SpuntaRientroTab(),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedTab == 0 ? 0 : 2,
        onDestinationSelected: (idx) {
          if (idx == 1) {
            context.go('/nuovo-prelievo');
          } else {
            setState(() {
              _selectedTab = (idx == 0) ? 0 : 1;
            });
          }
        },
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.history_outlined),
            selectedIcon: Icon(Icons.history),
            label: 'Storico',
          ),
          NavigationDestination(
            icon: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: colorScheme.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.add_rounded,
                size: 24,
                color: colorScheme.primary,
              ),
            ),
            label: 'Nuovo',
          ),
          const NavigationDestination(
            icon: Icon(Icons.assignment_return_outlined),
            selectedIcon: Icon(Icons.assignment_return),
            label: 'Spunta Rientro',
          ),
        ],
      ),
    );
  }
}

class _SpuntaRientroTab extends ConsumerWidget {
  const _SpuntaRientroTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inAttesaAsync = ref.watch(prelieviInAttesaProvider);

    return inAttesaAsync.when(
      data: (prelieviRaw) {
        // Ordinamento discendente per vista spunta rientro (più recenti in alto)
        final prelievi = [...prelieviRaw]
          ..sort((a, b) => b.dataPrelievo.compareTo(a.dataPrelievo));

        if (prelievi.isEmpty) {
          return SyncRefreshWrapper(
            child: ScrollableEmptyState(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.check_circle_outline_rounded,
                      size: 64,
                      color: Colors.green.shade600,
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Nessun materiale in sospeso!',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Tutti i prelievi effettuati sono rientrati in magazzino.\nTrascina verso il basso per sincronizzare.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return SyncRefreshWrapper(
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            itemCount: prelievi.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      Icon(
                        Icons.arrow_downward_rounded,
                        size: 16,
                        color: Colors.grey.shade600,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Ordinamento discendente (più recenti in alto)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: Colors.grey.shade600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.orange.shade300),
                        ),
                        child: Text(
                          '${prelievi.length} in attesa',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.orange.shade900,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }

              final prelievo = prelievi[index - 1];
              return PrelievoCard(
                prelievo: prelievo,
                onTap: () {
                  context.go('/rientro/${prelievo.id}');
                },
              );
            },
          ),
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, stack) => Center(
        child: Text('Errore: $err'),
      ),
    );
  }
}

class _StoricoTab extends StatelessWidget {
  const _StoricoTab();

  @override
  Widget build(BuildContext context) {
    return const StoricoRaggruppatoView(bottomPadding: 24.0);
  }
}
