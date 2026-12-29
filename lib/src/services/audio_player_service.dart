import 'dart:async';
import 'audio-tools.dart';
import 'dart:io';
import 'package:just_audio/just_audio.dart';
import 'package:audio_service/audio_service.dart';
import 'package:path/path.dart' as p;
import 'package:smtc_windows/smtc_windows.dart';

import '../models/audio_track.dart';
import '../models/audio_gain_settings.dart';
import 'cache_service.dart';
import 'audio_stream_session.dart';
import 'download_service.dart';
import '../models/download_task.dart';
import 'caching_stream_audio_source.dart';
import 'log_service.dart';
import 'playback_history_service.dart';
import 'playback_session_store.dart';
import 'storage_service.dart';
import '../utils/local_file_url.dart';

final _log = LogService.instance;

class AudioPlayerService {
  CachingStreamAudioSource? _streamSource;
  int _loadGeneration = 0;
  bool _direct = false;
  bool _changingQuality = false;

  bool get canChangeQuality {
    final track = currentTrack;
    return track != null && track.hash?.isNotEmpty == true && track.smoothUri != null;
  }

  bool get smoothPlaying => canChangeQuality &&
      (_streamSource?.hash ?? CacheService.playingHash) == currentTrack!.smoothHash;

  // 准备目标音源期间继续播放，提交前再次确认用户没有切歌。
  Future<bool> changeQuality(bool smooth) async {
    if (!canChangeQuality || _changingQuality || _isSwitchingTrack) return false;
    final track = currentTrack!;
    final old = smoothPlaying;
    if (old == smooth) return true;
    final generation = _loadGeneration;
    final hash = smooth ? track.smoothHash : track.hash!;
    _changingQuality = true;
    CachingStreamAudioSource? prepared;
    try {
      if (await CacheService.settleAudioCacheDownload(hash) == null) {
        if (generation != _loadGeneration) return false;
        prepared = CachingStreamAudioSource(
          uri: smooth ? track.smoothUri! : Uri.parse(track.url),
          hash:hash, mediaDuration:track.duration,
        );
        await prepared.prime().timeout(const Duration(seconds: 12));
      }
      if (generation != _loadGeneration || _sessionCompleted || currentTrack != track) return false;
      final resume = position;
      final wasPlaying = playing;
      final loop = AudioTools.loop.value;
      var expected = generation + 1;
      bool switched = true;
      try {
        if (!await _loadTrack(track, emitCurrentTrack:false, resumeAt:resume,
             forceSmooth:smooth, prepared:prepared)) return false;
        switched = smoothPlaying == smooth;
      } on Exception {
        if (_loadGeneration != expected) return false;
        switched = false;
        expected++;
        if (!await _loadTrack(track, emitCurrentTrack:false, resumeAt:resume, forceSmooth:old)) return false;
      }
      if (_loadGeneration != expected) return false;
      if (loop != null) AudioTools.setLoop(loop);
      if (wasPlaying) await play();
      return switched;
    } finally {
      _changingQuality = false;
      if (prepared != null && !identical(prepared, _streamSource)) {
        await prepared.disposeStream();
      }
    }
  }

  AudioStreamSession? get networkSession => _streamSource?.networkSession;
  double get playbackRate => _player.speed;
  Duration get bufferAhead {
    final ahead = _player.bufferedPosition - position;
    return ahead.isNegative ? Duration.zero : ahead;
  }

  String get playbackSource => currentTrack == null
      ? '没有播放任务'
      : _isSwitchingTrack
      ? '切换音轨中'
      : _direct
      ? '远程直连 · 无缓存统计'
      : _streamSource == null
      ? '本地文件或缓存'
      : networkSession?.completed == true
      ? '已完整缓存'
      : '网络流式播放';
  bool get smartPreload => StorageService.getBool('smart_preload') ?? true;
  int get preloadCount => StorageService.getInt('preload_count') ?? 1;
  DateTime? _retryAfter;
  int _preloadVersion = 0;
  String _status = '等待播放条件';
  String get preloadStatus => _preloadThreshold == null
      ? '已关闭'
      : !hasNext
      ? '没有下一首'
      : _status;
  void _resetPreload() {
    ++_preloadVersion;
    _prefetchedNextHash = null;
    _retryAfter = null;
    _status = '等待播放条件';
    CacheService.cancelPreloads();
  }

  Future<void> setSmartPreload(bool value) async {
    await StorageService.setBool('smart_preload', value);
    _resetPreload();
  }

  Future<void> setPreloadCount(int value) async {
    await StorageService.setInt('preload_count', value);
    _resetPreload();
  }

  Future<void> _releaseStream() async {
    final source = _streamSource;
    _streamSource = null;
    await source?.disposeStream();
  }

  static AudioPlayerService? _instance;
  static AudioPlayerService get instance =>
      _instance ??= AudioPlayerService._();

  AudioPlayerService._() {
    {
      _player = AudioPlayer();
    }
  }

  late final AudioPlayer _player;
  final List<AudioTrack> _queue = [];
  int _currentIndex = 0;
  AudioHandler? _audioHandler;
  LoopMode _appLoopMode = LoopMode.off; // Track loop mode at app level
  String? _tempPlaybackFilePath; // 临时音频副本路径，用于规避字幕冲突
  Directory? _tempAudioDirectory;
  bool _isSwitchingTrack = false; // Flag to indicate track switching state

  static const Duration _sessionCheckpointInterval = Duration(seconds: 5);
  final PlaybackSessionStore _playbackSessionStore =
      const SharedPreferencesPlaybackSessionStore();
  Future<void> _sessionWrite = Future.value();
  int _lastSessionPositionMs = 0;
  bool _isRestoringSession = false;
  bool _sessionCompleted = false;
  bool _handlingTrackCompletion = false;
  String? _sessionOwnerKey;

  // 队列可能已经换成下一首，始终按实际加载成功的音轨保存旧位置。
  String? _loadedPositionKey;

  static String positionKeyFor(AudioTrack track, [String? account]) {
    final owner = account ?? _currentSessionOwnerKey() ?? StorageService.getString('server_host');
    return 'resume_v1_${CacheService.scope(owner, trackKey(track))}';
  }

