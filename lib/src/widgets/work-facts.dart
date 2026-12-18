import 'package:flutter/material.dart';
import '../models/work.dart';
import '../providers/work_card_display_provider.dart';

/// 只使用列表已有的数据，避免按作品逐条请求详情。
class WorkFacts extends StatelessWidget {
  const WorkFacts(this.work, {super.key, this.settings, this.narrow = false});
  final Work? work;
  final WorkCardDisplaySettings? settings;
  final bool narrow;
  @override
  Widget build(BuildContext context) {
    final date = work?.release?.split(RegExp('[ T]')).first;
    final rating = work?.rateAverage?.toStringAsFixed(2) ?? '—';
    final sales = work?.dlCount?.toString() ?? '—';
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    Widget item(IconData icon, String label, String value) => Tooltip(
      message: '$label $value',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: style?.color),
          const SizedBox(width: 4),
          Text(value, style: style, semanticsLabel: '$label $value'),
        ],
      ),
    );
    final parts = [
      if (settings?.showSales ?? true)
        item(Icons.shopping_cart_outlined, '售出', sales),
      if (settings?.showRating ?? true) item(Icons.star_rounded, '评分', rating),
      if (settings?.showReleaseDate ?? true)
        item(
          Icons.calendar_today_outlined,
          '发布日期',
          date == null || date.isEmpty ? '—' : date,
        ),
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    if (narrow && parts.length == 3)
      return FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [parts[0], const SizedBox(width: 8), parts[1]]),
            parts[2],
          ],
        ),
      );
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(spacing: 14, runSpacing: 4, children: parts),
    );
  }
}
