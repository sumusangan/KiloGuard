// ignore_for_file: file_names

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import '../services/audio-tools.dart';
import '../services/audio_player_service.dart';
import '../models/audio_track.dart';
import '../utils/string_utils.dart';

class AudioToolButton extends StatelessWidget {
  const AudioToolButton({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: AudioTools.loop,
    builder: (context, region, _) => IconButton(
      tooltip: region == null ? '波形、片段与均衡器' : 'A-B 循环中 · 播放工具',
      visualDensity: VisualDensity.compact,
      icon: Icon(region == null ? Icons.graphic_eq : Icons.repeat_on),
      color: region == null ? null : Theme.of(context).colorScheme.primary,
      onPressed: () => showDialog<void>(
        context: context,
        builder: (_) => const AudioPanel(),
      ),
    ),
  );
}

class AudioPanel extends StatelessWidget {
  const AudioPanel({super.key});
  @override
  Widget build(BuildContext context) {
    final player = AudioPlayerService.instance;
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 640),
        child: DefaultTabController(
          length: 2,
          child: Column(
            children: [
              const Row(
                children: [
                  Expanded(
                    child: TabBar(
                      tabs: [
                        Tab(text: '波形与片段'),
                        Tab(text: '均衡器'),
                      ],
                    ),
                  ),
                  CloseButton(),
                ],
              ),
              Expanded(
                child: TabBarView(
                  physics: const NeverScrollableScrollPhysics(),
                  children: [
                    StreamBuilder<AudioTrack?>(
                      stream: player.currentTrackStream,
                      initialData: player.currentTrack,
                      builder: (context, s) {
                        final t = s.data;
                        if (t == null) {
                          return const Center(child: Text('请先选择音轨'));
                        }
                        return _Regions(t, key: ValueKey(trackKey(t)));
                      },
                    ),
                    const EqualizerPanel(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Regions extends StatefulWidget {
  final AudioTrack track;
  const _Regions(this.track, {super.key});
  @override
  State<_Regions> createState() => _RegionState();
}

class _RegionState extends State<_Regions> {
  final player = AudioPlayerService.instance;
  late final String keyId = trackKey(widget.track);
  int? start = AudioTools.loop.value?.start, end = AudioTools.loop.value?.end;
  double? drag;
  List<double>? peaks;
  List<ClipRange> clips = [];
  Clips? store;
  Timer? retry;
  String? warning;
  String? waveError;
  @override
  void initState() {
    super.initState();
    _load();
    _wave();
  }

  Future<void> _load() async {
    try {
      final db = await Clips.open();
      final data = await db.list(keyId);
      if (mounted) {
        setState(() {
          store = db;
          clips = data;
        });
      }
    } on DatabaseException {
      if (mounted) setState(() => warning = '无法读取片段收藏');
    }
  }

  Future<void> _wave() async {
    if (!mounted || player.currentTrack != widget.track) return;
    final duration = player.duration;
    try {
      final result = duration != null && duration > Duration.zero
          ? await Waveform.load(widget.track, duration)
          : null;
      if (!mounted) return;
      if (result == null) {
        retry = Timer(const Duration(seconds: 3), _wave);
        return;
      }
      setState(() => peaks = result);
    } on Object catch (e) {
      if (e is! FileSystemException &&
          e is! StateError &&
          e is! FormatException) {
        rethrow;
      }
      if (mounted) setState(() => waveError = '波形读取失败，仍可使用进度条');
    }
  }

  @override
  void dispose() {
    retry?.cancel();
    super.dispose();
  }

  Future<void> _edit(ClipRange r, bool remove) async {
    final db = store;
    if (db == null) return;
    try {
      if (remove) {
        await db.remove(keyId, r);
      } else {
        await db.save(keyId, r);
      }
      final data = await db.list(keyId);
      if (mounted) {
        setState(() {
          clips = data;
          warning = null;
        });
      }
    } on DatabaseException {
      if (mounted) setState(() => warning = '片段收藏写入失败');
    }
  }

  Future<void> _play(ClipRange r) async {
    if (player.currentTrack != widget.track) return;
    if (!AudioTools.setLoop(r)) {
      setState(() => warning = '循环设置失败，请确认音轨已加载');
      return;
    }
    setState(() {
      start = r.start;
      end = r.end;
      warning = null;
    });
    await player.seek(Duration(milliseconds: r.start));
    if (player.currentTrack == widget.track && !player.playing) {
      await player.play();
    }
  }

  String time(int n) =>
      '${formatDuration(Duration(milliseconds: n))}.${(n % 1000 ~/ 100)}';
  @override
  Widget build(BuildContext context) => StreamBuilder<Duration>(
    stream: player.positionStream,
    initialData: player.position,
    builder: (context, s) {
      final total = player.duration?.inMilliseconds ?? 0;
      if (total <= 0) return const Center(child: Text('等待音轨时长…'));
      final pos = (drag?.round() ?? s.data?.inMilliseconds ?? 0).clamp(
        0,
        total,
      );
      final valid =
          start != null && end != null && start! < end! && end! <= total;
      final r = valid ? (start: start!, end: end!) : null;
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          WaveSeek(
            peaks: peaks,
            total: total,
            position: pos,
            start: start,
            end: end,
            onDrag: (n) => setState(() => drag = n),
            onSeek: (n) {
              setState(() => drag = null);
              player.seek(Duration(milliseconds: n));
            },
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [Text(time(pos)), Text(time(total))],
          ),
          if (peaks == null)
            Text(
              waveError ?? '本地音频或完整缓存就绪后自动生成波形',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton(
                onPressed: () {
                  setState(() {
                    start = pos;
                    if (end != null && end! <= pos) end = null;
                  });
                },
                child: Text(start == null ? '标记 A' : 'A  ${time(start!)}'),
              ),
              OutlinedButton(
                onPressed: start == null || pos <= start!
                    ? null
                    : () => setState(() => end = pos),
                child: Text(end == null ? '标记 B' : 'B  ${time(end!)}'),
              ),
              TextButton(
                onPressed: () {
                  AudioTools.setLoop(null);
                  setState(() {
                    start = null;
                    end = null;
                  });
                },
                child: const Text('重置'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ValueListenableBuilder(
            valueListenable: AudioTools.loop,
            builder: (context, active, _) => Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.icon(
                  icon: const Icon(Icons.repeat),
                  onPressed: r == null ? null : () => _play(r),
                  label: Text(active == null ? '循环播放' : '重新播放'),
                ),
                if (active != null)
                  OutlinedButton(
                    onPressed: () => AudioTools.setLoop(null),
                    child: const Text('退出循环'),
                  ),
                TextButton.icon(
                  onPressed: r == null || store == null || clips.contains(r)
                      ? null
                      : () => _edit(r, false),
                  icon: const Icon(Icons.bookmark_add_outlined),
                  label: Text(clips.contains(r) ? '已收藏' : '收藏片段'),
                ),
              ],
            ),
          ),
          if (warning != null)
            Text(
              warning!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const Divider(height: 32),
          Text(
            '本音轨收藏 · ${clips.length}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (clips.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: Text('拖动进度条，依次标记起点 A 和终点 B。'),
            ),
          for (final item in clips)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.play_circle_outline),
              title: Text('${time(item.start)} – ${time(item.end)}'),
              onTap: item.end <= total ? () => _play(item) : null,
              trailing: IconButton(
                tooltip: '移除收藏',
                icon: const Icon(Icons.bookmark_remove_outlined),
                onPressed: () => _edit(item, true),
              ),
            ),
        ],
      );
    },
  );
}

class WaveSeek extends StatelessWidget {
  final List<double>? peaks;
  final int total, position;
  final int? start, end;
  final ValueChanged<double> onDrag;
  final ValueChanged<int> onSeek;
  const WaveSeek({
    super.key,
    required this.peaks,
    required this.total,
    required this.position,
    this.start,
    this.end,
    required this.onDrag,
    required this.onSeek,
  });
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 96,
    child: Stack(
      alignment: Alignment.center,
      fit: StackFit.expand,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: CustomPaint(
            painter: _Envelope(
              peaks,
              position / total,
              (start ?? -1) / total,
              (end ?? -1) / total,
              Theme.of(context).colorScheme,
            ),
          ),
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: peaks == null ? 3 : 1,
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            trackShape: const RectangularSliderTrackShape(),
          ),
          child: Slider(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            value: position.toDouble(),
            max: total.toDouble(),
            onChanged: onDrag,
            onChangeEnd: (v) => onSeek(v.round()),
            semanticFormatterCallback: (v) =>
                formatDuration(Duration(milliseconds: v.round())),
          ),
        ),
      ],
    ),
  );
}

class _Envelope extends CustomPainter {
  final List<double>? data;
  final double pos, a, b;
  final ColorScheme colors;
  _Envelope(this.data, this.pos, this.a, this.b, this.colors);
  @override
  void paint(Canvas c, Size s) {
    final brush = Paint();
    if (a >= 0 && b > a) {
      c.drawRect(
        Rect.fromLTRB(a * s.width, 0, b * s.width, s.height),
        brush..color = colors.secondaryContainer.withValues(alpha: .55),
      );
    }
    final peaks = data;
    if (peaks != null && peaks.isNotEmpty) {
      final count = math.max(1, (s.width / 3).floor());
      brush.strokeWidth = 2;
      for (var i = 0; i < count; i++) {
        var v = 0.0;
        for (
          var j = i * peaks.length ~/ count;
          j < ((i + 1) * peaks.length / count).ceil();
          j++
        ) {
          v = math.max(v, peaks[j]);
        }
        final x = (i + .5) * s.width / count;
        final h = math.max(1.0, v * 43);
        c.drawLine(
          Offset(x, 48 - h),
          Offset(x, 48 + h),
          brush..color = x <= pos * s.width ? colors.primary : colors.outline,
        );
      }
    }
    for (final x in [a, b]) {
      if (x >= 0 && x <= 1) {
        c.drawLine(
          Offset(x * s.width, 0),
          Offset(x * s.width, s.height),
          brush
            ..strokeWidth = 2
            ..color = colors.tertiary,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Envelope old) =>
      data != old.data ||
      pos != old.pos ||
      a != old.a ||
      b != old.b ||
      colors != old.colors;
}

class EqualizerPanel extends StatefulWidget {
  const EqualizerPanel({super.key});
  @override
  State<EqualizerPanel> createState() => _EqState();
}

class _EqState extends State<EqualizerPanel> {
  List<int> values = List.of(AudioTools.gains);
  String? warning;
  Future<void> apply(List<int> v) async {
    final success = await AudioTools.equalize(v);
    if (mounted) {
      setState(() {
        warning = success ? null : '均衡器不可用，请先加载音轨';
        values = List.of(AudioTools.gains);
      });
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final p in AudioTools.presets.entries)
            ChoiceChip(
              label: Text(p.key),
              selected: p.value.join(',') == values.join(','),
              onSelected: (_) => apply(p.value),
            ),
        ],
      ),
      const SizedBox(height: 10),
      if (warning != null)
        Text(
          warning!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      for (final (i, f) in AudioTools.bands.indexed)
        Row(
          children: [
            SizedBox(
              width: 64,
              child: Text(f < 1000 ? '$f Hz' : '${f / 1000} kHz'),
            ),
            Expanded(
              child: Slider(
                value: values[i].toDouble(),
                min: -12,
                max: 12,
                divisions: 24,
                label: '${values[i]} dB',
                onChanged: (n) => setState(() => values[i] = n.round()),
                onChangeEnd: (_) => apply(List.of(values)),
              ),
            ),
            SizedBox(
              width: 52,
              child: Text(
                '${values[i] > 0 ? "+" : ""}${values[i]} dB',
                textAlign: TextAlign.end,
              ),
            ),
          ],
        ),
      const Text('松开滑块后应用并保存。提升频段时自动预留音量余量，选择原声可关闭均衡器。'),
    ],
  );
}
