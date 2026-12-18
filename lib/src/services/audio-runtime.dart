import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

const audioRuntimeUrl =
    'https://github.com/mpv-player/mpv/releases/download/v0.42.0/libmpv-v0.42.0-x86_64-w64-mingw32-lgpl.zip';
const _size = 56277779;
const _zipHash =
    '8e5f77430efc53ef175804ba6618527e3af0448a0dcabf04d3cc72659d1a6fce';
const _dllHash =
    '94fb87247732c59915cd59808bc582e843a71c22214b7b6c1e5563aa8149cef4';
const _name = 'libmpv-2.dll';
final audioRuntimeFile = File(
  p.join(File(Platform.resolvedExecutable).parent.path, _name),
);

void _verify(File file, String expected) {
  if (sha256.convert(file.readAsBytesSync()).toString() != expected) {
    throw const FormatException('音频组件校验失败');
  }
}

// 仅从已验证的归档读取固定条目，不使用归档提供的路径写文件。
Future<void> installAudioRuntime(File archive, File destination) async {
  final temp = await destination.parent.createTemp('mpv-');
  try {
    final dll = File(p.join(temp.path, _name));
    await Isolate.run(() {
      _verify(archive, _zipHash);
      final entry = ZipDecoder()
          .decodeBytes(archive.readAsBytesSync())
          .findFile(_name)!;
      dll.writeAsBytesSync(entry.content as List<int>, flush: true);
      _verify(dll, _dllHash);
    });
    if (!await destination.exists()) await dll.rename(destination.path);
  } finally {
    await temp.delete(recursive: true);
  }
}

Future<void> downloadAudioRuntime(
  File destination,
  void Function(double) progress,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  final temp = await destination.parent.createTemp('download-');
  try {
    final file = File(p.join(temp.path, 'mpv.zip'));
    final request = await client.getUrl(Uri.parse(audioRuntimeUrl));
    final response = await request.close().timeout(const Duration(seconds: 45));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ' + response.statusCode.toString());
    }
    var count = 0;
    await response
        .timeout(const Duration(seconds: 45))
        .map((chunk) {
          count += chunk.length;
          if (count > _size) throw const FormatException('下载大小异常');
          progress(count / _size);
          return chunk;
        })
        .pipe(file.openWrite());
    await installAudioRuntime(file, destination);
  } finally {
    client.close(force: true);
    await temp.delete(recursive: true);
  }
}

bool _compatible() {
  if (!audioRuntimeFile.existsSync()) return false;
  try {
    final dll = DynamicLibrary.open(audioRuntimeFile.path);
    final version = dll.lookupFunction<Uint32 Function(), int Function()>(
      'mpv_client_api_version',
    );
    return version() >> 16 == 2;
  } on ArgumentError {
    return false;
  }
}

Future<String> prepareAudioRuntime() async {
  if (!_compatible()) {
    final ready = Completer<void>();
    runApp(MaterialApp(debugShowCheckedModeBanner: false, home: _Setup(ready)));
    await ready.future;
  }
  return audioRuntimeFile.path;
}

class _Setup extends StatefulWidget {
  const _Setup(this.ready);
  final Completer<void> ready;
  @override
  State<_Setup> createState() => _SetupState();
}

class _SetupState extends State<_Setup> {
  double? progress;
  String? error;

  Future<void> _check(bool download) async {
    setState(() {
      error = null;
      progress = 0;
    });
    try {
      if (download && !audioRuntimeFile.existsSync()) {
        await downloadAudioRuntime(audioRuntimeFile, (value) {
          if (mounted) setState(() => progress = value);
        });
      }
      if (_compatible()) {
        widget.ready.complete();
        return;
      }
      error = audioRuntimeFile.existsSync()
          ? '组件不兼容。请关闭客户端，替换为可信的 x64 版本后重启。'
          : '未找到组件，请检查放置位置。';
    } on FormatException {
      error = '校验失败，已拒绝安装。请重试或手动安装。';
    } on FileSystemException {
      error = '无法写入，请将整个客户端解压到可写目录。';
    } on TimeoutException {
      error = '连接超时，请重试或离线安装。';
    } on IOException {
      error = '无法从 GitHub 获取组件，请检查网络或手动安装。';
    }
    if (mounted) setState(() => progress = null);
  }

  @override
  Widget build(BuildContext context) {
    final exists = audioRuntimeFile.existsSync();
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 510),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'KiloGuard · 音频组件',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 16),
                Text(
                  exists
                      ? '现有 libmpv 无法加载。请关闭客户端，检查组件的版本和依赖。'
                      : '播放需要独立安装 libmpv。选择下载安装后，将从 GitHub 上的 mpv-player/mpv 获取官方 0.42.0 LGPL 版（约 54 MiB），校验后保存到程序目录。',
                ),
                const SizedBox(height: 12),
                const Text(
                  '离线安装时，请将可信的 Windows x64 版 libmpv-2.dll 放在 KiloGuard.exe 旁，再点击重新检测。',
                ),
                const SizedBox(height: 12),
                const SelectableText(audioRuntimeUrl),
                const SizedBox(height: 20),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (progress != null) ...[
                  LinearProgressIndicator(
                    value: progress == 1 ? null : progress,
                  ),
                  Text(
                    progress == 1
                        ? '正在校验并安装…'
                        : '正在下载 ' + (progress! * 100).floor().toString() + '%',
                  ),
                ] else
                  Wrap(
                    spacing: 12,
                    children: [
                      if (!exists)
                        FilledButton(
                          onPressed: () => _check(true),
                          child: const Text('下载安装'),
                        ),
                      OutlinedButton(
                        onPressed: () => _check(false),
                        child: const Text('重新检测'),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
