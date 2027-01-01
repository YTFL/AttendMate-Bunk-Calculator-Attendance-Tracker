import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:attendmate/services/update_service.dart';

class _FakePathProvider extends PathProviderPlatform {
  final String tempPath;
  final String docsPath;
  _FakePathProvider(this.tempPath, this.docsPath);

  @override
  Future<String?> getTemporaryPath() async => tempPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory docsDir;
  final service = UpdateService();

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('attendmate_cache_test_');
    docsDir = await Directory.systemTemp.createTemp('attendmate_docs_test_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path, docsDir.path);
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
    if (await docsDir.exists()) await docsDir.delete(recursive: true);
  });

  test('getDownloadedAPK returns null when no APK or version mismatch', () async {
    expect(await service.getDownloadedAPK('2.4.1'), isNull);

    final apk = File('${tempDir.path}/attendmate-update.apk');
    await apk.writeAsBytes([1, 2, 3, 4]);
    SharedPreferences.setMockInitialValues({'downloaded_apk_version': '2.4.0'});

    // Stale version must NOT be reused for 2.4.1
    expect(await service.getDownloadedAPK('2.4.1'), isNull);
    // Matching version IS reused
    final hit = await service.getDownloadedAPK('2.4.0');
    expect(hit, isNotNull);
    expect(hit!.path, equals(apk.path));
  });

  test('downloadAPK reuses cached APK in cacheDir and never touches docsDir', () async {
    final apk = File('${tempDir.path}/attendmate-update.apk');
    await apk.writeAsBytes([10, 20, 30, 40]);
    SharedPreferences.setMockInitialValues({'downloaded_apk_version': '2.4.1'});

    double? reportedProgress;
    final result = await service.downloadAPK(
      '2.4.1',
      onProgress: (p) => reportedProgress = p,
    );

    expect(result, isNotNull);
    expect(result!.path, startsWith(tempDir.path));
    expect(reportedProgress, equals(1.0));
    expect(File('${docsDir.path}/attendmate-update.apk').existsSync(), isFalse);
  });

  test('deleteDownloadedAPK removes file and clears saved version', () async {
    final apk = File('${tempDir.path}/attendmate-update.apk');
    await apk.writeAsBytes([1, 2, 3, 4]);
    SharedPreferences.setMockInitialValues({'downloaded_apk_version': '2.4.1'});

    await service.deleteDownloadedAPK();

    expect(apk.existsSync(), isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('downloaded_apk_version'), isNull);
  });
}
