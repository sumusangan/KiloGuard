import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:http2/transport.dart' as h2;

class ProxyRefused implements Exception {
  const ProxyRefused(this.status);
  final int status;
}

// 代理只接收 CONNECT。完成系统证书验证、协商 h2 后才发送业务请求头。
Future<SecureSocket> openProxyTunnel(String host, String proxy) async {
  final address = Uri.parse('http://$proxy');
  final socket = await Socket.connect(
    address.host,
    address.port,
    timeout: const Duration(seconds: 5),
  );
  final ready = Completer<void>();
  final bytes = <int>[];
  late StreamSubscription<List<int>> input;
  void fail(Object error) {
    if (!ready.isCompleted) ready.completeError(error);
  }

  try {
    input = socket.listen(
      (chunk) {
        bytes.addAll(chunk);
        if (bytes.length > 16384) {
          fail(const HttpException('代理响应头过长'));
          return;
        }
        final text = latin1.decode(bytes);
        if (!text.contains('\r\n\r\n')) return;
        input.pause();
        if (!RegExp(r'^HTTP/1\.[01] 200( |\r)').hasMatch(text) ||
            !text.endsWith('\r\n\r\n')) {
          final code =
              int.tryParse(text.split(' ').elementAtOrNull(1) ?? '') ?? 0;
          fail(ProxyRefused(code >= 400 && code <= 599 ? code : 502));
          return;
        }
        ready.complete();
      },
      onError: fail,
      onDone: () => fail(const HttpException('代理关闭连接')),
    );
    socket.write('CONNECT $host:443 HTTP/1.1\r\nHost: $host:443\r\n\r\n');
    await ready.future.timeout(const Duration(seconds: 5));
    var expired = false;
    final handshake =
        SecureSocket.secure(
          socket,
          host: host,
          supportedProtocols: ['h2'],
        ).then((tls) {
          if (expired) tls.destroy();
          return tls;
        });
    final tls = await handshake.timeout(
      const Duration(seconds: 7),
      onTimeout: () {
        // 握手已接管原始套接字；逾期完成的连接也必须释放。
        expired = true;
        throw TimeoutException('代理隧道内 TLS 握手超时');
      },
    );
    if (tls.selectedProtocol != 'h2') {
      tls.destroy();
      throw const HttpException('服务端未协商 HTTP/2');
    }
    return tls;
  } catch (_) {
    socket.destroy();
    rethrow;
  }
}

// 连接限定到一个代理和一个官方主机。并行首访共享一次建连。
class ProxySession {
  ProxySession(this.host, this.proxy, {this.connector});
  final Future<h2.ClientTransportConnection> Function()? connector;
  final String host;
  final String proxy;
  h2.ClientTransportConnection? _client;
  Future<h2.ClientTransportConnection>? _opening;
  Timer? _idle;
  bool _closed = false;
  int _active = 0;
  bool get isReady => !_closed && (_client?.isOpen ?? false);

  Future<h2.ClientTransportConnection> _connect() async {
    final connect = connector;
    if (connect != null) return _client = await connect();
    final socket = await openProxyTunnel(host, proxy);
    if (_closed) {
      socket.destroy();
      throw const HttpException('连接已关闭');
    }
    socket.setOption(SocketOption.tcpNoDelay, true);
    return _client = h2.ClientTransportConnection.viaSocket(socket);
  }

  Future<ResponseBody> get(
    RequestOptions options,
    void Function(List<int>)? preview, {
    bool Function()? needed,
  }) async {
    final uri = options.uri;
    if (_closed ||
        uri.host != host ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        options.method != 'GET') {
      throw StateError('请求与当前连接不匹配');
    }
    _active++;
    _idle?.cancel();
    try {
      final current = _client;
      final client = current != null && current.isOpen
          ? current
          : await (_opening ??= _connect().whenComplete(() => _opening = null));
      if (_closed || needed?.call() == false) {
        throw const HttpException('连接已关闭或请求已结束');
      }
      final headers = [
        h2.Header.ascii(':method', 'GET'),
        h2.Header.ascii(':scheme', 'https'),
        h2.Header.ascii(':authority', host),
        h2.Header.ascii(
          ':path',
          uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path,
        ),
        h2.Header.ascii('accept-encoding', 'gzip'),
      ];
      for (final entry in options.headers.entries) {
        final name = entry.key.toLowerCase();
        if (entry.value == null ||
            !const {
              'accept',
              'authorization',
              'cookie',
              'if-none-match',
              'origin',
              'referer',
              'user-agent',
            }.contains(name)) {
          continue;
        }
        headers.add(
          h2.Header(
            ascii.encode(name),
            utf8.encode(entry.value.toString()),
            neverIndexed: name == 'authorization' || name == 'cookie',
          ),
        );
      }
      final stream = client.makeRequest(headers, endStream: true);
      try {
        // 后备先返回时，未结束的单个流也有自己的回收上限。
        return await _response(
          stream,
          preview,
        ).timeout(const Duration(seconds: 18));
      } catch (_) {
        stream.terminate();
        rethrow;
      }
    } on ProxyRefused catch (e) {
      return ResponseBody.fromBytes([], e.status);
    } finally {
      if (--_active == 0 && !_closed) {
        _idle = Timer(const Duration(minutes: 5), _release);
      }
    }
  }

  Future<ResponseBody> _response(
    h2.ClientTransportStream stream,
    void Function(List<int>)? preview,
  ) async {
    int? status;
    final meta = <String, List<String>>{
      'content-type': ['application/json'],
    };
    String? encoding;
    Stream<List<int>> body() async* {
      await for (final msg in stream.incomingMessages) {
        if (msg is h2.HeadersStreamMessage) {
          for (final h in msg.headers) {
            final name = ascii.decode(h.name);
            final value = latin1.decode(h.value);
            if (name == ':status') status = int.parse(value);
            if (name == 'etag' || name == 'cache-control') meta[name] = [value];
            if (name == 'content-encoding') encoding = value;
          }
        } else if (msg is h2.DataStreamMessage && msg.bytes.isNotEmpty) {
          yield msg.bytes;
        }
      }
    }

    final bytes = BytesBuilder(copy: false);
    var threshold = 12288;
    final iterator = StreamIterator(body());
    try {
      if (await iterator.moveNext()) {
        Stream<List<int>> chunks() async* {
          do {
            yield iterator.current;
          } while (await iterator.moveNext());
        }

        final data = switch (encoding) {
          'gzip' => gzip.decoder.bind(chunks()),
          null || 'identity' => chunks(),
          _ => throw const HttpException('无法处理响应编码'),
        };
        await for (final part in data) {
          if (bytes.length + part.length > 32 * 1024 * 1024) {
            throw const HttpException('响应过大');
          }
          bytes.add(part);
          if (preview != null &&
              status == 200 &&
              bytes.length >= threshold &&
              threshold <= 65536) {
            preview(bytes.toBytes());
            threshold = bytes.length < 32768
                ? 32768
                : bytes.length < 65536
                ? 65536
                : 65537;
          }
        }
      }
    } finally {
      await iterator.cancel();
    }
    if (status == null) throw const HttpException('缺少响应状态');
    return ResponseBody.fromBytes(bytes.takeBytes(), status!, headers: meta)
      ..extra['protocol'] = 'h2';
  }

  void _release() {
    final client = _client;
    _client = null;
    if (client != null) unawaited(client.terminate().then<void>((_) {}));
  }

  void close() {
    _closed = true;
    _idle?.cancel();
    _release();
  }
}
