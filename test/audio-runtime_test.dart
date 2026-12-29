// ignore_for_file: file_names

import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:kiloguard/src/services/listening-backup.dart';
import 'package:kiloguard/src/widgets/listening-progress.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:kiloguard/src/services/audio_player_service.dart';
import 'package:kiloguard/src/services/cache_service.dart';
import 'dart:isolate';
import 'package:flutter/material.dart' hide Clip;
import 'package:kiloguard/src/services/audio-tools.dart';
import 'package:kiloguard/src/services/storage_service.dart';
import 'package:kiloguard/src/widgets/audio-panel.dart';
import 'package:kiloguard/src/utils/interface-style.dart';
import 'package:kiloguard/src/utils/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'dart:async';
import 'package:kiloguard/src/services/audio_stream_session.dart';
import 'package:kiloguard/src/services/audio_track_queue_builder.dart';
import 'package:kiloguard/src/models/audio_track.dart';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiloguard/src/services/audio-runtime.dart';
import 'package:media_kit/media_kit.dart' hide AudioTrack;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previousOverrides = HttpOverrides.current;
  setUpAll(() => HttpOverrides.global = null);
  tearDownAll(() => HttpOverrides.global = previousOverrides);
  test('跳过 WAV 文件头时复用已验证的前缀并写完整个缓存', () async {
    final root = await Directory.systemTemp.createTemp('range-');
    final part = File('${root.path}/sample.part');
    final bytes = List.generate(256, (i) => i);
    await part.writeAsBytes(bytes.take(100).toList());
    await AudioStreamSession.marker(part).writeAsString('256\n"v1"');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requests = <String?>[];
    server.listen((req) async {
      requests.add(req.headers.value('range'));
      requests.add(req.headers.value('if-range'));
      final r = req.response;
      r.statusCode = 206;
      r.headers.set('etag', '"v1"');
      r.headers.set('content-range', 'bytes 100-255/256');
      r.contentLength = 156;
      r.add(bytes.sublist(100));
      await r.close();
    });
    final session = AudioStreamSession(
      Uri.parse('http://127.0.0.1:${server.port}/audio'),
      () async => part,
      (n) async => expect(n, 256),
      (e) => fail('$e'),
    );
    addTearDown(() async {
      await session.close();
      await server.close(force: true);
      await root.delete(recursive: true);
    });
    final response = await session.open(44, null, {});
    expect(response.length, 212);
    expect(await response.stream.expand((b) => b).toList(), bytes.sublist(44));
    expect(requests, ['bytes=100-', '"v1"']);
    expect(await part.readAsBytes(), bytes);
    expect(session.completed, isTrue);
  });
  test('单曲追加后保留目录编号并支持会话恢复', () async {
    final file = {'title': 'a.wav', 'hash': 'a'};
    final result = await const AudioTrackQueueBuilder().build(
      audioFiles: [file],
      selectedFile: file,
      firstFileIndex: 1,
      resolveUrl: (_) async => 'http://localhost/a.wav',
      workId: 1,
      albumTitle: 'test',
      unknownTitle: 'unknown',
    );
    expect(
      AudioTrack.fromJson(result.tracks.single.copyWith().toJson()).maskedLabel,
      '文件 1',
    );
  });
  test('慢速旧请求仍在写入时，正文重开先交接写锁再续接', () async {
    final root = await Directory.systemTemp.createTemp('handoff-');
    final part = File('${root.path}/sample.part');
    final bytes = List.generate(524288, (i) => i % 256);
    await part.writeAsBytes(bytes.sublist(0, 131072));
    await AudioStreamSession.marker(part).writeAsString('524288\n"v1"');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final ranges = <String>[];
    server.listen((req) async {
      final range = req.headers.value('range')!;
      ranges.add(range);
      final first = int.parse(range.substring(6).split('-').first);
      final response = req.response;
      response.statusCode = 206;
      response.headers.set('etag', '"v1"');
      response.headers.set('content-range', 'bytes $first-524287/524288');
      response.contentLength = bytes.length - first;
      if (ranges.length == 1) {
        response.add(bytes.sublist(first, first + 65536));
        await response.flush();
        await Future<void>.delayed(const Duration(seconds: 2));
        response.add(bytes.sublist(first + 65536));
      } else {
        response.add(bytes.sublist(first));
      }
      await response.close();
    });
    final session = AudioStreamSession(
      Uri.parse('http://127.0.0.1:${server.port}/audio'),
      () async => part,
      (_) async {},
      (error) => fail('$error'),
    );
    addTearDown(() async {
      await session.close();
      await server.close(force: true);
      await root.delete(recursive: true);
    });
    final first = await session.open(null, null, {});
    final received = Completer<void>();
    var count = 0;
    final subscription = first.stream.listen((chunk) {
      count += chunk.length;
      // 等待已缓存前缀与服务器的首段全部到达，TCP 可能拆分同一次写入。
      if (count >= 131072 + 65536 && !received.isCompleted) received.complete();
    });
    await received.future.timeout(const Duration(seconds: 5));
    final next = await session.open(44, null, {});
    expect(await next.stream.expand((b) => b).toList(), bytes.sublist(44));
    await subscription.cancel();
    expect(ranges, ['bytes=131072-', 'bytes=196608-']);
    expect(await part.readAsBytes(), bytes);
    expect(session.completed, isTrue);
  });
  for (final fullResponse in [false, true]) {
    test('资源版本变化时不混用旧前缀，完整响应=$fullResponse', () async {
      final root = await Directory.systemTemp.createTemp('version-');
      final part = File('${root.path}/sample.part');
      final original = List<int>.filled(100, 1);
      final replacement = List<int>.filled(256, 2);
      await part.writeAsBytes(original);
      await AudioStreamSession.marker(part).writeAsString('256\n"v1"');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final ranges = <String?>[];
      server.listen((req) async {
        final range = req.headers.value('range');
        ranges.add(range);
        final start = int.parse(range!.substring(6).split('-').first);
        final response = req.response;
        response.statusCode = fullResponse ? 200 : 206;
        response.headers.set('etag', '"v2"');
        if (!fullResponse) {
          response.headers.set('content-range', 'bytes $start-255/256');
        }
        final data = fullResponse ? replacement : replacement.sublist(start);
        response.contentLength = data.length;
        response.add(data);
        await response.close();
      });
      final session = AudioStreamSession(
        Uri.parse('http://127.0.0.1:${server.port}/audio'),
        () async => part,
        (_) async {},
        (error) => fail('$error'),
      );
      addTearDown(() async {
        await session.close();
        await server.close(force: true);
        await root.delete(recursive: true);
      });
      final response = await session.open(44, null, {});
      expect(
        await response.stream.expand((b) => b).toList(),
        fullResponse ? replacement : replacement.sublist(44),
      );
      expect(
        ranges,
        fullResponse ? ['bytes=100-'] : ['bytes=100-', 'bytes=44-'],
      );
      expect(await part.readAsBytes(), fullResponse ? replacement : original);
      expect(session.completed, fullResponse);
    });
  }
  test('损坏的音频组件不能安装或覆盖已有文件', () async {
    final temp = await Directory.systemTemp.createTemp('runtime-test-');
    addTearDown(() => temp.delete(recursive: true));
    final source = await File('${temp.path}/invalid.zip').writeAsString('bad');
    final target = await File(
      '${temp.path}/libmpv-2.dll',
    ).writeAsString('existing');
    await expectLater(
      installAudioRuntime(source, target),
      throwsFormatException,
    );
    expect(await target.readAsString(), 'existing');
    expect(temp.listSync().length, 2);
  });

  // 仅显式提供本地安装包时进行真实解码测试，测试不会请求网络。
  test('收藏按音轨隔离，去重、排序和删除', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    final s = await Clips.open(db);
    const a = (start: 100, end: 2200);
    const b = (start: 0, end: 100);
    await s.save('a', a);
    await s.save('a', b);
    await s.save('a', a);
    await s.save('b', a);
    expect(await (await Clips.open(db)).list('a'), [b, a]);
    await s.remove('a', a);
    expect(await s.list('a'), [b]);
    expect(await s.list('b'), [a]);
    await expectLater(s.save('a', (start: 10, end: 5)), throwsArgumentError);
  });
  test('均衡器恢复与原声旁路', () {
    expect(AudioTools.filter(AudioTools.decode(null)), isEmpty);
    expect(AudioTools.filter(AudioTools.decode('0,0,99,0,0,0,0')), isEmpty);
    expect(
      AudioTools.filter(AudioTools.presets['低频增强']!),
      contains('volume=-5dB'),
    );
  });
  testWidgets('各主题明暗模式下波形可跳转，均衡器可滚动', (t) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    for (final style in InterfaceStyle.values) {
      for (final dark in [true, false]) {
        await t.binding.setSurfaceSize(
          dark ? const Size(360, 510) : const Size(900, 650),
        );
        int value = 0;
        await t.pumpWidget(
          MaterialApp(
            theme: style.apply(
              dark ? AppTheme.darkTheme(null) : AppTheme.lightTheme(null),
            ),
            home: Scaffold(
              body: Column(
                children: [
                  WaveSeek(
                    peaks: const [.1, 1, .2, .6],
                    total: 10000,
                    position: 0,
                    start: 100,
                    end: 4000,
                    onDrag: (_) {},
                    onSeek: (n) => value = n,
                  ),
                  const Expanded(child: EqualizerPanel()),
                ],
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.byType(WaveSeek));
        await t.pumpAndSettle();
        expect(value, closeTo(5000, 50));
        await t.drag(find.byType(ListView), const Offset(0, -300));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
    }
  });
  group('收听记录与本机备份', () {
    late Directory temp;
    const track = AudioTrack(
      id: 'abc',
      title: '不可导出标题',
      url: 'https://example.test/private?token=secret',
      hash: 'abc',
      workId: 1,
      duration: Duration(minutes: 2),
    );
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('backup-');
      SharedPreferences.setMockInitialValues({
        'flutter.auth_token': 'secret',
        'flutter.llm_settings_api_key': 'secret',
        'flutter.shield_muted': true,
        'flutter.theme_mode': 2,
        'flutter.smooth_audio': true,
        'flutter.audio_format_preference': <String>['wav', 'flac'],
      });
      Hive.init(temp.path);
      await StorageService.init();
    });
    tearDown(() async {
      await Hive.close();
      await temp.delete(recursive: true);
    });
    testWidgets('七套主题下窄列表响应状态变化，不显示标题', (t) async {
      final key = AudioPlayerService.positionKeyFor(track);
      for (final style in InterfaceStyle.values) {
        for (final dark in [false, true]) {
          await t.pumpWidget(
            MaterialApp(
              theme: style.apply(
                dark ? AppTheme.darkTheme(null) : AppTheme.lightTheme(null),
              ),
              home: Scaffold(
                body: SizedBox(
                  width: 120,
                  child: ListeningProgress.file({
                    'hash': 'abc',
                    'duration': 120,
                    'title': track.title,
                  }, 1),
                ),
              ),
            ),
          );
          expect(find.text('未收听'), findsOneWidget);
          await t.runAsync(() => StorageService.setSetting(key, 30000));
          await t.pump();
          expect(find.text('收听中'), findsOneWidget);
          expect(
            t
                .widget<LinearProgressIndicator>(
                  find.byType(LinearProgressIndicator),
                )
                .value,
            0.25,
          );
          await t.runAsync(() => StorageService.setSetting(key, -1));
          await t.pump();
          expect(find.text('已听完'), findsOneWidget);
          expect(find.text(track.title), findsNothing);
          expect(t.takeException(), isNull);
          await t.runAsync(() => StorageService.removeSetting(key));
          await t.pump();
        }
      }
      await t.pumpWidget(const SizedBox());
    });
    test('往返恢复设置、进度与片段，保留当前进度，重复导入去重且不导出凭据', () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(db.close);
      final store = await Clips.open(db);
      final id = trackKey(track);
      final key = AudioPlayerService.positionKeyFor(track);
      await StorageService.setSetting(key, 30000);
      await store.save(id, (start: 40, end: 900));
      final text = (await ListeningBackup.capture(store)).encode();
      for (final word in [
        'secret',
        'auth_token',
        'shield_muted',
        track.title,
        track.url,
      ]) {
        expect(text, isNot(contains(word)));
      }
      final backup = ListeningBackup.parse(text);
      await db.delete('audio_clips');
      await StorageService.setSetting(key, 800);
      await StorageService.setBool('smooth_audio', false);
      await backup.restore(store, protect: key);
      expect(StorageService.getSetting<int>(key), 800);
      await backup.restore(store);
      expect(StorageService.getSetting<int>(key), 30000);
      expect(StorageService.getBool('smooth_audio'), true);
      expect(StorageService.getString('auth_token'), 'secret');
      expect((await store.list(id)).length, 1);
      expect(
        () => ListeningBackup.parse(text.replaceFirst('30000', '30001')),
        throwsFormatException,
      );
      for (final entry in {
        'auth_token': 'other',
        'theme_mode': 99,
        'smooth_audio': 45,
      }.entries) {
        final raw = jsonDecode(text);
        raw['data']['options'][entry.key] = entry.value;
        raw['sha256'] = sha256
            .convert(utf8.encode(jsonEncode(raw['data'])))
            .toString();
        expect(
          () => ListeningBackup.parse(jsonEncode(raw)),
          throwsFormatException,
        );
      }
    });
  });
  final zip = Platform.environment['KILOGUARD_MPV_ZIP'];
  if (zip != null) {
    test('按曲续听：切换、替换队列、重开存储、指定进度与账号隔离', () async {
      final temp = await Directory('build').createTemp('resume-test-');
      final dll = File('${temp.absolute.path}/libmpv-2.dll');
      await installAudioRuntime(File(zip), dll);
      JustAudioMediaKit.pitch = false;
      JustAudioMediaKit.ensureInitialized(libmpv: dll.path);
      SharedPreferences.setMockInitialValues({});
      Hive.init(temp.path);
      await StorageService.init();
      await StorageService.setString('server_host', 'https://example.test');
      await StorageService.setMap('current_user', {'name': 'first'});
      await CacheService.initialize(base: temp.absolute);
      final audio = AudioPlayerService.instance;
      addTearDown(() async {
        await audio.dispose();
        await CacheService.close();
        await Hive.close();
      });
      final data = ByteData(16000 * 60 + 44);
      data.buffer.asUint8List().setAll(0, 'RIFF    WAVEfmt '.codeUnits);
      data.buffer.asUint8List().setAll(36, 'data'.codeUnits);
      for (final entry in {
        4: data.lengthInBytes - 8,
        16: 16,
        24: 8000,
        28: 16000,
        40: data.lengthInBytes - 44,
      }.entries) {
        data.setUint32(entry.key, entry.value, Endian.little);
      }
      for (final entry in {20: 1, 22: 1, 32: 2, 34: 16}.entries) {
        data.setUint16(entry.key, entry.value, Endian.little);
      }
      final tracks = <AudioTrack>[];
      for (final id in ['a', 'b']) {
        final file = await File(
          '${temp.absolute.path}/$id.wav',
        ).writeAsBytes(data.buffer.asUint8List());
        tracks.add(
          AudioTrack(id: id, title: '同名', url: file.uri.toString(), workId: 1),
        );
      }
      await audio.setVolume(0);
      await audio.updateQueue(tracks);
      await audio.seek(const Duration(seconds: 17));
      await audio.skipToIndex(1);
      await audio.pause();
      expect(audio.position.inMilliseconds, lessThan(1000));
      await audio.seek(const Duration(seconds: 31));
      await audio.play();
      await audio.skipToPrevious();
      await audio.pause();
      expect(audio.position.inMilliseconds, closeTo(17000, 700));
      await audio.clearQueue();
      await Hive.close();
      await StorageService.init();
      await audio.updateQueue([tracks.last]);
      expect(audio.position.inMilliseconds, closeTo(31000, 700));
      await StorageService.setMap('current_user', {'name': 'second'});
      await audio.updateQueue([tracks.first]);
      expect(audio.position.inMilliseconds, lessThan(1000));
      await StorageService.setMap('current_user', {'name': 'first'});
      await audio.updateQueue([tracks.first], resumeAt: Duration.zero);
      expect(audio.position.inMilliseconds, lessThan(1000));
      await audio.updateQueue([
        tracks.last,
      ], resumeAt: const Duration(seconds: 59));
      expect(audio.position.inMilliseconds, closeTo(59000, 700));
      final done = audio.playerStateStream.firstWhere(
        (state) => state.processingState == ProcessingState.completed,
      );
      await audio.play();
      await done.timeout(const Duration(seconds: 8));
      await audio.updateQueue([tracks.first]);
      expect(
        StorageService.getSetting<int>(
          AudioPlayerService.positionKeyFor(tracks.last),
        ),
        -1,
      );
      await audio.updateQueue([tracks.last]);
      expect(audio.position.inMilliseconds, lessThan(1000));
      expect(await audio.changeQuality(true), false);
      const remote = AudioTrack(
        id: 'primary',
        title: '双音质',
        url: 'https://raw.kiko-play-niptan.one/a.wav',
        streamLowQualityUrl: 'https://fast.kiko-play-niptan.one/a.m4a',
        hash: 'primary',
        workId: 1,
        duration: Duration(minutes: 1),
      );
      for (final hash in [remote.hash!, remote.smoothHash]) {
        final part = await CacheService.prepareAudioCacheTempFile(hash);
        await part.writeAsBytes(data.buffer.asUint8List());
        expect(
          await CacheService.finalizeAudioCacheFile(
            hash,
            expectedSize: data.lengthInBytes,
          ),
          true,
        );
      }
      await audio.updateQueue([remote], resumeAt: const Duration(seconds: 13));
      expect(await audio.changeQuality(true), true);
      expect(audio.smoothPlaying, true);
      expect(audio.playing, false);
      expect(audio.position.inMilliseconds, closeTo(13000, 700));
      await audio.play();
      expect(await audio.changeQuality(false), true);
      expect(audio.smoothPlaying, false);
      expect(audio.playing, true);
      await audio.pause();
      expect(audio.position.inMilliseconds, closeTo(13000, 900));
    });

    test('安装官方组件并静音解码一秒 WAV', () async {
      final temp = await Directory('build').createTemp('audio-test-');
      final dll = File('${temp.absolute.path}/libmpv-2.dll');
      await installAudioRuntime(File(zip), dll);
      MediaKit.ensureInitialized(libmpv: dll.path);
      final data = ByteData(16044);
      data.buffer.asUint8List().setAll(0, 'RIFF    WAVEfmt '.codeUnits);
      data.buffer.asUint8List().setAll(36, 'data'.codeUnits);
      for (final entry in {
        4: 16036,
        16: 16,
        24: 8000,
        28: 16000,
        40: 16000,
      }.entries) {
        data.setUint32(entry.key, entry.value, Endian.little);
      }
      for (final entry in {20: 1, 22: 1, 32: 2, 34: 16}.entries) {
        data.setUint16(entry.key, entry.value, Endian.little);
      }
      final file = await File(
        '${temp.absolute.path}/silence.wav',
      ).writeAsBytes(data.buffer.asUint8List());
      // 先启动真实播放实例，确保波形分析不依赖进程内的首个 mpv。
      final player = Player(
        configuration: const PlayerConfiguration(pitch: false),
      );
      final handle = await player.handle;
      final native = player.platform as NativePlayer;
      expect(await native.getProperty('cache-on-disk'), 'no');
      expect(await native.getProperty('cache'), 'yes');
      final filePath = file.path;
      final libPath = dll.path;
      for (int round = 0; round < 16; round++) {
        final peaks = await Isolate.run(
          () => Waveform.extract(libPath, filePath, 1000),
        );
        expect(peaks.length, 50);
        expect(peaks.every((v) => v < 0.01), isTrue);
      }
      // 在实际解码器中验证长音频的静音段和有声段不会错位。
      const seconds = 1200;
      final longFile = File('${temp.absolute.path}/长音频.audio');
      data.setUint32(4, 16000 * seconds + 36, Endian.little);
      data.setUint32(40, 16000 * seconds, Endian.little);
      final output = longFile.openWrite()..add(data.buffer.asUint8List(0, 44));
      final tone = Uint8List(16000);
      for (int i = 0; i < tone.length; i += 4) {
        tone[i + 1] = 64;
        tone[i + 3] = 192;
      }
      final quiet = Uint8List(16000);
      for (int i = 0; i < seconds; i++) {
        output.add(i < seconds ~/ 2 ? quiet : tone);
      }
      await output.close();
      final longPath = longFile.path;
      final levels = await Isolate.run(
        () => Waveform.extract(libPath, longPath, seconds * 1000),
      );
      expect(levels.length, 1600);
      expect(levels.take(795).every((v) => v < 0.01), isTrue);
      expect(levels.skip(805).every((v) => v > 0.4), isTrue);
      await longFile.delete();
      SharedPreferences.setMockInitialValues({});
      Hive.init(temp.path);
      await StorageService.init();
      addTearDown(Hive.close);
      AudioTools.attach(handle, libraryPath: libPath);
      try {
        await player.setVolume(0);
        await player.open(Media(file.uri.toString()), play: false);
        for (final preset in AudioTools.presets.values) {
          expect(await AudioTools.equalize(preset), isTrue);
        }
        final native = player.platform as NativePlayer;
        await player.setRate(1.25);
        expect(await native.getProperty('af'), contains('equalizer'));
        expect(
          double.parse(await native.getProperty('speed')),
          closeTo(1.25, 0.01),
        );
        await player.setRate(1);
        expect(await AudioTools.equalize(AudioTools.presets['原声']!), isTrue);
        expect(await native.getProperty('af'), isNot(contains('equalizer')));
        expect(AudioTools.setLoop((start: 150, end: 550)), isTrue);
        await player.seek(const Duration(milliseconds: 150));
        // 直接观察两次从 B 回到 A，避免固定时刻恰逢音频设备初始化或跳转。
        expect(
          double.parse(await native.getProperty('ab-loop-a')),
          closeTo(.15, .001),
        );
        expect(
          double.parse(await native.getProperty('ab-loop-b')),
          closeTo(.55, .001),
        );
        // 短片段回跳时，设备的输出缓冲会令时间戳短暂回到零。
        // 每轮必须先观察到正向播放，再统计一次回跳。
        var high = 0;
        var repeats = 0;
        final looped = Completer<void>();
        final sub = player.stream.position.listen((p) {
          final ms = p.inMilliseconds;
          if (ms > high) high = ms;
          if (high >= 175 && ms < 300 && high - ms > 100) {
            high = 0;
            repeats++;
            if (repeats == 2) looped.complete();
          }
        });
        try {
          await player.play();
          await looped.future.timeout(const Duration(seconds: 8));
          expect(player.state.completed, isFalse);
        } finally {
          await sub.cancel();
        }
        expect(AudioTools.setLoop(null), isTrue);
        final done = player.stream.completed.firstWhere((value) => value);
        await done.timeout(const Duration(seconds: 10));
      } finally {
        AudioTools.detach(handle);
        await player.dispose();
      }
    });
  }
}
