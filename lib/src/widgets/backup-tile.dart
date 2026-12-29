// ignore_for_file: file_names
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import '../services/audio-tools.dart';
import '../services/audio_player_service.dart';
import '../services/listening-backup.dart';
import 'settings_section.dart';

class BackupTile extends StatefulWidget {
  const BackupTile({super.key});
  @override
  State<BackupTile> createState() => _BackupTileState();
}

class _BackupTileState extends State<BackupTile> {
  bool busy = false;
  void message(String text) {
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> run() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final export = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('备份与恢复'),
          content: const SingleChildScrollView(
            child: Text(
              '包含本机主题、播放偏好、片段收藏和各账号的逐曲收听进度。同一账号可沿用进度。\n\n不包含登录信息、密钥、安全模式、代理、音频文件和云端收藏。备份文件未加密，请妥善保存。',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('导入备份'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('导出备份'),
            ),
          ],
        ),
      );
      if (export == null || !mounted) return;
      if (export) {
        final path = await FilePicker.platform.saveFile(
          dialogTitle: '导出本机备份',
          fileName: 'kiloguard-${DateTime.now().millisecondsSinceEpoch}.json',
          type: FileType.custom,
          allowedExtensions: ['json'],
        );
        if (path == null) return;
        if (!path.toLowerCase().endsWith('.json')) {
          message('请选择 .json 文件');
          return;
        }
        await AudioPlayerService.instance.persistPlaybackPosition();
        final backup = await ListeningBackup.capture(await Clips.open());
        final text = backup.encode();
        final tmp = File('$path.${DateTime.now().microsecondsSinceEpoch}.tmp');
        try {
          await tmp.writeAsString(text, flush: true);
          ListeningBackup.parse(await tmp.readAsString());
          await tmp.rename(path);
        } finally {
          if (await tmp.exists()) await tmp.delete();
        }
        message(
          '备份已保存，包含 ${backup.positions.length} 条进度和 ${backup.clips.length} 个片段',
        );
      } else {
        final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['json'],
        );
        final path = result?.files.single.path;
        if (path == null || !mounted) return;
        final file = File(path);
        if (await file.length() > ListeningBackup.maxBytes)
          throw const FormatException();
        final backup = ListeningBackup.parse(await file.readAsString());
        if (!mounted) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('确认恢复本机数据？'),
            content: SingleChildScrollView(
              child: Text(
                '设置 ${backup.options.length} 项 · 收听进度 ${backup.positions.length} 条 · 片段 ${backup.clips.length} 个\n\n同名设置和进度将被覆盖，保留当前音轨位置。片段合并去重，未包含的数据保留。请重启应用以应用全部设置。',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('确认恢复'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        final store = await Clips.open();
        final track = AudioPlayerService.instance.currentTrack;
        await backup.restore(
          store,
          protect: track == null
              ? null
              : AudioPlayerService.positionKeyFor(track),
        );
        message('已恢复，请重启应用以应用全部设置');
      }
    } on FormatException {
      message('无法读取备份，请检查文件格式、大小和完整性');
    } on Exception {
      message('备份操作失败，请检查文件和存储权限');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsNavigationTile(
    icon: Icons.settings_backup_restore,
    title: '备份与恢复',
    subtitle: busy ? '正在处理…' : '导出或导入本机偏好、收藏片段和收听进度',
    onTap: run,
  );
}
