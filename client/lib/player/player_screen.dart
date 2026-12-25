import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:myou_protocol/myou_protocol.dart';
import '../services/app_settings_service.dart';
import '../services/external_link_service.dart';
import '../services/log_service.dart';
import '../services/media_service_bridge.dart';
import '../services/proxy_client.dart';
import '../services/video_share_service.dart';
import '../services/youtube_link_parser.dart';
import '../ui/app_theme.dart';
import '../ui/channel_screen.dart';
import '../ui/diagnostics_screen.dart';
import '../ui/playlist_videos_screen.dart';
import '../ui/related_videos_widgets.dart';
import '../ui/tv_focusable.dart';
import 'player_backend.dart';
import 'player_controller.dart';
import 'player_dialogs.dart';
import 'player_overlay_widgets.dart';
import 'player_portrait_details.dart';
import 'player_state.dart';
import 'player_subtitle_widgets.dart';
import 'player_top_bar.dart';

export 'player_state.dart'
    show PlayerTiming, kDefaultPlaybackSpeed, kPlaybackSpeedOptions, formatPlaybackSpeed;

class PlayerEnvironment extends InheritedWidget {
  final PlayerBackend Function()? backendFactory;
  final MediaServiceBridge? mediaServiceBridge;
  final bool? isAndroid;
  final PlayerTiming timing;

  const PlayerEnvironment({
    super.key,
    this.backendFactory,
    this.mediaServiceBridge,
    this.isAndroid,
    this.timing = const PlayerTiming(),
    required super.child,
  });

  static PlayerEnvironment? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PlayerEnvironment>();

  @override
  bool updateShouldNotify(PlayerEnvironment oldWidget) =>
      backendFactory != oldWidget.backendFactory ||
      mediaServiceBridge != oldWidget.mediaServiceBridge ||
      isAndroid != oldWidget.isAndroid ||
      timing != oldWidget.timing;
}

class PlayerScreen extends StatefulWidget {
  final RecommendedVideo video;
  final ProxyClient proxyClient;
  final AppSettingsService? settingsService;
  final bool isTv;
  final Duration? initialPosition;
  final ValueChanged<RecommendedVideo>? onSelectRelatedVideo;

