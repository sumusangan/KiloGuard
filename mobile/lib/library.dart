import 'dart:math';
import 'package:dio/dio.dart';

typedef RowData = Map<String, dynamic>;
const defaultHost = 'https://api.asmr-200.com';

class Library {
  final Dio http;
  int availablePages = 1;
  Library(String host, {Dio? client}) : http = client ?? Dio() {
    final uri = Uri.tryParse(host.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !['', '/'].contains(uri.path)) {
      throw const FormatException('请输入 HTTPS 服务根地址');
    }
    http.options = BaseOptions(
      baseUrl: uri.origin,
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 20),
      followRedirects: false,
      headers: uri.origin == defaultHost
          ? {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Mobile Safari/537.36',
              'Referer': 'https://www.asmr.one/',
              'Origin': 'https://www.asmr.one',
            }
          : null,
    );
  }
  Future<void> login(String name, String password) async {
    final r = await http.post(
      '/api/auth/me',
      data: {'name': name, 'password': password},
    );
    final token = r.data is Map ? r.data['token'] : null;
    if (token is! String || token.isEmpty) {
      throw const FormatException('登录失败，请检查账户信息');
    }
    http.options.headers['Authorization'] = 'Bearer $token';
  }

  Future<List<RowData>> works(
    String keyword,
    int page, {
    String order = 'release',
    String sort = 'desc',
    int seed = 0,
    CancelToken? token,
  }) async {
    final random = order == 'random';
    final count = keyword.isEmpty ? availablePages : 1;
    final remotePage = random ? 1 + (seed + page - 1) % count : page;
    final path = keyword.isEmpty
        ? 'works'
        : 'search/${Uri.encodeComponent(keyword)}';
    final r = await http.get(
      '/api/$path',
      cancelToken: token,
      queryParameters: {
        'page': random && keyword.isEmpty ? remotePage : page,
        'pageSize': 12,
        'sort': sort,
        'order': random ? 'release' : order,
      },
    );
    final data = r.data;
    if (data is! Map || data['works'] is! List) {
      throw const FormatException('服务未返回作品列表');
    }
    final pagination = data['pagination'];
    if (keyword.isEmpty &&
        !random &&
        pagination is Map &&
        pagination['totalCount'] is int) {
      availablePages = max(1, (pagination['totalCount'] as int) ~/ 12);
    }
    final rows = (data['works'] as List)
        .whereType<RowData>()
        .where((w) => int.tryParse(w['id'].toString()) != null)
        .toList();
    if (random) rows.shuffle(Random(seed + page));
    return rows;
  }

  Future<List<Track>> tracks(int id) async {
    final r = await http.get(
      '/api/tracks/$id',
      queryParameters: http.options.baseUrl == defaultHost ? {'v': 2} : null,
    );
    if (r.data is! List) throw const FormatException('服务未返回音轨');
    final files = <CaptionFile>[];
    final tracks = flatten(
      r.data,
      Uri.parse(http.options.baseUrl),
      '',
      files,
    ).toList();
    for (final t in tracks) {
      t.captions = files;
    }
    return tracks;
  }
}

class CaptionFile {
  final String name, folder;
  final Uri url;
  CaptionFile(this.name, this.folder, this.url);
}

class Track {
  List<CaptionFile> captions = const [];
  final String name, folder;
  final Uri url;
  final Uri? low;
  final num? bytes, seconds;
  Track(this.name, this.folder, this.url, this.low, {this.bytes, this.seconds});
}

Iterable<Track> flatten(
  List nodes,
  Uri base, [
  String folder = '',
  List<CaptionFile>? files,
]) sync* {
  Uri? link(dynamic value) {
    if (value is! String || value.isEmpty) return null;
    final raw = Uri.tryParse(value);
    if (raw == null) return null;
    final uri = base.resolveUri(raw);
    return uri.scheme == 'https' && uri.host.isNotEmpty && uri.userInfo.isEmpty
        ? uri
        : null;
  }

  for (final f in nodes.whereType<RowData>()) {
    final name = f['title']?.toString() ?? '未命名';
    if (f['children'] is List) {
      yield* flatten(
        f['children'],
        base,
        folder.isEmpty ? name : '$folder / $name',
        files,
      );
    } else if (RegExp(
      r'\.(srt|lrc|vtt)$',
      caseSensitive: false,
    ).hasMatch(name)) {
      final url = link(f['mediaStreamUrl']) ?? link(f['mediaDownloadUrl']);
      if (url != null) files?.add(CaptionFile(name, folder, url));
    } else if (f['type'] == 'audio' ||
        RegExp(
          r'\.(mp3|wav|flac|ogg|opus|m4a|aac)$',
          caseSensitive: false,
        ).hasMatch(name)) {
      final url = link(f['mediaStreamUrl']) ?? link(f['mediaDownloadUrl']);
      if (url != null) {
        yield Track(
          name,
          folder,
          url,
          link(f['streamLowQualityUrl']),
          bytes: num.tryParse('${f['size']}'),
          seconds: num.tryParse('${f['duration']}'),
        );
      }
    }
  }
}
