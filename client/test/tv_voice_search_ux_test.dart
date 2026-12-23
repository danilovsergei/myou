import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/services/voice_input_service.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeVoiceKeyBridge implements VoicePlatformBridge, VoiceKeyPlatformBridge {
  @override
  void Function(double level)? onLevel;

  @override
  void Function(Uint8List wavBytes)? onRecordingComplete;

  @override
  void Function(String code, String message)? onRecordingError;

  @override
  void Function()? onVoiceKeyPressed;

  final List<bool> voiceKeyEnabledCalls = [];
  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;

  @override
  Future<void> setVoiceKeyEnabled(bool enabled) async {
    voiceKeyEnabledCalls.add(enabled);
  }

  @override
  Future<void> startRecording() async {
    startCalls++;
  }

  @override
  Future<void> stopRecording() async {
    stopCalls++;
  }

  @override
  Future<void> cancelRecording() async {
    cancelCalls++;
  }

  @override
  Future<String> recognizeSpeechFallback() async => '';

  @override
  void dispose() {
    onLevel = null;
    onRecordingComplete = null;
    onRecordingError = null;
    onVoiceKeyPressed = null;
  }
}

class _FakeProxyClient extends ProxyClient {
  Future<String> Function(Uint8List bytes)? onTranscribe;
  Future<List<RecommendedVideo>> Function(String query)? onSearch;
  final List<String> searchedQueries = [];
  List<RecommendedVideo> browseVideos = const [];

  _FakeProxyClient() : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<String> transcribeAudio(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (onTranscribe != null) return onTranscribe!(audioBytes);
    return '';
  }

  @override
  Future<List<RecommendedVideo>> searchVideos(
    String query, {
    int limit = 30,
    bool refresh = false,
  }) async {
    searchedQueries.add(query);
    if (onSearch != null) return onSearch!(query);
    return const [];
  }

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30, bool refresh = false}) async =>
      browseVideos;

  @override
  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async =>
      ChannelVideosData(
        channelId: channelId,
        channelName: 'Demo Channel',
        avatarUrl: '',
        videos: browseVideos,
      );

  @override
  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 30,
    bool refresh = false,
  }) async =>
      PlaylistVideosData(
        playlistId: playlistId,
        title: 'Demo Playlist',
        subtitle: '',
        videos: browseVideos,
      );
}

Uint8List _sampleWav() => Uint8List(44 + 64);

