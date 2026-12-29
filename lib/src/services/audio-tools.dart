// ignore_for_file: file_names

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/generated/libmpv/bindings.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import '../models/audio_track.dart';
import '../utils/local_file_url.dart';
import 'audio-runtime.dart';
import 'cache_service.dart';
import 'history_database.dart';
import 'storage_service.dart';

typedef ClipRange = ({int start, int end});
String trackKey(AudioTrack t) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          t.workId,
          t.hash ?? LocalFileUrl.pathFromUrl(t.url) ?? t.id,
        ]),
      ),
    )
    .toString();

class Clips {
  final Database db;
  Clips(this.db);
  static Future<Clips> open([Database? database]) async {
    final db = database ?? await HistoryDatabase.instance.database;
    await db.execute(
      'CREATE TABLE IF NOT EXISTS audio_clips(track TEXT NOT NULL,a INTEGER NOT NULL,b INTEGER NOT NULL,PRIMARY KEY(track,a,b))',
    );
    return Clips(db);
  }

  Future<List<ClipRange>> list(String key) async => [
    for (final row in await db.query(
      'audio_clips',
      where: 'track=?',
      whereArgs: [key],
      orderBy: 'a,b',
    ))
      (start: row['a'] as int, end: row['b'] as int),
  ];
  Future<void> save(String key, ClipRange r) async {
    if (r.start < 0 || r.end <= r.start) throw ArgumentError('片段范围无效');
    await db.insert('audio_clips', {
      'track': key,
      'a': r.start,
      'b': r.end,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<void> remove(String key, ClipRange r) async {
    await db.delete(
      'audio_clips',
      where: 'track=? AND a=? AND b=?',
      whereArgs: [key, r.start, r.end],
    );
  }
}

class AudioTools {
  static const bands = [60, 150, 400, 1000, 2500, 6000, 12000];
  static const presets = <String, List<int>>{
    '原声': [0, 0, 0, 0, 0, 0, 0],
    '人声清晰': [-3, -2, -1, 2, 3, 1, 0],
    '低频增强': [5, 3, 1, 0, 0, 0, 0],
    '柔和夜听': [0, 1, 1, 0, -1, -3, -5],
    '明亮细节': [-1, 0, 0, 0, 1, 3, 2],
  };
  static List<int> gains = presets['原声']!;
  static final loop = ValueNotifier<ClipRange?>(null);
  static late MPV _mpv;
  static int? _handle;
  static List<int> decode(String? value) {
    final parts = value?.split(',');
    if (parts == null || parts.length != bands.length) return presets['原声']!;
    final v = parts.map(int.tryParse).whereType<int>().toList();
    return v.length == bands.length && v.every((x) => x.abs() <= 12)
        ? v
        : presets['原声']!;
  }

  static String filter(List<int> values) {
    final headroom = values.reduce(math.max);
    final parts = [
      if (headroom > 0) 'volume=-${headroom}dB',
      for (int i = 0; i < bands.length; i++)
        if (values[i] != 0) 'equalizer=f=${bands[i]}:t=o:w=1:g=${values[i]}',
    ];
    return parts.isEmpty ? '' : 'lavfi=[${parts.join(",")}]';
  }

  static bool _set(String k, String value) {
    final h = _handle;
    if (h == null) return false;
    return using(
      (a) =>
          _mpv.mpv_set_property_string(
            Pointer<mpv_handle>.fromAddress(h),
            k.toNativeUtf8(allocator: a).cast(),
            value.toNativeUtf8(allocator: a).cast(),
          ) >=
          0,
    );
  }

  static void attach(int h, {String? libraryPath}) {
    _mpv = MPV(DynamicLibrary.open(libraryPath ?? audioRuntimeFile.path));
    _handle = h;
    gains = decode(StorageService.getString('audio_eq_v1'));
    if (filter(gains).isNotEmpty && !_set('af', filter(gains))) {
      gains = presets['原声']!;
    }
  }

  static void detach(int? h) {
    if (h == _handle) {
      _handle = null;
      loop.value = null;
    }
  }

  static Future<bool> equalize(List<int> next) async {
    if (!_set('af', filter(next))) return false;
    gains = List.unmodifiable(next);
    await StorageService.setString('audio_eq_v1', next.join(','));
    return true;
  }

  static bool setLoop(ClipRange? r) {
    if (r == null && loop.value == null) return true;
    if (!_set('ab-loop-b', 'no')) return false;
    loop.value = null;
    if (!_set('ab-loop-a', r == null ? 'no' : '${r.start / 1000}')) {
      return false;
    }
    if (r != null && !_set('ab-loop-b', '${r.end / 1000}')) {
      _set('ab-loop-a', 'no');
      return false;
    }
    loop.value = r;
    return true;
  }
}

// 仅在用户打开工具时分析已落盘音频。保留最近一次结果，不写额外缓存。
class Waveform {
  static String? _key;
  static List<double>? _peaks;
  static Future<List<double>>? _last;
  static Future<List<double>?> load(AudioTrack t, Duration duration) async {
    final hash = CacheService.playingHash ?? t.hash;
    final path =
        LocalFileUrl.pathFromUrl(t.url) ??
        (hash == null ? null : await CacheService.getCachedAudioFile(hash));
    if (path == null) return null;
    final stat = await FileStat.stat(path);
    if (stat.type != FileSystemEntityType.file) return null;
    final key = '$path:${stat.size}:${stat.modified.millisecondsSinceEpoch}';
    while (_last != null) {
      if (_key == key) return _last!;
      await _last!.then<void>((_) {}, onError: (Object _) {});
    }
    if (_key == key && _peaks != null) return _peaks;
    _peaks = null;
    _key = key;
    final ms = duration.inMilliseconds;
    final job = CacheService.hold(
      path,
      () => Isolate.run(() => extract(audioRuntimeFile.path, path, ms)),
    );
    _last = job;
    try {
      return _peaks = await job;
    } finally {
      if (identical(job, _last)) _last = null;
    }
  }

  static List<double> extract(String dll, String path, int ms) {
    // FFmpeg 的日志回调由多个 mpv 实例共享，直接读取本次分析专属的峰值文件。
    final dir = Directory.systemTemp.createTempSync('kiloguard-wave-');
    final output = File(p.join(dir.path, 'peaks.txt'));
    try {
      _analyze(dll, path, ms, output);
      const marker = 'lavfi.astats.Overall.Peak_level=';
      final peaks = <double>[];
      for (final line in output.readAsLinesSync()) {
        if (!line.startsWith(marker)) continue;
        final value = line.substring(marker.length).trim();
        final db = value == '-inf'
            ? double.negativeInfinity
            : double.parse(value);
        peaks.add(math.pow(10, db / 40).toDouble().clamp(0, 1));
      }
      if (peaks.isEmpty) throw StateError('音频没有可用峰值');
      return peaks;
    } finally {
      if (output.existsSync()) output.deleteSync();
      dir.deleteSync();
    }
  }

  static void _analyze(String dll, String path, int ms, File output) {
    final lib = MPV(DynamicLibrary.open(dll));
    final h = lib.mpv_create();
    if (h == nullptr) throw StateError('音频分析器不可用');
    try {
      using((a) {
        Pointer<Int8> str(String s) => s.toNativeUtf8(allocator: a).cast();
        void check(int code) {
          if (code < 0) throw StateError('音频分析失败 $code');
        }

        final samples = (ms * 24 / 1600).ceil().clamp(480, 240000);
        // 先转义 FFmpeg 的路径，再按 UTF-8 长度交给 mpv，保留括号、空格和中文。
        final dest = output.absolute.path
            .replaceAll('\\', '/')
            .replaceAll(':', r'\:')
            .replaceAll("'", r"'\\\''");
        final graph =
            "aresample=24000,asetnsamples=n=$samples,astats=metadata=1:reset=1:measure_perchannel=none:measure_overall=Peak_level,ametadata=mode=print:key=lavfi.astats.Overall.Peak_level:file='$dest'";
        final options = {
          'ao': 'null',
          'ao-null-untimed': 'yes',
          'video': 'no',
          'sub-auto': 'no',
          'audio-file-auto': 'no',
          'load-scripts': 'no',
          'config': 'no',
          'untimed': 'yes',
          'access-references': 'no',
          'af': 'lavfi=%${utf8.encode(graph).length}%$graph',
        };
        for (final e in options.entries) {
          check(lib.mpv_set_option_string(h, str(e.key), str(e.value)));
        }
        check(lib.mpv_initialize(h));
        final args = a<Pointer<Int8>>(3);
        args[0] = str('loadfile');
        args[1] = str(path);
        args[2] = nullptr;
        check(lib.mpv_command(h, args));
        final clock = Stopwatch()..start();
        while (clock.elapsed.inSeconds < 90) {
          final e = lib.mpv_wait_event(h, 0.25).ref;
          if (e.event_id != mpv_event_id.MPV_EVENT_END_FILE) continue;
          if (e.data.cast<mpv_event_end_file>().ref.error < 0)
            throw StateError('无法读取波形');
          return;
        }
        throw StateError('音频分析超时');
      });
    } finally {
      lib.mpv_terminate_destroy(h);
    }
  }
}
