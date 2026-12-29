// ignore_for_file: file_names
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../screens/music-library.dart';
import 'floating-player.dart';
import '../utils/interface-style.dart';

class BrowserTabs extends StatefulWidget {
  const BrowserTabs({required this.home, super.key});
  final WidgetBuilder home;
  @override
  State<BrowserTabs> createState() => _TabsState();
}

class _TabsState extends State<BrowserTabs> with TickerProviderStateMixin {
  final pages = <int>[1];
  int next = 2;
  late TabController controller;
  @override
  void initState() {
    super.initState();
    reset(0);
    HardwareKeyboard.instance.addHandler(shortcut);
  }

  void reset(int index) {
    controller = TabController(
      length: pages.length,
      vsync: this,
      initialIndex: index,
    )..addListener(changed);
  }

  void changed() {
    setState(() {});
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(shortcut);
    controller.dispose();
    super.dispose();
  }

  bool shortcut(KeyEvent event) {
    final kb = HardwareKeyboard.instance;
    if (event is! KeyDownEvent ||
        !kb.isControlPressed ||
        kb.isAltPressed ||
        kb.isShiftPressed ||
        ModalRoute.of(context)?.isCurrent != true)
      return false;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.keyT:
        open();
      case LogicalKeyboardKey.keyW:
        close(controller.index);
      case LogicalKeyboardKey.tab:
        select((controller.index + 1) % pages.length);
      default:
        return false;
    }
    return true;
  }

  void select(int index) {
    controller.animateTo(index, duration: Duration.zero);
  }

  void open([bool local = false]) {
    if (local && pages.contains(0)) {
      select(pages.indexOf(0));
      return;
    }
    setState(() {
      pages.add(local ? 0 : next++);
      controller.dispose();
      reset(pages.length - 1);
    });
  }

  void close(int i) {
    if (pages.length == 1) return;
    final active = controller.index;
    setState(() {
      pages.removeAt(i);
      controller.dispose();
      reset(i < active ? active - 1 : active.clamp(0, pages.length - 1));
    });
  }

  @override
  Widget build(BuildContext context) {
    PlayerWindow.style = InterfaceStyle.of(context);
    PlayerWindow.dark = Theme.of(context).brightness == Brightness.dark;
    final active = controller.index;
    return FocusTraversalGroup(
      child: Focus(
        autofocus: true,
        child: Material(
          child: Column(
            children: [
              SizedBox(
                height: 44,
                child: Row(
                  children: [
                    Expanded(
                      child: TabBar(
                        controller: controller,
                        isScrollable: true,
                        tabAlignment: TabAlignment.start,
                        labelPadding: const EdgeInsets.only(left: 14, right: 4),
                        tabs: [
                          for (final (i, id) in pages.indexed)
                            Tab(
                              height: 42,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(id == 0 ? '本地音频库' : '浏览 $id'),
                                  if (pages.length > 1)
                                    IconButton(
                                      tooltip: '关闭标签页 (Ctrl+W)',
                                      iconSize: 16,
                                      onPressed: () => close(i),
                                      icon: const Icon(Icons.close),
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '新建标签页 (Ctrl+T)',
                      onPressed: () => open(),
                      icon: const Icon(Icons.add),
                    ),
                    IconButton(
                      tooltip: '本地音频库与全文搜索',
                      onPressed: () => open(true),
                      icon: const Icon(Icons.library_music_outlined),
                    ),
                    IconButton(
                      tooltip: '悬浮播放器',
                      onPressed: () async {
                        try {
                          await PlayerWindow.open();
                        } on Exception {
                          if (context.mounted)
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('无法打开悬浮播放器')),
                            );
                        }
                      },
                      icon: const Icon(Icons.picture_in_picture_alt_outlined),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: IndexedStack(
                  index: active,
                  children: [
                    for (final (i, id) in pages.indexed)
                      TickerMode(
                        key: ValueKey(id),
                        enabled: active == i,
                        child: ExcludeFocus(
                          excluding: active != i,
                          child: Navigator(
                            onGenerateRoute: (settings) => MaterialPageRoute(
                              settings: settings,
                              builder: id == 0
                                  ? (_) => const MusicLibrary()
                                  : widget.home,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
