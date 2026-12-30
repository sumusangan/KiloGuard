import 'package:flutter/material.dart';

enum InterfaceStyle {
  original('原版'),
  minimal('极简风格'),
  swiss('瑞士国际主义'),
  bauhaus('包豪斯风格'),
  analog('拟物风'),
  industrial('工业科技风'),
  pixel('像素风格');

  const InterfaceStyle(this.label);
  final String label;

  static InterfaceStyle of(BuildContext context) =>
      Theme.of(context).extension<_Identity>()?.style ?? original;

  double get radius => switch (this) {
    minimal => 18,
    bauhaus => 24,
    analog => 10,
    industrial => 4,
    original => 16,
    _ => 0,
  };

  // 主题色、页面底色、控件表面、正文、强调色。明暗两套独立调色。
  ColorScheme palette(bool dark) {
    final (accent, paper, panel, ink, detail) = switch (this) {
      minimal =>
        dark
            ? (0x85d5bc, 0x141b19, 0x1b2421, 0xe3eee9, 0xc4dbd1)
            : (0x206757, 0xf6f8f7, 0xffffff, 0x192c27, 0x51685f),
      swiss =>
        dark
            ? (0xff6654, 0x141414, 0x1e1e1e, 0xf9f8f5, 0xf9f8f5)
            : (0xd42719, 0xf6f5f1, 0xfffefa, 0x101010, 0x171717),
      bauhaus =>
        dark
            ? (0x93b5ff, 0x171c2a, 0x242b3f, 0xfff6dd, 0xff8162)
            : (0x183faa, 0xf7efdb, 0xfffaec, 0x171e2b, 0xc9351b),
      analog =>
        dark
            ? (0xfac17b, 0x211914, 0x392c22, 0xffedd1, 0xe8ae81)
            : (0x84411f, 0xe4d6bf, 0xf6eddc, 0x3b271b, 0x695136),
      industrial =>
        dark
            ? (0x4be4ef, 0x0a111a, 0x142332, 0xe0f4ff, 0xffad46)
            : (0x006678, 0xe0e9ed, 0xf3f8fa, 0x102636, 0xa74d00),
      pixel =>
        dark
            ? (0xd0aaff, 0x191630, 0x2d2550, 0xf9f1ff, 0x66efc4)
            : (0x6430c0, 0xede6ff, 0xfffaff, 0x231942, 0x00715d),
      original => throw StateError('原版沿用原有颜色方案'),
    };
    Color rgb(int value) => Color(0xff000000 | value);
    final scheme = ColorScheme.fromSeed(
      seedColor: rgb(accent),
      brightness: dark ? Brightness.dark : Brightness.light,
    );
    return scheme.copyWith(
      primary: rgb(accent),
      onPrimary: dark ? const Color(0xff101415) : Colors.white,
      secondary: rgb(detail),
      onSecondary: dark ? Colors.black : Colors.white,
      surface: rgb(panel),
      onSurface: rgb(ink),
      surfaceContainerLowest: rgb(paper),
      surfaceContainer: Color.lerp(rgb(panel), rgb(ink), .05),
      surfaceContainerLow: Color.lerp(rgb(panel), rgb(ink), .025),
      surfaceContainerHigh: Color.lerp(rgb(panel), rgb(ink), .075),
      surfaceContainerHighest: Color.lerp(rgb(panel), rgb(ink), .12),
      primaryContainer: Color.lerp(rgb(panel), rgb(accent), dark ? .25 : .13),
      onPrimaryContainer: rgb(ink),
      secondaryContainer: Color.lerp(rgb(panel), rgb(detail), .14),
      onSecondaryContainer: rgb(ink),
      onSurfaceVariant: Color.lerp(rgb(ink), rgb(panel), .23),
      outlineVariant: Color.lerp(rgb(panel), rgb(ink), .21),
    );
  }

