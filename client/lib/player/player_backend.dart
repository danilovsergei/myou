import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:native_surface_view/native_surface_view.dart';

import '../services/log_service.dart';

abstract class PlayerBackend {
  bool get isPlaying;
  Duration get position;
  Duration get duration;

  Stream<bool> get playingStream;
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get bufferingStream;
  Stream<String> get errorStream;

  Future<void> setProperty(String key, String value);
  Future<void> open(String url, {Duration? start});
  Future<void> setExternalAudio(String audioUrl);
  Future<void> play();
  Future<void> pause();
  Future<void> playOrPause();
  Future<void> seek(Duration position);
  Future<void> stop();

  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  });

  Future<void> dispose();
}

/// Optional interface for backends that signal when the first video frame is rendered.
abstract interface class FirstFrameAwarePlayerBackend {
  Stream<bool> get firstFrameStream;
}

class MediaKitPlayerBackend implements PlayerBackend, FirstFrameAwarePlayerBackend {
  late final Player _player;
  VideoController? _videoController;
  final List<StreamSubscription<dynamic>> _logSubs = [];
  final StreamController<bool> _firstFrameCtrl = StreamController<bool>.broadcast();
  bool _firstFrameNotified = false;
  bool _configuringOpen = false;
  bool _voDetached = false;
  String? _activeExternalAudioUrl;

  @visibleForTesting
  static bool isFirstFrameLog(String prefix, String text) {
    if (prefix != 'cplayer') return false;
    return text.contains('first video frame after restart shown') ||
        (text.contains('playback restart complete') && text.contains('video=playing'));
  }

  @visibleForTesting
  static bool shouldResetFirstFrameNotification(
    String key,
    String value, {
    bool voDetached = false,
    bool configuringOpen = false,
  }) =>
      !configuringOpen &&
      !voDetached &&
      ((key == 'vid' && value == 'auto') || (key == 'vo' && value == 'gpu'));

  MediaKitPlayerBackend() {
    _player = Player(
      configuration: const PlayerConfiguration(
        osc: false,
        title: 'Myou',
        logLevel: MPVLogLevel.v,
        bufferSize: 32 * 1024 * 1024,
      ),
    );
    _logSubs.addAll([
      _player.stream.log.listen((event) {
        LogService.instance.log('[MPV] ${event.prefix}: ${event.text}');
        if (!_firstFrameNotified && isFirstFrameLog(event.prefix, event.text)) {
          _firstFrameNotified = true;
          if (!_firstFrameCtrl.isClosed) {
            _firstFrameCtrl.add(true);
          }
        }
      }),
      _player.stream.tracks.listen((tracks) {
        final v = tracks.video.map((t) => '${t.id}:${t.title ?? ""}').join(',');
        final a = tracks.audio.map((t) => '${t.id}:${t.title ?? ""}').join(',');
        LogService.instance.log('[MPV_TRACKS] video=[$v] audio=[$a]');
      }),
      _player.stream.audioParams.listen((ap) {
        LogService.instance.log(
          '[MPV_AUDIO] format=${ap.format}, rate=${ap.sampleRate}, channels=${ap.channels}',
        );
      }),
      _player.stream.error.listen((err) {
        if (err.trim().isNotEmpty) {
          LogService.instance.log('[MPV_ERROR] $err');
        }
      }),
    ]);

    if (kIsWeb || !Platform.isAndroid) {
      _videoController = VideoController(_player);
    }
  }

  @override
  bool get isPlaying => _player.state.playing;
  @override
  Duration get position => _player.state.position;
  @override
  Duration get duration => _player.state.duration;

  @override
  Stream<bool> get playingStream => _player.stream.playing;
  @override
  Stream<Duration> get positionStream => _player.stream.position;
  @override
  Stream<Duration> get durationStream => _player.stream.duration;
  @override
  Stream<bool> get bufferingStream => _player.stream.buffering;
  @override
  Stream<String> get errorStream => _player.stream.error;
  @override
  Stream<bool> get firstFrameStream => _firstFrameCtrl.stream;

  @override
  Future<void> setProperty(String key, String value) async {
    if (key == 'vo' && value == 'null') {
      _voDetached = true;
    } else if (key == 'vo' && value == 'gpu') {
      _voDetached = false;
    }
    if (shouldResetFirstFrameNotification(
      key,
      value,
      voDetached: _voDetached,
      configuringOpen: _configuringOpen,
    )) {
      _firstFrameNotified = false;
    }
    try {
      final platform = _player.platform;
      if (platform is NativePlayer) {
        await platform.setProperty(key, value);
      }
    } catch (e) {
      LogService.instance.log('[MPV] setProperty($key=$value) error: $e');
    }
  }

