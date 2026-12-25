import 'package:flutter/foundation.dart';
import 'package:myou_protocol/myou_protocol.dart';

import '../services/log_service.dart';
import '../services/proxy_client.dart';

class PlayerEngagementController {
  final String videoId;
  final ProxyClient proxyClient;
  final VoidCallback _onChanged;
  final void Function(String message)? _onShowMessage;

  VideoLikeInfo _likeInfo;
  VideoLikeStatus _confirmedLikeStatus = VideoLikeStatus.none;
  bool _hasConfirmedLikeMutation = false;
  int _likeMutationSeq = 0;
  int _likeLoadSeq = 0;
  int _likeInFlightCount = 0;
  Future<void> _likeQueue = Future<void>.value();

  List<RecommendedVideo> _relatedVideos = const [];
  bool _relatedLoading = false;
  String? _relatedError;
  int _relatedLoadGeneration = 0;
  bool _disposed = false;

  PlayerEngagementController({
    required this.videoId,
    required this.proxyClient,
    required VoidCallback onChanged,
    void Function(String message)? onShowMessage,
  }) : _onChanged = onChanged,
       _onShowMessage = onShowMessage,
       _likeInfo = VideoLikeInfo(videoId: videoId);

  VideoLikeInfo get likeInfo => _likeInfo;
  List<RecommendedVideo> get relatedVideos => _relatedVideos;
  bool get relatedLoading => _relatedLoading;
  String? get relatedError => _relatedError;

  void _notify() {
    if (!_disposed) _onChanged();
  }

  Future<void> loadRelatedVideos({bool refresh = false}) async {
    if (_disposed) return;
    final gen = ++_relatedLoadGeneration;
    _relatedLoading = true;
    _relatedError = null;
    _notify();
    try {
      final fetched = await proxyClient.fetchRelatedVideos(videoId, refresh: refresh);
      if (_disposed || gen != _relatedLoadGeneration) return;
      _relatedVideos = fetched;
      _relatedLoading = false;
      _notify();
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] fetchRelatedVideos failed: $e');
      if (_disposed || gen != _relatedLoadGeneration) return;
      _relatedError = e.toString();
      _relatedLoading = false;
      _notify();
    }
  }

  Future<void> loadLikeStatus() async {
    if (_disposed) return;
    final loadSeq = ++_likeLoadSeq;
    try {
      final fetched = await proxyClient.fetchVideoLikeStatus(videoId);
      if (_disposed || loadSeq != _likeLoadSeq) return;
      if (!_hasConfirmedLikeMutation) {
        _confirmedLikeStatus = fetched.status;
      }
      if (!_hasConfirmedLikeMutation && _likeInFlightCount == 0) {
        _likeInfo = fetched;
      } else {
        _likeInfo = _likeInfo.copyWith(
          likeCountText: fetched.likeCountText,
          likedCountText: fetched.likedCountText,
          authenticated: fetched.authenticated,
        );
      }
      _notify();
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] fetchVideoLikeStatus failed: $e');
    }
  }

  void toggleLike(VideoLikeStatus tapped) {
    if (_disposed) return;
    final nextStatus = _likeInfo.status == tapped ? VideoLikeStatus.none : tapped;
    final seq = ++_likeMutationSeq;
    _likeInFlightCount++;
    _likeInfo = _likeInfo.copyWith(status: nextStatus);
    _notify();
    _likeQueue = _likeQueue
        .then((_) async {
          try {
            if (_disposed) return;
            await proxyClient.setVideoLikeStatus(videoId, nextStatus);
            if (_disposed) return;
            _hasConfirmedLikeMutation = true;
            _confirmedLikeStatus = nextStatus;
          } catch (e) {
            if (!_disposed && _likeMutationSeq == seq) {
              _likeInfo = _likeInfo.copyWith(status: _confirmedLikeStatus);
              _notify();
              _onShowMessage?.call('Failed to update rating: $e');
            }
          } finally {
            if (_likeInFlightCount > 0) _likeInFlightCount--;
          }
        })
        .catchError((Object e) {
          LogService.instance.log('[MYOU_PLAYER] like queue error: $e');
        });
  }

  void dispose() {
    _disposed = true;
  }
}
