import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:open_filex/open_filex.dart';
import 'package:scheda_prelievo/data/database/database_helper.dart';
import 'package:scheda_prelievo/data/services/app_update_service.dart';
import 'package:scheda_prelievo/data/services/google_sheets_client.dart';
import 'package:scheda_prelievo/data/services/sync_service.dart';
import 'package:scheda_prelievo/domain/models/prelievo.dart';
import 'package:scheda_prelievo/domain/models/stato_prelievo.dart';
import 'package:scheda_prelievo/presentation/providers/app_update_provider.dart';
import 'package:scheda_prelievo/presentation/providers/prelievi_provider.dart';
import 'package:scheda_prelievo/presentation/providers/sync_provider.dart';
import 'package:scheda_prelievo/presentation/screens/home_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeSyncService extends SyncService {
  int callCount = 0;
  FullSyncResult nextResult;

  _FakeSyncService(this.nextResult);

  @override
  Future<int> getPendingSyncCount() async => 0;

  @override
  Future<FullSyncResult> sincronizzaCompleta([String? urlOverride]) async {
    callCount++;
    return nextResult;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('SyncService.sincronizzaCompleta Unit Tests', () {
    late Database db;
    late DatabaseHelper dbHelper;

    setUp(() async {
      db = await openDatabase(
        inMemoryDatabasePath,
        version: 1,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE ${DatabaseHelper.tableAppSettings} (
              chiave TEXT PRIMARY KEY,
              valore TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE ${DatabaseHelper.tableCatalogo} (
              id_materiale TEXT PRIMARY KEY,
              categoria TEXT NOT NULL,
              nome_oggetto TEXT NOT NULL,
              unita_misura TEXT
            )
          ''');
          await db.execute('''
            CREATE TABLE ${DatabaseHelper.tablePrelievi} (
              id TEXT PRIMARY KEY,
              data_prelievo TEXT NOT NULL,
              luogo_grotta TEXT NOT NULL,
              responsabile TEXT NOT NULL,
              stato TEXT NOT NULL,
              parere TEXT,
              is_synced INTEGER NOT NULL DEFAULT 0,
              data_rientro TEXT,
              operatore_rientro TEXT,
              email_magazzinieri TEXT,
              relazione_testo TEXT,
              relazione_autore TEXT,
              relazione_data TEXT,
              allegato_path TEXT,
              allegato_nome TEXT,
              allegato_drive_url TEXT
            )
          ''');
          await db.execute('''
            CREATE TABLE ${DatabaseHelper.tableDettagliPrelievo} (
              id_dettaglio TEXT PRIMARY KEY,
              prelievo_id TEXT NOT NULL,
              materiale_id TEXT NOT NULL,
              quantita_prelevata INTEGER NOT NULL,
              spunta_rientro INTEGER NOT NULL DEFAULT 0,
              qta_tornata INTEGER,
              note_rientro TEXT,
              is_synced INTEGER NOT NULL DEFAULT 0
            )
          ''');
        },
      );
      dbHelper = DatabaseHelper.withDatabase(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('restituisce notConfigured se URL non configurato', () async {
      final service = SyncService(dbHelper: dbHelper);
      final res = await service.sincronizzaCompleta();
      expect(res.status, FullSyncStatus.notConfigured);
    });

    test('restituisce offline su SocketException lasciando intatti i dati locali', () async {
      await dbHelper.setSetting(
        SyncService.settingGoogleSheetsUrl,
        'https://script.google.com/macros/s/REAL_DEPLOY/exec',
      );
      await db.insert(DatabaseHelper.tablePrelievi, {
        'id': 'local-1',
        'data_prelievo': '2026-12-10T09:00:00.000Z',
        'luogo_grotta': 'Grotta Offline',
        'responsabile': 'Anna Verdi',
        'stato': StatoPrelievo.inAttesa.label,
        'is_synced': 0,
      });

      final offlineClient = GoogleSheetsClient(
        client: MockClient((_) async {
          throw const SocketException('Failed host lookup');
        }),
      );
      final service = SyncService(dbHelper: dbHelper, sheetsClient: offlineClient);

      final res = await service.sincronizzaCompleta();
      expect(res.status, FullSyncStatus.offline);

      final pending = await service.getPendingSyncCount();
      expect(pending, 1);
    });

    test('esegue PUSH prima del PULL e aggiorna catalogo con successo', () async {
      await dbHelper.setSetting(
        SyncService.settingGoogleSheetsUrl,
        'https://script.google.com/macros/s/REAL_DEPLOY/exec',
      );
      await db.insert(DatabaseHelper.tablePrelievi, {
        'id': 'local-unsynced',
        'data_prelievo': '2026-12-10T09:00:00.000Z',
        'luogo_grotta': 'Abisso Bifurto',
        'responsabile': 'Luca Neri',
        'stato': StatoPrelievo.inAttesa.label,
        'is_synced': 0,
      });

      final callOrder = <String>[];
      final mockClient = MockClient((request) async {
        final action = request.url.queryParameters['action'];
        if (request.method == 'GET' && action == 'ping') {
          callOrder.add('ping');
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        if (request.method == 'POST') {
          callOrder.add('push');
          return http.Response(
            jsonEncode({
              'status': 'success',
              'prelievi_synced': 1,
              'dettagli_synced': 0,
            }),
            200,
          );
        }
        if (request.method == 'GET' && action == 'get_prelievi') {
          callOrder.add('pull');
          return http.Response(
            jsonEncode({
              'status': 'success',
              'prelievi': [
                {
                  'id': 'local-unsynced',
                  'data_prelievo': '2026-12-10T09:00:00.000Z',
                  'luogo_grotta': 'Abisso Bifurto',
                  'responsabile': 'Luca Neri',
                  'stato': 'In attesa materiale',
                },
                {
                  'id': 'remote-new',
                  'data_prelievo': '2026-12-11T10:00:00.000Z',
                  'luogo_grotta': 'Grotta Grande del Vento',
                  'responsabile': 'Sara Blu',
                  'stato': 'Materiale rientrato',
                },
              ],
              'dettagli_prelievo': [],
            }),
            200,
          );
        }
        if (request.method == 'GET' && action == 'get_catalogo') {
          callOrder.add('catalogo');
          return http.Response(
            jsonEncode({
              'status': 'success',
              'catalogo': [
                {
                  'id_materiale': 'M1',
                  'categoria': 'Corde',
                  'nome_oggetto': 'Corda 10mm',
                },
              ],
            }),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final service = SyncService(
        dbHelper: dbHelper,
        sheetsClient: GoogleSheetsClient(client: mockClient),
      );

      final res = await service.sincronizzaCompleta();
      expect(res.status, FullSyncStatus.success);
      expect(res.prelieviInviati, 1);
      expect(res.prelieviScaricati, 2);
      expect(res.catalogoAggiornato, 1);
      expect(callOrder, ['ping', 'push', 'pull', 'catalogo']);
      expect(await service.getPendingSyncCount(), 0);
    });

    test('se il PUSH fallisce, il PULL non viene eseguito', () async {
      await dbHelper.setSetting(
        SyncService.settingGoogleSheetsUrl,
        'https://script.google.com/macros/s/REAL_DEPLOY/exec',
      );
      await db.insert(DatabaseHelper.tablePrelievi, {
        'id': 'local-unsynced',
        'data_prelievo': '2026-12-10T09:00:00.000Z',
        'luogo_grotta': 'Grotta Protetta',
        'responsabile': 'Paolo Gialli',
        'stato': StatoPrelievo.inAttesa.label,
        'is_synced': 0,
      });

      var pullCalled = false;
      final mockClient = MockClient((request) async {
        final action = request.url.queryParameters['action'];
        if (action == 'ping') {
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        if (request.method == 'POST') {
          return http.Response('Server Error', 500);
        }
        if (action == 'get_prelievi') {
          pullCalled = true;
        }
        return http.Response('Error', 500);
      });

      final service = SyncService(
        dbHelper: dbHelper,
        sheetsClient: GoogleSheetsClient(client: mockClient),
      );

      final res = await service.sincronizzaCompleta();
      expect(res.status, FullSyncStatus.error);
      expect(pullCalled, isFalse);
      expect(await service.getPendingSyncCount(), 1);
    });
  });

  group('Pull-to-Refresh Widget Tests', () {
    testWidgets('Drag verso il basso su Storico e Spunta Rientro invoca sincronizzaCompleta e mostra SnackBar', (tester) async {
      final fakeSync = _FakeSyncService(
        const FullSyncResult(
          status: FullSyncStatus.success,
          prelieviInviati: 1,
          dettagliInviati: 2,
          prelieviScaricati: 4,
        ),
      );
      final noopUpdate = AppUpdateService(
        client: MockClient((_) async => http.Response('', 404)),
      );

      final samplePrelievo = Prelievo(
        id: 'p1',
        dataPrelievo: DateTime(2026, 12, 1),
        luogoGrotta: 'Pozzo Merro',
        responsabile: 'Mario Rossi',
        stato: StatoPrelievo.inAttesa,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storicoRaggruppatoProvider.overrideWith(
              (ref) => {
                StatoPrelievo.inAttesa: [samplePrelievo],
              },
            ),
            prelieviInAttesaProvider.overrideWith((ref) => [samplePrelievo]),
            syncServiceProvider.overrideWithValue(fakeSync),
            appUpdateServiceProvider.overrideWithValue(noopUpdate),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();
      final baselineCalls = fakeSync.callCount;

      // Slide down su Storico
      await tester.fling(find.byType(ListView), const Offset(0, 320), 1000);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(fakeSync.callCount, baselineCalls + 1);
      expect(
        find.textContaining('Sincronizzato: ↑3 inviati, ↓4 schede ricevute'),
        findsOneWidget,
      );

      // Passa a Spunta Rientro e testa slide down anche lì
      await tester.tap(find.text('Spunta Rientro'));
      await tester.pumpAndSettle();

      await tester.fling(find.byType(ListView), const Offset(0, 320), 1000);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(fakeSync.callCount, baselineCalls + 2);
    });
  });

  group('AppUpdateService Unit Tests', () {
    test('compareVersions confronta correttamente versioni semantiche con prefisso v e build metadata', () {
      expect(AppUpdateService.isNewerVersion('v0.1.5', '0.1.4'), isTrue);
      expect(AppUpdateService.isNewerVersion('0.1.10', '0.1.9'), isTrue);
      expect(AppUpdateService.isNewerVersion('1.0.0', '0.9.9'), isTrue);
      expect(AppUpdateService.isNewerVersion('v0.1.4+6', '0.1.4+5'), isFalse);
      expect(AppUpdateService.isNewerVersion('v0.1.3', '0.1.4'), isFalse);
    });

    test('checkForUpdate individua nuova release e seleziona APK universale', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v0.2.0',
            'html_url': 'https://github.com/DeepZner/scheda_prelievo/releases/tag/v0.2.0',
            'body': '- Pull to refresh\n- Aggiornamento in-app',
            'draft': false,
            'prerelease': false,
            'assets': [
              {
                'name': 'MagazzinoSpeleo-v0.2.0-arm64-v8a.apk',
                'browser_download_url': 'https://example.com/arm64.apk',
                'size': 20971520,
              },
              {
                'name': 'MagazzinoSpeleo-v0.2.0.apk',
                'browser_download_url': 'https://example.com/universal.apk',
                'size': 52428800,
              },
            ],
          }),
          200,
        );
      });

      final service = AppUpdateService(client: mockClient);
      final res = await service.checkForUpdate(currentVersion: '0.1.4');

      expect(res.status, UpdateCheckStatus.updateAvailable);
      expect(res.hasUpdate, isTrue);
      expect(res.release!.version, '0.2.0');
      expect(res.release!.apkDownloadUrl, 'https://example.com/universal.apk');
      expect(res.release!.formattedApkSize, '50.0 MB');
    });

    test('checkForUpdate restituisce upToDate se versione remota uguale e offline su errore di rete', () async {
      final upToDateService = AppUpdateService(
        client: MockClient((_) async => http.Response(
              jsonEncode({'tag_name': 'v0.1.4', 'assets': []}),
              200,
            )),
      );
      final resSame =
          await upToDateService.checkForUpdate(currentVersion: '0.1.4');
      expect(resSame.status, UpdateCheckStatus.upToDate);
      expect(resSame.hasUpdate, isFalse);

      final offlineService = AppUpdateService(
        client: MockClient(
          (_) async => throw const SocketException('Network unreachable'),
        ),
      );
      final resOff =
          await offlineService.checkForUpdate(currentVersion: '0.1.4');
      expect(resOff.status, UpdateCheckStatus.offline);
    });

    test('downloadApk e installApk scaricano lo stream riportando il progresso e avviano installer', () async {
      final tempRoot = await Directory.systemTemp.createTemp('speleo_upd_test_');
      addTearDown(() async {
        if (await tempRoot.exists()) {
          await tempRoot.delete(recursive: true);
        }
      });

      final fakeApkBytes = List<int>.filled(4096, 0x50);
      String? installedPath;

      final mockClient = MockClient.streaming((request, _) async {
        final stream = Stream<List<int>>.fromIterable([
          fakeApkBytes.sublist(0, 2048),
          fakeApkBytes.sublist(2048),
        ]);
        return http.StreamedResponse(
          stream,
          200,
          contentLength: fakeApkBytes.length,
        );
      });

      final service = AppUpdateService(
        client: mockClient,
        tempDirProvider: () async => tempRoot,
        apkInstaller: (path) async {
          installedPath = path;
          return OpenResult(type: ResultType.done, message: 'done');
        },
      );

      const release = AppReleaseInfo(
        version: '0.2.0',
        tagName: 'v0.2.0',
        releaseNotes: 'Test',
        htmlUrl: 'https://github.com/DeepZner/scheda_prelievo/releases/tag/v0.2.0',
        apkDownloadUrl: 'https://example.com/MagazzinoSpeleo-v0.2.0.apk',
        apkFileName: 'MagazzinoSpeleo-v0.2.0.apk',
        apkSizeBytes: 4096,
      );

      final progressSteps = <double>[];
      final file = await service.downloadApk(
        release,
        onProgress: (p, _, _) => progressSteps.add(p),
      );

      expect(await file.exists(), isTrue);
      expect(await file.length(), 4096);
      expect(progressSteps, [0.5, 1.0]);

      final ok = await service.installApk(file);
      expect(ok, isTrue);
      expect(installedPath, file.path);
    });
  });
}
