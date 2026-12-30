part of 'main.dart';

class Translations extends ChangeNotifier {
  final Listening db;
  final Future<String> Function(String) request;
  final bool cacheOnly;
  Translations(this.db, {this.request = google, this.cacheOnly = false}) {
    safeMode.addListener(protect);
  }
  static Future<String> google(String text) async =>
      (await GoogleTranslator(
            client: ClientType.extensionGT,
          ).translate(text, to: 'zh-cn').timeout(const Duration(seconds: 10)))
          .text
          .trim();
  int mode = 0, epoch = 0;
  final jobs = <String, Future<String>>{};
  final lanes = List.generate(3, (_) => Future<void>.value());
  int next = 0;
  void protect() {
    if (safeMode.value) select(0);
  }

  void select(int value) {
    mode = safeMode.value ? 0 : value;
    epoch++;
    jobs.clear();
    notifyListeners();
  }

  Future<void> clear() async {
    select(0);
    await db.clearTranslations();
  }

  @override
  void dispose() {
    safeMode.removeListener(protect);
    epoch++;
    mode = 0;
    jobs.clear();
    super.dispose();
  }

  Future<String> get(String text) {
    if (mode == 0 || safeMode.value || text.trim().isEmpty) {
      return Future.value(text);
    }
    if (jobs.containsKey(text)) return jobs[text]!;
    if (jobs.length >= 300) jobs.remove(jobs.keys.first);
    final token = epoch;
    final i = next++ % lanes.length;
    final job = lanes[i].then((_) async {
      if (token != epoch) return text;
      final cached = await db.cached(text);
      if (cached != null) return cached;
      if (cacheOnly) return text;
      if (token != epoch || safeMode.value) return text;
      final result = await request(text);
      if (token != epoch) return text;
      if (result.isEmpty) throw const FormatException('翻译为空');
      if (!privacy.hidden) {
        await db.saveTranslation(text, result);
      }
      return result;
    });
    lanes[i] = job.then<void>(
      (_) {},
      onError: (Object e) {
        // 错误由对应文本的 FutureBuilder 展示，不阻断后续任务。
      },
    );
    return jobs[text] = job;
  }
}

Widget translated(
  Translations tr,
  String text, {
  int? maxLines,
  TextOverflow? overflow,
  TextStyle? style,
}) => ListenableBuilder(
  listenable: tr,
  builder: (_, child) {
    Widget label(String s) => Text(
      s,
      maxLines: maxLines,
      overflow: overflow ?? (maxLines == null ? null : TextOverflow.ellipsis),
      style: style,
    );
    if (tr.mode == 0 || safeMode.value || text.isEmpty) return label(text);
    return FutureBuilder<String>(
      key: ValueKey((text, tr.epoch)),
      future: tr.get(text),
      builder: (_, s) {
        if (s.hasError) {
          return Tooltip(
            message: '翻译失败，请从翻译菜单重新选择模式重试',
            child: label('⚠ $text'),
          );
        }
        final value = s.data;
        return value == null || value == text
            ? label(text)
            : tr.mode == 1
            ? label(value)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [label(text), label(value)],
              );
      },
    );
  },
);

Widget translationMenu(Translations tr) => ListenableBuilder(
  listenable: tr,
  builder: (context, _) => PopupMenuButton<int>(
    tooltip: '翻译设置',
    onSelected: (n) async {
      if (n < 3) {
        tr.select(n);
        return;
      }
      try {
        await tr.clear();
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('已关闭翻译并清空当前账号译文')));
        }
      } on DatabaseException {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('清理译文失败')));
        }
      }
    },
    itemBuilder: (_) => [
      if (tr.cacheOnly)
        const PopupMenuItem(
          enabled: false,
          child: Text('仅使用当前账号已缓存的译文，缺失时显示原文，不请求网络。'),
        )
      else
        const PopupMenuItem(
          enabled: false,
          child: Text('开启后，加载的标题、标签、文件名和字幕将发送到 Google 翻译，简体中文译文缓存在本机。'),
        ),
      for (final (i, name) in ['仅原文', '仅译文', '原文和译文', '清空译文并关闭翻译'].indexed)
        PopupMenuItem(value: i, child: Text(name)),
    ],
    child: Padding(
      padding: const EdgeInsets.all(10),
      child: Text(['翻译 ▾', '仅译文 ▾', '双语 ▾'][tr.mode]),
    ),
  ),
);

CaptionFile? matchCaption(Track t) {
  CaptionFile? best;
  double score = 0;
  for (final file in t.captions) {
    final name = file.name.replaceFirst(
      RegExp(
        r'[._ -](ja|jp|zh|zh-cn|chs|cht|en)(?=\.(srt|vtt|lrc)$)',
        caseSensitive: false,
      ),
      '',
    );
    final a = RegExp(r'\d+').firstMatch(t.name)?.group(0);
    final b = RegExp(r'\d+').firstMatch(name)?.group(0);
    if (a != null && b != null && int.tryParse(a) != int.tryParse(b)) continue;
    final m = SubtitleMatcher.check(name, t.name);
    if (!m.isMatch) continue;
    final s = m.score + (file.folder == t.folder ? 0.2 : 0);
    if (s > score) {
      score = s;
      best = file;
    } else if (s == score) {
      best = null;
    }
  }
  return best;
}

