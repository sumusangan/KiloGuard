import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cm;
import 'package:file/file.dart' as fs;
import 'package:file/local.dart';
import 'package:crypto/crypto.dart';
import 'download_path_service.dart';
import 'dart:async';
import 'audio_stream_session.dart';
import 'dart:io';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'storage_service.dart';
import 'download_service.dart';
import 'log_service.dart';
import '../models/download_task.dart';
import '../utils/encoding_utils.dart';

class CacheService {
  static final _log = LogService.instance;
  static final Map<String, _AudioCacheDownload> _audioCacheDownloads = {};

  static bool get preloading => _audioCacheDownloads.isNotEmpty;
  static void cancelPreloads({String? keepHash}) {
    final keep = keepHash == null ? null : _safeAudioHash(keepHash);
    for (final entry in _audioCacheDownloads.entries) {
      if (entry.key != keep) {
        entry.value.cancelToken.cancel('已离开预加载队列');
      }
    }
  }

  static const defaultCacheSizeLimitMB = 1000;
  static const cacheSizeLimitKey = 'cache_size_limit_mb';
  static late Directory root;
  static bool _ready = false;
  static final _pageWrites = <String, Future<void>>{};
  static final _pageName = RegExp(
    r'^work_(detail|tracks)_v2_[a-f0-9]{24}_(\d+)$',
  );
  static late _CoverCache _covers;
  static const _pinKey = 'pinned_audio_works';
  static Set<int> _pins = {};
  static bool pinned(int? id) => id != null && _pins.contains(id);
  static final _pinnedKeys = <String, int>{};
  static int? _audioWork(String name) =>
      _pinnedKeys[name.split('.').first] ??
      int.tryParse(name.replaceFirst('smooth-', '').split('_').first);
  static Future<void> pin(int id, bool value) async {
    final prefs = await StorageService.getPrefs();
    final next = {..._pins};
    if (value) {
      next.add(id);
    } else {
      next.remove(id);
    }
    if (!await prefs.setStringList(
      _pinKey,
      next.map((v) => v.toString()).toList(),
    )) {
      throw const FileSystemException('未能保存缓存保护设置');
    }
    _pins = next;
    if (value) {
      final index = await _workIndex();
      _pinnedKeys.addAll(
        Map.fromEntries(index.entries.where((e) => e.value == id)),
      );
    } else {
      _pinnedKeys.removeWhere((_, v) => v == id);
    }
    await prefs.setString('pin_audio_index', jsonEncode(_pinnedKeys));
  }

  static int days = 30;
  static int limit = defaultCacheSizeLimitMB;
  static String? nextRoot;
  static String? playingHash;
  static final _writes = <String, Future<String?>>{};
  static final _held = <String, int>{};
  static Timer? _timer;
  static Future<void> _maintenance = Future.value();
  static late Directory _defaultRoot;
  static String get defaultPath => _defaultRoot.path;
  static const _marker = 'kikoflu-cache-v1';

  static Future<void> initialize({Directory? base}) async {
    final prefs = await StorageService.getPrefs();
    _pins = (prefs.getStringList(_pinKey) ?? [])
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
    _pinnedKeys.clear();
    final rawIndex = prefs.getString('pin_audio_index');
    if (rawIndex != null) {
      try {
        final index = jsonDecode(rawIndex);
        if (index is Map<String, dynamic>) {
          for (final entry in index.entries) {
            if (entry.value is int && pinned(entry.value))
              _pinnedKeys[entry.key] = entry.value;
          }
        }
      } on FormatException {
        _log.warning('缓存保护索引损坏，按作品编号继续保护');
      }
    }
    _defaultRoot = base ?? await getApplicationCacheDirectory();
    root = _defaultRoot;
    final storedPath = prefs.get('cache_root_v1');
    nextRoot = storedPath is String ? storedPath : null;
    if (nextRoot != null) {
      final candidate = Directory(nextRoot!);
      try {
        if (await _owned(candidate)) root = candidate;
      } on FileSystemException catch (e) {
        _log.warning('缓存盘不可用，使用默认目录：${e.osError?.errorCode}');
      }
    }
    final capacity = prefs.get(cacheSizeLimitKey);
    limit = capacity is int
        ? capacity.clamp(100, 102400)
        : defaultCacheSizeLimitMB;
    final retention = prefs.get('cache_retention_days');
    days = retention is int && [0, 7, 30, 90, 180].contains(retention)
        ? retention
        : 30;
    Directory images;
    try {
      images = await _folder('covers-v1');
      if (root.path != defaultPath) {
        final test = File(
          p.join(root.path, 'write-${DateTime.now().microsecondsSinceEpoch}'),
        );
        await test.create(exclusive: true);
        await test.delete();
      }
    } on FileSystemException {
      if (root.path == defaultPath) rethrow;
      root = _defaultRoot;
      images = await _folder('covers-v1');
    }
    _covers = _CoverCache(images);
    CachedNetworkImageProvider.defaultCacheManager = _covers;
    _ready = true;
  }

