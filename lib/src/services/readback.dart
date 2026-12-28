import 'dart:async';
import 'dart:collection';
import 'dart:io';

/// 网络只等磁盘。播放器落后时从已写入的文件追赶，不向暂停的订阅堆积数据。
class PlaybackBuffer {
  PlaybackBuffer(this.completedPath);
  final Future<String?> Function() completedPath;
  static const _window = 1024 * 1024;
  final _chunks = ListQueue<(int, List<int>)>();
  StreamSubscription<List<int>>? _input;
  StreamController<List<int>>? _reader;
  File? _file;
  int _persisted = 0;
  int _received = 0;
  int _cursor = 0;
  bool _busy = false;
  bool _done = false;
  bool _closed = false;
  (Object, StackTrace)? _error;
  Completer<void>? _reading;
  Completer<void>? _moving;

  void seed(File file, int length) {
    _file = file;
    _persisted = _received = length;
    _pump();
  }

  void written(int length) {
    _persisted = length;
    _trim();
  }

  // Windows 重命名前只等待正在进行的一次短读取，不等待播放器。
  Future<void> finish(Future<void> Function() commit) async {
    final moving = _moving = Completer<void>();
    try {
      await _reading?.future;
      await commit();
      _file = null;
    } finally {
      moving.complete();
      _moving = null;
    }
  }

  Future<List<int>> _read(int from, int end) async {
    // 顺序读和探测可同时到达。只串行化短文件操作，保证改名时没有存活句柄。
    while (_moving != null || _reading != null) {
      await (_moving ?? _reading)!.future;
    }
    if (_closed) throw const FileSystemException('播放已停止');
    final reading = _reading = Completer<void>();
    try {
      var file = _file;
      if (file == null) {
        final path = await completedPath();
        if (path == null) throw const FileSystemException('音频缓存已失效');
        file = _file = File(path);
      }
      final handle = await file.open();
      try {
        await handle.setPosition(from);
        final bytes = await handle.read((end - from).clamp(1, 256 * 1024));
        if (bytes.isEmpty) throw const FileSystemException('音频缓存提前结束');
        return bytes;
      } finally {
        await handle.close();
      }
    } finally {
      reading.complete();
      _reading = null;
    }
  }

  void _trim() {
    while (_chunks.isNotEmpty) {
      final (pos, bytes) = _chunks.first;
      final end = pos + bytes.length;
      if (_received - pos <= _window) break;
      if (end > _persisted && end > _cursor) {
        // 缓存不可写时只保留有限的未读数据。
        if (_input?.isPaused == false) _input!.pause();
        return;
      }
      _chunks.removeFirst();
    }
    if (_input?.isPaused == true) _input!.resume();
  }

  bool canAttach(int from) =>
      !_closed &&
      _error == null &&
      from >= 0 &&
      from <= _received &&
      (from >= (_chunks.firstOrNull?.$1 ?? _received) ||
          _persisted >= (_chunks.firstOrNull?.$1 ?? _received));

  bool get failed => _error != null;

  // 收到响应即开始消费，不依赖解码器何时开始监听。
  void start(Stream<List<int>> input) {
    _input = input.listen(
      (chunk) {
        if (chunk.isEmpty) return;
        _chunks.add((_received, chunk));
        _received += chunk.length;
        _pump();
        _trim();
      },
      onError: (Object e, StackTrace stack) {
        _error = (e, stack);
      },
      onDone: () {
        _done = true;
        _pump();
      },
    );
  }

  // 快照只引用内存窗口内的尾段。较早的字节按需从同一写入会话读回。
  Stream<List<int>>? range(int from, int end) {
    if (from >= end || end > _received || !canAttach(from)) return null;
    final diskEnd = end.clamp(0, _chunks.firstOrNull?.$1 ?? _received);
    final tail = <List<int>>[];
    for (final (pos, bytes) in _chunks) {
      if (pos >= end) break;
      if (pos + bytes.length <= from) continue;
      final lo = (from - pos).clamp(0, bytes.length);
      final hi = (end - pos).clamp(0, bytes.length);
      tail.add(lo == 0 && hi == bytes.length ? bytes : bytes.sublist(lo, hi));
    }
    Stream<List<int>> read() async* {
      var cursor = from;
      while (cursor < diskEnd && !_closed) {
        final bytes = await _read(cursor, diskEnd);
        if (_closed) return;
        cursor += bytes.length;
        yield bytes;
      }
      for (final bytes in tail) {
        if (_closed) return;
        yield bytes;
      }
    }

    return read();
  }

  Stream<List<int>> attach(int from) {
    final reader = StreamController<List<int>>(sync: true);
    reader.onListen = () {
      if (_closed) {
        scheduleMicrotask(reader.close);
        return;
      }
      final old = _reader;
      _reader = reader;
      _cursor = from;
      unawaited(old?.close());
      scheduleMicrotask(_pump);
    };
    reader.onResume = _pump;
    reader.onCancel = () {
      if (_reader == reader) _reader = null;
    };
    return reader.stream;
  }

  Future<void> _pump() async {
    if (_busy || _closed) return;
    _busy = true;
    try {
      while (!_closed) {
        final reader = _reader;
        if (reader == null || reader.isPaused || reader.isClosed) return;
        if (_cursor >= _received) {
          if (_done) {
            final failure = _error;
            if (failure != null) reader.addError(failure.$1, failure.$2);
            if (!reader.isClosed) unawaited(reader.close());
          }
          return;
        }
        final first = _chunks.firstOrNull?.$1 ?? _received;
        final List<int> next;
        if (_cursor < first) {
          try {
            next = await _read(_cursor, first);
          } on FileSystemException catch (error, stack) {
            if (reader != _reader || _closed) continue;
            reader.addError(error, stack);
            unawaited(reader.close());
            return;
          }
          if (reader != _reader || _closed || reader.isPaused) continue;
        } else {
          final (pos, bytes) = _chunks.lastWhere((c) => c.$1 <= _cursor);
          next = pos == _cursor ? bytes : bytes.sublist(_cursor - pos);
        }
        _cursor += next.length;
        reader.add(next);
        _trim();
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> close() async {
    _closed = true;
    _chunks.clear();
    final reader = _reader;
    _reader = null;
    if (reader != null && !reader.isClosed) scheduleMicrotask(reader.close);
    await _input?.cancel();
    await _reading?.future;
  }
}
