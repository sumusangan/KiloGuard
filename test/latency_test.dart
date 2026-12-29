import 'package:kiloguard/src/services/segments.dart';
import 'package:kiloguard/src/services/audio_player_service.dart';
import 'package:kiloguard/src/services/download_service.dart';
import 'package:kiloguard/src/models/download_task.dart';
import 'package:kiloguard/src/services/listing-prefix.dart';
import 'package:kiloguard/src/services/transport.dart';
import 'package:kiloguard/src/models/audio_track.dart';
import 'dart:async';
import 'dart:typed_data';
import 'package:just_audio_media_kit/src/buffering.dart';
import 'package:kiloguard/src/services/caching_stream_audio_source.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:kiloguard/src/services/cache_service.dart';
import 'package:kiloguard/src/services/audio_stream_session.dart';
import 'package:kiloguard/src/services/kikoeru_api_service.dart';
import 'package:kiloguard/src/services/storage_service.dart';
import 'package:kiloguard/src/services/proxy_config.dart';

import 'package:dio/dio.dart';
import 'package:http2/transport.dart' as h2;
import 'package:kiloguard/src/services/tunnel.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kiloguard/src/providers/works_provider.dart';
import 'package:kiloguard/src/services/windows-api.dart';

class _SlowApi extends KikoeruApiService {
  final first = Completer<Map<String, dynamic>>();
  var calls = 0;
  @override
  Future<Map<String, dynamic>> loadListing(
    String key,
    Future<Map<String, dynamic>> Function() fetch,
  ) {
    if (++calls == 1) return first.future;
    return Future.value(_page(2));
  }
}

Map<String, dynamic> _page(int id) => {
  'works': [
    {'id': id, 'title': '测试'},
  ],
  'pagination': {'totalCount': 80, 'currentPage': id, 'pageSize': 40},
};

class _RefreshApi extends KikoeruApiService {
  int calls = 0;
  bool offline = false;
  @override
  Future<Map<String, dynamic>> getWorks({
    int page = 1,
    int pageSize = 40,
    String? order,
    String? sort,
    int? subtitle,
    int? seed,
    Map<String, dynamic>? snapshot,
    void Function(List<int>)? onPreview,
  }) async {
    calls++;
    if (offline) throw const HttpException('校验失败');
    return snapshot ?? {..._page(page), '_listingTag': '"page-$page"'};
  }
}

class _StreamApi extends KikoeruApiService {
  final result = Completer<Map<String, dynamic>>();
  final started = Completer<void>();
  void Function(List<int>)? emit;
  int requests = 0;
  @override
  Future<Map<String, dynamic>> getWorks({
    int page = 1,
    int pageSize = 40,
    String? order,
    String? sort,
    int? subtitle,
    int? seed,
    Map<String, dynamic>? snapshot,
    void Function(List<int>)? onPreview,
  }) {
    emit = onPreview;
    started.complete();
    return result.future;
  }

  @override
  Future<Map<String, dynamic>> getWork(
    int id, {
    bool forceRefresh = false,
  }) async {
    requests++;
    return {'id': id};
  }

  @override
  Future<List<dynamic>> getWorkTracks(
    int id, {
    bool forceRefresh = false,
  }) async {
    requests++;
    return [];
  }
}

