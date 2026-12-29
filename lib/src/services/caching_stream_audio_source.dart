// ignore_for_file: experimental_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'dart:typed_data';
import 'package:just_audio/just_audio.dart';

import 'audio_stream_session.dart';
import 'readback.dart';
import 'transport.dart';
import 'cache_service.dart';
import 'log_service.dart';
import 'proxy_config.dart';
import 'storage_service.dart';

class CachingStreamAudioSource extends StreamAudioSource {
  CachingStreamAudioSource({
    required this._uri,
    required this._hash,
    this.mediaDuration,
    this.originalUri,
    this.originalHash,
  });
  final Duration? mediaDuration;
  final Uri? originalUri;
  final String? originalHash;

  static String _scope(String route) =>
      CacheService.scope(route, StorageService.getString('auth_token'));

  static void warm(List<dynamic> files) {
    final hosts = <String>{};
    final smooth = StorageService.getBool('smooth_audio') ?? false;
    void visit(List<dynamic> items) {
      for (final file in items.whereType<Map>()) {
        final children = file['children'];
        if (children is List) visit(children);
        if (file['type'] != 'audio') continue;
        final url =
            (smooth ? file['streamLowQualityUrl'] : null) ??
            file['mediaStreamUrl'];
        if (url is! String) continue;
        final uri = Uri.tryParse(url);
        if (uri == null || !hosts.add(uri.host)) continue;
        final route = ProxyConfig.findProxyFor(uri);
        if (AudioTransport.supports(uri, route)) {
          unawaited(AudioTransport.warm(uri, route, _scope(route)));
        }
      }
    }

    visit(files);
  }

  Uri _uri;
  String _hash;
  Uri get uri => _uri;
  String get hash => _hash;
  AudioStreamSession? _session;
  AudioStreamSession? get networkSession=>_session;
  bool _disposed = false;
  ({MediaResponse data, PlaybackBuffer buffer})? _head;

  HttpServer? _endpoint;

  // 仅本机持随机路径的播放器能读取本曲。addStream 会在套接字写满时暂停
  // 读取，已下载而未消费的部分由磁盘缓存承担。
  // 先取回可复用的文件头，换源时播放器会重新挂接同一个下载会话。
  Future<void> prime() async {
    final data = await _raw(0);
    await data.stream.first;
  }

