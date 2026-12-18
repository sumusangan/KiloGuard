import 'package:flutter/material.dart';
import '../utils/interface-style.dart';

/// 作品列表和迷你播放器使用同一套表面材质，不依赖封面或作品信息。
BoxDecoration stripDecoration(
  InterfaceStyle style,
  ColorScheme c, {
  bool player = false,
}) {
  final ink = c.onSurface;
  final dark = c.brightness == Brightness.dark;
  final line = BorderSide(color: c.outlineVariant);
  switch (style) {
    case InterfaceStyle.minimal:
      return BoxDecoration(
        color: c.surface,
        border: player
            ? Border(top: line)
            : Border(bottom: BorderSide(color: c.outlineVariant, width: .5)),
      );
    case InterfaceStyle.swiss:
      return BoxDecoration(
        color: c.surface,
        border: Border(
          left: BorderSide(color: c.primary, width: 6),
          top: BorderSide(color: ink, width: player ? 3 : 1.4),
        ),
      );
    case InterfaceStyle.bauhaus:
      return BoxDecoration(
        color: c.surface,
        border: Border.all(color: ink, width: 2),
        borderRadius: player
            ? null
            : const BorderRadius.only(
                topRight: Radius.circular(28),
                bottomLeft: Radius.circular(28),
              ),
        boxShadow: player
            ? null
            : [BoxShadow(color: c.primary, offset: const Offset(4, 4))],
      );
    case InterfaceStyle.analog:
      return BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, .06, .56, .94, 1],
          colors: [
            Color.lerp(c.surface, Colors.white, .35)!,
            Color.lerp(c.surface, Colors.white, .09)!,
            c.surface,
            Color.lerp(c.surface, Colors.brown, dark ? .24 : .14)!,
            Color.lerp(c.surface, Colors.black, .23)!,
          ],
        ),
        border: Border.all(color: Color.lerp(c.surface, c.onSurface, .47)!),
        borderRadius: player ? null : BorderRadius.circular(9),
        boxShadow: const [
          BoxShadow(
            color: Color(0x440e0803),
            blurRadius: 5,
            offset: Offset(0, 3),
          ),
        ],
      );
    case InterfaceStyle.industrial:
      return BoxDecoration(
        color: c.surface,
        border: Border(
          left: BorderSide(color: c.primary, width: 3),
          top: line,
          bottom: line,
          right: line,
        ),
      );
    case InterfaceStyle.pixel:
      return BoxDecoration(
        color: c.surface,
        border: Border.all(color: ink, width: 2),
        boxShadow: player
            ? null
            : [BoxShadow(color: ink, offset: const Offset(3, 3))],
      );
    case InterfaceStyle.original:
      return BoxDecoration(color: c.surface);
  }
}

BoxDecoration playDecoration(InterfaceStyle style, ColorScheme c) {
  final square =
      style == InterfaceStyle.swiss ||
      style == InterfaceStyle.pixel ||
      style == InterfaceStyle.industrial;
  return BoxDecoration(
    shape: square ? BoxShape.rectangle : BoxShape.circle,
    borderRadius: square ? BorderRadius.circular(style.radius) : null,
    color: c.primary,
    gradient: style == InterfaceStyle.analog
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.lerp(c.primary, Colors.white, .22)!,
              c.primary,
              Color.lerp(c.primary, Colors.black, .22)!,
            ],
          )
        : null,
    border: style == InterfaceStyle.pixel || style == InterfaceStyle.bauhaus
        ? Border.all(color: c.onSurface, width: 2)
        : null,
    boxShadow: switch (style) {
      InterfaceStyle.pixel => [
        BoxShadow(color: c.onSurface, offset: const Offset(3, 3)),
      ],
      InterfaceStyle.analog => const [
        BoxShadow(color: Colors.black38, offset: Offset(0, 3), blurRadius: 5),
      ],
      InterfaceStyle.industrial => [
        BoxShadow(color: c.primary.withValues(alpha: .24), blurRadius: 10),
      ],
      _ => null,
    },
  );
}

/// 仅在像素风绘制编号，真实标题仍用系统字体，以便正常显示中日文。
class WorkCode extends StatelessWidget {
  const WorkCode(this.code, {super.key});
  final String code;
  @override
  Widget build(BuildContext context) {
    if (InterfaceStyle.of(context) != InterfaceStyle.pixel ||
        !code.split('').every(_PixelCode.bits.containsKey)) {
      return Text(code);
    }
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return Semantics(
      label: code,
      child: Align(
        alignment: Alignment.centerLeft,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: CustomPaint(
            size: Size(code.length * 12 * scale, 14 * scale),
            painter: _PixelCode(code, Theme.of(context).colorScheme.onSurface),
          ),
        ),
      ),
    );
  }
}

