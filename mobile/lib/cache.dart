import 'package:flutter/services.dart';

const cacheChannel = MethodChannel('kiloguard/cache');

// 使用不同的进入和退出阈值，避免网速在临界点波动时反复暂停下载。
bool prioritizePlayback(bool previous, Duration ahead, Duration? remaining) =>
    (remaining == null ||
        ahead + const Duration(milliseconds: 250) < remaining) &&
    ahead < Duration(seconds: previous ? 16 : 5);

bool readyForPreview(Duration ahead, Duration? remaining) =>
    ahead >= const Duration(seconds: 12) ||
    (remaining != null &&
        remaining > Duration.zero &&
        ahead >= remaining - const Duration(milliseconds: 250) &&
        ahead > Duration.zero);

String sizeText(int bytes) => '${(bytes / 1048576).toStringAsFixed(1)} MiB';

class CacheEntry {
  final int bytes, length;
  final String state;
  CacheEntry(this.bytes, this.length, this.state);
  factory CacheEntry.from(List? data) => data == null
      ? CacheEntry(0, -1, 'idle')
      : CacheEntry(data[0], data[1], data[2]);
  bool get done => length > 0 && bytes >= length;
  bool get busy => state == 'running';
  String get label {
    if (done) return '已缓存';
    return switch (state) {
      'preview' => '预加载中',
      'running' =>
        length > 0 ? '缓存中 ${(100 * bytes / length).floor()}%' : '正在连接',
      'range' => '服务器不支持分段，请在线播放',
      'size' => '超过缓存上限，请在线播放',
      'retry' => '下载中断，点击续传',
      _ => bytes > 0 ? '已缓存 ${sizeText(bytes)}，可续传' : '',
    };
  }
}

// 按约 15 秒原始音频估算；无元数据时只按格式选择上限。
int previewSize(String name, bool low, num? bytes, num? seconds) {
  const mib = 1024 * 1024;
  if (low) return mib;
  if (bytes != null && seconds != null && bytes > 0 && seconds > 0) {
    return (bytes / seconds * 15).ceil().clamp(mib, 6 * mib);
  }
  return switch (name.toLowerCase().split('.').last) {
    'wav' => 4 * mib,
    'flac' => 3 * mib,
    _ => mib,
  };
}

class MediaMeter {
  final clock = Stopwatch()..start();
  int? last;
  String sample(Map data, Duration ahead, {int? elapsed}) {
    final count = data['network'] as int? ?? 0;
    final ms = elapsed ?? clock.elapsedMilliseconds;
    final speed = last == null || ms <= 0
        ? 0
        : ((count - last!) * 1000 / ms).round().clamp(0, 1 << 50);
    last = count;
    clock.reset();
    final rate = speed < 1048576
        ? '${(speed / 1024).round()} KiB/s'
        : '${sizeText(speed)}/s';
    return [
      '媒体总速率 $rate',
      '已缓冲 ${ahead.inSeconds.clamp(0, 86400)} 秒',
      '目标 ${data['target'] ?? 45} 秒',
      if (data['preloading'] == true) '预载下一首',
      if ((data['offlineHits'] ?? 0) > 0)
        '离线复用 ${sizeText(data['offlineHits'])}',
    ].join(' · ');
  }
}
