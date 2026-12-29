// ignore_for_file: file_names
import 'dart:async';
import 'dart:convert';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';
import '../services/audio_player_service.dart';
import '../utils/interface-style.dart';
import '../utils/theme.dart';

class PlayerWindow {
  static InterfaceStyle style = InterfaceStyle.original;
  static bool dark = false;
  static bool _opening = false;
  static WindowController? _child;
  static Future<void> open() async {
    if (_opening) return;
    _opening = true;
    try {
      final old = _child;
      if (old != null &&
          (await WindowController.getAll()).any(
            (w) => w.windowId == old.windowId,
          )) {
        await old.show();
        return;
      }
      final owner = await WindowController.fromCurrentEngine();
      await owner.setWindowMethodHandler((call) async {
        final player = AudioPlayerService.instance;
        switch (call.method) {
          case 'toggle':
            if (player.currentTrack != null) {
              if (player.playing) {
                await player.pause();
              } else {
                await player.play();
              }
            }
          case 'previous':
            if (player.hasPrevious) await player.skipToPrevious();
          case 'next':
            if (player.hasNext) await player.skipToNext();
          case 'seek':
            if (player.currentTrack != null)
              await player.seek(Duration(milliseconds: call.arguments as int));
          case 'view':
            break;
          default:
            throw UnsupportedError(call.method);
        }
        // 子窗口只收到控制状态，无论是否处于安全模式，都不传递标题或文件路径。
        return {
          'index': player.currentTrack == null ? -1 : player.currentIndex,
          'style': style.index,
          'dark': dark,
          'playing': player.playing,
          'previous': player.hasPrevious,
          'next': player.hasNext,
          'ms': player.position.inMilliseconds,
          'total': player.duration?.inMilliseconds ?? 0,
        };
      });
      _child = await WindowController.create(
        WindowConfiguration(
          hiddenAtLaunch: true,
          arguments: jsonEncode({'playerOwner': owner.windowId}),
        ),
      );
    } finally {
      _opening = false;
    }
  }

  static Future<void> close() async {
    final old = _child;
    if (old != null &&
        (await WindowController.getAll()).any(
          (w) => w.windowId == old.windowId,
        )) {
      await old
          .invokeMethod('quit')
          .timeout(const Duration(milliseconds: 600), onTimeout: () => null);
    }
  }
}

class FloatingPlayer extends StatefulWidget {
  const FloatingPlayer(this.owner, {super.key});
  final String owner;
  @override
  State<FloatingPlayer> createState() => _FloatingState();
}

class _FloatingState extends State<FloatingPlayer> {
  late final host = WindowController.fromWindowId(widget.owner);
  Timer? timer;
  Map data = {};

  bool busy = false, failed = false;
  @override
  void initState() {
    super.initState();
    start();
  }

  Future<void> start() async {
    final current = await WindowController.fromCurrentEngine();
    await current.setWindowMethodHandler((call) async {
      if (call.method == 'quit') scheduleMicrotask(windowManager.close);
      return true;
    });
    await windowManager.setTitle('KiloGuard Mini');
    await windowManager.setAsFrameless();
    await windowManager.setSize(const Size(360, 122));
    await windowManager.setResizable(false);
    await windowManager.setAlwaysOnTop(true);
    await send('view');
    if (!mounted) return;
    await windowManager.show();
    if (!mounted) return;
    timer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => send('view'),
    );
  }

  int version = 0;
  Future<void> send(String action, [int? value]) async {
    if (busy) return;
    final id = ++version;
    if (action != 'view') setState(() => busy = true);
    try {
      final result = await host.invokeMethod<Map>(action, value);
      if (mounted && id == version && result != null)
        setState(() {
          data = result;
          failed = false;
        });
    } on Exception {
      if (mounted && id == version) setState(() => failed = true);
    } finally {
      if (mounted && busy && id == version) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = InterfaceStyle.values[data['style'] ?? 0];
    final dark = data['dark'] == true;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: style.apply(
        dark ? AppTheme.darkTheme(null) : AppTheme.lightTheme(null),
      ),
      home: FloatingControls(
        data: data,
        busy: busy,
        failed: failed,
        send: send,
      ),
    );
  }
}

class FloatingControls extends StatefulWidget {
  const FloatingControls({
    super.key,
    required this.data,
    required this.busy,
    required this.failed,
    required this.send,
  });
  final Map data;
  final bool busy, failed;
  final Future<void> Function(String, [int?]) send;
  @override
  State<FloatingControls> createState() => _ControlsState();
}

class _ControlsState extends State<FloatingControls> {
  double? drag;
  String clock(int n) =>
      '${n ~/ 60000}:${(n ~/ 1000 % 60).toString().padLeft(2, '0')}';
  @override
  Widget build(BuildContext context) {
    final data = widget.data,
        send = widget.send,
        busy = widget.busy,
        failed = widget.failed;
    final int i = data['index'] ?? -1, total = data['total'] ?? 0;
    final int ms = drag?.round() ?? data['ms'] ?? 0;
    return Scaffold(
      body: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (_) => windowManager.startDragging(),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      failed
                          ? '控制失败'
                          : i < 0
                          ? '暂无音轨'
                          : '文件 $i',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: '上一首',
                onPressed: !busy && data['previous'] == true
                    ? () => send('previous')
                    : null,
                icon: const Icon(Icons.skip_previous),
              ),
              IconButton.filled(
                tooltip: '播放或暂停',
                onPressed: busy || i < 0 ? null : () => send('toggle'),
                icon: Icon(
                  data['playing'] == true ? Icons.pause : Icons.play_arrow,
                  color: busy || i < 0
                      ? null
                      : Theme.of(context).colorScheme.onPrimary,
                ),
              ),
              IconButton(
                tooltip: '下一首',
                onPressed: !busy && data['next'] == true
                    ? () => send('next')
                    : null,
                icon: const Icon(Icons.skip_next),
              ),
              IconButton(
                tooltip: '关闭悬浮窗',
                onPressed: windowManager.close,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Text(clock(ms)),
                Expanded(
                  child: Slider(
                    value: ms.clamp(0, total).toDouble(),
                    max: total > 0 ? total.toDouble() : 1,
                    onChanged: total <= 0 || busy
                        ? null
                        : (v) => setState(() => drag = v),
                    onChangeEnd: (v) {
                      setState(() => drag = null);
                      send('seek', v.round());
                    },
                  ),
                ),
                Text(clock(total)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