const _sampleVideo = RecommendedVideo(
  id: 'vid_1',
  title: 'Sample Video',
  channel: 'Sample Channel',
  thumbnailUrl: '',
  durationSeconds: 180,
  durationText: '3:00',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('TV mode focuses single search pill, hides Mic & submit buttons & TextField, and does not auto-start listening',
      (tester) async {
    final proxy = _FakeProxyClient();
    final bridge = _FakeVoiceKeyBridge();
    final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
    addTearDown(voiceService.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          proxyClient: proxy,
          isTv: true,
          onSelectVideo: (_) {},
          voiceInputService: voiceService,
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('search_voice_button')), findsNothing);
    expect(find.byKey(const Key('search_query_button')), findsOneWidget);
    expect(find.byKey(const Key('search_query_field')), findsNothing);
    expect(find.byKey(const Key('search_submit_button')), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');
    expect(bridge.startCalls, 0);
    expect(find.text('Press OK to type • Hold OK to speak'), findsOneWidget);
    expect(find.text('Hold OK anywhere to voice search'), findsOneWidget);
    expect(find.text('Short-press OK on the search bar to type'), findsOneWidget);
  });

  testWidgets('autoStartVoice starts listening immediately when opened via long-press OK',
      (tester) async {
    final proxy = _FakeProxyClient();
    final bridge = _FakeVoiceKeyBridge();
    final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
    addTearDown(voiceService.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          proxyClient: proxy,
          isTv: true,
          onSelectVideo: (_) {},
          voiceInputService: voiceService,
          autoStartVoice: true,
        ),
      ),
    );
    await tester.pump();

    expect(bridge.startCalls, 1);
    expect(find.byKey(const Key('voice_listening_banner')), findsOneWidget);
  });

  testWidgets('Phone mode keeps autofocus on search_query_field without submit button', (tester) async {
    final proxy = _FakeProxyClient();
    final bridge = _FakeVoiceKeyBridge();
    final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
    addTearDown(voiceService.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          proxyClient: proxy,
          isTv: false,
          onSelectVideo: (_) {},
          voiceInputService: voiceService,
        ),
      ),
    );
    await tester.pump();

    final field = tester.widget<TextField>(find.byKey(const Key('search_query_field')));
    expect(field.autofocus, isTrue);
    expect(field.focusNode?.hasFocus, isTrue);
    expect(find.byKey(const Key('search_submit_button')), findsNothing);
    expect(find.text('Search YouTube videos'), findsOneWidget);
  });

  testWidgets('voice key event toggles listening, auto-searches, keeps search bar focused, and cleans up on dispose',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final proxy = _FakeProxyClient();
    proxy.onTranscribe = (_) async => 'ambient jazz';
    proxy.onSearch = (_) async => const [_sampleVideo];
    final bridge = _FakeVoiceKeyBridge();
    final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
    addTearDown(voiceService.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          proxyClient: proxy,
          isTv: true,
          onSelectVideo: (_) {},
          voiceInputService: voiceService,
        ),
      ),
    );
    await tester.pump();

    expect(bridge.voiceKeyEnabledCalls, [true]);
    expect(bridge.onVoiceKeyPressed, isNotNull);

    bridge.onVoiceKeyPressed!.call();
    await tester.pump();
    expect(bridge.startCalls, 1);
    expect(find.byKey(const Key('voice_listening_banner')), findsOneWidget);

    bridge.onVoiceKeyPressed!.call();
    await tester.pump();
    expect(bridge.stopCalls, 1);

    bridge.onRecordingComplete?.call(_sampleWav());
    await tester.pumpAndSettle();

    expect(proxy.searchedQueries, ['ambient jazz']);
    expect(find.text('ambient jazz'), findsOneWidget);
    expect(find.text('Sample Video'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    expect(bridge.voiceKeyEnabledCalls, [true, false]);
    expect(bridge.onVoiceKeyPressed, isNull);
  });

  testWidgets('click-to-type TV search box enters edit mode, exits on Escape, and submits to search bar focus',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final proxy = _FakeProxyClient()..onSearch = (_) async => const [_sampleVideo];
    final bridge = _FakeVoiceKeyBridge();
    final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
    addTearDown(voiceService.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SearchScreen(
                    proxyClient: proxy,
                    isTv: true,
                    onSelectVideo: (_) {},
                    voiceInputService: voiceService,
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    // Search pill is already auto-focused -> short OK enters edit mode
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(find.byKey(const Key('search_query_field')), findsOneWidget);

    // Escape exits edit mode back to query button WITHOUT popping SearchScreen
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);
    expect(find.byKey(const Key('search_query_field')), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');

    // Re-enter edit mode, submit search -> returns focus to search pill
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.enterText(find.byKey(const Key('search_query_field')), 'flutter tv');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(proxy.searchedQueries, ['flutter tv']);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');

    // Long-press OK on search pill starts listening (does NOT open text field)
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(bridge.startCalls, 1);
    expect(find.byKey(const Key('search_query_field')), findsNothing);
    expect(find.text('Listening... Speak now (OK to stop)'), findsOneWidget);
    expect(find.byIcon(Icons.mic_none), findsNothing);

    // Short-press OK while listening stops recording (does NOT open text field)
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(bridge.stopCalls, 1);
    expect(find.byKey(const Key('search_query_field')), findsNothing);

    // 3-step Escape unwind: listening -> cancel; idle -> pop SearchScreen
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(bridge.cancelCalls, 1);
    expect(find.byType(SearchScreen), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsNothing);
  });

  testWidgets('long-press OK triggers voice search while focused on a result card; short press opens video',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    RecommendedVideo? openedVideo;
    final proxy = _FakeProxyClient()..onSearch = (_) async => const [_sampleVideo];
    final bridge = _FakeVoiceKeyBridge();
    final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
    addTearDown(voiceService.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          proxyClient: proxy,
          isTv: true,
          onSelectVideo: (v) => openedVideo = v,
          voiceInputService: voiceService,
        ),
      ),
    );
    await tester.pump();

    // Populate one result card via text edit
    await tester.tap(find.byKey(const Key('search_query_button')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('search_query_field')), 'demo');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    // Move Down onto the first result card
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_first_result');

    // Hold Select for 500ms -> triggers voice search, does NOT open video
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();

    expect(bridge.startCalls, 1);
    expect(openedVideo, isNull);

    // Cancel voice, move Down to result card, Up returns to search bar
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_first_result');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');

    // Move Down again, short press -> opens video
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();

    expect(openedVideo?.id, 'vid_1');
  });

  testWidgets('long-press OK on TV FeedScreen, ChannelScreen, and PlaylistVideosScreen opens SearchScreen with autoStartVoice',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    Future<void> verifyBrowseScreen(String label, Widget Function(ValueChanged<RecommendedVideo>) builder) async {
      RecommendedVideo? openedVideo;
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('browse_$label'),
          home: builder((v) => openedVideo = v),
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(openedVideo, isNull, reason: '$label should not open video on long-press OK');
      final search = tester.widget<SearchScreen>(find.byType(SearchScreen));
      expect(search.autoStartVoice, isTrue, reason: '$label should auto-start voice search');
    }

    final proxy = _FakeProxyClient()..browseVideos = const [_sampleVideo];
    await verifyBrowseScreen(
      'feed',
      (cb) => FeedScreen(proxyClient: proxy, isTv: true, onSelectVideo: cb),
    );
    await verifyBrowseScreen(
      'channel',
      (cb) => ChannelScreen(
        channelId: 'UC_demo',
        initialChannelName: 'Demo',
        proxyClient: proxy,
        isTv: true,
        onSelectVideo: cb,
      ),
    );
    await verifyBrowseScreen(
      'playlist',
      (cb) => PlaylistVideosScreen(
        playlist: const PlaylistSummary(id: 'PL_demo', title: 'Demo'),
        proxyClient: proxy,
        isTv: true,
        onSelectVideo: cb,
      ),
    );
  });

  testWidgets('TV Retry button works on short OK press and triggers voice on long OK press',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    int attempt = 0;
    final proxy = _FakeProxyClient()
      ..onSearch = (_) async {
        attempt++;
        if (attempt == 1) throw Exception('Search outage');
        return const [_sampleVideo];
      };
    final bridge = _FakeVoiceKeyBridge();
    final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
    addTearDown(voiceService.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          proxyClient: proxy,
          isTv: true,
          onSelectVideo: (_) {},
          voiceInputService: voiceService,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('search_query_button')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('search_query_field')), 'retry me');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('search_retry_button')), findsOneWidget);

    // Move Down to Retry button, Up returns to search bar
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_retry');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');

    // Move Down to Retry button, long-press OK -> starts voice (does not retry)
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_retry');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(bridge.startCalls, 1);
    expect(attempt, 1);

    // Cancel voice, move Down to Retry, short-press OK -> retries and loads result
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(attempt, 2);
    expect(find.text('Sample Video'), findsOneWidget);
  });

  testWidgets('voice key pressed during TV edit mode exits edit mode and focuses search bar',
      (tester) async {
    final proxy = _FakeProxyClient();
    final bridge = _FakeVoiceKeyBridge();
    final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
    addTearDown(voiceService.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          proxyClient: proxy,
          isTv: true,
          onSelectVideo: (_) {},
          voiceInputService: voiceService,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('search_query_button')));
    await tester.pump();
    expect(find.byKey(const Key('search_query_field')), findsOneWidget);

    bridge.onVoiceKeyPressed!.call();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('search_query_field')), findsNothing);
    expect(bridge.startCalls, 1);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');
  });

  testWidgets('short-press OK on TV FeedScreen video card still opens video with long-press scope active',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    RecommendedVideo? openedVideo;
    final proxy = _FakeProxyClient()..browseVideos = const [_sampleVideo];
    await tester.pumpWidget(
      MaterialApp(
        home: FeedScreen(
          proxyClient: proxy,
          isTv: true,
          onSelectVideo: (v) => openedVideo = v,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();

    expect(openedVideo?.id, 'vid_1');
    expect(find.byType(SearchScreen), findsNothing);
  });

  testWidgets('TV transcribing pill shows spinner message and ignores short-press OK',
      (tester) async {
    final transcribeCompleter = Completer<String>();
    final proxy = _FakeProxyClient()..onTranscribe = (_) => transcribeCompleter.future;
    final bridge = _FakeVoiceKeyBridge();
    final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
    addTearDown(voiceService.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          proxyClient: proxy,
          isTv: true,
          onSelectVideo: (_) {},
          voiceInputService: voiceService,
        ),
      ),
    );
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();

    bridge.onRecordingComplete?.call(_sampleWav());
    await tester.pump();

    expect(find.text('Transcribing with Gemini...'), findsOneWidget);
    expect(find.byIcon(Icons.mic_none), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();

    expect(find.byKey(const Key('search_query_field')), findsNothing);
    expect(bridge.startCalls, 1);
    expect(bridge.stopCalls, 0);

    transcribeCompleter.complete('nebula');
    await tester.pumpAndSettle();
    expect(proxy.searchedQueries, ['nebula']);
  });
}