  Future<Uri> openPlayerUri() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_disposed || _endpoint != null) {
      await server.close(force: true);
      throw StateError('音频地址不可用');
    }
    _endpoint = server;
    final random = Random.secure();
    final path =
        '/${base64Url.encode(List.generate(18, (_) => random.nextInt(256)))}';
    server.listen((req) async {
      final res = req.response;
      if (req.method != 'GET' || req.uri.path != path || _disposed) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final range = req.headers.value(HttpHeaders.rangeHeader);
      final match = range == null
          ? null
          : RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range);
      final start = int.tryParse(match?[1] ?? '');
      final last = int.tryParse(match?[2] ?? '');
      if (range != null &&
          (start == null ||
              (match![2]!.isNotEmpty &&
                  (last == null ||
                      last < start ||
                      last == 0x7fffffffffffffff)))) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        await res.close();
        return;
      }
      var started = false;
      try {
        final data = await request(start, last == null ? null : last + 1);
        res.headers.set(HttpHeaders.contentTypeHeader, data.contentType);
        if (data.rangeRequestsSupported) {
          res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        }
        final offset = data.offset;
        final length = data.contentLength;
        if (start != null && offset != null && length != null) {
          res.statusCode = HttpStatus.partialContent;
          res.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $offset-${offset + length - 1}/${data.sourceLength ?? '*'}',
          );
        }
        res.contentLength = length ?? -1;
        started = true;
        await res.addStream(data.stream);
      } on RangeError {
        if (!started) res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      } on Exception catch (error) {
        if (!started) res.statusCode = HttpStatus.badGateway;
        if (!_disposed && error is! SocketException) {
          LogService.instance.captureOutput('[音频] 本机转发失败 ${error.runtimeType}');
        }
      } on StateError {
        if (!_disposed && !started) {
          res.statusCode = HttpStatus.serviceUnavailable;
        }
      } finally {
        try {
          await res.close();
        } on IOException {
          // 拖动和切歌会让播放器在响应结束前断开。
        }
      }
    });
    return Uri.http('127.0.0.1:${server.port}', path);
  }

  // 停止后允许原曲重新播放，换曲后禁止旧地址再启动下载。
  Future<void> stop() async {
    final session = _session;
    _session = null;
    _checked = false;
    _wavEnd = null;
    _virtualSize = null;
    final head = _head;
    _head = null;
    await head?.buffer.close();
    await session?.close();
  }

  Future<void> disposeStream() async {
    _disposed = true;
    final closing = _endpoint?.close(force: true);
    await stop();
    await closing;
  }

  // 只给无 ID3 的 MPEG Layer III 解码流添加 ID3v2.3 自定义文本帧。
  // 这让 FFmpeg 无需先跳到文件末尾读取 ID3v1。缓存层始终只处理原始字节。
  static const _tag = <int>[
    73,
    68,
    51,
    3,
    0,
    0,
    0,
    0,
    0,
    23,
    84,
    88,
    88,
    88,
    0,
    0,
    0,
    13,
    0,
    0,
    0,
    75,
    105,
    108,
    111,
    71,
    117,
    97,
    114,
    100,
    0,
    118,
    49,
  ];
  int? _virtualSize;
  int? _wavEnd;

  // 标准 PCM WAV 在音频后可能附有标签。只调整解码器视图，原始流继续写完整缓存。
  static int? _pcmEnd(List<int> bytes, int size) {
    if (bytes.length < 44) return null;
    final header = ByteData.sublistView(
      bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
    );
    if (header.getUint32(0) != 0x52494646 ||
        header.getUint32(8) != 0x57415645 ||
        header.getUint32(4, Endian.little) + 8 != size) {
      return null;
    }
    // 录音软件可能在格式块前保留 JUNK 填充，块长度按偶数字节对齐。
    var fmt = 12;
    while (fmt + 8 <= bytes.length && header.getUint32(fmt) == 0x4a554e4b) {
      final length = header.getUint32(fmt + 4, Endian.little);
      fmt += 8 + length + length % 2;
    }
    final begin = fmt + 32;
    if (begin > bytes.length ||
        header.getUint32(fmt) != 0x666d7420 ||
        header.getUint32(fmt + 4, Endian.little) != 16 ||
        header.getUint16(fmt + 8, Endian.little) != 1 ||
        header.getUint32(fmt + 24) != 0x64617461) {
      return null;
    }
    final frame = header.getUint16(fmt + 20, Endian.little);
    final count = header.getUint32(fmt + 28, Endian.little);
    if (frame == 0 || count == 0 || count % frame != 0 || count.isOdd) {
      return null;
    }
    final stop = begin + count;
    if (size - stop < 8 || size - stop > 1024 * 1024) return null;
    return stop;
  }

  StreamAudioResponse _wavView(StreamAudioResponse data, int stop) {
    final offset = data.offset ?? 0;
    final length = (data.contentLength ?? (stop - offset)).clamp(
      0,
      stop - offset,
    );
    final riff = ByteData(4)..setUint32(0, stop - 8, Endian.little);
    // 同步转换确保解码器取消的信号直接到达原订阅，不等待下一个网络块。
    var pos = offset;
    final play = data.stream
        .map<List<int>>((chunk) {
          if (pos >= stop) return const [];
          final count = chunk.length.clamp(0, stop - pos);
          final begin = pos;
          pos += count;
          if (begin < 8 && pos > 4) {
            final copy = Uint8List.fromList(chunk.sublist(0, count));
            for (int i = 0; i < count && begin + i < 8; i++) {
              if (begin + i >= 4) copy[i] = riff.getUint8(begin + i - 4);
            }
            return copy;
          }
          return count == chunk.length ? chunk : chunk.sublist(0, count);
        })
        .where((chunk) => chunk.isNotEmpty);

    return StreamAudioResponse(
      sourceLength: stop,
      contentLength: length,
      offset: data.offset,
      stream: play,
      contentType: data.contentType,
      rangeRequestsSupported: data.rangeRequestsSupported,
    );
  }

  bool _checked = false;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    if (_disposed) throw StateError('音频源已释放');
    final from = start ?? 0;
    final n = _tag.length;
    final total = _virtualSize;
    if (total != null) {
      if (from < 0 || from >= total || end != null && end <= from) {
        throw RangeError('无效音频区间');
      }
      if (end != null && end <= n) {
        return StreamAudioResponse(
          sourceLength: total,
          contentLength: end - from,
          offset: start,
          stream: Stream.value(_tag.sublist(from, end)),
          contentType: 'audio/mpeg',
        );
      }
      final data = await _raw(
        start == null ? null : (from - n).clamp(0, total - n),
        end == null ? null : end - n,
      );
      final actual = data.offset == null ? 0 : from;
      final extra = actual < n ? n - actual : 0;
      Stream<List<int>> mapped() async* {
        if (extra > 0) yield _tag.sublist(actual);
        yield* data.stream;
      }

      return StreamAudioResponse(
        sourceLength: (data.sourceLength ?? (total - n)) + n,
        contentLength: data.contentLength == null
            ? null
            : data.contentLength! + extra,
        offset: data.offset == null ? null : start,
        stream: mapped(),
        contentType: data.contentType,
        rangeRequestsSupported: data.rangeRequestsSupported,
      );
    }
    final first = !_checked;
    _checked = true;
    final wavEnd = _wavEnd;
    if (wavEnd != null && from >= wavEnd) throw RangeError('无效音频区间');
    final StreamAudioResponse data;
    try {
      data = await _raw(start, end);
    } on Exception catch (e) {
      if (!first ||
          _disposed ||
          originalUri == null ||
          originalHash == null ||
          uri == originalUri ||
          !AudioTransport.canFallback(e)) {
        rethrow;
      }
      // 只有首个请求失败才能回到原流，不能在已开始传输的文件内混合两种编码。
      await stop();
      if (_disposed) rethrow;
      _uri = originalUri!;
      _hash = originalHash!;
      CacheService.playingHash = _hash;
      return request(start, end);
    }
    if (wavEnd != null) return _wavView(data, wavEnd);
    final wav = uri.path.toLowerCase().endsWith('.wav');
    if (!first ||
        from != 0 ||
        end != null ||
        (!wav && !uri.path.toLowerCase().endsWith('.mp3')) ||
        data.sourceLength == null ||
        data.sourceLength != data.contentLength ||
        data.sourceLength! <= 128) {
      return data;
    }
    final input = StreamIterator(data.stream);
    if (!await input.moveNext()) throw const HttpException('音频为空');
    var bytes = input.current;
    if (wav) {
      if (bytes.length < 80) {
        final prefix = BytesBuilder(copy: false)..add(bytes);
        while (prefix.length < 80 && await input.moveNext()) {
          prefix.add(input.current);
        }
        bytes = prefix.takeBytes();
      }
      final stop = _wavEnd = _pcmEnd(bytes, data.sourceLength!);
      Stream<List<int>> original() async* {
        try {
          yield bytes;
          while (await input.moveNext()) {
            yield input.current;
          }
        } finally {
          await input.cancel();
        }
      }

      final raw = StreamAudioResponse(
        sourceLength: data.sourceLength,
        contentLength: data.contentLength,
        offset: data.offset,
        stream: original(),
        contentType: data.contentType,
        rangeRequestsSupported: data.rangeRequestsSupported,
      );
      return stop == null ? raw : _wavView(raw, stop);
    }
    final raw =
        bytes.length >= 3 &&
        bytes[0] == 0xff &&
        (bytes[1] & 0xe6) == 0xe2 &&
        (bytes[1] & 0x18) != 8 &&
        (bytes[2] & 0xf0) != 0xf0 &&
        (bytes[2] & 12) != 12;
    final size = data.sourceLength! + (raw ? n : 0);
    if (raw) _virtualSize = size;
    Stream<List<int>> body() async* {
      try {
        if (raw) yield _tag;
        yield bytes;
        while (await input.moveNext()) {
          yield input.current;
        }
      } finally {
        await input.cancel();
      }
    }

    return StreamAudioResponse(
      sourceLength: size,
      contentLength: size,
      offset: data.offset,
      stream: body(),
      contentType: data.contentType,
      rangeRequestsSupported: data.rangeRequestsSupported,
    );
  }

  Future<StreamAudioResponse> _raw([int? start, int? end]) async {
    if (_disposed) throw StateError('音频源已释放');
    final session = _session ??= AudioStreamSession(
      uri,
      () => CacheService.prepareAudioCacheTempFile(hash),
      (size) async {
        if (!await CacheService.finalizeAudioCacheFile(
          hash,
          expectedSize: size,
        )) {
          await CacheService.resetAudioCachePartial(hash);
        }
      },
      (error) => LogService.instance.captureOutput('[音频] 缓存写入失败：$error'),
      mediaDuration: mediaDuration,
      proxyFor: ProxyConfig.findProxyFor,
      poolScope: _scope(ProxyConfig.findProxyFor(uri)),
    );
    // 同一音轨已缓存完成，拖动或循环时直接读取本地范围。
    if (session.completed) {
      final path = await CacheService.getCachedAudioFile(hash);
      if (_disposed || session != _session) throw StateError('音频源已释放');
      if (path != null) {
        final file = File(path);
        final size = await file.length();
        final from = start ?? 0;
        final to = (end ?? size).clamp(0, size);
        if (from >= 0 && from < to) {
          return StreamAudioResponse(
            sourceLength: size,
            contentLength: to - from,
            offset: start,
            stream: file.openRead(from, to),
            contentType: session.contentType,
            rangeRequestsSupported: true,
          );
        }
      }
    }
    final fromHead = (start ?? 0) == 0 && end == null;
    final previous = _head;
    final MediaResponse data;
    Stream<List<int>>? stream;
    if (previous != null && end != null) {
      final from = start ?? 0;
      final to = end.clamp(0, previous.data.total!);
      final cached = previous.buffer.range(from, to);
      if (cached != null) {
        return StreamAudioResponse(
          sourceLength: previous.data.total,
          contentLength: to - from,
          offset: start,
          stream: cached,
          contentType: previous.data.type,
          rangeRequestsSupported: true,
        );
      }
    }
    if (end == null &&
        previous != null &&
        (start ?? 0) < previous.data.total! &&
        previous.buffer.canAttach(start ?? 0)) {
      data = previous.data;
      final from = start ?? 0;
      return StreamAudioResponse(
        sourceLength: data.total,
        contentLength: data.total! - from,
        offset: start,
        stream: previous.buffer.attach(from),
        contentType: data.type,
        rangeRequestsSupported: true,
      );
    } else {
      // 远端跳读不得抢占写锁或关闭仍在顺序下载的正文。
      if (previous != null && (fromHead || previous.buffer.failed)) {
        _head = null;
        await previous.buffer.close();
      }
      final buffer = fromHead
          ? PlaybackBuffer(() => CacheService.getCachedAudioFile(hash))
          : null;
      data = await session.open(
        start,
        end,
        StorageService.serverCookieHeaders,
        playback: buffer,
        readOnly: _head != null,
      );
      if (_disposed || session != _session) throw StateError('音频源已释放');
      if (fromHead &&
          data.total != null &&
          data.total == data.length &&
          !session.completed) {
        _head = (data: data, buffer: buffer!);
        buffer.start(data.stream);
        stream = buffer.attach(0);
      }
    }
    return StreamAudioResponse(
      sourceLength: data.total,
      contentLength: data.length,
      offset: data.offset,
      stream: stream ?? data.stream,
      contentType: data.type,
      rangeRequestsSupported:
          data.offset != null ||
          (start == null && end == null && data.length != null),
    );
  }
}
