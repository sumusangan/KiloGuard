import 'package:flutter/material.dart';

import '../liquid_glass_layout.dart';
import '../page-layout.dart';

typedef WorkDetailCoverBuilder =
    Widget Function(BuildContext context, bool isLandscape);

class WorkDetailResponsiveLayout extends StatelessWidget {
  const WorkDetailResponsiveLayout({
    super.key,
    required this.coverBuilder,
    required this.info,
    this.resources,
    this.related,
    this.showCover = true,
    this.onRefresh,
  });

  final WorkDetailCoverBuilder coverBuilder;
  final Widget info;
  final Widget? resources;
  final Widget? related;
  final bool showCover;
  final RefreshCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    return PageFrame(
      maxWidth: 1440,
      child: LayoutBuilder(
        builder: (context, box) => _buildContent(context, box.maxWidth),
      ),
    );
  }

  Widget _buildContent(BuildContext context, double width) {
    Widget section(Widget child) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: child,
    );
    final files = resources == null ? null : section(resources!);
    final more = related == null ? null : section(related!);
    if (!showCover && files != null && width >= 960) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 2,
            child: _buildScrollable(
              context,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [info, if (more != null) more],
              ),
              secondary: true,
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            flex: 3,
            child: _buildScrollable(
              context,
              Padding(padding: const EdgeInsets.only(top: 16), child: files),
            ),
          ),
        ],
      );
    }
    final body = files == null && more == null
        ? info
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [info, if (files != null) files, if (more != null) more],
          );
    if (!showCover) return _buildScrollable(context, body);
    final isLandscape = width >= 760 && MediaQuery.sizeOf(context).width >= 760;
    final cover = coverBuilder(context, isLandscape);

    if (isLandscape) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 2, child: Center(child: cover)),
          Expanded(flex: 3, child: _buildScrollable(context, body)),
        ],
      );
    }

    return _buildScrollable(
      context,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [cover, body],
      ),
    );
  }

  Widget _buildScrollable(
    BuildContext context,
    Widget child, {
    bool secondary = false,
  }) {
    final dockExtent = LiquidGlassDockScope.extentOf(context);
    final scrollContent = dockExtent > 0
        ? Padding(
            padding: EdgeInsets.only(bottom: dockExtent),
            child: child,
          )
        : child;
    final scrollable = SingleChildScrollView(
      primary: secondary ? false : null,
      padding: EdgeInsets.zero,
      physics: const AlwaysScrollableScrollPhysics(),
      child: scrollContent,
    );

    if (onRefresh == null) return scrollable;

    return RefreshIndicator(onRefresh: onRefresh!, child: scrollable);
  }
}
