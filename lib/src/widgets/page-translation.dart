import 'dart:async';
import 'dart:collection';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/translation_service.dart';
import '../providers/settings_provider.dart';
import '../providers/locale_provider.dart';
import 'shield.dart';

enum PageLanguage {
  original('关闭翻译'),
  translated('仅显示译文'),
  both('原文和译文');

  const PageLanguage(this.label);
  final String label;
}

// 仅本次运行有效，避免下次启动时自动发送页面内容。
final pageLanguageProvider = StateProvider((ref) => PageLanguage.original);
final pageTranslatorProvider = Provider<Future<String> Function(String)>((ref) {
  ref.watch(translationSourceProvider);
  ref.watch(translationLanguagePreferencesProvider);
  ref.watch(localeProvider);
  return (text) => TranslationService().translate(text);
});

// 限制同时发出的请求。已滚出页面或重新被遮挡的内容在排队结束时跳过。
class _Queue {
  int active = 0;
  final waiting = Queue<Completer<void>>();
  Future<String> run(Future<String> Function() job) async {
    if (active >= 3) {
      final slot = Completer<void>();
      waiting.add(slot);
      await slot.future;
    } else {
      active++;
    }
    try {
      return await job();
    } finally {
      if (waiting.isNotEmpty) {
        waiting.removeFirst().complete();
      } else {
        active--;
      }
    }
  }
}

final _queue = Provider((ref) => _Queue());
final _result = FutureProvider.autoDispose.family<String, String>((
  ref,
  text,
) async {
  final translate = ref.watch(pageTranslatorProvider);
  final queue = ref.read(_queue);
  var disposed = false;
  ref.onDispose(() => disposed = true);
  await Future<void>.delayed(const Duration(milliseconds: 120));
  if (disposed) return text;
  return queue.run(() async {
    if (disposed ||
        ref.read(pageLanguageProvider) == PageLanguage.original ||
        ref.read(maskNamesProvider)) {
      return text;
    }
    return translate(text);
  });
});

final _words = RegExp(r'[\p{L}]', unicode: true);
final _suffix = RegExp(r'\.[a-zA-Z0-9]{1,6}$');
String pageLabel(
  WidgetRef ref,
  String original, {
  bool file = false,
  String? local,
  String separator = '\n',
}) {
  final mode = ref.watch(pageLanguageProvider);
  if (mode == PageLanguage.original || ref.watch(maskNamesProvider)) {
    return original;
  }
  final ext = file ? _suffix.firstMatch(original)?.group(0) ?? '' : '';
  final source = original.substring(0, original.length - ext.length).trim();
  if (!_words.hasMatch(source)) return original;
  final translated = (local ?? ref.watch(_result(source)).asData?.value)
      ?.trim();
  if (translated == null || translated.isEmpty || translated == source) {
    return original;
  }
  final output = translated + ext;
  return mode == PageLanguage.both ? original + separator + output : output;
}

// 首页用 IndexedStack 保留其他标签页，避免隐藏页面一起翻译。
class PageTranslationTab extends InheritedWidget {
  const PageTranslationTab({
    super.key,
    required this.active,
    required super.child,
  });
  final bool active;
  @override
  bool updateShouldNotify(PageTranslationTab oldWidget) =>
      oldWidget.active != active;
}

class PageText extends StatelessWidget {
  const PageText(
    this.text, {
    super.key,
    this.maxLines,
    this.style,
    this.overflow,
    this.textAlign,
    this.file = false,
    this.local,
    this.compact = false,
  });
  final String text;
  final String? local;
  final bool file, compact;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;
  @override
  Widget build(BuildContext context) {
    Widget line(String value, {int? limit}) => Text(
      value,
      style: style,
      maxLines: limit ?? maxLines,
      overflow: overflow,
      textAlign: textAlign,
    );
    if (context.getInheritedWidgetOfExactType<UncontrolledProviderScope>() ==
            null ||
        context
                .dependOnInheritedWidgetOfExactType<PageTranslationTab>()
                ?.active ==
            false) {
      return line(local ?? text);
    }
    return Consumer(
      builder: (context, ref, _) {
        if (ref.watch(pageLanguageProvider) == PageLanguage.original) {
          return line(local ?? text);
        }
        final value = pageLabel(
          ref,
          text,
          file: file,
          local: local,
          separator: compact ? ' · ' : '\n',
        );
        if (maxLines != null && value.startsWith('$text\n') && !compact) {
          final limit = (maxLines! / 2).ceil();
          if (maxLines == 1) {
            return Tooltip(
              message: value,
              child: Row(
                children: [
                  Flexible(child: line(text)),
                  const Text(' · '),
                  Flexible(child: line(value.substring(text.length + 1))),
                ],
              ),
            );
          }
          return Tooltip(
            message: value,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: textAlign == TextAlign.center
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
                line(text, limit: limit),
                line(value.substring(text.length + 1), limit: limit),
              ],
            ),
          );
        }
        return line(value);
      },
    );
  }
}

class PageTranslationButton extends ConsumerWidget {
  const PageTranslationButton({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(pageLanguageProvider);
    final active = mode != PageLanguage.original;
    final colors = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: 40,
      child: PopupMenuButton<PageLanguage>(
        tooltip: '页面翻译 · ${mode.label}',
        padding: EdgeInsets.zero,
        icon: Icon(
          Icons.translate,
          color: active ? colors.primary : null,
          size: 21,
        ),
        initialValue: mode,
        onSelected: (v) => ref.read(pageLanguageProvider.notifier).state = v,
        itemBuilder: (_) => [
          PopupMenuItem<PageLanguage>(
            enabled: false,
            child: Text(
              ref.read(maskNamesProvider)
                  ? '页面翻译 · 已隐藏的名称不翻译'
                  : '页面翻译 · 使用已设置的翻译服务',
            ),
          ),
          for (final v in PageLanguage.values)
            CheckedPopupMenuItem(
              value: v,
              checked: v == mode,
              child: Text(v.label),
            ),
        ],
      ),
    );
  }
}