  static Future<bool> _owned(Directory dir) async {
    if (p.basename(dir.path) != _marker ||
        !p.isAbsolute(dir.path) ||
        await FileSystemEntity.type(dir.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      return false;
    }
    final file = File(p.join(dir.path, '.owner'));
    return await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.file &&
        await file.readAsString() == _marker;
  }

  static Future<void> setRoot(String? parent) async {
    final prefs = await StorageService.getPrefs();
    if (parent == null) {
      await prefs.remove('cache_root_v1');
      nextRoot = null;
      return;
    }
    final dir = Directory(
      p.join(await Directory(parent).resolveSymbolicLinks(), _marker),
    );
    final downloads = await DownloadPathService.getDownloadDirectory();
    final downloadsPath = await downloads.resolveSymbolicLinks();
    if (p.equals(dir.path, downloadsPath) ||
        p.isWithin(downloadsPath, dir.path) ||
        p.isWithin(dir.path, downloadsPath) ||
        p.isWithin(root.path, dir.path) ||
        p.isWithin(defaultPath, dir.path)) {
      throw const FileSystemException('请选择独立于下载和缓存目录的位置');
    }
    if (await FileSystemEntity.type(dir.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      await dir.create();
      await File(
        p.join(dir.path, '.owner'),
      ).writeAsString(_marker, flush: true);
    }
    if (!await _owned(dir)) throw const FileSystemException('同名目录不属于本应用');
    final probe = File(
      p.join(dir.path, 'write-${DateTime.now().microsecondsSinceEpoch}'),
    );
    await probe.create(exclusive: true);
    await probe.delete();
    await prefs.setString('cache_root_v1', dir.path);
    nextRoot = dir.path;
  }

  static Future<Directory> _folder(String name) async {
    final dir = Directory(p.join(root.path, name));
    if (await FileSystemEntity.type(dir.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FileSystemException('缓存目录不能是链接');
    }
    return dir.create(recursive: true);
  }

  static Future<Directory> _getAudioCacheDirectory() =>
      _folder('kikoeru_audio_cache');
  static Future<Directory> _getCacheDirectory() => _folder('kikoeru_cache');
  static String _safeAudioHash(String value) {
    if (RegExp(r'^[0-9]{1,12}/[A-Za-z0-9_-]{1,120}$').hasMatch(value)) {
      return value.replaceAll('/', '_');
    }
    if (RegExp(r'^[a-zA-Z0-9_-]{1,150}$').hasMatch(value) &&
        !RegExp(
          r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$',
          caseSensitive: false,
        ).hasMatch(value)) {
      return value;
    }
    return 'h-${sha256.convert(utf8.encode(value))}';
  }

  static Future<T> hold<T>(String path, Future<T> Function() action) async {
    _held[path] = (_held[path] ?? 0) + 1;
    try {
      return await action();
    } finally {
      if (_held[path] == 1) {
        _held.remove(path);
      } else {
        _held[path] = _held[path]! - 1;
      }
      schedule();
    }
  }

  static bool _busy(File f) {
    final name = p.basename(f.path);
    final key = name.split('.').first;
    return _held.containsKey(f.path) ||
        _writes.containsKey(f.path) ||
        _writes.containsKey(f.path.replaceFirst(RegExp(r'\.writing$'), '')) ||
        AudioStreamSession.busy(f) ||
        _audioCacheDownloads.containsKey(key) ||
        (playingHash != null && _safeAudioHash(playingHash!) == key);
  }

  static bool _expired(DateTime stamp) =>
      days > 0 && DateTime.now().difference(stamp) > Duration(days: days);
  static Future<bool> _hit(File file, {int? expected}) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return false;
    }
    final stat = await file.stat();
    if (stat.size <= 0 ||
        (expected != null && stat.size != expected) ||
        (_expired(stat.modified) &&
            !(file.path.endsWith('.audio') &&
                pinned(_audioWork(p.basename(file.path)))))) {
      return false;
    }
    try {
      await file.setLastModified(DateTime.now());
    } on FileSystemException catch (e) {
      _log.warning('无法更新缓存访问时间：${e.osError?.errorCode}');
    }
    return true;
  }

  static Future<void> close() async {
    await Future.wait(_pageWrites.values.toList());
    _ready = false;
    AudioStreamSession.drainIdle();
    _timer?.cancel();
    _timer = null;
    await _maintenance;
    await _covers.dispose();
  }

  static void schedule() {
    _timer ??= Timer(const Duration(seconds: 3), () {
      _timer = null;
      unawaited(
        checkAndCleanCache().catchError((Object e) {
          _log.warning('后台缓存检查失败：${e.runtimeType}');
        }),
      );
    });
  }

  static Future<void> configure(int mb, int idleDays) async {
    if (mb < 100 || mb > 102400 || ![0, 7, 30, 90, 180].contains(idleDays)) {
      throw ArgumentError('缓存设置超出范围');
    }
    final prefs = await StorageService.getPrefs();
    await prefs.setInt(cacheSizeLimitKey, mb);
    await prefs.setInt('cache_retention_days', idleDays);
    limit = mb;
    days = idleDays;
    await checkAndCleanCache(force: true);
  }

  static Future<File> _audioFinalFile(String hash) async {
    final safeHash = _safeAudioHash(hash);
    final cacheDir = await _getAudioCacheDirectory();
    return File(p.join(cacheDir.path, '$safeHash.audio'));
  }

  static Future<File> _audioTempFile(String hash) async {
    final safeHash = _safeAudioHash(hash);
    final cacheDir = await _getAudioCacheDirectory();
    return File(p.join(cacheDir.path, '$safeHash.audio.part'));
  }

  static Future<void> resetAudioCachePartial(String hash) async {
    final file = await _audioTempFile(hash);
    if (!AudioStreamSession.busy(file)) {
      await _removeFile(file);
      await _removeFile(AudioStreamSession.marker(file));
    }
  }

  static Future<void> _removeFile(File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) ==
        FileSystemEntityType.file) {
      await file.delete();
    }
  }

  static Future<File> prepareAudioCacheTempFile(String hash) async {
    final file = await _audioTempFile(hash);
    if (await FileSystemEntity.type(file.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FileSystemException('缓存文件不能是链接');
    }
    return file.create();
  }

  static Future<bool> isAudioCachePath(String path, String hash) async =>
      p.equals(
        p.normalize(path),
        p.normalize((await _audioFinalFile(hash)).path),
      );

  static Future<bool> finalizeAudioCacheFile(
    String hash, {
    required int expectedSize,
  }) async {
    final temp = await _audioTempFile(hash);
    if (expectedSize <= 0 ||
        !await temp.exists() ||
        await temp.length() != expectedSize) {
      return false;
    }
    final target = await _audioFinalFile(hash);
    final stamp = File('${target.path}.size');
    await File(
      '${stamp.path}.writing',
    ).writeAsString('$expectedSize', flush: true);
    await File('${stamp.path}.writing').rename(stamp.path);
    await temp.rename(target.path);
    if (root.path == defaultPath) {
      final prefs = await StorageService.getPrefs();
      await prefs.setInt(
        'audio_cache_meta_${_safeAudioHash(hash)}',
        DateTime.now().millisecondsSinceEpoch,
      );
    }
    schedule();
    return true;
  }

  static Future<void> invalidateAudioCache(String hash) async {
    final file = await _audioFinalFile(hash);
    if (AudioStreamSession.busy(file) || _held.containsKey(file.path)) return;
    await _removeFile(file);
    await _removeFile(File('${file.path}.size'));
    await resetAudioCachePartial(hash);
  }

  // 仅把可验证、已停止写入且更长的连续前缀交给下载器。
  static Future<void> seedDownload(String hash, File destination) async {
    final part = await _audioTempFile(hash);
    if (_busy(part) || !await part.exists()) return;
    final stage = File(
      '${destination.path}.${DateTime.now().microsecondsSinceEpoch}.seed',
    );
    await hold(
      part.path,
      () => AudioStreamSession.withIdlePart(part, () async {
        try {
          final info = await AudioStreamSession.resumeInfo(part);
          if (info == null) return;
          final existing = await AudioStreamSession.resumeInfo(destination);
          // 保留更长、可靠的下载前缀；空文件和无有效标记的旧前缀可替换。
          if (existing != null && existing.size >= info.size) return;
          if (AudioStreamSession.busy(destination)) return;
          await part.copy(stage.path);
          if (await stage.length() != info.size) return;
          await AudioStreamSession.marker(
            destination,
          ).writeAsString('${info.total}\n${info.tag}', flush: true);
          await stage.rename(destination.path);
        } on FileSystemException catch (e) {
          _log.warning('下载未采用播放前缀：${e.osError?.errorCode}');
        } finally {
          await _removeFile(stage);
        }
      }),
    );
  }

  static String scope(String? host, String? token) => sha256
      .convert(utf8.encode(jsonEncode([host, token])))
      .toString()
      .substring(0, 24);
  static int _epoch = 0;
  static int get epoch => _epoch;
  // 首屏快照单独写入缓存目录，避免扩大 Windows 偏好设置文件。
  static Future<Map<String, dynamic>?> readListing(
    String key, {
    Duration maxAge = const Duration(minutes: 15),
  }) async {
    try {
      final file = await _resource(0, key, 'listing');
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final stat = await file.stat();
      final age = DateTime.now().difference(stat.modified);
      if (age.isNegative ||
          age > maxAge ||
          stat.size > 1048576 ||
          _expired(stat.modified)) {
        return null;
      }
      final value = jsonDecode(await file.readAsString());
      if (value is Map<String, dynamic> &&
          value['works'] is List &&
          value['pagination'] is Map<String, dynamic>) {
        return value;
      }
    } on FileSystemException catch (e) {
      _log.warning('作品列表快照读取失败：${e.osError?.errorCode}');
    } on FormatException {
      _log.warning('忽略损坏的作品列表快照');
    }
    return null;
  }

  static Future<void> saveListing(
    String key,
    Map<String, dynamic> data,
    int epoch,
  ) async {
    try {
      final file = await _resource(0, key, 'listing');
      if (_epoch != epoch) return;
      final bytes = utf8.encode(
        jsonEncode({
          'works': data['works'],
          'pagination': data['pagination'],
          if (data['_listingTag'] is String) '_listingTag': data['_listingTag'],
        }),
      );
      if (bytes.length > 1048576) return;
      await _save(file, (path) async {
        await File(path).writeAsBytes(bytes);
      });
    } on FileSystemException catch (e) {
      _log.warning('作品列表快照写入失败：${e.osError?.errorCode}');
    }
  }

  static Future<void> storePage(String key, Object value, int epoch) async {
    if (!_ready || epoch != _epoch) return;
    final match = _pageName.firstMatch(key);
    if (match == null) return;
    final previous = _pageWrites[key];
    Future<void> write() async {
      try {
        if (previous != null) await previous;
        final file = await _resource(int.parse(match[2]!), key, 'page');
        if (epoch != _epoch) return;
        final saved = await _save(file, (path) async {
          await File(path).writeAsString(jsonEncode(value));
        });
        if (saved != null) {
          final prefs = await StorageService.getPrefs();
          if (prefs.containsKey(key)) await prefs.remove(key);
        }
      } on FileSystemException catch (e) {
        _log.warning('页面缓存写入失败：${e.osError?.errorCode}');
      }
    }

    final operation = write();
    _pageWrites[key] = operation;
    try {
      await operation;
    } finally {
      if (identical(_pageWrites[key], operation)) _pageWrites.remove(key);
    }
  }

  static Future<T?> readPage<T>(String key) async {
    final match = _pageName.firstMatch(key);
    if (_ready && match != null) {
      final pending = _pageWrites[key];
      if (pending != null) await pending;
      try {
        final file = await _resource(int.parse(match[2]!), key, 'page');
        final type = await FileSystemEntity.type(file.path, followLinks: false);
        if (type == FileSystemEntityType.file) {
          final age = DateTime.now().difference(await file.lastModified());
          if (age.isNegative || age >= const Duration(hours: 24)) return null;
          final value = jsonDecode(await file.readAsString());
          return value is T ? value : null;
        }
      } on FormatException {
        return null;
      } on FileSystemException {
        return null;
      }
    }
    // 兼容旧版本已经写入 Windows 偏好设置的缓存。
    final prefs = await StorageService.getPrefs();
    final raw = prefs.get(key);
    if (raw == null) return null;
    if (raw is String) {
      try {
        final item = jsonDecode(raw);
        if (item is List &&
            item.length == 2 &&
            item.first is int &&
            item.last is T) {
          final age =
              DateTime.now().millisecondsSinceEpoch - (item.first as int);
          if (age >= 0 && age < const Duration(hours: 24).inMilliseconds) {
            return item.last as T;
          }
        }
      } on FormatException {
        _log.warning('作品缓存损坏，将重新请求');
      }
    }
    await prefs.remove(key);
    return null;
  }

  static Future<void> invalidateWorkDetailCache(int workId) async {
    _epoch++;
    if (_ready) {
      await Future.wait(_pageWrites.values.toList());
      final dir = await _getCacheDirectory();
      await for (final file in dir.list(followLinks: false)) {
        final name = p.basename(file.path);
        if (file is File &&
            name.startsWith('${workId}_work_detail_v2_') &&
            name.endsWith('_${workId}_page')) {
          await _removeFile(file);
        }
      }
    }
    final prefs = await StorageService.getPrefs();
    for (final key in prefs.getKeys().where(
      (k) => k.startsWith('work_detail_') && k.endsWith('_$workId'),
    )) {
      await prefs.remove(key);
    }
  }

  static Future<String?> cacheAudioFile({
    required String hash,
    required String url,
  }) {
    final key = _safeAudioHash(hash);
    final existing = _audioCacheDownloads[key];
    if (existing != null) return existing.future;
    final cancelToken = CancelToken();
    final future = _cacheAudioFile(hash, url, cancelToken).whenComplete(() {
      _audioCacheDownloads.remove(key);
    });
    _audioCacheDownloads[key] = _AudioCacheDownload(future, cancelToken);
    return future;
  }

  static Future<String?> _cacheAudioFile(
    String hash,
    String url,
    CancelToken cancel,
  ) async {
    final session = AudioStreamSession(
      Uri.parse(url),
      () => prepareAudioCacheTempFile(hash),
      (size) async {
        if (!await finalizeAudioCacheFile(hash, expectedSize: size)) {
          throw const FileSystemException('音频预加载不完整');
        }
      },
      (e) => _log.warning('预加载写入失败：$e'),
      downloadOnly: true,
    );
    unawaited(cancel.whenCancel.then((_) => session.close()));
    try {
      await session.download(StorageService.serverCookieHeaders);
      schedule();
      return (await _audioFinalFile(hash)).path;
    } catch (error) {
      if (cancel.isCancelled) return null;
      _log.warning('预加载失败，将使用播放请求：$error');
      return null;
    } finally {
      await session.close();
    }
  }

  /// Waits briefly for a preload of [hash] to finish. If it is still active,
  /// cancels it and waits for the transfer to release the shared `.audio.part` file
  /// before streaming playback starts using that file.
  static Future<void> waitForAudioWriter(
    String hash,
    CancelToken cancel,
  ) async {
    final file = await _audioTempFile(hash);
    while (!cancel.isCancelled &&
        (AudioStreamSession.busy(file) ||
            _audioCacheDownloads.containsKey(_safeAudioHash(hash)))) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }

  static Future<String?> settleAudioCacheDownload(
    String hash, {
    Duration timeout = const Duration(milliseconds: 300),
  }) async {
    final operation = _audioCacheDownloads[_safeAudioHash(hash)];
    if (operation != null) {
      try {
        await operation.future.timeout(timeout);
      } on TimeoutException {
        operation.cancelToken.cancel('Audio playback needs the cache file');
        await operation.future;
      }
    }
    // Always recheck after settling. The download may have completed between
    // the caller's cache miss and the operation lookup above.
    return getCachedAudioFile(hash);
  }

  // 获取缓存的音频文件（基于 hash）
  static Future<String?> getCachedAudioFile(String hash) async {
    final downloaded = await _getDownloadedAudioFile(hash);
    if (downloaded != null) return downloaded;
    try {
      final file = await _audioFinalFile(hash);
      if (!await file.exists()) return null;
      return await hold(file.path, () async {
        final stamp = File('${file.path}.size');
        int? expected;
        if (await stamp.exists()) {
          if (await stamp.length() > 24) return null;
          expected = int.tryParse(await stamp.readAsString());
          if (expected == null || expected <= 0) return null;
        } else {
          final prefs = await StorageService.getPrefs();
          if (prefs.getInt('audio_cache_meta_${_safeAudioHash(hash)}') ==
              null) {
            return null;
          }
        }
        if (!await _hit(file, expected: expected)) return null;
        return file.path;
      });
    } on FormatException {
      return null;
    } on FileSystemException catch (e) {
      _log.warning('音频缓存不可用：${e.osError?.errorCode}');
      return null;
    }
  }

  static Future<File> _resource(int id, String hash, String kind) async {
    final suffix = kind == 'text.txt' ? 'text.txt' : _safeAudioHash(kind);
    final dir = await _getCacheDirectory();
    return File(p.join(dir.path, '${id}_${_safeAudioHash(hash)}_$suffix'));
  }

  static Future<String?> _save(
    File file,
    Future<void> Function(String) writer,
  ) {
    return _writes.putIfAbsent(file.path, () async {
      final staging = File('${file.path}.writing');
      try {
        await _removeFile(staging);
        if (await FileSystemEntity.type(staging.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw const FileSystemException('临时文件路径不可用');
        }
        await writer(staging.path);
        if (await staging.length() == 0) return null;
        await staging.rename(file.path);
        schedule();
        return file.path;
      } finally {
        try {
          await _removeFile(staging);
        } finally {
          _writes.remove(file.path);
        }
      }
    });
  }

  static Future<String?> cacheFileResource({
    required int workId,
    required String hash,
    required String fileType,
    required String url,
    required Dio dio,
  }) async {
    try {
      final local = await _getDownloadedFile(workId, hash, null);
      if (local != null) return local;
      final file = await _resource(workId, hash, fileType);
      if (await _hit(file)) return file.path;
      return await _save(file, (path) async {
        await dio.download(
          url,
          path,
          options: Options(headers: StorageService.serverCookieHeaders),
        );
      });
    } on DioException catch (e) {
      _log.warning('资源下载失败：${e.type}');
    } on FileSystemException catch (e) {
      _log.warning('资源写入失败：${e.osError?.errorCode}');
    }
    return null;
  }

  static Future<String?> getCachedFileResource({
    required int workId,
    required String hash,
    required String fileType,
  }) async {
    try {
      final file = await _resource(workId, hash, fileType);
      return await _hit(file) ? file.path : null;
    } on FileSystemException {
      return null;
    }
  }

  static Future<void> cacheTextContent({
    required int workId,
    required String hash,
    required String content,
  }) async {
    try {
      final file = await _resource(workId, hash, 'text.txt');
      await _save(file, (path) async {
        await File(path).writeAsString(content, flush: true);
      });
    } on FileSystemException catch (e) {
      _log.warning('文本缓存写入失败：${e.osError?.errorCode}');
    }
  }

  static Future<String?> getCachedTextContent({
    required int workId,
    required String hash,
    String? fileName,
  }) async {
    try {
      final local = await _getDownloadedFile(workId, hash, fileName);
      if (local != null) {
        return await EncodingUtils.readFileAsString(File(local));
      }
      final file = await _resource(workId, hash, 'text.txt');
      if (await _hit(file)) {
        return await hold(
          file.path,
          () => EncodingUtils.readFileAsString(file),
        );
      }
    } on FileSystemException catch (e) {
      _log.warning('文本缓存读取失败：${e.osError?.errorCode}');
    }
    return null;
  }

  static bool _page(String k) =>
      k.startsWith('work_detail_') || k.startsWith('work_tracks_');
  static bool _legacy(String k) =>
      k.startsWith('file_cache_meta_') ||
      k.startsWith('text_cache_meta_') ||
      k.startsWith('audio_cache_meta_');
  static Future<List<CacheEntry>> inventory({bool byWork = true}) async {
    final entries = <CacheEntry>[];
    final prefs = await StorageService.getPrefs();
    for (final key in prefs.getKeys().where(_page)) {
      final value = prefs.get(key);
      if (value is! String) continue;
      final v2 = key.contains('_v2_');
      final ms = v2
          ? int.tryParse(RegExp(r'^\[(\d+),').firstMatch(value)?.group(1) ?? '')
          : prefs.get(
              key.replaceFirst(
                RegExp('_([0-9]+)\$'),
                '_time_${key.split('_').last}',
              ),
            );
      final date = ms is int && ms >= 0 && ms <= 8640000000000000
          ? DateTime.fromMillisecondsSinceEpoch(ms)
          : DateTime.fromMillisecondsSinceEpoch(0);
      entries.add(
        CacheEntry(
          '作品信息',
          utf8.encode(value).length,
          date,
          key: key,
          workId: int.tryParse(key.split('_').last),
        ),
      );
    }
    final images = {
      for (final obj in await _covers.config.repo.getAllObjects())
        obj.relativePath: obj,
    };
    final groups = byWork ? await _workIndex() : <String, int>{};
    for (final folder in [
      'kikoeru_cache',
      'kikoeru_audio_cache',
      'covers-v1',
      'just_audio_cache',
    ]) {
      final dir = Directory(p.join(root.path, folder));
      if (await FileSystemEntity.type(dir.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      await for (final file in dir.list(followLinks: false)) {
        if (file is! File) continue;
        final name = p.basename(file.path);
        final stat = await file.stat();
        if (stat.type != FileSystemEntityType.file) continue;
        if (folder == 'kikoeru_audio_cache' &&
            !RegExp(
              r'\.audio(\.size(\.writing)?|\.part(\.resume\.downloading)?)?$',
            ).hasMatch(name))
          continue;
        if (folder == 'kikoeru_cache' && !RegExp(r'^\d+_').hasMatch(name))
          continue;
        final isCover = folder == 'covers-v1';
        final obj = isCover ? images[name] : null;
        final listing = folder == 'kikoeru_cache' && name.endsWith('_listing');
        final pageFile = folder == 'kikoeru_cache' && name.endsWith('_page');
        final kind = listing || pageFile
            ? '作品信息'
            : isCover
            ? '封面'
            : folder == 'kikoeru_cache'
            ? '文本及附件'
            : name.endsWith('.part') || name.endsWith('.downloading')
            ? '未完成音频'
            : '完整音频';
        final workId = listing
            ? null
            : isCover
            ? int.tryParse(obj?.key.split('_').last ?? '')
            : folder == 'kikoeru_cache'
            ? int.tryParse(name.split('_').first)
            : groups[name.split('.').first] ??
                  (folder == 'kikoeru_audio_cache' ? _audioWork(name) : null);
        if (name.endsWith('.audio.size') ||
            name.endsWith('.resume.downloading')) {
          final parent = File(
            file.path.replaceFirst(
              RegExp(r'(\.size|\.resume\.downloading)$'),
              '',
            ),
          );
          if (await parent.exists()) continue;
        }
        entries.add(
          CacheEntry(
            kind,
            stat.size,
            obj?.touched ?? stat.modified,
            file: file,
            key: obj?.key,
            workId: workId,
          ),
        );
      }
    }
    entries.sort((a, b) => a.time.compareTo(b.time));
    return entries;
  }

  static Future<Map<String, int>> _workIndex() async {
    final prefs = await StorageService.getPrefs();
    final result = <String, int>{};
    void visit(Object? node, int id) {
      if (node is List) {
        for (final item in node) {
          visit(item, id);
        }
      }
      if (node is Map) {
        if (node['hash'] is String) {
          result[_safeAudioHash(node['hash'])] = id;
          result[_safeAudioHash('smooth-${node['hash']}')] = id;
        }
        if (node['children'] is List) visit(node['children'], id);
      }
    }

    for (final k in prefs.getKeys().where(
      (k) => k.startsWith('work_tracks_'),
    )) {
      final id = int.tryParse(k.split('_').last);
      final s = prefs.get(k);
      if (id == null || s is! String) continue;
      try {
        final data = jsonDecode(s);
        visit(
          k.startsWith('work_tracks_v2_') && data is List && data.length == 2
              ? data.last
              : data,
          id,
        );
      } on FormatException {
        continue;
      }
    }
    final dir = await _getCacheDirectory();
    await for (final file in dir.list(followLinks: false)) {
      if (file is! File) continue;
      final name = p.basename(file.path);
      if (!name.contains('_work_tracks_v2_') || !name.endsWith('_page'))
        continue;
      final id = int.tryParse(name.split('_').first);
      if (id == null) continue;
      try {
        visit(jsonDecode(await file.readAsString()), id);
      } on FileSystemException {
        continue;
      } on FormatException {
        continue;
      }
    }
    return result;
  }

  static int bytes(Iterable<CacheEntry> items) =>
      items.fold(0, (n, e) => n + e.size);
  static Future<int> getCacheSize() async =>
      bytes(await inventory(byWork: false));
  static Future<void> checkAndCleanCache({bool force = false}) async {
    await clean();
  }

  static Future<int> clean({String? category, int? workId, bool all = false}) {
    final op = _maintenance.then((_) => _sweep(category, workId, all));
    _maintenance = op.then<void>(
      (_) {},
      onError: (Object e) {
        _log.warning('维护中断：${e.runtimeType}');
      },
    );
    return op;
  }

  static Future<int> _sweep(String? category, int? workId, bool all) async {
    final manual = all || category != null || workId != null;
    if (manual) {
      _epoch++;
      await Future.wait(_pageWrites.values.toList());
    }
    if (all || category == '未完成音频') cancelPreloads();
    final entries = await inventory(byWork: workId != null || _pins.isNotEmpty);
    final prefs = await StorageService.getPrefs();
    var used = bytes(entries);
    final now = DateTime.now();
    var skipped = 0;
    final retained = <CacheEntry>[];
    Future<void> drop(CacheEntry e) async {
      if (!manual &&
          pinned(e.workId) &&
          (e.kind == '完整音频' || e.kind == '未完成音频')) {
        return;
      }
      final file = e.file;
      try {
        if (file == null) {
          final key = e.key!;
          final val = prefs.get(key);
          if (val is! String) return;
          if (key.contains('_v2_') &&
              !val.startsWith('[${e.time.millisecondsSinceEpoch},')) {
            skipped++;
            return;
          }
          await prefs.remove(key);
          if (!key.contains('_v2_')) {
            await prefs.remove(
              key.replaceFirst(
                RegExp('_([0-9]+)\$'),
                '_time_${key.split('_').last}',
              ),
            );
          }
        } else {
          if (_busy(file) || e.kind == '封面' && _covers.active > 0) {
            skipped++;
            return;
          }
          if (e.kind == '封面' && e.key != null) {
            final repo = _covers.config.repo;
            final obj = await repo.get(e.key!);
            if (obj == null ||
                obj.relativePath != p.basename(file.path) ||
                _covers.active > 0) {
              skipped++;
              return;
            }
            await _removeFile(file);
            if (obj.id != null) await repo.delete(obj.id!);
          } else {
            final stat = await file.stat();
            if (stat.type == FileSystemEntityType.notFound) return;
            if (stat.size != e.size || stat.modified != e.time || _busy(file)) {
              skipped++;
              return;
            }
            await file.delete();
            if (file.path.endsWith('.part')) {
              await _removeFile(AudioStreamSession.marker(file));
            }
            if (file.path.endsWith('.audio')) {
              await _removeFile(File('${file.path}.size'));
              if (root.path == defaultPath)
                await prefs.remove(
                  'audio_cache_meta_${p.basenameWithoutExtension(file.path)}',
                );
            }
          }
        }
        used -= e.size;
      } on FileSystemException catch (e) {
        skipped++;
        _log.warning('缓存文件占用或不可访问：${e.osError?.errorCode}');
      }
    }

    for (final e in entries) {
      if (manual) {
        if (all || e.kind == category || workId != null && e.workId == workId) {
          await drop(e);
        }
      } else {
        final old = e.file == null
            ? now.difference(e.time) >= const Duration(hours: 24)
            : e.kind == '未完成音频' || e.file!.path.endsWith('.writing')
            ? now.difference(e.time) > const Duration(days: 7)
            : _expired(e.time);
        if (old) {
          await drop(e);
        } else {
          retained.add(e);
        }
      }
    }
    final max = limit * 1024 * 1024;
    if (!manual && used > max) {
      for (final e in retained) {
        if (used <= max * 0.85) break;
        await drop(e);
      }
    }
    if (all) {
      for (final k in prefs.getKeys().where(_legacy)) {
        if (!k.startsWith('audio_cache_meta_')) await prefs.remove(k);
      }
    }
    if (all || category == '封面') PaintingBinding.instance.imageCache.clear();
    return skipped;
  }

  static Future<String?> _getDownloadedAudioFile(String hash) async {
    try {
      final downloadService = DownloadService.instance;
      final tasks = downloadService.tasks;

      // 查找已完成的下载任务
      for (final task in tasks) {
        if (task.hash == hash && task.status == DownloadStatus.completed) {
          final filePath = await downloadService.getDownloadedFilePath(
            task.workId,
            hash,
          );
          if (filePath != null) {
            final file = File(filePath);
            if (await file.exists()) {
              return filePath;
            }
          }
        }
      }

      return null;
    } catch (e) {
      _log.captureOutput('[Cache] 获取下载文件失败: $e');
      return null;
    }
  }

  // 从下载服务中获取已下载的文件（通用）
  static Future<String?> _getDownloadedFile(
    int workId,
    String hash,
    String? fileName,
  ) async {
    try {
      final downloadService = DownloadService.instance;

      // 处理可能的 workId/hash 格式
      String actualHash = hash;
      if (hash.contains('/')) {
        final parts = hash.split('/');
        if (parts.length == 2) {
          actualHash = parts[1]; // 使用文件hash部分
        }
      }

      // 1. 先检查 DownloadService 管理的下载任务
      final filePath = await downloadService.getDownloadedFilePath(
        workId,
        actualHash,
      );
      if (filePath != null) {
        final file = File(filePath);
        if (await file.exists()) {
          return filePath;
        }
      }

      // 2. 如果提供了文件名，检查手动复制的文件
      if (fileName != null && fileName.isNotEmpty) {
        try {
          final downloadDir = await downloadService.getDownloadDirectory();
          final workDir = Directory(
            p.join(downloadDir.path, workId.toString()),
          );

          if (await workDir.exists()) {
            // 递归查找匹配文件名的文件
            await for (final entity in workDir.list(recursive: true)) {
              if (entity is File) {
                final entityFileName = entity.path
                    .split(Platform.pathSeparator)
                    .last;
                // 精确匹配文件名
                if (entityFileName == fileName) {
                  _log.captureOutput('[Cache] 找到手动复制的文件: ${entity.path}');
                  return entity.path;
                }
              }
            }
          }
        } catch (e) {
          _log.captureOutput('[Cache] 检查手动复制文件失败: $e');
        }
      }

      return null;
    } catch (e) {
      _log.captureOutput('[Cache] 获取下载文件失败: $e');
      return null;
    }
  }

  // 格式化字节大小为可读字符串
  static String formatBytes(int bytes) {
    if (bytes < 1024) {
      return '$bytes B';
    } else if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(2)} KB';
    } else if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
    } else {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
  }

  // 获取格式化的缓存大小字符串
  static Future<String> getFormattedCacheSize() async {
    final size = await getCacheSize();
    return formatBytes(size);
  }
}

class _AudioCacheDownload {
  const _AudioCacheDownload(this.future, this.cancelToken);

  final Future<String?> future;
  final CancelToken cancelToken;
}

class CacheEntry {
  final String kind;
  final int size;
  final DateTime time;
  final File? file;
  final String? key;
  final int? workId;
  CacheEntry(
    this.kind,
    this.size,
    this.time, {
    this.file,
    this.key,
    this.workId,
  });
}

class _CoverFiles implements cm.FileSystem {
  final Directory dir;
  _CoverFiles(this.dir);
  @override
  Future<fs.File> createFile(String name) async {
    if (name != p.basename(name) ||
        name == '.' ||
        name == '..' ||
        name.contains(':')) {
      throw const FileSystemException('无效封面文件名');
    }
    final path = p.join(dir.path, name);
    if (await FileSystemEntity.type(path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FileSystemException('封面不能使用链接');
    }
    return const LocalFileSystem().file(path);
  }
}

class _CoverCache extends cm.CacheManager with cm.ImageCacheManager {
  int active = 0;
  _CoverCache(Directory dir)
    : super(
        cm.Config(
          'kikoflu-private-covers-v1',
          // 限制后台封面连接，给详情和音频留出带宽。
          fileService: cm.HttpFileService()..concurrentFetches = 4,
          fileSystem: _CoverFiles(dir),
          repo: cm.JsonCacheInfoRepository.withFile(
            File(p.join(dir.parent.path, 'covers-v1.json')),
          ),
          stalePeriod: const Duration(days: 3650),
          maxNrOfCacheObjects: 5000,
        ),
      );
  @override
  Stream<cm.FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    active++;
    try {
      await for (final event in super.getFileStream(
        url,
        key: key,
        headers: headers,
        withProgress: withProgress,
      )) {
        if (event is cm.FileInfo && event.source == cm.FileSource.Online) {
          CacheService.schedule();
        }
        yield event;
      }
    } finally {
      active--;
    }
  }
}