  // 正数是原有的毫秒位置，-1 表示自然播完，未听过的曲目不写入。
  static Future<void> _writeProgress(String key, int value) async {
    final old = StorageService.getSetting<int>(key);
    if (old == value || (old == null && value == 0)) return;
    if (value == 0) {
      await StorageService.removeSetting(key);
    } else {
      await StorageService.setSetting(key, value);
    }
  }

  void _leaveTrack({bool completed = false}) {
    final key = _loadedPositionKey;
    _loadedPositionKey = null;
    if (key == null) return;
    final ms = _player.position.inMilliseconds;
    final finished = completed ||
        _player.processingState == ProcessingState.completed;
    unawaited(
      _enqueueSessionWrite(() => _writeProgress(key, finished ? -1 : ms)),
    );
  }

  // 下一首预加载：剩余时长低于此阈值时提前缓存下一首，避免切歌空档
  // null 表示关闭预加载。默认 10 秒，可由设置更新。
  Duration? _preloadThreshold = const Duration(seconds: 10);
  String? _prefetchedNextHash; // 已为哪个 hash 触发过预取，避免重复

  static const List<String> _lyricExtensions = [
    '.lrc',
    '.srt',
    '.vtt',
    '.ass',
    '.ssa',
  ];

  // Windows SMTC support
  SMTCWindows? _smtc;
  Future<void> _metadataWrite = Future.value();

  // Privacy mode settings
  bool _privacyEnabled = false;
  bool _privacyMaskTitle = true;
  String _privacyCustomTitle = '正在播放音频';

  // Logical user volume and the independent global gain setting.
  double _userVolume = 1;
  double _audioGainDecibels = AudioGainSettings.defaultDecibels;
  bool _audioPassthroughEnabled = false;

  // Stream controllers
  final StreamController<List<AudioTrack>> _queueController =
      StreamController.broadcast();
  final StreamController<AudioTrack?> _currentTrackController =
      StreamController.broadcast();
  final StreamController<bool> _trackLoadingController =
      StreamController<bool>.broadcast();

  // Initialize the service
  Future<void> initialize() async {
    // Initialize audio service handler for system integration
    _audioHandler = await AudioService.init(
      builder: () => _AudioPlayerHandler(this),
    );

    // Set initial playback state for all platforms
    _updatePlaybackState();

    // Initialize Windows SMTC (System Media Transport Controls)
    {
      try {
        _smtc = SMTCWindows(
          config: const SMTCConfig(
            fastForwardEnabled: false,
            nextEnabled: true,
            pauseEnabled: true,
            playEnabled: true,
            rewindEnabled: false,
            prevEnabled: true,
            stopEnabled: true,
          ),
        );

        // Register SMTC button callbacks
        _smtc!.buttonPressStream.listen((button) {
          if (_instance == null) return; // Prevent callback after disposal
          switch (button) {
            case PressedButton.play:
              play();
              break;
            case PressedButton.pause:
              pause();
              break;
            case PressedButton.next:
              skipToNext();
              break;
            case PressedButton.previous:
              skipToPrevious();
              break;
            case PressedButton.stop:
              stop();
              break;
            default:
              break;
          }
        });

        // Enable SMTC
        _smtc!.enableSmtc();
      } catch (e) {
        _log.captureOutput(
          '[AudioPlayerService] Failed to initialize SMTC: $e',
        );
      }
    }

    _setupPlayerListeners();
  }

  /// 更新音频会话配置（直通/独占模式）
  Future<void> updateAudioSessionConfig(bool enablePassthrough) async {
    _audioPassthroughEnabled = enablePassthrough;
    await _applyOutputLevel();

    return;
  }

  void _updateDownloadPriority() {
    final player = _player;
    final starving =
        player.playing &&
        player.processingState != ProcessingState.completed &&
        (player.processingState == ProcessingState.buffering ||
            player.processingState == ProcessingState.loading ||
            (networkSession != null &&
                !networkSession!.completed &&
                bufferAhead < const Duration(seconds: 5) &&
                player.bufferedPosition <
                    (player.duration ?? const Duration(days: 1))));
    DownloadService.instance.playbackBusy(starving);
    if (starving && CacheService.preloading && _prefetchedNextHash != null) {
      _resetPreload();
      _status = '正在优先缓冲当前音轨';
    }
  }

  void _setupPlayerListeners() {
    // 预加载下一首：当前剩余时长低于阈值时，后台提前缓存队列中下一首
    _player.positionStream.listen((position) {
      _updateDownloadPriority();
      _maybePreloadNextTrack(position, _player.duration);
      _checkpointPlaybackSession(position);
    });

    // Listen to player state changes
    _player.playerStateStream.listen((state) {
      _updateDownloadPriority();
      if (state.processingState == ProcessingState.completed) {
        {
          // Other platforms: Use simple direct handling
          unawaited(_handleTrackCompletion());
        }
      }

      // Update audio service playback state
      _updatePlaybackState();
    });

    // macOS specific: Additional position-based completion detection
    {
      // Other platforms: Simple position stream for playback state updates
      _player.positionStream.listen((position) {
        _updatePlaybackState();
      });
    }
  }

