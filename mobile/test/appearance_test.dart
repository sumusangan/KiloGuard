import 'package:flutter/material.dart';
import 'package:kiloguard/playback.dart';
import 'package:kiloguard/cache.dart';
import 'package:just_audio/just_audio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiloguard/appearance.dart';
import 'package:kiloguard/main.dart';
import 'package:kiloguard/library.dart';
import 'package:kiloguard/protection.dart';
import 'widget_test.dart' show Stub, StudioStub, mock;

void main() {
  tearDown(() {
    appearance.restore({});
    safeMode.value = true;
  });
  test('次序恢复、必选按钮及系统配色回退', () {
    final a = Appearance();
    a.restore({
      'order': [4, 4, 9, 0],
      'hidden': [2, 1],
      'mode': 3,
      'dynamic': true,
      'size': 78,
    });
    expect(a.order, [4, 0, 1, 2, 3, 5]);
    expect(a.hidden, {1});
    expect(a.size, 36);
    expect(a.theme(true).scaffoldBackgroundColor, Colors.black);
    final colors = ColorScheme.fromSeed(seedColor: Colors.pink);
    expect(a.theme(false, colors).colorScheme.primary, colors.primary);
    final b = Appearance()..restore(a.values);
    expect(b.values, a.values);
  });
  testWidgets('波形左右切歌、双击定位和禁用', (t) async {
    final steps = <int>[], times = <int>[];
    Future<void> draw() => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WaveGestures(
            step: steps.add,
            jump: times.add,
            child: const SizedBox(width: 300, height: 110),
          ),
        ),
      ),
    );
    await draw();
    for (final x in [-100.0, 100.0]) {
      await t.dragFrom(const Offset(150, 50), Offset(x, 0));
      await t.pumpAndSettle();
    }
    expect(steps, [1, -1]);
    Future<void> twice(double x) async {
      await t.tapAt(Offset(x, 50));
      await t.pump(const Duration(milliseconds: 70));
      await t.tapAt(Offset(x, 50));
      await t.pump(const Duration(milliseconds: 350));
    }

    await twice(60);
    await twice(260);
    expect(times, [-10, 10]);
    appearance.swipe = false;
    appearance.tap = false;
    await draw();
    await twice(60);
    await t.dragFrom(const Offset(150, 50), const Offset(-100, 0));
    expect(steps.length, 2);
    expect(times.length, 2);
  });
  testWidgets('播放栏拖动排序、勾选及恢复默认', (t) async {
    await t.binding.setSurfaceSize(const Size(1100, 920));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(const MaterialApp(home: PersonalPage()));
    await t.pumpAndSettle();
    await t.tap(find.text('像素风格'));
    await t.pumpAndSettle();
    expect(appearance.style, 6);
    await t.tap(find.byType(Checkbox).first);
    await t.pumpAndSettle();
    expect(appearance.hidden.contains(0), isTrue);
    final handle = find.byIcon(Icons.drag_handle).first;
    await t.ensureVisible(handle);
    await t.pumpAndSettle();
    final drag = await t.startGesture(t.getCenter(handle));
    await t.pump();
    for (int n = 0; n < 10; n++) {
      await drag.moveBy(const Offset(0, 7));
      await t.pump(const Duration(milliseconds: 40));
    }
    await drag.up();
    await t.pumpAndSettle();
    expect(appearance.order.first, 1);
    await t.tap(find.text('恢复默认'));
    await t.pumpAndSettle();
    expect(appearance.order.first, 0);
    expect(appearance.hidden, {4, 5});
  });
  testWidgets('横屏搜索时键盘弹出不挤压内容', (t) async {
    await t.binding.setSurfaceSize(const Size(720, 360));
    addTearDown(() => t.binding.setSurfaceSize(null));
    safeMode.value = false;
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(720, 360),
            viewInsets: EdgeInsets.only(bottom: 210),
          ),
          child: Browse(Library(defaultHost), Stub(), const [
            {'id': 1, 'title': '示例'},
          ]),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byType(SearchBar), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  for (final size in [
    const Size(320, 480),
    const Size(640, 320),
    const Size(320, 568),
    const Size(720, 360),
    const Size(1024, 768),
  ]) {
    testWidgets('个性化、首页和主题切换 $size', (t) async {
      if (size.shortestSide == 320 && size.height != 568) {
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      }
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      safeMode.value = false;
      final a = appearance;
      final home = Browse(Library(defaultHost), Stub(), [
        for (int i = 0; i < 4; i++)
          {
            'id': i,
            'title': '标题 $i',
            'tags': [
              {'name': '标签'},
            ],
          },
      ]);
      await t.pumpWidget(
        ListenableBuilder(
          listenable: a,
          builder: (_, child) => MaterialApp(
            theme: a.theme(a.mode == 3),
            themeAnimationDuration: Duration.zero,
            home: home,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('个性化'));
      await t.pumpAndSettle();
      expect(find.text('外观'), findsOneWidget);
      for (int i = 1; i <= 6; i++) {
        await a.change(() {
          a.style = i;
          a.layout = i % 3;
          a.mode = i.isEven ? 3 : 1;
          a.size = 36;
        });
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
      await t.tap(find.byTooltip('Back'));
      await t.pumpAndSettle();
      await a.change(() {
        a.layout = 2;
        a.tags = false;
      });
      await t.pumpAndSettle();
      expect(find.byType(Card), findsWidgets);
      expect(find.text('标签'), findsNothing);
      safeMode.value = true;
      await t.pumpAndSettle();
      expect(find.byType(Card), findsNothing);
      expect(find.text('标题 0'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('全主题播放栏、按钮隐藏和队列保持 $size', (t) async {
      if (size.shortestSide == 320 && size.height != 568) {
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      }
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            playbackChannel,
            (c) async => c.method == 'wave' ? List.filled(120, 0) : null,
          );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cacheChannel, (c) async {
            if (c.method == 'status') return {'target': 45, 'network': 0};
            if (c.method == 'library') return [0, 0, [], false, ''];
            return null;
          });
      final player = StudioStub();
      final home = Browse(mock([], pair: true), player, const [
        {'id': 33, 'title': '测试'},
      ]);
      await t.pumpWidget(
        ListenableBuilder(
          listenable: appearance,
          builder: (_, child) => MaterialApp(
            theme: appearance.theme(false),
            themeAnimationDuration: Duration.zero,
            home: home,
          ),
        ),
      );
      await t.tap(find.byType(ListTile));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.text('音轨 00'),
        100,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.pumpAndSettle();
      await t.tap(find.text('音轨 00'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('全屏播放器'));
      await t.pumpAndSettle();
      player.updates.add(
        SequenceState(
          sequence: player.sequence,
          currentIndex: 0,
          shuffleIndices: [0, 1],
          shuffleModeEnabled: false,
          loopMode: LoopMode.off,
        ),
      );
      await t.pumpAndSettle();
      for (int i = 1; i <= 6; i++) {
        await appearance.change(() {
          appearance.style = i;
          appearance.hidden = {1};
          appearance.order = [4, 2, 3, 5, 1, 0];
        });
        await t.pumpAndSettle();
        expect(find.byTooltip('上一首'), findsNothing);
        expect(find.byTooltip('后退 10 秒'), findsWidgets);
        expect(player.sequence.length, 2);
        expect(player.currentIndex, 0);
        expect(t.takeException(), isNull);
      }
      await t.pumpWidget(const SizedBox());
      await player.updates.close();
    });
  }
}
