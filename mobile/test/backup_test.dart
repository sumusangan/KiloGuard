import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiloguard/backup.dart';
import 'package:kiloguard/catalog.dart';
import 'package:kiloguard/listening.dart' hide Clip;

void main() {
  final id = accountScope('secret', null);
  late Shelf s;
  late Listening l;
  setUp(() {
    s = Shelf.memory()
      ..groups['收藏'] = [1, 2]
      ..groups['列表'] = [3, 1]
      ..groups['历史'] = [9123456];
    l = Listening.memory()
      ..records[id] = Bookmark(id, 1, 0, 333, 2000, false)
      ..clips[id] = {(a: 100, b: 1500)};
  });
  test('备份不含历史、明文账号或作品元数据', () {
    s.known[1] = {'title': 'SECRET'};
    final text = utf8.decode(Backup.encode(s, l));
    for (final word in ['历史', '9123456', 'secret', 'SECRET']) {
      expect(text, isNot(contains(word)));
    }
  });
  test('支持中文列表、收藏、逐轨进度和片段', () async {
    final a = Shelf.memory(), b = Listening.memory();
    await Backup.parse(Backup.encode(s, l), '').merge(a, b);
    expect(a.groups['收藏'], [1, 2]);
    expect(a.groups['列表'], [3, 1]);
    expect(b.records[id]!.ms, 333);
    expect(b.clips[id]!.single, (a: 100, b: 1500));
  });
  test('重复恢复保留已有顺序和进度', () async {
    final a = Shelf.memory()
      ..groups['列表'] = [1, 7]
      ..visit(9);
    final b = Listening.memory()
      ..records[id] = Bookmark(id, 1, 0, 111, 2000, false);
    final data = Backup.parse(Backup.encode(s, l), '');
    for (var i = 0; i < 2; i++) {
      await data.merge(a, b);
    }
    expect(a.groups['列表'], [1, 7, 3]);
    expect(a.groups['历史'], [9]);
    expect(b.records[id]!.ms, 111);
    expect(b.clips[id]!.length, 1);
  });
  test('拒绝其他账号、截断、篡改及超限', () {
    final bytes = Backup.encode(s, l);
    expect(() => Backup.parse(bytes, 'other'), throwsFormatException);
    for (final v in [
      bytes.sublist(0, 12),
      Uint8List(limit + 1),
      utf8.encode(utf8.decode(bytes).replaceAll('333', '555')),
    ]) {
      expect(() => Backup.parse(v, ''), throwsFormatException);
    }
  });
  test('有正确校验值也拒绝错误内容', () {
    l.clips[id] = {(a: 40, b: 80)};
    expect(() => Backup.parse(Backup.encode(s, l), ''), throwsFormatException);
    l.clips.clear();
    s.groups['收藏'] = [-1];
    expect(() => Backup.parse(Backup.encode(s, l), ''), throwsFormatException);
  });
  testWidgets('小屏预览取消后不写入，确认合并刷新页面', (t) async {
    t.view.physicalSize = const Size(340, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final a = Shelf.memory(), b = Listening.memory();
    var n = 0;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(files, (c) async => Backup.encode(s, l));
    addTearDown(() => messenger.setMockMethodCallHandler(files, null));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ListView(children: [BackupTile(a, b, () => n++)])),
      ),
    );
    Future<void> tap(String text) async {
      await t.tap(find.text(text));
      await t.pumpAndSettle();
    }

    await tap('备份与恢复');
    await tap('选择备份');
    await tap('取消');
    expect(n, 0);
    expect(b.records, isEmpty);
    await tap('选择备份');
    await tap('合并');
    expect(n, 1);
    expect(a.groups['收藏'], [1, 2]);
    expect(t.takeException(), isNull);
  });
}
