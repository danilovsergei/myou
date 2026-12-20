import 'dart:convert';
import 'dart:io';

import 'package:myou_server/update_catalog.dart';
import 'package:test/test.dart';

void main() {
  group('UpdateCatalog', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('myou_update_catalog_');
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('returns null when directory has no APKs', () {
      final catalog = UpdateCatalog(binDirs: [tempDir.path]);
      expect(catalog.hasAnyApk(), isFalse);
      expect(
        catalog.selectLatest(baseUrl: 'http://127.0.0.1:8090', target: 'phone', abi: 'arm64-v8a'),
        isNull,
      );
    });

    test('selects arm64 APK for arm64 phone and tv APK for tv or 32-bit ABI, reading sidecar JSON', () async {
      await File('${tempDir.path}/myou-arm64.apk').writeAsBytes([1, 2, 3, 4]);
      await File('${tempDir.path}/.myou-arm64.apk.version.json').writeAsString(
        jsonEncode({
          'version_name': '1.0.0',
          'build_number': '1797574800',
          'git_commit': '27f0ca8',
          'apk': 'myou-arm64.apk',
        }),
      );

      await File('${tempDir.path}/myou-tv.apk').writeAsBytes([5, 6, 7, 8, 9]);
      await File('${tempDir.path}/.myou-tv.apk.version.json').writeAsString(
        jsonEncode({
          'version_name': '1.0.0',
          'build_number': '1797574900',
          'git_commit': 'abc1234',
          'apk': 'myou-tv.apk',
        }),
      );

      final catalog = UpdateCatalog(binDirs: [tempDir.path]);
      expect(catalog.hasAnyApk(), isTrue);

      final phone = catalog.selectLatest(
        baseUrl: 'http://192.168.31.49:8090',
        target: 'phone',
        abi: 'arm64-v8a',
      )!;
      expect(phone.name, 'myou-arm64.apk');
      expect(phone.buildNumber, 1797574800);
      expect(phone.gitCommit, '27f0ca8');
      expect(phone.sizeBytes, 4);
      expect(phone.downloadUrl, 'http://192.168.31.49:8090/download/myou-arm64.apk');

      final tv = catalog.selectLatest(
        baseUrl: 'http://192.168.31.49:8090',
        target: 'tv',
        abi: 'arm64-v8a',
      )!;
      expect(tv.name, 'myou-tv.apk');
      expect(tv.buildNumber, 1797574900);

      // 32-bit phone must NOT be served arm64-only APK or IS_TV=true myou-tv.apk
      final arm32NoUniversal = catalog.selectLatest(
        baseUrl: 'http://192.168.31.49:8090',
        target: 'phone',
        abi: 'armeabi-v7a',
      );
      expect(arm32NoUniversal, isNull);

      await File('${tempDir.path}/myou-universal.apk').writeAsBytes([10, 11]);
      final arm32Phone = catalog.selectLatest(
        baseUrl: 'http://192.168.31.49:8090',
        target: 'phone',
        abi: 'armeabi-v7a',
      )!;
      expect(arm32Phone.name, 'myou-universal.apk');
    });

    test('falls back to file mtime when sidecar JSON is missing', () async {
      await File('${tempDir.path}/myou-universal.apk').writeAsBytes([10, 20]);
      final catalog = UpdateCatalog(binDirs: [tempDir.path]);

      final candidate = catalog.selectLatest(
        baseUrl: 'http://127.0.0.1:8090',
        target: 'phone',
        abi: 'armeabi-v7a',
      )!;
      expect(candidate.name, 'myou-universal.apk');
      expect(candidate.buildNumber, greaterThan(1000000000));
      expect(candidate.gitCommit, '');
    });

    test('resolveDownloadFile rejects path traversal and non-APK files', () async {
      await File('${tempDir.path}/myou-arm64.apk').writeAsBytes([1, 2]);
      await File('${tempDir.path}/secret.txt').writeAsString('nope');
      final catalog = UpdateCatalog(binDirs: [tempDir.path]);

      expect(catalog.resolveDownloadFile('myou-arm64.apk')?.path, endsWith('/myou-arm64.apk'));
      expect(catalog.resolveDownloadFile('../myou-arm64.apk'), isNull);
      expect(catalog.resolveDownloadFile('sub/myou-arm64.apk'), isNull);
      expect(catalog.resolveDownloadFile('secret.txt'), isNull);
      expect(catalog.resolveDownloadFile('missing.apk'), isNull);
    });
  });
}
