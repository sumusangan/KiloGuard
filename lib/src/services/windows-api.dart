import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:ffi/ffi.dart';

import '../utils/server_utils.dart';
import 'proxy_config.dart';
import 'tunnel.dart';

// 只对已知的只读接口启用系统传输。上传、流式下载和可取消请求保留 Dio 原实现。
class WindowsApiAdapter implements HttpClientAdapter {
  WindowsApiAdapter(this.fallback);
  final HttpClientAdapter fallback;
  _Pool? _pool;
  // 只保留一条已收完正文的备用连接。正在读取的请求仍然独占客户端。
  (String, HttpClient)? _idleBackup;
  bool _closed = false;
  static final _readPath = RegExp(
    r'^/api/(auth/me|works|workInfo/[0-9]+|work/[0-9]+|tracks/[0-9]+)$',
  );

  static bool supports(RequestOptions o) {
    final u = o.uri;
    return Platform.isWindows &&
        o.method == 'GET' &&
        o.data == null &&
        o.responseType == ResponseType.json &&
        o.cancelToken == null &&
        u.scheme == 'https' &&
        u.userInfo.isEmpty &&
        u.port == 443 &&
        ServerUtils.preferredHosts.contains(u.host) &&
        _readPath.hasMatch(u.path);
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (_closed) throw StateError('网络服务已关闭');
    if (!supports(options) || requestStream != null || cancelFuture != null) {
      return fallback.fetch(options, requestStream, cancelFuture);
    }
    final uri = options.uri;
    final route = ProxyConfig.findProxyFor(uri);
    if (route != 'DIRECT' && !route.startsWith('PROXY ')) {
      return fallback.fetch(options, null, null);
    }
    final proxy = route == 'DIRECT' ? '' : route.substring(6);
    final identity = '${uri.origin}/$route';
    if (_idleBackup != null && _idleBackup!.$1 != identity) {
      _idleBackup!.$2.close(force: true);
      _idleBackup = null;
    }
    final headers = StringBuffer();
    for (final entry in options.headers.entries) {
      if (entry.value == null || entry.key.toLowerCase() == 'accept-encoding')
        continue;
      final line = '${entry.key}: ${entry.value}';
      if (line.contains(RegExp(r'[\r\n\x00]')))
        throw const FormatException('请求头含非法字符');
      headers.write('$line\r\n');
    }
    var pool = _pool;
    if (pool == null || pool.proxy != proxy || pool.host != uri.host) {
      pool?.retire();
      _pool = pool = _Pool(uri.host, proxy);
    }
    final activePool = pool;
    final session = activePool.session;
    final reusing = session?.isReady ?? false;
    final result = Completer<ResponseBody>();
    final checking = uri.path == '/api/works' &&
        options.headers.containsKey('If-None-Match');
    Timer? stalled;
    void expire(Duration limit) {
      if (result.isCompleted) return;
      // 新请求避开停滞连接。仍在执行的原生调用保留句柄，直至自行结束。
      _discard(activePool);
      result.completeError(DioException.receiveTimeout(
        requestOptions: options,
        timeout: limit,
      ));
    }

    void resetStall() {
      if (!checking || result.isCompleted) return;
      stalled?.cancel();
      const limit = Duration(seconds: 6);
      stalled = Timer(limit, () => expire(limit));
    }

    // 仅已有完整快照的条件请求缩短停滞等待。无缓存首访保留原总时限。
    const total = Duration(seconds: 18);
    final deadline = Timer(total, () => expire(total));
    resetStall();
    final preview =
        options.extra['listingPreview'] as void Function(List<int>)?;
    final port = preview == null && !checking ? null : ReceivePort();
    var delivered = 0;
    Timer? delay;
    late void Function() restartDelay;
    void show(List<int> bytes) {
      if (result.isCompleted || _closed || bytes.length <= delivered) return;
      delivered = bytes.length;
      resetStall();
      if (delay?.isActive ?? false) restartDelay();
      preview?.call(bytes);
    }

    port?.listen((value) => show(value as Uint8List));
    HttpClient? backup;
    var started = false;
    var failures = 0;
    void finish(ResponseBody response) {
      if (!result.isCompleted) result.complete(response);
    }

    void fail(Object error, StackTrace stack) {
      if (result.isCompleted) return;
      if (++failures == 2 ||
          _closed ||
          route != ProxyConfig.findProxyFor(uri)) {
        result.completeError(error, stack);
      }
    }

    Future<void> alternate() async {
      if (started ||
          result.isCompleted ||
          _closed ||
          route != ProxyConfig.findProxyFor(uri))
        return;
      started = true;
      if (session != null) {
        try {
          final response = await _native(
            options, activePool, headers.toString(), port?.sendPort,
          );
          // 冷启动时后备可能比首个握手更快。只淘汰复用后已经停滞的连接。
          if (reusing && !result.isCompleted) _discard(activePool);
          finish(response);
        } catch (error, stack) {
          fail(error, stack);
        }
        return;
      }
      final idle = _idleBackup;
      final client = backup = idle != null && idle.$1 == identity
          ? idle.$2
          : (HttpClient()
              ..idleTimeout = const Duration(seconds: 60)
              ..connectionTimeout = const Duration(seconds: 7)
              ..findProxy = (_) => route);
      if (identical(client, idle?.$2)) _idleBackup = null;
      try {
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        options.headers.forEach((key, value) {
          if (value != null) request.headers.set(key, value);
        });
        final response = await request.close();
        final bytes = BytesBuilder(copy: false);
        var threshold = 12288;
        await for (final part in response) {
          if (bytes.length + part.length > 32 * 1024 * 1024)
            throw const HttpException('响应过大');
          bytes.add(part);
          if (port != null &&
              response.statusCode == 200 &&
              threshold <= 65536 &&
              bytes.length >= threshold) {
            show(bytes.toBytes());
            threshold = bytes.length < 32768
                ? 32768
                : bytes.length < 65536
                ? 65536
                : 65537;
          }
        }
        // 备用连接已先拿到正常结果，不再把下一次请求交给仍在停滞的主连接池。
        if (!_closed && !result.isCompleted &&
            (response.statusCode == 200 || response.statusCode == 304)) {
          _discard(activePool);
        }
        if (!_closed &&
            !result.isCompleted &&
            response.persistentConnection &&
            route == ProxyConfig.findProxyFor(uri) &&
            _idleBackup == null) {
          _idleBackup = (identity, client);
          backup = null;
        }
        finish(
          ResponseBody.fromBytes(
            bytes.takeBytes(),
            response.statusCode,
            headers: {
              'content-type': ['application/json'],
              if (uri.path == '/api/works')
                for (final key in ['etag', 'cache-control'])
                  if (response.headers[key] case final values?) key: values,
            },
          ),
        );
      } catch (error, stack) {
        fail(error, stack);
      } finally {
        if (backup != null) client.close(force: true);
      }
    }

    // 同一地址、同一代理，只有首路卡住或传输失败才另开一次连接。
    // 首页仍在接收新条目时不争抢带宽，连续停滞后才启用备用连接。
    restartDelay = () {
      delay?.cancel();
      // 首次建立代理隧道和 TLS 需要额外往返，避免并发认证与首页都过早重发。
      final opening = !(session == null ? activePool.connected : reusing) &&
          !checking && delivered == 0;
      delay = Timer(Duration(milliseconds: opening ? 3500 : 2200), alternate);
    };
    restartDelay();
    // 备用请求可能退休整个池；并行请求都结束后再关闭底层句柄。
    activePool.users++;
    final primary = session == null
        ? _native(options, activePool, headers.toString(), port?.sendPort)
        : session.get(
            options, port == null ? null : show,
            needed: () => !result.isCompleted && !_closed &&
                route == ProxyConfig.findProxyFor(uri),
          );
    unawaited(
      primary.then(
        (response) {
          activePool.connected = true;
          finish(response);
        },
        onError: (Object error, StackTrace stack) {
          if (session != null && !result.isCompleted) _discard(activePool);
          fail(error, stack);
          return alternate();
        },
      ),
    );
    try {
      return await result.future;
    } finally {
      deadline.cancel();
      stalled?.cancel();
      port?.close();
      delay?.cancel();
      backup?.close(force: true);
      activePool.release();
    }
  }

