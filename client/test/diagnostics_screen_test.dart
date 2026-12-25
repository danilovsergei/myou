import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/log_service.dart';
import 'package:myou_client/ui/diagnostics_screen.dart';
import 'package:qr_flutter/qr_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    LogService.instance.resetForTesting();
  });

  testWidgets('DiagnosticsScreen displays logs, filters Errors, and clears logs', (tester) async {
    LogService.instance.log('[MYOU_PLAYER] opening stream');
    LogService.instance.log('[MPV] demuxer: probing');
    LogService.instance.log('[PROXY] resolveVideo 200');
    LogService.instance.log('[MPV_ERROR] Failed to open stream');

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: DiagnosticsScreen(proxyBaseUrl: 'http://127.0.0.1:8090')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('[MYOU_PLAYER] opening stream'), findsOneWidget);
    expect(find.textContaining('[MPV] demuxer: probing'), findsOneWidget);
    expect(find.textContaining('[PROXY] resolveVideo 200'), findsOneWidget);

    await tester.tap(find.text('Errors'));
    await tester.pumpAndSettle();
    expect(find.textContaining('[MPV_ERROR] Failed to open stream'), findsOneWidget);
    expect(find.textContaining('[PROXY] resolveVideo 200'), findsNothing);

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('diagnostics_clear_button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('No logs recorded yet'), findsOneWidget);
  });

  testWidgets('DiagnosticsScreen uploads logs to dpaste and shows QR dialog', (tester) async {
    LogService.instance.log('[MYOU_PLAYER] opening stream');
    final mockHttp = MockClient((req) async {
      if (req.url.toString() == 'https://dpaste.org/api/') {
        return http.Response('https://dpaste.org/XYZ123', 200);
      }
      return http.Response('{"logs":[]}', 200);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiagnosticsScreen(proxyBaseUrl: 'http://127.0.0.1:8090', httpClient: mockHttp),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('diagnostics_share_button')));
    await tester.pumpAndSettle();

    expect(find.text('Logs Uploaded Successfully'), findsOneWidget);
    expect(find.text('https://dpaste.org/XYZ123'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('Copy Link'), findsOneWidget);

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('DiagnosticsScreen scrolls log viewer with TV D-pad arrows', (tester) async {
    for (var i = 0; i < 80; i++) {
      LogService.instance.log('[MYOU_PLAYER] line $i');
    }
    await tester.pumpWidget(
      const MaterialApp(home: DiagnosticsScreen(proxyBaseUrl: 'http://127.0.0.1:8090', isTv: true)),
    );
    await tester.pumpAndSettle();

    final viewer = find.byKey(const Key('diagnostics_log_viewer'));
    final focusNode = tester.widget<Focus>(viewer).focusNode!;
    focusNode.requestFocus();
    await tester.pump();

    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: viewer, matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.pixels, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(scrollable.position.pixels, greaterThan(0));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(scrollable.position.pixels, 0);
  });

  testWidgets('DiagnosticsScreen shows SnackBar when dpaste upload fails', (tester) async {
    LogService.instance.log('[MYOU_PLAYER] spin');

    final failHttp = MockClient((req) async {
      if (req.url.toString() == 'https://dpaste.org/api/') {
        return http.Response('error', 503);
      }
      return http.Response('{"logs":[]}', 200);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiagnosticsScreen(proxyBaseUrl: 'http://127.0.0.1:8090', httpClient: failHttp),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('diagnostics_share_button')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Upload failed:'), findsOneWidget);
  });

  testWidgets('DiagnosticsScreen supports Player/MPV/Proxy filters and TV mode', (tester) async {
    LogService.instance.log('[MYOU_PLAYER] start');
    LogService.instance.log('[MPV] cache=yes');
    LogService.instance.log('[PROXY] health ok');

    await tester.pumpWidget(
      const MaterialApp(home: DiagnosticsScreen(proxyBaseUrl: 'http://127.0.0.1:8090', isTv: true)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Player'));
    await tester.pumpAndSettle();
    expect(find.textContaining('[MYOU_PLAYER] start'), findsOneWidget);
    expect(find.textContaining('[MPV] cache=yes'), findsNothing);

    await tester.tap(find.text('MPV'));
    await tester.pumpAndSettle();
    expect(find.textContaining('[MPV] cache=yes'), findsOneWidget);
    expect(find.textContaining('[PROXY] health ok'), findsNothing);

    await tester.tap(find.text('Proxy'));
    await tester.pumpAndSettle();
    expect(find.textContaining('[PROXY] health ok'), findsOneWidget);
  });
}