  Future<void> _configureMpvDefaults() async {
    await setProperty('load-scripts', 'no');
    await setProperty('ytdl', 'no');
    await setProperty('tls-verify', 'no');
    await setProperty('cache', 'yes');
    await setProperty('cache-on-disk', 'no');
    await setProperty('force-seekable', 'yes');
    await setProperty('demuxer-max-bytes', '33554432');
    await setProperty('demuxer-max-back-bytes', '8388608');
    await setProperty('demuxer-readahead-secs', '20');
    await setProperty('stream-lavf-o', 'reconnect=1,reconnect_delay_max=5');

    if (!kIsWeb && Platform.isAndroid) {
      await setProperty('ao', 'aaudio,audiotrack,opensles');
      await setProperty('hwdec', 'auto');
      await setProperty('hwdec-codecs', 'all');
    }
  }

  @override
  Future<void> open(String url, {Duration? start}) async {
    LogService.instance.log('[MYOU_PLAYER] mpv open: $url (start=${start?.inSeconds ?? 0}s)');
    // Suppress stale first-frame logs from any previous stream while configuring options.
    _activeExternalAudioUrl = null;
    _configuringOpen = true;
    _firstFrameNotified = true;
    if (!_firstFrameCtrl.isClosed) {
      _firstFrameCtrl.add(false);
    }
    try {
      await _configureMpvDefaults();
    } finally {
      _configuringOpen = false;
    }
    _firstFrameNotified = false;
    await _player.open(
      Media(url, start: start),
      play: false,
    );
  }

  @override
  Future<void> setExternalAudio(String audioUrl) async {
    if (audioUrl.isEmpty || audioUrl == _activeExternalAudioUrl) return;
    final isLiveSwitch = _activeExternalAudioUrl != null;
    final oldExternalIds = isLiveSwitch
        ? _player.state.tracks.audio
            .where((t) => t.id != 'auto' && t.id != 'no' && t.title == 'external')
            .map((t) => t.id)
            .toList()
        : const <String>[];
    LogService.instance.log('[MYOU_PLAYER] mpv setExternalAudio: $audioUrl (replace=$isLiveSwitch)');
    await _player.setAudioTrack(AudioTrack.uri(audioUrl));
    _activeExternalAudioUrl = audioUrl;
    if (oldExternalIds.isNotEmpty) {
      final platform = _player.platform;
      if (platform is NativePlayer) {
        for (final id in oldExternalIds) {
          try {
            await platform.command(['audio-remove', id]);
          } catch (e) {
            LogService.instance.log('[MPV] audio-remove($id) error: $e');
          }
        }
      }
    }
  }

  @override
  Future<void> play() {
    LogService.instance.log('[MYOU_PLAYER] mpv play()');
    return _player.play();
  }

  @override
  Future<void> pause() {
    LogService.instance.log('[MYOU_PLAYER] mpv pause()');
    return _player.pause();
  }

  @override
  Future<void> playOrPause() {
    LogService.instance.log('[MYOU_PLAYER] mpv playOrPause()');
    return _player.playOrPause();
  }

  @override
  Future<void> seek(Duration position) {
    LogService.instance.log('[MYOU_PLAYER] mpv seek(${position.inSeconds}s)');
    return _player.seek(position);
  }

  @override
  Future<void> stop() {
    _activeExternalAudioUrl = null;
    LogService.instance.log('[MYOU_PLAYER] mpv stop()');
    return _player.stop();
  }

  @override
  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  }) {
    if (!kIsWeb && Platform.isAndroid) {
      return NativeSurfaceView(
        player: _player,
        controls: NoVideoControls,
        onSurfaceCreated: onSurfaceCreated,
        onSurfaceChanged: onSurfaceChanged,
        onSurfaceDestroyed: onSurfaceDestroyed,
      );
    }
    final controller = _videoController;
    if (controller == null) return const SizedBox.shrink();
    return Video(controller: controller, controls: NoVideoControls);
  }

  @override
  Future<void> dispose() async {
    for (final sub in _logSubs) {
      await sub.cancel();
    }
    _logSubs.clear();
    await _firstFrameCtrl.close();
    await _player.dispose();
  }
}
