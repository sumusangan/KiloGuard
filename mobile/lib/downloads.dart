import 'dart:convert';
import 'package:flutter/material.dart';
import 'cache.dart';
import 'library.dart';
import 'protection.dart';

class SavedAudio {
  final String id, key;
  final int work, index, state, bytes, length;
  final bool low;
  final int subtitle, rank;
  final String format, name, copy;
  bool get local => id.startsWith('local-');
  Track get track => Track('track.wav', '', uri, null)
    ..captions = subtitle == 3 ? [CaptionFile('track.$format', '', uri)] : [];
  bool get pending => active || state == 1;

  SavedAudio(
    this.id,
    this.key,
    this.work,
    this.index,
    this.low,
    this.state,
    this.bytes,
    this.length, [
    this.subtitle = -1,
    this.rank = -1,
    this.format = '',
    this.name = '',
    this.copy = '',
  ]);
  factory SavedAudio.read(List row) {
    final meta = jsonDecode(row[1]) as List;
    return SavedAudio(
      row[0],
      meta[2],
      meta[0],
      meta[1],
      meta[3],
      row[2],
      row[3],
      row[4],
      row.length > 5 ? row[5] : -1,
      row.length > 6 ? row[6] : -1,
      meta.length > 5 ? meta[5] : '',
      meta.length > 6 ? meta[6] : '',
      row.length > 7 ? row[7] : '',
    );
  }
  bool get ready => state == 3;
  bool get active =>
      state == 0 ||
      state == 2 ||
      state == 7 ||
      state == 8 ||
      state == 9 ||
      state == 10;
  bool get removing => state == 5;
  Uri get uri => Uri.parse('kgoffline://local/$id');
  String get label => switch (state) {
    8 => '等待 Wi-Fi',
    9 => '等待网络',
    10 => '优先缓冲播放，稍后自动继续',
    0 => '排队中',
    1 => '已暂停',
    2 => length > 0 ? '下载中 ${(100 * bytes / length).floor()}%' : '下载中',
    3 => '可离线播放',
    4 => '下载失败或文件不完整',
    5 => '正在移除',
    _ => '等待重试',
  };
}

class DownloadsView extends StatelessWidget {
  final List<SavedAudio> rows;
  final int temporary, offline;
  final bool wifi;
  final String tree;
  final Future<void> Function(String, SavedAudio?) action;
  final void Function(SavedAudio) play;
  const DownloadsView({
    super.key,
    required this.rows,
    this.wifi = false,
    this.tree = '',
    required this.temporary,
    required this.offline,
    required this.action,
    required this.play,
  });
  @override
  Widget build(BuildContext context) => ListView.builder(
    itemCount: rows.length + 1,
    itemBuilder: (context, i) {
      if (i == 0) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '离线文件 ${sizeText(offline)} · ${rows.where((r) => r.ready).length} 首可播放',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('仅 Wi-Fi 下载'),
                value: wifi,
                onChanged: (_) => action('wifi', null),
              ),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => action('import', null),
                    child: const Text('导入本地音频'),
                  ),
                  OutlinedButton(
                    onPressed: () => action('directory', null),
                    child: Text(tree.isEmpty ? '自定义下载目录' : '更换下载目录'),
                  ),
                  if (tree.isNotEmpty)
                    TextButton(
                      onPressed: () => action('reset', null),
                      child: const Text('仅应用内保存'),
                    ),
                  if (rows.any((e) => e.active))
                    TextButton(
                      onPressed: () => action('pauseAll', null),
                      child: const Text('全部暂停'),
                    ),
                  if (rows.any((e) => e.state == 1 || e.state == 4))
                    TextButton(
                      onPressed: () => action('resumeAll', null),
                      child: const Text('全部继续'),
                    ),
                ],
              ),
              if (tree.isNotEmpty)
                Text(
                  safeMode.value
                      ? '已开启目录另存'
                      : '自动另存新下载音频至 ${Uri.parse(tree).pathSegments.last}，移除任务不删除副本。',
                ),
              Text('临时缓存 ${sizeText(temporary)} / 512 MiB'),
              OutlinedButton.icon(
                onPressed: temporary > 0 ? () => action('clean', null) : null,
                icon: const Icon(Icons.cleaning_services_outlined),
                label: const Text('清理临时缓存'),
              ),
              Text(
                '仅保存在本机，所有使用者可见。清理临时缓存会保留离线文件和播放队列。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (rows.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: Text('暂无下载，请在作品目录点击下载图标')),
                ),
            ],
          ),
        );
      }
      final r = rows[i - 1];
      return ListTile(
        title: Text(
          r.local
              ? (safeMode.value ? '本地 · ${trackLabel(r.index)}' : r.name)
              : 'RJ${r.work} · ${trackLabel(r.index)}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${r.low ? "省流" : "原音质"} · ${r.label} · ${sizeText(r.bytes)}'),
            if (r.subtitle == 3)
              const Text('含离线字幕')
            else if (r.subtitle == 4)
              TextButton(
                onPressed: () => action('resume', r),
                child: const Text('重试字幕'),
              )
            else if (r.subtitle >= 0)
              const Text('字幕待完成'),
            if (r.copy.isNotEmpty) Text(r.copy),
            if (r.pending)
              TextButton(
                onPressed: () => action('first', r),
                child: const Text('移到队首'),
              ),
            if (r.ready && !r.local && tree.isNotEmpty)
              TextButton(
                onPressed: r.copy == '正在另存' ? null : () => action('copy', r),
                child: const Text('另存到下载目录'),
              ),
            if (r.active)
              LinearProgressIndicator(
                value: r.length > 0
                    ? (r.bytes / r.length).clamp(0.0, 1.0)
                    : null,
              ),
          ],
        ),
        onTap: r.ready ? () => play(r) : null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: r.ready
                  ? '离线播放'
                  : r.active
                  ? '暂停下载'
                  : '继续下载',
              icon: Icon(
                r.ready
                    ? Icons.play_circle_outline
                    : r.active
                    ? Icons.pause_circle_outline
                    : Icons.download_outlined,
              ),
              onPressed: r.removing
                  ? null
                  : () {
                      if (r.ready) {
                        play(r);
                      } else {
                        action(r.active ? 'hold' : 'resume', r);
                      }
                    },
            ),
            IconButton(
              tooltip: '移除任务和文件',
              icon: const Icon(Icons.delete_outline),
              onPressed: r.removing ? null : () => action('remove', r),
            ),
          ],
        ),
      );
    },
  );
}

List<SavedAudio> orderedFiles(List rows) {
  final files = [for (final row in rows.reversed) SavedAudio.read(row)];
  final waiting = files.where((e) => e.pending).toList()
    ..sort((a, b) => a.rank.compareTo(b.rank));
  return [...waiting, ...files.where((e) => !e.pending)];
}