  // Update audio service playback state for system controls
  void _updatePlaybackState() {
    if (_audioHandler == null) return;

    final playing = _player.playing;
    final processingState = _player.processingState;

    // Determine the effective processing state
    // If we are switching tracks, force buffering state to keep system controls active
    final effectiveProcessingState = _isSwitchingTrack
        ? AudioProcessingState.buffering
        : {
                ProcessingState.idle: AudioProcessingState.idle,
                ProcessingState.loading: AudioProcessingState.loading,
                ProcessingState.buffering: AudioProcessingState.buffering,
                ProcessingState.ready: AudioProcessingState.ready,
                ProcessingState.completed: AudioProcessingState.completed,
              }[processingState] ??
              AudioProcessingState.idle;

    (_audioHandler as _AudioPlayerHandler).playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        processingState: effectiveProcessingState,
        playing: playing,
        updatePosition: _player.position,
        bufferedPosition: _player.bufferedPosition,
        speed: _player.speed,
        queueIndex: _currentIndex >= 0 ? _currentIndex : null,
      ),
    );

    // Update Windows SMTC playback status
    if (_smtc != null) {
      _smtc!.setPlaybackStatus(
        playing ? PlaybackStatus.Playing : PlaybackStatus.Paused,
      );
    }
  }

  // Queue management
  Future<bool> updateQueue(
    List<AudioTrack> tracks, {
    int startIndex = 0,
    Duration? resumeAt,
    bool autoPlay = false,
  }) async {
    if (tracks.isEmpty) {
      await clearQueue();
      return false;
    }

    _sessionCompleted = false;
    _sessionOwnerKey = _currentSessionOwnerKey();
    _queue.clear();
    _queue.addAll(tracks);
    _currentIndex = startIndex.clamp(0, tracks.length - 1);

    _queueController.add(List.from(_queue));

    final expected = _loadGeneration + 1;
    try {
      if (!await _loadTrack(tracks[_currentIndex], resumeAt: resumeAt) ||
          expected != _loadGeneration) {
        return false;
      }
    } catch (_) {
      if (expected == _loadGeneration) await clearQueue();
      rethrow;
    }
    if (autoPlay) await play();
    return expected == _loadGeneration;
  }

  Future<void> clearQueue() async {
    _queue.clear();
    _currentIndex = 0;
    _queueController.add(const []);
    _currentTrackController.add(null);
    await stop();
    if (_audioHandler case final _AudioPlayerHandler handler) {
      handler.mediaItem.add(null);
    }
    await _clearPlaybackSession();
  }

  Future<bool> _loadTrack(
    AudioTrack track, {
    bool emitCurrentTrack = true,
    bool deferRemote = false,
    bool? forceSmooth,
    CachingStreamAudioSource? prepared,
    Duration? resumeAt,
  }) async {
    if (!AudioTools.setLoop(null)) throw StateError('无法取消上一首的循环');
    _leaveTrack();
    final generation = ++_loadGeneration;
    final positionKey = positionKeyFor(track, _sessionOwnerKey);
    final useSmooth = forceSmooth ?? (StorageService.getBool('smooth_audio') == true);
    final localPath = LocalFileUrl.pathFromUrl(track.url);
    final sourceUri = Uri.tryParse(track.url);
    final sourceKind = localPath != null
        ? 'local'
        : (sourceUri?.scheme.isNotEmpty ?? false)
        ? sourceUri!.scheme
        : 'unknown';
    _log.captureOutput(
      '[Audio] _loadTrack: id="${track.id}", title="${track.title}", '
      'source=$sourceKind',
    );

    // 换曲目后清空预加载标记，让新的"下一首"可重新触发预取
    _prefetchedNextHash = null;
    CacheService.playingHash = track.hash;
    CacheService.schedule();
    _direct = false;
    _status = '等待播放条件';
    _retryAfter = null;
    ++_preloadVersion;
    CacheService.cancelPreloads(
      keepHash:
          useSmooth &&
              track.smoothUri != null &&
              track.hash != null
          ? track.smoothHash
          : track.hash,
    );
    _sessionCompleted = false;
    _lastSessionPositionMs = 0;

    _trackLoadingController.add(true);

    // Set switching flag and update state to buffering immediately
    _isSwitchingTrack = true;
    _updatePlaybackState();

    // Reset completion flag for new track (macOS specific)

    try {
      // 播放中换源会沿用上一个音源的播放状态，先暂停以免定位前播出开头。
      if (_player.playing) {
        await _player.pause();
        if (generation != _loadGeneration) return false;
      }
      await _releaseStream();
      if (generation != _loadGeneration) return false;
      // 清理上一首歌创建的临时文件
      await _cleanupTempPlaybackFile();

      String? audioFilePath;
      String? fallbackStreamUrl;
      bool loaded = false;

      // 优先检查是否是本地文件（file:// 协议）
      if (localPath != null) {
        final localFile = File(localPath);
        _log.captureOutput('[Audio] 检查本地文件: $localPath');

        if (await localFile.exists()) {
          final fileStat = await localFile.stat();
          _log.captureOutput(
            '[Audio] 本地文件存在: size=${fileStat.size} bytes, modified=${fileStat.modified}',
          );
          final isCachedAudio =
              track.hash != null &&
              localPath.toLowerCase().endsWith('.audio') &&
              await CacheService.isAudioCachePath(localPath, track.hash!);
          if (isCachedAudio) {
            loaded = await _tryPlayCachedAudio(localPath, track);
            if (!loaded) {
              fallbackStreamUrl = _remoteAudioUrlForHash(track.hash!);
            }
          } else {
            final playbackPath =
                await _prepareLocalPlaybackPath(localPath) ?? localPath;
            if (generation != _loadGeneration) return false;
            await _player.setFilePath(playbackPath);
            _log.captureOutput('[Audio] 使用本地文件播放: ${track.title}');
            loaded = true;
          }
        } else {
          _log.captureOutput('[Audio] 本地文件不存在: $localPath');
        }
      }

      // 如果不是本地文件，且有 hash，尝试使用缓存
      if (!loaded && track.hash != null && track.hash!.isNotEmpty) {
        final streamUrl = fallbackStreamUrl ?? track.url;
        audioFilePath = forceSmooth == true ? null :
            await CacheService.settleAudioCacheDownload(track.hash!);

        if (generation != _loadGeneration) return false;
        if (audioFilePath != null) {
          loaded = await _tryPlayCachedAudio(audioFilePath, track);
        }

        if (generation != _loadGeneration) return false;
        final low = useSmooth ? track.smoothUri : null;
        if (!loaded && low != null) {
          final cached = await CacheService.settleAudioCacheDownload(
            track.smoothHash,
          );
          if (generation != _loadGeneration) return false;
          if (cached != null) {
            CacheService.playingHash = track.smoothHash;
            loaded = await _tryPlayCachedAudio(
              cached,
              track.copyWith(hash: track.smoothHash),
            );
          }
        }
        if (!loaded) {
          try {
            if (generation != _loadGeneration) return false;
            final source = prepared ?? CachingStreamAudioSource(
              uri: low ?? Uri.parse(streamUrl),
              mediaDuration: track.duration,
              hash: low == null ? track.hash! : track.smoothHash,
              originalUri: low == null ? null : Uri.parse(streamUrl),
              originalHash: track.hash,
            );
            CacheService.playingHash = source.hash;
            _streamSource = source;
            // 启动时仅恢复暂停队列和进度，播放时再请求远程音轨。
            final local = await source.openPlayerUri();
            if (generation != _loadGeneration) return false;
            await _player.setUrl(local.toString(), preload: !deferRemote);
            if (generation != _loadGeneration) return false;
            _log.captureOutput('[Audio] 流式播放并写入缓存: ${track.title}');
            loaded = true;
          } catch (error) {
            if (generation != _loadGeneration) return false;
            await _releaseStream();
            if (prepared != null) rethrow;
            _log.captureOutput('[Audio] 构建缓存流失败，回退到直接流式: $error');
          }
        }
      }

      if (generation != _loadGeneration) return false;
      if (!loaded) {
        final streamUrl = fallbackStreamUrl ?? track.url;
        CacheService.playingHash = track.hash;
        _direct = true;
        await _player.setUrl(streamUrl, preload: !deferRemote);
        _log.captureOutput('[Audio] 使用远端播放地址');
      }

      if (generation != _loadGeneration) return false;
      // 启动恢复由原会话负责。历史页显式指定的位置（包括零）优先。
      if (!_isRestoringSession) {
        await _sessionWrite;
        if (generation != _loadGeneration) return false;
        final saved = StorageService.getSetting<int>(positionKey) ?? 0;
        final target = resumeAt ?? Duration(milliseconds: saved);
        final length = duration;
        if (target > Duration.zero &&
            (length == null || length <= Duration.zero || target < length)) {
          await _player.seek(target);
          if (generation != _loadGeneration) return false;
        }
      }
      // Do not replace system Now Playing metadata until the source itself is
      // known to be usable. Metadata failure must not invalidate playable audio.
      try {
        await _updateMediaItem(
          track,
          privacyEnabled: _privacyEnabled,
          maskTitle: _privacyMaskTitle,
          customTitle: _privacyCustomTitle,
        );
      } catch (error) {
        _log.captureOutput('[Audio] Failed to update media item: $error');
      }
    } catch (e) {
      if (generation != _loadGeneration) return false;
      _log.captureOutput('Error loading audio source: $e');
      rethrow;
    } finally {
      if (generation == _loadGeneration) {
        _isSwitchingTrack = false;
        _trackLoadingController.add(false);
        _updatePlaybackState();
      }
    }

    // Publish and persist only after the source is ready. A failed URL or a
    // missing local file must never become the app's current resumable track.
    if (generation != _loadGeneration) return false;
    _loadedPositionKey = positionKey;
    if (emitCurrentTrack) {
      _currentTrackController.add(track);
    }
    unawaited(persistPlaybackSession());
    return generation == _loadGeneration;
  }

  // Update media item for system notification
  // privacySettings: 可选的防社死设置，如果提供则应用隐私保护
  Future<void> _updateMediaItem(
    AudioTrack track, {
    bool privacyEnabled = false,
    bool maskTitle = true,
    String customTitle = '正在播放音频',
  }) async {
    if (_audioHandler == null) return;

    // 应用防社死设置
    String displayTitle = track.title;
    String? displayArtworkUrl = track.artworkUrl;

    if (privacyEnabled) {
      // 替换标题
      if (!maskTitle) displayTitle = "音频 ${_currentIndex + 1}";
      if (maskTitle) {
        displayTitle = customTitle;
      }
    }
    if (privacyEnabled) displayArtworkUrl = null;
    (_audioHandler as _AudioPlayerHandler).mediaItem.add(
      MediaItem(
        id: privacyEnabled ? "audio-$_currentIndex" : track.id,
        album: privacyEnabled ? '' : track.album ?? '',
        title: displayTitle,
        artist: privacyEnabled ? '' : track.artist ?? '',
        duration: track.duration,
        artUri: displayArtworkUrl != null ? Uri.parse(displayArtworkUrl) : null,
      ),
    );

    // Update Windows SMTC media info
    if (_smtc != null) {
      // Windows 传空缩略图会保留旧图，必须先清空再发布。
      final metadata = MusicMetadata(
        title: displayTitle,
        artist: privacyEnabled ? '' : track.artist ?? '',
        album: privacyEnabled ? '' : track.album ?? '',
        thumbnail: displayArtworkUrl,
      );
      _metadataWrite = _metadataWrite
          .then((_) async {
            if (privacyEnabled) await _smtc!.clearMetadata();
            await _smtc!.updateMetadata(metadata);
          })
          .catchError((Object error) {
            _log.captureOutput('[音频] 系统媒体信息更新失败：${error.runtimeType}');
          });
    }

    // Update playback state immediately after media item change
    _updatePlaybackState();
  }

  // Handle track completion logic
  Future<void> _handleTrackCompletion() async {
    if (_sessionCompleted || _handlingTrackCompletion || _isSwitchingTrack) return;
    _leaveTrack(completed: true);
    _handlingTrackCompletion = true;
    try {
      if (_appLoopMode == LoopMode.one) {
        // Single track repeat - replay current track
        // macOS: Reset completion flag before replaying to allow next completion detection

        await seek(Duration.zero);
        unawaited(play());
      } else if (_currentIndex < _queue.length - 1) {
        // Has next track - play it
        await _switchToIndexAndPlay(_currentIndex + 1);
      } else if (_appLoopMode == LoopMode.all && _queue.isNotEmpty) {
        // List repeat - go back to first track
        await _switchToIndexAndPlay(0);
      } else {
        // A naturally completed non-looping queue must not reappear next launch.
        _sessionCompleted = true;
        await pause();
        await _clearPlaybackSession();
      }
    } catch (e) {
      _log.captureOutput('[Audio] Failed to advance playback queue: $e');
    } finally {
      _handlingTrackCompletion = false;
    }
  }

  // 复用当前播放队列和缓存服务，一次只预取一首。
  static bool preloadReady({
    required Duration remaining,
    required Duration threshold,
    required Duration ahead,
    required bool local,
    required bool early,
  }) {
    if (remaining <= Duration.zero || threshold <= Duration.zero) return false;
    if (local && early) return true;
    return remaining <= threshold &&
        (local || ahead >= remaining || ahead >= const Duration(seconds: 5));
  }

  void _maybePreloadNextTrack(Duration position, Duration? duration) {
    if (_isSwitchingTrack ||
        !_player.playing ||
        duration == null ||
        !hasNext ||
        _preloadThreshold == null ||
        _appLoopMode == LoopMode.one)
      return;
    final local =
        (!_direct && _streamSource == null) ||
        networkSession?.completed == true;
    if (!local &&
        bufferAhead < const Duration(seconds: 3) &&
        duration - position > bufferAhead) {
      if (CacheService.preloading) {
        _resetPreload();
        _status = '缓冲不足，已让出带宽';
      }
      return;
    }
    if (_prefetchedNextHash != null ||
        (_retryAfter?.isAfter(DateTime.now()) ?? false))
      return;
    if (!preloadReady(
      remaining: duration - position,
      threshold: _preloadThreshold!,
      ahead: bufferAhead,
      local: local,
      early: smartPreload,
    ))
      return;
    final count = local && smartPreload ? preloadCount : 1;
    final next = _queue.skip(_currentIndex + 1);
    final folder = currentTrack?.sourcePath;
    final tracks =
        (count == 0
                ? next.takeWhile(
                    (t) =>
                        t.workId == currentTrack?.workId &&
                        p.dirname(t.sourcePath ?? '') ==
                            p.dirname(folder ?? ''),
                  )
                : next.take(count))
            .toList();
    _prefetchedNextHash = tracks.firstOrNull?.id ?? '';
    unawaited(_preloadTracks(tracks, _preloadVersion));
  }

  Future<void> _preloadTracks(List<AudioTrack> tracks, int version) async {
    var done = 0;
    for (final track in tracks) {
      if (version != _preloadVersion) return;
      final hash = track.hash;
      if (hash == null ||
          hash.isEmpty ||
          hash == _streamSource?.hash ||
          LocalFileUrl.pathFromUrl(track.url) != null)
        continue;
      final low = StorageService.getBool('smooth_audio') == true
          ? track.smoothUri
          : null;
      final key = low == null ? hash : track.smoothHash;
      if (DownloadService.instance.tasks.any(
        (t) =>
            t.hash == hash &&
            (t.status == DownloadStatus.downloading ||
                t.status == DownloadStatus.pending),
      ))
        continue;
      _status = '正在预加载 · 已完成 $done 首';
      if (_appLoopMode == LoopMode.one || !_player.playing) {
        _prefetchedNextHash = null;
        _status = '等待继续播放';
        return;
      }
      final cached =
          await CacheService.getCachedAudioFile(hash) ??
          (low == null ? null : await CacheService.getCachedAudioFile(key));
      if (version != _preloadVersion) return;
      final result =
          cached ??
          await CacheService.cacheAudioFile(
            hash: key,
            url: low?.toString() ?? track.url,
          );
      if (version != _preloadVersion) return;
      if (result == null) {
        _retryAfter = DateTime.now().add(const Duration(seconds: 30));
        _prefetchedNextHash = null;
        _status = '暂时失败，稍后重试';
        return;
      }
      done++;
    }
    if (version == _preloadVersion) {
      _status = done == 0 ? '无需预取' : '已就绪 $done 首';
    }
  }

  // Playback controls
  Future<void> play() async {
    _sessionCompleted = false;

    // macOS specific: Ensure completion check timer is running

    final track = currentTrack;
    if (track != null && !_isSwitchingTrack) {
      _loadedPositionKey ??= positionKeyFor(track, _sessionOwnerKey);
    }
    final playback = _player.play();
    _updatePlaybackState();
    await persistPlaybackPosition();

    // macOS specific: Check if track completed immediately (workaround for immediate completion bug)

    // just_audio completes this Future when playback is paused, stopped, or
    // reaches the end. Keep observing errors without blocking callers for the
    // lifetime of the track.
    unawaited(
      playback.catchError((Object error, StackTrace stackTrace) {
        _log.captureOutput('[Audio] Playback failed: $error');
      }),
    );
  }

  Future<void> pause() async {
    await _player.pause();
    _updatePlaybackState();
    await persistPlaybackPosition();
  }

  Future<void> stop() async {
    _leaveTrack();
    AudioTools.setLoop(null);
    ++_loadGeneration;
    CacheService.playingHash = null;
    CacheService.schedule();
    _isSwitchingTrack = false;
    _trackLoadingController.add(false);
    _resetPreload();
    await _streamSource?.stop();
    await _player.stop();
    CacheService.schedule();
    _updatePlaybackState();
    await persistPlaybackPosition();
  }

  Future<void> seek(Duration position) async {
    // macOS specific: Reset completion flag when seeking to allow new completion detection

    final region = AudioTools.loop.value;
    if (region != null &&
        (position.inMilliseconds < region.start ||
            position.inMilliseconds >= region.end)) {
      AudioTools.setLoop(null);
    }
    await _player.seek(position);
    _updatePlaybackState();
    await persistPlaybackPosition();
  }

  Future<void> seekForward(Duration duration) async {
    final currentPosition = _player.position;
    final totalDuration = _player.duration;
    if (totalDuration != null) {
      final newPosition = currentPosition + duration;
      await seek(newPosition > totalDuration ? totalDuration : newPosition);
    }
  }

  Future<void> seekBackward(Duration duration) async {
    final currentPosition = _player.position;
    final newPosition = currentPosition - duration;
    await seek(newPosition < Duration.zero ? Duration.zero : newPosition);
  }

  Future<void> skipToNext() async {
    if (_queue.isNotEmpty && _currentIndex < _queue.length - 1) {
      await _switchToIndexAndPlay(_currentIndex + 1);
    } else {
      // No next track available
      throw Exception('没有下一首可播放');
    }
  }

  Future<void> skipToPrevious() async {
    if (_queue.isNotEmpty && _currentIndex > 0) {
      await _switchToIndexAndPlay(_currentIndex - 1);
    } else {
      // No previous track available
      throw Exception('没有上一首可播放');
    }
  }

  Future<void> skipToIndex(int index) async {
    if (index >= 0 && index < _queue.length) {
      await _switchToIndexAndPlay(index);
    }
  }

  Future<void> _switchToIndexAndPlay(int index) async {
    final previousIndex = _currentIndex;
    _currentIndex = index;
    try {
      if (!await _loadTrack(_queue[_currentIndex])) return;
      await play();
    } catch (_) {
      _currentIndex = previousIndex;
      rethrow;
    }
  }

  Future<void> removeTrackAt(int index) async {
    if (index < 0 || index >= _queue.length) return;

    final wasCurrent = index == _currentIndex;
    final currentTrackId = (_queue.isNotEmpty && _currentIndex < _queue.length)
        ? _queue[_currentIndex].id
        : null;

    _resetPreload();
    _queue.removeAt(index);
    _queueController.add(List.from(_queue));

    if (_queue.isEmpty) {
      _currentIndex = 0;
      await stop();
      _currentTrackController.add(null);
      await _clearPlaybackSession();
      return;
    }

    if (wasCurrent) {
      if (_currentIndex >= _queue.length) {
        _currentIndex = _queue.length - 1;
      }
      if (!await _loadTrack(_queue[_currentIndex])) return;
      await play();
      return;
    }

    if (currentTrackId != null) {
      final updatedIndex = _queue.indexWhere(
        (track) => track.id == currentTrackId,
      );
      if (updatedIndex != -1) {
        _currentIndex = updatedIndex;
      }
    }
    await persistPlaybackSession();
  }

  Future<void> moveTrack(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= _queue.length) return;

    // onReorderItem 已按移除原条目后的列表计算目标位置。
    newIndex = newIndex.clamp(0, _queue.length - 1);

    if (oldIndex == newIndex) return;

    final currentTrackId = (_queue.isNotEmpty && _currentIndex < _queue.length)
        ? _queue[_currentIndex].id
        : null;

    _resetPreload();
    final track = _queue.removeAt(oldIndex);
    _queue.insert(newIndex, track);

    if (currentTrackId != null) {
      final updatedIndex = _queue.indexWhere(
        (element) => element.id == currentTrackId,
      );
      if (updatedIndex != -1) {
        _currentIndex = updatedIndex;
      }
    }

    _queueController.add(List.from(_queue));
    await persistPlaybackSession();
  }

  Future<Map<String, int>> appendTracks(List<AudioTrack> tracks) async {
    final indexMap = <String, int>{};
    if (tracks.isEmpty) return indexMap;

    if (_queue.isEmpty) {
      if (!await updateQueue(tracks)) return indexMap;
      for (var i = 0; i < _queue.length; i++) {
        indexMap[_queue[i].id] = i;
      }
      return indexMap;
    }

    final existingIndex = <String, int>{};
    for (var i = 0; i < _queue.length; i++) {
      existingIndex[_queue[i].id] = i;
    }

    bool appended = false;
    for (final track in tracks) {
      final existing = existingIndex[track.id];
      if (existing != null) {
        indexMap[track.id] = existing;
        continue;
      }

      _resetPreload();
      _queue.add(track);
      final newIndex = _queue.length - 1;
      existingIndex[track.id] = newIndex;
      indexMap[track.id] = newIndex;
      appended = true;
    }

    if (appended) {
      _queueController.add(List.from(_queue));
      await persistPlaybackSession();
    }

    // Ensure we still report indexes for tracks that already existed
    for (final track in tracks) {
      indexMap[track.id] ??=
          existingIndex[track.id] ??
          _queue.indexWhere((element) => element.id == track.id);
    }

    return indexMap;
  }

  void _checkpointPlaybackSession(Duration position) {
    if (_queue.isEmpty ||
        _isRestoringSession ||
        _isSwitchingTrack ||
        _sessionCompleted) {
      return;
    }

    final positionMs = position.inMilliseconds;
    if ((positionMs - _lastSessionPositionMs).abs() <
        _sessionCheckpointInterval.inMilliseconds) {
      return;
    }
    _lastSessionPositionMs = positionMs;
    unawaited(persistPlaybackPosition());
  }

  Future<void> persistPlaybackSession() {
    if (_queue.isEmpty ||
        _isRestoringSession ||
        _isSwitchingTrack ||
        _sessionCompleted) {
      return _sessionWrite;
    }

    final snapshot = PlaybackSessionSnapshot(
      queue: List<AudioTrack>.from(_queue),
      currentIndex: _currentIndex,
      position: _player.position,
      ownerKey: _sessionOwnerKey ??= _currentSessionOwnerKey() ?? '',
    );
    if (snapshot.ownerKey.isEmpty) return _sessionWrite;
    _lastSessionPositionMs = snapshot.position.inMilliseconds;
    return _enqueueSessionWrite(() => _playbackSessionStore.save(snapshot));
  }

  Future<void> persistPlaybackPosition() {
    if (_queue.isEmpty || _isRestoringSession || _sessionCompleted) {
      return _sessionWrite;
    }
    final position = _player.position;
    _lastSessionPositionMs = position.inMilliseconds;
    final key = _loadedPositionKey;
    return _enqueueSessionWrite(() async {
      await _playbackSessionStore.savePosition(position);
      if (key != null) await _writeProgress(key, position.inMilliseconds);
    });
  }

  Future<void> _clearPlaybackSession() {
    return _enqueueSessionWrite(_playbackSessionStore.clear);
  }

  Future<void> _enqueueSessionWrite(Future<void> Function() operation) {
    _sessionWrite = _sessionWrite.then((_) => operation()).catchError((error) {
      _log.captureOutput('[AudioSession] Failed to persist session: $error');
    });
    return _sessionWrite;
  }

  Future<void> restorePlaybackSession() async {
    final snapshot = await _playbackSessionStore.load();
    if (snapshot == null) return;
    final currentOwnerKey = _currentSessionOwnerKey();
    if (currentOwnerKey == null || snapshot.ownerKey != currentOwnerKey) {
      await _clearPlaybackSession();
      return;
    }

    _isRestoringSession = true;
    _sessionCompleted = false;
    _sessionOwnerKey = currentOwnerKey;
    try {
      _queue
        ..clear()
        ..addAll(snapshot.queue.map(_refreshStoredTrackCredentials));
      _currentIndex = snapshot.currentIndex;
      _queueController.add(List<AudioTrack>.from(_queue));
      _log.captureOutput(
        '[AudioSession] Loading restored source at index=$_currentIndex',
      );
      if (!await _loadTrack(
        _queue[_currentIndex],
        emitCurrentTrack: false,
        deferRemote: true,
      )) {
        return;
      }

      var restoredPosition = snapshot.position;
      final trackDuration = duration;
      if (trackDuration != null &&
          trackDuration > Duration.zero &&
          restoredPosition >= trackDuration) {
        restoredPosition = trackDuration - const Duration(milliseconds: 1);
      }
      await _player.seek(restoredPosition);
      _lastSessionPositionMs = restoredPosition.inMilliseconds;
      _updatePlaybackState();
      _currentTrackController.add(_queue[_currentIndex]);
      _log.captureOutput(
        '[AudioSession] Restored ${_queue.length} tracks at '
        'index=$_currentIndex position=${restoredPosition.inMilliseconds}ms',
      );
    } catch (error) {
      _log.captureOutput('[AudioSession] Failed to restore session: $error');
      await clearQueue();
    } finally {
      _isRestoringSession = false;
    }
  }

  static String? _currentSessionOwnerKey() {
    final host = StorageService.getString(
      'server_host',
    )?.trim().replaceFirst(RegExp(r'/+$'), '').toLowerCase();
    final userName = StorageService.getMap(
      'current_user',
    )?['name']?.toString().trim();
    if (host == null || host.isEmpty || userName == null || userName.isEmpty) {
      return null;
    }
    return '$host\n$userName';
  }

  AudioTrack _refreshStoredTrackCredentials(AudioTrack track) {
    return track.copyWith(
      url: _refreshStoredUrlToken(track.url) ?? track.url,
      artworkUrl: _refreshStoredUrlToken(track.artworkUrl),
      lyricUrl: _refreshStoredUrlToken(track.lyricUrl),
    );
  }

  String? _refreshStoredUrlToken(String? value) {
    if (value == null || value.isEmpty) return value;
    final token = StorageService.getString('auth_token');
    if (token == null || token.isEmpty) return value;

    final uri = Uri.tryParse(value);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        !uri.queryParameters.containsKey('token')) {
      return value;
    }
    return uri
        .replace(queryParameters: {...uri.queryParameters, 'token': token})
        .toString();
  }

  // Getters and Streams
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;
  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration?> get durationStream =>
      _player.durationStream.map((value) => value ?? currentTrack?.duration);
  Stream<List<AudioTrack>> get queueStream => _queueController.stream;
  Stream<AudioTrack?> get currentTrackStream => _currentTrackController.stream;
  Stream<bool> get trackLoadingStream => _trackLoadingController.stream;

  Duration get position => _player.position;
  Duration? get duration => _player.duration ?? currentTrack?.duration;
  bool get playing => _player.playing;
  PlayerState get playerState => _player.playerState;

  AudioTrack? get currentTrack =>
      _queue.isNotEmpty && _currentIndex < _queue.length
      ? _queue[_currentIndex]
      : null;

  List<AudioTrack> get queue => List.unmodifiable(_queue);
  int get currentIndex => _currentIndex;

  bool get hasNext => _currentIndex < _queue.length - 1;
  bool get hasPrevious => _currentIndex > 0;

  // Audio settings
  Future<void> setRepeatMode(LoopMode mode) async {
    // Store the mode at app level
    _resetPreload();
    _appLoopMode = mode;
    // Always keep the player's loop mode off to prevent single-track looping
    // We handle all repeat logic in the app layer via playerStateStream listener
    await _player.setLoopMode(LoopMode.off);
  }

  Future<void> setShuffleMode(bool enabled) async {
    await _player.setShuffleModeEnabled(enabled);
  }

  Future<void> setVolume(double volume) async {
    _userVolume = volume.clamp(0.0, 1.0).toDouble();
    await _applyOutputLevel();
  }

  Future<void> updateAudioGain(double decibels) async {
    _audioGainDecibels = AudioGainSettings.normalize(decibels);
    await _applyOutputLevel();
  }

  Future<void> _applyOutputLevel() async {
    final gainDecibels = _audioPassthroughEnabled
        ? AudioGainSettings.defaultDecibels
        : _audioGainDecibels;

    {
      final effectiveVolume =
          _userVolume * AudioGainSettings.linearMultiplier(gainDecibels);
      await _player.setVolume(effectiveVolume);
      return;
    }
  }

  Future<void> setSpeed(double speed) async {
    await _player.setSpeed(speed.clamp(0.5, 2.0));
  }

  // Privacy mode settings
  /// 更新防社死设置
  Future<void> updatePrivacySettings({
    required bool enabled,
    required bool maskTitle,
    required String customTitle,
  }) async {
    _privacyEnabled = enabled;
    _privacyMaskTitle = maskTitle;
    _privacyCustomTitle = customTitle;

    // 如果当前有正在播放的音轨，立即更新媒体信息
    if (currentTrack != null) {
      await _updateMediaItem(
        currentTrack!,
        privacyEnabled: _privacyEnabled,
        maskTitle: _privacyMaskTitle,
        customTitle: _privacyCustomTitle,
      );
    }
  }

  /// 更新下一首预加载阈值，null 表示关闭预加载。
  void updatePreloadThreshold(Duration? threshold) {
    if (threshold != null && threshold < Duration.zero) {
      threshold = Duration.zero;
    }
    _resetPreload();
    _preloadThreshold = threshold;
    if (threshold == null) {
      _prefetchedNextHash = null;
      CacheService.cancelPreloads();
      _log.captureOutput('[Audio] 预加载下一首已关闭');
    } else {
      _log.captureOutput('[Audio] 预加载阈值已更新: ${threshold.inSeconds} 秒');
    }
  }

  // Cleanup
  Future<void> dispose() async {
    _leaveTrack();
    _resetPreload();
    DownloadService.instance.playbackBusy(false);
    ++_loadGeneration;
    CacheService.playingHash = null;
    CacheService.schedule();
    _prefetchedNextHash = null;
    CacheService.cancelPreloads();
    await persistPlaybackPosition();
    await _releaseStream();
    await _cleanupTempPlaybackFile();
    await _queueController.close();
    await _currentTrackController.close();
    await _player.dispose();
  }

  Future<void> _cleanupTempPlaybackFile() async {
    if (_tempPlaybackFilePath == null) return;
    try {
      final tempFile = File(_tempPlaybackFilePath!);
      if (await tempFile.exists()) {
        await tempFile.delete();
        _log.captureOutput('[Audio] 已删除临时音频文件: $_tempPlaybackFilePath');
      }
    } catch (e) {
      _log.captureOutput('[Audio] 删除临时音频文件失败: $e');
    } finally {
      _tempPlaybackFilePath = null;
    }
  }

  Future<String?> _prepareLocalPlaybackPath(String originalPath) async {
    final lowerPath = originalPath.toLowerCase();
    final shouldInspect =
        lowerPath.endsWith('.wav') ||
        lowerPath.endsWith('.flac') ||
        lowerPath.endsWith('.m4a') ||
        lowerPath.endsWith('.aac') ||
        lowerPath.endsWith('.ogg') ||
        lowerPath.endsWith('.opus') ||
        lowerPath.endsWith('.mp3');

    if (!shouldInspect) {
      return null;
    }

    final file = File(originalPath);
    final directory = file.parent;
    final baseName = p.basenameWithoutExtension(originalPath);
    final ext = p.extension(originalPath);

    // 检查文件名是否包含非 ASCII 字符（可能导致 MPV 崩溃）
    final hasNonAscii = baseName.codeUnits.any((c) => c > 127);

    // 检查是否有同名字幕文件
    bool hasLyricFile = false;
    for (final lyricExt in _lyricExtensions) {
      final lyricPath = p.join(directory.path, '$baseName$lyricExt');
      final lyricFile = File(lyricPath);
      if (await lyricFile.exists()) {
        hasLyricFile = true;
        _log.captureOutput('[Audio] 检测到同名字幕文件: $lyricPath');
        break;
      }
    }

    // 如果有非 ASCII 字符或同名字幕文件，复制到临时目录使用纯 ASCII 文件名
    if (hasNonAscii || hasLyricFile) {
      final reason = hasNonAscii ? '文件名含非ASCII字符' : '存在同名字幕文件';
      _log.captureOutput('[Audio] $reason，需要使用临时文件');

      final tempDir = await _getTempAudioDirectory();
      // 使用纯 ASCII 文件名：时间戳 + 简单哈希
      final hash = originalPath.hashCode.abs().toRadixString(16);
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final newName = 'audio_${timestamp}_$hash$ext';
      final tempPath = p.join(tempDir.path, newName);

      try {
        await file.copy(tempPath);
        _tempPlaybackFilePath = tempPath;
        _log.captureOutput('[Audio] 已复制音频到临时路径: $tempPath');
        return tempPath;
      } catch (e) {
        _log.captureOutput('[Audio] 复制文件失败: $e');
        return null;
      }
    }

    return null;
  }

  /// AVFoundation may reject the historical hash-based `.audio` cache because
  /// it has no media extension. Keep that cache format for compatibility, but
  /// give Darwin a temporary copy with the track's real extension.
  Future<bool> _tryPlayCachedAudio(String cachePath, AudioTrack track) async {
    final generation = _loadGeneration;
    try {
      await _player.setFilePath(cachePath);
      _log.captureOutput('[Audio] 使用缓存文件播放: ${track.title}');
      return true;
    } catch (error) {
      if (generation != _loadGeneration) return false;
      _log.captureOutput('[Audio] 缓存文件无法播放，清除后回退到远程流: $error');
      try {
        final hash = track.hash;
        if (hash != null && hash.isNotEmpty) {
          await CacheService.invalidateAudioCache(hash);
        }
      } catch (invalidateError) {
        _log.captureOutput('[Audio] 清除失效音频缓存失败: $invalidateError');
      }
      await _cleanupTempPlaybackFile();
      return false;
    }
  }

  String? _remoteAudioUrlForHash(String hash) {
    final host = StorageService.getString(
      'server_host',
    )?.trim().replaceFirst(RegExp(r'/+$'), '');
    if (host == null || host.isEmpty) return null;

    final normalizedHost =
        host.startsWith('http://') || host.startsWith('https://')
        ? host
        : 'https://$host';
    final token = StorageService.getString('auth_token');
    final uri = Uri.parse('$normalizedHost/api/media/stream/$hash');
    return token == null || token.isEmpty
        ? uri.toString()
        : uri.replace(queryParameters: {'token': token}).toString();
  }

  Future<Directory> _getTempAudioDirectory() async {
    if (_tempAudioDirectory != null) return _tempAudioDirectory!;
    final dir = Directory(
      p.join(Directory.systemTemp.path, 'kiloguard_audio_temp'),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _tempAudioDirectory = dir;
    return dir;
  }
}

// Custom AudioHandler for system integration
class _AudioPlayerHandler extends BaseAudioHandler with SeekHandler {
  final AudioPlayerService _service;

  _AudioPlayerHandler(this._service);

  @override
  Future<void> play() => _service.play();

  @override
  Future<void> pause() async {
    await _service.pause();
    // 系统通知栏/锁屏暂停时也要立即落盘历史
    PlaybackHistoryService.instance.onPaused();
  }

  @override
  Future<void> stop() async {
    await _service.stop();
    // 系统通知栏停止时立即落盘历史
    PlaybackHistoryService.instance.onStopped();
  }

  @override
  Future<void> onTaskRemoved() async {
    await stop();
  }

  @override
  Future<void> seek(Duration position) async {
    await _service.seek(position);
    // 系统通知栏/锁屏 seek 时立即落盘历史
    PlaybackHistoryService.instance.onSeekCommitted(position);
  }

  @override
  Future<void> skipToNext() => _service.skipToNext();

  @override
  Future<void> skipToPrevious() => _service.skipToPrevious();
}
