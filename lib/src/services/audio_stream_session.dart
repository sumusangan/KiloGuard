import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'transport.dart';
import 'segments.dart';
import 'readback.dart';

typedef MediaResponse = ({
  int? total,
  int? length,
  int? offset,
  String type,
  Stream<List<int>> stream,
});

/// 只转交空闲连接。正在下载或等待响应的会话始终独占客户端，取消不会影响其他音轨。
class AudioStreamSession {
  AudioStreamSession(
    this.uri,
    this.prepareFile,
    this.commit,
    this.reportError, {
    this.timeout = const Duration(seconds: 20),
    this.downloadOnly = false,
    this.poolScope,
    this.mediaDuration,
    this.proxyFor,
  }) {
    final scope = poolScope;
    _client =
        (scope == null ? null : _idle.remove((uri.origin, scope))) ??
        (HttpClient()..autoUncompress = false);
    _client.connectionTimeout = timeout;
  }

  final Uri uri;
  final Future<File> Function() prepareFile;
  final Future<void> Function(int) commit;
  final void Function(FileSystemException) reportError;
  final Duration? mediaDuration;
  final Duration timeout;
  final bool downloadOnly;
  final String? poolScope;
  final String Function(Uri)? proxyFor;
  AudioTransport? _transport;
  bool _legacy = false;
  bool _segment = false;
  int receivedBytes = 0, savedBytes = 0;
  int? firstByteMs, mediaBytes;
  final _first = Stopwatch();
  int _helpers = 0;
  int get activeRequests => _active.length + _helpers;
  AudioStreamSession? _parent;

  AudioResponse _observe(AudioResponse response) {
    final sink = _parent ?? this;
    return AudioResponse(
      response.map((chunk) {
        if (chunk.isNotEmpty) {
          sink.firstByteMs ??= sink._first.elapsedMilliseconds;
          sink._first.stop();
          sink.receivedBytes += chunk.length;
        }
        return chunk;
      }),
      response.statusCode,
      response.contentLength,
      response.header,
    );
  }

  bool get _mediaHost =>
      uri.scheme == 'https' &&
      const {
        'raw.kiko-play-niptan.one',
        'fast.kiko-play-niptan.one',
      }.contains(uri.host);
  late final HttpClient _client;
  static final _idle = <(String, String), HttpClient>{};

  static void drainIdle() {
    AudioTransport.drainIdle();
    for (final client in _idle.values) {
      client.close();
    }
    _idle.clear();
  }

  final _active = <Future<void> Function()>{};
  static final _writers = <String>{};
  static bool busy(File file) {
    final path = file.path.replaceFirst(RegExp(r'\.resume\.downloading$'), '');
    return _writers.contains(path) || _writers.contains('$path.part');
  }

  // 取快照期间不允许原文件被清理、截断或续写。
  static Future<void> withIdlePart(
    File file,
    Future<void> Function() action,
  ) async {
    if (!_writers.add(file.path)) return;
    try {
      await action();
    } finally {
      _writers.remove(file.path);
    }
  }

  static Future<({int total, String tag, int size})?> resumeInfo(
    File file,
  ) async {
    final meta = marker(file);
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await FileSystemEntity.type(meta.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await meta.length() > 4096) {
      return null;
    }
    final data = await meta.readAsBytes();
    if (data.any((b) => b > 127)) return null;
    final lines = const LineSplitter().convert(ascii.decode(data));
    if (lines.length != 2 || !_strong.hasMatch(lines.last)) return null;
    final total = int.tryParse(lines.first);
    final size = await file.length();
    if (total == null || size <= 0 || size >= total) return null;
    return (total: total, tag: lines.last, size: size);
  }

  static File marker(File file) => File('${file.path}.resume.downloading');
  static final _range = RegExp(
    r'^bytes (\d+)-(\d+)/(\d+|\*)$',
    caseSensitive: false,
  );
  static final _strong = RegExp(r'^"[!#-~]*"$');
  // 每个播放会话最多保留 8 MiB 最近读过的片段。仅完整覆盖时本地响应。
  final _ranges = <(int, Uint8List)>[];
  int _rangeBytes = 0;
  String? _rangeTag;
  int? _rangeTotal;
  String _rangeType = 'application/octet-stream';
  void _remember(int offset, List<int> data, String? tag) {
    if (downloadOnly ||
        _closed ||
        tag == null ||
        tag != _rangeTag ||
        data.isEmpty ||
        data.length > 8388608) {
      return;
    }
    _ranges.add((offset, Uint8List.fromList(data)));
    _rangeBytes += data.length;
    while (_rangeBytes > 8388608 || _ranges.length > 1024) {
      _rangeBytes -= _ranges.removeAt(0).$2.length;
    }
  }

