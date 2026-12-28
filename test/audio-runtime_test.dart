// ignore_for_file: file_names

import 'dart:io';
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
      expect(await response.stream.expand((b) => b).toList(),
          fullResponse ? replacement : replacement.sublist(44));
      expect(ranges, fullResponse ? ['bytes=100-'] : ['bytes=100-', 'bytes=44-']);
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
  final zip = Platform.environment['KILOGUARD_MPV_ZIP'];
  if (zip != null) {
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
      final player = Player();
      try {
        await player.setVolume(0);
        final done = player.stream.completed.firstWhere((value) => value);
        await player.open(Media(file.uri.toString()));
        await done.timeout(const Duration(seconds: 10));
      } finally {
        await player.dispose();
      }
    });
  }
}
