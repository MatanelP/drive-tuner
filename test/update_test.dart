import 'dart:io';

import 'package:drive_tuner/src/controllers/controllers.dart';
import 'package:drive_tuner/src/data/store.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:drive_tuner/src/net/downloader.dart';
import 'package:drive_tuner/src/platform/gateways.dart';
import 'package:drive_tuner/src/theme/theme.dart';
import 'package:drive_tuner/src/ui/update_sheet.dart';
import 'package:drive_tuner/src/update/updater.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

const _digest =
    '03acb16e19da7272f08e266a6fda58a4d8c6307545b2b465479159fe80355861';

String _releaseJson(String version) =>
    '''
{
  "tag_name": "v$version",
  "name": "DriveTuner $version",
  "body": "Background export and secure updates.",
  "draft": false,
  "prerelease": false,
  "published_at": "2026-08-02T12:00:00Z",
  "assets": [
    {
      "name": "DriveTuner-v$version-arm64.apk",
      "browser_download_url": "https://example.test/DriveTuner-v$version-arm64.apk",
      "size": 19447358,
      "digest": "sha256:$_digest"
    }
  ]
}
''';

class _UpdateDownloader extends Downloader {
  _UpdateDownloader(this.response);

  String response;
  int fetchCalls = 0;
  int downloadCalls = 0;

  @override
  Future<String> fetchTextWithHeaders(
    Uri url, {
    int maxBytes = 8 * 1024 * 1024,
    Map<String, String> headers = const {},
  }) async {
    fetchCalls++;
    return response;
  }

  @override
  Future<void> download(
    Uri url,
    String destPath, {
    DownloadHandle? handle,
    Map<String, String> headers = const {},
    void Function(double fraction, int receivedBytes, int? totalBytes)?
    onProgress,
  }) async {
    downloadCalls++;
    if (handle?.isCancelled ?? false) throw DownloadCancelled();
    File(destPath).writeAsBytesSync(List<int>.filled(1024, 7));
    onProgress?.call(1, 1024, 1024);
  }
}

class _MemoryStore extends JsonStore {
  _MemoryStore() : super(Directory.systemTemp);

  final Map<String, Object> values = {};

  @override
  Future<dynamic> read(String name) async => values[name];

  @override
  Future<void> write(String name, Object data) async {
    values[name] = data;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('semantic versions compare numerically', () {
    expect(compareVersions('1.10.0', '1.9.9'), greaterThan(0));
    expect(compareVersions('v1.2.0', '1.2.0+4'), 0);
    expect(compareVersions('1.1.9', '1.2.0'), lessThan(0));
  });

  test(
    'checks stable release once per day and supports manual refresh',
    () async {
      final dir = await Directory.systemTemp.createTemp('dt_update_check');
      addTearDown(() => dir.delete(recursive: true));
      final downloader = _UpdateDownloader(_releaseJson('1.2.0'));
      final system = FakeSystem();
      final updates = UpdateController(
        store: JsonStore(Directory('${dir.path}/state')),
        downloader: downloader,
        activity: ActivityController(system),
        system: system,
        cacheDir: dir.path,
      );

      await updates.check();

      expect(updates.phase, UpdatePhase.available);
      expect(updates.release?.version, '1.2.0');
      expect(updates.shouldPrompt, isTrue);
      expect(downloader.fetchCalls, 1);

      await updates.check();
      expect(downloader.fetchCalls, 1);
      await updates.check(manual: true);
      expect(downloader.fetchCalls, 2);

      await updates.defer();
      expect(updates.shouldPrompt, isFalse);
    },
  );

  test(
    'download enters Activity, validates, and requests install permission',
    () async {
      final dir = await Directory.systemTemp.createTemp('dt_update_download');
      addTearDown(() => dir.delete(recursive: true));
      final downloader = _UpdateDownloader(_releaseJson('1.2.0'));
      final system = FakeSystem()..installPermission = false;
      final activity = ActivityController(system);
      final updates = UpdateController(
        store: JsonStore(Directory('${dir.path}/state')),
        downloader: downloader,
        activity: activity,
        system: system,
        cacheDir: dir.path,
      );
      await updates.check(manual: true);

      await updates.download();

      expect(updates.phase, UpdatePhase.verified);
      expect(activity.tasks.single.state, AppTaskState.done);
      expect(activity.tasks.single.progress, 1);
      expect(File(updates.verifiedApkPath!).existsSync(), isTrue);

      await updates.install();
      expect(updates.phase, UpdatePhase.permissionRequired);
      await updates.openInstallPermissionSettings();
      expect(system.permissionSettingsCalls, 1);
      system.installPermission = true;
      await updates.resumeInstallAfterPermission();
      expect(updates.phase, UpdatePhase.installing);
      expect(system.installCalls, 1);

      await updates.resumeInstallAfterPermission();
      expect(updates.phase, UpdatePhase.verified);
      expect(updates.error, contains('not installed'));
    },
  );

  testWidgets('update sheet explains builds ahead of GitHub', (tester) async {
    final system = FakeSystem()
      ..packageInfo = const AppPackageInfo(
        versionName: '1.2.0',
        versionCode: 4,
      );
    final updates = UpdateController(
      store: _MemoryStore(),
      downloader: _UpdateDownloader(_releaseJson('1.1.1')),
      activity: ActivityController(system),
      system: system,
      cacheDir: '/tmp',
    );
    await tester.runAsync(() => updates.check(manual: true));

    expect(updates.phase, UpdatePhase.upToDate);
    expect(updates.isNewerThanLatestRelease, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => showUpdateSheet(context, updates),
              child: const Text('Review update'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Review update'));
    await tester.pumpAndSettle();

    expect(find.text('DriveTuner 1.2.0'), findsOneWidget);
    expect(
      find.text(
        'This build is newer than the latest published release (1.1.1).',
      ),
      findsOneWidget,
    );
    expect(find.text('DriveTuner 1.1.1'), findsNothing);
    expect(find.text('Background export and secure updates.'), findsNothing);
    expect(find.text('Check again'), findsOneWidget);
  });

  testWidgets('update sheet handles review, download, and permission UI', (
    tester,
  ) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('dt_update_ui'),
    ))!;
    addTearDown(() => dir.delete(recursive: true));
    final system = FakeSystem()..installPermission = false;
    final updates = UpdateController(
      store: _MemoryStore(),
      downloader: _UpdateDownloader(_releaseJson('1.2.0')),
      activity: ActivityController(system),
      system: system,
      cacheDir: dir.path,
    );
    await tester.runAsync(() => updates.check(manual: true));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => showUpdateSheet(context, updates),
              child: const Text('Review update'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Review update'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('DriveTuner 1.2.0'), findsOneWidget);
    expect(find.text('Background export and secure updates.'), findsOneWidget);
    expect(find.text('Download update'), findsOneWidget);

    await tester.drag(
      find.byType(SingleChildScrollView).first,
      const Offset(0, -500),
    );
    await tester.pump();
    await tester.tap(find.text('Download update'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Install'), findsOneWidget);

    await tester.tap(find.text('Install'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Open settings'), findsOneWidget);
    expect(find.textContaining('system installer'), findsOneWidget);

    await tester.tap(find.text('Open settings'));
    await tester.pump();
    expect(system.permissionSettingsCalls, 1);
  });
}
