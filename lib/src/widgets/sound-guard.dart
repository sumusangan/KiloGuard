import 'dart:async';
import '../services/audio-tools.dart';
import 'dart:ffi';
import 'dart:isolate';
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:just_audio_media_kit/mediakit_player.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:win32/win32.dart' as win;
import '../services/audio-runtime.dart';

// 独立线程只接收注册的组合键，不监听其他键盘输入。
void _hotkeys(SendPort port) {
  final msg = calloc<win.MSG>();
  win.PeekMessage(msg, 0, 0, 0, 0);
  port.send(win.GetCurrentThreadId());
  var registered = false;
  try {
    while (win.GetMessage(msg, 0, 0, 0) > 0) {
      if (msg.ref.message == 0x8001) {
        if (registered) win.UnregisterHotKey(0, 1);
        final key = msg.ref.wParam;
        registered =
            key != 0 &&
            win.RegisterHotKey(0, 1, msg.ref.lParam | 0x4000, key) != 0;
        port.send(registered || key == 0);
      } else if (msg.ref.message == 0x312) {
        port.send('mute');
      }
    }
  } finally {
    if (registered) win.UnregisterHotKey(0, 1);
    calloc.free(msg);
  }
}

final soundGuard = SoundGuard();

class SoundGuard extends ChangeNotifier {
  late SharedPreferences prefs;
  String target = '';
  bool muted = false, conflict = false;
  int key = 0x4d, mods = 6, thread = 0;
  final handles = <Player, int>{};
  final listeners = <Player, List<StreamSubscription<dynamic>>>{};
  List<AudioDevice> devices = [];
  Player? probe;
  StreamSubscription<List<AudioDevice>>? probing;
  static final dll = DynamicLibrary.open(audioRuntimeFile.path);
  static final write = dll
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<Utf8>, Pointer<Utf8>),
        int Function(int, Pointer<Utf8>, Pointer<Utf8>)
      >('mpv_set_property_string');
  static final read = dll
      .lookupFunction<
        Pointer<Utf8> Function(IntPtr, Pointer<Utf8>),
        Pointer<Utf8> Function(int, Pointer<Utf8>)
      >('mpv_get_property_string');
  static final release = dll
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('mpv_free');
  bool set(int h, String property, String value) => using((a) {
    final k = property.toNativeUtf8(allocator: a);
    if (write(h, k, value.toNativeUtf8(allocator: a)) < 0) return false;
    final result = read(h, k);
    if (result == nullptr) return false;
    try {
      return result.toDartString() == value;
    } finally {
      release(result.cast());
    }
  });
  ReceivePort? channel;
  final _exited = Completer<void>();
  bool _closing = false;
  Future<void> shutdown() async {
    if (channel == null) return;
    _closing = true;
    if (thread != 0) win.PostThreadMessage(thread, 0x12, 0, 0);
    await _exited.future;
    channel?.close();
    channel = null;
    thread = 0;
  }

  void init(SharedPreferences p) {
    prefs = p;
    target = p.getString('shield_output') ?? '';
    key = p.getInt('shield_key') ?? key;
    mods = p.getInt('shield_mods') ?? mods;
    muted = p.getBool('shield_muted') ?? false;
    MediaKitPlayer.attachGuard = attach;
    MediaKitPlayer.detachGuard = detach;
    final port = ReceivePort();
    channel = port;
    port.listen((v) {
      if (v == null && !_exited.isCompleted) _exited.complete();
      if (v is int) {
        thread = v;
        if (_closing) {
          win.PostThreadMessage(thread, 0x12, 0, 0);
        } else {
          register();
        }
      }
      if (v is bool) {
        conflict = !v;
        notifyListeners();
      }
      if (v == 'mute') silence();
    });
    unawaited(Isolate.spawn(_hotkeys, port.sendPort, onExit: port.sendPort));
  }

  void register() {
    if (thread != 0)
      conflict = win.PostThreadMessage(thread, 0x8001, key, mods) == 0;
    notifyListeners();
  }

  void shortcut(int m, int k) {
    mods = m;
    key = k;
    register();
    prefs.setInt('shield_key', key);
    prefs.setInt('shield_mods', mods);
  }

  void update(List<AudioDevice> all) {
    devices = all
        .where((d) => d.name.startsWith('wasapi/') && d.name.length > 7)
        .toList();
    if (target.isNotEmpty && !available && !muted) {
      silence();
    } else {
      notifyListeners();
    }
  }

  bool get available => target.isEmpty || devices.any((d) => d.name == target);
  void scan() {
    if (probe != null) {
      if (probe!.state.audioDevices.isNotEmpty)
        update(probe!.state.audioDevices);
      return;
    }
    probe = Player();
    probing = probe!.stream.audioDevices.listen(update);
    if (probe!.state.audioDevices.isNotEmpty) update(probe!.state.audioDevices);
  }

  Future<void> attach(Player p) async {
    final h = await p.handle;
    handles[p] = h;
    listeners[p] = [
      p.stream.audioDevices.listen(update),
      p.stream.audioDevice.listen((d) {
        if (target.isNotEmpty && d.name != target && !muted) silence();
      }),
    ];
    if (target.isNotEmpty && p.state.audioDevices.isEmpty) {
      await p.stream.audioDevices
          .firstWhere((v) => v.isNotEmpty)
          .timeout(
            const Duration(seconds: 2),
            onTimeout: () => <AudioDevice>[],
          );
    }
    if (!handles.containsKey(p)) return;
    if (p.state.audioDevices.isNotEmpty) update(p.state.audioDevices);
    if (muted || target.isNotEmpty) {
      if (!set(h, 'mute', 'yes')) throw StateError('播放器无法静音');
      if (target.isNotEmpty && (!available || !set(h, 'audio-device', target)))
        silence();
      if (!muted && !set(h, 'mute', 'no')) silence();
    }
    AudioTools.attach(h);
  }

  void detach(Player p) {
    AudioTools.detach(handles.remove(p));
    for (final sub in listeners.remove(p) ?? []) {
      sub.cancel();
    }
  }

  void silence() {
    muted = true;
    for (final e in handles.entries) {
      if (!set(e.value, 'mute', 'yes')) unawaited(e.key.pause());
    }
    prefs.setBool('shield_muted', true);
    notifyListeners();
  }

  void select(String id) {
    silence();
    target = id;
    prefs.setString('shield_output', id);
    for (final h in handles.values) {
      set(h, 'audio-device', id.isEmpty ? 'auto' : id);
    }
    notifyListeners();
  }

  void resume() {
    if (!available) return;
    for (final h in handles.values) {
      if (!set(h, 'audio-device', target.isEmpty ? 'auto' : target)) {
        silence();
        return;
      }
    }
    for (final h in handles.values) {
      if (!set(h, 'mute', 'no')) {
        silence();
        return;
      }
    }
    muted = false;
    prefs.setBool('shield_muted', false);
    notifyListeners();
  }
}

