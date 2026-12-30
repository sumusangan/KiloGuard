import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';
import 'catalog.dart';
import 'listening.dart';

const files = MethodChannel('kiloguard/backup');
const limit = 8 * 1024 * 1024;
const invalid = FormatException('备份格式错误或文件损坏');

class Backup {
  final Map<String, List<int>> groups;
  final List<Bookmark> marks;
  final Map<String, Set<Clip>> clips;
  final String scope;
  Backup._(this.scope, this.groups, this.marks, this.clips);
  String get summary =>
      '收藏 ${groups['收藏']!.length} 部 · 列表 ${groups.length - 1} 个\n进度 ${marks.length} 条 · 片段 ${clips.values.fold<int>(0, (n, v) => n + v.length)} 个';

  static Uint8List encode(Shelf shelf, Listening listening) {
    if (shelf.scope != listening.account) throw invalid;
    final data = jsonEncode({
      'format': 'kiloguard-1',
      'account': shelf.scope,
      'groups': {...shelf.groups}..remove('历史'),
      'marks': [
        for (final b in listening.records.values) b.row('')..remove('scope'),
      ],
      'clips': [
        for (final e in listening.clips.entries)
          for (final c in e.value) [e.key, c.a, c.b],
      ],
    });
    final bytes = utf8.encode(
      jsonEncode({
        'data': data,
        'sha256': sha256.convert(utf8.encode(data)).toString(),
      }),
    );
    if (bytes.length > limit) throw const FormatException('备份超过 8 MiB');
    return bytes;
  }

  static Backup parse(Uint8List bytes, String scope) {
    if (bytes.length > limit) throw invalid;
    Object? read(String s) {
      try {
        return jsonDecode(s);
      } on FormatException {
        throw invalid;
      }
    }

    final envelope = read(utf8.decode(bytes, allowMalformed: true));
    if (envelope case {'data': String data, 'sha256': String digest}) {
      if (sha256.convert(utf8.encode(data)).toString() != digest) throw invalid;
      if (read(data) case {
        'format': 'kiloguard-1',
        'account': String account,
        'groups': Map<String, dynamic> groups,
        'marks': List marks,
        'clips': List clips,
      }) {
        if (account != scope) throw const FormatException('请切换到备份时的服务器和账号');
        if (!groups.containsKey('收藏') ||
            groups.containsKey('历史') ||
            utf8.encode(jsonEncode(groups)).length > 1048576) {
          throw invalid;
        }
        final lists = <String, List<int>>{};
        for (final e in groups.entries) {
          final v = e.value;
          if (e.key.trim().isEmpty ||
              v is! List ||
              v.any((i) => i is! int || i <= 0)) {
            throw invalid;
          }
          lists[e.key] = v.cast<int>().toSet().toList();
        }
        final key = RegExp(r'^[0-9a-f]{64}$');
        final records = <String, Bookmark>{};
        for (final m in marks) {
          if (m case {
            'track': String id,
            'work': int work,
            'idx': int idx,
            'ms': int ms,
            'length': int length,
            'done': int done,
          }) {
            if (!key.hasMatch(id) ||
                work < 0 ||
                idx < 0 ||
                ms < 0 ||
                length < 0 ||
                done < 0 ||
                done > 1) {
              throw invalid;
            }
            records[id] = Bookmark(id, work, idx, ms, length, done == 1);
          } else {
            throw invalid;
          }
        }
        final parts = <String, Set<Clip>>{};
        for (final c in clips) {
          if (c case [String id, int a, int b]) {
            if (!key.hasMatch(id) || a < 0 || b - a < 500) throw invalid;
            parts.putIfAbsent(id, () => {}).add((a: a, b: b));
          } else {
            throw invalid;
          }
        }
        return Backup._(scope, lists, records.values.toList(), parts);
      }
    }
    throw invalid;
  }

  Future<void> merge(Shelf shelf, Listening listening) async {
    if (scope != shelf.scope || scope != listening.account) throw invalid;
    final merged = {...shelf.groups};
    for (final e in groups.entries) {
      merged[e.key] = <int>{...?merged[e.key], ...e.value}.toList();
    }
    final payload = jsonEncode(merged);
    if (utf8.encode(payload).length > 1048576) {
      throw const FormatException('合并后列表太大');
    }
    final db = shelf.db;
    if (db != null) {
      await db.execute('ATTACH DATABASE ? AS audio', [listening.path]);
      try {
        await db.transaction((txn) async {
          final batch = txn.batch();
          batch.insert('shelves', {
            'scope': scope,
            'payload': payload,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
          for (final b in marks) {
            batch.insert(
              'audio.marks',
              b.row(scope),
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
          }
          for (final e in clips.entries) {
            for (final c in e.value) {
              batch.insert('audio.clips', {
                'scope': scope,
                'track': e.key,
                'a': c.a,
                'b': c.b,
              }, conflictAlgorithm: ConflictAlgorithm.ignore);
            }
          }
          await batch.commit(noResult: true);
        });
      } finally {
        await db.execute('DETACH DATABASE audio');
      }
    }
    shelf.groups.addAll(merged);
    for (final b in marks) {
      listening.records.putIfAbsent(b.key, () => b);
    }
    for (final e in clips.entries) {
      listening.clips.putIfAbsent(e.key, () => {}).addAll(e.value);
    }
  }
}

class BackupTile extends StatefulWidget {
  final Shelf shelf;
  final Listening listening;
  final VoidCallback changed;
  const BackupTile(this.shelf, this.listening, this.changed, {super.key});
  @override
  State<BackupTile> createState() => _BackupTileState();
}

class _BackupTileState extends State<BackupTile> {
  bool busy = false;
  void notice(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> run(bool save) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final s = widget.shelf, l = widget.listening;
      if (save) {
        final bytes = Backup.encode(s, l);
        Backup.parse(bytes, s.scope);
        if (await files.invokeMethod<bool>('save', bytes) == true) {
          notice('备份已保存');
        }
      } else {
        final bytes = await files.invokeMethod<Uint8List>('open');
        if (bytes == null || !mounted) return;
        final backup = Backup.parse(bytes, s.scope);
        final yes = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('确认合并备份？'),
            scrollable: true,
            content: Text('${backup.summary}\n\n同名列表去重合并，保留本机已有进度。请只导入可信文件。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('合并'),
              ),
            ],
          ),
        );
        if (yes != true || !mounted) return;
        await backup.merge(s, l);
        widget.changed();
        notice('备份已合并');
      }
    } on FormatException catch (e) {
      notice(e.message);
    } on DatabaseException {
      notice('数据库写入失败，请检查剩余空间后重试');
    } on PlatformException catch (e) {
      notice(e.message ?? '文件操作失败');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    leading: const Icon(Icons.inventory_2_outlined),
    title: const Text('备份与恢复'),
    children: [
      const Text('保存当前账号的收藏、列表、进度和片段。文件为明文，含列表名称，请妥善保管。不含音频、密码和浏览历史。'),
      if (busy) const Text('正在处理备份…'),
      Wrap(
        spacing: 12,
        children: [
          OutlinedButton(
            onPressed: busy ? null : () => run(true),
            child: const Text('导出备份'),
          ),
          FilledButton(
            onPressed: busy ? null : () => run(false),
            child: const Text('选择备份'),
          ),
        ],
      ),
    ],
  );
}
