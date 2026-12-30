import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'library.dart';
import 'listening.dart';

class Shelf {
  final Database? db;
  final String scope;
  final groups = <String, List<int>>{'收藏': [], '历史': []};
  final known = <int, RowData>{};
  Shelf.memory() : db = null, scope = '';
  Shelf._(this.db, this.scope);
  static Future<Shelf> open(String host, String? account) async {
    final db = await openDatabase(
      'shelf.db',
      version: 1,
      onCreate: (d, _) => d.execute(
        'CREATE TABLE shelves(scope TEXT PRIMARY KEY, payload TEXT NOT NULL)',
      ),
    );
    final s = Shelf._(db, accountScope(host, account));
    final rows = await db.query(
      'shelves',
      where: 'scope=?',
      whereArgs: [s.scope],
    );
    if (rows.isNotEmpty) {
      final map = jsonDecode(rows.first['payload'] as String) as Map;
      for (final e in map.entries) {
        s.groups[e.key] = List<int>.from(e.value);
      }
    }
    return s;
  }

  Future<void> save() async {
    await db?.insert('shelves', {
      'scope': scope,
      'payload': jsonEncode(groups),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  void visit(int id) {
    final h = groups['历史']!
      ..remove(id)
      ..insert(0, id);
    if (h.length > 200) h.removeLast();
  }

  void toggle(String name, int id) {
    final ids = groups[name]!;
    if (!ids.remove(id)) ids.insert(0, id);
  }

  List<RowData> items(String group) => [
    for (final id in groups[group]!) known[id] ?? {'id': id, 'title': 'RJ$id'},
  ];
}

class Filters {
  final terms = <String, String>{};
  String order = 'release', sort = 'desc';
  static const labels = {
    'tag': '标签',
    '-tag': '排除标签',
    'va': '声优',
    'circle': '社团',
  };
  static const orders = {
    'release': '发布日期',
    'dl_count': '销量',
    'rate_average_2dp': '评分',
    'random': '随机推荐',
  };
  String query(String text) => [
    if (text.trim().isNotEmpty) text.trim(),
    for (final entry in terms.entries)
      for (final v
          in entry.value
              .split(RegExp('[,，]'))
              .map((v) => v.trim())
              .where((s) => s.isNotEmpty))
        '\$${entry.key}:$v\$',
  ].join(' ');
  bool get active =>
      terms.values.any((v) => v.isNotEmpty) ||
      order != 'release' ||
      sort != 'desc';
  Future<Filters?> edit(BuildContext context) async {
    final f = Filters()
      ..terms.addAll(terms)
      ..order = order
      ..sort = sort;
    return showDialog<Filters>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('筛选与排序'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in labels.entries)
              TextFormField(
                initialValue: terms[e.key],
                decoration: InputDecoration(
                  labelText: e.value,
                  hintText: '多项用逗号分隔',
                ),
                onChanged: (s) => f.terms[e.key] = s.trim(),
              ),
            DropdownButtonFormField<String>(
              initialValue: order,
              items: [
                for (final e in orders.entries)
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: (s) => f.order = s!,
            ),
            DropdownButtonFormField<String>(
              initialValue: sort,
              items: const [
                DropdownMenuItem(value: 'desc', child: Text('降序')),
                DropdownMenuItem(value: 'asc', child: Text('升序')),
              ],
              onChanged: (s) => f.sort = s!,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, Filters()),
            child: const Text('重置'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, f),
            child: const Text('应用'),
          ),
        ],
      ),
    );
  }
}
