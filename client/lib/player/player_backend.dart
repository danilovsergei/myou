import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:native_surface_view/native_surface_view.dart';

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

class MediaKitPlayerBackend implements PlayerBackend {
  late final Player _player;
  VideoController? _videoController;

  MediaKitPlayerBackend() {
    _player = Player(
      configuration: const PlayerConfiguration(
        osc: false,
        title: 'Myou',
        bufferSize: 32 * 1024 * 1024,
      ),
    );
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
  Future<void> setProperty(String key, String value) async {
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await platform.setProperty(key, value);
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
    await _configureMpvDefaults();
    await _player.open(
      Media(url, start: start),
      play: false,
    );
  }

  @override
  Future<void> setExternalAudio(String audioUrl) async {
    if (audioUrl.isEmpty) return;
    await _player.setAudioTrack(AudioTrack.uri(audioUrl));
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> playOrPause() => _player.playOrPause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> stop() => _player.stop();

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
  Future<void> dispose() => _player.dispose();
}
