import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiloguard/src/services/update_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('关于页所需授权文件均可从资源包读取', () async {
    for (final file in [
      'LICENSE',
      'NOTICE',
      'COPYING.LESSER',
      'THIRD_PARTY_NOTICES.md',
    ]) {
      expect(await rootBundle.loadString(file), isNotEmpty);
    }
  });
  test('拒绝非仓库路径和空地址', () {
    for (final value in [
      '',
      'https://github.com/a/b',
      'a/b?x',
      'a/..',
      'a/b/c',
    ]) {
      expect(UpdateService.validRepository(value), isFalse);
    }
  });
  test('仅请求指定仓库，按仓库缓存并避免重复请求', () async {
    PackageInfo.setMockInitialValues(
      appName: 'KiloGuard',
      packageName: 'kiloguard',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({});
    final dio = Dio();
    final calls = <String>[];
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          calls.add(options.uri.toString());
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {'tag_name': 'v1.1.0'},
            ),
          );
        },
      ),
    );
    final service = UpdateService(dio: dio);
    final result = await service.checkForUpdates(force: true);
    if (!UpdateService.enabled) {
      expect(result, isNull);
      expect(calls, isEmpty);
      return;
    }
    const repo = UpdateService.repository;
    expect(result?.releaseUrl, 'https://github.com/$repo/releases/latest');
    expect((await service.checkForUpdates())?.latestVersion, '1.1.0');
    expect(calls, ['https://api.github.com/repos/$repo/releases/latest']);
  });
}
