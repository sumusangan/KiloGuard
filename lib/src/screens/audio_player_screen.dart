import '../widgets/page-translation.dart';
import '../widgets/privacy_blur_cover.dart';
import '../widgets/page-layout.dart';
import 'package:kiloguard/src/widgets/shield.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../widgets/audio-panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/work.dart';
import '../providers/audio_provider.dart';
import '../providers/auth_provider.dart';
import '../providers/lyric_provider.dart';
import '../utils/local_file_url.dart';
import '../utils/system_ui_style.dart';
import '../widgets/player/player_cover_widget.dart';
import '../widgets/player/player_controls_widget.dart';
import '../widgets/player/lyric_display_widget.dart';
import '../widgets/player/playlist_dialog.dart';
import '../widgets/work_bookmark_manager.dart';
import 'work_detail_screen.dart';
import '../../l10n/app_localizations.dart';

/// 音频播放器主屏幕
class AudioPlayerScreen extends ConsumerStatefulWidget {
  const AudioPlayerScreen({super.key});

  @override
  ConsumerState<AudioPlayerScreen> createState() => _AudioPlayerScreenState();
}

class _AudioPlayerScreenState extends ConsumerState<AudioPlayerScreen> {
  static const _lyricTranslationConfirmKey = 'lyric_translation_confirmed_once';

  bool _isSeekingManually = false;
  double _seekValue = 0.0;
  bool _showLyricHint = false;
  String? _currentProgress;
  int? _currentRating;
  int? _currentWorkId;
  Duration? _seekingPosition;
  bool _showLyricView = false;

  // 全屏锁定状态
  bool _isLyricLocked = false;
  bool _showUnlockButton = false;

  @override
  void initState() {
    super.initState();
    if (!ref.read(hideCoversProvider)) _checkAndShowLyricHint();
  }

