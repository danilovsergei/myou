import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

typedef OnSurfaceCreatedCallback = void Function(int wid);
typedef OnSurfaceChangedCallback = void Function(int width, int height);
typedef OnSurfaceDestroyedCallback = FutureOr<void> Function();

class NativeSurfaceView extends StatefulWidget {
  final OnSurfaceCreatedCallback onSurfaceCreated;
  final OnSurfaceChangedCallback? onSurfaceChanged;
  final OnSurfaceDestroyedCallback? onSurfaceDestroyed;

  const NativeSurfaceView({
    super.key,
    required this.onSurfaceCreated,
    this.onSurfaceChanged,
    this.onSurfaceDestroyed,
  });

  @override
  State<NativeSurfaceView> createState() => _NativeSurfaceViewState();
}

class _NativeSurfaceViewState extends State<NativeSurfaceView> {
  MethodChannel? _channel;
  int? _lastNotifiedWid;
  int _eventSeq = 0;

  void _notifyCreatedIfNew(dynamic raw) {
    if (raw is! num || raw == 0) return;
    final wid = raw.toInt();
    if (_lastNotifiedWid == wid) return;
    _lastNotifiedWid = wid;
    widget.onSurfaceCreated(wid);
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    _channel = null;
    super.dispose();
  }

  Future<void> _onPlatformViewCreated(int id) async {
    if (!mounted) return;
    _channel = MethodChannel('myou_native_surface_$id');
    _channel?.setMethodCallHandler((call) async {
      final args = call.arguments;
      if (call.method == 'onSurfaceCreated') {
        if (!mounted) return;
        _eventSeq++;
        if (args is Map) _notifyCreatedIfNew(args['wid']);
      } else if (call.method == 'onSurfaceChanged') {
        if (!mounted) return;
        if (args is Map) {
          final w = args['width'];
          final h = args['height'];
          if (w is num && h is num) {
            widget.onSurfaceChanged?.call(w.toInt(), h.toInt());
          }
        }
      } else if (call.method == 'onSurfaceDestroyed') {
        if (!mounted) {
          throw PlatformException(
            code: 'UNMOUNTED',
            message: 'NativeSurfaceView unmounted before surface destroy',
          );
        }
        _eventSeq++;
        _lastNotifiedWid = null;
        await widget.onSurfaceDestroyed?.call();
      }
    });

    final seqBeforeGet = _eventSeq;
    try {
      final dynamic raw = await _channel?.invokeMethod('getWid');
      if (!mounted || seqBeforeGet != _eventSeq) return;
      _notifyCreatedIfNew(raw);
    } catch (_) {
      // Native view may already be disposed before getWid completes.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return const SizedBox.shrink();
    }

    const viewType = 'myou_native_surface_view';

    return PlatformViewLink(
      viewType: viewType,
      surfaceFactory: (BuildContext context, PlatformViewController controller) {
        return AndroidViewSurface(
          controller: controller as AndroidViewController,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        );
      },
      onCreatePlatformView: (PlatformViewCreationParams params) {
        return PlatformViewsService.initSurfaceAndroidView(
          id: params.id,
          viewType: viewType,
          layoutDirection: TextDirection.ltr,
          creationParamsCodec: const StandardMessageCodec(),
          onFocus: () => params.onFocusChanged(true),
        )
          ..addOnPlatformViewCreatedListener((id) {
            params.onPlatformViewCreated(id);
            _onPlatformViewCreated(id);
          })
          ..create();
      },
    );
  }
}
