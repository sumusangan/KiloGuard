import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http2/transport.dart' as h2;

import 'tunnel.dart';

/// 两种传输共用同一套区间、长度和断点校验。
class AudioResponse extends StreamView<List<int>> {
  AudioResponse(super.stream, this.statusCode, this.contentLength, this.header);

  factory AudioResponse.http(HttpClientResponse r) =>
      AudioResponse(r, r.statusCode, r.contentLength, r.headers.value);

  final int statusCode;
  final int contentLength;
  final String? Function(String) header;
}

/// 同一播放源的文件头、尾部探测与跳读使用不同的流，取消一个不会关闭其他流。
class AudioTransport {
  AudioTransport(this.uri, this.route, this.scope, {this.connector});

  final Uri uri;
  final String route;
  final String scope;
  final Future<h2.ClientTransportConnection> Function()? connector;
  final _pending = <void Function()>{};
  static final _idle = <(String, String, String), AudioTransport>{};
  (String, String, String) get _key => (uri.host, route, scope);
  Timer? _timer;
  h2.ClientTransportConnection? _client;
  Future<h2.ClientTransportConnection>? _opening;
  bool _closed = false;

  static bool canFallback(Exception error) =>
      error is IOException ||
      error is h2.TransportException ||
      error is TimeoutException;

  static bool supports(Uri uri, String route) =>
      uri.scheme == 'https' &&
      uri.port == 443 &&
      uri.userInfo.isEmpty &&
      const {
        'raw.kiko-play-niptan.one',
        'fast.kiko-play-niptan.one',
      }.contains(uri.host) &&
      RegExp(
        r'^PROXY (127\.0\.0\.1|localhost|\[::1\]):[0-9]+$',
      ).hasMatch(route);

  // 目录显示后只预建 TLS，不发送音频路径或授权头。点击时可以接管正在握手的连接。
  static final _warming = <(String, String, String), AudioTransport>{};
  static Future<void> warm(Uri uri, String route, String scope) async {
    if (!supports(uri, route)) return;
    final pool = AudioTransport(
      uri.replace(query: '', path: '/'),
      route,
      scope,
    );
    final key = pool._key;
    if (_idle.containsKey(key) || _warming.containsKey(key)) return;
    _warming[key] = pool;
    try {
      await (pool._opening = pool._connect());
    } on Exception catch (e) {
      if (!canFallback(e) && e is! ProxyRefused) rethrow;
    } finally {
      if (identical(_warming[key], pool)) {
        _warming.remove(key);
        pool.close();
      }
    }
  }

  static void drainIdle() {
    for (final pool in _warming.values) {
      pool.close(reuse: false);
    }
    _warming.clear();
    for (final pool in _idle.values) {
      pool._discard();
    }
    _idle.clear();
  }

  Future<h2.ClientTransportConnection> _connect() async {
    final warming = _warming[_key];
    if (warming != null && !identical(warming, this)) {
      _warming.remove(_key);
      final client = await warming._opening!;
      if (_closed) {
        warming.close(reuse: false);
        throw const HttpException('音频请求已取消');
      }
      return _client = client;
    }
    final pooled = _idle.remove(_key);
    pooled?._timer?.cancel();
    final old = pooled?._client;
    if (old != null && old.isOpen) return _client = old;
    pooled?._discard();
    final connect = connector;
    final client = connect != null
        ? await connect()
        : h2.ClientTransportConnection.viaSocket(
            await openProxyTunnel(uri.host, route.substring(6)),
            // 默认窗口只有 64 KiB，长往返链路会在每个窗口末尾等确认。
            settings: const h2.ClientSettings(
              streamWindowSize: 4 * 1024 * 1024,
              connectionWindowSize: 8 * 1024 * 1024,
            ),
          );
    if (_closed) {
      unawaited(client.terminate().then<void>((_) {}));
      throw const HttpException('音频连接已取消');
    }
    return _client = client;
  }

  AudioTransport? _alternate;
  bool _first = true;

