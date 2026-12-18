import 'package:flutter/material.dart';
import '../utils/interface-style.dart';
import 'style-surfaces.dart';

class StyleGallery extends StatelessWidget {
  const StyleGallery({
    super.key,
    required this.selected,
    required this.onChanged,
  });
  final InterfaceStyle selected;
  final ValueChanged<InterfaceStyle> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final classic = selected == InterfaceStyle.original;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text('界面风格', style: theme.textTheme.titleLarge)),
            if (classic)
              const Text('当前使用原版')
            else
              TextButton.icon(
                onPressed: () => onChanged(InterfaceStyle.original),
                icon: const Icon(Icons.undo, size: 18),
                label: const Text('切回原版'),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '点击预览卡立即应用。六套风格均支持明暗模式，原版配色会保留。',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, constraints) {
            final cols = constraints.maxWidth >= 810
                ? 3
                : constraints.maxWidth >= 512
                ? 2
                : 1;
            final width = (constraints.maxWidth - (cols - 1) * 14) / cols;
            return Wrap(
              spacing: 14,
              runSpacing: 14,
              children: [
                for (final style in InterfaceStyle.values.skip(1))
                  SizedBox(
                    width: width,
                    child: _Sample(
                      style: style,
                      selected: style == selected,
                      onTap: () => onChanged(style),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _Sample extends StatelessWidget {
  const _Sample({
    required this.style,
    required this.selected,
    required this.onTap,
  });
  final InterfaceStyle style;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final dark = base.brightness == Brightness.dark;
    final c = style.palette(dark);
    final outline = selected
        ? base.colorScheme.primary
        : base.colorScheme.outlineVariant;
    final caption = switch (style) {
      InterfaceStyle.minimal => '细线  /  留白',
      InterfaceStyle.swiss => '网格  /  强对比',
      InterfaceStyle.bauhaus => '原色  /  几何',
      InterfaceStyle.analog => '暖铜  /  浮雕',
      InterfaceStyle.industrial => '仪表  /  等宽',
      InterfaceStyle.pixel => '点阵  /  硬阴影',
      _ => '',
    };
    return Semantics(
      button: true,
      selected: selected,
      label: style.label,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: base.colorScheme.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: outline, width: selected ? 2.5 : 1),
        ),
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 112,
                color: c.surfaceContainerLowest,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: DecoratedBox(
                  decoration: stripDecoration(style, c),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 14,
                    ),
                    child: Row(
                      children: [
                        StyleMark(style, c, size: 38),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              FractionallySizedBox(
                                widthFactor: .76,
                                child: Container(
                                  height: style == InterfaceStyle.swiss ? 8 : 5,
                                  color: c.onSurface,
                                ),
                              ),
                              const SizedBox(height: 6),
                              FractionallySizedBox(
                                widthFactor: .45,
                                child: Container(
                                  height: 3,
                                  color: c.outlineVariant,
                                ),
                              ),
                              const SizedBox(height: 10),
                              LinearProgressIndicator(
                                value: .58,
                                backgroundColor: c.outlineVariant,
                                color: c.primary,
                                minHeight: style == InterfaceStyle.pixel
                                    ? 6
                                    : 3,
                                borderRadius: BorderRadius.circular(
                                  style.radius,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Container(
                          width: 31,
                          height: 31,
                          decoration: playDecoration(style, c),
                          child: Icon(
                            Icons.play_arrow_rounded,
                            size: 20,
                            color: c.onPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(style.label, style: base.textTheme.titleMedium),
                          const SizedBox(height: 2),
                          Text(
                            caption,
                            style: base.textTheme.bodySmall?.copyWith(
                              color: base.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      selected
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      size: 20,
                      color: selected ? outline : base.colorScheme.outline,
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