  void _discard(_Pool pool) {
    if (!identical(_pool, pool)) return;
    _pool = null;
    pool.retire();
  }

  Future<ResponseBody> _native(
    RequestOptions options,
    _Pool pool,
    String headers,
    SendPort? preview,
  ) async {
    final uri = options.uri;
    pool.users++;
    try {
      final handle = await pool.handle;
      if (_closed) throw StateError('网络服务已关闭');
      if (handle == 0) {
        if (pool.session == null) _discard(pool);
        throw DioException.connectionError(
          requestOptions: options,
          reason: 'Windows 网络组件不可用',
        );
      }
      final path = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
      final result = await _read(handle, uri.host, path, headers, preview);
      final (status, bytes, h2, metadata) = result;
      if (status == 0) {
        if (pool.session == null) _discard(pool);
        throw DioException.connectionError(
          requestOptions: options,
          reason: 'Windows 网络读取失败',
        );
      }
      pool.connected = true;
      final response = ResponseBody.fromBytes(
        bytes,
        status,
        headers: {
          'content-type': ['application/json'],
          ...metadata,
        },
      );
      response.extra['protocol'] = h2 == 1 ? 'h2' : 'http/1.1';
      return response;
    } finally {
      pool.release();
    }
  }

  @override
  void close({bool force = false}) {
    if (_closed) return;
    _closed = true;
    _idleBackup?.$2.close(force: true);
    _idleBackup = null;
    _pool?.session?.close();
    _pool?.retire();
    fallback.close(force: force);
  }
}

