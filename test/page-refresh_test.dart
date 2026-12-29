import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kiloguard/src/screens/downloads_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiloguard/l10n/app_localizations.dart';
import 'package:kiloguard/src/widgets/page-refresh.dart';
import 'package:kiloguard/src/widgets/page-translation.dart';

Widget app(Widget child) => MaterialApp(
  localizationsDelegates: S.localizationsDelegates,
  supportedLocales: S.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  testWidgets('窄窗口中打开调度与批量添加，校验非法参数', (tester) async {
    tester.view.physicalSize = const Size(420, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(child: app(const DownloadsScreen())));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下载调度'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '1');
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('批量添加作品'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'RJ123,RJ123 456');
    await tester.pumpAndSettle();
    expect(find.text('添加 2 部'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'RJabc');
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('鼠标和 F5 共用刷新状态，完成后可以再次刷新', (tester) async {
    var count = 0;
    final done = Completer<void>();
    await tester.pumpWidget(
      app(
        PageRefreshButton(
          onRefresh: () {
            count++;
            return done.future;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    expect(count, 1);
    done.complete();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    expect(count, 2);
    await tester.pumpAndSettle();
  });

  testWidgets('F5 仅刷新前台标签，弹窗覆盖时不刷新', (tester) async {
    final hits = [0, 0];
    await tester.pumpWidget(
      app(
        IndexedStack(
          index: 1,
          children: List.generate(
            2,
            (i) => PageTranslationTab(
              active: i == 1,
              child: PageRefreshButton(
                onRefresh: () async {
                  hits[i]++;
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    await tester.pumpAndSettle();
    expect(hits, [0, 1]);
    showDialog<void>(
      context: tester.element(find.byType(IndexedStack).last),
      builder: (_) => const AlertDialog(title: Text('确认')),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    expect(hits, [0, 1]);
  });

  testWidgets('已绑定的安全快捷键优先于刷新', (tester) async {
    var hits = 0;
    var shortcut = false;
    await tester.pumpWidget(
      app(
        CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.f5): () {
              shortcut = true;
            },
          },
          child: Focus(
            autofocus: true,
            child: PageRefreshButton(
              onRefresh: () async {
                hits++;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    expect(shortcut, isTrue);
    expect(hits, 0);
  });
}
