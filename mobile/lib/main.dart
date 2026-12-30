import 'dart:async';
import 'dart:math' show Random;
import 'catalog.dart';
import 'appearance.dart';
import 'dart:convert';
import 'package:flutter/services.dart'
    show PlatformException, MethodChannel, OptionalMethodChannel, rootBundle;
import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'downloads.dart';
import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'library.dart';
import 'listening.dart' hide Clip;
import 'package:sqflite/sqflite.dart' show DatabaseException;
import 'cache.dart';
import 'protection.dart';
import 'privacy.dart';
import 'backup.dart' show BackupTile;
import 'playback.dart';
import 'cues.dart';
import 'package:translator/translator.dart';
part 'studio.dart';
part 'captions.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    for (final file in ['native', 'gpl-3', 'apache-2', 'mpl-2']) {
      yield LicenseEntryWithLineBreaks([
        'KiloGuard Android',
      ], await rootBundle.loadString('assets/legal/$file.txt'));
    }
  });
  await JustAudioBackground.init(
    androidNotificationChannelId: 'io.github.sumusangan.kiloguard.playback',
    androidNotificationChannelName: '音乐播放',
    // 避免锁屏暂停后系统禁止重新启动前台播放服务。
    androidStopForegroundOnPause: false,
  );
  final player = AudioPlayer();
  await (await AudioSession.instance).configure(
    const AudioSessionConfiguration.music(),
  );
  await initProtection(player);
  await privacy.init(player);
  await cacheChannel.invokeMethod<void>('start');

  await appearance.open();
  runApp(PersonalApp(Login(player), messenger: messages));
}

String message(Object e) {
  if (e is FormatException) return e.message;
  if (e is DioException) {
    final code = e.response?.statusCode;
    if (code == 401 || code == 403) return '访问被拒绝，请检查账号或重新登录';
    if (code != null) return '服务器返回 $code，请稍后重试';
  }
  return '连接失败，请检查网络和服务地址';
}

class Login extends StatefulWidget {
  final AudioPlayer player;
  const Login(this.player, {super.key});
  @override
  State<Login> createState() => _LoginState();
}

