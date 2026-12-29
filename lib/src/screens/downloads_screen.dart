import 'package:kiloguard/src/widgets/shield.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../models/download_task.dart';
import '../models/work.dart' show Tag, Work, AudioFile;
import '../providers/auth_provider.dart';
import '../services/work_track_file_builder.dart';
import '../widgets/file_selection_dialog.dart' show enqueueFiles;
import '../utils/file_tree_utils.dart';
import '../services/download_service.dart';
import '../utils/string_utils.dart';
import '../utils/ui_tokens.dart';
import '../widgets/virtualized_sliver_collection.dart';

class DownloadsScreen extends ConsumerStatefulWidget {
  const DownloadsScreen({super.key});

  @override
  ConsumerState<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends ConsumerState<DownloadsScreen> {
  bool _isSelectionMode = false;
  final Set<String> _selectedTaskIds = {}; // 选中的任务ID
  final Set<int> _selectedWorkIds = {}; // 选中的作品ID

  bool _adding = false;
  Future<void> _batch() async {
    var input = '';
    final ids = await showDialog<List<int>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          final parts = input.trim().split(RegExp(r'[，,、;；\s]+'));
          final values = parts
              .map(
                (v) => int.tryParse(
                  v.toUpperCase().replaceFirst(RegExp(r'^RJ'), ''),
                ),
              )
              .whereType<int>()
              .where((id) => id > 0)
              .toSet();
          final valid = parts.every(
            (v) =>
                RegExp(
                  r'^(RJ)?[0-9]{1,12}$',
                  caseSensitive: false,
                ).hasMatch(v) &&
                !RegExp(r'^(RJ)?0+$', caseSensitive: false).hasMatch(v),
          );
          return AlertDialog(
            title: const Text('批量添加作品'),
            content: SizedBox(
              width: 390,
              child: TextField(
                autofocus: true,
                minLines: 3,
                maxLines: 6,
                decoration: InputDecoration(
                  hintText: 'RJ123456，RJ234567',
                  helperText: '以逗号、空格或换行分隔，下载全部音频',
                  errorText: input.isNotEmpty && !valid ? '请输入有效的作品编号' : null,
                ),
                onChanged: (v) => update(() => input = v),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: valid
                    ? () => Navigator.pop(ctx, values.toList())
                    : null,
                child: Text('添加 ${values.length} 部'),
              ),
            ],
          );
        },
      ),
    );
    if (ids == null || !mounted) return;
    final auth = ref.read(authProvider);
    final api = ref.read(kikoeruApiServiceProvider);
    final builder = WorkTrackFileBuilder(
      host: auth.host ?? '',
      token: auth.token ?? '',
    );
    final failed = <int>[];
    setState(() => _adding = true);
    try {
      for (final id in ids) {
        if (!mounted) return;
        try {
          final work = Work.fromJson(await api.getWork(id));
          final files = await api.getWorkTracks(id);
          if (!mounted ||
              ref.read(authProvider).token != auth.token ||
              ref.read(authProvider).host != auth.host)
            return;
          final prepared = builder.withTracks(work: work, files: files);
          final selected = <AudioFile, String>{};
          void collect(List<AudioFile> items, String parent) {
            for (final item in items) {
              if (item.children != null) {
                collect(
                  item.children!,
                  parent.isEmpty ? item.title : '$parent/${item.title}',
                );
              } else if (item.hash?.isNotEmpty == true &&
                  FileTreeUtils.isAudio(item)) {
                selected[item] = parent;
              }
            }
          }

          collect(prepared.children ?? [], '');
          if (selected.isEmpty) {
            failed.add(id);
            continue;
          }
          await enqueueFiles(
            prepared,
            selected,
            auth.host ?? '',
            auth.token ?? '',
          );
        } on Exception {
          failed.add(id);
        }
      }
    } finally {
      if (mounted) setState(() => _adding = false);
    }
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '已处理 ${ids.length - failed.length} 部作品${failed.isEmpty ? "" : "，未完整加入：${failed.map((v) => formatRJCode(v)).join("、")}"}',
          ),
        ),
      );
  }

  Future<void> _controls() async {
    final service = DownloadService.instance;
    var count = service.parallelism;
    var restore = service.autoResume;
    var start = service.scheduled;
    var rate = service.speedLimit.toString();
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          final speed = int.tryParse(rate);
          final valid =
              speed != null && (speed == 0 || speed >= 64 && speed <= 102400);
          return AlertDialog(
            title: const Text('下载调度'),
            content: SizedBox(
              width: 410,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('同时下载 $count 个文件'),
                    Slider(
                      value: count.toDouble(),
                      min: 1,
                      max: 8,
                      divisions: 7,
                      label: '$count',
                      onChanged: (v) => update(() => count = v.round()),
                    ),
                    TextFormField(
                      initialValue: rate,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: '队列总限速（KiB/s）',
                        helperText: '0 不限速，播放缓冲不足时优先保障播放',
                        errorText: valid ? null : '请输入 0 或 64 至 102400',
                      ),
                      onChanged: (v) => update(() => rate = v.trim()),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('重启后继续未完成的下载'),
                      subtitle: const Text('手动暂停的任务不会自动恢复'),
                      value: restore,
                      onChanged: (v) => update(() => restore = v),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.schedule),
                      title: Text(
                        start == null
                            ? '立即调度'
                            : start.toString().substring(0, 16),
                      ),
                      subtitle: const Text('点击设置待下载任务的开始时间，需保持应用运行'),
                      trailing: start == null
                          ? null
                          : IconButton(
                              tooltip: '取消定时',
                              icon: const Icon(Icons.close),
                              onPressed: () => update(() => start = null),
                            ),
                      onTap: () async {
                        final time = await showTimePicker(
                          context: ctx,
                          initialTime: TimeOfDay.fromDateTime(
                            start ?? DateTime.now(),
                          ),
                        );
                        if (time == null || !ctx.mounted) return;
                        final now = DateTime.now();
                        final at = DateTime(
                          now.year,
                          now.month,
                          now.day,
                          time.hour,
                          time.minute,
                        );
                        update(
                          () => start = at.isAfter(now)
                              ? at
                              : at.add(const Duration(days: 1)),
                        );
                      },
                    ),
                    const Text('降低并发或定时仅影响待开始任务。正在下载的文件会继续传输。'),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: valid ? () => Navigator.pop(ctx, true) : null,
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
    if (save == true) {
      await service.configure(
        concurrent: count,
        kib: int.parse(rate),
        restore: restore,
        start: start,
      );
      if (mounted) setState(() {});
    }
  }

  void _toggleSelectionMode() {
    setState(() {
      _isSelectionMode = !_isSelectionMode;
      if (!_isSelectionMode) {
        _selectedTaskIds.clear();
        _selectedWorkIds.clear();
      }
    });
  }

  void _toggleTaskSelection(String taskId) {
    setState(() {
      if (_selectedTaskIds.contains(taskId)) {
        _selectedTaskIds.remove(taskId);
      } else {
        _selectedTaskIds.add(taskId);
      }
    });
  }

  void _toggleWorkSelection(int workId, List<DownloadTask> workTasks) {
    setState(() {
      if (_selectedWorkIds.contains(workId)) {
        // 取消选择整个作品
        _selectedWorkIds.remove(workId);
        for (final task in workTasks) {
          _selectedTaskIds.remove(task.id);
        }
      } else {
        // 选择整个作品
        _selectedWorkIds.add(workId);
        for (final task in workTasks) {
          _selectedTaskIds.add(task.id);
        }
      }
    });
  }

  void _selectAll(List<DownloadTask> tasks) {
    setState(() {
      _selectedTaskIds.clear();
      _selectedWorkIds.clear();
      for (final task in tasks) {
        _selectedTaskIds.add(task.id);
      }
      // 找出所有完整选中的作品
      final Map<int, List<DownloadTask>> groupedTasks = {};
      for (final task in tasks) {
        groupedTasks.putIfAbsent(task.workId, () => []).add(task);
      }
      for (final entry in groupedTasks.entries) {
        _selectedWorkIds.add(entry.key);
      }
    });
  }

  void _deselectAll() {
    setState(() {
      _selectedTaskIds.clear();
      _selectedWorkIds.clear();
    });
  }

  Future<void> _pauseSelected() async {
    final taskIds = List<String>.from(_selectedTaskIds);
    if (taskIds.isEmpty) return;
    await DownloadService.instance.pauseTasks(taskIds);
  }

  Future<void> _resumeSelected() async {
    final taskIds = List<String>.from(_selectedTaskIds);
    if (taskIds.isEmpty) return;
    await DownloadService.instance.resumeTasks(taskIds);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        scrolledUnderElevation: 0,
        title: _isSelectionMode
            ? Text(S.of(context).selectedCount(_selectedTaskIds.length))
            : Text(S.of(context).downloadTasks, style: UiTextStyles.pageTitle),
        leading: _isSelectionMode
            ? IconButton(
                icon: const Icon(Icons.close),
                onPressed: _toggleSelectionMode,
              )
            : null,
        actions: _isSelectionMode
            ? [
                IconButton(
                  icon: const Icon(Icons.select_all),
                  onPressed: () {
                    final tasks = DownloadService.instance.tasks;
                    final currentTasks = tasks.where(
                      (t) =>
                          t.status == DownloadStatus.downloading ||
                          t.status == DownloadStatus.paused ||
                          t.status == DownloadStatus.pending ||
                          t.status == DownloadStatus.failed,
                    );
                    _selectAll(currentTasks.toList());
                  },
                  tooltip: S.of(context).selectAll,
                ),
                IconButton(
                  icon: const Icon(Icons.deselect),
                  onPressed: _deselectAll,
                  tooltip: S.of(context).deselectAll,
                ),
                IconButton(
                  icon: const Icon(Icons.pause),
                  onPressed: _selectedTaskIds.isEmpty
                      ? null
                      : () {
                          _pauseSelected();
                        },
                  tooltip: S.of(context).pause,
                ),
                IconButton(
                  icon: const Icon(Icons.play_arrow),
                  onPressed: _selectedTaskIds.isEmpty
                      ? null
                      : () {
                          _resumeSelected();
                        },
                  tooltip: S.of(context).resume,
                ),
                IconButton(
                  icon: const Icon(Icons.delete),
                  onPressed: _selectedTaskIds.isEmpty
                      ? null
                      : () => _confirmBatchDelete(),
                  tooltip: S.of(context).delete,
                ),
              ]
            : [
                IconButton(
                  tooltip: '批量添加作品',
                  icon: _adding
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.playlist_add),
                  onPressed: _adding ? null : _batch,
                ),
                IconButton(
                  icon: const Icon(Icons.tune),
                  tooltip: '下载调度',
                  onPressed: _controls,
                ),
                IconButton(
                  icon: const Icon(Icons.checklist),
                  onPressed: _toggleSelectionMode,
                  tooltip: S.of(context).select,
                ),
              ],
      ),
      body: StreamBuilder<List<DownloadTask>>(
        stream: DownloadService.instance.tasksStream,
        initialData: DownloadService.instance.tasks,
        builder: (context, snapshot) {
          final tasks = snapshot.data ?? [];

          final downloadingTasks = tasks
              .where(
                (t) =>
                    t.status == DownloadStatus.downloading ||
                    t.status == DownloadStatus.paused ||
                    t.status == DownloadStatus.pending ||
                    t.status == DownloadStatus.failed,
              )
              .toList();

          final service = DownloadService.instance;
          final running = downloadingTasks
              .where((t) => t.status == DownloadStatus.downloading)
              .length;
          final failed = downloadingTasks.where(
            (t) => t.status == DownloadStatus.failed,
          );
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 10,
                  children: [
                    Text(
                      '下载中 $running / ${service.parallelism} · 失败 ${failed.length}',
                    ),
                    Text(
                      service.speedLimit == 0
                          ? '不限速'
                          : '${service.speedLimit} KiB/s',
                    ),
                    if (service.yieldingToPlayback) const Text('播放优先 · 暂缓新任务'),
                    if (service.scheduled != null)
                      Text(
                        '定时 ${service.scheduled.toString().substring(0, 16)}',
                      ),
                    if (downloadingTasks.isNotEmpty) ...[
                      IconButton(
                        tooltip: '全部暂停',
                        icon: const Icon(Icons.pause_circle_outline),
                        onPressed: () => service.pauseTasks(
                          downloadingTasks.map((t) => t.id),
                        ),
                      ),
                      IconButton(
                        tooltip: '全部继续',
                        icon: const Icon(Icons.play_circle_outline),
                        onPressed: () => service.resumeTasks(
                          downloadingTasks.map((t) => t.id),
                        ),
                      ),
                      if (failed.isNotEmpty)
                        TextButton(
                          onPressed: () =>
                              service.resumeTasks(failed.map((t) => t.id)),
                          child: const Text('重试失败项'),
                        ),
                    ],
                  ],
                ),
              ),
              Expanded(child: _buildDownloadingList(downloadingTasks)),
            ],
          );
        },
      ),
    );
  }

  Widget _buildDownloadingList(List<DownloadTask> tasks) {
    if (tasks.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.download_outlined, size: 64, color: Colors.grey),
            const SizedBox(height: 16),
            Text(
              S.of(context).noDownloadTasks,
              style: const TextStyle(color: Colors.grey),
            ),
          ],
        ),
      );
    }

    // 按作品分组
    final Map<int, List<DownloadTask>> groupedTasks = {};
    for (final task in tasks) {
      groupedTasks.putIfAbsent(task.workId, () => []).add(task);
    }

    final groups = groupedTasks.entries.toList(growable: false);

    return VirtualizedSliverCollection<MapEntry<int, List<DownloadTask>>>(
      items: groups,
      itemId: (entry) => entry.key,
      pageStorageKey: const PageStorageKey('active-downloads-feed'),
      showEndIndicator: false,
      itemBuilder: (context, entry, index) {
        final workId = entry.key;
        final workTasks = entry.value;
        final firstTask = workTasks.first;

        final isWorkSelected = _selectedWorkIds.contains(workId);

        return Card(
          key: ValueKey(workId),
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: ExpansionTile(
            key: PageStorageKey('download-work-$workId'),
            leading: _isSelectionMode
                ? Checkbox(
                    value: isWorkSelected,
                    onChanged: (_) => _toggleWorkSelection(workId, workTasks),
                  )
                : const Icon(Icons.folder),
            title: ShieldLabel(
              firstTask.workTitle,
              label: formatRJCode(workId),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Consumer(
              child: Text(
                S.of(context).nFiles(workTasks.length),
                style: const TextStyle(fontSize: 12),
              ),
              builder: (context, ref, count) {
                if (!ref.watch(revealNamesProvider)) return count!;
                final raw = firstTask.workMetadata?['tags'];
                if (raw is! List) return count!;
                final tags = revealedWorkTags([
                  for (final item in raw)
                    if (item case {'id': int id, 'name': String name})
                      Tag(id: id, name: name),
                ]);
                if (tags == null) return count!;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [tags, count!],
                );
              },
            ),
            trailing: _isSelectionMode ? null : const Icon(Icons.expand_more),
            children: workTasks.map((task) => _buildTaskTile(task)).toList(),
          ),
        );
      },
    );
  }

  Widget _buildTaskTile(DownloadTask task) {
    final isSelected = _selectedTaskIds.contains(task.id);

    return ListTile(
      key: ValueKey(task.id),
      leading: _isSelectionMode
          ? Checkbox(
              value: isSelected,
              onChanged: (_) => _toggleTaskSelection(task.id),
            )
          : _buildStatusIcon(task.status),
      title: ShieldLabel(
        task.fileName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: _isSelectionMode ? () => _toggleTaskSelection(task.id) : null,
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (task.totalBytes != null && task.totalBytes! > 0) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: task.progress,
              backgroundColor: Colors.grey[300],
            ),
            const SizedBox(height: 4),
            Text(
              '${formatBytes(task.downloadedBytes)} / ${formatBytes(task.totalBytes!)} (${(task.progress * 100).toStringAsFixed(1)}%)',
              style: const TextStyle(fontSize: 11),
            ),
          ],
          if (task.status == DownloadStatus.failed && task.error != null) ...[
            const SizedBox(height: 4),
            Text(
              S.of(context).errorWithMessage(task.error!),
              style: const TextStyle(fontSize: 11, color: Colors.red),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
      trailing: _buildTaskActions(task),
    );
  }

  Widget _buildStatusIcon(DownloadStatus status) {
    switch (status) {
      case DownloadStatus.pending:
        return const Icon(Icons.schedule, color: Colors.grey);
      case DownloadStatus.downloading:
        return const SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case DownloadStatus.paused:
        return const Icon(Icons.pause_circle, color: Colors.orange);
      case DownloadStatus.completed:
        return const Icon(Icons.check_circle, color: Colors.green);
      case DownloadStatus.failed:
        return const Icon(Icons.error, color: Colors.red);
    }
  }

  Widget _buildTaskActions(DownloadTask task) {
    switch (task.status) {
      case DownloadStatus.downloading:
        return IconButton(
          icon: const Icon(Icons.pause),
          onPressed: () => DownloadService.instance.pauseTask(task.id),
          tooltip: S.of(context).pause,
        );
      case DownloadStatus.paused:
      case DownloadStatus.failed:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.play_arrow),
              onPressed: () => DownloadService.instance.resumeTask(task.id),
              tooltip: S.of(context).resume,
            ),
            IconButton(
              icon: const Icon(Icons.delete),
              onPressed: () => _confirmDelete(task),
              tooltip: S.of(context).delete,
            ),
          ],
        );
      default:
        return IconButton(
          icon: const Icon(Icons.delete),
          onPressed: () => _confirmDelete(task),
          tooltip: S.of(context).delete,
        );
    }
  }

  Future<void> _confirmDelete(DownloadTask task) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(S.of(context).deletionConfirmTitle),
        content: Consumer(
          builder: (_, ref, __) => Text(
            S
                .of(context)
                .deleteFileConfirm(
                  ref.watch(maskNamesProvider)
                      ? numberFile(task.fileName)
                      : task.fileName,
                ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(S.of(context).cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(S.of(context).delete),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await DownloadService.instance.deleteTask(task.id);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(S.of(context).deleted)));
      }
    }
  }

  Future<void> _confirmBatchDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(S.of(context).deletionConfirmTitle),
        content: Text(
          S.of(context).deleteSelectedFilesConfirm(_selectedTaskIds.length),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(S.of(context).cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(S.of(context).delete),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final taskIds = List<String>.from(_selectedTaskIds);
      for (final taskId in taskIds) {
        await DownloadService.instance.deleteTask(taskId);
      }

      setState(() {
        _isSelectionMode = false;
        _selectedTaskIds.clear();
        _selectedWorkIds.clear();
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(S.of(context).deletedNFiles(taskIds.length))),
        );
      }
    }
  }
}
