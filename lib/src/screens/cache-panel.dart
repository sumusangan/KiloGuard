import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/cache_service.dart';
import '../utils/string_utils.dart';
import '../services/translation_service.dart';

class CachePanel extends StatefulWidget {
  const CachePanel({super.key});
  @override
  State<CachePanel> createState() => _CachePanelState();
}

class _CachePanelState extends State<CachePanel> {
  final _limit = TextEditingController(text: CacheService.limit.toString());
  int _days = CacheService.days;
  String _sort = '占用空间';
  List<CacheEntry> _entries = [];
  bool _busy = false;
  String? _message;
  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _limit.dispose();
    super.dispose();
  }

  Future<void> _run([Future<String?> Function()? action]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      _message = await action?.call();
      _entries = await CacheService.inventory();
    } on FileSystemException catch (error) {
      _message = '文件操作失败，${error.osError?.message ?? error.message}';
    } on PlatformException catch (error) {
      _message = '系统未能完成操作，${error.message ?? error.code}';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<bool> _confirm(String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _clear(
    String name, {
    int? id,
    String? category,
    bool translation = false,
  }) async {
    if (!await _confirm(
      '清除$name？',
      translation ? '将移除翻译结果，保留其他内容。' : '将删除对应的本地缓存。保留正式下载、账号和播放记录，正在使用的文件会跳过。',
    )) {
      return;
    }
    if (!mounted) return;
    await _run(() async {
      if (translation) {
        await TranslationService().clearCache();
        return '翻译缓存已清理';
      }
      final n = await CacheService.clean(
        all: id == null && category == null,
        workId: id,
        category: category,
      );
      return n == 0 ? '已完成清理' : '已完成清理，跳过 $n 项正在使用或无法删除的缓存';
    });
  }

  Future<void> _apply() async {
    final n = int.tryParse(_limit.text);
    if (n == null || n < 100 || n > 102400) {
      setState(() => _message = '请输入 100 至 102400 之间的整数');
      return;
    }
    if (!await _confirm('应用缓存设置？', '新限制会立即生效，过期和超额的缓存可能被删除。')) return;
    if (!mounted) return;
    await _run(() async {
      await CacheService.configure(n, _days);
      return '已保存并检查容量';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = CacheService.bytes(_entries);
    final max = CacheService.limit * 1024 * 1024;
    final groups = <int, int>{};
    for (final item in _entries) {
      final id = item.workId;
      if (id != null) groups[id] = (groups[id] ?? 0) + item.size;
    }
    final recent = <int, DateTime>{};
    final audio = <int>{};
    for (final e in _entries) {
      final id = e.workId;
      if (id == null) continue;
      recent[id] = e.time;
      if (e.kind == '完整音频' || e.kind == '未完成音频') audio.add(id);
    }
    final sorted = groups.entries.toList()
      ..sort(
        (a, b) => switch (_sort) {
          '最近使用' => recent[b.key]!.compareTo(recent[a.key]!),
          '作品编号' => a.key.compareTo(b.key),
          _ => b.value.compareTo(a.value),
        },
      );
    final next = CacheService.nextRoot ?? CacheService.defaultPath;
    const fmt = CacheService.formatBytes;
    return Scaffold(
      appBar: AppBar(
        title: const Text('缓存管理'),
        actions: [
          IconButton(
            tooltip: '重新统计',
            onPressed: _busy ? null : () => _run(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            children: [
              if (_busy) const LinearProgressIndicator(),
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(_message!),
                ),
              Expanded(
                child: AbsorbPointer(
                  absorbing: _busy,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
                    children: [
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '已用 ${fmt(total)}  /  ${fmt(max)}',
                                style: theme.textTheme.titleLarge,
                              ),
                              const SizedBox(height: 14),
                              LinearProgressIndicator(
                                value: (total / max).clamp(0.0, 1.0),
                                minHeight: 8,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              const SizedBox(height: 12),
                              const Text(
                                '超限时优先清理最久未用的文件，目标为上限的 85%。正式下载和翻译结果单独管理。',
                              ),
                              if (total > max)
                                const Text('已超限，受保护的音频不会自动清理，使用中的文件将在释放后重新检查。'),
                            ],
                          ),
                        ),
                      ),
                      for (final kind in [
                        '完整音频',
                        '未完成音频',
                        '文本及附件',
                        '封面',
                        '作品信息',
                      ])
                        Builder(
                          builder: (_) {
                            final items = _entries.where((e) => e.kind == kind);
                            return ListTile(
                              title: Text(kind),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${items.length} 项 · ${fmt(CacheService.bytes(items))} · ${total == 0 ? 0 : (100 * CacheService.bytes(items) / total).toStringAsFixed(1)}%',
                                  ),
                                  const SizedBox(height: 5),
                                  LinearProgressIndicator(
                                    value: total == 0
                                        ? 0
                                        : CacheService.bytes(items) / total,
                                    minHeight: 5,
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ],
                              ),
                              trailing: IconButton(
                                tooltip: '清除$kind',
                                onPressed: items.isEmpty
                                    ? null
                                    : () => _clear(kind, category: kind),
                                icon: const Icon(Icons.delete_outline),
                              ),
                            );
                          },
                        ),
                      if (sorted.isNotEmpty)
                        ExpansionTile(
                          title: const Text('按作品清理'),
                          subtitle: const Text('锁定后保留本作品音频，手动清除仍有效'),
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: DropdownButtonFormField<String>(
                                initialValue: _sort,
                                decoration: const InputDecoration(
                                  labelText: '排序方式',
                                ),
                                items: [
                                  for (final option in ['占用空间', '最近使用', '作品编号'])
                                    DropdownMenuItem(
                                      value: option,
                                      child: Text(option),
                                    ),
                                ],
                                onChanged: (v) => setState(() => _sort = v!),
                              ),
                            ),
                            for (final item in sorted)
                              ListTile(
                                title: Text(formatRJCode(item.key)),
                                subtitle: Text(
                                  '${fmt(item.value)} · ${recent[item.key]!.toLocal().toString().substring(0, 16)}',
                                ),
                                leading: audio.contains(item.key)
                                    ? IconButton(
                                        tooltip: CacheService.pinned(item.key)
                                            ? '取消音频保护'
                                            : '保护音频不被自动清理',
                                        icon: Icon(
                                          CacheService.pinned(item.key)
                                              ? Icons.lock
                                              : Icons.lock_open,
                                        ),
                                        onPressed: () => _run(() async {
                                          final value = !CacheService.pinned(
                                            item.key,
                                          );
                                          await CacheService.pin(
                                            item.key,
                                            value,
                                          );
                                          return value ? '已保护本作品音频' : '已取消音频保护';
                                        }),
                                      )
                                    : null,
                                trailing: IconButton(
                                  tooltip: '清除该作品缓存',
                                  onPressed: () => _clear(
                                    '${formatRJCode(item.key)} 的缓存',
                                    id: item.key,
                                  ),
                                  icon: const Icon(Icons.delete_outline),
                                ),
                              ),
                          ],
                        ),
                      const Divider(height: 32),
                      Text('自动清理', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _limit,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        decoration: const InputDecoration(
                          labelText: '容量上限（MB）',
                          helperText: '100 MB 至 100 GB',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        initialValue: _days,
                        decoration: const InputDecoration(
                          labelText: '音频和附件闲置期限',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final d in [7, 30, 90, 180, 0])
                            DropdownMenuItem(
                              value: d,
                              child: Text(d == 0 ? '仅按容量淘汰' : '$d 天'),
                            ),
                        ],
                        onChanged: (value) {
                          if (value != null) _days = value;
                        },
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        '作品信息保留 24 小时，未完成的音频保留 7 天。封面还受图片组件自身的刷新策略影响。',
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton(
                          onPressed: _apply,
                          child: const Text('应用限制'),
                        ),
                      ),
                      const Divider(height: 32),
                      Text('媒体缓存目录', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 8),
                      SelectableText(CacheService.root.path),
                      if (next != CacheService.root.path)
                        SelectableText('预计下次启动使用 $next，目录不可用时回到默认位置。'),
                      const SizedBox(height: 8),
                      const Text('更换目录后重启生效。旧目录保留，容量只统计当前目录及作品信息。切回原目录可继续使用。'),
                      Wrap(
                        spacing: 12,
                        children: [
                          OutlinedButton(
                            onPressed: () => _run(() async {
                              final parent = await FilePicker.platform
                                  .getDirectoryPath(
                                    dialogTitle: '选择缓存目录的上级文件夹',
                                  );
                              if (parent == null) return null;
                              await CacheService.setRoot(parent);
                              return '已保存目录，重启后生效';
                            }),
                            child: const Text('选择目录'),
                          ),
                          if (CacheService.nextRoot != null)
                            TextButton(
                              onPressed: () => _run(() async {
                                await CacheService.setRoot(null);
                                return '下次启动使用默认目录';
                              }),
                              child: const Text('恢复默认目录'),
                            ),
                        ],
                      ),
                      const Divider(height: 32),
                      Wrap(
                        spacing: 12,
                        children: [
                          OutlinedButton(
                            onPressed: () => _clear('翻译缓存', translation: true),
                            child: const Text('清除翻译缓存'),
                          ),
                          TextButton(
                            onPressed: () => _clear('全部媒体及作品缓存'),
                            child: Text(
                              '清除全部媒体及作品缓存',
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
