import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'models/video_models.dart';
import 'player/player_backend.dart';
import 'player/player_screen.dart';
import 'services/app_settings_service.dart';
import 'services/device_mode_service.dart';
import 'services/incoming_link_service.dart';
import 'services/log_service.dart';
import 'services/media_service_bridge.dart';
import 'services/proxy_client.dart';
import 'services/youtube_link_parser.dart';
import 'ui/feed_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LogService.instance.installGlobalErrorHandlers();
  await LogService.instance.initialize();
  MediaKit.ensureInitialized();

  final isTv = await DeviceModeService.detectIsTv();
  final proxyClient = ProxyClient();
  await proxyClient.loadSavedBaseUrl();
  final settingsService = AppSettingsService();
  await settingsService.load();
  LogService.instance.log(
    '[APP] Startup isTv=$isTv, baseUrl=${proxyClient.baseUrl}, wifiMaxRes=${AppSettingsService.labelForMaxHeight(settingsService.wifiMaxVideoHeight)}, cellularMaxRes=${AppSettingsService.labelForMaxHeight(settingsService.cellularMaxVideoHeight)}',
  );

  // Best-effort LAN discovery if the saved/default server is not reachable.
  final reachable = await proxyClient.checkHealth(timeout: const Duration(milliseconds: 1200));
  if (!reachable) {
    await proxyClient.discoverOnLan(timeout: const Duration(milliseconds: 1500));
  }

  runApp(
    MyouApp(
      proxyClient: proxyClient,
      settingsService: settingsService,
      isTv: isTv,
    ),
  );
}

class MyouApp extends StatefulWidget {
  final ProxyClient proxyClient;
  final AppSettingsService? settingsService;
  final bool isTv;
  final IncomingLinkService? incomingLinkService;
  @visibleForTesting
  final PlayerBackend Function()? playerBackendFactory;
  @visibleForTesting
  final MediaServiceBridge? mediaServiceBridgeOverride;

  const MyouApp({
    super.key,
    required this.proxyClient,
    this.settingsService,
    required this.isTv,
    this.incomingLinkService,
    this.playerBackendFactory,
    this.mediaServiceBridgeOverride,
  });

  @override
  State<MyouApp> createState() => _MyouAppState();
}

class _MyouAppState extends State<MyouApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> _scaffoldMessengerKey =
      GlobalKey<ScaffoldMessengerState>();
  late final IncomingLinkService _incomingLinkService;
  late final bool _ownsIncomingLinkService;
  StreamSubscription<String>? _linkSub;
  bool _handledWarmLink = false;
  int _playerOpenSeq = 0;

  @override
  void initState() {
    super.initState();
    _ownsIncomingLinkService = widget.incomingLinkService == null;
    _incomingLinkService = widget.incomingLinkService ?? IncomingLinkService();
    _linkSub = _incomingLinkService.links.listen((raw) {
      _handledWarmLink = true;
      _handleIncomingLink(raw);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final initialLink = await _incomingLinkService.consumeInitialLink();
      if (!mounted || _handledWarmLink || initialLink == null) return;
      _handleIncomingLink(initialLink);
    });
  }

  void _handleIncomingLink(String raw) {
    final parsed = YouTubeLinkParser.parse(raw);
    if (parsed == null) {
      LogService.instance.log('[APP] Ignored incoming link with no YouTube video ID');
      final messenger = _scaffoldMessengerKey.currentState;
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        const SnackBar(content: Text('No YouTube video link found')),
      );
      return;
    }
    LogService.instance.log(
      '[APP] Opening incoming YouTube video id=${parsed.videoId}'
      '${parsed.startAt != null ? " start=${parsed.startAt!.inSeconds}s" : ""}',
    );
    _openVideo(
      parsed.toPlaceholderVideo(),
      initialPosition: parsed.startAt,
      replaceStack: true,
    );
  }

  void _openVideo(
    RecommendedVideo video, {
    Duration? initialPosition,
    bool replaceStack = false,
  }) {
    final nav = _navigatorKey.currentState;
    if (nav == null) return;
    Widget buildPlayer(BuildContext _) => PlayerScreen(
          key: ValueKey('player_${video.id}_${++_playerOpenSeq}'),
          video: video,
          proxyClient: widget.proxyClient,
          settingsService: widget.settingsService,
          isTv: widget.isTv,
          initialPosition: initialPosition,
          playerBackend: widget.playerBackendFactory?.call(),
          mediaServiceBridge: widget.mediaServiceBridgeOverride,
        );
    if (replaceStack) {
      nav.pushAndRemoveUntil(
        PageRouteBuilder<void>(
          pageBuilder: (ctx, _, __) => buildPlayer(ctx),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        ),
        (r) => r.isFirst,
      );
    } else {
      nav.push(MaterialPageRoute<void>(builder: buildPlayer));
    }
  }

  @override
  void dispose() {
    _linkSub?.cancel();
    if (_ownsIncomingLinkService) {
      _incomingLinkService.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Myou',
      navigatorKey: _navigatorKey,
      scaffoldMessengerKey: _scaffoldMessengerKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F0F0F),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFF0033),
          secondary: Color(0xFF0D7FF2),
        ),
      ),
      home: FeedScreen(
        proxyClient: widget.proxyClient,
        settingsService: widget.settingsService,
        isTv: widget.isTv,
        onSelectVideo: _openVideo,
      ),
    );
  }
}