  MediaResponse? _replay(int first, int? end) {
    final total = _rangeTotal;
    if (total == null || _ranges.isEmpty || first < 0 || first >= total) {
      return null;
    }
    final stop = end == null || end > total ? total : end;
    if (stop <= first) return null;
    final chunks = <List<int>>[];
    var cursor = first;
    final ordered = _ranges.toList()..sort((a, b) => a.$1.compareTo(b.$1));
    for (final (offset, bytes) in ordered) {
      if (offset > cursor) return null;
      if (offset + bytes.length <= cursor) continue;
      final count = (stop - cursor).clamp(0, offset + bytes.length - cursor);
      chunks.add(
        Uint8List.sublistView(bytes, cursor - offset, cursor - offset + count),
      );
      cursor += count;
      if (cursor == stop) {
        return (
          total: total,
          length: stop - first,
          offset: first,
          type: _rangeType,
          stream: Stream.fromIterable(chunks),
        );
      }
    }
    return null;
  }

  bool _complete = false;
  bool get completed => _complete;
  String get contentType => _rangeType;
  int _nextPosition = 0;
  Completer<void>? _writing;
  Future<void> Function()? _stopWriting;
  int _downloadedPrefix = 0;
  String? _lastTag;
  int? _lastTotal;

  /// 离线下载不需要把已经落盘的前缀再送回播放器。
  Future<void> download(
    Map<String, String> headers, {
    void Function(int, int)? progress,
    Future<void> Function(int)? pace,
  }) async {
    if (!downloadOnly) throw StateError('需要独立下载会话');
    for (var attempt = 0; ; attempt++) {
      try {
        final data = await open(null, null, headers);
        var count = _downloadedPrefix;
        await for (final bytes in data.stream) {
          if (pace != null) await pace(bytes.length);
          count += bytes.length;
          progress?.call(count, data.total ?? -1);
        }
        if (!_complete) throw const HttpException('文件未完整接收');
        return;
      } on TimeoutException {
        if (_closed || attempt != 0) rethrow;
      } on SocketException {
        if (_closed || attempt != 0) rethrow;
      }
    }
  }

