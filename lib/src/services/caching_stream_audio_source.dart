// ignore_for_file: experimental_member_use
import 'dart:io';
import 'package:just_audio/just_audio.dart';

import 'audio_stream_session.dart';
import 'cache_service.dart';
import 'log_service.dart';
import 'storage_service.dart';

class CachingStreamAudioSource extends StreamAudioSource {
  CachingStreamAudioSource({required this.uri, required this.hash});

  final Uri uri;
  final String hash;
  AudioStreamSession? _session;
  bool _disposed = false;

  // 停止后允许原曲重新播放，换曲后禁止旧地址再启动下载。
  Future<void> stop() async {
    final session = _session;
    _session = null;
    await session?.close();
  }

  Future<void> disposeStream() {
    _disposed = true;
    return stop();
  }

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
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
    final data = await session.open(
      start,
      end,
      StorageService.serverCookieHeaders,
    );
    return StreamAudioResponse(
      sourceLength: data.total,
      contentLength: data.length,
      offset: data.offset,
      stream: data.stream,
      contentType: data.type,
      rangeRequestsSupported:
          data.offset != null ||
          (start == null && end == null && data.length != null),
    );
  }
}