  // 仅在首次正文迟迟未到时，才用同一代理再试一次。两个响应绝不拼接。
  Future<AudioResponse> open(Map<String, String> headers) {
    if (!_first || headers['range'] != 'bytes=0-') return _open(headers);
    _first = false;
    final result = Completer<AudioResponse>();
    var pending = 0;
    Future<void> attempt(AudioTransport transport) async {
      pending++;
      try {
        final response = await transport._open(headers);
        if (result.isCompleted) {
          await response.listen(null).cancel();
          return;
        }
        if (identical(transport, this)) _alternate?.close(reuse: false);
        result.complete(response);
      } catch (error, stack) {
        if (!result.isCompleted && --pending == 0) {
          result.completeError(error, stack);
        }
      }
    }

    final delay = Timer(const Duration(milliseconds: 1600), () {
      if (_closed || result.isCompleted) return;
      final other = _alternate = AudioTransport(
        uri,
        route,
        scope,
        connector: connector,
      );
      unawaited(attempt(other));
    });
    unawaited(attempt(this));
    return result.future.whenComplete(delay.cancel);
  }

  Future<AudioResponse> _open(Map<String, String> headers) async {
    if (_closed) throw const HttpException('音频连接已关闭');
    final active = _client;
    final client = active != null && active.isOpen
        ? active
        : await (_opening ??= _connect().whenComplete(
            () => _opening = null,
          )).timeout(const Duration(seconds: 6));
    if (_closed) throw const HttpException('音频请求已取消');
    final stream = client.makeRequest([
      h2.Header.ascii(':method', 'GET'),
      h2.Header.ascii(':scheme', 'https'),
      h2.Header.ascii(':authority', uri.host),
      h2.Header(
        ascii.encode(':path'),
        ascii.encode(uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path),
        neverIndexed: true,
      ),
      for (final h in headers.entries)
        h2.Header(
          ascii.encode(h.key.toLowerCase()),
          utf8.encode(h.value),
          neverIndexed: true,
        ),
    ], endStream: true);
    final ready = Completer<AudioResponse>();
    final body = StreamController<List<int>>();
    final meta = <String, String>{};
    int? status;
    late final StreamSubscription<h2.StreamMessage> sub;
    var done = false;
    late final void Function() cancel;
    void stop([Object? error]) {
      if (done) return;
      done = true;
      _pending.remove(cancel);
      if (!ready.isCompleted) {
        ready.completeError(error ?? const HttpException('未收到音频正文'));
      } else if (error != null) {
        body.addError(error);
      }
      unawaited(body.close());
      if (error != null) stream.terminate();
      unawaited(sub.cancel());
    }

    cancel = () => stop(const HttpException('音频流已取消'));
    _pending.add(cancel);
    sub = stream.incomingMessages.listen(
      (m) {
        if (done) return;
        if (m is h2.HeadersStreamMessage && status == null) {
          for (final h in m.headers) {
            meta[ascii.decode(h.name)] = latin1.decode(h.value);
          }
          final code = int.tryParse(meta[':status'] ?? '');
          if (code == null || code < 200) {
            meta.clear();
            return;
          }
          status = code;
          if (code != 200 && code != 206) {
            stop(HttpException('音频响应异常（HTTP $code）'));
          }
        } else if (m is h2.DataStreamMessage && m.bytes.isNotEmpty) {
          if (!ready.isCompleted) {
            final code = status;
            final size = int.tryParse(meta['content-length'] ?? '-1');
            if (code == null || size == null || size < -1) {
              stop(const HttpException('音频响应头无效'));
              return;
            }
            ready.complete(
              AudioResponse(body.stream, code, size, (name) => meta[name]),
            );
            sub.pause();
          }
          body.add(m.bytes);
        }
      },
      onError: (Object error) =>
          stop(HttpException('音频传输中断（${error.runtimeType}）')),
      onDone: () => stop(),
    );
    body.onListen = () => sub.resume();
    body.onPause = () => sub.pause();
    body.onResume = () => sub.resume();
    body.onCancel = cancel;
    return ready.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        cancel();
        throw TimeoutException('等待音频首包超时');
      },
    );
  }

  void close({bool reuse = true}) {
    if (_closed) return;
    _closed = true;
    _alternate?.close(reuse: false);
    _alternate = null;
    for (final cancel in _pending.toList()) {
      cancel();
    }
    if (!reuse || _client?.isOpen != true) {
      _discard();
      return;
    }
    _idle.remove(_key)?._discard();
    if (_idle.length >= 4) _idle.remove(_idle.keys.first)?._discard();
    _idle[_key] = this;
    _timer = Timer(const Duration(minutes: 2), () {
      if (identical(_idle[_key], this)) _idle.remove(_key);
      _discard();
    });
  }

  void _discard() {
    _timer?.cancel();
    final client = _client;
    _client = null;
    if (client != null) unawaited(client.terminate().then<void>((_) {}));
  }
}