  final _opening = <Completer<void>>{};
  bool _closed = false;
  Future<void>? _closing;

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    _transport?.close();
    _ranges.clear();
    final stops = _active.toList().map((stop) => stop()).toList();
    final scope = poolScope;
    if (!_segment &&
        scope != null &&
        _active.isEmpty &&
        _opening.isEmpty &&
        !downloadOnly) {
      final key = (uri.origin, scope);
      _idle.remove(key)?.close();
      if (_idle.length >= 4) _idle.remove(_idle.keys.first)?.close();
      _idle[key] = _client;
    } else {
      _client.close(force: true);
    }
    await Future.wait([...stops, ..._opening.map((entry) => entry.future)]);
  }

  Future<AudioResponse> _get(
    Map<String, String> headers,
    int? start,
    int? end,
    String? validator,
  ) async {
    if (firstByteMs == null && !_first.isRunning) _first.start();
    final response = await _request(headers, start, end, validator);
    return downloadOnly ? response : _observe(response);
  }

  Future<AudioResponse> _request(
    Map<String, String> headers,
    int? start,
    int? end,
    String? validator,
  ) async {
    final route = proxyFor?.call(uri);
    if (!_legacy &&
        !downloadOnly &&
        route != null &&
        poolScope != null &&
        AudioTransport.supports(uri, route)) {
      if (_transport?.route != route) {
        _transport?.close(reuse: false);
        _transport = AudioTransport(uri, route, poolScope!);
      }
      final transport = _transport!;
      try {
        return await transport.open({
          ...headers,
          'accept-encoding': 'identity',
          'range': 'bytes=${start ?? 0}-${end == null ? "" : end - 1}',
          if (validator != null) 'if-range': validator,
        });
      } on Exception catch (e) {
        if (!AudioTransport.canFallback(e) ||
            _closed ||
            route != proxyFor?.call(uri)) {
          rethrow;
        }
        _legacy = true;
        // 只回退失败的区间，尾部探测失败不能中断已在下载的正文。
      }
    }
    final wait = _legacy ? const Duration(seconds: 7) : timeout;
    final pending = _client.getUrl(uri);
    var expired = false;
    final req = await pending
        .then((r) {
          if (expired || _closed) r.abort();
          return r;
        })
        .timeout(
          wait,
          onTimeout: () {
            expired = true;
            throw TimeoutException('音频建连超时', wait);
          },
        );
    headers.forEach(req.headers.set);
    req.headers.set('accept-encoding', 'identity');
    if (start != null || end != null) {
      req.headers.set(
        'range',
        'bytes=${start ?? 0}-${end == null ? "" : end - 1}',
      );
      if (validator != null) req.headers.set('if-range', validator);
    }
    return AudioResponse.http(
      await req.close().timeout(
        wait,
        onTimeout: () {
          req.abort();
          throw TimeoutException('等待响应头超时', wait);
        },
      ),
    );
  }

  /// 标记文件只记录总长和强 ETag，不保存带令牌的地址。
  Future<MediaResponse> open(
    int? start,
    int? end,
    Map<String, String> headers, {
    PlaybackBuffer? playback,
    bool readOnly = false,
  }) async {
    if (_closed) throw StateError('播放源已关闭');
    final first = start ?? 0;
    if (!downloadOnly &&
        !_complete &&
        start != null &&
        first != _nextPosition) {
      final hit = _replay(first, end);
      if (hit != null) return hit;
    }
    if (first < 0 || end != null && end <= first) throw RangeError('无效音频区间');
    final ticket = Completer<void>();
    _opening.add(ticket);
    File? part;
    var prefix = 0;
    String? validator;
    int? savedTotal;
    AudioResponse? response;
    try {
      if (!_complete && !readOnly) {
        try {
          final candidate = await prepareFile();
          // 解码器重开已落盘区间时，结束旧顺序写入并保存连续前缀。
          // 仅等待固定时间无法保证慢速传输已释放写锁。
          if (first > 0 &&
              end == null &&
              _writing != null &&
              first < await candidate.length()) {
            await _stopWriting?.call();
          }
          final size = await candidate.length();
          // 跳读不占写锁。只有确认可以顺序写入后才尝试独占文件。
          final restart = first == 0 && (end == null || size == 0);
          final append = first > 0 && first == size && first == _nextPosition;
          final overlap = first > 0 && first < size && end == null;
          if ((restart || append || overlap) && _writers.add(candidate.path)) {
            part = candidate;
            if (size > first && end == null) {
              final info = await resumeInfo(candidate);
              if (info != null) {
                savedTotal = info.total;
                prefix = info.size - first;
                validator = info.tag;
              } else if (overlap) {
                _writers.remove(candidate.path);
                part = null;
              }
            }
          }
        } on FileSystemException catch (e) {
          if (downloadOnly) rethrow;
          reportError(e);
          if (part != null) _writers.remove(part.path);
          part = null;
        }
      }
      if (downloadOnly && part == null) throw StateError('文件正在写入');
      if (_closed) throw StateError('播放源已关闭');
      final remoteStart = first + prefix;
      var r = await _get(
        headers,
        prefix > 0
            ? remoteStart
            : start ?? (downloadOnly && _mediaHost ? 0 : null),
        end,
        validator,
      );
      response = r;
      if (prefix > 0 &&
          r.statusCode != 200 &&
          (r.statusCode == 416 ||
              (r.statusCode == 206 &&
                  (r.header('etag') != validator ||
                      r.header('content-range') !=
                          'bytes $remoteStart-${savedTotal! - 1}/$savedTotal')))) {
        await r.listen(null).cancel();
        response = null;
        r = await _get(headers, start, end, null);
        response = r;
        prefix = 0;
        if (first > 0 && part != null) {
          _writers.remove(part.path);
          part = null;
        }
      }
      final encoding = r.header(HttpHeaders.contentEncodingHeader);
      if (encoding != null && encoding.toLowerCase() != 'identity') {
        throw const HttpException('不接受压缩后的音频字节区间');
      }
      final partial = r.statusCode == 206;
      if (!partial) prefix = 0;
      if (r.contentLength == 0 && (partial || r.statusCode == 200)) {
        throw const HttpException('文件内容为空');
      }
      final offset = partial ? first : null;
      int? length = r.contentLength < 0 ? null : r.contentLength;
      int? total = length;
      if (partial) {
        final m = _range.firstMatch(r.header('content-range') ?? '');
        final last = m == null ? -1 : int.parse(m[2]!);
        total = m == null ? null : int.tryParse(m[3]!);
        final count = last - first - prefix + 1;
        if (m == null ||
            int.parse(m[1]!) != first + prefix ||
            count <= 0 ||
            (total != null && last >= total) ||
            (end != null && last >= end) ||
            (length != null && length != count) ||
            (downloadOnly && (total == null || last + 1 != total))) {
          throw const HttpException('音频响应范围不匹配');
        }
        length = count + prefix;
      } else if (r.statusCode != 200) {
        throw HttpException('下载失败（HTTP ${r.statusCode}）');
      }
      if (_closed) throw StateError('播放源已关闭');
      final type = r.header('content-type') ?? 'application/octet-stream';
      final tag = r.header('etag');
      if (part != null &&
          first > 0 &&
          prefix == 0 &&
          partial &&
          (tag == null ||
              !_strong.hasMatch(tag) ||
              tag != _lastTag ||
              total != _lastTotal)) {
        _writers.remove(part.path);
        part = null;
      }
      if (!downloadOnly) {
        if (tag != _rangeTag ||
            total != _rangeTotal ||
            tag == null ||
            !_strong.hasMatch(tag)) {
          _ranges.clear();
          _rangeBytes = 0;
          _rangeTag = tag != null && _strong.hasMatch(tag) ? tag : null;
          _rangeTotal = total;
          _rangeType = type;
        }
      }
      _downloadedPrefix = prefix;
      if (total != null) mediaBytes = total;
      if (part != null) savedBytes = first + prefix;
      final stream = _forward(
        r,
        part,
        offset ?? 0,
        prefix,
        total,
        tag,
        headers,
        length,
        total != null && total == length && first == 0 ? playback : null,
      );
      return (
        total: total,
        length: length,
        offset: offset,
        type: type,
        stream: stream,
      );
    } catch (_) {
      if (part != null) _writers.remove(part.path);
      await response?.listen(null).cancel();
      rethrow;
    } finally {
      _opening.remove(ticket);
      ticket.complete();
    }
  }

  Stream<List<int>> _forward(
    AudioResponse response,
    File? part,
    int start,
    int prefix,
    int? total,
    String? tag,
    Map<String, String> headers,
    int? length,
    PlaybackBuffer? playback,
  ) {
    final output = StreamController<List<int>>();
    final writing = part == null ? null : Completer<void>();
    if (writing != null) _writing = writing;
    final strong = tag != null && _strong.hasMatch(tag);
    final parallel =
        (playback != null || downloadOnly) &&
        start == 0 &&
        response.statusCode == 206 &&
        total != null &&
        length == total &&
        total - prefix >= 2 * SegmentReader.stride &&
        (strong || _mediaHost);
    StreamIterator<List<int>> input = parallel
        ? SegmentReader(response, prefix, total, (from, register) {
            final child = AudioStreamSession(
              uri,
              prepareFile,
              commit,
              reportError,
              timeout: timeout,
              downloadOnly: downloadOnly,
              poolScope: poolScope,
              proxyFor: proxyFor,
            ).._segment = true;
            child._parent = this;
            _helpers++;
            register(() {
              _helpers--;
              return child.close();
            });
            return child._get(headers, from, null, strong ? tag : null);
          }, duration: playback != null && _mediaHost ? mediaDuration : null)
        : StreamIterator<List<int>>(response);
    Completer<void>? resume;
    Future<void>? running;
    bool stopped = false;
    void wake() {
      resume?.complete();
      resume = null;
    }

    Future<void> stop() async {
      if (!_active.contains(stop)) return;
      stopped = true;
      wake();
      await input.cancel();
      await running;
    }

    Future<void> pump() async {
      RandomAccessFile? file;
      final buffer = BytesBuilder(copy: false);
      var position = start + prefix;
      Future<void> flush() async {
        if (file == null || buffer.isEmpty) return;
        try {
          await file!.writeFrom(buffer.takeBytes());
          savedBytes = position;
          playback?.written(position);
        } on FileSystemException catch (e) {
          if (downloadOnly) rethrow;
          reportError(e);
          final failed = file;
          file = null;
          await failed!.close();
        }
      }

      try {
        if (part != null) {
          try {
            final meta = marker(part);
            if (position == 0) {
              if (await meta.exists()) await meta.delete();
              file = await part.open(mode: FileMode.writeOnly);
              if (tag != null && _strong.hasMatch(tag) && total != null) {
                await meta.writeAsString('$total\n$tag');
              }
            } else if (await part.length() == position) {
              file = await part.open(mode: FileMode.writeOnlyAppend);
            }
          } on FileSystemException catch (e) {
            if (downloadOnly || prefix > 0) rethrow;
            reportError(e);
          }
          if (playback != null && file != null) {
            playback.seed(part, prefix);
          } else if (prefix > 0 && !downloadOnly) {
            await for (final bytes in part.openRead(start, start + prefix)) {
              if (resume != null) await resume!.future;
              if (stopped) return;
              output.add(bytes);
            }
          }
        }
        var retried = false;
        while (!stopped) {
          try {
            if (!await input.moveNext().timeout(timeout)) {
              if (!stopped && length != null && position < start + length) {
                throw const HttpException('音频响应提前结束');
              }
              break;
            }
          } catch (error) {
            // 同一响应只允许一次可验证的续接，避免循环重试或混合不同版本。
            if (stopped ||
                retried ||
                total == null ||
                length == null ||
                tag == null ||
                !_strong.hasMatch(tag) ||
                (error is! TimeoutException &&
                    error is! SocketException &&
                    error is! HttpException)) {
              rethrow;
            }
            final end = start + length;
            if (position >= end) rethrow;
            retried = true;
            await input.cancel();
            if (stopped) break;
            final next = await _get(headers, position, end, tag);
            if (stopped ||
                next.statusCode != 206 ||
                (next.header('content-encoding') ?? 'identity').toLowerCase() !=
                    'identity' ||
                next.header('etag') != tag ||
                next.header('content-range') !=
                    'bytes $position-${end - 1}/$total' ||
                (next.contentLength >= 0 &&
                    next.contentLength != end - position)) {
              await next.listen(null).cancel();
              if (stopped) break;
              throw const HttpException('续传校验失败');
            }
            input = StreamIterator<List<int>>(next);
            continue;
          }
          if (resume != null) await resume!.future;
          if (stopped) break;
          final chunk = input.current;
          if (length != null && position + chunk.length > start + length) {
            throw const HttpException('响应超出请求区间');
          }
          _remember(position, chunk, tag);
          output.add(chunk);
          position += chunk.length;
          if (file != null) {
            buffer.add(chunk);
            if (buffer.length >= 131072) await flush();
          }
        }
        await flush();
        if (!stopped && length != null && position != start + length) {
          throw const HttpException('接收字节数与范围不一致');
        }
        if (file != null) {
          final finished = file!;
          file = null;
          await finished.close();
          _nextPosition = position;
          _lastTag = tag;
          _lastTotal = total;
          if (!stopped &&
              position > 0 &&
              (position == total || (downloadOnly && total == null))) {
            if (playback == null) {
              await commit(position);
            } else {
              await playback.finish(() => commit(position));
            }
            _complete = true;
            final meta = marker(part!);
            if (await meta.exists()) await meta.delete();
          }
        }
      } catch (error, stack) {
        if (!stopped) {
          if (error is FileSystemException && !downloadOnly && prefix == 0) {
            reportError(error);
          } else {
            output.addError(error, stack);
          }
        }
      } finally {
        try {
          try {
            await input.cancel();
          } finally {
            // 异常中止时也保存已验证的连续前缀，避免遗失最后一个缓冲区。
            if (file != null) {
              try {
                if (tag != null &&
                    _strong.hasMatch(tag) &&
                    total != null &&
                    position < total) {
                  await flush();
                }
              } finally {
                await file?.close();
              }
            }
          }
        } finally {
          if (part != null) _writers.remove(part.path);
          writing?.complete();
          if (identical(_writing, writing)) {
            _writing = null;
            _stopWriting = null;
          }
          _active.remove(stop);
          unawaited(output.close());
        }
      }
    }

    _active.add(stop);
    if (writing != null) _stopWriting = stop;
    output.onPause = () => resume = Completer<void>();
    output.onResume = wake;
    output.onCancel = stop;
    running = pump();
    return output.stream;
  }
}
