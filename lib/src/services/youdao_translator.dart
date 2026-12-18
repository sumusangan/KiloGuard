import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'log_service.dart';

class YoudaoTranslator {
  final Dio _dio = Dio();
  static const String _url = 'https://dict.youdao.com/dicttranslate';
  static final String _key = Platform.environment['YOUDAO_KEY']?.trim() ?? '';
  static bool get configured => _key.isNotEmpty;

  Future<String> translate(
    String text, {
    String? sourceLang,
    String targetLang = 'zh-CHS',
  }) async {
    if (text.isEmpty) return text;
    if (!configured) throw StateError('未配置有道翻译签名');

    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    final sign = _generateSign(timestamp);

    final params = {
      'keyfrom': 'deskdict.main',
      'client': 'deskdict',
      'from': sourceLang ?? 'auto',
      'to': targetLang,
      'keyid': 'deskdict',
      'mysticTime': timestamp,
      'pointParam': 'client,product,mysticTime',
      'sign': sign,
      'domain': '0',
      'useTerm': 'false',
      'noCheckPrivate': 'false',
      'recTerms': '[]',
      'product': 'deskdict',
    };

    try {
      final response = await _dio.post(
        _url,
        queryParameters: params,
        data: FormData.fromMap({'i': text}),
        options: Options(responseType: ResponseType.json),
      );

      if (response.statusCode == 200) {
        final data = response.data;
        if (data != null && data['translateResult'] != null) {
          final results = data['translateResult'] as List;
          final sb = StringBuffer();
          for (var result in results) {
            if (result is List) {
              for (var item in result) {
                if (item['tgt'] != null) {
                  sb.write(item['tgt']);
                }
              }
            }
          }
          return sb.toString();
        }
      }
      return text;
    } catch (e) {
      logOutput('Youdao translation error: $e');
      return text;
    }
  }

  String _generateSign(String timestamp) {
    const client = 'deskdict';
    const product = 'deskdict';
    final str =
        'client=$client&mysticTime=$timestamp&product=$product&key=$_key';
    final bytes = utf8.encode(str);
    final digest = md5.convert(bytes);
    return digest.toString();
  }
}
