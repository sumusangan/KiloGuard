import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';

const protection = MethodChannel('kiloguard/protection');
const screenPrivacy = MethodChannel('kiloguard/screen');
final messages = GlobalKey<ScaffoldMessengerState>();
final safeMode = ValueNotifier(true);
bool allowBluetooth = false;
final localTitles = <String, String>{};

String trackLabel(int i) => '音轨 ${i.toString().padLeft(2, '0')}';

// 锁屏、蓝牙和系统最近播放记录只接收匿名信息，真实名称只留在界面内存。
MediaItem privateItem(int queue, int index) => MediaItem(
  id: 'queue-$queue-$index',
  title: trackLabel(index),
  album: 'KiloGuard',
  artist: 'KiloGuard',
);

Future<void> initProtection(AudioPlayer player) async {
  protection.setMethodCallHandler((call) async {
    if (call.method == 'blocked') {
      await player.pause();
      messages.currentState
        ?..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('已暂停。请检查耳机连接及安全模式设置。')));
    }
  });
  await configureProtection(player, true, false);
}

Future<void> configureProtection(
  AudioPlayer player,
  bool enabled,
  bool bluetooth,
) async {
  if (enabled) await screenPrivacy.invokeMethod<void>('secure', true);
  await protection.invokeMethod<void>('configure', {
    'safe': enabled,
    'bluetooth': bluetooth,
  });
  if (player.playing) await player.pause();
  allowBluetooth = enabled && bluetooth;
  safeMode.value = enabled;
  if (!enabled) await screenPrivacy.invokeMethod<void>('secure', false);
}

class SafetyButton extends StatelessWidget {
  final AudioPlayer player;
  final VoidCallback? clearSearch;
  const SafetyButton(this.player, {this.clearSearch, super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: safeMode,
    builder: (context, safe, _) => IconButton(
      tooltip: safe ? '安全模式已开启' : '安全模式已关闭',
      icon: Icon(safe ? Icons.shield : Icons.shield_outlined),
      onPressed: () async {
        final action = await showDialog<int>(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: Text(safe ? '安全模式已开启' : '安全模式已关闭'),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
                child: Text(
                  safe
                      ? '隐藏作品名、文件名和截图预览。仅允许系统识别的耳机输出。切换输出时暂停。'
                      : '当前允许扬声器播放。锁屏和通知栏仍只显示音轨编号。',
                ),
              ),
              if (safe) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    allowBluetooth
                        ? '已放行经典蓝牙，音箱和车载也可能使用此协议。'
                        : '经典蓝牙耳机与音箱可能同为 A2DP。请先确认连接的是耳机。',
                  ),
                ),
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, 1),
                  child: Text(allowBluetooth ? '取消蓝牙放行' : '本次允许经典蓝牙耳机'),
                ),
              ],
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, 2),
                child: Text(safe ? '关闭安全模式，允许外放' : '开启安全模式'),
              ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
            ],
          ),
        );
        if (action == null || !context.mounted) return;
        clearSearch?.call();
        await configureProtection(
          player,
          action == 1 || !safe,
          action == 1 && !allowBluetooth,
        );
      },
    ),
  );
}