// 同一代理和主机共享连接池。WinHTTP 按需创建，原生调用结束前保留句柄。
class _Pool {
  _Pool(this.host, this.proxy);
  // 本机 HTTP 代理使用由客户端管理的会话，其余路由沿用系统实现。
  late final ProxySession? session =
      RegExp(r'^(127\.0\.0\.1|localhost|\[::1\]):[0-9]+$').hasMatch(proxy)
          ? ProxySession(host, proxy)
          : null;
  final String host;
  final String proxy;
  Future<int>? _handle;
  Future<int> get handle => _handle ??= _start(proxy);
  bool connected = false;
  int users = 1;
  void retire() => release();
  void release() {
    if (--users == 0) {
      session?.close();
      _handle?.then((h) {
        if (h != 0) _close(h);
      });
    }
  }
}

final _dll = DynamicLibrary.open('winhttp.dll');
final _open = _dll
    .lookupFunction<
      IntPtr Function(
        Pointer<Utf16>,
        Uint32,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Uint32,
      ),
      int Function(Pointer<Utf16>, int, Pointer<Utf16>, Pointer<Utf16>, int)
    >('WinHttpOpen');
final _close = _dll.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
  'WinHttpCloseHandle',
);
final _setTimeouts = _dll
    .lookupFunction<
      Int32 Function(IntPtr, Int32, Int32, Int32, Int32),
      int Function(int, int, int, int, int)
    >('WinHttpSetTimeouts');
final _setOption = _dll
    .lookupFunction<
      Int32 Function(IntPtr, Uint32, Pointer<Void>, Uint32),
      int Function(int, int, Pointer<Void>, int)
    >('WinHttpSetOption');
final _connect = _dll
    .lookupFunction<
      IntPtr Function(IntPtr, Pointer<Utf16>, Uint16, Uint32),
      int Function(int, Pointer<Utf16>, int, int)
    >('WinHttpConnect');
final _openRequest = _dll
    .lookupFunction<
      IntPtr Function(
        IntPtr,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Void>,
        Uint32,
      ),
      int Function(
        int,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Void>,
        int,
      )
    >('WinHttpOpenRequest');
final _sendRequest = _dll
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Pointer<Utf16>,
        Uint32,
        Pointer<Void>,
        Uint32,
        Uint32,
        IntPtr,
      ),
      int Function(int, Pointer<Utf16>, int, Pointer<Void>, int, int, int)
    >('WinHttpSendRequest');
final _receiveResponse = _dll
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Void>),
      int Function(int, Pointer<Void>)
    >('WinHttpReceiveResponse');
final _queryHeaders = _dll
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Uint32,
        Pointer<Utf16>,
        Pointer<Void>,
        Pointer<Uint32>,
        Pointer<Uint32>,
      ),
      int Function(
        int,
        int,
        Pointer<Utf16>,
        Pointer<Void>,
        Pointer<Uint32>,
        Pointer<Uint32>,
      )
    >('WinHttpQueryHeaders');
final _readData = _dll
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Void>, Uint32, Pointer<Uint32>),
      int Function(int, Pointer<Void>, int, Pointer<Uint32>)
    >('WinHttpReadData');
final _queryOption = _dll
    .lookupFunction<
      Int32 Function(IntPtr, Uint32, Pointer<Void>, Pointer<Uint32>),
      int Function(int, int, Pointer<Void>, Pointer<Uint32>)
    >('WinHttpQueryOption');

