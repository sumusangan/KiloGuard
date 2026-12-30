import 'dart:async';
import 'dart:convert';
import 'package:kiloguard/downloads.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiloguard/main.dart';
import 'package:kiloguard/catalog.dart';
import 'package:kiloguard/playback.dart';
import 'package:flutter/services.dart';
import 'package:kiloguard/listening.dart';
import 'package:kiloguard/library.dart';
import 'package:just_audio/just_audio.dart';
import 'package:dio/dio.dart';
import 'package:kiloguard/cache.dart';
import 'package:kiloguard/protection.dart';

class Stub implements AudioPlayer {
  @override
  bool get playing => false;
  @override
  Stream<int?> get currentIndexStream => const Stream.empty();
  @override
  int? currentIndex;
  @override
  Duration position = Duration.zero;
  @override
  Duration get bufferedPosition => position + const Duration(seconds: 15);
  @override
  Duration? get duration => const Duration(minutes: 2);
  @override
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Future<void> clearAudioSources() async {
    selected = null;
    currentIndex = null;
  }

  Uri? selected;
  int played = 0;
  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    currentIndex = initialIndex;
    position = initialPosition ?? Duration.zero;
    selected = (audioSources[initialIndex!] as UriAudioSource).uri;
    return const Duration(minutes: 2);
  }

  @override
  Future<void> play() async {
    played++;
  }

  @override
  Stream<PlayerException> get errorStream => const Stream.empty();
  @override
  Stream<PlayerState> get playerStateStream => const Stream.empty();
  @override
  Stream<SequenceState> get sequenceStateStream => const Stream.empty();
  @override
  Future<void> stop() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Library mock(List<RequestOptions> seen, {bool pair = false}) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (o, h) {
        seen.add(o);
        h.resolve(
          Response(
            requestOptions: o,
            data: o.path.endsWith('/me')
                ? {'token': 'abc'}
                : o.path.contains('tracks')
                ? [
                    {
                      'title': 'test.mp3',
                      'type': 'audio',
                      'mediaStreamUrl': '/test',
                      'streamLowQualityUrl': '/lite',
                    },
                    {'title': 'test.lrc', 'mediaDownloadUrl': '/sub'},
                    if (pair)
                      {
                        'title': 'b.wav',
                        'type': 'audio',
                        'mediaStreamUrl': '/b',
                      },
                  ]
                : {
                    'works': [
                      {'id': 33, 'title': '一段很长的作品名称' * 12},
                    ],
                  },
          ),
        );
      },
    ),
  );
  return Library(defaultHost, client: dio);
}

class StepStub extends Stub {
  @override
  int? get nextIndex => 1;
  final indices = StreamController<int?>.broadcast(sync: true);
  final requests = <int?>[];
  @override
  Stream<int?> get currentIndexStream => indices.stream;
  @override
  Future<void> seek(Duration? target, {int? index}) async {
    requests.add(index);
    if (requests.length > 1) return;
    indices.add(currentIndex);
    position = target ?? Duration.zero;
    currentIndex = index;
    indices.add(index);
  }
}

class StudioStub extends Stub {
  @override
  List<IndexedAudioSource> sequence = [];
  final updates = StreamController<SequenceState>.broadcast();
  @override
  Stream<SequenceState> get sequenceStateStream => updates.stream;
  @override
  bool get hasNext => true;
  @override
  bool get hasPrevious => false;
  @override
  Stream<Duration?> get durationStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  bool shuffleModeEnabled = false;
  @override
  LoopMode loopMode = LoopMode.off;
  @override
  Future<void> setLoopMode(LoopMode m) async {
    loopMode = m;
  }

  @override
  Future<void> setShuffleModeEnabled(bool x) async {
    shuffleModeEnabled = x;
  }

  @override
  Future<void> shuffle() async {}
  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    sequence = audioSources.cast<IndexedAudioSource>();
    final d = await super.setAudioSources(
      audioSources,
      initialIndex: initialIndex,
    );
    updates.add(
      SequenceState(
        sequence: sequence,
        currentIndex: currentIndex,
        shuffleIndices: [0, 1],
        shuffleModeEnabled: false,
        loopMode: LoopMode.off,
      ),
    );
    return d;
  }
}

class OptionsStub extends Stub {
  @override
  double speed = 1;
  @override
  Stream<double> get speedStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Future<void> setSpeed(double value) async {
    speed = value;
  }

