import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'palette.dart';
import 'privacy.dart';

final appearance = Appearance();
const buttonNames = ['播放选项', '上一首', '播放或暂停', '下一首', '后退 10 秒', '前进 10 秒'];
const buttonIcons = [
  Icons.tune,
  Icons.skip_previous,
  Icons.play_arrow,
  Icons.skip_next,
  Icons.replay_10,
  Icons.forward_10,
];

class Appearance extends ChangeNotifier {
  Database? _db;
  bool available = false, saveError = false;
  int style = 1, mode = 0, layout = 0, font = 0, ink = 0, back = 0;
  double size = 22;
  bool dynamicColors = false, swipe = true, tap = true, tags = true;
  List<int> order = [0, 1, 2, 3, 4, 5];
  Set<int> hidden = {4, 5};
  Map<String, dynamic> get values => {
    'style': style,
    'mode': mode,
    'layout': layout,
    'font': font,
    'ink': ink,
    'back': back,
    'size': size,
    'dynamic': dynamicColors,
    'swipe': swipe,
    'tap': tap,
    'tags': tags,
    'order': order,
    'hidden': hidden.toList(),
  };
  void restore(Map data) {
    int pick(String k, int length, [int fallback = 0]) {
      final n = data[k];
      return n is int && n >= 0 && n < length ? n : fallback;
    }

    style = pick('style', 7, 1);
    mode = pick('mode', 4);
    layout = pick('layout', 3);
    font = pick('font', 3);
    ink = pick('ink', 4);
    back = pick('back', 4);
    size = data['size'] is num
        ? (data['size'] as num).clamp(14, 36).toDouble()
        : 22;
    dynamicColors = data['dynamic'] == true;
    swipe = data['swipe'] != false;
    tap = data['tap'] != false;
    tags = data['tags'] != false;
    final buttons = List.generate(buttonNames.length, (i) => i);
    Iterable<int> valid(String k, List<int> fallback) => data[k] is List
        ? (data[k] as List).whereType<int>().where(buttons.contains)
        : fallback;
    order = {...valid('order', []), ...buttons}.toList();
    hidden = valid('hidden', [4, 5]).toSet()..remove(2);
  }

  Future<void> open([String name = 'appearance.db']) async {
    try {
      _db = await openDatabase(
        name,
        version: 1,
        onCreate: (db, _) => db.execute(
          'CREATE TABLE settings(id INTEGER PRIMARY KEY, data TEXT NOT NULL)',
        ),
      );
      final rows = await _db!.query('settings', where: 'id=1');
      if (rows.isNotEmpty) restore(jsonDecode(rows.first['data'] as String));
    } on DatabaseException {
      saveError = true;
    } on FormatException {
      saveError = true;
    }
  }

