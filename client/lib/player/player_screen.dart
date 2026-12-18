import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/video_models.dart';
import '../services/media_service_bridge.dart';
import '../services/proxy_client.dart';
import '../ui/tv_focusable.dart';
import 'player_backend.dart';
import 'player_lifecycle_coordinator.dart';

class PlayerScreen extends StatefulWidget {
  final RecommendedVideo video;
  final ProxyClient proxyClient;
  final bool isTv;
  final PlayerBackend? playerBackend;
  final MediaServiceBridge? mediaServiceBridge;

  const PlayerScreen({
    super.key,
    required this.video,
    required this.proxyClient,
    required this.isTv,
    this.playerBackend,
    this.mediaServiceBridge,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> with WidgetsBindingObserver {
  late final PlayerBackend _backend;
  late final bool _ownsBackend;
  late final MediaServiceBridge _mediaBridge;
  late final bool _ownsMediaBridge;
  late final PlayerLifecycleCoordinator _lifecycleCoordinator;

  StreamSubscription<bool>? _playingSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<String>? _mediaCommandSub;

  Timer? _controlsHideTimer;
  Timer? _seekCommitTimer;

  List<VideoStreamOption> _streams = const [];
  VideoStreamOption? _selectedStream;
  String _audioUrl = '';
  bool _loading = true;
  bool _buffering = false;
  String? _error;
  bool _showControls = true;
  bool _isPlaying = false;
  bool _isExiting = false;
  bool _pendingResumePlay = false;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration? _dragSeekPosition;
  Duration? _tvPendingSeek;

  final FocusNode _rootFocusNode = FocusNode(debugLabel: 'player_root');
  final FocusNode _playButtonFocusNode = FocusNode(debugLabel: 'player_play_pause');
  final FocusNode _progressFocusNode = FocusNode(debugLabel: 'player_progress_bar');

  static bool get _isTestBinding {
    try {
      return WidgetsBinding.instance.runtimeType.toString().contains('Automated');
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _ownsBackend = widget.playerBackend == null;
    _backend = widget.playerBackend ?? MediaKitPlayerBackend();

    _ownsMediaBridge = widget.mediaServiceBridge == null;
    _mediaBridge = widget.mediaServiceBridge ?? MediaServiceBridge(enabledOverride: !widget.isTv && !kIsWeb && Platform.isAndroid);

    _position = _backend.position;
    _duration = widget.video.durationSeconds != null
        ? Duration(seconds: widget.video.durationSeconds!)
        : _backend.duration;

    _lifecycleCoordinator = PlayerLifecycleCoordinator(
      isAndroidProvider: () => !kIsWeb && Platform.isAndroid && _ownsBackend,
      isPlayingProvider: () => _backend.isPlaying,
      allowBackgroundAudio: !widget.isTv,
      setProperty: _backend.setProperty,
      pausePlayer: _backend.pause,
      onSetScreenWakelock: _setWakelock,
    );

    _bindStreams();
    _loadAndPlay();
  }

  void _setWakelock(bool enabled) {
    if (_isTestBinding || kIsWeb) return;
    try {
      if (enabled) {
        WakelockPlus.enable();
      } else {
        WakelockPlus.disable();
      }
    } catch (_) {}
  }

  void _bindStreams() {
    _playingSub = _backend.playingStream.listen((playing) {
      if (!mounted) return;
      setState(() => _isPlaying = playing);
      if (playing) {
        _scheduleControlsAutoHide();
        if (!_lifecycleCoordinator.isBackgrounded) {
          _setWakelock(true);
        }
      } else {
        _controlsHideTimer?.cancel();
        _setWakelock(false);
      }
      _syncMediaNotification(playing);
    });

    _positionSub = _backend.positionStream.listen((pos) {
      if (!mounted || _dragSeekPosition != null) return;
      setState(() => _position = pos);
    });

    _durationSub = _backend.durationStream.listen((dur) {
      if (!mounted || dur <= Duration.zero) return;
      setState(() => _duration = dur);
    });

    _bufferingSub = _backend.bufferingStream.listen((buffering) {
      if (!mounted) return;
      setState(() => _buffering = buffering);
    });

    _errorSub = _backend.errorStream.listen((err) {
      if (!mounted || err.trim().isEmpty) return;
      debugPrint('[MYOU_PLAYER] Stream error: $err');
    });

    _mediaCommandSub = _mediaBridge.commands.listen((cmd) async {
      switch (cmd) {
        case 'play':
          await _backend.play();
          break;
        case 'pause':
          await _backend.pause();
          break;
        case 'toggle':
          await _backend.playOrPause();
          break;
        case 'stop':
          await _handleExit();
          break;
      }
    });
  }

  Future<void> _syncMediaNotification(bool playing) async {
    if (widget.isTv || _isExiting) return;
    await _mediaBridge.startOrUpdate(
      title: widget.video.title,
      channel: widget.video.channel,
      isPlaying: playing,
    );
  }

  Future<void> _loadAndPlay({
    bool refresh = false,
    VideoStreamOption? overrideStream,
    Duration? startAt,
  }) async {
    setState(() {
      _loading = true;
      _error = null;
      _showControls = true;
    });

    try {
      final resolved = overrideStream != null
          ? null
          : await widget.proxyClient.resolveVideo(widget.video.id, refresh: refresh);

      if (!mounted || _isExiting) return;

      if (resolved != null) {
        _streams = resolved.videoStreams;
        _audioUrl = resolved.audioUrl;
        if (resolved.durationSeconds != null && resolved.durationSeconds! > 0) {
          _duration = Duration(seconds: resolved.durationSeconds!);
        }
      }

      if (_streams.isEmpty) {
        setState(() {
          _loading = false;
          _error = 'No playable video streams found.';
        });
        return;
      }

      final chosen = overrideStream ?? _pickDefaultStream(_streams);
      _selectedStream = chosen;

      await _lifecycleCoordinator.ensureSurfaceAttached();
      await _backend.open(chosen.url, start: startAt);
      if (!mounted || _isExiting) return;
      if (!chosen.hasAudio && _audioUrl.isNotEmpty) {
        await _backend.setExternalAudio(_audioUrl);
      }

      if (_lifecycleCoordinator.isBackgrounded) {
        if (widget.isTv) {
          _pendingResumePlay = true;
          setState(() {
            _loading = false;
            _isPlaying = false;
          });
          return;
        }
        await _backend.setProperty('vid', 'no');
      }

      await _backend.play();

      if (!mounted) return;
      setState(() {
        _loading = false;
        _isPlaying = true;
      });
      _scheduleControlsAutoHide();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  VideoStreamOption _pickDefaultStream(List<VideoStreamOption> streams) {
    final prefer1080 = streams.where((s) => s.height <= 1080);
    return prefer1080.isNotEmpty ? prefer1080.first : streams.first;
  }

  void _scheduleControlsAutoHide() {
    _controlsHideTimer?.cancel();
    if (!_isPlaying) return;
    _controlsHideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _isPlaying && _dragSeekPosition == null && _tvPendingSeek == null) {
        setState(() => _showControls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) {
      _scheduleControlsAutoHide();
    }
  }

  Future<void> _togglePlayPause() async {
    setState(() => _isPlaying = !_isPlaying);
    _scheduleControlsAutoHide();
    await _backend.playOrPause();
  }

  void _tvSeekBy(int deltaSeconds) {
    final base = _tvPendingSeek ?? _position;
    final maxMs = _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 1;
    final nextMs = (base.inMilliseconds + deltaSeconds * 1000).clamp(0, maxMs);
    final target = Duration(milliseconds: nextMs);

    setState(() {
      _showControls = true;
      _tvPendingSeek = target;
    });
    _controlsHideTimer?.cancel();
    _seekCommitTimer?.cancel();
    _seekCommitTimer = Timer(const Duration(milliseconds: 250), () async {
      final commitTarget = _tvPendingSeek;
      if (commitTarget == null) return;
      await _backend.seek(commitTarget);
      if (mounted) {
        setState(() {
          _position = commitTarget;
          _tvPendingSeek = null;
        });
        _scheduleControlsAutoHide();
      }
    });
  }

  Future<void> _selectQuality(VideoStreamOption option) async {
    if (_selectedStream?.formatId == option.formatId) return;
    final currentPos = _position;
    await _loadAndPlay(overrideStream: option, startAt: currentPos);
  }

  Future<void> _handleExit() async {
    if (_isExiting) return;
    _isExiting = true;
    _controlsHideTimer?.cancel();
    _seekCommitTimer?.cancel();
    _setWakelock(false);
    try {
      await _lifecycleCoordinator.detachForExit();
    } catch (_) {}
    try {
      await _backend.stop();
    } catch (_) {}
    try {
      await _mediaBridge.stop();
    } catch (_) {}
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleCoordinator.onAppLifecycleStateChanged(state);
    if (state == AppLifecycleState.resumed && _pendingResumePlay && !_isExiting) {
      _pendingResumePlay = false;
      _backend.play();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controlsHideTimer?.cancel();
    _seekCommitTimer?.cancel();
    _playingSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _bufferingSub?.cancel();
    _errorSub?.cancel();
    _mediaCommandSub?.cancel();
    _rootFocusNode.dispose();
    _playButtonFocusNode.dispose();
    _progressFocusNode.dispose();
    _lifecycleCoordinator.dispose();
    _setWakelock(false);
    if (_ownsBackend) {
      _backend.dispose();
    }
    if (_ownsMediaBridge) {
      _mediaBridge.dispose();
    }
    super.dispose();
  }

  static String _formatDuration(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final hours = total ~/ 3600;
    final minutes = (total % 3600) ~/ 60;
    final seconds = total % 60;
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  KeyEventResult _handleRootKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isWakeKey = key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.gameButtonSelect ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.mediaPlayPause;
    if (!isWakeKey) return KeyEventResult.ignored;

    final controlsVisible = _showControls || !_isPlaying || _loading || _error != null;
    if (!controlsVisible) {
      setState(() => _showControls = true);
      _scheduleControlsAutoHide();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _playButtonFocusNode.requestFocus();
      });
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.mediaPlayPause) {
      _togglePlayPause();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final effectivePos = _dragSeekPosition ?? _tvPendingSeek ?? _position;
    final totalMs = _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 1;
    final clampedPosMs = effectivePos.inMilliseconds.clamp(0, totalMs);
    final controlsVisible = _showControls || !_isPlaying || _loading || _error != null;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleExit();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _rootFocusNode,
          autofocus: widget.isTv,
          onKeyEvent: _handleRootKeyEvent,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggleControls,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Center(
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: _backend.buildVideoView(
                      onSurfaceCreated: _lifecycleCoordinator.onSurfaceCreated,
                      onSurfaceChanged: _lifecycleCoordinator.onSurfaceChanged,
                      onSurfaceDestroyed: _lifecycleCoordinator.onSurfaceDestroyed,
                    ),
                  ),
                ),

                if (_loading || _buffering)
                  const Center(
                    child: CircularProgressIndicator(color: Color(0xFFFF0033)),
                  ),

                if (_error != null)
                  _buildErrorOverlay(),

                if (controlsVisible && _error == null) ...[
                  _buildTopBar(),
                  if (!_loading) _buildCenterPlayButton(),
                  _buildBottomProgressBar(
                    effectivePos: Duration(milliseconds: clampedPosMs),
                    totalMs: totalMs,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.black.withValues(alpha: 0.8),
              Colors.transparent,
            ],
          ),
        ),
        padding: EdgeInsets.fromLTRB(
          12,
          MediaQuery.paddingOf(context).top + 8,
          12,
          16,
        ),
        child: Row(
          children: [
            IconButton(
              key: const Key('player_back_button'),
              onPressed: _handleExit,
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              tooltip: 'Back to videos',
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.video.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    widget.video.channel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.grey[300], fontSize: 12),
                  ),
                ],
              ),
            ),
            if (_streams.length > 1 && _selectedStream != null)
              PopupMenuButton<VideoStreamOption>(
                color: const Color(0xFF1E1E24),
                onSelected: _selectQuality,
                itemBuilder: (_) => _streams
                    .map(
                      (s) => PopupMenuItem<VideoStreamOption>(
                        value: s,
                        child: Text(
                          '${s.height}p',
                          style: TextStyle(
                            color: s.formatId == _selectedStream?.formatId
                                ? const Color(0xFFFF0033)
                                : Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    )
                    .toList(),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Text(
                    '${_selectedStream!.height}p',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCenterPlayButton() {
    final icon = Icon(
      _isPlaying ? Icons.pause : Icons.play_arrow,
      color: Colors.white,
      size: widget.isTv ? 46 : 38,
    );

    if (widget.isTv) {
      return Center(
        child: TvFocusable(
          key: const Key('player_play_pause_button'),
          focusNode: _playButtonFocusNode,
          autoFocus: true,
          onDown: () => _progressFocusNode.requestFocus(),
          borderRadius: BorderRadius.circular(100),
          normalBackgroundColor: Colors.black.withValues(alpha: 0.65),
          normalBorderColor: Colors.white24,
          focusedBackgroundColor: const Color(0xFF0D7FF2),
          focusedBorderColor: Colors.white,
          focusedBorderWidth: 3.0,
          scaleFactor: 1.12,
          padding: const EdgeInsets.all(18),
          onTap: _togglePlayPause,
          child: icon,
        ),
      );
    }

    return Center(
      child: Material(
        color: Colors.black.withValues(alpha: 0.6),
        shape: const CircleBorder(),
        child: IconButton(
          key: const Key('player_play_pause_button'),
          onPressed: _togglePlayPause,
          padding: const EdgeInsets.all(16),
          icon: icon,
        ),
      ),
    );
  }

  Widget _buildBottomProgressBar({
    required Duration effectivePos,
    required int totalMs,
  }) {
    final progress = (effectivePos.inMilliseconds / totalMs).clamp(0.0, 1.0);

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              Colors.black.withValues(alpha: 0.88),
              Colors.transparent,
            ],
          ),
        ),
        padding: EdgeInsets.fromLTRB(
          widget.isTv ? 32 : 16,
          16,
          widget.isTv ? 32 : 16,
          MediaQuery.paddingOf(context).bottom + (widget.isTv ? 24 : 12),
        ),
        child: widget.isTv
            ? TvFocusable(
                key: const Key('tv_progress_bar_focusable'),
                focusNode: _progressFocusNode,
                onUp: () => _playButtonFocusNode.requestFocus(),
                onLeft: () => _tvSeekBy(-10),
                onRight: () => _tvSeekBy(10),
                onTap: _togglePlayPause,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                normalBackgroundColor: Colors.black.withValues(alpha: 0.45),
                normalBorderColor: Colors.white12,
                focusedBackgroundColor: Colors.black.withValues(alpha: 0.85),
                focusedBorderColor: const Color(0xFF0D7FF2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(
                      value: progress,
                      minHeight: 6,
                      backgroundColor: Colors.white24,
                      color: const Color(0xFFFF0033),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _formatDuration(effectivePos),
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                        ),
                        Text(
                          _formatDuration(_duration),
                          style: TextStyle(color: Colors.grey[300], fontSize: 13),
                        ),
                      ],
                    ),
                  ],
                ),
              )
            : Row(
                children: [
                  Text(
                    _formatDuration(effectivePos),
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: const Color(0xFFFF0033),
                        inactiveTrackColor: Colors.white24,
                        thumbColor: const Color(0xFFFF0033),
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                        trackHeight: 3,
                      ),
                      child: Slider(
                        value: effectivePos.inMilliseconds.toDouble().clamp(0, totalMs.toDouble()),
                        min: 0,
                        max: totalMs.toDouble(),
                        onChangeStart: (v) {
                          _controlsHideTimer?.cancel();
                          setState(() => _dragSeekPosition = Duration(milliseconds: v.round()));
                        },
                        onChanged: (v) {
                          setState(() => _dragSeekPosition = Duration(milliseconds: v.round()));
                        },
                        onChangeEnd: (v) async {
                          final target = Duration(milliseconds: v.round());
                          setState(() {
                            _position = target;
                            _dragSeekPosition = null;
                          });
                          await _backend.seek(target);
                          _scheduleControlsAutoHide();
                        },
                      ),
                    ),
                  ),
                  Text(
                    _formatDuration(_duration),
                    style: TextStyle(color: Colors.grey[300], fontSize: 12),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildErrorOverlay() {
    return Container(
      color: Colors.black.withValues(alpha: 0.9),
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: Color(0xFFFF5252), size: 44),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 14),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                children: [
                  OutlinedButton(
                    onPressed: _handleExit,
                    child: const Text('Back'),
                  ),
                  ElevatedButton.icon(
                    onPressed: () => _loadAndPlay(refresh: true),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFF0033),
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