  bool running = true;
  @override
  bool get playing => running;
  @override
  Future<void> pause() async {
    running = false;
  }
}

class StallPlayer extends Stub {
  final events = StreamController<PlayerState>.broadcast(sync: true);
  @override
  Stream<PlayerState> get playerStateStream => events.stream;
  @override
  bool playing = false;
  @override
  ProcessingState processingState = ProcessingState.ready;
  void update(ProcessingState state, {bool play = true}) {
    playing = play;
    processingState = state;
    events.add(PlayerState(play, state));
  }

  @override
  int? get nextIndex => null;
  List<Uri> urls = [];
  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> sources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) {
    urls = sources.cast<UriAudioSource>().map((e) => e.uri).toList();
    return super.setAudioSources(
      sources,
      initialIndex: initialIndex,
      initialPosition: initialPosition,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('缓冲不足时下载让行，缓冲充足或本轨已完整时恢复', () {
    const left = Duration(minutes: 2);
    expect(prioritizePlayback(false, const Duration(seconds: 4), left), isTrue);
    expect(prioritizePlayback(true, const Duration(seconds: 10), left), isTrue);
    expect(
      prioritizePlayback(false, const Duration(seconds: 10), left),
      isFalse,
    );
    expect(
      prioritizePlayback(true, const Duration(seconds: 16), left),
      isFalse,
    );
    expect(
      prioritizePlayback(
        true,
        const Duration(seconds: 2),
        const Duration(seconds: 2),
      ),
      isFalse,
    );
    expect(prioritizePlayback(false, Duration.zero, null), isTrue);
  });
  testWidgets('短暂停顿不提示，持续缓冲手动省流仅替换当前音轨并保留进度', (t) async {
    final player = StallPlayer();
    addTearDown(player.events.close);
    await t.pumpWidget(
      MaterialApp(
        home: Browse(mock([], pair: true), player, const [
          {'id': 33, 'title': '作品'},
        ]),
      ),
    );
    await t.tap(find.byType(ListTile).first);
    await t.pumpAndSettle();
    await t.tap(find.text('音轨 00'));
    await t.pumpAndSettle();
    player.position = const Duration(milliseconds: 17891);
    player.update(ProcessingState.buffering);
    await t.pump(const Duration(seconds: 3));
    player.update(ProcessingState.ready);
    await t.pump(const Duration(seconds: 2));
    expect(find.text('切换省流'), findsNothing);
    player.update(ProcessingState.buffering);
    await t.pump(const Duration(seconds: 4));
    await t.pump(const Duration(milliseconds: 500));
    expect(player.selected!.path, '/test');
    expect(find.text('切换省流'), findsOneWidget);
    await t.tap(find.text('切换省流'));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(player.position.inMilliseconds, 17891);
    expect(player.urls.map((v) => v.path), ['/lite', '/b']);
    expect(player.played, 1);
    player.update(ProcessingState.buffering);
    await t.pump(const Duration(seconds: 5));
    expect(find.text('切换省流'), findsNothing);
  });
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          cacheChannel,
          (call) async => call.method == 'status' ? {} : null,
        );
  });
  test('缓冲足够或短曲已完整缓冲才预加载', () {
    expect(readyForPreview(const Duration(seconds: 11), null), isFalse);
    expect(readyForPreview(const Duration(seconds: 12), null), isTrue);
    expect(
      readyForPreview(const Duration(seconds: 4), const Duration(seconds: 4)),
      isTrue,
    );
    expect(readyForPreview(Duration.zero, Duration.zero), isFalse);
  });
  test('区分部分缓存、缓存中和完整命中', () {
    expect(CacheEntry.from([10, 20, 'idle']).label, contains('可续传'));
    expect(CacheEntry.from([10, 20, 'running']).label, contains('50%'));
    expect(CacheEntry.from([10, 10, 'idle']).done, isTrue);
    expect(CacheEntry.from([10, -1, 'idle']).done, isFalse);
  });
  test('拒绝明文登录和地址中的凭据', () {
    for (final s in [
      'http://example.com',
      'https://user:pass@example.org',
      'https://example.org/a',
      '',
    ]) {
      expect(() => Library(s), throwsFormatException);
    }
  });
  test('递归筛选音轨且不接收本机文件地址', () {
    final list = flatten([
      {
        'title': 'A',
        'children': [
          {
            'title': 'B',
            'children': [
              {
                'title': 'abc.FLAC',
                'mediaStreamUrl': '/abc',
                'streamLowQualityUrl': 'https://media.example/low',
              },
            ],
          },
          {'type': 'audio', 'mediaStreamUrl': 'file:///bad'},
          {'type': 'image', 'mediaStreamUrl': '/x'},
        ],
      },
    ], Uri.parse(defaultHost)).toList();
    expect(list.single.folder, 'A / B');
    expect(list.single.url.toString(), '$defaultHost/abc');
    expect(list.single.low?.path, '/low');
  });
  test('账户登录、请求鉴权、搜索编码和目录请求', () async {
    final seen = <RequestOptions>[];
    final lib = mock(seen);
    await lib.login('guest', 'test');
    expect(seen.first.data, {'name': 'guest', 'password': 'test'});
    expect(seen.first.headers.containsKey('Authorization'), false);
    await lib.works('中文 / test', 2);
    expect(seen.last.headers['Authorization'], 'Bearer abc');
    expect(seen.last.uri.pathSegments.last, '中文 / test');
    expect(seen.last.queryParameters['page'], 2);
    expect((await lib.tracks(33)).single.name, 'test.mp3');
    expect(seen.last.uri.query, 'v=2');
  });
  test('游客请求不附带凭据', () async {
    final seen = <RequestOptions>[];
    await mock(seen).works('', 1);
    expect(seen.single.headers.containsKey('Authorization'), false);
  });
  test(
    '超过一小时的进度',
    () => expect(clock(const Duration(seconds: 3661)), '01:01:01'),
  );
  test('系统元数据匿名化，不包含真实标识', () {
    final item = privateItem(2, 3);
    expect(item.title, '音轨 03');
    expect(item.id, 'queue-2-3');
    expect(item.album, 'KiloGuard');
    expect(item.artUri, isNull);
    expect(item.extras, isNull);
  });
  testWidgets('安全模式切换真实标题和搜索，蓝牙放行不跨模式保留', (t) async {
    final calls = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(screenPrivacy, (call) async {
      calls.add('secure:${call.arguments}');
      return null;
    });
    messenger.setMockMethodCallHandler(protection, (call) async {
      calls.add(
        'guard:${call.arguments["safe"]}:${call.arguments["bluetooth"]}',
      );
      return null;
    });
    addTearDown(() {
      safeMode.value = true;
      allowBluetooth = false;
    });
    final p = Stub();
    await t.pumpWidget(
      MaterialApp(
        home: Browse(mock([]), p, [
          {'id': 33, 'title': '原作品名'},
        ]),
      ),
    );
    Future<void> choose(String label) async {
      await t.tap(find.byType(SafetyButton));
      await t.pumpAndSettle();
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    expect(find.text('原作品名'), findsNothing);
    await choose('本次允许经典蓝牙耳机');
    expect(allowBluetooth, isTrue);
    expect(safeMode.value, isTrue);
    await choose('关闭安全模式，允许外放');
    expect(allowBluetooth, isFalse);
    expect(find.text('原作品名'), findsOneWidget);
    expect(find.byType(SearchBar), findsOneWidget);
    await t.tap(find.text('原作品名'));
    await t.pumpAndSettle();
    expect(find.text('test.mp3'), findsOneWidget);
    await choose('开启安全模式');
    expect(find.text('test.mp3'), findsNothing);
    expect(find.text('原作品名'), findsNothing);
    expect(find.text('音轨 00'), findsOneWidget);
    expect(calls, [
      'secure:true',
      'guard:true:true',
      'guard:false:false',
      'secure:false',
      'secure:true',
      'guard:true:false',
    ]);
  });
  test('记录隔离、换签名和目录重排、完成归零', () async {
    expect(
      accountScope(defaultHost, null),
      isNot(accountScope(defaultHost, 'guest')),
    );
    expect(
      accountScope(defaultHost, 'u'),
      isNot(accountScope('https://b.example', 'u')),
    );
    final a = Track('file', 'f', Uri.parse('https://example/a?k=1'), null);
    final b = Track('file', 'f', Uri.parse('https://cdn/a?k=2'), null);
    final key = trackKey(3, a);
    expect(trackKey(3, b), key);
    expect(trackKey(4, b), isNot(key));
    expect(trackKey(3, Track('file', 'g', b.url, null)), isNot(key));
    final saved = Bookmark(key, 3, 5, 12000, 12000, true).row('scope');
    expect(saved.toString(), isNot(contains('file')));
    expect(Bookmark.read(saved).start, Duration.zero);
    final db = Listening.memory();
    await db.save(Bookmark(key, 3, 5, 12000, 24000, false));
    await db.save(const Bookmark('b', 3, 1, 22000, 24000, false));
    await db.save(Bookmark(key, 3, 0, 13000, 24000, false));
    expect(db.recent.map((b) => b.key), [key, 'b']);
    expect(db.recent.first.start.inSeconds, 13);
    await db.clear();
    expect(db.recent, isEmpty);
  });
  testWidgets('重新进入不会自动播放，按音轨标识恢复，暂停时清空不复现', (t) async {
    final player = Stub();
    final db = Listening.memory();
    final key = trackKey(
      33,
      Track('test.mp3', '', Uri.parse('$defaultHost/test'), null),
    );
    await db.save(Bookmark(key, 33, 9, 17345, 120000, false));
    await t.pumpWidget(
      MaterialApp(home: Browse(mock([]), player, const [], listening: db)),
    );
    expect(player.played, 0);
    await t.tap(find.byTooltip('最近收听'));
    await t.pumpAndSettle();
    expect(find.textContaining('test.mp3'), findsNothing);
    await t.tap(find.textContaining('RJ33'));
    await t.pumpAndSettle();
    expect(player.played, 1);
    expect(player.position.inMilliseconds, 17345);
    player.position = const Duration(seconds: 35);
    await t.pump(const Duration(seconds: 2));
    expect(db.recent.first.ms, 35000);
    await t.tap(find.byTooltip('最近收听'));
    await t.pumpAndSettle();
    await t.tap(find.text('清空'));
    await t.pumpAndSettle();
    await t.tap(find.text('清空').last);
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 3));
    expect(db.recent, isEmpty);
  });
  testWidgets('快速切换两首时分别保存，返回原音轨继续', (t) async {
    final player = Stub();
    final db = Listening.memory();
    await t.pumpWidget(
      MaterialApp(
        home: Browse(mock([], pair: true), player, const [
          {'id': 33, 'title': 'test'},
        ], listening: db),
      ),
    );
    await t.tap(find.byType(ListTile));
    await t.pumpAndSettle();
    for (final (i, want, next) in [
      (0, 0, 12340),
      (1, 0, 27450),
      (0, 12340, 13340),
      (1, 27450, 30000),
    ]) {
      await t.tap(find.text(trackLabel(i)));
      await t.pumpAndSettle();
      expect(player.position.inMilliseconds, want);
      player.position = Duration(milliseconds: next);
    }
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(db.recent.first.ms, 30000);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  for (final size in [const Size(320, 568), const Size(720, 360)]) {
    testWidgets('离线入口与播放、暂停续传、清理和删除确认 $size', (t) async {
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      final seen = <RequestOptions>[];
      final player = Stub();
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(cacheChannel, (call) async {
        calls.add(call.method);
        if (call.method == 'library') {
          return [
            2048,
            4000,
            [
              ['partial', '[77,2,"k2",true]', 1, 100, 300],
              ['wait', '[77,1,"k1",false]', 2, 100, 300],
              ['ok', '[77,0,"k0",false]', 3, 4000, 4000],
            ],
          ];
        }
        return null;
      });
      await t.pumpWidget(
        MaterialApp(
          home: Browse(mock(seen), player, const [], offlineOnly: true),
        ),
      );
      await t.pumpAndSettle();
      expect(seen, isEmpty);
      await t.tap(find.text('清理临时缓存'));
      await t.pumpAndSettle();
      await t.tap(find.text('清理'));
      await t.pumpAndSettle();
      expect(calls, contains('clean'));
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      for (final name in ['离线播放', '暂停下载', '继续下载']) {
        final f = find.byTooltip(name);
        await t.scrollUntilVisible(
          f,
          name == '离线播放' ? 100 : -100,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }
      expect(player.selected.toString(), 'kgoffline://local/ok');
      expect(seen, isEmpty);
      expect(calls, containsAllInOrder(['hold', 'resume']));
      final trash = find.byTooltip('移除任务和文件').last;
      await t.ensureVisible(trash);
      await t.pumpAndSettle();
      await t.tap(trash);
      await t.pumpAndSettle();
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(calls, isNot(contains('remove')));
      await t.tap(trash);
      await t.pumpAndSettle();
      await t.tap(find.text('移除'));
      await t.pumpAndSettle();
      expect(calls, contains('remove'));
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('片段边界、越界清除、计时到期只暂停不切歌', (t) async {
    final p = OptionsStub()..currentIndex = 2;
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(playbackChannel, (call) async {
      calls.add(call);
      return null;
    });
    Future<void> event(String name, [Object? value]) async {
      await messenger.handlePlatformMessage(
        playbackChannel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(name, value)),
        (_) {},
      );
    }

    int expired = 0;
    final o = PlaybackOptions(p, () => expired++);
    p.position = const Duration(seconds: 2);
    o.markA();
    await o.markB();
    expect(o.hint, isNotNull);
    expect(calls, isEmpty);
    p.position = const Duration(milliseconds: 2500);
    await o.markB();
    expect(calls.single.arguments, {'index': 2, 'a': 2000, 'b': 2500});
    await event('cleared');
    expect(o.b, isNull);
    expect(o.a, isNull);
    await o.sleep(const Duration(minutes: 15));
    expect(calls.last.arguments['ms'], 900000);
    await event('remaining', 45);
    expect(o.seconds, 45);
    await event('expired');
    expect(o.seconds, 0);
    expect(p.playing, isFalse);
    expect(expired, 1);
    expect(p.currentIndex, 2);
    o.dispose();
  });
  for (final size in [const Size(320, 568), const Size(720, 360)]) {
    testWidgets('播放选项调速、定时、片段和清除 $size', (t) async {
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      final p = OptionsStub()..currentIndex = 0;
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(playbackChannel, (call) async {
            calls.add(call);
            return null;
          });
      final o = PlaybackOptions(p, () {});
      await t.pumpWidget(MaterialApp(home: Scaffold(body: OptionsButton(o))));
      Future<void> tap(String s) async {
        final f = find.text(s);
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await t.tap(find.byTooltip('播放选项'));
      await t.pumpAndSettle();
      await tap('1.5×');
      expect(p.speed, 1.5);
      await tap('30 分钟');
      expect(o.seconds, 1800);
      await tap('取消定时');
      expect(calls.last.arguments['ms'], 0);
      await tap('自定义');
      await t.enterText(find.byType(TextFormField), '0');
      await tap('开始');
      expect(find.text('请输入 1 到 720 分钟'), findsOneWidget);
      await t.enterText(find.byType(TextFormField), '7');
      await tap('开始');
      expect(o.seconds, 420);
      await tap('设为 A');
      p.position = const Duration(seconds: 5);
      await tap('设为 B');
      expect(o.b, 5000);
      await tap('清除循环');
      expect(calls.last.method, 'clear');
      expect(o.a, isNull);
      await t.pumpWidget(const SizedBox());
      o.dispose();
      await t.pump();
      expect(calls.last.method, 'reset');
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('末轨自然回到首轨，下一轮不从末轨尾部续播', (t) async {
    final p = StepStub();
    final l = Listening.memory();
    await t.pumpWidget(
      MaterialApp(
        home: Browse(mock([], pair: true), p, const [
          {'id': 33, 'title': 'test'},
        ], listening: l),
      ),
    );
    await t.tap(find.byType(ListTile));
    await t.pumpAndSettle();
    await t.tap(find.text('音轨 01'));
    await t.pumpAndSettle();
    p.position = const Duration(seconds: 119);
    await t.pump(const Duration(seconds: 2));
    expect(l.records.values.single.done, isFalse);
    p.currentIndex = 0;
    p.indices.add(0);
    await t.pump();
    expect(l.records.values.single.done, isTrue);
    p.currentIndex = 1;
    p.indices.add(1);
    await t.pump();
    expect(p.requests, isEmpty);
    await p.indices.close();
  });
  testWidgets('切歌时重复上报旧序号不应触发回跳', (t) async {
    final p = StepStub();
    await t.pumpWidget(
      MaterialApp(
        home: Browse(mock([], pair: true), p, const [
          {'id': 33, 'title': 'test'},
        ]),
      ),
    );
    await t.tap(find.byType(ListTile));
    await t.pumpAndSettle();
    await t.tap(find.text('音轨 00'));
    await t.pumpAndSettle();
    p.indices.add(0);
    p.position = const Duration(seconds: 14);
    await t.widget<Controls>(find.byType(Controls)).step(1);
    await t.pumpAndSettle();
    expect(p.requests, [1]);
    expect(p.currentIndex, 1);
    await p.indices.close();
  });
  test('组合筛选、排除、多标签和排序只编码一次', () async {
    final f = Filters()
      ..terms.addAll({'tag': 'a， b', '-tag': 'c', 'va': 'd', 'circle': 'e'});
    final seen = <RequestOptions>[];
    await mock(seen).works(f.query('音 / 声'), 2, order: 'dl_count', sort: 'asc');
    expect(
      seen.single.uri.pathSegments.last,
      r'音 / 声 $tag:a$ $tag:b$ $-tag:c$ $va:d$ $circle:e$',
    );
    expect(seen.single.queryParameters['sort'], 'asc');
    expect(seen.single.queryParameters['order'], 'dl_count');
  });
  test('浏览记录去重、最近优先且最多两百条', () {
    final s = Shelf.memory();
    for (int i = 0; i < 210; i++) {
      s.visit(i);
    }
    s.visit(20);
    expect(s.groups['历史']!.length, 200);
    expect(s.groups['历史']!.first, 20);
  });
  testWidgets('收藏、历史和播放列表在安全模式仅显示编号', (t) async {
    final s = Shelf.memory();
    s.groups['私密名称'] = [33];
    final p = Stub();
    await t.pumpWidget(
      MaterialApp(
        home: Browse(mock([]), p, const [
          {'id': 33, 'title': '原作'},
        ], shelf: s),
      ),
    );
    expect(find.text('私密名称'), findsNothing);
    await t.tap(find.byTooltip('收藏作品'));
    await t.pumpAndSettle();
    await t.tap(find.text('收藏'));
    await t.pumpAndSettle();
    expect(s.groups['收藏'], [33]);
    await t.tap(find.byType(ListTile));
    await t.pumpAndSettle();
    expect(s.groups['历史'], [33]);
    await t.tap(find.byTooltip('返回'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('取消收藏'));
    await t.pumpAndSettle();
    expect(find.text('暂无作品'), findsOneWidget);
    await t.tap(find.text('列表 1'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byTooltip('播放列表'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('播放列表'));
    await t.pumpAndSettle();
    expect(p.played, 1);
  });
  testWidgets('下一页合并去重，返回详情后保留列表', (t) async {
    final seen = <RequestOptions>[];
    await t.pumpWidget(
      MaterialApp(
        home: Browse(
          mock(seen),
          Stub(),
          List.generate(12, (i) => {'id': i + 1}),
        ),
      ),
    );
    await t.drag(find.byType(ListView), const Offset(0, -750));
    await t.pumpAndSettle();
    expect(seen.where((r) => r.queryParameters['page'] == 2).length, 1);
    expect(find.text('RJ33'), findsOneWidget);
  });
  test('随机推荐使用普通分页，不依赖服务端随机排序', () async {
    final seen = <RequestOptions>[];
    final lib = mock(seen)..availablePages = 100;
    await lib.works('', 1, order: 'random', seed: 31);
    await lib.works('', 2, order: 'random', seed: 31);
    expect(seen.map((r) => r.queryParameters['page']), [32, 33]);
    expect(seen.first.queryParameters['order'], 'release');
  });
  test('片段去重、独立音轨及删除', () async {
    final memory = Listening.memory();
    const clip = (a: 2000, b: 3100);
    await memory.clip('a', clip);
    await memory.clip('a', clip);
    await memory.clip('b', clip);
    expect(memory.clips['a']!.length, 1);
    await memory.clip('a', clip, remove: true);
    expect(memory.clips['b']!.single, clip);
    expect(memory.clips['a'], isEmpty);
    await expectLater(
      memory.clip('a', (a: 1000, b: 1499)),
      throwsArgumentError,
    );
  });
  for (final size in [const Size(320, 568), const Size(720, 360)]) {
    testWidgets('全屏播放器、模式和队列 $size', (t) async {
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      final player = StudioStub();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(playbackChannel, (c) async {
            if (c.method == 'wave') return List.filled(120, 0);
            if (c.method == 'equalizer') {
              return [
                false,
                -1200,
                1200,
                [
                  [100, 0],
                  [200, 0],
                ],
                ['预设'],
              ];
            }
            return null;
          });
      await t.pumpWidget(
        MaterialApp(
          home: Browse(mock([], pair: true), player, const [
            {'id': 33, 'title': '隐藏作品'},
          ]),
        ),
      );
      await t.tap(find.byType(ListTile));
      await t.pumpAndSettle();
      await t.tap(find.text('音轨 00'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('全屏播放器'));
      await t.pump(const Duration(milliseconds: 40));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('正在播放'), findsOneWidget);
      expect(find.text('test.mp3'), findsNothing);
      if (size.width == 320) {
        for (final mode in ['单曲循环', '列表循环', '随机播放', '顺序播放']) {
          final f = find.byTooltip(mode);
          await t.ensureVisible(f);
          await t.pump();
          await t.tap(f);
          await t.pump();
          expect(
            player.loopMode,
            mode == '顺序播放'
                ? LoopMode.off
                : mode == '单曲循环'
                ? LoopMode.one
                : LoopMode.all,
          );
          expect(player.shuffleModeEnabled, mode == '随机播放');
        }
      }
      expect(find.byTooltip('字幕'), findsNothing);
      safeMode.value = false;
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('字幕'));
      await t.pumpAndSettle();
      expect(find.byType(CaptionView), findsOneWidget);
      safeMode.value = true;
      await t.pumpAndSettle();
      expect(find.byType(CaptionView), findsNothing);
      expect(find.text('实时波形 · 最近 6 秒'), findsOneWidget);
      await t.tap(find.byTooltip('播放队列'));
      await t.pumpAndSettle();
      expect(find.byType(ReorderableListView), findsOneWidget);
      await t.tap(find.byTooltip('均衡器'));
      await t.pumpAndSettle();
      expect(find.text('平直'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await player.updates.close();
      expect(t.takeException(), isNull);
    });
  }
  test('排队优先级保持，旧记录兼容与本地文件标识', () {
    final files = orderedFiles([
      ['ok', '[77,0,"ok",false]', 3, 100, 100],
      ['b', '[77,1,"b",false]', 8, 0, 100, -1, 1, ''],
      ['a', '[77,2,"a",false]', 9, 5, 100, -1, 0, ''],
      ['local-key', '[0,3,"key",false,"","","demo.wav"]', 3, 10, 10],
    ]);
    expect(files.take(2).map((f) => f.id), ['a', 'b']);
    expect(files[1].label, '等待 Wi-Fi');
    expect(files[2].local, isTrue);
    expect(files.last.track.captions, isEmpty);
  });
  testWidgets('整部加入且只保存匹配字幕', (t) async {
    final tasks = <Map>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(cacheChannel, (c) async {
          if (c.method == 'add') tasks.add(c.arguments as Map);
          if (c.method == 'library') return [0, 0, [], false, ''];
          return null;
        });
    await t.pumpWidget(
      MaterialApp(
        home: Browse(mock([], pair: true), Stub(), const [
          {'id': 33, 'title': '测试'},
        ]),
      ),
    );
    await t.tap(find.byType(ListTile));
    await t.pumpAndSettle();
    await t.tap(find.text('下载整部作品'));
    await t.pumpAndSettle();
    await t.tap(find.text('全部下载'));
    await t.pumpAndSettle();
    expect(tasks.length, 2);
    expect(tasks.first['subtitle'], '$defaultHost/sub');
    expect(tasks.last['subtitle'], isNull);
    await t.pumpWidget(const SizedBox());
  });
  test('离线字幕只读取本机，译文缺失不访问网络', () async {
    safeMode.value = false;
    addTearDown(() => safeMode.value = true);
    final f = SavedAudio.read([
      'done',
      '[77,0,"k",false,"mp3","lrc"]',
      3,
      10,
      10,
      3,
      0,
      '',
    ]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(cacheChannel, (c) async {
          expect(c.method, 'subtitle');
          expect(c.arguments['id'], 'done');
          return utf8.encode('[00:00]问候');
        });
    final file = matchCaption(f.track)!;
    final lines = await readCaptions(mock([]), file, CancelToken());
    expect(lines.single.text, '问候');
    final tr = Translations(
      Listening.memory(),
      cacheOnly: true,
      request: (_) async => fail('离线模式不应发起翻译'),
    )..select(2);
    expect(await tr.get('问候'), '问候');
    tr.dispose();
  });
  test('预读预算兼顾省流、无元数据、高码率和极限值', () {
    const mb = 1024 * 1024;
    expect(previewSize('a.wav', true, 300 * mb, 100), mb);
    expect(previewSize('a.WAV', false, null, null), 4 * mb);
    expect(previewSize('a.flac', false, 20 * mb, 100), 3 * mb);
    expect(previewSize('a.wav', false, 300 * mb, 100), 6 * mb);
    expect(previewSize('a.mp3', false, 100, 0), mb);
  });
  test('媒体速率按采样间隔计算，不把缓存字节算成网络流量', () {
    final m = MediaMeter();
    m.sample({'network': 400}, Duration.zero, elapsed: 0);
    final label = m.sample(
      {'network': 4096 + 400, 'hits': 567890, 'target': 90, 'preloading': true},
      const Duration(seconds: 15),
      elapsed: 2000,
    );
    expect(label, contains('2 KiB/s'));
    expect(label, contains('目标 90 秒'));
    expect(label, contains('预载下一首'));
    expect(
      m.sample({'network': 0}, const Duration(seconds: -1), elapsed: 1),
      contains('已缓冲 0 秒'),
    );
  });
  testWidgets('播放队列绑定音质标识、预加载中断后可重新请求', (t) async {
    final p = PreviewStub();
    final api = mock([], pair: true);
    final links = <String, String>{};
    final attempts = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(cacheChannel, (c) async {
          if (c.method == 'link') {
            links.addAll(Map<String, String>.from(c.arguments['ids']));
          }
          if (c.method == 'preview') {
            attempts.add(c.arguments['url']);
            return false;
          }
          if (c.method == 'status') return {'network': 0};
          return null;
        });
    await t.pumpWidget(
      MaterialApp(
        home: Browse(api, p, const [
          {'id': 33, 'title': '测试'},
        ]),
      ),
    );
    await t.tap(find.byType(ListTile));
    await t.pumpAndSettle();
    await t.tap(find.text('音轨 00'));
    await t.pumpAndSettle();
    for (int n = 0; n < 3; n++) {
      await t.pump(const Duration(seconds: 1));
      await t.pump();
    }
    expect(links.length, 2);
    expect(links['$defaultHost/test'], endsWith('-0'));
    expect(attempts.length, greaterThanOrEqualTo(2));
    expect(attempts.toSet(), {'$defaultHost/b'});
    await t.pumpWidget(const SizedBox());
    await p.updates.close();
  });
  testWidgets('登录表单验证', (t) async {
    await t.pumpWidget(MaterialApp(home: Login(Stub())));
    await t.tap(find.text('登录'));
    await t.pump();
    expect(find.text('请输入用户名和密码'), findsOneWidget);
  });
  for (final size in [const Size(320, 568), const Size(720, 360)]) {
    testWidgets('浏览、打开音轨及返回 $size', (t) async {
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      final lib = mock([]);
      final player = Stub();
      await t.pumpWidget(
        MaterialApp(
          home: Browse(lib, player, [
            {'id': 33, 'title': '长标题' * 25},
          ]),
        ),
      );
      await t.tap(find.byType(ListTile));
      await t.pumpAndSettle();
      expect(find.text('test.mp3'), findsNothing);
      expect(find.text('音轨 00'), findsOneWidget);
      await t.tap(find.text('音轨 00'));
      await t.pumpAndSettle();
      expect(player.played, 1);
      expect(player.selected, Uri.parse('$defaultHost/test'));
      await t.tap(find.byTooltip('返回'));
      await t.pumpAndSettle();
      expect(find.byType(SearchBar), findsNothing);
      expect(find.textContaining('长标题'), findsNothing);
      await t.tap(find.byTooltip('刷新'));
      await t.pumpAndSettle();
      expect(player.played, 1);
      expect(t.takeException(), isNull);
    });
  }
}

class PreviewStub extends StudioStub {
  @override
  bool get playing => true;
  @override
  int? get nextIndex => 1;
}
