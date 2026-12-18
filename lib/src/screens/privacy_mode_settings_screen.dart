import '../widgets/sound-guard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../providers/settings_provider.dart';
import '../utils/snackbar_util.dart';
import '../widgets/settings_section.dart';

/// 安全模式设置页面
class PrivacyModeSettingsScreen extends ConsumerStatefulWidget {
  const PrivacyModeSettingsScreen({super.key});

  @override
  ConsumerState<PrivacyModeSettingsScreen> createState() =>
      _PrivacyModeSettingsScreenState();
}

class _PrivacyModeSettingsScreenState
    extends ConsumerState<PrivacyModeSettingsScreen> {
  final TextEditingController _titleController = TextEditingController();

  @override
  void initState() {
    super.initState();
    // 延迟加载，确保 ref 可用
    Future.microtask(() {
      if (mounted) {
        final settings = ref.read(privacyModeSettingsProvider);
        _titleController.text = settings.customTitle;
      }
    });
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  void _showEditTitleDialog() {
    final settings = ref.read(privacyModeSettingsProvider);
    _titleController.text = settings.customTitle;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(S.of(context).setReplaceTitle),
        content: TextField(
          controller: _titleController,
          decoration: InputDecoration(
            labelText: S.of(context).replaceTitle,
            hintText: S.of(context).enterDisplayTitle,
            border: const OutlineInputBorder(),
          ),
          maxLength: 50,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(S.of(context).cancel),
          ),
          FilledButton(
            onPressed: () {
              final title = _titleController.text.trim();
              if (title.isNotEmpty) {
                ref
                    .read(privacyModeSettingsProvider.notifier)
                    .setCustomTitle(title);
                Navigator.pop(context);
                SnackBarUtil.showSuccess(
                  context,
                  S.of(context).replaceTitleSaved,
                );
              }
            },
            child: Text(S.of(context).save),
          ),
        ],
      ),
    );
  }

  Future<void> _resetToDefault() async {
    await confirmAndRestoreSettingsDefaults(
      context: context,
      restore: ref.read(privacyModeSettingsProvider.notifier).resetToDefault,
      afterRestore: () async {
        _titleController.text = ref
            .read(privacyModeSettingsProvider)
            .customTitle;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(privacyModeSettingsProvider);

    return SettingsSubpageScaffold(
      title: S.of(context).privacyModeSettingsTitle,
      onRestoreDefaults: _resetToDefault,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 说明卡片
          SettingsSectionCard(
            color: Theme.of(context).colorScheme.primaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(
                    Icons.privacy_tip_outlined,
                    color: Theme.of(context).colorScheme.primary,
                    size: 32,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          S.of(context).whatIsPrivacyMode,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(
                                color: Theme.of(context).colorScheme.primary,
                                fontWeight: FontWeight.bold,
                              ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '开启后以列表显示 RJ 号和文件编号，隐藏封面、标签、播放字幕和桌面悬浮字幕。按住鼠标右键查看单项信息，松开隐藏。',
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onPrimaryContainer,
                              ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // 主开关
          SettingsSectionCard(
            child: SettingsSwitchTile(
              icon: settings.enabled ? Icons.shield : Icons.shield_outlined,
              iconColor: settings.enabled
                  ? Colors.green
                  : Theme.of(context).colorScheme.primary,
              title: S.of(context).enablePrivacyMode,
              subtitle: settings.enabled
                  ? S.of(context).privacyModeEnabledSubtitle
                  : S.of(context).privacyModeDisabledSubtitle,
              value: settings.enabled,
              onChanged: (value) {
                ref
                    .read(privacyModeSettingsProvider.notifier)
                    .setEnabled(value);
              },
            ),
          ),
          const SizedBox(height: 16),

          ...[
            ListTile(
              title: const Text('切换作品名、标签和文件名'),
              subtitle: const Text('仅在安全模式下、应用窗口内生效。再按一次恢复隐藏，重启后默认隐藏。'),
              trailing: DropdownButton<int>(
                value: settings.nameKey,
                items: [
                  const DropdownMenuItem(value: 0, child: Text('禁用')),
                  for (var i = 1; i <= 11; i++)
                    DropdownMenuItem(value: i, child: Text('F$i')),
                ],
                onChanged: (key) {
                  if (key != null)
                    ref
                        .read(privacyModeSettingsProvider.notifier)
                        .setNameKey(key);
                },
              ),
            ),
            const SoundPanel(),
          ],
          // 详细设置
          SettingsSectionCard(
            child: Column(
              children: [
                // 标题说明
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).colorScheme.surfaceContainerHighest,
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(12),
                      topRight: Radius.circular(12),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.settings,
                        size: 20,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '系统媒体标题',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),

                // 标题替换
                SettingsSwitchTile(
                  icon: Icons.text_fields,
                  title: S.of(context).replaceTitle,
                  subtitle: '关闭后使用音频编号',
                  value: settings.maskTitle,
                  enabled: settings.enabled,
                  onChanged: (value) {
                    ref
                        .read(privacyModeSettingsProvider.notifier)
                        .setMaskTitle(value);
                  },
                ),
                const SettingsDivider(),

                // 自定义标题
                SettingsListTile(
                  enabled: settings.enabled && settings.maskTitle,
                  icon: Icons.edit,
                  title: S.of(context).replaceTitleContent,
                  subtitle: settings.customTitle,
                  trailing: const Icon(Icons.arrow_forward_ios),
                  onTap: settings.enabled && settings.maskTitle
                      ? _showEditTitleDialog
                      : null,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}