bool _option(Arena arena, int h, int id, int value) {
  final n = arena<Uint32>()..value = value;
  return _setOption(h, id, n.cast(), 4) != 0;
}

Future<int> _start(String proxy) => Isolate.run(
  () => using((arena) {
    final h = _open(
      nullptr,
      proxy.isEmpty ? 1 : 3,
      proxy.isEmpty ? nullptr : proxy.toNativeUtf16(allocator: arena),
      nullptr,
      0,
    );
    if (h == 0) return 0;
    // 启用 HTTP/2 协商，禁止自动发送 Windows 登录凭据。
    if (!_option(arena, h, 133, 1) ||
        !_option(arena, h, 77, 2) ||
        _setTimeouts(h, 4000, 6000, 6000, 9000) == 0) {
      _close(h);
      return 0;
    }
    // 支持的系统在空闲 30 秒后用 HTTP/2 PING 检查隧道，不额外请求业务数据。
    // 旧系统若不支持此选项，保留原有连接和超时机制。
    _option(arena, h, 164, 30000);
    return h;
  }),
);

typedef _Result = (int, Uint8List, int, Map<String, List<String>>);
Future<_Result> _read(
  int session,
  String host,
  String path,
  String headers,
  SendPort? preview,
) => Isolate.run(
  () => using((arena) {
    final clock = Stopwatch()..start();
    Pointer<Utf16> wide(String s) => s.toNativeUtf16(allocator: arena);
    _Result failure() => (0, Uint8List(0), -1, const {});
    final connection = _connect(session, wide(host), 443, 0);
    if (connection == 0) return failure();
    int request = 0;
    try {
      request = _openRequest(
        connection,
        wide('GET'),
        wide(path),
        nullptr,
        nullptr,
        nullptr,
        0x00800000,
      );
      // 禁用系统 Cookie、重定向和自动认证，沿用应用显式传入的凭据。
      if (request == 0 ||
          !_option(arena, request, 63, 7) ||
          !_option(arena, request, 118, 3))
        return failure();
      if (_sendRequest(
            request,
            wide(headers),
            headers.length,
            nullptr,
            0,
            0,
            0,
          ) ==
          0)
        return failure();
      if (_receiveResponse(request, nullptr) == 0) return failure();
      final size = arena<Uint32>()..value = 4;
      final status = arena<Uint32>();
      if (_queryHeaders(
            request,
            0x20000013,
            nullptr,
            status.cast(),
            size,
            nullptr,
          ) ==
          0)
        return failure();
      final protocol = arena<Uint32>();
      size.value = 4;
      _queryOption(request, 134, protocol.cast(), size);
      // 304 按协议没有正文，无需再等待一次系统读取。
      if (status.value == 304) {
        return (304, Uint8List(0), protocol.value, const <String, List<String>>{});
      }
      final buffer = arena<Uint8>(65536);
      final bytes = BytesBuilder();
      // 首批完整作品到达后即可绘制，不等待后面的标签和封面地址。
      var threshold = preview != null && status.value == 200 ? 12288 : 0;
      while (true) {
        if (clock.elapsedMilliseconds > 16000 ||
            _readData(
                  request,
                  buffer.cast(),
                  threshold == 0 ? 65536 : threshold - bytes.length,
                  size,
                ) ==
                0)
          return failure();
        if (size.value == 0) break;
        if (bytes.length + size.value > 32 * 1024 * 1024) return failure();
        bytes.add(buffer.asTypedList(size.value));
        if (threshold > 0 && bytes.length >= threshold) {
          preview!.send(bytes.toBytes());
          threshold = threshold == 12288
              ? 32768
              : threshold == 32768
              ? 65536
              : 0;
        }
      }
      final metadata = <String, List<String>>{};
      if (status.value == 200 && path.startsWith('/api/works?')) {
        final text = arena<Uint16>(1024);
        for (final (id, name) in [(54, 'etag'), (49, 'cache-control')]) {
          size.value = 2048;
          if (_queryHeaders(request, id, nullptr, text.cast(), size, nullptr) != 0) {
            metadata[name] = [text.cast<Utf16>().toDartString(length: size.value ~/ 2)];
          }
        }
      }
      return (status.value, bytes.takeBytes(), protocol.value, metadata);
    } finally {
      if (request != 0) _close(request);
      _close(connection);
    }
  }),
);
