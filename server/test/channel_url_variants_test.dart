import 'dart:io';

import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';

void main() {
  group('ProcessYtDlpRunner.buildChannelVideosArgs URL variants', () {
    test('builds videos tab URLs for @handle, UC id, c:, and user:', () {
      expect(
        ProcessYtDlpRunner.buildChannelVideosArgs(channelId: '@petrelfimovofficial', limit: 20)
            .last,
        'https://www.youtube.com/@petrelfimovofficial/videos',
      );
      expect(
        ProcessYtDlpRunner.buildChannelVideosArgs(
          channelId: 'UCSsp9ecTXWgmwQD0Ij62ffg',
          limit: 20,
        ).last,
        'https://www.youtube.com/channel/UCSsp9ecTXWgmwQD0Ij62ffg/videos',
      );
      expect(
        ProcessYtDlpRunner.buildChannelVideosArgs(channelId: 'c:LinusTechTips', limit: 20).last,
        'https://www.youtube.com/c/LinusTechTips/videos',
      );
      expect(
        ProcessYtDlpRunner.buildChannelVideosArgs(channelId: 'user:LinusTechTips', limit: 20).last,
        'https://www.youtube.com/user/LinusTechTips/videos',
      );
    });
  });

  group('MyouProxyServer /api/channel/<id>/videos variants', () {
    test('accepts @handle, UC id, c:, user: and rejects dot-only IDs', () async {
      final runner = FakeChannelVideosRunner();
      final proxy = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: runner,
        ),
      );
      await proxy.start();
      try {
        Future<int> getStatus(String rawId) async {
          final segment = Uri.encodeComponent(rawId);
          return (await getJson(proxy.boundHttpPort, '/api/channel/$segment/videos')).statusCode;
        }

        expect(await getStatus('@petrelfimovofficial'), HttpStatus.ok);
        expect(await getStatus('UCSsp9ecTXWgmwQD0Ij62ffg'), HttpStatus.ok);
        expect(await getStatus('c:LinusTechTips'), HttpStatus.ok);
        expect(await getStatus('user:LinusTechTips'), HttpStatus.ok);
        expect(
          runner.requestedChannelIds,
          [
            '@petrelfimovofficial',
            'UCSsp9ecTXWgmwQD0Ij62ffg',
            'c:LinusTechTips',
            'user:LinusTechTips',
          ],
        );

        expect(await getStatus('...'), HttpStatus.badRequest);
        expect(await getStatus('@..'), HttpStatus.badRequest);
        expect(await getStatus('c:'), HttpStatus.badRequest);
        expect(await getStatus('user:'), HttpStatus.badRequest);
        expect(await getStatus('c:..'), HttpStatus.badRequest);
        expect(await getStatus('user:..'), HttpStatus.badRequest);
      } finally {
        await proxy.stop();
      }
    });
  });
}