  /// 进入全屏锁定模式
  void _enterLyricFullscreen() {
    setState(() {
      _isLyricLocked = true;
      _showUnlockButton = false;
    });
    // 隐藏状态栏和导航栏
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  /// 退出全屏锁定模式
  void _exitLyricFullscreen() {
    setState(() {
      _isLyricLocked = false;
      _showUnlockButton = false;
    });
    // 恢复系统UI，并在 Android 上重新启用 edge-to-edge。
    unawaited(restoreSystemUiAfterImmersiveMode(useEdgeToEdge: false));
  }

  @override
  void dispose() {
    if (_isLyricLocked) {
      unawaited(restoreSystemUiAfterImmersiveMode(useEdgeToEdge: false));
    }
    super.dispose();
  }

  /// 处理锁定状态下的点击
  void _handleLockedTap() {
    setState(() {
      _showUnlockButton = !_showUnlockButton;
    });
    // 如果显示解锁按钮，3秒后自动隐藏
    if (_showUnlockButton) {
      Future.delayed(const Duration(seconds: 3), () {
        if (mounted && _showUnlockButton) {
          setState(() {
            _showUnlockButton = false;
          });
        }
      });
    }
  }

  Future<void> _checkAndShowLyricHint() async {
    final prefs = await SharedPreferences.getInstance();
    final hasShown = prefs.getBool('lyric_hint_has_shown') ?? false;

    if (!hasShown) {
      setState(() {
        _showLyricHint = true;
      });

      await prefs.setBool('lyric_hint_has_shown', true);

      Future.delayed(const Duration(seconds: 8), () {
        if (mounted) {
          setState(() {
            _showLyricHint = false;
          });
        }
      });
    }
  }

  Future<void> _loadCurrentProgress(int workId) async {
    try {
      final apiService = ref.read(kikoeruApiServiceProvider);
      final workData = await apiService.getWork(workId);
      final work = Work.fromJson(workData);

      if (mounted && _currentWorkId == workId) {
        setState(() {
          _currentProgress = work.progress;
          _currentRating = work.userRating;
        });
      }
    } catch (e) {
      debugPrint('Failed to load progress for work $workId: $e');
    }
  }

  String? _buildWorkCoverUrl(int? workId, String? artworkUrl) {
    // 优先使用 track.artworkUrl（可能是本地文件 file://）
    if (LocalFileUrl.isLocalFileUrl(artworkUrl)) {
      return artworkUrl;
    }

    if (workId == null) return null;

    final authState = ref.read(authProvider);
    final host = authState.host ?? '';
    final token = authState.token ?? '';

    if (host.isEmpty) return null;

    var normalizedHost = host;
    if (!normalizedHost.startsWith('http://') &&
        !normalizedHost.startsWith('https://')) {
      normalizedHost = 'https://$normalizedHost';
    }

    return token.isNotEmpty
        ? '$normalizedHost/api/cover/$workId?token=$token'
        : '$normalizedHost/api/cover/$workId';
  }

  void _handleSeekChanged(double value) {
    final dur = ref.read(durationProvider).value ?? Duration.zero;
    setState(() {
      _isSeekingManually = true;
      _seekValue = value;
      _seekingPosition = Duration(
        milliseconds: (value * dur.inMilliseconds).round(),
      );
    });
  }

  void _handleSeekEnd(double value) {
    final dur = ref.read(durationProvider).value ?? Duration.zero;
    final newPosition = Duration(
      milliseconds: (value * dur.inMilliseconds).round(),
    );

    setState(() {
      _seekingPosition = newPosition;
    });

    ref
        .read(audioPlayerControllerProvider.notifier)
        .seekAndPersist(newPosition);

    Future.delayed(const Duration(milliseconds: 100), () {
      if (mounted) {
        setState(() {
          _isSeekingManually = false;
          _seekingPosition = null;
        });
      }
    });
  }

  Future<bool> _confirmLyricTranslationIfNeeded(BuildContext context) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_lyricTranslationConfirmKey) ?? false) {
      return true;
    }
    if (!context.mounted) return false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(S.of(dialogContext).translateLyrics),
        content: Text(S.of(dialogContext).lyricTranslationConfirmMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(S.of(dialogContext).cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(S.of(dialogContext).confirm),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await prefs.setBool(_lyricTranslationConfirmKey, true);
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final currentTrack = ref.watch(currentTrackProvider);
    final isPlaying = ref.watch(isPlayingProvider);
    final position = ref.watch(positionProvider);
    final duration = ref.watch(durationProvider);
    final audioState = ref.watch(audioPlayerControllerProvider);
    final isTrackLoading =
        ref.watch(isTrackLoadingProvider).valueOrNull ?? false;
    final size = MediaQuery.sizeOf(context);
    final usePanes = size.width >= 820 || size.height < 620;

    // 启用自动字幕加载器
    final safe = ref.watch(hideCoversProvider);
    if (!safe) ref.watch(lyricAutoLoaderProvider);

    // 根据主题亮度设置状态栏图标颜色
    final brightness = Theme.of(context).brightness;
    final systemOverlayStyle = transparentSystemBarsForBrightness(brightness);

    // 全屏锁定模式：隐藏所有UI，只显示歌词
    if (_isLyricLocked && !safe) {
      return Scaffold(body: _buildPortraitLyricView());
    }

    return Scaffold(
      appBar: _buildAppBar(context, systemOverlayStyle, currentTrack),
      body: usePanes
          ? _buildLandscapeLayout(
              context,
              currentTrack,
              isPlaying,
              position,
              duration,
              audioState,
              isTrackLoading,
            )
          : PageFrame(
              maxWidth: 600,
              child: _buildPortraitLayout(
                context,
                currentTrack,
                isPlaying,
                position,
                duration,
                audioState,
                isTrackLoading,
              ),
            ),
    );
  }

  PreferredSizeWidget _buildAppBar(
    BuildContext context,
    SystemUiOverlayStyle systemOverlayStyle,
    AsyncValue currentTrack,
  ) {
    return AppBar(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      systemOverlayStyle: systemOverlayStyle,
      leading: Padding(
        padding: const EdgeInsets.only(left: 8.0),
        child: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      actions: [
        const AudioToolButton(),
        const PageTranslationButton(),
        if (!ref.watch(hideCoversProvider))
          Consumer(
            builder: (context, ref, child) {
              final lyricState = ref.watch(lyricControllerProvider);
              if (lyricState.lyrics.isEmpty || lyricState.isLoading) {
                return const SizedBox.shrink();
              }

              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.fullscreen),
                    onPressed: _enterLyricFullscreen,
                    tooltip: S.of(context).fullscreenLyrics,
                  ),
                  _buildLyricTranslateAppBarButton(context),
                ],
              );
            },
          ),
        Padding(
          padding: const EdgeInsets.only(right: 8.0),
          child: IconButton(
            icon: const Icon(Icons.queue_music),
            onPressed: () => PlaylistDialog.show(context),
            tooltip: S.of(context).playlistTitle,
          ),
        ),
      ],
      automaticallyImplyLeading: false,
    );
  }

  Widget _buildPortraitLayout(
    BuildContext context,
    AsyncValue currentTrack,
    bool isPlaying,
    AsyncValue<Duration> position,
    AsyncValue<Duration?> duration,
    AudioPlayerState audioState,
    bool isTrackLoading,
  ) {
    return Stack(
      children: [
        currentTrack.when(
          data: (track) {
            if (track == null) {
              return Center(child: Text(S.of(context).noAudioPlaying));
            }

            // 加载进度信息
            if (track.workId != null && _currentWorkId != track.workId) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  setState(() {
                    _currentWorkId = track.workId;
                    _currentProgress = null;
                  });
                  _loadCurrentProgress(track.workId!);
                }
              });
            }

            final workCoverUrl = _buildWorkCoverUrl(
              track.workId,
              track.artworkUrl,
            );

            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (_showLyricView && !ref.watch(hideCoversProvider))
                    Expanded(child: _buildPortraitLyricView())
                  else ...[
                    if (!ref.watch(hideCoversProvider)) ...[
                      Flexible(
                        child: Consumer(
                          builder: (context, ref, child) {
                            final lyricState = ref.watch(
                              lyricControllerProvider,
                            );
                            final hasLyrics = lyricState.lyrics.isNotEmpty;

                            return PlayerCoverWidget(
                              track: track,
                              workCoverUrl: workCoverUrl,
                              onTap: hasLyrics
                                  ? () {
                                      setState(() {
                                        _showLyricView = true;
                                      });
                                    }
                                  : null,
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    Consumer(
                      builder: (context, ref, child) {
                        final hasLyrics =
                            !ref.watch(hideCoversProvider) &&
                            ref.watch(
                              lyricControllerProvider.select(
                                (s) => s.lyrics.isNotEmpty,
                              ),
                            );

                        return GestureDetector(
                          onTap: hasLyrics
                              ? () {
                                  setState(() {
                                    _showLyricView = true;
                                  });
                                }
                              : null,
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ShieldLabel(
                                  track.title,
                                  label: track.maskedLabel,
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineSmall
                                      ?.copyWith(fontWeight: FontWeight.bold),
                                  textAlign: TextAlign.center,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 2),
                                if (!ref.watch(hideCoversProvider) &&
                                    track.artist != null)
                                  PageText(
                                    track.artist!,
                                    style: Theme.of(context).textTheme.bodyLarge
                                        ?.copyWith(
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.onSurfaceVariant,
                                        ),
                                    textAlign: TextAlign.center,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                if (!ref.watch(hideCoversProvider))
                                  LyricDisplay(albumName: track.album),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 4),
                  ],
                  PlayerControlsWidget(
                    isLandscape: false,
                    audioState: audioState,
                    isPlaying: isPlaying,
                    position: position,
                    duration: duration,
                    isSeekingManually: _isSeekingManually,
                    seekValue: _seekValue,
                    onSeekChanged: _handleSeekChanged,
                    onSeekEnd: _handleSeekEnd,
                    seekingPosition: _seekingPosition,
                    workId: track.workId,
                    currentProgress: _currentProgress,
                    onMarkPressed: track.workId != null
                        ? () => _showMarkDialog(
                            context,
                            track.workId!,
                            track.title,
                          )
                        : null,
                    onDetailPressed: track.workId != null
                        ? () => _navigateToWorkDetail(context, track.workId!)
                        : null,
                  ),
                ],
              ),
            );
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, stack) => Center(
            child: Text(S.of(context).errorWithMessage(error.toString())),
          ),
        ),
        if (_showLyricHint && !ref.watch(hideCoversProvider))
          _buildLyricHintBanner(),
        if (isTrackLoading) _buildTrackLoadingOverlay(context),
      ],
    );
  }

  Widget _buildLandscapeLayout(
    BuildContext context,
    AsyncValue currentTrack,
    bool isPlaying,
    AsyncValue<Duration> position,
    AsyncValue<Duration?> duration,
    AudioPlayerState audioState,
    bool isTrackLoading,
  ) {
    final content = currentTrack.when(
      data: (track) {
        if (track == null) {
          return Center(child: Text(S.of(context).noAudioPlaying));
        }

        // 加载进度信息
        if (track.workId != null && _currentWorkId != track.workId) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              setState(() {
                _currentWorkId = track.workId;
                _currentProgress = null;
              });
              _loadCurrentProgress(track.workId!);
            }
          });
        }

        final workCoverUrl = _buildWorkCoverUrl(track.workId, track.artworkUrl);

        final hideArt = ref.watch(hideCoversProvider);
        final hasLyrics =
            !hideArt &&
            ref.watch(
              lyricControllerProvider.select((s) => s.lyrics.isNotEmpty),
            );
        return PlayerPanes(
          lyrics: hasLyrics
              ? FullLyricDisplay(seekingPosition: _seekingPosition)
              : null,
          controls: LayoutBuilder(
            builder: (context, constraints) {
              final height = constraints.hasBoundedHeight
                  ? constraints.maxHeight
                  : 480.0;
              final coverHeight = (height - 320).clamp(108.0, 400.0);
              final panel = ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: constraints.hasBoundedHeight ? height : 0,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 16,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (!hideArt) ...[
                        ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: coverHeight),
                          child: PlayerCoverWidget(
                            track: track,
                            workCoverUrl: workCoverUrl,
                            isLandscape: true,
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      // 标题
                      ShieldLabel(
                        track.title,
                        label: track.maskedLabel,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (!hideArt && track.artist != null) ...[
                        const SizedBox(height: 6),
                        PageText(
                          track.artist!,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 18),
                      // 控制组件
                      PlayerControlsWidget(
                        isLandscape: true,
                        audioState: audioState,
                        isPlaying: isPlaying,
                        position: position,
                        duration: duration,
                        isSeekingManually: _isSeekingManually,
                        seekValue: _seekValue,
                        onSeekChanged: _handleSeekChanged,
                        onSeekEnd: _handleSeekEnd,
                        seekingPosition: _seekingPosition,
                        workId: track.workId,
                        currentProgress: _currentProgress,
                        onMarkPressed: track.workId != null
                            ? () => _showMarkDialog(
                                context,
                                track.workId!,
                                track.title,
                              )
                            : null,
                        onDetailPressed: track.workId != null
                            ? () =>
                                  _navigateToWorkDetail(context, track.workId!)
                            : null,
                      ),
                    ],
                  ),
                ),
              );
              return constraints.hasBoundedHeight
                  ? SingleChildScrollView(primary: false, child: panel)
                  : panel;
            },
          ),
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, stack) =>
          Center(child: Text(S.of(context).errorWithMessage(error.toString()))),
    );
    return _buildTrackLoadingState(
      context: context,
      isLoading: isTrackLoading,
      child: content,
    );
  }

  Widget _buildTrackLoadingState({
    required BuildContext context,
    required Widget child,
    required bool isLoading,
  }) {
    if (!isLoading) return child;
    return Stack(children: [child, _buildTrackLoadingOverlay(context)]);
  }

  Widget _buildTrackLoadingOverlay(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Positioned.fill(
      child: AbsorbPointer(
        child: ColoredBox(
          color: colorScheme.surface.withValues(alpha: 0.18),
          child: Center(
            child: SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: colorScheme.primary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPortraitLyricView() {
    final theme = Theme.of(context);

    // 全屏锁定模式
    if (_isLyricLocked) {
      return GestureDetector(
        onTap: _handleLockedTap,
        onLongPress: _handleLockedTap,
        child: Stack(
          children: [
            FullLyricDisplay(
              seekingPosition: _seekingPosition,
              isPortrait: true,
              isLocked: true,
            ),
            // 解锁按钮
            if (_showUnlockButton)
              Positioned(
                top: MediaQuery.of(context).padding.top + 16,
                left: 0,
                right: 0,
                child: Center(
                  child: AnimatedOpacity(
                    opacity: _showUnlockButton ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: Container(
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(24),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.1),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: _exitLyricFullscreen,
                          borderRadius: BorderRadius.circular(24),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 12,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.lock_open,
                                  size: 20,
                                  color: theme.colorScheme.primary,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  S.of(context).unlock,
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    // 正常模式
    return Stack(
      children: [
        FullLyricDisplay(
          seekingPosition: _seekingPosition,
          isPortrait: true,
          onLongPress: _enterLyricFullscreen,
        ),
        Positioned(
          right: 16,
          bottom: 16,
          child: FloatingActionButton(
            onPressed: () {
              setState(() {
                _showLyricView = false;
              });
            },
            tooltip: S.of(context).backToCover,
            child: const Icon(Icons.album),
          ),
        ),
      ],
    );
  }

  Widget _buildLyricTranslateAppBarButton(BuildContext context) {
    return Consumer(
      builder: (context, ref, child) {
        final lyricState = ref.watch(lyricControllerProvider);

        if (lyricState.lyrics.isEmpty || lyricState.isLoading) {
          return const SizedBox.shrink();
        }

        final isTranslating = lyricState.isTranslating;
        final isTranslated = lyricState.isTranslated;
        final showTranslated = lyricState.showTranslated;
        final total = lyricState.translationTotal;
        final completed = total > 0
            ? lyricState.translatedCount.clamp(0, total).toInt()
            : 0;
        final progressValue = total > 0 ? completed / total : null;
        final progressLabel = total > 0 ? '$completed/$total' : null;

        final String tooltip;
        if (isTranslating) {
          tooltip = total > 0
              ? S.of(context).translatingProgress(completed, total)
              : S.of(context).translatingLyrics;
        } else if (isTranslated && showTranslated) {
          tooltip = S.of(context).showOriginalLyrics;
        } else if (isTranslated && !showTranslated) {
          tooltip = S.of(context).showTranslatedLyrics;
        } else {
          tooltip = S.of(context).translateLyrics;
        }

        return IconButton(
          onPressed: isTranslating
              ? null
              : () async {
                  try {
                    final controller = ref.read(
                      lyricControllerProvider.notifier,
                    );

                    if (isTranslated) {
                      await controller.toggleTranslation();
                      return;
                    }

                    final confirmed = await _confirmLyricTranslationIfNeeded(
                      context,
                    );
                    if (!confirmed) return;

                    final savedPath = await controller
                        .translateAndSaveCurrentLyrics();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            savedPath != null
                                ? S.of(context).savedToSubtitleLibrary
                                : S.of(context).translatedLyricsNotSaved,
                          ),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    }
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(S.of(context).lyricTranslationFailed),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    }
                  }
                },
          tooltip: tooltip,
          icon: isTranslating
              ? SizedBox(
                  width: 32,
                  height: 32,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        width: 30,
                        height: 30,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          value: progressValue?.toDouble(),
                        ),
                      ),
                      if (progressLabel != null)
                        SizedBox(
                          width: 24,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              progressLabel,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    fontSize: 8,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          ),
                        ),
                    ],
                  ),
                )
              : Icon(
                  Icons.translate,
                  color: (isTranslated && showTranslated)
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
        );
      },
    );
  }

  Widget _buildLyricHintBanner() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Consumer(
        builder: (context, ref, child) {
          final lyricState = ref.watch(lyricControllerProvider);
          if (lyricState.lyrics.isEmpty) {
            return const SizedBox.shrink();
          }

          return Material(
            color: Colors.transparent,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.1),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline,
                    size: 18,
                    color: Theme.of(context).colorScheme.onPrimaryContainer,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      S.of(context).lyricHintTapCover,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () {
                      setState(() {
                        _showLyricHint = false;
                      });
                    },
                    icon: Icon(
                      Icons.close,
                      size: 18,
                      color: Theme.of(context).colorScheme.onPrimaryContainer,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showMarkDialog(
    BuildContext context,
    int workId,
    String? workTitle,
  ) async {
    final manager = WorkBookmarkManager(ref: ref, context: context);

    await manager.showMarkDialog(
      workId: workId,
      currentProgress: _currentProgress,
      currentRating: _currentRating,
      workTitle: workTitle,
      onChanged: (newProgress, newRating) {
        if (mounted) {
          setState(() {
            _currentProgress = newProgress;
            _currentRating = newRating;
          });
        }
      },
    );
  }

  Future<void> _navigateToWorkDetail(BuildContext context, int workId) async {
    try {
      if (context.mounted) {
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (context) =>
              const Center(child: CircularProgressIndicator()),
        );
      }

      final apiService = ref.read(kikoeruApiServiceProvider);
      final workData = await apiService.getWork(workId);
      final work = Work.fromJson(workData);

      if (context.mounted) {
        Navigator.of(context).pop();

        Navigator.of(context).push(
          MaterialPageRoute(builder: (context) => WorkDetailScreen(work: work)),
        );
      }
    } catch (e) {
      if (context.mounted) {
        Navigator.of(context).pop();

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(S.of(context).loadFailedWithError(e.toString())),
          ),
        );
      }
    }
  }
}
