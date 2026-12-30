part of 'main.dart';

class _Studio extends StatefulWidget {
  final _BrowseState owner;
  const _Studio(this.owner);
  @override
  State<_Studio> createState() => _StudioState();
}

class _StudioState extends State<_Studio> {
  _BrowseState get o => widget.owner;
  AudioPlayer get p => o.p;
  PlaybackOptions get tools => o.options;
  int tab = 0;
  List? eq;
  String? issue;
  bool pending = false;

  void error(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> equalize([Map<String, Object>? data]) async {
    if (pending) return;
    pending = true;
    try {
      final values = await playbackChannel.invokeListMethod<dynamic>(
        'equalizer',
        data,
      );
      if (mounted) {
        setState(() {
          eq = values;
          issue = null;
        });
      }
    } on PlatformException catch (e) {
      if (mounted) setState(() => issue = e.message ?? '均衡器不可用');
    } finally {
      pending = false;
    }
  }

  Future<void> save(String id, ({int a, int b}) c, bool remove) async {
    try {
      await o.listening.clip(id, c, remove: remove);
      if (mounted) setState(() {});
    } on DatabaseException {
      error('无法保存片段，请检查手机存储');
    }
  }

  Widget mixer() {
    final v = eq;
    if (issue != null) {
      return Center(
        child: TextButton(
          onPressed: () => equalize(),
          child: Text('$issue · 重试'),
        ),
      );
    }
    if (v == null) return const Center(child: CircularProgressIndicator());
    final bands = v[3] as List, presets = v[4] as List;
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        SwitchListTile(
          title: const Text('均衡器'),
          subtitle: Text('当前音频会话 · ${bands.length} 个频段'),
          value: v[0],
          onChanged: (x) => equalize({'enabled': x}),
        ),
        Wrap(
          spacing: 8,
          children: [
            for (int i = -1; i < presets.length; i++)
              ActionChip(
                label: Text(i < 0 ? '平直' : presets[i]),
                onPressed: () => equalize({'preset': i}),
              ),
          ],
        ),
        for (final (i, band) in bands.indexed)
          Row(
            children: [
              SizedBox(width: 76, child: Text('${band[0]} Hz')),
              Expanded(
                child: Slider(
                  min: v[1].toDouble(),
                  max: v[2].toDouble(),
                  value: band[1].toDouble(),
                  onChanged: (x) => equalize({'band': i, 'gain': x.round()}),
                  onChangeEnd: (x) async {
                    while (pending && mounted) {
                      await Future<void>.delayed(
                        const Duration(milliseconds: 30),
                      );
                    }
                    if (mounted) await equalize({'band': i, 'gain': x.round()});
                  },
                ),
              ),
              Text('${(band[1] / 100).toStringAsFixed(1)} dB'),
            ],
          ),
      ],
    );
  }

  Widget queue(int current) {
    final list = p.sequence;
    return ReorderableListView.builder(
      itemCount: list.length,
      buildDefaultDragHandles: false,
      onReorderItem: (from, to) => o.editQueue(from, to),
      itemBuilder: (ctx, i) {
        final m = list[i].tag as MediaItem;
        return ListTile(
          key: ValueKey(m.id),
          selected: current == i,
          leading: ReorderableDragStartListener(
            index: i,
            child: const Padding(
              padding: EdgeInsets.all(8),
              child: Icon(Icons.drag_handle),
            ),
          ),
          title: translated(
            o.translations,
            safeMode.value ? m.title : localTitles[m.id] ?? m.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text('${current == i ? "当前 · " : ""}第 ${i + 1} 首'),
          onTap: () => o.jump(i),
          trailing: IconButton(
            tooltip: '移出队列',
            onPressed: current == i ? null : () => o.editQueue(i, null),
            icon: const Icon(Icons.remove_circle_outline),
          ),
        );
      },
    );
  }

  Widget now(int i) {
    final m = p.sequence[i].tag as MediaItem;
    final id = o.keys[i];
    final marks = o.listening.clips[id];
    final content = <Widget>[
      translated(
        o.translations,
        safeMode.value ? m.title : localTitles[m.id] ?? m.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      const SizedBox(height: 12),
      WaveGestures(
        step: o.step,
        jump: (delta) => skipSeconds(p, delta, () => o.checkpoint(seek: true)),
        child: const _Wave(),
      ),
      Column(
        children: [
          const Center(child: Text('实时波形 · 最近 6 秒')),
          ValueListenableBuilder<String>(
            valueListenable: o.telemetry,
            builder: (context, value, _) => Text(
              value,
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
      Wrap(
        alignment: WrapAlignment.center,
        children: [
          IconButton(
            tooltip: '顺序播放',
            isSelected: p.loopMode == LoopMode.off && !p.shuffleModeEnabled,
            onPressed: () => modes(LoopMode.off, false),
            icon: const Icon(Icons.arrow_forward),
          ),
          IconButton(
            tooltip: '单曲循环',
            isSelected: p.loopMode == LoopMode.one,
            onPressed: () => modes(LoopMode.one, false),
            icon: const Icon(Icons.repeat_one),
          ),
          IconButton(
            tooltip: '列表循环',
            isSelected: p.loopMode == LoopMode.all && !p.shuffleModeEnabled,
            onPressed: () => modes(LoopMode.all, false),
            icon: const Icon(Icons.repeat),
          ),
          IconButton(
            tooltip: '随机播放',
            isSelected: p.shuffleModeEnabled,
            onPressed: () => modes(LoopMode.all, true),
            icon: const Icon(Icons.shuffle),
          ),
        ],
      ),
      const Divider(),
      Wrap(
        spacing: 6,
        children: [
          ActionChip(
            label: Text(tools.a == null ? '设为 A' : 'A ${stamp(tools.a!)}'),
            onPressed: tools.markA,
          ),
          ActionChip(
            label: Text(tools.b == null ? '设为 B' : 'B ${stamp(tools.b!)}'),
            onPressed: tools.a == null || tools.b != null ? null : tools.markB,
          ),
          if (tools.a != null)
            TextButton(onPressed: tools.clear, child: const Text('清除循环')),
        ],
      ),
      if (tools.hint != null) Text(tools.hint!),
      Row(
        children: [
          const Expanded(child: Text('本曲片段')),
          TextButton.icon(
            onPressed: tools.b == null
                ? null
                : () => save(id, (a: tools.a!, b: tools.b!), false),
            icon: const Icon(Icons.bookmark_add_outlined),
            label: const Text('收藏 A-B'),
          ),
        ],
      ),
      if (marks == null || marks.isEmpty) const Text('标记 A、B 两点后即可收藏。'),
      if (marks != null)
        for (final c in marks)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.repeat),
            title: Text('${stamp(c.a)} – ${stamp(c.b)}'),
            onTap: () async {
              await tools.repeat(c.a, c.b);
              if (mounted &&
                  tools.hint == null &&
                  p.currentIndex == i &&
                  !p.playing) {
                unawaited(p.play());
              }
            },
            trailing: IconButton(
              tooltip: '删除片段',
              onPressed: () => save(id, c, true),
              icon: const Icon(Icons.delete_outline),
            ),
          ),
    ];
    const pad = EdgeInsets.symmetric(horizontal: 20, vertical: 12);
    return LayoutBuilder(
      builder: (_, box) {
        if (box.maxWidth < 680) {
          return ListView(padding: pad, children: content);
        }
        return Row(
          children: [
            Expanded(
              child: ListView(padding: pad, children: content.take(4).toList()),
            ),
            const VerticalDivider(),
            Expanded(
              child: ListView(padding: pad, children: content.skip(4).toList()),
            ),
          ],
        );
      },
    );
  }

  Future<void> modes(LoopMode mode, bool shuffled) async {
    await tools.clear();
    if (shuffled) await p.shuffle();
    await p.setShuffleModeEnabled(shuffled);
    await p.setLoopMode(mode);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([tools, safeMode, appearance]),
    builder: (_, child) => StreamBuilder(
      stream: p.sequenceStateStream,
      builder: (_, state) {
        final i = p.currentIndex;
        final page = safeMode.value && tab == 3 ? 0 : tab;
        return Scaffold(
          appBar: AppBar(
            title: Text(['正在播放', '播放队列', '均衡器', '字幕'][page]),
            actions: [
              for (final (n, icon) in [
                Icons.graphic_eq,
                Icons.queue_music,
                Icons.tune,
                if (!safeMode.value) Icons.subtitles,
              ].indexed)
                IconButton(
                  tooltip: ['正在播放', '播放队列', '均衡器', '字幕'][n],
                  isSelected: page == n,
                  onPressed: () {
                    setState(() => tab = n);
                    if (n == 2) equalize();
                  },
                  icon: Icon(icon),
                ),
            ],
          ),
          body: SafeArea(
            child: i == null || i >= o.keys.length || i >= p.sequence.length
                ? const SizedBox.shrink()
                : page == 3
                ? i >= o.queuedTracks.length
                      ? const Center(child: Text('离线队列没有字幕文件'))
                      : CaptionView(
                          o.queuedTracks[i],
                          o.widget.lib,
                          o.offlineQueue ? o.offlineText : o.translations,
                          p.positionStream,
                          (time) async {
                            await p.seek(time);
                            o.checkpoint(seek: true);
                          },
                          initial: p.position,
                          key: ObjectKey(o.queuedTracks[i]),
                        )
                : page == 0
                ? now(i)
                : page == 1
                ? queue(i)
                : mixer(),
          ),
          bottomNavigationBar: Controls(
            p,
            o.step,
            () => o.checkpoint(seek: true),
            tools,
          ),
        );
      },
    ),
  );
}

class _Wave extends StatefulWidget {
  const _Wave();
  @override
  State<_Wave> createState() => _WaveState();
}

class _WaveState extends State<_Wave> {
  late final Timer timer;
  List<int> samples = const [];
  bool busy = false;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(milliseconds: 120), (_) async {
      if (busy) return;
      busy = true;
      try {
        final data = await playbackChannel.invokeListMethod<int>('wave');
        if (mounted && data != null) setState(() => samples = data);
      } on PlatformException {
        timer.cancel();
      } finally {
        busy = false;
      }
    });
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
    height: 108,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(20),
    ),
    padding: const EdgeInsets.all(12),
    child: CustomPaint(
      painter: _Peaks(samples, Theme.of(context).colorScheme.primary),
    ),
  );
}

class _Peaks extends CustomPainter {
  final List<int> values;
  final Color color;
  _Peaks(this.values, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final step = size.width / values.length;
    final paint = Paint()
      ..color = color
      ..strokeWidth = step * .68
      ..strokeCap = StrokeCap.round;
    for (final (i, v) in values.indexed) {
      final x = (i + .5) * step,
          h = (v / 32768).clamp(0.0, 1.0) * size.height * .49;
      canvas.drawLine(
        Offset(x, size.height / 2 - h),
        Offset(x, size.height / 2 + h),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_Peaks old) => values != old.values || color != old.color;
}
