import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

const playbackChannel = MethodChannel('kiloguard/playback');

String stamp(int ms) {
  final seconds = ms ~/ 1000;
  return '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
}

class PlaybackOptions extends ChangeNotifier {
  final AudioPlayer player;
  final VoidCallback expired;
  int seconds = 0, expirations = 0;
  int? a, b;
  String? hint;
  bool closed = false;
  PlaybackOptions(this.player, this.expired) {
    playbackChannel.setMethodCallHandler((call) async {
      if (closed) return;
      switch (call.method) {
        case 'remaining':
          seconds = call.arguments as int;
        case 'expired':
          seconds = 0;
          expirations++;
          if (player.playing) await player.pause();
          if (!closed) expired();
        case 'cleared':
          a = b = null;
      }
      if (!closed) notifyListeners();
    });
  }
  Future<void> sleep(Duration delay) async {
    await playbackChannel.invokeMethod<void>('sleep', {
      'ms': delay.inMilliseconds,
    });
    if (closed) return;
    seconds = delay.inSeconds;
    notifyListeners();
  }

  Future<void> clear() async {
    final armed = b != null;
    a = b = null;
    hint = null;
    notifyListeners();
    if (armed) await playbackChannel.invokeMethod<void>('clear');
  }

  void markA() {
    final now = player.position.inMilliseconds;
    unawaited(clear());
    a = now;
    notifyListeners();
  }

  Future<void> markB() async {
    final start = a, stop = player.position.inMilliseconds;
    if (start != null) {
      await repeat(start, stop);
      return;
    }
    hint = '请先标记 A 点';
    notifyListeners();
  }

  Future<void> repeat(int start, int stop) async {
    final index = player.currentIndex;
    if (index == null || stop - start < 500) {
      hint = 'B 点须在 A 点后至少 0.5 秒';
      notifyListeners();
      return;
    }
    try {
      a = start;
      await playbackChannel.invokeMethod<void>('loop', {
        'a': start,
        'b': stop,
        'index': index,
      });
      if (closed || a != start || player.currentIndex != index) return;
      b = stop;
      hint = null;
    } on PlatformException catch (e) {
      hint = e.message ?? '暂时无法循环';
    }
    if (!closed) notifyListeners();
  }

  @override
  void dispose() {
    closed = true;
    playbackChannel.setMethodCallHandler(null);
    if (seconds > 0 || b != null) {
      unawaited(playbackChannel.invokeMethod<void>('reset'));
    }
    super.dispose();
  }
}

class OptionsButton extends StatelessWidget {
  final PlaybackOptions options;
  const OptionsButton(this.options, {super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: options,
    builder: (ctx, _) => IconButton(
      tooltip: '播放选项',
      icon: Badge(
        isLabelVisible: options.seconds > 0 || options.b != null,
        child: const Icon(Icons.tune),
      ),
      onPressed: () => showModalBottomSheet<void>(
        context: ctx,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => OptionsPanel(options),
      ),
    ),
  );
}

class OptionsPanel extends StatelessWidget {
  final PlaybackOptions options;
  const OptionsPanel(this.options, {super.key});
  Future<void> custom(BuildContext context) async {
    final key = GlobalKey<FormState>();
    int? minutes;
    final value = await showDialog<int>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('自定义睡眠定时'),
        content: Form(
          key: key,
          child: TextFormField(
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(labelText: '分钟（1–720）'),
            validator: (s) {
              minutes = int.tryParse(s ?? '');
              return minutes == null || minutes! < 1 || minutes! > 720
                  ? '请输入 1 到 720 分钟'
                  : null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (key.currentState!.validate()) Navigator.pop(c, minutes);
            },
            child: const Text('开始'),
          ),
        ],
      ),
    );
    if (value != null && !options.closed) {
      await options.sleep(Duration(minutes: value));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = options.player;
    final heading = Theme.of(context).textTheme.titleMedium;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: ListenableBuilder(
          listenable: options,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('播放速度', style: heading),
              StreamBuilder<double>(
                stream: p.speedStream,
                initialData: p.speed,
                builder: (_, speed) => Wrap(
                  spacing: 8,
                  children: [
                    for (final v in const [
                      0.5,
                      0.75,
                      1.0,
                      1.25,
                      1.5,
                      1.75,
                      2.0,
                    ])
                      ChoiceChip(
                        showCheckmark: false,
                        label: Text('$v×'),
                        selected: speed.data == v,
                        onSelected: (_) => p.setSpeed(v),
                      ),
                  ],
                ),
              ),
              const Divider(),
              Text(
                options.seconds == 0
                    ? '睡眠定时'
                    : '睡眠定时 · 剩余 ${stamp(options.seconds * 1000)}',
                style: heading,
              ),
              Wrap(
                spacing: 8,
                children: [
                  for (final m in [15, 30, 45, 60])
                    ActionChip(
                      label: Text('$m 分钟'),
                      onPressed: () => options.sleep(Duration(minutes: m)),
                    ),
                  ActionChip(
                    label: const Text('自定义'),
                    onPressed: () => custom(context),
                  ),
                  if (options.seconds > 0)
                    TextButton(
                      onPressed: () => options.sleep(Duration.zero),
                      child: const Text('取消定时'),
                    ),
                ],
              ),
              const Divider(),
              Text(options.b == null ? 'A-B 循环' : 'A-B 循环中', style: heading),
              StreamBuilder<Duration>(
                stream: p.positionStream,
                initialData: p.position,
                builder: (_, snapshot) {
                  final end = p.duration?.inMilliseconds ?? 0;
                  final now = snapshot.data?.inMilliseconds ?? 0;
                  return Row(
                    children: [
                      Text(stamp(now)),
                      Expanded(
                        child: Slider(
                          max: end.toDouble(),
                          value: now.clamp(0, end).toDouble(),
                          onChanged: end == 0
                              ? null
                              : (v) =>
                                    p.seek(Duration(milliseconds: v.round())),
                        ),
                      ),
                      Text(stamp(end)),
                    ],
                  );
                },
              ),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: options.markA,
                    child: Text(
                      options.a == null ? '设为 A' : 'A  ${stamp(options.a!)}',
                    ),
                  ),
                  OutlinedButton(
                    onPressed: options.a == null || options.b != null
                        ? null
                        : options.markB,
                    child: Text(
                      options.b == null ? '设为 B' : 'B  ${stamp(options.b!)}',
                    ),
                  ),
                  TextButton(
                    onPressed: options.a == null ? null : options.clear,
                    child: const Text('清除循环'),
                  ),
                ],
              ),
              Text(
                options.hint ?? '拖动或播放到起点、终点分别标记。切歌或跳出片段将结束循环。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
