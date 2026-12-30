import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiloguard/main.dart';
import 'package:kiloguard/listening.dart';
import 'package:kiloguard/library.dart';
import 'package:kiloguard/protection.dart';
import 'package:dio/dio.dart';

void main() {
  setUp(() => safeMode.value = false);
  tearDown(() => safeMode.value = true);
  test('时间轴保留显式结束、换行、重复歌词和毫秒精度', () {
    final v = parseCaptions(
      'a.VTT',
      'WEBVTT\n\n00:01.250 --> 00:02.500 align:start\nA\nB\n\n00:04.000 --> 00:05.000\nC',
    );
    expect(v.first.text, 'A\nB');
    expect(v.first.endTime.inMilliseconds, 2500);
    expect(
      parseCaptions(
        'a.srt',
        '1\r\n00:01:00,050 --> 00:01:01,000\r\n字幕',
      ).single.startTime.inMilliseconds,
      60050,
    );
    expect(
      parseCaptions(
        'a.lrc',
        '\uFEFF[00:01.1][00:02]歌词',
      ).first.endTime.inMilliseconds,
      2000,
    );
  });
  test('跨文件夹匹配、拒绝串轨、同分等待手选', () {
    final files = <CaptionFile>[];
    final t = flatten(
      [
        {'title': '01 long recording.wav', 'mediaStreamUrl': '/a'},
        {
          'title': '字幕',
          'children': [
            for (final name in [
              '02 long recording.srt',
              '01 long recording.ja.vtt',
              '01 long recording.lrc',
            ])
              {'title': name, 'mediaDownloadUrl': '/c'},
            {
              'title': '01 long recording.lrc',
              'mediaDownloadUrl': 'http://invalid.test',
            },
          ],
        },
      ],
      Uri.parse(defaultHost),
      '',
      files,
    ).single..captions = files;
    expect(files.length, 3);
    expect(matchCaption(t), isNull);
    files.removeLast();
    expect(matchCaption(t), files.last);
    files.removeLast();
    expect(matchCaption(t), isNull);
  });
  test('合并并发请求、安全模式阻止传输和过期结果', () async {
    int count = 0;
    final c = Completer<String>();
    final tr = Translations(
      Listening.memory(),
      request: (s) {
        count++;
        return c.future;
      },
    )..select(2);
    final a = tr.get('a');
    expect(tr.get('a'), same(a));
    await Future<void>.delayed(Duration.zero);
    safeMode.value = true;
    c.complete('译文');
    expect(await a, 'a');
    expect(await tr.get('b'), 'b');
    expect(count, 1);
    tr.dispose();
  });
  testWidgets('双语、仅译文与清空恢复原文', (t) async {
    final tr = Translations(Listening.memory(), request: (s) async => '译文')
      ..select(2);
    await t.pumpWidget(MaterialApp(home: translated(tr, '原文')));
    await t.pumpAndSettle();
    expect(find.text('原文'), findsOneWidget);
    expect(find.text('译文'), findsOneWidget);
    tr.select(1);
    await t.pumpAndSettle();
    expect(find.text('原文'), findsNothing);
    expect(find.text('译文'), findsOneWidget);
    await tr.clear();
    await t.pumpAndSettle();
    expect(find.text('原文'), findsOneWidget);
    tr.dispose();
  });
  testWidgets('字幕同步、空档、偏移跳转与换轨', (t) async {
    final lib = Library(defaultHost);
    lib.http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (o, h) => h.resolve(
          Response(
            requestOptions: o,
            data: ResponseBody.fromBytes(
              utf8.encode('1\n00:00:01,000 --> 00:00:02,000\n字幕'),
              200,
            ),
          ),
        ),
      ),
    );
    final tr = Translations(Listening.memory());
    final pos = StreamController<Duration>.broadcast();
    Duration? seek;
    final url = Uri.parse('$defaultHost/a');
    final a = Track('a.wav', '', url, null)
      ..captions = [CaptionFile('a.srt', '', url)];
    Widget view(Track track) => MaterialApp(
      home: Scaffold(
        body: CaptionView(track, lib, tr, pos.stream, (time) async {
          seek = time;
        }, key: ObjectKey(track)),
      ),
    );
    await t.pumpWidget(view(a));
    await t.pumpAndSettle();
    pos.add(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(find.text('字幕'), findsNWidgets(2));
    pos.add(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text('字幕'), findsOneWidget);
    await t.tap(find.byTooltip('字幕延后半秒'));
    await t.pumpAndSettle();
    await t.tap(find.text('字幕').last);
    expect(seek?.inMilliseconds, 1500);
    await t.pumpWidget(view(Track('b.wav', '', url, null)));
    await t.pumpAndSettle();
    expect(find.text('字幕'), findsNothing);
    await pos.close();
    tr.dispose();
  });
}
