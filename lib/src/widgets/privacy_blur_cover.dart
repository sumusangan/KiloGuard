import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/settings_provider.dart';

final hideCoversProvider = privacyModeSettingsProvider.select((s) => s.enabled);

class PrivacyCover extends ConsumerWidget {
  const PrivacyCover({super.key, required this.child, this.borderRadius});

  final Widget child;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref.watch(hideCoversProvider) ? const SizedBox.shrink() : child;
  }
}
