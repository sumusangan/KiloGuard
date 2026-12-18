import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../l10n/app_localizations.dart';

import 'account_management_screen.dart';
import 'download_path_settings_screen.dart';
import 'theme_settings_screen.dart';
import '../widgets/page-layout.dart';
import 'ui_settings_screen.dart';
import 'preferences_screen.dart';
import 'about_screen.dart';
import 'privacy_mode_settings_screen.dart';
import 'floating_lyric_style_screen.dart';
import 'log_screen.dart';
import '../providers/locale_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/update_provider.dart';
import '../providers/floating_lyric_provider.dart';
import '../services/cache_service.dart';
import 'cache-panel.dart';
import '../utils/snackbar_util.dart';
import '../utils/ui_tokens.dart';
import '../widgets/scrollable_appbar.dart';
import '../widgets/download_fab.dart';
import '../widgets/settings_section.dart';
import '../widgets/liquid_glass_layout.dart';
import '../widgets/radio_option_group.dart';
import '../widgets/settings_option_dialog.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  String _cacheSize = '';
  bool _isUpdatingCacheSize = false;

  @override
  void initState() {
    super.initState();
    // 延迟执行，确保 ref 可用
    Future.microtask(() {
      if (mounted) {
        _updateCacheSize();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_cacheSize.isEmpty) {
      _cacheSize = S.of(context).calculating;
    }
  }

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> _updateCacheSize() async {
    if (_isUpdatingCacheSize) return;
    _isUpdatingCacheSize = true;

    if (mounted) {
      setState(() {
        _cacheSize = S.of(context).calculating;
      });
    }

    try {
      final size = await CacheService.getFormattedCacheSize();
      if (mounted) {
        setState(() {
          _cacheSize = size;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _cacheSize = S.of(context).fetchFailed;
        });
      }
    } finally {
      _isUpdatingCacheSize = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 监听缓存刷新触发器（只在 build 中设置一次监听）
    ref.listen<int>(settingsCacheRefreshTriggerProvider, (_, __) {
      _updateCacheSize();
    });

    final dockExtent = LiquidGlassDockScope.extentOf(context);

    return Scaffold(
      floatingActionButton: const DownloadFab(),
      appBar: ScrollableAppBar(
        title: Text(S.of(context).settingsTitle, style: UiTextStyles.pageTitle),
      ),
      body: SettingsColumns(
        account: _buildAccountCard(context),
        storage: _buildDownloadAndCacheCard(context),
        appearance: _buildAppearanceAndAboutCard(context),
        dockExtent: dockExtent,
      ),
    );
  }

  Widget _buildAccountCard(BuildContext context) {
    final privacySettings = ref.watch(privacyModeSettingsProvider);

    return SettingsSectionList(
      children: [
        SettingsNavigationTile(
          icon: Icons.manage_accounts,
          title: S.of(context).accountManagement,
          subtitle: S.of(context).accountManagementSubtitle,
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (context) => const AccountManagementScreen(),
              ),
            );
          },
        ),
        SettingsNavigationTile(
          icon: Icons.privacy_tip_outlined,
          title: S.of(context).privacyMode,
          subtitle: privacySettings.enabled
              ? S.of(context).privacyModeEnabled
              : S.of(context).privacyModeDisabled,
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (context) => const PrivacyModeSettingsScreen(),
              ),
            );
          },
        ),
        // 显示悬浮字幕 (Android & Windows & Linux & macOS & iOS)
        _buildFloatingLyricTile(context),

        // 仅在安卓平台显示权限管理
      ],
    );
  }

  /// 悬浮字幕开关组件
  Widget _buildFloatingLyricTile(BuildContext context) {
    final isEnabled = ref.watch(floatingLyricEnabledProvider);
    final safe = ref.watch(
      privacyModeSettingsProvider.select((s) => s.enabled),
    );
    final l10n = S.of(context);

    return Column(
      children: [
        SettingsSwitchTile(
          icon: Icons.subtitles_outlined,
          title: S.of(context).desktopFloatingLyric,
          subtitle: safe
              ? '安全模式下暂停显示'
              : isEnabled
              ? S.of(context).floatingLyricEnabled
              : S.of(context).privacyModeDisabled,
          subtitleStyle: TextStyle(
            color: isEnabled
                ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.8)
                : null,
          ),
          value: !safe && isEnabled,
          onChanged: safe
              ? null
              : (value) async {
                  try {
                    await ref
                        .read(floatingLyricEnabledProvider.notifier)
                        .toggle();
                  } catch (e) {
                    if (!context.mounted) return;
                    SnackBarUtil.showError(
                      context,
                      l10n.operationFailedWithError(e.toString()),
                    );
                  }
                },
        ),
        if (isEnabled) ...[
          const SettingsDivider(),
          SettingsListTile(
            leading: const SizedBox(width: 24), // 占位对齐
            title: S.of(context).styleSettings,
            subtitle: S.of(context).styleSettingsSubtitle,
            trailing: const Icon(Icons.arrow_forward_ios, size: 16),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (context) => const FloatingLyricStyleScreen(),
                ),
              );
            },
          ),
          ...[const SettingsDivider(), _buildFloatingLyricTouchTile(context)],
        ],
      ],
    );
  }

  /// 悬浮字幕交互开关。移动端控制长按锁定，桌面端控制点击穿透。
  Widget _buildFloatingLyricTouchTile(BuildContext context) {
    final touchEnabled = ref.watch(floatingLyricTouchEnabledProvider);
    final l10n = S.of(context);
    return SettingsSwitchTile(
      secondary: const SizedBox(width: 24),
      title: l10n.floatingLyricClickThrough,
      subtitle: touchEnabled ? l10n.floatingLyricClickThroughDisabled : l10n.floatingLyricClickThroughEnabled,
      value: !touchEnabled,
      onChanged: (clickThroughEnabled) async {
        await ref
            .read(floatingLyricTouchEnabledProvider.notifier)
            .setEnabled(!clickThroughEnabled);
      },
    );
  }

  Widget _buildDownloadAndCacheCard(BuildContext context) {
    return SettingsSectionList(
      children: [
        SettingsNavigationTile(
          icon: Icons.folder_outlined,
          title: S.of(context).downloadPath,
          subtitle: S.of(context).downloadPathSubtitle,
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (context) => const DownloadPathSettingsScreen(),
              ),
            );
          },
        ),
        SettingsNavigationTile(
          icon: Icons.storage,
          title: S.of(context).cacheManagement,
          subtitle: S.of(context).currentCache(_cacheSize),
          onTap: _showCacheManagementDialog,
        ),
      ],
    );
  }

  void _showLanguagePicker(BuildContext context, WidgetRef ref) {
    final currentLocale = ref.read(localeProvider);
    final options = <(String, Locale?)>[
      (S.of(context).languageSystem, null),
      (S.of(context).languageZh, const Locale('zh')),
      (
        S.of(context).languageZhTw,
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      ),
      (S.of(context).languageEn, const Locale('en')),
      (S.of(context).languageJa, const Locale('ja')),
      (S.of(context).languageRu, const Locale('ru')),
    ];
    final selectedIndex = options.indexWhere(
      (option) =>
          option.$2?.languageCode == currentLocale?.languageCode &&
          option.$2?.scriptCode == currentLocale?.scriptCode,
    );

    showDialog(
      context: context,
      builder: (dialogContext) => CommonOptionDialog<int>(
        title: S.of(dialogContext).settingsLanguage,
        icon: Icons.language,
        value: selectedIndex >= 0 ? selectedIndex : null,
        options: [
          for (var index = 0; index < options.length; index++)
            RadioOption(value: index, title: Text(options[index].$1)),
        ],
        onChanged: (index) {
          ref.read(localeProvider.notifier).setLocale(options[index].$2);
          return true;
        },
      ),
    );
  }

  Widget _buildAppearanceAndAboutCard(BuildContext context) {
    return SettingsSectionList(
      children: [
        SettingsNavigationTile(
          icon: Icons.palette,
          title: S.of(context).themeSettings,
          subtitle: S.of(context).themeSettingsSubtitle,
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (context) => const ThemeSettingsScreen(),
              ),
            );
          },
        ),
        Consumer(
          builder: (context, ref, _) {
            final currentLocale = ref.watch(localeProvider);
            String localeLabel;
            if (currentLocale == null) {
              localeLabel = S.of(context).languageSystem;
            } else if (currentLocale.scriptCode == 'Hant') {
              localeLabel = S.of(context).languageZhTw;
            } else {
              localeLabel = switch (currentLocale.languageCode) {
                'zh' => S.of(context).languageZh,
                'en' => S.of(context).languageEn,
                'ja' => S.of(context).languageJa,
                'ru' => S.of(context).languageRu,
                _ => currentLocale.languageCode,
              };
            }
            return SettingsNavigationTile(
              icon: Icons.language,
              title: S.of(context).settingsLanguage,
              subtitle: localeLabel,
              onTap: () => _showLanguagePicker(context, ref),
            );
          },
        ),
        SettingsNavigationTile(
          icon: Icons.dashboard_customize,
          title: S.of(context).uiSettings,
          subtitle: S.of(context).uiSettingsSubtitle,
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (context) => const UiSettingsScreen()),
            );
          },
        ),
        SettingsNavigationTile(
          icon: Icons.tune,
          title: S.of(context).preferenceSettings,
          subtitle: S.of(context).preferenceSettingsSubtitle,
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (context) => const PreferencesScreen(),
              ),
            );
          },
        ),
        SettingsNavigationTile(
          icon: Icons.article_outlined,
          title: S.of(context).logTitle,
          subtitle: S.of(context).logSubtitle,
          onTap: () {
            Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (context) => const LogScreen()));
          },
        ),
        Consumer(
          builder: (context, ref, _) {
            final showRedDot = ref.watch(showUpdateRedDotProvider);
            final hasNewVersion = ref.watch(hasNewVersionProvider);

            return SettingsListTile(
              leading: Stack(
                children: [
                  Icon(
                    Icons.info_outline,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  // Red dot indicator for updates (only when not notified)
                  if (showRedDot)
                    Positioned(
                      right: 0,
                      top: 0,
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: Colors.red,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Theme.of(context).colorScheme.surface,
                            width: 1,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              title: S.of(context).aboutTitle,
              subtitle: S.of(context).aboutSubtitle,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasNewVersion)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            Theme.of(context).colorScheme.primaryContainer,
                            Theme.of(context).colorScheme.secondaryContainer,
                          ],
                        ),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Theme.of(
                            context,
                          ).colorScheme.primary.withValues(alpha: 0.3),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.new_releases,
                            size: 14,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            S.of(context).hasNewVersion,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(width: 8),
                  const Icon(Icons.arrow_forward_ios),
                ],
              ),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (context) => const AboutScreen()),
                );
              },
            );
          },
        ),
      ],
    );
  }

  Future<void> _showCacheManagementDialog() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const CachePanel()));
    if (mounted) await _updateCacheSize();
  }
}