  Future<void> change(VoidCallback fn) async {
    fn();
    notifyListeners();
    try {
      await _db?.insert('settings', {
        'id': 1,
        'data': jsonEncode(values),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    } on DatabaseException {
      saveError = true;
      notifyListeners();
    }
  }

  ThemeData theme(bool dark, [ColorScheme? system]) {
    final selected = InterfaceStyle.values[style];
    final colors = dynamicColors ? system : null;
    final scheme =
        colors ??
        (style == 0
            ? ColorScheme.fromSeed(
                seedColor: const Color(0xff006957),
                brightness: dark ? Brightness.dark : Brightness.light,
              )
            : selected.palette(dark));
    final base = selected.apply(
      ThemeData(colorScheme: scheme, useMaterial3: true),
      colors: scheme,
    );
    if (mode != 3 || !dark) return base;
    return base.copyWith(
      scaffoldBackgroundColor: Colors.black,
      canvasColor: Colors.black,
      appBarTheme: base.appBarTheme.copyWith(backgroundColor: Colors.black),
      colorScheme: scheme.copyWith(
        surface: Colors.black,
        surfaceContainerLowest: Colors.black,
      ),
    );
  }

  TextStyle caption(BuildContext context) {
    final bg = [
      null,
      Colors.black,
      const Color(0xfffaf3dd),
      const Color(0xff12243a),
    ][back];
    final fg = [
      back == 2
          ? Colors.black
          : back == 0
          ? Theme.of(context).colorScheme.onSurface
          : Colors.white,
      Colors.white,
      const Color(0xffffda68),
      const Color(0xff88ffe1),
    ][ink];
    return TextStyle(
      fontFamily: ['sans-serif', 'serif', 'monospace'][font],
      fontSize: size,
      height: 1.36,
      color: fg,
      backgroundColor: ink != 0 && (back == 0 || back == 2) ? Colors.black : bg,
    );
  }
}

class PersonalApp extends StatelessWidget {
  final Widget home;
  final GlobalKey<ScaffoldMessengerState>? messenger;
  const PersonalApp(this.home, {super.key, this.messenger});
  @override
  Widget build(BuildContext context) => DynamicColorBuilder(
    builder: (light, dark) {
      appearance.available = light != null && dark != null;
      return ListenableBuilder(
        listenable: appearance,
        builder: (_, child) => MaterialApp(
          title: 'KiloGuard',
          scaffoldMessengerKey: messenger,
          debugShowCheckedModeBanner: false,
          theme: appearance.theme(false, light),
          darkTheme: appearance.theme(true, dark),
          themeMode: [
            ThemeMode.system,
            ThemeMode.light,
            ThemeMode.dark,
            ThemeMode.dark,
          ][appearance.mode],
          themeAnimationDuration: Duration.zero,
          builder: (_, child) => PrivacyGate(child!),
          home: home,
        ),
      );
    },
  );
}

class PersonalButton extends StatelessWidget {
  final Widget? backup;
  const PersonalButton({super.key, this.backup});
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: '个性化',
    icon: const Icon(Icons.palette_outlined),
    onPressed: () => Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PersonalPage(backup: backup)),
    ),
  );
}