List<LyricLine> parseCaptions(String name, String data) {
  final text = data
      .replaceFirst(RegExp(r'^\uFEFF'), '')
      .replaceAll('\r\n', '\n');
  final lines = name.toLowerCase().endsWith('.lrc')
      ? LrcLyricParser.parse(text)
      : WebVttLyricParser.parse(text);
  return lines
      .where((e) => e.endTime > e.startTime && e.text.trim().isNotEmpty)
      .toList();
}

Future<List<LyricLine>> readCaptions(
  Library lib,
  CaptionFile file,
  CancelToken cancel,
) async {
  if (file.url.scheme == 'kgoffline') {
    final bytes = await cacheChannel.invokeListMethod<int>('subtitle', {
      'id': file.url.pathSegments.last,
    });
    if (bytes == null) throw const FormatException('字幕不存在');
    return parseCaptions(file.name, utf8.decode(bytes));
  }
  final same = file.url.origin == Uri.parse(lib.http.options.baseUrl).origin;
  final http = same ? lib.http : Library(file.url.origin).http;
  try {
    final r = await http.getUri<ResponseBody>(
      file.url,
      cancelToken: cancel,
      options: Options(responseType: ResponseType.stream),
    );
    final bytes = <int>[];
    await for (final chunk in r.data!.stream) {
      if (bytes.length + chunk.length > 2097152) {
        throw const FormatException('字幕超过 2 MB');
      }
      bytes.addAll(chunk);
    }
    return parseCaptions(file.name, utf8.decode(bytes));
  } finally {
    if (!same) http.close(force: true);
  }
}

class CaptionView extends StatefulWidget {
  final Track track;
  final Library lib;
  final Translations translations;
  final Stream<Duration> positions;
  final Future<void> Function(Duration) seek;
  final Duration initial;
  const CaptionView(
    this.track,
    this.lib,
    this.translations,
    this.positions,
    this.seek, {
    super.key,
    this.initial = Duration.zero,
  });
  @override
  State<CaptionView> createState() => _CaptionViewState();
}

class _CaptionViewState extends State<CaptionView> {
  CaptionFile? file;
  Future<List<LyricLine>>? lines;
  CancelToken? cancel;
  int ms = 0;
  @override
  void initState() {
    super.initState();
    load(matchCaption(widget.track));
  }

  void load(CaptionFile? f) {
    cancel?.cancel();
    file = f;
    ms = 0;
    lines = f == null || safeMode.value
        ? null
        : readCaptions(widget.lib, f, cancel = CancelToken());
  }

  @override
  void dispose() {
    cancel?.cancel();
    super.dispose();
  }

  Duration adjusted(LyricLine e) => e.startTime + Duration(milliseconds: ms);
  @override
  Widget build(BuildContext context) {
    if (safeMode.value) return const SizedBox.shrink();
    final files = widget.track.captions;
    if (files.isEmpty) {
      return const Center(child: Text('该作品没有 LRC、SRT 或 VTT 字幕'));
    }
    final tr = widget.translations;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: DropdownButton<CaptionFile>(
                isExpanded: true,
                value: file,
                hint: const Text('请选择字幕文件'),
                items: [
                  for (final f in files)
                    DropdownMenuItem(
                      value: f,
                      child: Text(
                        [if (f.folder.isNotEmpty) f.folder, f.name].join(' / '),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (f) => setState(() => load(f)),
              ),
            ),
            translationMenu(tr),
          ],
        ),
        if (file != null)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: '字幕提前半秒',
                onPressed: () => setState(() => ms -= 500),
                icon: const Icon(Icons.remove),
              ),
              TextButton(
                onPressed: () => setState(() => ms = 0),
                child: Text('$ms ms · 重置'),
              ),
              IconButton(
                tooltip: '字幕延后半秒',
                onPressed: () => setState(() => ms += 500),
                icon: const Icon(Icons.add),
              ),
            ],
          ),
        if (lines != null)
          Expanded(
            child: FutureBuilder<List<LyricLine>>(
              key: ObjectKey(lines),
              future: lines,
              builder: (_, snapshot) {
                if (snapshot.hasError || snapshot.data?.isEmpty == true) {
                  return Center(
                    child: TextButton(
                      onPressed: () => setState(() => load(file)),
                      child: const Text('无法读取字幕，点此重试'),
                    ),
                  );
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final list = snapshot.data!;
                return Column(
                  children: [
                    Flexible(
                      flex: 1,
                      child: StreamBuilder<Duration>(
                        stream: widget.positions,
                        initialData: widget.initial,
                        builder: (_, s) {
                          final time =
                              (s.data ?? widget.initial) -
                              Duration(milliseconds: ms);
                          final current = list
                              .where(
                                (e) => time >= e.startTime && time < e.endTime,
                              )
                              .map((e) => e.text)
                              .join('\n');
                          return Center(
                            child: SingleChildScrollView(
                              child: translated(
                                tr,
                                current,
                                style: appearance.caption(context),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const Divider(),
                    Expanded(
                      flex: 2,
                      child: ListView.builder(
                        itemCount: list.length,
                        itemBuilder: (_, i) {
                          final e = list[i];
                          final time = adjusted(e).isNegative
                              ? Duration.zero
                              : adjusted(e);
                          return ListTile(
                            leading: Text(time.toString().split('.').first),
                            title: translated(
                              tr,
                              e.text,
                              style: appearance
                                  .caption(context)
                                  .copyWith(fontSize: appearance.size * 0.8),
                            ),
                            onTap: () => widget.seek(time),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }
}