void main() {
  for (final mode in [
    '接力',
    '错位',
    '版本变化',
    '忽略范围',
    '交界不同',
    '慢连接',
    '断线',
    '提前结束',
  ]) {
    test('分段下载 $mode 保持连续且取消支路', () async {
      const step = SegmentReader.stride;
      const total = step * 3;
      final main = StreamController<List<int>>();
      final data = Uint8List.fromList(List.generate(total, (i) => i % 251));
      final opened = <int>[];
      var closed = 0;
      final reader = SegmentReader(
        AudioResponse(main.stream, 206, total, (_) => null),
        0,
        total,
        (from, register) async {
          opened.add(from);
          register(() async {
            closed++;
          });
          if (mode == '断线') throw const SocketException('断开');
          final chunk = data.sublist(from);
          if (mode == '交界不同') chunk[0] ^= 1;
          return AudioResponse(
            mode == '慢连接'
                ? StreamController<List<int>>().stream
                : Stream.value(
                    mode == '提前结束' ? chunk.sublist(0, 32768) : chunk,
                  ),
            mode == '忽略范围' ? 200 : 206,
            chunk.length,
            (key) => switch (key) {
              'content-range' =>
                'bytes ${mode == '错位' ? from + 1 : from}-${total - 1}/$total',
              'etag' when mode == '版本变化' => '"other"',
              _ => null,
            },
          );
        },
      );
      main.add(data.sublist(0, step));
      expect(await reader.moveNext(), isTrue);
      expect(opened, [step - 4096, 2 * step - 4096]);
      final out = BytesBuilder()..add(reader.current);
      await Future<void>.delayed(Duration.zero);
      if (mode != '接力') main.add(data.sublist(step));
      unawaited(main.close());
      while (await reader.moveNext()) {
        out.add(reader.current);
      }
      await reader.cancel();
      expect(listEquals(out.takeBytes(), data), isTrue);
      expect(closed, 2);
    });
  }

  test('高码率慢主路扩大预取，低码率维持两条支路，取消释放全部连接', () async {
    final main = StreamController<List<int>>.broadcast();
    final opened = <int>[];
    var closed = 0;
    SegmentReader reader(int seconds) => SegmentReader(
      AudioResponse(main.stream, 206, 16 << 20, (_) => null),
      0,
      16 << 20,
      (from, register) {
        opened.add(from);
        register(() async {
          closed++;
        });
        return Completer<AudioResponse>().future;
      },
      duration: Duration(seconds: seconds),
    );
    final high = reader(60);
    final low = reader(900);
    main.add([1]);
    await high.moveNext();
    await low.moveNext();
    expect(opened.length, 4);
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    main.add([2]);
    await low.moveNext();
    expect(opened.length, 4);
    await high.moveNext();
    expect(opened.length, 9);
    expect(opened.last - opened[7], 2 * SegmentReader.stride);
    await high.cancel();
    await low.cancel();
    await main.close();
    expect(closed, 9);
  });

  test('高码率主路停顿时补齐缺口并校验边界，不等待已卡住的连接', () async {
    const total = 16 << 20;
    final main = StreamController<List<int>>();
    var closed = 0;
    final reader = SegmentReader(
      AudioResponse(main.stream, 206, total, (_) => null),
      0,
      total,
      (from, register) async {
        register(() async {
          closed++;
        });
        if (from != 4096) return Completer<AudioResponse>().future;
        return AudioResponse(
          (StreamController<List<int>>()..add(Uint8List(16384))).stream,
          206,
          total - from,
          (key) =>
              key == 'content-range' ? 'bytes $from-${total - 1}/$total' : null,
        );
      },
      duration: const Duration(seconds: 60),
    );
    main.add(Uint8List(8192));
    expect(await reader.moveNext(), isTrue);
    expect(await reader.moveNext().timeout(const Duration(seconds: 6)), isTrue);
    expect(reader.current.length, 12288);
    await reader.cancel();
    expect(main.hasListener, isFalse);
    expect(closed, 8);
    await main.close();
  });

  test('分段下载中途取消唤醒等待并关闭所有连接', () async {
    final main = StreamController<List<int>>();
    final ready = Completer<AudioResponse>();
    var released = 0;
    const size = SegmentReader.stride * 3;
    final reader = SegmentReader(
      AudioResponse(main.stream, 206, size, (_) => null),
      0,
      size,
      (_, register) {
        register(() async {
          released++;
        });
        return ready.future;
      },
    );
    main.add([1]);
    expect(await reader.moveNext(), isTrue);
    final pending = reader.moveNext();
    await reader.cancel();
    expect(await pending, isFalse);
    expect(released, 2);
    expect(main.hasListener, isFalse);
    ready.completeError(const SocketException('取消建连'));
    await main.close();
  });

  test('首页分块只交付完整作品，标题转义、嵌套标签和截断字符不会串行', () {
    final row = {
      'id': 3,
      'title': r'音乐\"}],[{',
      'tags': [
        {'name': '曲目'},
      ],
    };
    final data = utf8.encode('{"works":[${jsonEncode(row)},{"id":4,"title":"音');
    expect(listingPrefix(data.sublist(0, data.length - 1)), [row]);
    expect(listingPrefix(data.sublist(0, 16)), isEmpty);
    expect(listingPrefix(utf8.encode('{"error":[{"id":1}]}')), isEmpty);
  });

  test('首页未收完时提前显示，失败时不把不完整数据当成整页', () async {
    final api = _StreamApi()..init('partial', 'https://api.asmr-200.com');
    final container = ProviderContainer();
    final provider = StateNotifierProvider<WorksNotifier, WorksState>(
      (ref) => WorksNotifier(api, ref),
    );
    try {
      final task = container.read(provider.notifier).loadWorks(targetPage: 1);
      await api.started.future;
      api.emit!(utf8.encode('{"works":[{"id":12,"title":"测试"},{"id":13'));
      expect(container.read(provider).works.single.id, 12);
      expect(container.read(provider).isLoading, isTrue);
      api.result.completeError(const HttpException('中断'));
      await task;
      expect(container.read(provider).works, isEmpty);
      expect(container.read(provider).error, isNotNull);
      api.emit!(utf8.encode('{"works":[{"id":42,"title":"过期"}'));
      expect(container.read(provider).works, isEmpty);
    } finally {
      container.dispose();
      api.dispose();
    }
  });

  test('预取只允许单个作品，快速划过多项不发起第二批请求', () async {
    final api = _StreamApi()..init('prefetch', 'https://api.asmr-200.com');
    await Future.wait([api.warmWork(1), api.warmWork(2)]);
    await api.warmWork(3);
    expect(api.requests, 2);
    api.init('', 'http://127.0.0.1');
    await api.warmWork(4);
    expect(api.requests, 2);
    api.dispose();
  });

  test('官方接口迟迟不返回时只补一次同代理请求，正常 HTTP 响应不重试', () async {
    final previousMode = ProxyConfig.mode;
    final previousAddress = ProxyConfig.address;
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final adapter = WindowsApiAdapter(_NoNetwork());
    var count = 0;
    final sockets = <Socket>[];
    final second = Completer<void>();
    proxy.listen((socket) async {
      sockets.add(socket);
      try {
        final data = await socket.first;
        expect(
          ascii.decode(data, allowInvalid: true),
          startsWith('CONNECT api.asmr-200.com:443 '),
        );
        count++;
        if (count == 1) {
          await second.future;
        } else if (!second.isCompleted) {
          second.complete();
        }
        socket.write(
          'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
        );
        await socket.flush();
      } on SocketException {
        // 首路完成后客户端会主动断开备用连接。
      } finally {
        socket.destroy();
      }
    });
    try {
      ProxyConfig.mode = ProxyMode.manual;
      ProxyConfig.address = '127.0.0.1:${proxy.port}';
      final r = await adapter
          .fetch(
            RequestOptions(path: 'https://api.asmr-200.com/api/works'),
            null,
            null,
          )
          .timeout(const Duration(seconds: 8));
      expect(r.statusCode, 502);
      expect(count, 2);
    } finally {
      if (!second.isCompleted) second.complete();
      adapter.close();
      for (final s in sockets) {
        s.destroy();
      }
      await proxy.close();
      ProxyConfig.mode = previousMode;
      ProxyConfig.address = previousAddress;
    }
  }, skip: !Platform.isWindows);

  test('系统连接按指定代理建立隧道，换代理后不沿用旧连接', () async {
    final previousMode = ProxyConfig.mode;
    final previousAddress = ProxyConfig.address;
    final tunnels = <int>[];
    final proxies = <ServerSocket>[];
    final adapter = WindowsApiAdapter(_NoNetwork());
    try {
      ProxyConfig.mode = ProxyMode.manual;
      for (var i = 0; i < 2; i++) {
        final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        proxies.add(proxy);
        proxy.listen((socket) async {
          try {
            final bytes = await socket.first;
            final line = ascii.decode(bytes, allowInvalid: true);
            if (line.startsWith('CONNECT api.asmr-200.com:443 ')) {
              tunnels.add(proxy.port);
            }
            socket.write(
              'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
            );
            await socket.flush();
          } on SocketException {
            // 代理请求在本机被拒绝时，对端可能已经关闭连接。
          } finally {
            socket.destroy();
          }
        });
        ProxyConfig.address = '127.0.0.1:${proxy.port}';
        final response = await adapter.fetch(
          RequestOptions(path: 'https://api.asmr-200.com/api/works'),
          null,
          null,
        );
        expect(response.statusCode, 502);
        expect(tunnels.last, proxy.port);
      }
    } finally {
      adapter.close();
      ProxyConfig.mode = previousMode;
      ProxyConfig.address = previousAddress;
      for (final proxy in proxies) {
        await proxy.close();
      }
    }
  }, skip: !Platform.isWindows);

  test('首页只在服务器确认未变化后复用对应的完整快照', () async {
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:${origin.port}'));
    final received = <String?>[];
    var version = 1;
    origin.listen((req) async {
      final tag = req.headers.value('if-none-match');
      received.add(tag);
      final response = req.response;
      final current = 'W/"page-$version"';
      if (tag == current) {
        response.statusCode = 304;
      } else {
        response.headers.set('etag', current);
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode(_page(version)));
      }
      await response.close();
    });
    try {
      final key = CacheService.scope('test', 'a');
      final first = await requestListing(client, {}, null, null);
      await CacheService.saveListing(key, first, CacheService.epoch);
      final disk = await CacheService.readListing(key);
      expect(await requestListing(client, {}, disk, null), same(disk));
      version++;
      final changed = await requestListing(client, {}, disk, null);
      expect(changed['works'][0]['id'], 2);
      final other = await CacheService.readListing(
        CacheService.scope('test', 'b'),
      );
      expect(other, isNull);
      await requestListing(client, {}, other, null);
      await requestListing(client, {}, {
        ...first,
        '_listingTag': 'bad\r\nvalue',
      }, null);
      expect(received, [null, 'W/"page-1"', 'W/"page-1"', null, null]);
    } finally {
      client.close(force: true);
      await origin.close(force: true);
    }
  });

  test('校验遇到十秒无响应时提前报错，后续请求可以正常连接', () async {
    final previousMode = ProxyConfig.mode;
    final previousAddress = ProxyConfig.address;
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final adapter = WindowsApiAdapter(_NoNetwork());
    final sockets = <Socket>[];
    final stalled = Completer<void>();
    var attempts = 0;
    proxy.listen((socket) async {
      sockets.add(socket);
      try {
        await socket.first;
        if (++attempts <= 2) {
          await stalled.future.timeout(
            const Duration(seconds: 10),
            onTimeout: () {},
          );
        }
        socket.write(
          'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
        );
        await socket.flush();
      } on SocketException {
        // 客户端在校验超时后关闭了连接。
      } finally {
        socket.destroy();
      }
    });
    try {
      ProxyConfig.mode = ProxyMode.manual;
      ProxyConfig.address = '127.0.0.1:${proxy.port}';
      final options = RequestOptions(
        path: 'https://api.asmr-200.com/api/works?page=1',
        headers: {'If-None-Match': '"page-1"'},
      );
      final watch = Stopwatch()..start();
      await expectLater(
        adapter.fetch(options, null, null),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            '类型',
            DioExceptionType.receiveTimeout,
          ),
        ),
      );
      expect(watch.elapsedMilliseconds, inInclusiveRange(5600, 9000));
      expect(attempts, 2);
      final next = await adapter.fetch(options, null, null);
      expect(next.statusCode, 502);
      expect(attempts, 3);
    } finally {
      stalled.complete();
      adapter.close();
      ProxyConfig.mode = previousMode;
      ProxyConfig.address = previousAddress;
      for (final s in sockets) {
        s.destroy();
      }
      await proxy.close();
    }
  }, skip: !Platform.isWindows);

  test('同页校验复用模型，失败保留内容并标记错误，翻页和清理后隔离', () async {
    final api = _RefreshApi()..init('check', 'https://api.asmr-200.com');
    final container = ProviderContainer();
    final provider = StateNotifierProvider<WorksNotifier, WorksState>(
      (ref) => WorksNotifier(api, ref),
    );
    final notifier = container.read(provider.notifier);
    try {
      await notifier.refresh();
      final first = container.read(provider).rawWorks;
      expect(first.single.id, 1);
      await notifier.refresh();
      expect(container.read(provider).rawWorks, same(first));
      expect(api.calls, 2);
      api.offline = true;
      await notifier.refresh();
      expect(container.read(provider).error, isNotNull);
      expect(container.read(provider).rawWorks, same(first));
      expect(container.read(provider).isRefreshing, isFalse);
      api.offline = false;
      await CacheService.clean(category: '作品信息');
      await notifier.refresh();
      expect(container.read(provider).rawWorks, isNot(same(first)));
      await notifier.goToPage(2);
      expect(container.read(provider).works.single.id, 2);
      expect(container.read(provider).error, isNull);
    } finally {
      container.dispose();
      api.dispose();
    }
  });

  test('慢首包只补一条同线路请求，首个收到正文的连接独立提供整曲', () async {
    final servers = <h2.ServerTransportConnection>[];
    final transport = AudioTransport(
      Uri.parse('https://raw.kiko-play-niptan.one/clip.mp3'),
      'PROXY 127.0.0.1:7890',
      'test-race',
      connector: () async {
        final up = StreamController<List<int>>();
        final down = StreamController<List<int>>();
        final server = h2.ServerTransportConnection.viaStreams(
          up.stream,
          down.sink,
        );
        servers.add(server);
        final slow = servers.length == 1;
        server.incomingStreams.listen((s) {
          s.incomingMessages.listen((msg) {
            if (msg is! h2.HeadersStreamMessage) return;
            s.sendHeaders([
              h2.Header.ascii(':status', '200'),
              h2.Header.ascii('content-length', '4'),
            ]);
            if (!slow) s.sendData([1, 2, 3, 4], endStream: true);
          });
        });
        return h2.ClientTransportConnection.viaStreams(down.stream, up.sink);
      },
    );
    try {
      final response = await transport.open({'range': 'bytes=0-'});
      expect(await response.expand((c) => c).toList(), [1, 2, 3, 4]);
      expect(servers.length, 2);
    } finally {
      transport.close(reuse: false);
      for (final server in servers) {
        await server.terminate();
      }
    }
  });

  test('音频探测和正文共用 HTTP/2，取消一个区间不截断另一个', () async {
    final outgoing = StreamController<List<int>>();
    final incoming = StreamController<List<int>>();
    final server = h2.ServerTransportConnection.viaStreams(
      outgoing.stream,
      incoming.sink,
    );
    var connects = 0;
    final ranges = <String?>[];
    server.incomingStreams.listen((stream) async {
      await for (final msg in stream.incomingMessages) {
        if (msg is! h2.HeadersStreamMessage) continue;
        final fields = {
          for (final h in msg.headers)
            ascii.decode(h.name): utf8.decode(h.value),
        };
        final range = fields['range'];
        ranges.add(range);
        final tail = range == 'bytes=4-';
        stream.sendHeaders([
          h2.Header.ascii(':status', '206'),
          h2.Header.ascii(
            'content-range',
            tail ? 'bytes 4-7/8' : 'bytes 0-7/8',
          ),
          h2.Header.ascii('content-length', tail ? '4' : '8'),
        ]);
        stream.sendData([1, 2]);
        if (tail) stream.sendData([3, 4], endStream: true);
      }
    });
    final uri = Uri.parse('https://raw.kiko-play-niptan.one/clip.wav');
    const route = 'PROXY 127.0.0.1:7890';
    final client = AudioTransport(
      uri,
      route,
      'test',
      connector: () async {
        connects++;
        return h2.ClientTransportConnection.viaStreams(
          incoming.stream,
          outgoing.sink,
        );
      },
    );
    try {
      expect(AudioTransport.supports(uri, route), isTrue);
      expect(AudioTransport.supports(uri, 'DIRECT'), isFalse);
      expect(
        AudioTransport.supports(uri.replace(host: 'example.org'), route),
        isFalse,
      );
      final responses = await Future.wait([
        client.open({'range': 'bytes=0-'}),
        client.open({'range': 'bytes=4-'}),
      ]);
      expect(await responses.first.first, [1, 2]);
      expect(responses.last.header('content-range'), 'bytes 4-7/8');
      expect(await responses.last.expand((c) => c).toList(), [1, 2, 3, 4]);
      expect(connects, 1);
      expect(ranges, ['bytes=0-', 'bytes=4-']);
    } finally {
      client.close(reuse: false);
      await server.terminate();
    }
  });

  for (final begin in [44, 80]) {
    test('带尾部标签的 PCM WAV（头长 $begin）只读一次正文，缓存保留原文件，跳读仍按原字节定位', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final bytes = Uint8List.fromList(List.generate(32768, (i) => i % 251));
      final stop = begin + 32000;
      final header = ByteData.sublistView(bytes);
      header.setUint32(0, 0x52494646);
      header.setUint32(4, bytes.length - 8, Endian.little);
      header.setUint32(8, 0x57415645);
      if (begin == 80) {
        header.setUint32(12, 0x4a554e4b);
        header.setUint32(16, 28, Endian.little);
      }
      header.setUint32(begin - 32, 0x666d7420);
      header.setUint32(begin - 28, 16, Endian.little);
      header.setUint16(begin - 24, 1, Endian.little);
      header.setUint16(begin - 12, 4, Endian.little);
      header.setUint32(begin - 8, 0x64617461);
      header.setUint32(begin - 4, stop - begin, Endian.little);
      header.setUint32(stop, 0x4c495354);
      header.setUint32(stop + 4, bytes.length - stop - 8, Endian.little);
      var requests = 0;
      final release = Completer<void>();
      server.listen((req) async {
        requests++;
        req.response.bufferOutput = false;
        req.response.contentLength = bytes.length;
        req.response.add(bytes.sublist(0, 4096));
        await req.response.flush();
        await release.future;
        req.response.add(bytes.sublist(4096));
        await req.response.close();
      });
      final source = CachingStreamAudioSource(
        uri: Uri.parse('http://127.0.0.1:${server.port}/clip.wav'),
        hash: '321/77$begin',
      );
      try {
        final first = await source
            .request(0)
            .timeout(const Duration(seconds: 3));
        expect(first.sourceLength, stop);
        final chunk = Uint8List.fromList(
          await first.stream.first.timeout(const Duration(seconds: 3)),
        );
        expect(
          ByteData.sublistView(chunk).getUint32(4, Endian.little),
          stop - 8,
        );
        final reopened = await source
            .request(begin)
            .timeout(const Duration(seconds: 3));
        release.complete();
        expect(reopened.contentLength, stop - begin);
        expect(
          await reopened.stream.expand((c) => c).toList(),
          bytes.sublist(begin, stop),
        );
        final seek = await source.request(7400, 7500);
        expect(
          await seek.stream.expand((c) => c).toList(),
          bytes.sublist(7400, 7500),
        );
        expect(requests, 1);
        final path = await CacheService.getCachedAudioFile('321/77$begin');
        expect(await File(path!).readAsBytes(), bytes);
      } finally {
        if (!release.isCompleted) release.complete();
        await source.disposeStream();
        await server.close(force: true);
      }
    });
  }

  test('流畅音轨与原音缓存隔离，拒绝未知域名，旧版队列仍能还原', () {
    const source = 'https://raw.kiko-play-niptan.one/test.wav';
    const low = 'https://fast.kiko-play-niptan.one/test.m4a';
    const track = AudioTrack(
      id: 'a',
      hash: '1/2',
      title: 'a',
      url: source,
      streamLowQualityUrl: low,
    );
    expect(track.smoothHash, isNot(track.hash));
    expect(
      AudioTrack.fromJson(track.copyWith().toJson()).smoothUri.toString(),
      low,
    );
    final old = track.toJson()..remove('streamLowQualityUrl');
    expect(AudioTrack.fromJson(old).smoothUri, isNull);
    old['streamLowQualityUrl'] = 'https://example.org/test.m4a';
    expect(AudioTrack.fromJson(old).smoothUri, isNull);
  });

  test('并发共用一个 HTTP/2 会话，复用校验并在对端关闭后重建', () async {
    final servers = <h2.ServerTransportConnection>[];
    final requests = <Map<String, String>>[];
    Future<h2.ClientTransportConnection> connect() async {
      final outgoing = StreamController<List<int>>();
      final incoming = StreamController<List<int>>();
      final server = h2.ServerTransportConnection.viaStreams(
        outgoing.stream,
        incoming.sink,
      );
      servers.add(server);
      server.incomingStreams.listen((stream) async {
        await for (final msg in stream.incomingMessages) {
          if (msg is! h2.HeadersStreamMessage) continue;
          final fields = {
            for (final h in msg.headers)
              ascii.decode(h.name): utf8.decode(h.value),
          };
          requests.add(fields);
          if (fields['if-none-match'] == '"v1"') {
            stream.sendHeaders([
              h2.Header.ascii(':status', '304'),
            ], endStream: true);
          } else {
            stream.sendHeaders([
              h2.Header.ascii(':status', '200'),
              h2.Header.ascii('content-encoding', 'gzip'),
              h2.Header.ascii('etag', '"v1"'),
            ]);
            final bytes = gzip.encode(utf8.encode('{"title":"测试"}'));
            stream.sendData(bytes.take(5).toList());
            stream.sendData(bytes.skip(5).toList(), endStream: true);
          }
        }
      });
      return h2.ClientTransportConnection.viaStreams(
        incoming.stream,
        outgoing.sink,
      );
    }

    const host = 'api.asmr-200.com';
    final session = ProxySession(host, '127.0.0.1:7890', connector: connect);
    Future<ResponseBody> fetch(String path, {bool validate = false}) =>
        session.get(
          RequestOptions(
            path: 'https://$host/api/$path',
            headers: {if (validate) 'If-None-Match': '"v1"'},
          ),
          null,
        );
    try {
      // 首次握手期间若后备已返回，不再发送请求，连接仍供后续访问复用。
      await expectLater(
        session.get(
          RequestOptions(path: 'https://$host/api/works'),
          null,
          needed: () => false,
        ),
        throwsA(isA<HttpException>()),
      );
      expect(requests, isEmpty);
      expect(session.isReady, isTrue);
      expect(servers, hasLength(1));
      final both = await Future.wait([
        fetch('works?page=1'),
        fetch('tracks/42'),
      ]);
      expect(servers, hasLength(1));
      for (final response in both) {
        expect(response.statusCode, 200);
        expect(response.headers['etag'], ['"v1"']);
        expect(
          utf8.decode(await response.stream.expand((b) => b).toList()),
          '{"title":"测试"}',
        );
      }
      final validated = await fetch('works?page=1', validate: true);
      expect(validated.statusCode, 304);
      expect(requests.last[':path'], '/api/works?page=1');
      expect(servers, hasLength(1));
      await servers.first.finish();
      await Future<void>.delayed(Duration.zero);
      expect((await fetch('works?page=1')).statusCode, 200);
      expect(servers, hasLength(2));
      expect(requests, hasLength(4));
    } finally {
      session.close();
      for (final server in servers) {
        await server.terminate();
      }
    }
  });

  test('系统传输仅处理官方 HTTPS 只读接口', () {
    const host = 'https://api.asmr-200.com';
    bool supports(String url, {String method = 'GET'}) =>
        WindowsApiAdapter.supports(RequestOptions(path: url, method: method));
    expect(supports('$host/api/work/41?v=2'), Platform.isWindows);
    expect(supports('$host/api/tracks/41'), Platform.isWindows);
    expect(supports('$host/api/auth/me'), Platform.isWindows);
    expect(supports('$host/api/auth/me', method: 'POST'), isFalse);
    expect(supports('$host/api/media/41'), isFalse);
    expect(supports('$host.example.com/api/works'), isFalse);
    expect(supports('http://api.asmr-200.com/api/works'), isFalse);
    expect(supports('$host:8080/api/works'), isFalse);
  });

  test('本地快照可立即翻页，迟到的上一页响应不会覆盖新页', () async {
    final api = _SlowApi()..init('', 'https://api.asmr-200.com');
    final container = ProviderContainer();
    final provider = StateNotifierProvider<WorksNotifier, WorksState>(
      (ref) => WorksNotifier(api, ref),
    );
    final notifier = container.read(provider.notifier);
    final key = CacheService.scope(
      api.sessionScope,
      'all/1/40/release/desc/null',
    );
    await CacheService.saveListing(key, _page(1), CacheService.epoch);
    final ready = Completer<void>();
    container.listen(provider, (_, s) {
      if (s.works.isNotEmpty && !ready.isCompleted) ready.complete();
    });
    final initial = notifier.loadWorks(targetPage: 1);
    try {
      await ready.future.timeout(const Duration(seconds: 3));
      expect(container.read(provider).isLoading, isFalse);
      expect(container.read(provider).isRefreshing, isTrue);
      await notifier.nextPage();
      expect(api.calls, 2);
      api.first.complete(_page(1));
      await initial;
      expect(container.read(provider).works.single.id, 2);
    } finally {
      if (!api.first.isCompleted) api.first.complete(_page(1));
      await initial;
      container.dispose();
      api.dispose();
    }
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  final old = HttpOverrides.current;
  late Directory dir;
  late HttpServer server;
  late KikoeruApiService api;
  final ports = <int>[];
  setUpAll(() async {
    HttpOverrides.global = KiloGuardHttpOverrides();
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('latency-');
    Hive.init(dir.path);
    await StorageService.init();
    await CacheService.initialize(base: dir);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    api = KikoeruApiService()..init('', 'http://127.0.0.1:${server.port}');
    server.listen((req) async {
      ports.add(req.connectionInfo!.remotePort);
      final r = req.response;
      if (req.uri.path == '/no-tag') {
        r.contentLength = 262144;
        r.add(List.filled(262144, 3));
      } else if (req.uri.path.startsWith('/limited/')) {
        r.contentLength = 32768;
        r.add(List.filled(32768, 7));
      } else if (req.uri.path.startsWith('/music')) {
        r.contentLength = 4;
        r.add([1, 2, 3, 4]);
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 450));
        r.headers.contentType = ContentType.json;
        r.write('{"id":1,"title":"test"}');
      }
      await r.close();
    });
  });
  tearDownAll(() async {
    api.dispose();
    await CacheService.close();
    await server.close(force: true);
    await Hive.close();
    await dir.delete(recursive: true);
    HttpOverrides.global = old;
  });

  test('兼容旧版缓存，写入独立文件并按作品失效', () async {
    final prefs = await StorageService.getPrefs();
    final key = 'work_detail_v2_${CacheService.scope("a", "b")}_42';
    final epoch = CacheService.epoch;
    await prefs.setString(
      key,
      jsonEncode([
        DateTime.now().millisecondsSinceEpoch,
        {'id': 42},
      ]),
    );
    expect(await CacheService.readPage<Map>(key), {'id': 42});
    await CacheService.storePage(key, {'id': 42, 'fresh': true}, epoch);
    expect(prefs.containsKey(key), isFalse);
    expect(await CacheService.readPage<Map>(key), {'id': 42, 'fresh': true});
    await CacheService.invalidateWorkDetailCache(42);
    await CacheService.storePage(key, {'id': 42}, epoch);
    expect(await CacheService.readPage<Map>(key), isNull);
  });

  test('无标签 MP3 仅播放流有临时头，跨边界拖动与磁盘原文一致', () async {
    final endpoint = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final all = List<int>.generate(131072, (i) => i % 251);
    all.setAll(0, [255, 251, 228, 68]);
    endpoint.listen((req) async {
      final res = req.response;
      res.headers.set('etag', '"v2"');
      res.headers.contentType = ContentType('audio', 'mpeg');
      res.contentLength = all.length;
      res.add(all);
      await res.close();
    });
    final source = CachingStreamAudioSource(
      uri: Uri.parse('http://127.0.0.1:${endpoint.port}/raw.mp3'),
      hash: '333/999',
    );
    try {
      final initial = await source.request();
      final stream = await initial.stream.expand((c) => c).toList();
      final extra = stream.length - all.length;
      expect(extra, greaterThan(0));
      expect(stream.take(3), ascii.encode('ID3'));
      expect(stream.skip(extra), all);
      expect(initial.contentLength, stream.length);
      for (final (a, b) in [
        (1, 10),
        (extra - 4, extra + 20),
        (extra + 500, extra + 700),
        (stream.length - 128, stream.length),
      ]) {
        final next = await source.request(a, b);
        expect(next.offset, a);
        expect(next.sourceLength, stream.length);
        expect(next.contentLength, b - a);
        expect(
          await next.stream.expand((c) => c).toList(),
          stream.sublist(a, b),
        );
      }
      final path = await CacheService.getCachedAudioFile('333/999');
      expect(await File(path!).readAsBytes(), all);
    } finally {
      await source.disposeStream();
      await endpoint.close(force: true);
    }
  });

  test('MP3 探测尾部后返回开头只请求一次正文，缓存保持逐字节一致', () async {
    final endpoint = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final all = List<int>.generate(196608, (i) => i % 251);
    final requests = <String?>[];
    final release = Completer<void>();
    endpoint.listen((req) async {
      final range = req.headers.value('range');
      requests.add(range);
      final tail = range == 'bytes=196480-';
      final res = req.response;
      res.headers.set('etag', '"v1"');
      res.headers.contentType = ContentType('audio', 'mpeg');
      if (tail) {
        res.statusCode = 206;
        res.headers.set('content-range', 'bytes 196480-196607/196608');
        res.contentLength = 128;
        res.add(all.sublist(196480));
      } else {
        res.contentLength = all.length;
        res.add(all.sublist(0, 16384));
        await res.flush();
        await release.future;
        res.add(all.sublist(16384));
      }
      await res.close();
    });
    final source = CachingStreamAudioSource(
      uri: Uri.parse('http://127.0.0.1:${endpoint.port}/clip.mp3'),
      hash: '321/123',
    );
    try {
      final initial = await source.request();
      expect(await initial.stream.first, isNotEmpty);
      final tail = await source.request(196480);
      expect(await tail.stream.expand((c) => c).toList(), all.sublist(196480));
      final next = await source.request();
      release.complete();
      expect(await next.stream.expand((c) => c).toList(), all);
      expect(requests, [null, 'bytes=196480-']);
      final path = await CacheService.getCachedAudioFile('321/123');
      expect(await File(path!).readAsBytes(), all);
    } finally {
      if (!release.isCompleted) release.complete();
      await source.disposeStream();
      await endpoint.close(force: true);
    }
  });

  test('播放器暂停期间仍写完无标签音轨，恢复后从完成文件连续读回', () async {
    final endpoint = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final all = Uint8List.fromList(
      List.generate(3 * 1024 * 1024, (i) => i % 251),
    );
    var requests = 0;
    final resume = Completer<void>();
    endpoint.listen((req) async {
      requests++;
      final res = req.response;
      res.contentLength = all.length;
      res.bufferOutput = false;
      res.add(all.sublist(0, 32768));
      await res.flush();
      await resume.future;
      res.add(all.sublist(32768));
      await res.close();
    });
    const hash = '498/800';
    final source = CachingStreamAudioSource(
      uri: Uri.parse('http://127.0.0.1:${endpoint.port}/clip.flac'),
      hash: hash,
    );
    final result = BytesBuilder(copy: false);
    final got = Completer<void>();
    final done = Completer<void>();
    late StreamSubscription<List<int>> sub;
    try {
      final data = await source.request();
      sub = data.stream.listen(
        (bytes) {
          result.add(bytes);
          if (!got.isCompleted) {
            sub.pause();
            got.complete();
          }
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        onError: done.completeError,
      );
      await got.future.timeout(const Duration(seconds: 3));
      final count = result.length;
      resume.complete();
      String? saved;
      for (var i = 0; i < 250 && saved == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        saved = await CacheService.getCachedAudioFile(hash);
      }
      expect(saved, isNotNull);
      expect(result.length, count);
      sub.resume();
      await done.future.timeout(const Duration(seconds: 5));
      expect(listEquals(result.takeBytes(), all), isTrue);
      final client = HttpClient();
      try {
        final uri = await source.openPlayerUri();
        final req = await client.getUrl(uri);
        req.headers.set('range', 'bytes=101-302');
        final response = await req.close();
        expect(response.statusCode, 206);
        expect(
          response.headers.value('content-range'),
          'bytes 101-302/${all.length}',
        );
        expect(await response.expand((c) => c).toList(), all.sublist(101, 303));
        final bad = await (await client.getUrl(
          uri.replace(path: '/wrong'),
        )).close();
        expect(bad.statusCode, 404);
        await bad.drain<void>();
      } finally {
        client.close(force: true);
      }
      expect(requests, 1);
    } finally {
      if (!resume.isCompleted) resume.complete();
      await source.disposeStream();
      await endpoint.close(force: true);
    }
  });

  test('落盘后跳回已下载区间不重连，读取中完成缓存也不丢数据', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final all = Uint8List.fromList(
      List.generate(3 * 1024 * 1024, (i) => i % 239),
    );
    final release = Completer<void>();
    var calls = 0;
    server.listen((req) async {
      if (req.headers.value('range') == 'bytes=2300000-') {
        req.response.statusCode = 206;
        req.response.headers.set(
          'content-range',
          'bytes 2300000-${all.length - 1}/${all.length}',
        );
        req.response.contentLength = all.length - 2300000;
        req.response.add(all.sublist(2300000));
        await req.response.close();
        return;
      }
      calls++;
      if (calls > 1) {
        req.response.statusCode = 500;
        await req.response.close();
        return;
      }
      req.response.contentLength = all.length;
      req.response.add(all.sublist(0, 2 * 1024 * 1024));
      await req.response.flush();
      await release.future;
      req.response.add(all.sublist(2 * 1024 * 1024));
      await req.response.close();
    });
    const hash = '498/801';
    final source = CachingStreamAudioSource(
      uri: Uri.parse('http://127.0.0.1:${server.port}/clip.flac'),
      hash: hash,
    );
    try {
      final part = await CacheService.prepareAudioCacheTempFile(hash);
      // 在解码器订阅之前，网络端就应当持续写盘。
      final initial = await source.request();
      for (int i = 0; i < 250 && await part.length() < 1700000; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(await part.length(), greaterThan(1700000));
      expect(await initial.stream.first, isNotEmpty);
      final forward = await source.request(2300000);
      expect(await forward.stream.first, isNotEmpty);
      final probe = await source.request(24, 32);
      expect(await probe.stream.expand((c) => c).toList(), all.sublist(24, 32));
      final span = await source.request(123, 1600000);
      final tail = await source.request(1599990, 1600000);
      final jump = await source.request(512);
      final checks = Future.wait(
        [span, tail].map((item) async {
          final output = BytesBuilder(copy: false);
          await for (final chunk in item.stream) {
            output.add(chunk);
          }
          expect(
            listEquals(output.takeBytes(), all.sublist(item.offset!, 1600000)),
            isTrue,
          );
        }),
      );
      final bytes = BytesBuilder(copy: false);
      await for (final c in jump.stream) {
        if (!release.isCompleted) release.complete();
        bytes.add(c);
      }
      await checks;
      expect(listEquals(bytes.takeBytes(), all.sublist(512)), isTrue);
      expect(calls, 1);
    } finally {
      if (!release.isCompleted) release.complete();
      await source.disposeStream();
      await server.close(force: true);
    }
  });

  test('首次加载和跳读不计卡顿，连续耗尽时延长恢复，稳定后回落', () {
    final policy = BufferPolicy();
    policy.starved();
    expect(policy.seconds, 3);
    for (int i = 1; i <= 5; i++) {
      policy.progress(Duration(seconds: i), Duration(seconds: i), 1);
      policy.starved();
      policy.starved();
      expect(policy.seconds, [5, 8, 12, 12, 12][i - 1]);
    }
    policy.seek(const Duration(seconds: 55));
    policy.starved();
    for (int i = 56; i <= 115; i++) {
      policy.progress(Duration(seconds: i), Duration(seconds: i + 20), 1);
    }
    expect(policy.seconds, 3);
    policy.seek(const Duration(seconds: 5));
    policy.starved();
    expect(policy.seconds, 3);
  });

  test('相关推荐等待当前作品请求，其他作品不受影响', () async {
    var finished = false;
    final detail = api
        .getWork(173, forceRefresh: true)
        .whenComplete(() => finished = true);
    await api.waitForWork(174);
    expect(finished, isFalse);
    await api.waitForWork(173);
    expect(finished, isTrue);
    await detail;
  });

  test('详情并发合并，强制刷新仍到达服务器', () async {
    final n = ports.length;
    await Future.wait(List.generate(8, (_) => api.getWork(1)));
    expect(ports.length - n, 1);
    await api.getWork(1, forceRefresh: true);
    expect(ports.length - n, 2);
  });

  test('同一页面只请求一次，失败后允许重试', () async {
    var calls = 0;
    final gate = Completer<Map<String, dynamic>>();
    final results = List.generate(
      10,
      (_) => api.loadListing('key', () {
        calls++;
        return gate.future;
      }),
    );
    expect(calls, 1);
    gate.completeError(const HttpException('test'));
    await expectLater(Future.wait(results), throwsA(isA<HttpException>()));
    expect(await api.loadListing('key', () async => {'id': 2}), {'id': 2});
  });

  test('慢网络返回前可读列表，账号隔离，清理不复活快照', () async {
    final account = api.sessionScope;
    final epoch = CacheService.epoch;
    final data = {
      'works': [
        {'id': 1, 'title': 'test'},
      ],
      'pagination': {'totalCount': 1},
    };
    await CacheService.saveListing(account, data, epoch);
    final timer = Stopwatch()..start();
    var done = false;
    final request = api
        .getWork(2, forceRefresh: true)
        .whenComplete(() => done = true);
    expect(await CacheService.readListing(account), data);
    final preview = timer.elapsedMilliseconds;
    expect(done, isFalse);
    await request;
    debugPrint('本地列表 ${preview}ms，模拟网络 ${timer.elapsedMilliseconds}ms');
    api.init('different', 'http://127.0.0.1:${server.port}');
    expect(await CacheService.readListing(api.sessionScope), isNull);
    await CacheService.clean(category: '作品信息');
    await CacheService.saveListing(account, data, epoch);
    expect(await CacheService.readListing(account), isNull);
  });

  test('提前预加载仅在本地就绪且未关闭时触发', () {
    bool ready(
      int left,
      int ahead, {
      bool local = false,
      bool early = true,
      int threshold = 10,
    }) => AudioPlayerService.preloadReady(
      remaining: Duration(seconds: left),
      threshold: Duration(seconds: threshold),
      ahead: Duration(seconds: ahead),
      local: local,
      early: early,
    );
    expect(ready(60, 30), isFalse);
    expect(ready(60, 30, local: true), isTrue);
    expect(ready(60, 30, local: true, early: false), isFalse);
    expect(ready(60, 30, local: true, threshold: 0), isFalse);
    expect(ready(8, 3), isFalse);
    expect(ready(8, 6), isTrue);
    expect(ready(2, 2), isTrue);
    expect(ready(0, 0), isFalse);
  });

  test('锁定音频在过期后仍可播放，解锁才自动淘汰', () async {
    const hash = '789001/4242';
    final file = await CacheService.prepareAudioCacheTempFile(hash);
    await file.writeAsBytes([1, 2, 3, 4]);
    expect(
      await CacheService.finalizeAudioCacheFile(hash, expectedSize: 4),
      isTrue,
    );
    final saved = File(file.path.substring(0, file.path.length - 5));
    final old = DateTime.now().subtract(const Duration(days: 90));
    await CacheService.pin(789001, true);
    await saved.setLastModified(old);
    await CacheService.clean();
    expect(await CacheService.getCachedAudioFile(hash), saved.path);
    await CacheService.pin(789001, false);
    await saved.setLastModified(old);
    await CacheService.clean();
    expect(await saved.exists(), isFalse);
  });

  test('定时、暂停和让出带宽期间不发请求，恢复后复用完整缓存', () async {
    final service = DownloadService.instance;
    final folder = await dir.createTemp('scheduled-');
    await StorageService.setString('custom_download_path', folder.path);
    final start = DateTime.now().add(const Duration(hours: 1));
    await service.configure(
      concurrent: 1,
      kib: 128,
      restore: true,
      start: start,
    );
    const hash = '884400/42';
    final before = ports.length;
    final task = await service.addTask(
      workId: 884400,
      workTitle: '样例',
      fileName: 'track.mp3',
      downloadUrl: 'http://127.0.0.1:${server.port}/music/3',
      hash: hash,
    );
    expect(service.tasks.last.status, DownloadStatus.pending);
    await service.pauseTasks([task.id]);
    service.playbackBusy(true);
    await service.configure(concurrent: 2, kib: 0, restore: false);
    expect(service.tasks.last.status, DownloadStatus.paused);
    await service.resumeTasks([task.id]);
    expect(service.tasks.last.status, DownloadStatus.pending);
    final f = await CacheService.prepareAudioCacheTempFile(hash);
    await f.writeAsBytes([1, 2, 3, 4]);
    await CacheService.finalizeAudioCacheFile(hash, expectedSize: 4);
    final done = service.tasksStream.firstWhere(
      (t) =>
          t.last.status == DownloadStatus.completed ||
          t.last.status == DownloadStatus.failed,
    );
    service.playbackBusy(false);
    final result = (await done.timeout(const Duration(seconds: 6))).last;
    expect(result.status, DownloadStatus.completed, reason: result.error);
    expect(result.downloadedBytes, 4);
    expect(ports.length, before);
    expect(StorageService.getInt('transfer_parallel'), 2);
    await service.deleteTask(task.id);
  });
  for (final queued in [false, true]) {
    test(queued ? '暂停释放下载名额，删除不等待连接超时' : '无校验标识时短暂停继续消费同一响应', () async {
      final service = DownloadService.instance;
      final folder = await dir.createTemp('pause-');
      await StorageService.setString('custom_download_path', folder.path);
      await service.configure(concurrent: 1, kib: 128, restore: false);
      final before = ports.length;
      final active = service.tasksStream.firstWhere(
        (ts) => ts.any(
          (t) =>
              t.downloadedBytes > 0 && t.status == DownloadStatus.downloading,
        ),
      );
      final task = await service.addTask(
        workId: 884501,
        workTitle: '测试',
        fileName: 'pause.mp3',
        downloadUrl: 'http://127.0.0.1:${server.port}/no-tag',
        hash: '884501/1',
      );
      await active.timeout(const Duration(seconds: 5));
      if (!queued) {
        await service.addTask(
          workId: 884503,
          workTitle: '同批暂停',
          fileName: 'pending.mp3',
          downloadUrl: 'http://127.0.0.1:${server.port}/limited/3',
          hash: '884503/1',
        );
      }
      await service.pauseTasks(service.tasks.map((t) => t.id));
      final offset = service.tasks.first.downloadedBytes;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(service.tasks.first.downloadedBytes, offset);
      final done = service.tasksStream.firstWhere(
        (ts) => ts.any((t) => t.status == DownloadStatus.completed),
      );
      if (queued) {
        await service.addTask(
          workId: 884502,
          workTitle: '测试',
          fileName: 'other.mp3',
          downloadUrl: 'http://127.0.0.1:${server.port}/limited/2',
          hash: '884502/1',
        );
      } else {
        await service.resumeTasks([task.id]);
      }
      final results = await done.timeout(const Duration(seconds: 6));
      expect(ports.length, before + (queued ? 2 : 1));
      expect(
        results
            .singleWhere((t) => t.status == DownloadStatus.completed)
            .downloadedBytes,
        queued ? 32768 : 262144,
      );
      for (final item in results) {
        await service.deleteTask(item.id);
      }
    });
  }
  test('两部作品共用一个下载名额和限速，定时到点才能开始', () async {
    final service = DownloadService.instance;
    final before = ports.length;
    final statuses = <int>[];
    final sub = service.tasksStream.listen(
      (tasks) => statuses.add(
        tasks.where((t) => t.status == DownloadStatus.downloading).length,
      ),
    );
    addTearDown(sub.cancel);
    await service.configure(
      concurrent: 1,
      kib: 64,
      restore: false,
      start: DateTime.now().add(const Duration(minutes: 1)),
    );
    for (final id in [884411, 884412]) {
      await service.addTask(
        workId: id,
        workTitle: '测试',
        fileName: 'download.mp3',
        downloadUrl: 'http://127.0.0.1:${server.port}/limited/$id',
        hash: '$id/1',
      );
    }
    expect(ports.length, before);
    final sw = Stopwatch()..start();
    final done = service.tasksStream.firstWhere(
      (tasks) =>
          tasks.length == 2 &&
          tasks.every(
            (t) =>
                t.status == DownloadStatus.completed ||
                t.status == DownloadStatus.failed,
          ),
    );
    await service.configure(
      concurrent: 1,
      kib: 64,
      restore: false,
      start: DateTime.now().add(const Duration(milliseconds: 200)),
    );
    final results = await done.timeout(const Duration(seconds: 10));
    expect(results.map((t) => t.downloadedBytes), [32768, 32768]);
    expect(ports.length, before + 2);
    expect(statuses, contains(1));
    expect(statuses, isNot(contains(2)));
    expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(1100));
    for (final t in results) {
      await service.deleteTask(t.id);
    }
    await service.configure(concurrent: 3, kib: 0, restore: false);
  });
  test('连续播放复用空闲连接，代理变化后使用新连接', () async {
    Future<int> play(String scope, int index) async {
      final file = File('${dir.path}/$index.part');
      final session = AudioStreamSession(
        Uri.parse('http://127.0.0.1:${server.port}/music/$index'),
        () => file.create(),
        (n) async {},
        (e) => fail('$e'),
        poolScope: scope,
      );
      try {
        final res = await session.open(null, null, {});
        expect(await res.stream.expand((e) => e).toList(), [1, 2, 3, 4]);
        expect(session.firstByteMs, isNotNull);
        expect(session.receivedBytes, 4);
        expect(session.mediaBytes, 4);
        expect(session.savedBytes, 4);
        expect(session.activeRequests, 0);
        return ports.last;
      } finally {
        await session.close();
      }
    }

    final one = await play('A', 1);
    expect(await play('A', 2), one);
    expect(await play('B', 3), isNot(one));
  });
}

class _NoNetwork implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? data,
    Future<void>? cancel,
  ) async {
    throw DioException.connectionError(
      requestOptions: options,
      reason: '测试中禁止外部连接',
    );
  }

  @override
  void close({bool force = false}) {}
}
