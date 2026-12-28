import 'dart:async';
import 'dart:typed_data';

import 'transport.dart';

typedef SegmentOpen =
    Future<AudioResponse> Function(int, void Function(Future<void> Function()));

/// 主路不停读。后两路从前方各自起读，只有确实领先且交界字节一致时才接力。
class SegmentReader implements StreamIterator<List<int>> {
  SegmentReader(AudioResponse source, this._position, this.total, this.open)
    : _next = _position + stride,
      tag = source.header('etag'),
      modified = source.header('last-modified') {
    _main = _Lane(_position, _notify)..listen(source);
  }
  static const stride = 256 * 1024;
  static const overlap = 4096;
  final int total;
  final SegmentOpen open;
  final String? tag, modified;
  int _position, _next;
  late _Lane _main;
  final _ahead = <_Lane>[];
  final _tail = Uint8List(overlap);
  int _misses = 0;
  bool _closed = false;
  Completer<void>? _waiting;
  @override
  List<int> current = const [];

  void _notify() {
    _waiting?.complete();
    _waiting = null;
  }

  Future<void> _fetch(_Lane lane) async {
    final from = lane.start;
    try {
      final r = await open(from, (close) => lane.release = close);
      if (lane.closed ||
          r.statusCode != 206 ||
          r.header('content-range') != 'bytes $from-${total - 1}/$total' ||
          (r.contentLength >= 0 && r.contentLength != total - from) ||
          (r.header('content-encoding') ?? 'identity').toLowerCase() !=
              'identity' ||
          r.header('etag') != tag ||
          r.header('last-modified') != modified) {
        await r.listen(null).cancel();
        await lane.cancel();
        return;
      }
      lane.listen(r);
    } on Exception {
      // 预取失败时保留仍在接收的主路。
      await lane.cancel();
    }
  }

  void _schedule() {
    while (_misses < 2 && _ahead.length < 2 && _next + 65536 <= total) {
      if (_next < _position) _next = _position + stride;
      if (_next + 65536 > total) break;
      final lane = _Lane(_next - overlap, _notify);
      _ahead.add(lane);
      _next += stride;
      unawaited(_fetch(lane));
    }
  }

  void _promote() {
    while (_ahead.isNotEmpty && _position >= _ahead.first.start + overlap) {
      final lane = _ahead.first;
      final skip = _position - lane.start;
      if (!lane.closed &&
          lane.error == null &&
          lane.start + lane.bytes.length <= total &&
          (!lane.done || lane.start + lane.bytes.length == total) &&
          lane.bytes.length >= skip + _main.bytes.length + 8192) {
        final data = lane.bytes.takeBytes();
        var valid = true;
        for (var i = 0; i < overlap; i++) {
          if (data[skip - overlap + i] != _tail[i]) {
            valid = false;
            break;
          }
        }
        if (valid) {
          _ahead.removeAt(0);
          unawaited(_main.cancel());
          _main = lane;
          lane.bytes.add(Uint8List.sublistView(data, skip));
          _misses = 0;
          continue;
        }
        _misses = 2;
        for (final pending in _ahead) {
          unawaited(pending.cancel());
        }
        _ahead.clear();
        return;
      }
      if (!lane.closed && !lane.done && lane.error == null && skip < stride) {
        break;
      }
      _ahead.removeAt(0);
      unawaited(lane.cancel());
      _misses++;
    }
  }

  @override
  Future<bool> moveNext() async {
    while (!_closed) {
      _promote();
      if (_main.bytes.isNotEmpty) {
        final data = _main.bytes.takeBytes();
        if (_main.sub!.isPaused) _main.sub!.resume();
        if (data.length < overlap) {
          _tail.setRange(0, overlap - data.length, _tail, data.length);
          _tail.setRange(overlap - data.length, overlap, data);
        } else {
          _tail.setRange(0, overlap, data, data.length - overlap);
        }
        _position += data.length;
        current = data;
        _schedule();
        return true;
      }
      if (_main.error != null) throw _main.error!;
      if (_main.done) return false;
      await (_waiting = Completer<void>()).future;
    }
    return false;
  }

  @override
  Future<void> cancel() async {
    _closed = true;
    _notify();
    await Future.wait([
      _main.cancel(),
      for (final lane in _ahead) lane.cancel(),
    ]);
  }
}

class _Lane {
  _Lane(this.start, this.notify);
  final int start;
  final void Function() notify;
  final bytes = BytesBuilder(copy: false);
  StreamSubscription<List<int>>? sub;
  Future<void> Function()? release;
  bool done = false, closed = false;
  Object? error;
  void listen(AudioResponse r) {
    sub = r.listen(
      (data) {
        bytes.add(data);
        if (bytes.length >= SegmentReader.stride + SegmentReader.overlap) {
          sub!.pause();
        }
        notify();
      },
      onError: (Object e) {
        error = e;
        notify();
      },
      onDone: () {
        done = true;
        notify();
      },
      cancelOnError: true,
    );
  }

  Future<void> cancel() async {
    if (closed) return;
    closed = true;
    bytes.clear();
    notify();
    await Future.wait([
      if (sub != null) sub!.cancel(),
      if (release != null) release!(),
    ]);
  }
}