class _LoginState extends State<Login> {
  final server = TextEditingController(text: defaultHost),
      user = TextEditingController(),
      password = TextEditingController();
  bool busy = false;
  String? error;
  @override
  void dispose() {
    server.dispose();
    user.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> local() async {
    setState(() => busy = true);
    final lib = Library(defaultHost);
    try {
      final memory = await Listening.open('local', null);
      if (mounted) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => Browse(
              lib,
              widget.player,
              const [],
              listening: memory,
              offlineOnly: true,
            ),
          ),
        );
      }
    } on DatabaseException {
      if (mounted) setState(() => error = '无法打开本机记录');
    } finally {
      lib.http.close();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> enter(bool guest) async {
    if (!guest && (user.text.trim().isEmpty || password.text.isEmpty)) {
      setState(() => error = '请输入用户名和密码');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    Library? lib;
    try {
      lib = Library(server.text);
      final account = guest ? null : user.text.trim();
      if (account != null) {
        final secret = password.text;
        password.clear();
        await lib.login(account, secret);
      }
      final works = await lib.works('', 1);
      if (!mounted) {
        lib.http.close();
        return;
      }
      if (guest) password.clear();
      final active = lib;
      Listening history;
      Shelf? shelf;
      try {
        history = await Listening.open(lib.http.options.baseUrl, account);
        shelf = await Shelf.open(lib.http.options.baseUrl, account);
      } on DatabaseException {
        history = Listening.memory();
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('无法打开记录，进度仅在本次浏览中保留')));
        }
      }
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => Browse(
            active,
            widget.player,
            works,
            listening: history,
            shelf: shelf,
          ),
        ),
      );
    } on DioException catch (e) {
      error = message(e);
    } on FormatException catch (e) {
      error = message(e);
    } finally {
      lib?.http.close(force: true);
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(26),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Align(
                  alignment: Alignment.centerRight,
                  child: PersonalButton(),
                ),
                Icon(
                  Icons.headphones_rounded,
                  size: 56,
                  color: Theme.of(context).colorScheme.primary,
                ),
                Text(
                  'KiloGuard',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineLarge,
                ),
                SafetyButton(widget.player),
                for (final (ctrl, label) in [
                  (server, '服务地址'),
                  (user, '用户名'),
                  (password, '密码'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: TextField(
                      controller: ctrl,
                      enabled: !busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      obscureText: ctrl == password,
                      decoration: InputDecoration(
                        labelText: label,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (busy) const LinearProgressIndicator(),
                FilledButton(
                  onPressed: busy ? null : () => enter(false),
                  child: const Text('登录'),
                ),
                TextButton(
                  onPressed: busy ? null : () => enter(true),
                  child: const Text('游客浏览'),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : local,
                  icon: const Icon(Icons.offline_pin_outlined),
                  label: const Text('本机下载与离线播放'),
                ),
                const Text('仅在本次会话中保留登录状态', textAlign: TextAlign.center),
                Wrap(
                  alignment: WrapAlignment.center,
                  children: [
                    TextButton(
                      onPressed: () async {
                        final text = await rootBundle.loadString(
                          'assets/legal/privacy.txt',
                        );
                        if (!context.mounted) return;
                        await Navigator.push<void>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => Scaffold(
                              appBar: AppBar(title: const Text('隐私说明')),
                              body: SafeArea(
                                child: ListView(
                                  padding: const EdgeInsets.all(20),
                                  children: [SelectableText(text)],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                      child: const Text('隐私说明'),
                    ),
                    TextButton(
                      onPressed: () => showLicensePage(
                        context: context,
                        applicationName: 'KiloGuard',
                        applicationVersion: '2.0.0',
                      ),
                      child: const Text('开源许可'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

String clock(Duration d) => [
  if (d.inHours > 0) d.inHours,
  d.inMinutes % 60,
  d.inSeconds % 60,
].map((x) => x.toString().padLeft(2, '0')).join(':');

class Browse extends StatefulWidget {
  final Library lib;
  final AudioPlayer player;
  final List<RowData> initial;
  final Listening? listening;
  final Shelf? shelf;
  final bool offlineOnly;
  const Browse(
    this.lib,
    this.player,
    this.initial, {
    super.key,
    this.listening,
    this.shelf,
    this.offlineOnly = false,
  });
  @override
  State<Browse> createState() => _BrowseState();
}

class _BrowseState extends State<Browse> {
  late final Timer ticker;
  late final PlaybackOptions options;
  late bool manager = widget.offlineOnly;
  List<SavedAudio> rows = [];
  int tempBytes = 0, savedBytes = 0;
  bool listing = false, offlineQueue = false;
  bool wifi = false, batching = false;
  String tree = '';
  late final offlineText = Translations(listening, cacheOnly: true);

  void notice(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> refreshFiles() async {
    if (listing || !mounted) return;
    listing = true;
    try {
      final result = await cacheChannel.invokeListMethod<dynamic>('library');
      if (mounted && result != null) {
        final files = orderedFiles(result[2]);
        setState(() {
          tempBytes = result[0];
          savedBytes = result[1];
          rows = files;
          if (result.length > 4) {
            wifi = result[3];
            tree = result[4];
          }
        });
      }
    } on PlatformException {
      notice('无法读取本机下载记录');
    } finally {
      listing = false;
    }
  }

  Future<void> viewFiles() async {
    setState(() => manager = true);
    await refreshFiles();
  }

  String fileId(int w, Track t) =>
      '${trackKey(w, t)}-${selected(t) == t.low ? 1 : 0}';
  SavedAudio? matchFile(Track t) {
    final id = fileId(int.parse(work!['id'].toString()), t);
    return rows.where((e) => e.id == id).firstOrNull;
  }

  Map<String, dynamic> payload(int i) {
    final t = tracks[i];
    final w = idOf(work!);
    final f = matchCaption(t);
    final format = f?.name.split('.').last.toLowerCase() ?? '';
    final low = selected(t) == t.low;
    return {
      'id': fileId(w, t),
      'url': selected(t).toString(),
      'data': jsonEncode([
        w,
        i,
        trackKey(w, t),
        low,
        low ? 'mp3' : t.name.split('.').last.toLowerCase(),
        format,
      ]),
      if (f != null) 'subtitle': f.url.toString(),
      'format': format,
    };
  }

  Future<void> batch() async {
    if (batching) return;
    setState(() => batching = true);
    int count = 0;
    try {
      final tasks = {
        for (final (i, t) in tracks.indexed)
          if (matchFile(t) == null || matchFile(t)!.state == 4)
            fileId(idOf(work!), t): payload(i),
      };
      if (tasks.isEmpty) {
        notice('所有音轨已在下载管理中');
        return;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('下载 ${tasks.length} 首音频？'),
          content: const Text('按当前音质加入队列，自动保存匹配字幕。已下载、排队和暂停的任务将保留。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('全部下载'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      for (final task in tasks.values) {
        await cacheChannel.invokeMethod<void>('add', task);
        count++;
      }
      notice('已加入 $count 首音频');
    } on PlatformException {
      notice('已加入 $count 首，剩余任务请重试');
    } finally {
      if (mounted) {
        setState(() => batching = false);
        await refreshFiles();
      }
    }
  }

  Future<void> documents(String command) async {
    if (command == 'directory') {
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('另存到自定义目录？'),
          content: const Text(
            '新下载的音频会额外保存一份到所选目录，占用双份空间。其他应用可能读取副本，移除任务后副本仍会保留。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('选择目录'),
            ),
          ],
        ),
      );
      if (yes != true || !mounted) return;
    }
    final result = await const MethodChannel(
      'kiloguard/documents',
    ).invokeListMethod<dynamic>(command);
    if (result == null || result.isEmpty) return;
    if (command == 'directory') {
      await cacheChannel.invokeMethod<void>('tree', {'uri': result.first[0]});
      return;
    }
    int index = rows
        .where((e) => e.local)
        .fold<int>(-1, (n, f) => f.index > n ? f.index : n);
    int count = 0;
    for (final file in result) {
      final key = accountScope('import', file[0]);
      final id = 'local-$key';
      if (rows.any((r) => r.id == id)) continue;
      await cacheChannel.invokeMethod<void>('add', {
        'id': id,
        'url': file[0],
        'data': jsonEncode([0, ++index, key, false, '', '', file[1]]),
      });
      count++;
    }
    notice('已加入 $count 首本地音频，原件保留');
  }

  Future<void> download(int i) async {
    final t = tracks[i];
    final item = matchFile(t);
    if (item != null && item.active) {
      await manage('hold', item);
      return;
    }
    if (item != null && item.ready) {
      await viewFiles();
      return;
    }
    try {
      await cacheChannel.invokeMethod<void>('add', payload(i));
      notice('已加入本机离线下载，可在下载管理中查看');
      await refreshFiles();
    } on PlatformException {
      notice('无法创建下载，请检查存储空间');
    }
  }

  Future<void> manage(String command, SavedAudio? row) async {
    final inQueue = row != null && queue.contains(row.uri.toString());
    if (command == 'clean' || command == 'remove') {
      final clean = command == 'clean';
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(clean ? '清理临时缓存？' : '移除任务并删除本机离线文件？'),
          content: Text(
            clean
                ? '保留离线文件、收听记录和当前播放队列的缓存。'
                : inQueue
                ? '该音轨在播放队列中，移除会停止播放。'
                : '收听进度会保留。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(clean ? '清理' : '移除'),
            ),
          ],
        ),
      );
      if (yes != true || !mounted) return;
      if (inQueue) {
        checkpoint();
        playId++;
        await options.clear();
        switching = false;
        keys = [];
        queue = [];
        await p.stop();
        if (!mounted) return;
        await p.clearAudioSources();
      }
    }
    try {
      if (command == 'directory' || command == 'import') {
        await documents(command);
      } else if (command == 'reset') {
        await cacheChannel.invokeMethod<void>('tree', {'uri': ''});
      } else if (command == 'pauseAll' || command == 'resumeAll') {
        final pause = command == 'pauseAll';
        for (final f in rows) {
          if (pause ? f.active : f.state == 1 || f.state == 4) {
            await cacheChannel.invokeMethod<void>(pause ? 'hold' : 'resume', {
              'id': f.id,
            });
          }
        }
      } else {
        await cacheChannel.invokeMethod<void>(command, {
          'value': !wifi,
          'id': row?.id,
          'keep': queue,
        });
      }
      await refreshFiles();
      if (command == 'clean') notice('已清理可释放的临时缓存');
    } on PlatformException {
      notice('操作失败，请重试');
    }
  }

  void playLocal(SavedAudio first) {
    final files = [
      for (final f in rows)
        if (f.ready && f.work == first.work && f.low == first.low) f,
    ]..sort((a, b) => a.index.compareTo(b.index));
    unawaited(play(files.indexOf(first), files: files));
  }

  List<Track> queuedTracks = [];
  late final translations = Translations(listening);
  late final listening = widget.listening ?? Listening.memory();
  late final AppLifecycleListener lifecycle;
  late final Timer saver;
  late final StreamSubscription<PlayerState> states;
  late final StreamSubscription<int?> jumps;
  List<String> keys = [];
  int playingWork = 0;
  bool switching = false, writeFailed = false;
  void reportStorage() {
    if (mounted && !writeFailed) {
      writeFailed = true;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('无法保存收听记录，请检查可用空间')));
    }
  }

  Future<void> saveMark(Bookmark mark) async {
    try {
      if (!privacy.hidden) await listening.save(mark);
    } on DatabaseException {
      reportStorage();
    }
  }

  (String, int)? cleared;
  void checkpoint({bool seek = false}) {
    if (switching || keys.isEmpty) return;
    final i = p.currentIndex;
    if (i == null || i >= keys.length || i != activeIndex) return;
    final state = p.processingState;
    if (state != ProcessingState.ready && state != ProcessingState.completed) {
      return;
    }
    final pos = p.position.inMilliseconds;
    final done = state == ProcessingState.completed;
    if (pos == 0 && !done && !seek) return;
    if (cleared == (keys[i], pos)) return;
    cleared = null;
    unawaited(
      saveMark(
        Bookmark(
          keys[i],
          playingWork,
          i,
          pos,
          p.duration?.inMilliseconds ?? 0,
          done,
        ),
      ),
    );
  }

  int? activeIndex;
  void onIndex(int? next) {
    if (switching ||
        next == null ||
        next >= keys.length ||
        next == activeIndex) {
      return;
    }
    unawaited(options.clear());
    clearHint();
    final old = activeIndex;
    activeIndex = next;
    if (queueWorks.isNotEmpty) playingWork = queueWorks[next];
    if (old != null &&
        (next == old + 1 || (next == 0 && old == keys.length - 1))) {
      final prev = listening.records[keys[old]];
      if (prev != null && prev.length > 0 && prev.length - prev.ms <= 2500) {
        unawaited(
          saveMark(
            Bookmark(prev.key, prev.work, old, prev.length, prev.length, true),
          ),
        );
      }
    }
    final start = listening.records[keys[next]]?.start;
    if (start != null && start > Duration.zero) {
      unawaited(p.seek(start, index: next));
    }
  }

  Future<void> step(int delta) async {
    final i = p.currentIndex;
    if (i == null ||
        switching ||
        p.processingState == ProcessingState.loading) {
      return;
    }
    final next = delta == 0
        ? i
        : delta > 0
        ? p.nextIndex
        : p.previousIndex;
    if (next != null) await jump(next);
  }

  Future<void> jump(int next) async {
    if (switching) return;
    if (next < 0 || next >= keys.length) return;
    checkpoint();
    unawaited(options.clear());
    activeIndex = next;
    if (queueWorks.isNotEmpty) playingWork = queueWorks[next];
    await p.seek(
      listening.records[keys[next]]?.start ?? Duration.zero,
      index: next,
    );
  }

  Future<void> editQueue(int from, int? to) async {
    if (switching ||
        from == to ||
        from >= keys.length ||
        to == null && from == p.currentIndex) {
      return;
    }
    checkpoint();
    switching = true;
    final current = p.sequence[p.currentIndex!];
    final id = playId;
    try {
      await options.clear();
      if (to == null) {
        await p.removeAudioSourceAt(from);
      } else {
        await p.moveAudioSource(from, to);
      }
      if (!mounted || id != playId) return;
      void update<T>(List<T> list) {
        final value = list.removeAt(from);
        if (to != null) list.insert(to, value);
      }

      update(keys);
      if (queuedTracks.isNotEmpty) update(queuedTracks);
      update(queue);
      if (queueWorks.isNotEmpty) update(queueWorks);
      activeIndex = p.sequence.indexOf(current);
      previewing = null;
    } on PlatformException {
      notice('修改队列失败，请重新选曲');
    } finally {
      if (mounted && id == playId) setState(() => switching = false);
    }
  }

  Future<void> showRecent() async {
    checkpoint();
    final rows = listening.recent;
    final chosen = await showModalBottomSheet<Bookmark>(
      context: context,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: Column(
          children: [
            ListTile(
              title: const Text('最近收听'),
              trailing: TextButton(
                onPressed: rows.isEmpty
                    ? null
                    : () async {
                        final yes = await showDialog<bool>(
                          context: sheet,
                          builder: (dialog) => AlertDialog(
                            title: const Text('清空最近收听和所有续播位置？'),
                            content: const Text('继续收听会产生新记录。'),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(dialog),
                                child: const Text('取消'),
                              ),
                              TextButton(
                                onPressed: () => Navigator.pop(dialog, true),
                                child: const Text('清空'),
                              ),
                            ],
                          ),
                        );
                        if (yes == true && sheet.mounted) {
                          Navigator.pop(sheet);
                          try {
                            final i = p.currentIndex;
                            if (!switching && i != null && i < keys.length) {
                              cleared = (keys[i], p.position.inMilliseconds);
                            }
                            await listening.clear();
                            if (mounted) changed();
                          } on DatabaseException {
                            reportStorage();
                          }
                        }
                      },
                child: const Text('清空'),
              ),
            ),
            if (rows.isEmpty) const Text('暂无收听记录'),
            Expanded(
              child: ListView.builder(
                itemCount: rows.length,
                itemBuilder: (_, i) {
                  final b = rows[i];
                  return ListTile(
                    title: Text(
                      b.work == 0
                          ? '本地 · ${trackLabel(b.idx)}'
                          : 'RJ${b.work} · ${trackLabel(b.idx)}',
                    ),
                    subtitle: Text(
                      b.done ? '已听完 · 从头播放' : '继续收听 · ${clock(b.start)}',
                    ),
                    trailing: const Icon(Icons.play_circle_outline),
                    onTap: () => Navigator.pop(sheet, b),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted || chosen == null) return;
    if (chosen.work == 0) {
      await refreshFiles();
      if (!mounted) return;
      final local = this.rows
          .where((e) => e.local && e.ready && e.key == chosen.key)
          .firstOrNull;
      if (local != null) {
        playLocal(local);
      } else {
        notice('本地音频不存在');
      }
      return;
    }
    final target = request + 1;
    await load(
      selected: {'id': chosen.work, 'title': 'RJ${chosen.work}'},
      number: page,
    );
    if (!mounted || request != target || error != null) return;
    final index = tracks.indexWhere(
      (t) => trackKey(chosen.work, t) == chosen.key,
    );
    if (index < 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('原音轨已变更，请重新选择')));
      return;
    }
    await play(index);
  }

  Map<Object?, Object?> stats = {};
  bool polling = false, priority = false;
  List<String> queue = [];
  final telemetry = ValueNotifier<String>('');
  final meter = MediaMeter();
  String? previewing;
  Uri selected(Track t) => low ? t.low ?? t.url : t.url;

  Future<void> syncCache() async {
    if (polling || !mounted) return;
    polling = true;
    try {
      final generation = playId;
      final online = !offlineQueue && queue.isNotEmpty && !switching;
      final active =
          online && p.playing && p.processingState != ProcessingState.completed;
      final endTime = active ? p.duration : null;
      final urgent =
          active &&
          prioritizePlayback(
            priority,
            p.bufferedPosition - p.position,
            endTime == null ? null : endTime - p.position,
          );
      if (urgent != priority) {
        priority = urgent;
        await cacheChannel.invokeMethod<void>('priority', {'value': urgent});
        if (!mounted || generation != playId) return;
      }
      String? candidate;
      if (active && !priority && p.processingState == ProcessingState.ready) {
        final i = p.nextIndex;
        final end = p.duration;
        if (i != null &&
            i != p.currentIndex &&
            i < queue.length &&
            i < queuedTracks.length &&
            readyForPreview(
              p.bufferedPosition - p.position,
              end == null ? null : end - p.position,
            )) {
          final t = queuedTracks[i];
          candidate = queue[i];
          await cacheChannel.invokeMethod<bool>('preview', {
            'url': candidate,
            'bytes': previewSize(
              t.name,
              candidate == t.low?.toString(),
              t.bytes,
              t.seconds,
            ),
          });
        }
      }
      if (!mounted || generation != playId) return;
      if (candidate == null && previewing != null) {
        await cacheChannel.invokeMethod<void>('pause');
      }
      previewing = candidate;
      if (manager || work != null) await refreshFiles();
      if (!mounted || generation != playId) return;
      final detail = !manager && work != null && tracks.isNotEmpty;
      if (!detail && !online) return;
      final data = await cacheChannel.invokeMapMethod('status', {
        'urls': [
          if (detail)
            for (final t in tracks) selected(t).toString(),
        ],
      });
      if (mounted && generation == playId && data != null) {
        if (online) {
          telemetry.value = meter.sample(data, p.bufferedPosition - p.position);
        }
        if (detail) setState(() => stats = data);
      }
    } on PlatformException {
      if (mounted) telemetry.value = '暂时无法获取缓冲统计';
    } finally {
      polling = false;
    }
  }

  late final shelf = widget.shelf ?? Shelf.memory();
  String group = '';
  Filters filters = Filters();
  int seed = 0, revision = 0;
  bool paging = false, retry = false;
  late bool more = widget.initial.length >= 12;
  CancelToken? nextToken, fetch;
  final rng = Random();
  List<RowData> get visible => group.isEmpty ? works : shelf.items(group);
  int idOf(RowData w) => int.parse(w['id'].toString());
  void remember(List<RowData> rows) {
    for (final w in rows) {
      shelf.known[idOf(w)] = w;
    }
  }

  Future<void> persist() async {
    changed();
    try {
      await shelf.save();
    } on DatabaseException {
      notice('保存失败，改动仅在本次浏览中有效');
    }
  }

  void cancelNext() {
    nextToken?.cancel();
    nextToken = null;
    paging = false;
    retry = false;
  }

  Future<void> append() async {
    if (!more ||
        paging ||
        loading ||
        group.isNotEmpty ||
        work != null ||
        manager) {
      return;
    }
    final token = nextToken = CancelToken();
    setState(() {
      paging = true;
      retry = false;
    });
    try {
      final rows = await widget.lib.works(
        filters.query(keyword),
        page + 1,
        order: filters.order,
        sort: filters.sort,
        seed: seed,
        token: token,
      );
      if (!mounted || token.isCancelled) return;
      final ids = works.map(idOf).toSet();
      final added = rows.where((w) => ids.add(idOf(w))).toList();
      remember(added);
      works = [...works, ...added];
      page++;
      more = rows.length >= 12 && added.isNotEmpty;
    } on DioException catch (e) {
      if (!CancelToken.isCancel(e)) retry = true;
    } on FormatException {
      retry = true;
    } finally {
      if (mounted && !token.isCancelled) setState(() => paging = false);
    }
  }

  Future<void> chooseGroup(String s) async {
    cancelNext();
    fetch?.cancel();
    request++;
    setState(() {
      group = s;
      error = null;
      loading = false;
    });
    if (s.isEmpty && works.isEmpty) await load();
  }

  Future<void> lists(RowData w) async {
    final id = idOf(w);
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('加入或移出播放列表'),
        children: [
          for (final e in shelf.groups.entries.skip(2))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, e.key),
              child: Text('${e.value.contains(id) ? "✓ " : ""}${label(e.key)}'),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, ''),
            child: const Text('新建播放列表'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    var name = choice;
    if (name.isEmpty) {
      var draft = '';
      final value = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('新建播放列表'),
          content: TextField(
            maxLength: 40,
            obscureText: safeMode.value,
            onChanged: (s) => draft = s.trim(),
            decoration: const InputDecoration(hintText: '列表名称'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, draft),
              child: const Text('创建'),
            ),
          ],
        ),
      );
      if (value == null || !mounted) return;
      if (value.isEmpty || shelf.groups.containsKey(value)) {
        notice('请输入未使用的名称');
        return;
      }
      name = value;
      shelf.groups[name] = [];
    }
    shelf.toggle(name, id);
    await persist();
  }

  String label(String name) =>
      safeMode.value && shelf.groups.keys.toList().indexOf(name) >= 2
      ? '列表 ${shelf.groups.keys.toList().indexOf(name) - 1}'
      : name;
  Widget heart(RowData w) {
    final id = idOf(w);
    final saved = shelf.groups['收藏']!.contains(id);
    return IconButton(
      tooltip: saved ? '取消收藏' : '收藏作品',
      icon: Icon(
        saved ? Icons.favorite : Icons.favorite_border,
        color: saved ? Theme.of(context).colorScheme.primary : null,
      ),
      onPressed: () {
        shelf.toggle('收藏', id);
        persist();
      },
    );
  }

  Future<void> erase() async {
    final old = group;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(old == '历史' ? '清空浏览历史？' : '删除此播放列表？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('确认'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    if (old == '历史') {
      shelf.groups[old]!.clear();
    } else {
      shelf.groups.remove(old);
      group = '';
    }
    await persist();
  }

  List<int> queueWorks = [];
  Future<void> playGroup(String name) async {
    final target = ++request;
    final songs = <Track>[];
    final ids = <int>[];
    setState(() => loading = true);
    try {
      for (final id in List<int>.of(shelf.groups[name]!)) {
        final list = await widget.lib.tracks(id);
        if (!mounted || request != target) return;
        songs.addAll(list);
        ids.addAll(List.filled(list.length, id));
      }
      if (songs.isEmpty) {
        notice('列表中没有音轨');
        return;
      }
      unawaited(play(0, songs: songs, ids: ids));
    } on DioException catch (e) {
      notice(message(e));
    } on FormatException catch (e) {
      notice(message(e));
    } finally {
      if (mounted && request == target) setState(() => loading = false);
    }
  }

  Widget tabs() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Row(
      children: [
        for (final s in ['', ...shelf.groups.keys])
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ChoiceChip(
              showCheckmark: false,
              label: Text(s.isEmpty ? '发现' : label(s)),
              selected: group == s,
              onSelected: (_) => chooseGroup(s),
            ),
          ),
        if (shelf.groups.keys.toList().indexOf(group) >= 2 &&
            visible.isNotEmpty)
          IconButton(
            tooltip: '播放列表',
            icon: const Icon(Icons.playlist_play),
            onPressed: loading ? null : () => playGroup(group),
          ),
        if (group.isNotEmpty && group != '收藏')
          IconButton(
            tooltip: group == '历史' ? '清空历史' : '删除列表',
            onPressed: erase,
            icon: const Icon(Icons.delete_outline),
          ),
        if (group.isEmpty)
          IconButton(
            tooltip: '随机推荐',
            onPressed: () {
              filters = Filters()..order = 'random';
              search.clear();
              load(term: '');
            },
            icon: const Icon(Icons.casino_outlined),
          ),
        IconButton(
          tooltip: '随机播放',
          onPressed: visible.isEmpty || loading
              ? null
              : () async {
                  final list = List<RowData>.of(visible)..shuffle(rng);
                  for (final w in list.take(4)) {
                    final target = request + 1;
                    await load(selected: w, number: page);
                    if (!mounted || request != target || error != null) return;
                    if (tracks.isNotEmpty) {
                      unawaited(play(rng.nextInt(tracks.length)));
                      return;
                    }
                  }
                  notice('没有找到可播放的音轨，请更换作品');
                },
          icon: const Icon(Icons.shuffle),
        ),
      ],
    ),
  );

  late List<RowData> works = widget.initial;
  late final p = widget.player;
  final search = TextEditingController();
  int page = 1, request = 0, playId = 0;
  String keyword = '';
  RowData? work;
  List<Track> tracks = [];
  bool loading = false, low = false;
  String? error;
  late final StreamSubscription<PlayerException> errors;
  void changed() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    options = PlaybackOptions(p, () {
      checkpoint();
      notice('睡眠定时结束，已暂停');
    });
    remember(widget.initial);
    safeMode.addListener(changed);
    appearance.addListener(changed);
    if (manager) unawaited(refreshFiles());
    ticker = Timer.periodic(const Duration(seconds: 1), (_) => syncCache());
    lifecycle = AppLifecycleListener(
      onInactive: checkpoint,
      onPause: checkpoint,
    );
    saver = Timer.periodic(const Duration(seconds: 2), (_) => checkpoint());
    states = p.playerStateStream.listen((s) {
      watchBuffer(s);
      if (!s.playing || s.processingState == ProcessingState.completed) {
        checkpoint();
      }
    });
    // seek 会先广播一次旧序号，不能把它当作用户切回了上一首。
    jumps = p.currentIndexStream.distinct().listen(onIndex);
    errors = p.errorStream.listen((_) => failed());
  }

  Timer? stallTimer;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? qualityHint;

  void clearHint() {
    stallTimer?.cancel();
    qualityHint?.close();
    qualityHint = null;
  }

  void watchBuffer(PlayerState state) {
    stallTimer?.cancel();
    if (!state.playing || state.processingState == ProcessingState.completed) {
      clearHint();
      return;
    }
    if (state.processingState != ProcessingState.buffering ||
        offlineQueue ||
        switching) {
      return;
    }
    final i = p.currentIndex;
    if (i == null || i >= queuedTracks.length || i >= queue.length) return;
    final alt = queuedTracks[i].low;
    if (alt == null || queue[i] == alt.toString()) return;
    final generation = playId;
    bool current() =>
        mounted &&
        generation == playId &&
        !switching &&
        p.playing &&
        p.currentIndex == i &&
        i < queuedTracks.length &&
        queuedTracks[i].low == alt &&
        i < keys.length;
    stallTimer = Timer(const Duration(seconds: 4), () {
      if (!current() ||
          p.processingState != ProcessingState.buffering ||
          qualityHint != null) {
        return;
      }
      final hint = ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('缓冲较慢，可从当前位置继续'),
          duration: const Duration(seconds: 25),
          showCloseIcon: true,
          action: SnackBarAction(
            label: '切换省流',
            onPressed: () {
              if (!current()) return;
              qualityHint = null;
              final position = p.position;
              final urls = List<String>.of(queue)..[i] = alt.toString();
              unawaited(
                play(
                  i,
                  songs: queuedTracks,
                  ids: queueWorks.isEmpty
                      ? List.filled(queue.length, playingWork)
                      : queueWorks,
                  replacement: (urls, position),
                ),
              );
            },
          ),
        ),
      );
      qualityHint = hint;
      hint.closed.then((_) {
        if (qualityHint == hint) qualityHint = null;
      });
    });
  }

  void failed() {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              offlineQueue ? '离线文件无法播放，请重新下载或检查耳机' : '音频无法播放，请尝试切换音质或重新加载',
            ),
          ),
        );
    }
  }

  @override
  void dispose() {
    telemetry.dispose();
    offlineText.dispose();
    translations.dispose();
    options.dispose();
    safeMode.removeListener(changed);
    appearance.removeListener(changed);
    localTitles.clear();
    checkpoint();
    lifecycle.dispose();
    saver.cancel();
    stallTimer?.cancel();
    states.cancel();
    jumps.cancel();
    ticker.cancel();
    if (priority) {
      unawaited(cacheChannel.invokeMethod<void>('priority', {'value': false}));
    }
    unawaited(cacheChannel.invokeMethod<void>('pause'));
    errors.cancel();
    fetch?.cancel();
    cancelNext();
    search.dispose();
    unawaited(p.stop());
    super.dispose();
  }

  Future<void> load({RowData? selected, int number = 1, String? term}) async {
    cancelNext();
    fetch?.cancel();
    final token = fetch = CancelToken();
    final id = ++request;
    if (selected == null) {
      number = 1;
      revision++;
      seed = rng.nextInt(1 << 30);
    }
    setState(() {
      loading = true;
      error = null;
      work = selected;
      if (selected != null) tracks = [];
      if (term != null) keyword = term;
      page = number;
    });
    try {
      if (selected == null) {
        final rows = await widget.lib.works(
          filters.query(keyword),
          page,
          order: filters.order,
          sort: filters.sort,
          seed: seed,
          token: token,
        );
        if (mounted && id == request) {
          remember(rows);
          works = rows;
          more = rows.length >= 12;
        }
      } else {
        final list = await widget.lib.tracks(
          int.parse(selected['id'].toString()),
        );
        if (id == request && mounted) {
          tracks = list;
          if (!privacy.hidden) {
            shelf.visit(idOf(selected));
            unawaited(persist());
          }
          unawaited(syncCache());
        }
      }
    } on DioException catch (e) {
      if (id == request) error = message(e);
    } on FormatException catch (e) {
      if (id == request) error = message(e);
    } finally {
      if (mounted && id == request) setState(() => loading = false);
    }
  }

  void back() {
    request++;
    setState(() {
      work = null;
      error = null;
      loading = false;
    });
  }

  Future<void> play(
    int index, {
    List<SavedAudio>? files,
    List<Track>? songs,
    List<int>? ids,
    (List<String>, Duration)? replacement,
  }) async {
    clearHint();
    final tracks = songs ?? this.tracks;
    queuedTracks = files == null
        ? List.of(tracks)
        : files.map((e) => e.track).toList();
    checkpoint();
    unawaited(options.clear());
    final interruption = privacy.interruptions;
    final expiration = options.expirations;
    switching = true;
    offlineQueue = files != null;
    playingWork =
        ids?.first ?? files?.first.work ?? int.parse(work!['id'].toString());
    queueWorks = ids ?? [];
    keys =
        files?.map((r) => r.key).toList() ??
        [
          for (final (i, t) in tracks.indexed)
            trackKey(ids?[i] ?? playingWork, t),
        ];
    activeIndex = index;
    final start =
        replacement?.$2 ??
        listening.records[keys[index]]?.start ??
        Duration.zero;
    final id = ++playId;
    previewing = null;
    localTitles.clear();
    if (files == null) {
      for (final (i, t) in tracks.indexed) {
        localTitles[privateItem(id, i).id] = t.name;
      }
    }
    queue =
        replacement?.$1 ??
        files?.map((f) => f.uri.toString()).toList() ??
        [for (final t in tracks) selected(t).toString()];
    try {
      telemetry.value = files == null ? '正在连接' : '本机离线播放';
      await const OptionalMethodChannel('kiloguard/cache').invokeMethod<void>(
        'link',
        {
          'ids': {
            if (files == null)
              for (final (i, t) in tracks.indexed)
                queue[i]: '${keys[i]}-${queue[i] == t.low?.toString() ? 1 : 0}',
          },
        },
      );
      if (!mounted || id != playId) return;
      await p.setAudioSources(
        [
          for (final (i, url) in queue.indexed)
            AudioSource.uri(
              Uri.parse(url),
              tag: privateItem(id, files?[i].index ?? i),
            ),
        ],
        initialIndex: index,
        initialPosition: start,
      );
      if (id == playId) switching = false;
      if (replacement == null &&
          mounted &&
          id == playId &&
          interruption == privacy.interruptions &&
          expiration == options.expirations) {
        await p.play();
      }
    } on PlayerInterruptedException {
      return;
    } on PlayerException {
      if (id == playId) {
        keys = [];
        failed();
      }
    } finally {
      if (id == playId) switching = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = work != null;
    Future<void> refresh() async {
      if (!detail && group.isNotEmpty) {
        changed();
        return;
      }
      await load(selected: work, number: page);
    }

    final shown = detail || manager ? <RowData>[] : visible;
    final columns =
        !detail && !safeMode.value && MediaQuery.sizeOf(context).width >= 840
        ? 2
        : 1;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final shortSearch =
        !detail &&
        !manager &&
        !safeMode.value &&
        group.isEmpty &&
        keyboard > 0 &&
        MediaQuery.sizeOf(context).height - keyboard < 260;
    final compact = appearance.layout == 1;
    final cards = !safeMode.value && appearance.layout == 2;
    return PopScope(
      canPop: widget.offlineOnly || (!manager && !detail),
      onPopInvokedWithResult: (did, _) {
        if (!did) {
          if (manager) {
            setState(() => manager = false);
          } else if (detail) {
            back();
          }
        }
      },
      child: Scaffold(
        appBar: shortSearch
            ? null
            : AppBar(
                leading: IconButton(
                  tooltip: manager || detail ? '返回' : '退出登录',
                  icon: Icon(
                    manager || detail ? Icons.arrow_back : Icons.logout,
                  ),
                  onPressed: manager
                      ? () => Navigator.maybePop(context)
                      : detail
                      ? back
                      : () => Navigator.pop(context),
                ),
                title: Text(
                  manager
                      ? '下载管理'
                      : detail
                      ? 'RJ${work!['id']}'
                      : 'KiloGuard',
                ),
                actions: [
                  if (!manager)
                    IconButton(
                      tooltip: '下载管理',
                      icon: const Icon(Icons.download_for_offline_outlined),
                      onPressed: viewFiles,
                    ),
                  if (!manager)
                    IconButton(
                      onPressed: showRecent,
                      tooltip: '最近收听',
                      icon: const Icon(Icons.history),
                    ),
                  if (manager) const PersonalButton(),
                  SafetyButton(p, clearSearch: search.clear),
                  IconButton(
                    onPressed: manager
                        ? refreshFiles
                        : loading
                        ? null
                        : refresh,
                    icon: const Icon(Icons.refresh),
                    tooltip: '刷新',
                  ),
                ],
              ),
        bottomNavigationBar: Controls(
          p,
          step,
          () => checkpoint(seek: true),
          options,
          expand: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => _Studio(this)),
          ),
        ),
        body: SafeArea(
          child: manager
              ? DownloadsView(
                  rows: rows,
                  wifi: wifi,
                  tree: tree,
                  temporary: tempBytes,
                  offline: savedBytes,
                  action: manage,
                  play: playLocal,
                )
              : Column(
                  children: [
                    if (!shortSearch)
                      Row(
                        children: [
                          if (!detail)
                            Expanded(child: tabs())
                          else
                            const Spacer(),
                          if (!safeMode.value) translationMenu(translations),
                          PersonalButton(
                            backup: shelf.db == null
                                ? null
                                : BackupTile(shelf, listening, changed),
                          ),
                        ],
                      ),
                    if (!detail && !safeMode.value && group.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: SearchBar(
                          controller: search,
                          hintText: '搜索作品',
                          leading: const Icon(Icons.search),
                          onSubmitted: (s) {
                            FocusScope.of(context).unfocus();
                            load(term: s.trim());
                          },
                          trailing: [
                            IconButton(
                              tooltip: '筛选与排序',
                              icon: Icon(
                                filters.active
                                    ? Icons.filter_alt
                                    : Icons.filter_alt_outlined,
                              ),
                              onPressed: () async {
                                final f = await filters.edit(context);
                                if (mounted && f != null) {
                                  filters = f;
                                  load(term: search.text.trim());
                                }
                              },
                            ),
                            IconButton(
                              onPressed: () {
                                search.clear();
                                filters = Filters();
                                load(term: '');
                              },
                              icon: const Icon(Icons.clear),
                            ),
                          ],
                        ),
                      ),
                    if (loading) const LinearProgressIndicator(),
                    if (error != null)
                      Expanded(
                        child: Center(
                          child: TextButton(
                            onPressed: refresh,
                            child: Text('$error · 重试'),
                          ),
                        ),
                      )
                    else if (!loading)
                      Expanded(
                        child: RefreshIndicator(
                          onRefresh: refresh,
                          child: NotificationListener<ScrollNotification>(
                            onNotification: (e) {
                              if (e.metrics.extentAfter < 420 &&
                                  !retry &&
                                  !detail &&
                                  e is ScrollUpdateNotification) {
                                unawaited(append());
                              }
                              return false;
                            },
                            child: ListView.builder(
                              key: PageStorageKey((
                                work?['id'],
                                revision,
                                group,
                              )),
                              physics: const AlwaysScrollableScrollPhysics(),
                              itemCount: detail
                                  ? tracks.length + 2
                                  : (shown.length + columns - 1) ~/ columns + 1,
                              itemBuilder: (context, i) {
                                if (detail) {
                                  if (i == 0) {
                                    return ListTile(
                                      trailing: heart(work!),
                                      subtitle: Text(
                                        "音频缓存 ${sizeText(stats['space'] as int? ?? 0)} / 512 MiB · 本次复用 ${sizeText(stats['hits'] as int? ?? 0)}",
                                      ),
                                      title: translated(
                                        translations,
                                        safeMode.value
                                            ? "RJ${work!['id']}"
                                            : work!['title'].toString(),
                                        style: Theme.of(
                                          context,
                                        ).textTheme.titleLarge,
                                      ),
                                    );
                                  }
                                  if (i == 1) {
                                    return tracks.isEmpty
                                        ? const Center(child: Text('没有可播放的音轨'))
                                        : Column(
                                            children: [
                                              OutlinedButton.icon(
                                                onPressed: batching
                                                    ? null
                                                    : batch,
                                                icon: const Icon(
                                                  Icons.download,
                                                ),
                                                label: const Text('下载整部作品'),
                                              ),
                                              SwitchListTile(
                                                title: const Text('优先省流音质'),
                                                subtitle: const Text(
                                                  '选曲时生效，无省流版本时使用原音质',
                                                ),
                                                value: low,
                                                onChanged: (v) =>
                                                    setState(() => low = v),
                                              ),
                                            ],
                                          );
                                  }
                                  final t = tracks[i - 2];
                                  final url = selected(t).toString();
                                  final entry = CacheEntry.from(
                                    stats[url] as List?,
                                  );
                                  final file = matchFile(t);
                                  final mark =
                                      listening.records[trackKey(
                                        int.parse(work!['id'].toString()),
                                        t,
                                      )];
                                  final note = [
                                    if (mark != null)
                                      mark.done
                                          ? '已听完'
                                          : '已听 ${clock(mark.start)}',
                                    if (!safeMode.value && t.folder.isNotEmpty)
                                      t.folder,
                                    if (file != null)
                                      file.label
                                    else if (entry.label.isNotEmpty)
                                      entry.label,
                                  ].join(' · ');
                                  return ListTile(
                                    leading: const Icon(
                                      Icons.play_circle_outline,
                                    ),
                                    title: translated(
                                      translations,
                                      safeMode.value
                                          ? trackLabel(i - 2)
                                          : t.name,
                                    ),
                                    subtitle: note.isEmpty ? null : Text(note),
                                    trailing: IconButton(
                                      tooltip: file?.ready == true
                                          ? '查看离线文件'
                                          : file?.active == true
                                          ? '暂停下载'
                                          : '下载到本机',
                                      onPressed: file?.removing == true
                                          ? null
                                          : () => download(i - 2),
                                      icon: Icon(
                                        file?.ready == true
                                            ? Icons.download_done
                                            : file?.active == true
                                            ? Icons.pause_circle_outline
                                            : Icons.download_outlined,
                                      ),
                                    ),
                                    onTap: () => play(i - 2),
                                  );
                                }
                                if (i * columns >= shown.length) {
                                  if (shown.isEmpty) {
                                    return const Center(child: Text('暂无作品'));
                                  }
                                  if (group.isNotEmpty || !more) {
                                    return const Center(child: Text('已全部加载'));
                                  }
                                  if (paging) {
                                    return const LinearProgressIndicator();
                                  }
                                  return TextButton(
                                    onPressed: append,
                                    child: Text(retry ? '加载失败，点此重试' : '加载更多'),
                                  );
                                }
                                Widget tile(int index) {
                                  final w = shown[index];
                                  final item = ListTile(
                                    dense: compact,
                                    contentPadding: EdgeInsets.symmetric(
                                      horizontal: compact ? 10 : 18,
                                      vertical: compact ? 0 : 5,
                                    ),
                                    title: translated(
                                      translations,
                                      safeMode.value
                                          ? "RJ${w['id']}"
                                          : w['title'].toString(),
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          "RJ${w['id']}   ·   ${w['release'] ?? ''}   ★ ${w['rate_average_2dp'] ?? '-'}",
                                        ),
                                        if (appearance.tags &&
                                            !safeMode.value &&
                                            w['tags'] is List)
                                          translated(
                                            translations,
                                            (w['tags'] as List)
                                                .whereType<Map>()
                                                .map((e) => e['name'])
                                                .whereType<String>()
                                                .join(' · '),
                                            maxLines: 2,
                                          ),
                                      ],
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        heart(w),
                                        IconButton(
                                          tooltip: '加入播放列表',
                                          onPressed: () => lists(w),
                                          icon: const Icon(Icons.playlist_add),
                                        ),
                                      ],
                                    ),
                                    onTap: () =>
                                        load(selected: w, number: page),
                                  );
                                  return cards
                                      ? Card(
                                          margin: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 5,
                                          ),
                                          clipBehavior: Clip.antiAlias,
                                          child: item,
                                        )
                                      : item;
                                }

                                if (columns == 1) return tile(i);
                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(child: tile(2 * i)),
                                    Expanded(
                                      child: 2 * i + 1 < shown.length
                                          ? tile(2 * i + 1)
                                          : const SizedBox.shrink(),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}

Future<void> skipSeconds(AudioPlayer p, int delta, VoidCallback saved) async {
  final length = p.duration;
  if (length == null || length <= Duration.zero) return;
  final next = (p.position.inMilliseconds + delta * 1000).clamp(
    0,
    length.inMilliseconds,
  );
  await p.seek(Duration(milliseconds: next));
  saved();
}

class Controls extends StatelessWidget {
  final AudioPlayer p;
  final Future<void> Function(int) step;
  final VoidCallback seeked;
  final PlaybackOptions options;
  final VoidCallback? expand;
  const Controls(
    this.p,
    this.step,
    this.seeked,
    this.options, {
    super.key,
    this.expand,
  });
  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: p.playerStateStream,
    builder: (context, state) => StreamBuilder(
      stream: p.sequenceStateStream,
      builder: (context, sequence) {
        final item = sequence.data?.currentSource?.tag as MediaItem?;
        if (item == null) return const SizedBox.shrink();
        final busy = [
          ProcessingState.loading,
          ProcessingState.buffering,
        ].contains(p.processingState);
        final buttons = <Widget>[
          OptionsButton(options),
          IconButton(
            tooltip: '上一首',
            onPressed: p.hasPrevious ? () => step(-1) : null,
            icon: const Icon(Icons.skip_previous),
          ),
          IconButton(
            tooltip: p.playing ? '暂停' : '播放',
            onPressed: () async {
              if (p.processingState == ProcessingState.completed) {
                await p.seek(Duration.zero, index: 0);
                await p.play();
              } else if (p.playing) {
                await p.pause();
              } else {
                await p.play();
              }
            },
            icon: Icon(
              p.playing && p.processingState != ProcessingState.completed
                  ? Icons.pause
                  : Icons.play_arrow,
            ),
          ),
          IconButton(
            tooltip: '下一首',
            onPressed: p.hasNext ? () => step(1) : null,
            icon: const Icon(Icons.skip_next),
          ),

          for (final delta in [-10, 10])
            IconButton(
              tooltip: delta < 0 ? '后退 10 秒' : '前进 10 秒',
              icon: Icon(delta < 0 ? Icons.replay_10 : Icons.forward_10),
              onPressed: () => skipSeconds(p, delta, seeked),
            ),
        ];
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      if (expand != null)
                        IconButton(
                          tooltip: '全屏播放器',
                          onPressed: expand,
                          icon: const Icon(Icons.expand_less),
                        ),
                      Expanded(
                        child: InkWell(
                          onTap: expand,
                          child: Text(
                            safeMode.value
                                ? item.title
                                : localTitles[item.id] ?? item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth:
                              (MediaQuery.sizeOf(context).width -
                                      (expand == null ? 100 : 148))
                                  .clamp(96, 310),
                        ),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final n in appearance.order)
                                if (!appearance.hidden.contains(n)) buttons[n],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (busy) const LinearProgressIndicator(),
                  StreamBuilder(
                    stream: p.durationStream,
                    builder: (context, length) => StreamBuilder(
                      stream: p.positionStream,
                      builder: (context, pos) {
                        final end = length.data ?? Duration.zero;
                        final now = pos.data ?? Duration.zero;
                        return Row(
                          children: [
                            Text(clock(now)),
                            Expanded(
                              child: Slider(
                                value: now.inMilliseconds
                                    .clamp(0, end.inMilliseconds)
                                    .toDouble(),
                                max: end.inMilliseconds.toDouble(),
                                onChangeEnd: (_) => seeked(),
                                onChanged: end == Duration.zero
                                    ? null
                                    : (v) => p.seek(
                                        Duration(milliseconds: v.round()),
                                      ),
                              ),
                            ),
                            Text(clock(end)),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