class PersonalPage extends StatelessWidget {
  final Widget? backup;
  const PersonalPage({super.key, this.backup});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: appearance,
    builder: (context, _) {
      final a = appearance;
      final c = Theme.of(context).colorScheme;
      Widget section(String name, List<Widget> children) => Card(
        margin: const EdgeInsets.only(bottom: 14),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                name,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: c.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 10),
              ...children,
            ],
          ),
        ),
      );
      Widget choices(List<String> names, int value, ValueChanged<int> set) =>
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final (i, label) in names.indexed)
                ChoiceChip(
                  label: Text(label),
                  selected: value == i,
                  onSelected: (_) => a.change(() => set(i)),
                ),
            ],
          );
      Widget toggle(
        String title,
        bool value,
        ValueChanged<bool> set, {
        String? note,
      }) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: note == null ? null : Text(note),
        value: value,
        onChanged: (v) => a.change(() => set(v)),
      );
      final theme = section('外观', [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.shield_outlined),
          title: const Text('安全与隐私'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const PrivacyPage()),
          ),
        ),
        ?backup,
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final s in InterfaceStyle.values)
              ChoiceChip(
                selected: a.style == s.index,
                showCheckmark: false,
                avatar: CircleAvatar(
                  backgroundColor: s == InterfaceStyle.original
                      ? const Color(0xff006957)
                      : s
                            .palette(
                              Theme.of(context).brightness == Brightness.dark,
                            )
                            .primary,
                ),
                label: Text(s.label),
                onSelected: (_) => a.change(() => a.style = s.index),
              ),
          ],
        ),
        const Divider(height: 26),
        choices(['跟随系统', '浅色', '深色', '纯黑'], a.mode, (v) => a.mode = v),
        toggle(
          'Material You 动态取色',
          a.dynamicColors,
          (v) => a.dynamicColors = v,
          note: a.available ? '采用系统配色，保留主题形状与字体' : '当前未获取到系统配色，将使用主题原色',
        ),
      ]);
      final home = section('作品首页', [
        choices(['标准列表', '紧凑列表', '卡片'], a.layout, (v) => a.layout = v),
        toggle('显示标签', a.tags, (v) => a.tags = v, note: '安全模式始终使用无标签列表'),
      ]);
      final subtitles = section('字幕样式', [
        Center(child: Text('夜风轻轻吹过', style: a.caption(context))),
        Slider(
          value: a.size,
          min: 14,
          max: 36,
          divisions: 11,
          label: a.size.round().toString(),
          onChanged: (v) => a.change(() => a.size = v),
        ),
        Text('字号 ${a.size.round()} · 字体'),
        choices(['默认', '衬线', '等宽'], a.font, (v) => a.font = v),
        const SizedBox(height: 10),
        const Text('文字颜色'),
        choices(['自动', '白色', '暖黄', '薄荷'], a.ink, (v) {
          a.ink = v;
          if (v != 0 && a.back == 2) a.back = 1;
        }),
        const SizedBox(height: 10),
        const Text('背景'),
        choices(['跟随主题', '黑色', '米色', '深蓝'], a.back, (v) {
          a.back = v;
          if (v == 2) a.ink = 0;
        }),
      ]);
      final gestures = section('波形区手势', [
        toggle('左右滑动切歌', a.swipe, (v) => a.swipe = v, note: '左滑下一首，右滑上一首'),
        toggle('双击跳转', a.tap, (v) => a.tap = v, note: '左侧后退 10 秒，右侧前进 10 秒'),
      ]);
      final buttons = section('播放栏按钮', [
        const Text('拖动右侧手柄调整顺序，勾选要显示的按钮。'),
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          itemCount: a.order.length,
          onReorderItem: (from, to) => a.change(() {
            final value = a.order.removeAt(from);
            a.order.insert(to, value);
          }),
          itemBuilder: (_, i) {
            final n = a.order[i];
            return Row(
              key: ValueKey(n),
              children: [
                Checkbox(
                  value: !a.hidden.contains(n),
                  onChanged: n == 2
                      ? null
                      : (v) => a.change(() {
                          if (v == true) {
                            a.hidden.remove(n);
                          } else {
                            a.hidden.add(n);
                          }
                        }),
                ),
                Icon(buttonIcons[n]),
                const SizedBox(width: 8),
                Expanded(child: Text(buttonNames[n])),
                ReorderableDragStartListener(
                  index: i,
                  child: const Padding(
                    padding: EdgeInsets.all(10),
                    child: Icon(Icons.drag_handle),
                  ),
                ),
              ],
            );
          },
        ),
      ]);
      return Scaffold(
        appBar: AppBar(
          title: const Text('个性化'),
          actions: [
            TextButton(
              onPressed: () => a.change(() => a.restore({})),
              child: const Text('恢复默认'),
            ),
          ],
        ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (_, box) => SingleChildScrollView(
              padding: const EdgeInsets.all(14),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1060),
                  child: Column(
                    children: [
                      if (a.saveError) const Text('本机设置保存失败，重启后可能丢失'),
                      if (box.maxWidth >= 760)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(children: [theme, home, gestures]),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(children: [buttons, subtitles]),
                            ),
                          ],
                        )
                      else ...[
                        theme,
                        home,
                        buttons,
                        gestures,
                        subtitles,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class WaveGestures extends StatefulWidget {
  final Widget child;
  final ValueChanged<int> step, jump;
  const WaveGestures({
    super.key,
    required this.child,
    required this.step,
    required this.jump,
  });
  @override
  State<WaveGestures> createState() => _WaveGesturesState();
}

class _WaveGesturesState extends State<WaveGestures> {
  double x = 0, travel = 0;
  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onDoubleTapDown: appearance.tap ? (e) => x = e.localPosition.dx : null,
    onDoubleTap: appearance.tap
        ? () => widget.jump(x < context.size!.width / 2 ? -10 : 10)
        : null,
    onHorizontalDragStart: appearance.swipe ? (_) => travel = 0 : null,
    onHorizontalDragUpdate: appearance.swipe
        ? (d) => travel += d.delta.dx
        : null,
    onHorizontalDragEnd: appearance.swipe
        ? (e) {
            if (travel.abs() >= 48) {
              widget.step(travel < 0 ? 1 : -1);
            }
          }
        : null,
    child: widget.child,
  );
}
