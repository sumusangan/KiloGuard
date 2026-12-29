// ignore_for_file: file_names
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiloguard/src/services/music-index.dart';
import 'package:kiloguard/src/widgets/browser-tabs.dart';
import 'package:kiloguard/src/utils/local_file_url.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:path/path.dart' as p;

import 'package:kiloguard/src/screens/music-library.dart';
import 'package:kiloguard/src/widgets/floating-player.dart';
import 'package:kiloguard/src/widgets/shield.dart';
import 'package:kiloguard/src/models/audio_track.dart';
import 'package:kiloguard/src/utils/interface-style.dart';
import 'package:kiloguard/src/utils/theme.dart';
import 'package:kiloguard/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class _SampleLibrary extends Fake implements MusicIndex {
  @override
  Future<List<String>> folders() async => ['目录' * 60];
  @override
  Future<List<AudioTrack>> search(String text) async => [
    AudioTrack(
      id: '路径' * 70,
      title: '本地歌曲' * 35,
      url: 'file://a.wav',
      duration: const Duration(hours: 2),
    ),
  ];
}

void main() {
  testWidgets('七种风格和明暗主题下检查标签、音频库、搜索焦点快捷键和悬浮播放器', (t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final sample = _SampleLibrary();
    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(k);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
    }

    for (final style in InterfaceStyle.values) {
      for (final dark in [false, true]) {
        final theme = style.apply(
          dark ? AppTheme.darkTheme(null) : AppTheme.lightTheme(null),
        );
        t.view.physicalSize = const Size(420, 510);
        await t.pumpWidget(
          ProviderScope(
            overrides: [maskNamesProvider.overrideWithValue(false)],
            child: MaterialApp(
              theme: theme,
              localizationsDelegates: S.localizationsDelegates,
              supportedLocales: S.supportedLocales,
              locale: const Locale('zh'),
              home: BrowserTabs(
                home: (_) => MusicLibrary(
                  index: sample,
                  player: const SizedBox(height: 96),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.byType(ListTile), findsOneWidget);
        expect(t.getRect(find.byType(InputChip)).right, lessThanOrEqualTo(420));
        await t.tap(find.byType(TextField));
        await t.enterText(find.byType(TextField), '音轨');
        await t.pumpAndSettle(const Duration(milliseconds: 200));
        await key(LogicalKeyboardKey.keyT);
        expect(find.text('浏览 2'), findsOneWidget);
        await key(LogicalKeyboardKey.tab);
        expect(find.text('音轨'), findsOneWidget);
        await key(LogicalKeyboardKey.keyW);
        expect(find.text('浏览 1'), findsNothing);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
        t.view.physicalSize = const Size(360, 122);
        final commands = <String>[];
        await t.pumpWidget(
          MaterialApp(
            theme: theme,
            home: FloatingControls(
              data: const {
                'index': 123,
                'playing': true,
                'next': true,
                'previous': true,
                'ms': 3600000,
                'total': 7200000,
              },
              busy: false,
              failed: false,
              send: (cmd, [value]) async {
                commands.add(cmd);
              },
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(
          t.widget<Icon>(find.byIcon(Icons.pause)).color,
          theme.colorScheme.onPrimary,
        );
        for (final icon in [
          Icons.skip_previous,
          Icons.pause,
          Icons.skip_next,
        ]) {
          await t.tap(find.byIcon(icon));
        }
        await t.tap(find.byType(Slider));
        await t.pumpAndSettle();
        expect(
          commands,
          containsAllInOrder(['previous', 'toggle', 'next', 'seek']),
        );
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
      }
    }
  });
  sqfliteFfiInit();
  test('递归建库、字面量搜索、短词与多词匹配，增量刷新和移除不破坏文件', () async {
    final temp = await Directory.systemTemp.createTemp('music-test-');
    final dir = await Directory(p.join(temp.path, '雨の夜')).create();
    final song = File(p.join(dir.path, '風鈴 100%20#_Rain.wav'));
    final data = ByteData(16000 + 44);
    data.buffer.asUint8List().setAll(0, 'RIFF    WAVEfmt '.codeUnits);
    data.buffer.asUint8List().setAll(36, 'data'.codeUnits);
    for (final e in {
      4: data.lengthInBytes - 8,
      16: 16,
      24: 8000,
      28: 16000,
      40: data.lengthInBytes - 44,
    }.entries) {
      data.setUint32(e.key, e.value, Endian.little);
    }
    for (final e in {20: 1, 22: 1, 32: 2, 34: 16}.entries) {
      data.setUint16(e.key, e.value, Endian.little);
    }
    await song.writeAsBytes(data.buffer.asUint8List());
    await File(p.join(dir.path, 'noise.txt')).writeAsString('skip');
    final db = await MusicIndex.open(inMemoryDatabasePath);
    addTearDown(() async {
      await db.db.close();
      await temp.delete(recursive: true);
    });
    await db.scan(temp.path);
    expect(db.indexed, isTrue);
    expect((await db.search('')).length, 1);
    for (final word in [
      '風',
      '風鈴',
      '雨の夜',
      '雨の夜 RAIN',
      '100%',
      '_',
      '%20',
      'rain 風鈴',
    ]) {
      final result = (await db.search(word)).single;
      expect(LocalFileUrl.pathFromUrl(result.url), song.path);
    }
    expect(await db.search('rain" OR *'), isEmpty);
    expect(await db.search('noise'), isEmpty);
    await db.scan(temp.path);
    expect(await db.search('rain'), hasLength(1));
    await expectLater(db.scan(dir.path), throwsFormatException);
    final moved = await song.rename(p.join(dir.path, 'new.wav'));
    await db.scan(temp.path);
    expect(await db.search('rain'), isEmpty);
    expect(await db.search('new'), hasLength(1));
    await db.remove(temp.path);
    expect(await db.search('new'), isEmpty);
    expect(await moved.exists(), isTrue);
  });
  testWidgets('标签页独立导航、快捷键切换和关闭保留原页面', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: BrowserTabs(
          home: (c) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(c).push(
                MaterialPageRoute(
                  builder: (_) => const Scaffold(body: Text('详情')),
                ),
              ),
              child: const Text('进入'),
            ),
          ),
        ),
      ),
    );
    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(k);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
    }

    await t.tap(find.text('进入'));
    await t.pumpAndSettle();
    expect(find.text('详情'), findsOneWidget);
    await key(LogicalKeyboardKey.keyT);
    expect(find.text('浏览 2'), findsOneWidget);
    expect(find.text('进入'), findsOneWidget);
    await key(LogicalKeyboardKey.tab);
    expect(find.text('详情'), findsOneWidget);
    await key(LogicalKeyboardKey.keyW);
    expect(find.text('进入'), findsOneWidget);
    await key(LogicalKeyboardKey.keyW);
    expect(find.text('进入'), findsOneWidget);
  });
}
