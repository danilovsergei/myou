import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:myou_client/player/player_backend.dart';

class _FakePlayerPlatform implements PlatformPlayer {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeNativePlayer extends _FakePlayerPlatform implements NativePlayer {
  final List<(String, String)> setProperties = [];
  final List<List<String>> commands = [];
  Future<void> Function(String key, String value)? onSetProperty;

  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    setProperties.add((property, value));
    final hook = onSetProperty;
    if (hook != null) {
      await hook(property, value);
    }
  }

  @override
  Future<String> getProperty(String property, {bool waitForInitialization = true}) async => '';

  @override
  Future<void> command(List<String> args, {bool waitForInitialization = true}) async {
    commands.add(args);
  }
}

class _FakePlayerStream implements PlayerStream {
  final logCtrl = StreamController<PlayerLog>.broadcast();
  final videoParamsCtrl = StreamController<VideoParams>.broadcast();
  final widthCtrl = StreamController<int?>.broadcast();
  final heightCtrl = StreamController<int?>.broadcast();
  final tracksCtrl = StreamController<Tracks>.broadcast();
  final audioParamsCtrl = StreamController<AudioParams>.broadcast();
  final errorCtrl = StreamController<String>.broadcast();
  final playingCtrl = StreamController<bool>.broadcast();
  final positionCtrl = StreamController<Duration>.broadcast();
  final durationCtrl = StreamController<Duration>.broadcast();
  final bufferingCtrl = StreamController<bool>.broadcast();

  @override
  Stream<PlayerLog> get log => logCtrl.stream;
  @override
  Stream<VideoParams> get videoParams => videoParamsCtrl.stream;
  @override
  Stream<int?> get width => widthCtrl.stream;
  @override
  Stream<int?> get height => heightCtrl.stream;
  @override
  Stream<Tracks> get tracks => tracksCtrl.stream;
  @override
  Stream<AudioParams> get audioParams => audioParamsCtrl.stream;
  @override
  Stream<String> get error => errorCtrl.stream;
  @override
  Stream<bool> get playing => playingCtrl.stream;
  @override
  Stream<Duration> get position => positionCtrl.stream;
  @override
  Stream<Duration> get duration => durationCtrl.stream;
  @override
  Stream<bool> get buffering => bufferingCtrl.stream;

  Future<void> closeAll() async {
    await Future.wait([
      logCtrl.close(),
      videoParamsCtrl.close(),
      widthCtrl.close(),
      heightCtrl.close(),
      tracksCtrl.close(),
      audioParamsCtrl.close(),
      errorCtrl.close(),
      playingCtrl.close(),
      positionCtrl.close(),
      durationCtrl.close(),
      bufferingCtrl.close(),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer implements Player {
  final _FakeNativePlayer native = _FakeNativePlayer();
  final _FakePlayerStream fakeStream = _FakePlayerStream();
  final List<String> audioTrackUris = [];
  final List<String> openedUris = [];
  PlayerState currentState = const PlayerState(
    tracks: Tracks(video: [VideoTrack('1', null, null)]),
  );
  Future<void> Function(AudioTrack track)? onSetAudioTrack;
  int playCalls = 0;
  int disposeCalls = 0;

  @override
  PlatformPlayer? get platform => native;
  @override
  PlayerStream get stream => fakeStream;
  @override
  PlayerState get state => currentState;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (playable is Media) openedUris.add(playable.uri);
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    audioTrackUris.add(track.id);
    final hook = onSetAudioTrack;
    if (hook != null) {
      await hook(track);
    }
  }

  @override
  Future<void> play() async {
    playCalls++;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await fakeStream.closeAll();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('MediaKitPlayerBackend', () {
    test('computeAspectRatioFromVideoParams avoids double-swapping state dimensions', () {
      expect(
        MediaKitPlayerBackend.computeAspectRatioFromVideoParams(
          const VideoParams(dw: 1920, dh: 1080, rotate: 90),
          stateWidth: 1080,
          stateHeight: 1920,
        ),
        closeTo(9 / 16, 0.001),
      );
      expect(
        MediaKitPlayerBackend.computeAspectRatioFromVideoParams(
          const VideoParams(aspect: 16 / 9, rotate: 270),
          stateWidth: 1080,
          stateHeight: 1920,
        ),
        closeTo(9 / 16, 0.001),
      );
      expect(
        MediaKitPlayerBackend.computeAspectRatioFromVideoParams(
          const VideoParams(rotate: 90),
          stateWidth: 1080,
          stateHeight: 1920,
        ),
        closeTo(9 / 16, 0.001),
      );
    });

    test('open() stops configuring stale mpv defaults when superseded mid-loop', () async {
      final player = _FakePlayer();
      final backend = MediaKitPlayerBackend(player: player);
      addTearDown(backend.dispose);

      final firstStarted = Completer<void>();
      final firstGate = Completer<void>();
      addTearDown(() {
        if (!firstGate.isCompleted) firstGate.complete();
      });
      var blockedOnce = false;
      player.native.onSetProperty = (key, value) async {
        if (!blockedOnce && key == 'cache') {
          blockedOnce = true;
          if (!firstStarted.isCompleted) firstStarted.complete();
          await firstGate.future;
        }
      };

      final open1 = backend.open('https://example.com/v1');
      await firstStarted.future;
      final open2 = backend.open('https://example.com/v2');
      firstGate.complete();
      await Future.wait([open1, open2]);

      expect(player.openedUris, ['https://example.com/v2']);
    });

    test('setExternalAudio A -> B -> A while B is in flight re-selects A and removes B', () async {
      final player = _FakePlayer();
      final backend = MediaKitPlayerBackend(player: player);
      addTearDown(backend.dispose);

      await backend.setExternalAudio('https://example.com/a');
      expect(player.audioTrackUris, ['https://example.com/a']);

      final bStarted = Completer<void>();
      final bRelease = Completer<void>();
      addTearDown(() {
        if (!bRelease.isCompleted) bRelease.complete();
      });

      player.onSetAudioTrack = (track) async {
        if (track.id == 'https://example.com/b') {
          player.currentState = const PlayerState(
            tracks: Tracks(
              video: [VideoTrack('1', null, null)],
              audio: [AudioTrack('ext-a', 'external', null), AudioTrack('ext-b', 'external', null)],
            ),
          );
          if (!bStarted.isCompleted) bStarted.complete();
          await bRelease.future;
        }
      };

      final switchToB = backend.setExternalAudio('https://example.com/b');
      await bStarted.future;
      final switchBackToA = backend.setExternalAudio('https://example.com/a');
      await pumpEventQueue();
      bRelease.complete();
      await Future.wait([switchToB, switchBackToA]);

      expect(player.audioTrackUris, [
        'https://example.com/a',
        'https://example.com/b',
        'https://example.com/a',
      ]);
      expect(
        player.native.commands,
        containsAll([
          ['audio-remove', 'ext-a'],
          ['audio-remove', 'ext-b'],
        ]),
      );
    });

    test('dispose() makes subsequent playback calls no-ops and is idempotent', () async {
      final player = _FakePlayer();
      final backend = MediaKitPlayerBackend(player: player);

      await backend.dispose();
      await backend.dispose();
      await backend.play();
      await backend.open('https://example.com/v');

      expect(player.disposeCalls, 1);
      expect(player.playCalls, 0);
      expect(player.openedUris, isEmpty);
    });
  });
}
