import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'models/video_models.dart';
import 'player/player_screen.dart';
import 'services/device_mode_service.dart';
import 'services/proxy_client.dart';
import 'ui/feed_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  final isTv = await DeviceModeService.detectIsTv();
  final proxyClient = ProxyClient();
  await proxyClient.loadSavedBaseUrl();

  // Best-effort LAN discovery if the saved/default server is not reachable.
  final reachable = await proxyClient.checkHealth(timeout: const Duration(milliseconds: 1200));
  if (!reachable) {
    await proxyClient.discoverOnLan(timeout: const Duration(milliseconds: 1500));
  }

  runApp(MyouApp(proxyClient: proxyClient, isTv: isTv));
}

class MyouApp extends StatelessWidget {
  final ProxyClient proxyClient;
  final bool isTv;

  const MyouApp({
    super.key,
    required this.proxyClient,
    required this.isTv,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Myou',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F0F0F),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFF0033),
          secondary: Color(0xFF0D7FF2),
        ),
      ),
      home: Builder(
        builder: (navContext) => FeedScreen(
          proxyClient: proxyClient,
          isTv: isTv,
          onSelectVideo: (RecommendedVideo video) {
            Navigator.of(navContext).push(
              MaterialPageRoute<void>(
                builder: (_) => PlayerScreen(
                  video: video,
                  proxyClient: proxyClient,
                  isTv: isTv,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
