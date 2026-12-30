import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiloguard/privacy.dart';
import 'package:kiloguard/protection.dart';
import 'package:kiloguard/main.dart';
import 'package:kiloguard/listening.dart';
import 'package:kiloguard/catalog.dart';
import 'widget_test.dart' show mock, Stub;

void main() {
  tearDown(() {
    privacy.lock = false;
    privacy.locked = false;
    privacy.away = false;
    privacy.hidden = false;
    privacy.auto = false;
    safeMode.value = true;
  });
  test('后台锁定阈值与自动安全模式', () {
    final p = Privacy()
      ..lock = true
      ..auto = true;
    expect(p.expired(29999), false);
    expect(p.expired(30000), true);
    safeMode.value = false;
    p.delay = 0;
    p.didChangeAppLifecycleState(AppLifecycleState.hidden);
    expect(safeMode.value, true);
    p.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(p.locked, true);
  });
  testWidgets('锁定界面取消验证保留遮挡，验证通过恢复', (t) async {
    bool ok = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (c) async => ok);
    privacy.locked = true;
    await t.pumpWidget(const MaterialApp(home: PrivacyGate(Text('受保护内容'))));
    expect(find.text('受保护内容'), findsNothing);
    await t.tap(find.text('验证身份并解锁'));
    await t.pumpAndSettle();
    expect(find.text('受保护内容'), findsNothing);
    ok = true;
    await t.tap(find.text('验证身份并解锁'));
    await t.pumpAndSettle();
    expect(find.text('受保护内容'), findsOneWidget);
  });
  testWidgets('三指手势触发保护，两指不误触', (t) async {
    safeMode.value = false;
    await t.pumpWidget(const MaterialApp(home: PrivacyGate(SizedBox.expand())));
    final a = await t.startGesture(const Offset(50, 50), pointer: 1);
    final b = await t.startGesture(const Offset(100, 50), pointer: 2);
    expect(safeMode.value, false);
    final c = await t.startGesture(const Offset(150, 50), pointer: 3);
    await t.pump();
    expect(safeMode.value, true);
    await a.up();
    await b.up();
    await c.up();
  });
  testWidgets('无痕浏览和收听不新增记录', (t) async {
    privacy.hidden = true;
    final shelf = Shelf.memory();
    final db = Listening.memory();
    final p = Stub();
    await t.pumpWidget(
      MaterialApp(
        home: Browse(
          mock([]),
          p,
          const [
            {'id': 1, 'title': '测试'},
          ],
          shelf: shelf,
          listening: db,
        ),
      ),
    );
    await t.tap(find.byType(ListTile));
    await t.pumpAndSettle();
    expect(shelf.groups['历史'], isEmpty);
    await t.tap(find.text('音轨 00'));
    await t.pumpAndSettle();
    p.position = const Duration(seconds: 45);
    await t.pump(const Duration(seconds: 3));
    expect(db.records, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
}
