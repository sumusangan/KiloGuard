import 'package:flutter/material.dart';

/// 仅约束页面正文，让导航、背景和底部播放条仍可铺满窗口。
class PageFrame extends StatelessWidget {
  const PageFrame({super.key, required this.child, this.maxWidth = 1080});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: SizedBox(width: double.infinity, child: child),
    ),
  );
}

/// 两列时将较短的账户和存储组放在同一栏，外观组从另一栏顶部开始。
class SettingsColumns extends StatelessWidget {
  const SettingsColumns({
    super.key,
    required this.account,
    required this.storage,
    required this.appearance,
    required this.dockExtent,
  });
  final Widget account, storage, appearance;
  final double dockExtent;
  @override
  Widget build(BuildContext context) => PageFrame(
    maxWidth: 1184,
    child: LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 820;
        final gap = wide ? 20.0 : 12.0;
        final primary = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            account,
            SizedBox(height: gap),
            storage,
          ],
        );
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(gap, gap, gap, dockExtent + 88),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: primary),
                    SizedBox(width: gap),
                    Expanded(child: appearance),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    primary,
                    SizedBox(height: gap),
                    appearance,
                  ],
                ),
        );
      },
    ),
  );
}

/// 字幕区仅在有字幕时参与分栏，无字幕时居中保留合适的控制距离。
class PlayerPanes extends StatelessWidget {
  const PlayerPanes({super.key, required this.controls, this.lyrics});
  final Widget controls;
  final Widget? lyrics;

  @override
  Widget build(BuildContext context) {
    if (lyrics == null) return PageFrame(maxWidth: 620, child: controls);
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < 820) {
          return PageFrame(
            maxWidth: 620,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  controls,
                  const Divider(height: 1),
                  SizedBox(height: 260, child: lyrics),
                ],
              ),
            ),
          );
        }
        return PageFrame(
          maxWidth: 1440,
          child: Row(
            children: [
              Expanded(flex: 5, child: controls),
              const VerticalDivider(width: 1),
              Expanded(flex: 6, child: lyrics!),
            ],
          ),
        );
      },
    );
  }
}