  ThemeData apply(ThemeData base, {ColorScheme? colors}) {
    if (this == original) return base;
    final c = colors ?? palette(base.brightness == Brightness.dark);
    final bold = this == swiss || this == bauhaus || this == pixel;
    final family = switch (this) {
      industrial => 'monospace',
      pixel => 'monospace',
      analog => 'serif',
      minimal => 'sans-serif',
      _ => 'sans-serif',
    };
    final text = base.textTheme.apply(
      fontFamily: family,
      fontFamilyFallback: const ['sans-serif'],
      bodyColor: c.onSurface,
      displayColor: c.onSurface,
    );
    final weight = bold ? FontWeight.w800 : FontWeight.w600;
    final tracking = this == swiss
        ? -.6
        : this == industrial || this == pixel
        ? .7
        : 0.0;
    final side = switch (this) {
      pixel || bauhaus => BorderSide(color: c.onSurface, width: 2),
      industrial || analog => BorderSide(color: c.outlineVariant),
      _ => BorderSide.none,
    };
    final corners = BorderRadius.circular(radius);
    final shape = RoundedRectangleBorder(borderRadius: corners);
    final button = ButtonStyle(
      shape: WidgetStatePropertyAll(shape),
      elevation: WidgetStatePropertyAll(this == analog ? 3 : 0),
    );
    final selected = this == bauhaus ? const Color(0xffffcc38) : c.primary;
    final selectedInk = this == bauhaus ? const Color(0xff111827) : c.onPrimary;
    final rail = this == bauhaus ? const Color(0xff172f78) : c.surface;
    final railInk = this == bauhaus ? Colors.white : c.onSurfaceVariant;
    return base.copyWith(
      extensions: [
        ...base.extensions.values.where((v) => v is! _Identity),
        _Identity(this),
      ],
      colorScheme: c,
      scaffoldBackgroundColor: c.surfaceContainerLowest,
      canvasColor: c.surface,
      cardColor: c.surface,
      dividerColor: c.outlineVariant,
      primaryColor: c.primary,
      textTheme: text.copyWith(
        labelLarge: text.labelLarge?.copyWith(fontWeight: weight),
        bodyLarge: text.bodyLarge?.copyWith(
          fontSize: this == industrial ? 17 : text.bodyLarge?.fontSize,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
        ),
        titleLarge: text.titleLarge?.copyWith(
          fontSize: this == swiss ? 26 : 21,
          fontWeight: weight,
          letterSpacing: tracking,
        ),
        titleMedium: text.titleMedium?.copyWith(
          fontWeight: weight,
          letterSpacing: tracking,
        ),
      ),
      iconTheme: IconThemeData(color: c.onSurface),
      appBarTheme: AppBarThemeData(
        centerTitle: this == analog || this == pixel,
        backgroundColor: c.surface,
        foregroundColor: c.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: this == analog ? 4 : 0,
        scrolledUnderElevation: 1,
        shape: Border(
          bottom: BorderSide(
            color: this == swiss || this == industrial
                ? c.primary
                : this == pixel || this == bauhaus
                ? c.onSurface
                : c.outlineVariant,
            width: this == swiss || this == pixel
                ? 3
                : this == minimal
                ? .5
                : 1.5,
          ),
        ),
      ),
      cardTheme: CardThemeData(
        color: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: shape.copyWith(side: side),
        elevation: this == analog ? 5 : 0,
      ),
      listTileTheme: ListTileThemeData(
        shape: shape,
        iconColor: c.primary,
        minTileHeight: this == industrial ? 52 : null,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: rail,
        indicatorColor: selected,
        indicatorShape: shape,
        selectedIconTheme: IconThemeData(color: selectedInk),
        unselectedIconTheme: IconThemeData(color: railInk),
        selectedLabelTextStyle: text.labelMedium?.copyWith(
          color: this == bauhaus ? selected : c.primary,
          fontWeight: weight,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: c.surface,
        indicatorShape: shape,
        indicatorColor: c.primaryContainer,
        labelTextStyle: WidgetStatePropertyAll(
          TextStyle(
            fontFamily: family,
            fontSize: 12,
            fontWeight: weight,
            color: c.onSurface,
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(style: button),
      elevatedButtonTheme: ElevatedButtonThemeData(style: button),
      outlinedButtonTheme: OutlinedButtonThemeData(style: button),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: shape,
        backgroundColor: c.primary,
        foregroundColor: c.onPrimary,
      ),
      dialogTheme: DialogThemeData(
        shape: shape.copyWith(side: side),
        backgroundColor: c.surface,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(radius)),
        ),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: c.surfaceContainer,
        border: OutlineInputBorder(borderRadius: corners, borderSide: side),
        enabledBorder: OutlineInputBorder(
          borderRadius: corners,
          borderSide: side,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: corners,
          borderSide: BorderSide(color: c.primary, width: 2),
        ),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: this == pixel
            ? 8
            : this == minimal
            ? 2
            : 5,
        activeTrackColor: c.primary,
        inactiveTrackColor: c.outlineVariant,
        thumbColor: c.primary,
        trackShape: this == pixel || this == industrial || this == swiss
            ? const RectangularSliderTrackShape()
            : null,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: c.primary,
        linearTrackColor: c.outlineVariant,
      ),
      splashFactory: this == pixel
          ? NoSplash.splashFactory
          : InkRipple.splashFactory,
    );
  }
}

class _Identity extends ThemeExtension<_Identity> {
  const _Identity(this.style);
  final InterfaceStyle style;
  @override
  _Identity copyWith() => this;
  @override
  _Identity lerp(_Identity? other, double t) => t < .5 ? this : other ?? this;
}