class _PixelCode extends CustomPainter {
  const _PixelCode(this.code, this.color);
  final String code;
  final Color color;
  // 每一行用五个二进制位描述亮起的像素。
  static const bits = <String, List<int>>{
    'R': [30, 17, 17, 30, 20, 18, 17],
    'J': [31, 2, 2, 2, 2, 18, 12],
    'B': [30, 17, 17, 30, 17, 17, 30],
    'V': [17, 17, 17, 17, 17, 10, 4],
    '0': [14, 17, 19, 21, 25, 17, 14],
    '1': [4, 12, 4, 4, 4, 4, 14],
    '2': [14, 17, 1, 2, 4, 8, 31],
    '3': [30, 1, 1, 14, 1, 1, 30],
    '4': [2, 6, 10, 18, 31, 2, 2],
    '5': [31, 16, 16, 30, 1, 1, 30],
    '6': [14, 16, 16, 30, 17, 17, 14],
    '7': [31, 1, 2, 4, 8, 8, 8],
    '8': [14, 17, 17, 14, 17, 17, 14],
    '9': [14, 17, 17, 15, 1, 1, 14],
  };
  @override
  void paint(Canvas canvas, Size size) {
    final brush = Paint()
      ..color = color
      ..isAntiAlias = false;
    canvas.scale(size.height / 7);
    for (var i = 0; i < code.length; i++) {
      final rows = bits[code[i]]!;
      for (var y = 0; y < 7; y++) {
        for (var x = 0; x < 5; x++) {
          if (rows[y] & (16 >> x) != 0) {
            canvas.drawRect(
              Rect.fromLTWH(6.0 * i + x, y.toDouble(), 1, 1),
              brush,
            );
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(_PixelCode old) => old.code != code || old.color != color;
}

class WorkStrip extends StatelessWidget {
  const WorkStrip({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final style = InterfaceStyle.of(context);
    if (style == InterfaceStyle.original) return child;
    final c = Theme.of(context).colorScheme;
    final flat =
        style == InterfaceStyle.swiss || style == InterfaceStyle.minimal;
    final decoration = stripDecoration(style, c);
    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: flat ? 0 : 6,
        vertical: flat ? 0 : 5,
      ),
      decoration: decoration,
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            child,
            if (style == InterfaceStyle.bauhaus)
              Positioned(
                top: 0,
                left: 0,
                child: Container(width: 32, height: 5, color: c.secondary),
              ),
            if (style == InterfaceStyle.industrial)
              Positioned(
                top: 0,
                right: 0,
                child: Row(
                  children: [
                    for (var i = 0; i < 4; i++)
                      Container(
                        width: 5,
                        height: 3,
                        margin: const EdgeInsets.only(left: 2),
                        color: c.secondary,
                      ),
                  ],
                ),
              ),
            if (style == InterfaceStyle.pixel)
              Positioned(
                bottom: 0,
                right: 0,
                child: Container(width: 7, height: 7, color: c.secondary),
              ),
          ],
        ),
      ),
    );
  }
}

/// 导航标记和设置预览共用矢量图形，按实际尺寸绘制。
class StyleMark extends StatelessWidget {
  const StyleMark(
    this.style,
    this.colors, {
    super.key,
    this.size = 44,
    this.onRail = false,
  });
  final InterfaceStyle style;
  final ColorScheme colors;
  final double size;
  final bool onRail;
  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _MarkPainter(style, colors, onRail),
  );
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.style, this.c, this.onRail);
  final InterfaceStyle style;
  final ColorScheme c;
  final bool onRail;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 48);
    final p = Paint();
    void box(double x, double y, double w, double h, Color color) =>
        canvas.drawRect(Rect.fromLTWH(x, y, w, h), p..color = color);
    void dot(double x, double y, double r, Color color) =>
        canvas.drawCircle(Offset(x, y), r, p..color = color);
    final a = c.primary;
    final ink = c.onSurface;
    switch (style) {
      case InterfaceStyle.original:
        break;
      case InterfaceStyle.minimal:
        for (var i = 0; i < 5; i++) {
          final h = [10, 22, 36, 16, 25][i].toDouble();
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(6.0 + i * 8, 24 - h / 2, 4, h),
              const Radius.circular(2),
            ),
            p..color = a,
          );
        }
      case InterfaceStyle.swiss:
        box(3, 3, 42, 42, a);
        box(11, 20, 26, 8, c.onPrimary);
        box(20, 11, 8, 26, c.onPrimary);
      case InterfaceStyle.bauhaus:
        dot(14, 14, 12, const Color(0xffe74725));
        box(3, 27, 20, 18, onRail ? Colors.white : a);
        canvas.drawPath(
          Path()
            ..moveTo(25, 45)
            ..lineTo(45, 4)
            ..lineTo(45, 45)
            ..close(),
          p..color = const Color(0xffffc32e),
        );
      case InterfaceStyle.analog:
        dot(24, 26, 22, Colors.black38);
        canvas.drawCircle(
          const Offset(24, 24),
          22,
          p
            ..shader = const SweepGradient(
              colors: [
                Color(0xff403933),
                Color(0xff161415),
                Color(0xff625951),
                Color(0xff171515),
                Color(0xff403933),
              ],
            ).createShader(const Rect.fromLTWH(0, 0, 48, 48)),
        );
        p.shader = null;
        for (double r = 11; r <= 21; r += 2.4) {
          canvas.drawCircle(
            const Offset(24, 24),
            r,
            p
              ..color = Colors.white24
              ..style = PaintingStyle.stroke
              ..strokeWidth = .45,
          );
        }
        p.style = PaintingStyle.fill;
        dot(24, 24, 9, const Color(0xffde944a));
        dot(24, 24, 2, Colors.black);
      case InterfaceStyle.industrial:
        for (var i = 0; i < 6; i++) {
          for (var j = 0; j < [3, 6, 8, 5, 7, 4][i]; j++) {
            box(4.0 + i * 7, 41.0 - j * 5, 5, 3, j > 5 ? c.secondary : a);
          }
        }
      case InterfaceStyle.pixel:
        p.isAntiAlias = false;
        const rows = [
          '00111100',
          '01000010',
          '10000001',
          '10000001',
          '11000011',
          '11100111',
          '11100111',
          '01000010',
        ];
        for (var y = 0; y < 8; y++) {
          for (var x = 0; x < 8; x++) {
            if (rows[y][x] == '1') {
              box(4.0 + 5 * x, 4.0 + 5 * y, 5, 5, y < 4 ? ink : a);
            }
          }
        }
        box(19, 24, 10, 5, c.secondary);
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) =>
      old.style != style || old.c != c || old.onRail != onRail;
}