class SoundPanel extends StatefulWidget {
  const SoundPanel({super.key});
  @override
  State<SoundPanel> createState() => _SoundPanelState();
}

class _SoundPanelState extends State<SoundPanel> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) soundGuard.scan();
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: soundGuard,
    builder: (context, _) {
      final g = soundGuard;
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('声音保护 · 独立于安全模式开关'),
              DropdownButton<String>(
                isExpanded: true,
                value: g.target,
                items: [
                  const DropdownMenuItem(value: '', child: Text('跟随系统（不绑定）')),
                  if (!g.available)
                    DropdownMenuItem(
                      value: g.target,
                      child: const Text('指定设备已离线'),
                    ),
                  for (final d in g.devices)
                    DropdownMenuItem(
                      value: d.name,
                      child: Text(
                        '${d.description} · ${d.name.substring(d.name.length - 7)}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (id) {
                  if (id != null) g.select(id);
                },
              ),
              const Text('切换设备或设备离线会静音。确认输出后手动解除。'),
              FilledButton.icon(
                onPressed: g.muted
                    ? (g.available ? g.resume : null)
                    : g.silence,
                icon: Icon(g.muted ? Icons.volume_off : Icons.volume_up),
                label: Text(g.muted ? '解除静音' : '立即静音'),
              ),
              const Divider(),
              const Text('全局静音快捷键（再次按下仍保持静音）'),
              Wrap(
                spacing: 16,
                children: [
                  DropdownButton<int>(
                    value: g.mods,
                    items: const [
                      DropdownMenuItem(value: 6, child: Text('Ctrl + Shift')),
                      DropdownMenuItem(value: 3, child: Text('Ctrl + Alt')),
                      DropdownMenuItem(value: 5, child: Text('Alt + Shift')),
                      DropdownMenuItem(
                        value: 7,
                        child: Text('Ctrl + Alt + Shift'),
                      ),
                    ],
                    onChanged: (v) => g.shortcut(v!, g.key),
                  ),
                  DropdownButton<int>(
                    value: g.key,
                    items: [
                      const DropdownMenuItem(value: 0, child: Text('禁用')),
                      for (final k in [
                        ...List.generate(26, (i) => 65 + i),
                        ...List.generate(10, (i) => 48 + i),
                        ...List.generate(11, (i) => 112 + i),
                      ])
                        DropdownMenuItem(
                          value: k,
                          child: Text(
                            k >= 112 ? 'F${k - 111}' : String.fromCharCode(k),
                          ),
                        ),
                    ],
                    onChanged: (v) => g.shortcut(g.mods, v!),
                  ),
                ],
              ),
              if (g.conflict)
                const Text(
                  '快捷键注册失败，请更换组合。',
                  style: TextStyle(color: Colors.red),
                ),
            ],
          ),
        ),
      );
    },
  );
}
