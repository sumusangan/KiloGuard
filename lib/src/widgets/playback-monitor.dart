import 'dart:async';
import 'package:flutter/material.dart';
import '../services/audio_player_service.dart';
import '../services/audio_stream_session.dart';
import '../services/cache_service.dart';

class PlaybackMonitor extends StatefulWidget {
  const PlaybackMonitor({super.key});
  @override
  State<PlaybackMonitor> createState() => _PlaybackMonitorState();
}

class _PlaybackMonitorState extends State<PlaybackMonitor> {
  final player = AudioPlayerService.instance;
  late final Timer timer;
  final clock = Stopwatch();
  AudioStreamSession? previous;
  int speed = 0, received = 0;
  bool switching = false;
  String? feedback;

  Future<void> switchQuality(bool smooth) async {
    setState(() {
      switching = true;
      feedback = null;
    });
    try {
      final ok = await player.changeQuality(smooth);
      feedback = ok ? '已按原进度切换' : '切换未完成，请检查当前音源';
    } on Exception {
      feedback = '目标音源暂不可用，请稍后重试';
    } finally {
      if (mounted) setState(() => switching = false);
    }
  }

  @override
  void initState() {
    super.initState();
    sample();
    timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(sample));
  }

  void sample() {
    final s = player.networkSession;
    final current = s?.receivedBytes ?? 0;
    final elapsed = clock.elapsedMilliseconds;
    speed = s == previous && elapsed > 0
        ? ((current - received) * 1000 / elapsed).round()
        : 0;
    previous = s;
    received = current;
    clock
      ..reset()
      ..start();
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = player.networkSession;
    final total = s?.mediaBytes;
    final saved = s?.savedBytes ?? 0;
    final ahead = player.bufferAhead;
    final remaining = (player.duration ?? Duration.zero) - player.position;
    const fmt = CacheService.formatBytes;
    final seconds = ahead.inMilliseconds / 1000;
    final rate = total != null && (player.duration?.inMilliseconds ?? 0) > 0
        ? total * 1000 / player.duration!.inMilliseconds * player.playbackRate
        : null;
    return AlertDialog(
      title: const Text('网络与缓冲'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                player.playbackSource,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              if (player.canChangeQuality) ...[
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('原音')),
                    ButtonSegment(value: true, label: Text('流畅')),
                  ],
                  selected: {player.smoothPlaying},
                  onSelectionChanged: switching
                      ? null
                      : (v) => switchQuality(v.single),
                ),
                Text(
                  switching ? '正在准备音源…' : feedback ?? '仅切换当前音轨，保留播放位置',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ] else
                const Text('当前音轨仅提供一种音质'),
              const SizedBox(height: 10),
              Text('可播放缓冲  ${seconds.toStringAsFixed(1)} 秒'),
              LinearProgressIndicator(
                value: remaining.inMilliseconds <= 0
                    ? 0
                    : (ahead.inMilliseconds / remaining.inMilliseconds).clamp(
                        0.0,
                        1.0,
                      ),
              ),
              const SizedBox(height: 16),
              if (s != null) ...[
                Text(
                  '缓存写入  ${fmt(saved)} / ${total == null ? "未知" : fmt(total)}',
                ),
                LinearProgressIndicator(
                  value: total == null || total <= 0
                      ? null
                      : (saved / total).clamp(0.0, 1.0),
                ),
                const SizedBox(height: 16),
                Text('音频接收速度  ${fmt(speed)}/s'),
                if (rate != null) Text('当前倍速平均需要  ${fmt(rate.round())}/s'),
                Text(
                  '活动请求  ${s.activeRequests}    首包  ${s.firstByteMs == null ? "等待中" : "${s.firstByteMs} ms"}',
                ),
                Text('累计接收  ${fmt(received)}（含预取和重叠区间）'),
              ],
              const Divider(height: 24),
              Text('下一首  ${player.preloadStatus}'),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('智能提前预加载'),
                subtitle: const Text('本地或完整缓存播放时提前加载下一首。预加载总开关仍由播放设置控制。'),
                value: player.smartPreload,
                onChanged: (value) async {
                  await player.setSmartPreload(value);
                  if (mounted) setState(() {});
                },
              ),
              if (player.smartPreload)
                DropdownButtonFormField<int>(
                  initialValue: player.preloadCount,
                  decoration: const InputDecoration(labelText: '预加载范围'),
                  items: [
                    for (final n in [1, 2, 3, 0])
                      DropdownMenuItem(
                        value: n,
                        child: Text(n == 0 ? '同文件夹剩余音轨' : '接下来 $n 首'),
                      ),
                  ],
                  onChanged: (n) async {
                    if (n != null) await player.setPreloadCount(n);
                    if (mounted) setState(() {});
                  },
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
