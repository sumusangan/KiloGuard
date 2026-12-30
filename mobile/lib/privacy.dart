import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'protection.dart';

final privacy = Privacy();
const channel = MethodChannel('kiloguard/privacy');

class Privacy extends ChangeNotifier with WidgetsBindingObserver {
  AudioPlayer? player;
  bool lock = false,
      auto = false,
      quiet = false,
      hidden = false,
      locked = false,
      away = false,
      busy = false;
  int delay = 30, interruptions = 0;
  final elapsed = Stopwatch();
  Future<void> init(AudioPlayer? audio) async {
    player = audio;
    final data = await channel.invokeMapMethod('read');
    lock = data?['lock'] == true;
    auto = data?['auto'] == true;
    hidden = data?['private'] == true;
    quiet = data?['quiet'] == true;
    delay = data?['delay'] ?? 30;
    locked = lock;
    WidgetsBinding.instance.addObserver(this);
  }

  bool expired(int milliseconds) => lock && milliseconds >= delay * 1000;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (away) return;
      away = true;
      elapsed
        ..reset()
        ..start();
      if (auto && !safeMode.value) {
        unawaited(panic());
      }
      notifyListeners();
    } else if (state == AppLifecycleState.resumed && away) {
      elapsed.stop();
      away = false;
      if (expired(elapsed.elapsedMilliseconds) && !busy) locked = true;
      notifyListeners();
    }
  }

  Future<void> panic() async {
    interruptions++;
    safeMode.value = true;
    final p = player;
    if (p != null) {
      final stopped = p.pause();
      await configureProtection(p, true, false);
      await stopped;
    }
    notifyListeners();
  }

  Future<bool> verify() async {
    if (busy) return false;
    busy = true;
    try {
      return await channel.invokeMethod<bool>('verify') == true;
    } on PlatformException {
      return false;
    } finally {
      busy = false;
    }
  }

  Future<void> set(String name, Object value) async {
    if (name == 'lock' && !await verify()) {
      messages.currentState?.showSnackBar(
        const SnackBar(content: Text('未完成身份验证，请先设置系统锁屏密码')),
      );
      return;
    }
    await channel.invokeMethod<void>(name, value);
    switch (name) {
      case 'lock':
        lock = value == true;
      case 'auto':
        auto = value == true;
      case 'private':
        hidden = value == true;
      case 'quiet':
        quiet = value == true;
      case 'delay':
        delay = value as int;
    }
    notifyListeners();
  }
}

class PrivacyGate extends StatefulWidget {
  final Widget child;
  const PrivacyGate(this.child, {super.key});
  @override
  State<PrivacyGate> createState() => _PrivacyGateState();
}

class _PrivacyGateState extends State<PrivacyGate> {
  final fingers = <int>{};
  String? issue;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: privacy,
    builder: (_, child) {
      final cover = privacy.locked || privacy.away;
      return Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: cover,
            child: ExcludeFocus(
              excluding: cover,
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (e) {
                  fingers.add(e.pointer);
                  if (fingers.length == 3) {
                    unawaited(privacy.panic());
                  }
                },
                onPointerUp: (e) => fingers.remove(e.pointer),
                onPointerCancel: (e) => fingers.remove(e.pointer),
                child: widget.child,
              ),
            ),
          ),
          if (cover)
            Material(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.lock_outline, size: 44),
                    if (!privacy.away) ...[
                      const SizedBox(height: 18),
                      FilledButton(
                        onPressed: () async {
                          final ok = await privacy.verify();
                          if (!mounted) return;
                          setState(() {
                            if (ok) {
                              privacy.locked = false;
                            }
                            issue = ok ? null : '验证未完成，请重试';
                          });
                        },
                        child: const Text('验证身份并解锁'),
                      ),
                      if (issue != null) Text(issue!),
                    ],
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
}

class PrivacyPage extends StatefulWidget {
  const PrivacyPage({super.key});
  @override
  State<PrivacyPage> createState() => _PrivacyPageState();
}

class _PrivacyPageState extends State<PrivacyPage> {
  Map<String, bool> devices = {};
  Future<void> refresh([String? id]) async {
    if (id != null) await protection.invokeMethod('devices', id);
    final rows = await protection.invokeMapMethod<String, bool>('devices');
    if (mounted) setState(() => devices = rows ?? {});
  }

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: privacy,
    builder: (_, child) {
      Widget toggle(String name, String title, String note, bool value) =>
          SwitchListTile(
            title: Text(title),
            subtitle: Text(note),
            value: value,
            onChanged: (v) => privacy.set(name, v),
          );
      return Scaffold(
        appBar: AppBar(title: const Text('安全与隐私')),
        body: SafeArea(
          child: ListView(
            children: [
              const ListTile(
                leading: Icon(Icons.touch_app),
                title: Text('三指同时按下，立即暂停并进入安全模式'),
                subtitle: Text('不会更改系统音量。最近任务预览默认隐藏。'),
              ),
              toggle(
                'lock',
                '应用锁',
                '启动或后台超时后使用系统生物识别或锁屏凭据验证。仅锁定界面。',
                privacy.lock,
              ),
              if (privacy.lock)
                ListTile(
                  title: const Text('后台锁定时间'),
                  trailing: DropdownButton<int>(
                    value: privacy.delay,
                    items: [
                      for (final s in [0, 15, 30, 60, 300])
                        DropdownMenuItem(
                          value: s,
                          child: Text(s == 0 ? '立即' : '$s 秒'),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) privacy.set('delay', v);
                    },
                  ),
                ),
              toggle(
                'auto',
                '后台自动进入安全模式',
                '离开应用时若未开启安全模式，则隐藏内容并暂停。',
                privacy.auto,
              ),
              toggle(
                'private',
                '无痕收听',
                '不新增本机浏览历史、收听进度和译文。已有记录、手动收藏、下载与媒体缓存保留。',
                privacy.hidden,
              ),
              toggle(
                'quiet',
                '桌面使用 Leaf 名称和图标',
                '系统设置和通知仍显示 KiloGuard。部分桌面需要重新添加快捷方式。',
                privacy.quiet,
              ),
              const Divider(),
              ListTile(
                title: const Text('安全模式 · 蓝牙白名单'),
                subtitle: const Text(
                  '添加后只允许名单中的蓝牙设备。请仅在连接一副耳机时添加。系统无法识别地址时不提供添加。',
                ),
                trailing: IconButton(
                  onPressed: () => refresh(),
                  icon: const Icon(Icons.refresh),
                ),
              ),
              if (devices.isEmpty) const ListTile(title: Text('未检测到可识别的蓝牙设备')),
              for (final e in devices.entries)
                SwitchListTile(
                  title: Text('当前蓝牙设备 · ${e.key.substring(0, 6)}'),
                  value: e.value,
                  onChanged: devices.length != 1 ? null : (_) => refresh(e.key),
                ),
              TextButton(
                onPressed: () => refresh('clear'),
                child: const Text('清空白名单，恢复默认耳机规则'),
              ),
            ],
          ),
        ),
      );
    },
  );
}
