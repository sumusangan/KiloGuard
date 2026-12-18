import 'work-facts.dart';
import 'page-translation.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import '../providers/settings_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/work.dart';
import 'privacy_blur_cover.dart';
import 'tag_chip.dart';
import 'style-surfaces.dart';

// 仅在当前防社死会话中展示原名，改键、关闭或重启时恢复隐藏。
final revealNamesProvider = StateProvider<bool>((ref) {
  ref.watch(privacyModeSettingsProvider.select((s) => (s.enabled, s.nameKey)));
  return false;
});

final maskNamesProvider = Provider<bool>(
  (ref) => ref.watch(hideCoversProvider) && !ref.watch(revealNamesProvider),
);

class NameShortcuts extends ConsumerWidget {
  const NameShortcuts({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = ref.watch(privacyModeSettingsProvider.select((s) => s.nameKey));
    final enabled = ref.watch(hideCoversProvider);
    const keys = [
      LogicalKeyboardKey.f1,
      LogicalKeyboardKey.f2,
      LogicalKeyboardKey.f3,
      LogicalKeyboardKey.f4,
      LogicalKeyboardKey.f5,
      LogicalKeyboardKey.f6,
      LogicalKeyboardKey.f7,
      LogicalKeyboardKey.f8,
      LogicalKeyboardKey.f9,
      LogicalKeyboardKey.f10,
      LogicalKeyboardKey.f11,
    ];
    return CallbackShortcuts(
      bindings: {
        if (enabled && key != 0)
          SingleActivator(keys[key - 1], includeRepeats: false): () {
            ref.read(revealNamesProvider.notifier).update((v) => !v);
          },
      },
      child: child,
    );
  }
}

String numberFile(String title) {
  var value = 0;
  for (final c in title.codeUnits) {
    value = (value * 31 + c) & 0x7fffffff;
  }
  return '文件 ${(value % 1000000).toString().padLeft(6, '0')}';
}

class ShieldLabel extends ConsumerWidget {
  const ShieldLabel(
    this.name, {
    super.key,
    this.label,
    this.style,
    this.maxLines,
    this.overflow,
    this.textAlign,
  });
  final String name;
  final String? label;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hide = ref.watch(maskNamesProvider);
    final text = Text(
      hide ? label ?? numberFile(name) : name,
      style: style,
      maxLines: maxLines,
      overflow: overflow,
      textAlign: textAlign,
    );
    return hide ? Peek(name, child: text) : PageText(name, file: true,
        style: style, maxLines: maxLines, overflow: overflow, textAlign: textAlign);
  }
}

Widget? revealedWorkTags(List<Tag>? tags) {
  if (tags == null || tags.isEmpty) return null;
  return Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [for (final tag in tags) TagChip(tag: tag, fontSize: 12)],
    ),
  );
}

String workPeekInfo(Work work) => [
  work.title,
  if (work.name != null) work.name!,
  if (work.vas != null) work.vas!.map((v) => v.name).join('、'),
  if (work.tags != null) work.tags!.map((v) => v.name).join(' · '),
].where((s) => s.isNotEmpty).join('\n');

class WorkNumber extends ConsumerWidget {
  const WorkNumber(
    this.work, {
    super.key,
    this.onTap,
    this.onLongPress,
    this.trailing,
  });
  final Work work;
  final VoidCallback? onTap, onLongPress;
  final Widget? trailing;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reveal = ref.watch(revealNamesProvider);
    return Peek(
      workPeekInfo(work),
      child: WorkStrip(
        child: ListTile(
          title: reveal ? PageText(work.title) : WorkCode(work.displayId),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            WorkFacts(work),
            if (reveal) ...[?revealedWorkTags(work.tags)],
          ]),
          onTap: onTap,
          onLongPress: onLongPress,
          trailing: trailing,
        ),
      ),
    );
  }
}

class Peek extends StatefulWidget {
  const Peek(this.info, {super.key, required this.child});
  final String info;
  final Widget child;
  @override
  State<Peek> createState() => _PeekState();
}

class _PeekState extends State<Peek> with WidgetsBindingObserver {
  Timer? timer;
  OverlayEntry? overlay;
  int? pointer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  void clear() {
    timer?.cancel();
    pointer = null;
    overlay?.remove();
    overlay?.dispose();
    overlay = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) clear();
  }

  @override
  void didUpdateWidget(Peek old) {
    super.didUpdateWidget(old);
    if (old.info != widget.info) clear();
  }

  @override
  void deactivate() {
    clear();
    super.deactivate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onExit: (_) => clear(),
    child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        if (e.buttons != kSecondaryMouseButton) return;
        clear();
        pointer = e.pointer;
        timer = Timer(const Duration(milliseconds: 450), () {
          if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
          final info = widget.info;
          overlay = OverlayEntry(
            builder: (c) => IgnorePointer(
              child: Center(
                child: Card(
                  elevation: 12,
                  child: Container(
                    padding: const EdgeInsets.all(20),
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.sizeOf(c).width * .7,
                      maxHeight: MediaQuery.sizeOf(c).height * .7,
                    ),
                    child: Text(info, overflow: TextOverflow.fade),
                  ),
                ),
              ),
            ),
          );
          Overlay.of(context, rootOverlay: true).insert(overlay!);
        });
      },
      onPointerUp: (e) {
        if (pointer == e.pointer) clear();
      },
      onPointerCancel: (_) => clear(),
      onPointerMove: (e) {
        if (e.buttons != kSecondaryMouseButton) clear();
      },
      child: widget.child,
    ),
  );
}
