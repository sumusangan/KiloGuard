import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'log_service.dart';

class MicrosoftTranslator {
  final Dio _dio = Dio();
  static const String _apiEndpoint = 'api.cognitive.microsofttranslator.com';
  static const String _apiVersion = '3.0';

  // 仅从运行环境读取，凭据不进入源码或编译产物。
  static final List<int> _privateKey = _readKey();
  static bool get configured => _privateKey.isNotEmpty;
  static List<int> _readKey() {
    final encoded = Platform.environment['KILOGUARD_MICROSOFT_KEY_BASE64'];
    if (encoded == null || encoded.trim().isEmpty) return const [];
    try {
      return base64Decode(encoded.trim());
    } on FormatException {
      return const [];
    }
  }

  Future<String> translate(
    String text, {
    String? sourceLang,
    String targetLang = 'zh-Hans',
  }) async {
    if (text.isEmpty) return text;
    if (!configured) throw StateError('未配置微软翻译签名');

    final from = sourceLang != null ? '&from=$sourceLang' : '';

    // Construct URL path and query for signature
    // Python: url = "{}/translate?api-version={}&to={}".format(_apiEndpoint, _apiVersion, self.tgtlang)
    final urlPath =
        '$_apiEndpoint/translate?api-version=$_apiVersion&to=$targetLang$from';

    final signature = _getSignature(urlPath);

    try {
      final response = await _dio.post(
        'https://$urlPath',
        data: [
          {'Text': text},
        ],
        options: Options(
          headers: {
            'X-MT-Signature': signature,
            'Content-Type': 'application/json',
          },
          responseType: ResponseType.json,
        ),
      );

      if (response.statusCode == 200) {
        final data = response.data;
        if (data is List && data.isNotEmpty) {
          final first = data[0];
          if (first is Map && first['translations'] is List) {
            final translations = first['translations'] as List;
            if (translations.isNotEmpty) {
              return translations[0]['text'] ?? text;
            }
          }
        }
      }
      return text;
    } catch (e) {
      logOutput('Microsoft translation error: $e');
      return text;
    }
  }

  String _getSignature(String url) {
    final guid = _generateGuid();
    final dateTime = HttpDate.format(DateTime.now().toUtc());

    // Python: escaped_url = quote(url, safe="")
    final escapedUrl = Uri.encodeComponent(url);

    final bytesStr = utf8.encode(
      'MSTranslatorAndroidApp$escapedUrl$dateTime$guid'.toLowerCase(),
    );

    final hmacSha256 = Hmac(sha256, _privateKey);
    final digest = hmacSha256.convert(bytesStr);
    final hash = base64.encode(digest.bytes);

    return 'MSTranslatorAndroidApp::$hash::$dateTime::$guid';
  }

  String _generateGuid() {
    final random = Random();
    final buffer = StringBuffer();
    for (var i = 0; i < 32; i++) {
      buffer.write(random.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }
}
