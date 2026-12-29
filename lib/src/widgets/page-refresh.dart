import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import 'page-translation.dart';

class PageRefreshButton extends StatefulWidget {
  const PageRefreshButton({
    super.key,
    required this.onRefresh,
    this.loading = false,
  });

  final Future<void> Function() onRefresh;
  final bool loading;

  @override
  State<PageRefreshButton> createState() => _PageRefreshButtonState();
}

class _PageRefreshButtonState extends State<PageRefreshButton> {
  bool _pending = false;

  @override
  void initState() {
    super.initState();
    // 让安全模式等已有快捷键优先处理。
    FocusManager.instance.addLateKeyEventHandler(_handleKey);
  }

  @override
  void dispose() {
    FocusManager.instance.removeLateKeyEventHandler(_handleKey);
    super.dispose();
  }

  KeyEventResult _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        !TickerMode.getValuesNotifier(context).value.enabled ||
        !const SingleActivator(
          LogicalKeyboardKey.f5,
        ).accepts(event, HardwareKeyboard.instance) ||
        ModalRoute.of(context)?.isCurrent != true ||
        context.getInheritedWidgetOfExactType<PageTranslationTab>()?.active ==
            false) {
      return KeyEventResult.ignored;
    }
    _refresh();
    return KeyEventResult.handled;
  }

  Future<void> _refresh() async {
    if (_pending || widget.loading) return;
    setState(() => _pending = true);
    try {
      await widget.onRefresh();
    } finally {
      if (mounted) setState(() => _pending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _pending || widget.loading;
    return SizedBox.square(
      dimension: 40,
      child: IconButton(
        tooltip: '${S.of(context).refresh} (F5)',
        onPressed: busy ? null : _refresh,
        icon: busy
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.refresh, size: 20),
      ),
    );
  }
}