  const PlayerScreen({
    super.key,
    required this.video,
    required this.proxyClient,
    this.settingsService,
    required this.isTv,
    this.initialPosition,
    this.onSelectRelatedVideo,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> with WidgetsBindingObserver {
  late final PlayerController _controller;
  final GlobalKey _videoViewKey = GlobalKey();
  final PlayerFocusNodes _focusNodes = PlayerFocusNodes();

  bool _showRelatedCarousel = false;
  bool _isOpeningShare = false;
  bool _isOpeningLink = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final env = PlayerEnvironment.maybeOf(context);
    _controller = PlayerController(
      video: widget.video,
      proxyClient: widget.proxyClient,
      settingsService: widget.settingsService,
      isTv: widget.isTv,
      initialPosition: widget.initialPosition,
      playerBackend: env?.backendFactory?.call() ?? MediaKitPlayerBackend(),
      mediaServiceBridge: env?.mediaServiceBridge,
      isAndroid: env?.isAndroid,
      timing: env?.timing ?? const PlayerTiming(),
      onShowMessage: (message) {
        if (!mounted || _controller.isExiting) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      },
      onExitRequested: () => unawaited(
        _handleExit(forceExit: true).catchError((Object e) {
          LogService.instance.log('[MYOU_PLAYER] exit request failed: $e');
        }),
      ),
    )..start();
  }

  @override
  void didUpdateWidget(covariant PlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isTv != widget.isTv) {
      _controller.updateIsTv(widget.isTv);
    }
  }

  void _openRelatedCarousel() {
    if (_controller.engagement.relatedVideos.isEmpty ||
        _showRelatedCarousel ||
        _controller.session.error != null) {
      return;
    }
    _controller.setControlsAutoHideSuspended(true);
    setState(() => _showRelatedCarousel = true);
    if (widget.isTv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _showRelatedCarousel) {
          _focusNodes.firstRelatedCard.requestFocus();
        }
      });
    }
  }

  void _closeRelatedCarousel() {
    if (!_showRelatedCarousel) return;
    setState(() => _showRelatedCarousel = false);
    if (widget.isTv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _focusNodes.progress.requestFocus();
        }
      });
    }
    _controller.setControlsAutoHideSuspended(false);
  }

  PlayerScreen _buildNextPlayerScreen(RecommendedVideo next, {Duration? initialPosition}) =>
      PlayerScreen(
        video: next,
        proxyClient: widget.proxyClient,
        settingsService: widget.settingsService,
        isTv: widget.isTv,
        initialPosition: initialPosition,
        onSelectRelatedVideo: widget.onSelectRelatedVideo,
      );

  Future<void> _openVideo(RecommendedVideo next, {Duration? initialPosition}) async {
    if (_controller.isExiting) return;
    _controller.pauseControlsAutoHide();
    await _controller.stopAndCleanupPlayback();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => _buildNextPlayerScreen(next, initialPosition: initialPosition),
      ),
    );
  }

  Future<void> _openRelatedVideo(RecommendedVideo next) async {
    if (_controller.isExiting) return;
    LogService.instance.log('[MYOU_PLAYER] Switching to related video ${next.id} (${next.title})');
    final callback = widget.onSelectRelatedVideo;
    if (callback != null) {
      _controller.pauseControlsAutoHide();
      await _controller.stopAndCleanupPlayback();
      if (!mounted) return;
      callback(next);
      return;
    }
    await _openVideo(next);
  }

  Future<void> _handleDescriptionLinkTap(String url) async {
    if (_controller.isExiting || _isOpeningLink) return;
    final parsedYt = YouTubeLinkParser.parse(url);
    if (parsedYt != null && parsedYt.videoId == widget.video.id) {
      if (parsedYt.startAt != null) {
        await _controller.seek.seekToPosition(parsedYt.startAt!);
      }
      return;
    }

    _isOpeningLink = true;
    try {
      if (parsedYt != null) {
        LogService.instance.log(
          '[MYOU_PLAYER] Opening YouTube link from description: ${parsedYt.videoId}',
        );
        await _openVideo(parsedYt.toPlaceholderVideo(), initialPosition: parsedYt.startAt);
        return;
      }

      final parsedChannel = YouTubeLinkParser.parseChannel(url);
      if (parsedChannel != null) {
        LogService.instance.log(
          '[MYOU_PLAYER] Opening YouTube channel from description: ${parsedChannel.channelId}',
        );
        await _openChannel(
          channelId: parsedChannel.channelId,
          initialChannelName: parsedChannel.displayName,
        );
        return;
      }

      final parsedPlaylist = YouTubeLinkParser.parsePlaylist(url);
      if (parsedPlaylist != null) {
        LogService.instance.log(
          '[MYOU_PLAYER] Opening YouTube playlist from description: ${parsedPlaylist.playlistId}',
        );
        await _openPlaylist(parsedPlaylist.playlistId);
        return;
      }

      await openExternalUrlWithFeedback(context, url);
    } finally {
      _isOpeningLink = false;
    }
  }

  Future<void> _openTvPicker(PlayerTvPicker picker) => switch (picker) {
    PlayerTvPicker.chapters => _openTvChaptersDialog(),
    PlayerTvPicker.audioTrack => _openTvAudioTrackDialog(),
    PlayerTvPicker.subtitles => _openTvSubtitlesDialog(),
    PlayerTvPicker.speed => _openTvPlaybackSpeedDialog(),
    PlayerTvPicker.quality => _openTvQualityDialog(),
  };

  Future<void> _runTvPicker<T>({
    required FocusNode focusNode,
    required Future<T?> Function() showDialog,
    required Future<void> Function(T selected) onSelected,
  }) async {
    _controller.pauseControlsAutoHide();
    final selected = await showDialog();
    if (!mounted || _controller.isExiting) return;
    if (selected != null) {
      await onSelected(selected);
    }
    if (mounted && !_controller.isExiting) {
      focusNode.requestFocus();
      _controller.scheduleControlsAutoHide();
    }
  }

  Future<void> _openTvQualityDialog() async {
    if (_controller.session.streams.length < 2 ||
        _controller.session.loading ||
        _controller.isExiting) {
      return;
    }
    await _runTvPicker<VideoStreamOption>(
      focusNode: _focusNodes.quality,
      showDialog: () => showPlayerTvQualityDialog(
        context,
        streams: _controller.session.streams,
        selectedStream: _controller.session.selectedStream,
      ),
      onSelected: _controller.session.selectQuality,
    );
  }

  Future<void> _openTvAudioTrackDialog() async {
    if (_controller.session.loading ||
        _controller.isExiting ||
        !_controller.session.showAudioTrackPicker) {
      return;
    }
    await _runTvPicker<AudioTrackOption>(
      focusNode: _focusNodes.audioTrack,
      showDialog: () => showPlayerTvAudioTrackDialog(
        context,
        audioTracks: _controller.session.audioTracks,
        selectedAudioTrack: _controller.session.selectedAudioTrack,
      ),
      onSelected: _controller.session.selectAudioTrack,
    );
  }

  Future<void> _openTvSubtitlesDialog() async {
    if (_controller.isExiting || !_controller.subtitles.hasSubtitles) return;
    _controller.pauseControlsAutoHide();
    final choice = await showPlayerTvSubtitlesDialog(
      context,
      primaryTracks: _controller.subtitles.primaryTracks,
      translatedTracks: _controller.subtitles.translatedTracks,
      selectedTrack: _controller.subtitles.selectedTrack,
    );
    if (!mounted || _controller.isExiting) return;
    switch (choice) {
      case SubtitleOffChoice():
        await _controller.subtitles.selectTrack(null);
      case SubtitleTrackChoice(:final track):
        await _controller.subtitles.selectTrack(track);
      case SubtitleOpenTranslateChoice():
        final translated = await showPlayerTvAutoTranslateDialog(
          context,
          translatedTracks: _controller.subtitles.translatedTracks,
          selectedTrack: _controller.subtitles.selectedTrack,
        );
        if (translated != null && mounted && !_controller.isExiting) {
          await _controller.subtitles.selectTrack(translated);
        }
      case null:
        break;
    }
    if (mounted && !_controller.isExiting) {
      _focusNodes.subtitles.requestFocus();
      _controller.scheduleControlsAutoHide();
    }
  }

  Future<void> _openTvPlaybackSpeedDialog() async {
    if (_controller.session.loading || _controller.isExiting || _controller.session.isLive) return;
    await _runTvPicker<double>(
      focusNode: _focusNodes.speed,
      showDialog: () =>
          showPlayerTvSpeedDialog(context, playbackSpeed: _controller.session.playbackSpeed),
      onSelected: _controller.session.selectPlaybackSpeed,
    );
  }

  Future<void> _openChaptersSheet() async {
    if (_controller.session.chapters.isEmpty ||
        _controller.session.loading ||
        _controller.session.error != null ||
        _controller.isExiting) {
      return;
    }
    _controller.pauseControlsAutoHide();
    final selected = await showPlayerChaptersBottomSheet(
      context,
      chapters: _controller.session.chapters,
      position: _controller.positionListenable.value,
    );
    if (selected != null && mounted && !_controller.isExiting) {
      await _controller.seek.seekToChapter(selected);
    } else if (mounted && !_controller.isExiting) {
      _controller.scheduleControlsAutoHide();
    }
  }

  Future<void> _openTvChaptersDialog() async {
    if (_controller.session.chapters.isEmpty ||
        _controller.session.loading ||
        _controller.session.error != null ||
        _controller.isExiting) {
      return;
    }
    await _runTvPicker<VideoChapter>(
      focusNode: _focusNodes.chapters,
      showDialog: () => showPlayerTvChaptersDialog(
        context,
        chapters: _controller.session.chapters,
        position: _controller.positionListenable.value,
      ),
      onSelected: _controller.seek.seekToChapter,
    );
  }

  void _openDiagnostics() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            DiagnosticsScreen(proxyBaseUrl: widget.proxyClient.baseUrl, isTv: widget.isTv),
      ),
    );
  }

  Future<void> _handleExit({bool forceExit = false}) async {
    if (_controller.isExiting) return;
    if (!forceExit && _showRelatedCarousel) {
      _closeRelatedCarousel();
      return;
    }
    LogService.instance.log('[MYOU_PLAYER] Exiting player screen');
    _controller.pauseControlsAutoHide();
    await _controller.stopAndCleanupPlayback();
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _handlePortraitShare() async {
    if (_controller.isExiting || _isOpeningShare) return;
    _isOpeningShare = true;
    try {
      final currentPos = _controller.positionListenable.value;
      final canShareTimestamp = !_controller.session.isLive && currentPos.inSeconds > 0;
      if (!canShareTimestamp) {
        await shareVideoWithFeedback(
          context,
          videoId: widget.video.id,
          title: _controller.session.title,
        );
        return;
      }

      final choice = await showPlayerShareDialog(
        context,
        videoId: widget.video.id,
        currentPosition: currentPos,
      );
      if (choice == null || !mounted || _controller.isExiting) return;
      await shareVideoWithFeedback(
        context,
        videoId: widget.video.id,
        title: _controller.session.title,
        timestamp: choice > Duration.zero ? choice : null,
      );
    } finally {
      _isOpeningShare = false;
    }
  }

  Future<void> _openChannel({required String channelId, String initialChannelName = ''}) async {
    if (channelId.isEmpty || _controller.isExiting) return;
    _controller.pauseControlsAutoHide();
    await _controller.stopAndCleanupPlayback();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => ChannelScreen(
          channelId: channelId,
          initialChannelName: initialChannelName,
          proxyClient: widget.proxyClient,
          settingsService: widget.settingsService,
          isTv: widget.isTv,
        ),
      ),
    );
  }

  Future<void> _openPlaylist(String playlistId) async {
    if (playlistId.isEmpty || _controller.isExiting) return;
    _controller.pauseControlsAutoHide();
    await _controller.stopAndCleanupPlayback();
    if (!mounted) return;
    final proxyClient = widget.proxyClient;
    final settingsService = widget.settingsService;
    final isTv = widget.isTv;
    final onSelectRelatedVideo = widget.onSelectRelatedVideo;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (playlistContext) => PlaylistVideosScreen(
          playlist: PlaylistSummary(id: playlistId, title: 'Playlist'),
          proxyClient: proxyClient,
          settingsService: settingsService,
          isTv: isTv,
          onSelectVideo: (next) {
            Navigator.of(playlistContext).push(
              MaterialPageRoute<void>(
                builder: (_) => PlayerScreen(
                  video: next,
                  proxyClient: proxyClient,
                  settingsService: settingsService,
                  isTv: isTv,
                  onSelectRelatedVideo: onSelectRelatedVideo,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _openAuthorChannel() async {
    if (_controller.session.channelId.isEmpty || _controller.isExiting) return;
    LogService.instance.log(
      '[MYOU_PLAYER] Opening channel ${_controller.session.channelId} (${_controller.session.channel})',
    );
    await _openChannel(
      channelId: _controller.session.channelId,
      initialChannelName: _controller.session.channel,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _controller.handleAppLifecycleStateChanged(state);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusNodes.dispose();
    _controller.dispose();
    super.dispose();
  }

  KeyEventResult _handleRootKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isWakeKey =
        isTvSelectKey(key) ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.mediaPlayPause;
    if (!isWakeKey) return KeyEventResult.ignored;

    if (_showRelatedCarousel) {
      if (key == LogicalKeyboardKey.mediaPlayPause) {
        unawaited(
          _controller.togglePlayPause().catchError((Object e) {
            LogService.instance.log('[MYOU_PLAYER] mediaPlayPause toggle failed: $e');
          }),
        );
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (!_controller.effectiveControlsVisible) {
      _controller.showControls();
      _controller.scheduleControlsAutoHide();
      if (key == LogicalKeyboardKey.mediaPlayPause) {
        unawaited(
          _controller.togglePlayPause().catchError((Object e) {
            LogService.instance.log('[MYOU_PLAYER] mediaPlayPause toggle failed: $e');
          }),
        );
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          final targetFocus = _controller.showLoadingCover
              ? _focusNodes.progress
              : _focusNodes.play;
          targetFocus.requestFocus();
        }
      });
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.mediaPlayPause) {
      unawaited(
        _controller.togglePlayPause().catchError((Object e) {
          LogService.instance.log('[MYOU_PLAYER] mediaPlayPause toggle failed: $e');
        }),
      );
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final showLoadingCover = _controller.showLoadingCover;
        final controlsVisible = _controller.effectiveControlsVisible;
        final size = MediaQuery.sizeOf(context);
        final isPortraitPhone = !widget.isTv && size.height > size.width;

        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              unawaited(
                _handleExit().catchError((Object e) {
                  LogService.instance.log('[MYOU_PLAYER] exit handler failed: $e');
                }),
              );
            }
          },
          child: Scaffold(
            backgroundColor: isPortraitPhone ? AppColors.scaffoldBg : Colors.black,
            body: Focus(
              focusNode: _focusNodes.root,
              autofocus: widget.isTv,
              onKeyEvent: _handleRootKeyEvent,
              child: isPortraitPhone
                  ? SafeArea(
                      child: Column(
                        children: [
                          Container(
                            key: const Key('portrait_video_viewport'),
                            color: Colors.black,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: _controller.toggleControls,
                              child: _buildVideoViewport(
                                showLoadingCover: showLoadingCover,
                                controlsVisible: controlsVisible,
                                compact: true,
                              ),
                            ),
                          ),
                          Expanded(
                            child: PlayerPortraitDetailsPanel(
                              controller: _controller,
                              onOpenAuthorChannel: _openAuthorChannel,
                              onShare: _handlePortraitShare,
                              onTapDescriptionLink: _handleDescriptionLinkTap,
                              onSelectRelatedVideo: _openRelatedVideo,
                            ),
                          ),
                        ],
                      ),
                    )
                  : GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (_showRelatedCarousel) {
                          _closeRelatedCarousel();
                        } else {
                          _controller.toggleControls();
                        }
                      },
                      onVerticalDragEnd: (!widget.isTv && _controller.session.error == null)
                          ? (details) {
                              final velocity = details.primaryVelocity ?? 0;
                              if (velocity < -200) {
                                _openRelatedCarousel();
                              } else if (velocity > 200) {
                                _closeRelatedCarousel();
                              }
                            }
                          : null,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Center(
                            child: _buildVideoViewport(
                              showLoadingCover: showLoadingCover,
                              controlsVisible: controlsVisible,
                              compact: false,
                            ),
                          ),
                          if (_controller.session.error != null) _buildErrorOverlay(compact: false),
                          if (controlsVisible &&
                              _controller.session.error == null &&
                              !_showRelatedCarousel) ...[
                            _buildTopBar(compact: false),
                            if (!showLoadingCover) _buildCenterPlayButton(),
                            _buildBottomProgressBar(compact: false),
                          ],
                          if (_showRelatedCarousel && _controller.session.error == null)
                            FullscreenRelatedCarousel(
                              videos: _controller.engagement.relatedVideos,
                              isTv: widget.isTv,
                              firstCardFocusNode: _focusNodes.firstRelatedCard,
                              onDismiss: _closeRelatedCarousel,
                              onSelectVideo: _openRelatedVideo,
                            ),
                        ],
                      ),
                    ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildVideoViewport({
    required bool showLoadingCover,
    required bool controlsVisible,
    required bool compact,
  }) {
    final stack = Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(
          color: Colors.black,
          child: Center(
            child: AspectRatio(
              key: const Key('android_video_aspect_ratio'),
              aspectRatio: _controller.diagnostics.videoAspectRatio,
              child: KeyedSubtree(
                key: _videoViewKey,
                child: _controller.backend.buildVideoView(
                  onSurfaceCreated: (wid) {
                    unawaited(
                      _controller.lifecycleCoordinator.onSurfaceCreated(wid).catchError((Object e) {
                        LogService.instance.log('[LIFECYCLE] onSurfaceCreated failed: $e');
                      }),
                    );
                  },
                  onSurfaceChanged: _controller.lifecycleCoordinator.onSurfaceChanged,
                  onSurfaceDestroyed: _controller.lifecycleCoordinator.onSurfaceDestroyed,
                ),
              ),
            ),
          ),
        ),
        PlayerSubtitleOverlay(
          controller: _controller,
          compact: compact,
          controlsVisible: controlsVisible,
          hidden: !compact && _showRelatedCarousel,
        ),
        if (showLoadingCover) PlayerLoadingCover(thumbnailUrl: widget.video.thumbnailUrl),
        if (!showLoadingCover && _controller.buffering && _controller.session.error == null)
          const Center(child: CircularProgressIndicator(color: AppColors.brandRed)),
        if (widget.settingsService != null)
          PlayerDiagnosticsPill(
            controller: _controller,
            settingsService: widget.settingsService!,
            compact: compact,
            controlsVisible: controlsVisible,
          ),
        if (compact && _controller.session.error != null) _buildErrorOverlay(compact: true),
        if (compact && controlsVisible && _controller.session.error == null) ...[
          _buildTopBar(compact: true),
          if (!showLoadingCover) _buildCenterPlayButton(),
          _buildBottomProgressBar(compact: true),
        ],
      ],
    );
    return compact ? AspectRatio(aspectRatio: 16 / 9, child: stack) : stack;
  }

  Widget _buildTopBar({required bool compact}) => PlayerTopBar(
    controller: _controller,
    focusNodes: _focusNodes,
    compact: compact,
    onExit: _handleExit,
    onOpenDiagnostics: _openDiagnostics,
    onOpenTvPicker: _openTvPicker,
  );

  Widget _buildCenterPlayButton() => PlayerCenterPlayButton(
    isTv: widget.isTv,
    isPlaying: _controller.isPlaying,
    focusNodes: _focusNodes,
    onTogglePlayPause: _controller.togglePlayPause,
  );

  Widget _buildBottomProgressBar({required bool compact}) => PlayerBottomProgressBar(
    controller: _controller,
    focusNodes: _focusNodes,
    compact: compact,
    showRelatedCarousel: _showRelatedCarousel,
    onOpenRelatedCarousel: _openRelatedCarousel,
    onOpenChaptersSheet: _openChaptersSheet,
  );

  Widget _buildErrorOverlay({required bool compact}) => PlayerErrorOverlay(
    isTv: widget.isTv,
    compact: compact,
    error: _controller.session.error!,
    onExit: _handleExit,
    onOpenDiagnostics: _openDiagnostics,
    onRetry: () => _controller.session.loadAndPlay(
      refresh: true,
      startAt: _controller.session.isLive ? null : _controller.session.currentResumePosition,
    ),
  );
}
