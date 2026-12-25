import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:native_surface_view/native_surface_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('NativeSurfaceView', () {
    testWidgets('renders SizedBox.shrink on non-Android', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.pumpWidget(NativeSurfaceView(onSurfaceCreated: (_) {}));
      expect(find.byType(SizedBox), findsOneWidget);
      expect(find.byType(PlatformViewLink), findsNothing);
    });

    testWidgets(
      'handles getWid, dedupes onSurfaceCreated, forwards resize/destroy, and clears handler on dispose',
      (tester) async {
        final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final created = <int>[];
        final resized = <(int, int)>[];
        var destroyed = 0;

        late int viewId;
        MethodChannel? surfaceChannel;
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
          if (call.method == 'create') {
            final args = call.arguments as Map;
            viewId = args['id'] as int;
            surfaceChannel = MethodChannel('myou_native_surface_$viewId');
            messenger.setMockMethodCallHandler(surfaceChannel!, (surfaceCall) async {
              if (surfaceCall.method == 'getWid') return 1234;
              return null;
            });
            return 7;
          }
          if (call.method == 'resize') {
            final args = call.arguments as Map;
            return <String, Object?>{'width': args['width'], 'height': args['height']};
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
          if (surfaceChannel != null) {
            messenger.setMockMethodCallHandler(surfaceChannel!, null);
          }
        });

        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: NativeSurfaceView(
              onSurfaceCreated: created.add,
              onSurfaceChanged: (w, h) => resized.add((w, h)),
              onSurfaceDestroyed: () {
                destroyed++;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(created, [1234]);

        Future<void> emitFromNative(String method, [Object? args]) async {
          final data = const StandardMethodCodec().encodeMethodCall(MethodCall(method, args));
          await messenger.handlePlatformMessage('myou_native_surface_$viewId', data, (_) {});
        }

        // Duplicate wid is ignored.
        await emitFromNative('onSurfaceCreated', {'wid': 1234});
        expect(created, [1234]);

        // Resize forwarded.
        await emitFromNative('onSurfaceChanged', {'width': 1920, 'height': 1080});
        expect(resized, [(1920, 1080)]);

        // Destroy resets dedup so same wid fires again.
        await emitFromNative('onSurfaceDestroyed');
        expect(destroyed, 1);
        await emitFromNative('onSurfaceCreated', {'wid': 1234});
        expect(created, [1234, 1234]);

        // Disposing clears handler so late native events are ignored.
        await tester.pumpWidget(const SizedBox.shrink());
        await emitFromNative('onSurfaceCreated', {'wid': 9999});
        expect(created, [1234, 1234]);
      },
    );

    testWidgets('onSurfaceDestroyed returns notImplemented reply after dispose clears handler', (
      tester,
    ) async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      late int viewId;
      MethodChannel? surfaceChannel;
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
        if (call.method == 'create') {
          viewId = (call.arguments as Map)['id'] as int;
          surfaceChannel = MethodChannel('myou_native_surface_$viewId');
          messenger.setMockMethodCallHandler(surfaceChannel!, (surfaceCall) async {
            if (surfaceCall.method == 'getWid') return 42;
            return null;
          });
          return 7;
        }
        if (call.method == 'resize') {
          final args = call.arguments as Map;
          return <String, Object?>{'width': args['width'], 'height': args['height']};
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
        if (surfaceChannel != null) {
          messenger.setMockMethodCallHandler(surfaceChannel!, null);
        }
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: NativeSurfaceView(onSurfaceCreated: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      // Confirm the handler replies before dispose, then returns null (notImplemented) after.
      final data = const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onSurfaceDestroyed'),
      );
      ByteData? preDisposeReply;
      await messenger.handlePlatformMessage(
        'myou_native_surface_$viewId',
        data,
        (r) => preDisposeReply = r,
      );
      expect(preDisposeReply, isNotNull);
      expect(const StandardMethodCodec().decodeEnvelope(preDisposeReply!), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      ByteData? postDisposeReply;
      await messenger.handlePlatformMessage(
        'myou_native_surface_$viewId',
        data,
        (r) => postDisposeReply = r,
      );
      expect(postDisposeReply, isNull);
    });
  });
}
