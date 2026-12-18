import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

typedef MediaResponse = ({
  int? total,
  int? length,
  int? offset,
  String type,
  Stream<List<int>> stream,
});

/// 播放、预取、离线下载共用同一套范围检查。每个播放源独享连接池。
class AudioStreamSession {
  AudioStreamSession(
    this.uri,
    this.prepareFile,
    this.commit,
    this.reportError, {
    this.timeout = const Duration(seconds: 20),
    this.downloadOnly = false,
  }) {
    _client.connectionTimeout = timeout;
  }

  final Uri uri;
  final Future<File> Function() prepareFile;
  final Future<void> Function(int) commit;
  final void Function(FileSystemException) reportError;
  final Duration timeout;
  final bool downloadOnly;
  final _client = HttpClient()..autoUncompress = false;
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
  }) async {
    if (!downloadOnly) throw StateError('需要独立下载会话');
    for (var attempt = 0; ; attempt++) {
      try {
        final data = await open(null, null, headers);
        var count = _downloadedPrefix;
        await for (final bytes in data.stream) {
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
    _ranges.clear();
    final stops = _active.toList().map((stop) => stop()).toList();
    _client.close(force: true);
    await Future.wait([...stops, ..._opening.map((entry) => entry.future)]);
  }

  Future<HttpClientResponse> _get(
    Map<String, String> headers,
    int? start,
    int? end,
    String? validator,
  ) async {
    final req = await _client.getUrl(uri);
    headers.forEach(req.headers.set);
    req.headers.set('accept-encoding', 'identity');
    if (start != null || end != null) {
      req.headers.set(
        'range',
        'bytes=${start ?? 0}-${end == null ? "" : end - 1}',
      );
      if (validator != null) req.headers.set('if-range', validator);
    }
    return req.close().timeout(
      timeout,
      onTimeout: () {
        req.abort();
        throw TimeoutException('等待响应头超时', timeout);
      },
    );
  }

  /// 标记文件只记录总长和强 ETag，不保存带令牌的地址。
  Future<MediaResponse> open(
    int? start,
    int? end,
    Map<String, String> headers,
  ) async {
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
    HttpClientResponse? response;
    try {
      if (!_complete) {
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
        prefix > 0 ? remoteStart : start,
        end,
        validator,
      );
      response = r;
      if (prefix > 0 &&
          r.statusCode != 200 &&
          (r.statusCode == 416 ||
              (r.statusCode == 206 &&
                  (r.headers.value('etag') != validator ||
                      r.headers.value('content-range') !=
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
      final encoding = r.headers.value(HttpHeaders.contentEncodingHeader);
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
        final m = _range.firstMatch(r.headers.value('content-range') ?? '');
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
      final type =
          r.headers.contentType?.toString() ?? 'application/octet-stream';
      final tag = r.headers.value('etag');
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
      final stream = _forward(
        r,
        part,
        offset ?? 0,
        prefix,
        total,
        tag,
        headers,
        length,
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
    HttpClientResponse response,
    File? part,
    int start,
    int prefix,
    int? total,
    String? tag,
    Map<String, String> headers,
    int? length,
  ) {
    final output = StreamController<List<int>>();
    final writing = part == null ? null : Completer<void>();
    if (writing != null) _writing = writing;
    var input = StreamIterator<List<int>>(response);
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
          if (prefix > 0 && !downloadOnly) {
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
                (next.headers.value('content-encoding') ?? 'identity')
                        .toLowerCase() !=
                    'identity' ||
                next.headers.value('etag') != tag ||
                next.headers.value('content-range') !=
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
            await commit(position);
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
