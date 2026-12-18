import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../providers/update_provider.dart';
import '../services/update_service.dart';
import '../utils/ui_tokens.dart';
import '../widgets/scrollable_appbar.dart';
import '../widgets/settings_section.dart';
import '../../l10n/app_localizations.dart';

class AboutScreen extends ConsumerStatefulWidget {
  const AboutScreen({super.key});

  @override
  ConsumerState<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends ConsumerState<AboutScreen> {
  static const _upstream = 'https://github.com/pa-jesusf/KikoFlu/tree/v3.8.2';
  late Future<_AboutData> _aboutFuture;

  @override
  void initState() {
    super.initState();
    _aboutFuture = _loadAboutData();

    // Mark update as notified when entering this screen (hide red dot only)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !UpdateService.enabled) return;
      final updateService = ref.read(updateServiceProvider);
      updateService.markAsNotified();
      // Only hide red dot, keep the "New Version" badge visible
      ref.read(showUpdateRedDotProvider.notifier).state = false;
    });
  }

  Future<_AboutData> _loadAboutData() async {
    var version = 'Unknown';
    var buildNumber = '';
    try {
      final info = await PackageInfo.fromPlatform();
      version = info.version;
      buildNumber = info.buildNumber;
    } catch (error, stackTrace) {
      debugPrint('AboutScreen: failed to load app version: $error');
      debugPrint(stackTrace.toString());
    }

    var licenseText = 'Failed to load LICENSE';
    try {
      final raw = await rootBundle.loadString('LICENSE');
      licenseText = raw.trim().isEmpty ? 'LICENSE is empty' : raw.trim();
    } catch (error, stackTrace) {
      debugPrint('AboutScreen: failed to load license: $error');
      debugPrint(stackTrace.toString());
    }

    return _AboutData(
      version: version,
      buildNumber: buildNumber,
      license: licenseText,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: ScrollableAppBar(
        title: Text(S.of(context).aboutTitle, style: UiTextStyles.pageTitle),
      ),
      body: FutureBuilder<_AboutData>(
        future: _aboutFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }

          if (!snapshot.hasData) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.sentiment_dissatisfied, size: 48),
                    const SizedBox(height: 12),
                    Text(S.of(context).failedToLoadAbout),
                    const SizedBox(height: 16),
                    ElevatedButton(
                      onPressed: () {
                        setState(() {
                          _aboutFuture = _loadAboutData();
                        });
                      },
                      child: Text(S.of(context).retry),
                    ),
                  ],
                ),
              ),
            );
          }

          final data = snapshot.data!;
          final versionLabel = data.buildNumber.isNotEmpty
              ? '${data.version} (${data.buildNumber})'
              : data.version;

          final primaryColor = Theme.of(context).colorScheme.primary;
          final updateInfo = ref.watch(updateInfoProvider);
          final isCheckingUpdate = ref.watch(isCheckingUpdateProvider);

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // Update check card - shown at top if update available
              if (updateInfo != null && updateInfo.hasNewVersion)
                SettingsSectionCard(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  child: ListTile(
                    leading: Icon(
                      Icons.system_update,
                      color: Theme.of(context).colorScheme.onSecondaryContainer,
                    ),
                    title: Text(
                      S.of(context).newVersionFound,
                      style: TextStyle(
                        color: Theme.of(
                          context,
                        ).colorScheme.onSecondaryContainer,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    subtitle: Text(
                      S
                          .of(context)
                          .newVersionAvailable(
                            updateInfo.latestVersion,
                            updateInfo.currentVersion,
                          ),
                      style: TextStyle(
                        color: Theme.of(
                          context,
                        ).colorScheme.onSecondaryContainer,
                      ),
                    ),
                    trailing: Icon(
                      Icons.open_in_new,
                      color: Theme.of(context).colorScheme.onSecondaryContainer,
                    ),
                    onTap: () => _openUrl(updateInfo.releaseUrl),
                  ),
                ),
              if (updateInfo != null && updateInfo.hasNewVersion)
                const SizedBox(height: 16),

              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.verified,
                  iconColor: primaryColor,
                  title: S.of(context).versionInfo,
                  subtitle: S.of(context).currentVersion(versionLabel),
                  trailing: !UpdateService.enabled
                      ? null
                      : isCheckingUpdate
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : TextButton(
                          onPressed: _manualCheckUpdate,
                          child: Text(S.of(context).checkUpdate),
                        ),
                ),
              ),
              const SizedBox(height: 16),
              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.person_outline,
                  iconColor: primaryColor,
                  title: 'KiloGuard · 独立维护版',
                  subtitle: UpdateService.enabled
                      ? '维护者 · ${UpdateService.repository.split("/").first}'
                      : 'KiloGuard 贡献者 · 未配置更新源',
                ),
              ),
              const SizedBox(height: 16),
              if (UpdateService.enabled) ...[
                SettingsSectionCard(
                  child: SettingsListTile(
                    icon: Icons.link,
                    title: S.of(context).projectRepo,
                    subtitle: UpdateService.repositoryUrl,
                    trailing: const Icon(Icons.open_in_new),
                    onTap: () => _openUrl(UpdateService.repositoryUrl),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.account_tree_outlined,
                  iconColor: primaryColor,
                  title: '上游项目 · KikoFlu v3.8.2',
                  subtitle: 'Meteor-Sage 和其他贡献者 · 非官方衍生版',
                  trailing: const Icon(Icons.open_in_new),
                  onTap: () => _openUrl(_upstream),
                ),
              ),
              const SizedBox(height: 16),
              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.gavel_outlined,
                  iconColor: primaryColor,
                  title: S.of(context).openSourceLicense,
                  subtitle: 'GPLv3 · 允许按许可修改和再分发，不提供担保',
                  trailing: const Icon(Icons.arrow_forward_ios),
                  onTap: () => _showLicenseDialog(data.license),
                ),
              ),
              const SizedBox(height: 16),
              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.description_outlined,
                  title: '修改声明与第三方许可',
                  trailing: const Icon(Icons.arrow_forward_ios),
                  onTap: () async {
                    final docs = await Future.wait(
                      [
                        'NOTICE',
                        'THIRD_PARTY_NOTICES.md',
                        'COPYING.LESSER',
                      ].map((path) => rootBundle.loadString(path)),
                    );
                    if (mounted) _showLicenseDialog(docs.join('\n\n'));
                  },
                ),
              ),
              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.library_books_outlined,
                  title: 'Flutter 和依赖包许可',
                  onTap: () => showLicensePage(
                    context: context,
                    applicationName: 'KiloGuard',
                    applicationVersion: versionLabel,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openUrl(String urlString) async {
    try {
      final uri = Uri.parse(urlString);
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(S.of(context).cannotOpenLink)));
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.of(context).openLinkFailed(error.toString()))),
      );
    }
  }

  Future<void> _manualCheckUpdate() async {
    if (ref.read(isCheckingUpdateProvider)) return;

    ref.read(isCheckingUpdateProvider.notifier).state = true;

    try {
      final updateService = ref.read(updateServiceProvider);
      final updateInfo = await updateService.checkForUpdates(force: true);

      if (!mounted) return;

      if (updateInfo == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(S.of(context).checkUpdateFailed)),
        );
      } else if (updateInfo.hasNewVersion) {
        ref.read(updateInfoProvider.notifier).state = updateInfo;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              S.of(context).foundNewVersion(updateInfo.latestVersion),
            ),
            action: SnackBarAction(
              label: S.of(context).view,
              onPressed: () => _openUrl(updateInfo.releaseUrl),
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(S.of(context).alreadyLatestVersion)),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(S.of(context).checkUpdateFailed)));
    } finally {
      if (mounted) {
        ref.read(isCheckingUpdateProvider.notifier).state = false;
      }
    }
  }

  void _showLicenseDialog(String license) {
    showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(S.of(context).openSourceLicense),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(child: SelectableText(license)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(S.of(context).close),
            ),
          ],
        );
      },
    );
  }
}

class _AboutData {
  final String version;
  final String buildNumber;
  final String license;

  const _AboutData({
    required this.version,
    required this.buildNumber,
    required this.license,
  });
}
