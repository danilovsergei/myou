import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:myou_protocol/myou_protocol.dart';
import 'feed_formatters.dart';
import '../services/app_update_service.dart';
import '../services/log_service.dart';
import '../services/proxy_client.dart';
import '../services/proxy_http_transport.dart';
import 'feed_chrome_widgets.dart';

class FeedController extends ChangeNotifier {
  final ProxyClient proxyClient;
  final AppUpdateService updateService;
  final void Function(String action, Object error)? onActionError;
  final void Function(String message)? onShowMessage;
  final void Function(FeedTab tab, String message)? onRefreshFailed;

  FeedTab _activeTab = FeedTab.home;
  final Map<FeedTab, List<RecommendedVideo>> _videoTabs = {};
  List<WatchedChannelSummary> _channels = const [];
  List<WatchedChannelSummary> _confirmedChannels = const [];
  final Set<String> _hiddenChannelKeys = {};
  final Set<String> _confirmedHiddenChannelKeys = {};
  bool _homeManageMode = false;
  List<RecommendedVideo> _homeBaseVideos = const [];
  final List<({int id, RecommendedVideo video, VideoFeedbackAction action})> _activeHomeFeedback =
      [];
  int _homeFeedbackMutationSeq = 0;
  bool _channelsManageMode = false;
  int _channelMutationSeq = 0;
  int _activeChannelMutations = 0;
  int _pendingPinnedOrderCount = 0;
  bool _needsChannelReconcile = false;
  Future<void> _channelsOrderQueue = Future<void>.value();
  List<PlaylistSummary> _playlists = const [];
  final Set<FeedTab> _loadedTabs = {};
  final Set<FeedTab> _loadingTabs = {};
  final Map<FeedTab, String> _tabErrors = {};
  final Map<FeedTab, int> _tabRequestId = {};
  int _serverGeneration = 0;
  AppUpdateInfo? _updateInfo;
  bool _started = false;
  bool _disposed = false;

  FeedController({
    required this.proxyClient,
    required this.updateService,
    this.onActionError,
    this.onShowMessage,
    this.onRefreshFailed,
  });

  FeedTab get activeTab => _activeTab;
  List<WatchedChannelSummary> get channels => _channels;
  List<PlaylistSummary> get playlists => _playlists;
  bool get homeManageMode => _homeManageMode;
  bool get channelsManageMode => _channelsManageMode;
  AppUpdateInfo? get updateInfo => _updateInfo;
  bool isLoading(FeedTab tab) => _loadingTabs.contains(tab);
  bool isLoaded(FeedTab tab) => _loadedTabs.contains(tab);
  String? errorFor(FeedTab tab) => _tabErrors[tab];
  List<RecommendedVideo> videosFor(FeedTab tab) => _videoTabs[tab] ?? const <RecommendedVideo>[];

  bool hasContentFor(FeedTab tab) {
    if (tab == FeedTab.channels) return _channels.isNotEmpty;
    if (tab == FeedTab.playlists) return _playlists.isNotEmpty;
    return videosFor(tab).isNotEmpty;
  }

  void start() {
    if (_started || _disposed) return;
    _started = true;
    unawaited(loadTab(FeedTab.home));
    unawaited(checkForUpdatesSilent());
  }

  void setHomeManageMode(bool value) {
    if (_homeManageMode == value) return;
    _homeManageMode = value;
    _notify();
  }

  void setChannelsManageMode(bool value) {
    if (_channelsManageMode == value) return;
    _channelsManageMode = value;
    _notify();
  }

  void handleAppResumed() {
    if (_disposed) return;
    if (!hasContentFor(_activeTab) &&
        _tabErrors.containsKey(_activeTab) &&
        !_loadingTabs.contains(_activeTab)) {
      unawaited(loadTab(_activeTab, refresh: true));
    }
  }

  Future<void> resetForServerChange() async {
    _serverGeneration++;
    _updateInfo = null;
    _videoTabs.clear();
    _homeBaseVideos = const [];
    _activeHomeFeedback.clear();
    _homeManageMode = false;
    _channels = const [];
    _confirmedChannels = const [];
    _hiddenChannelKeys.clear();
    _confirmedHiddenChannelKeys.clear();
    _channelsManageMode = false;
    _activeChannelMutations = 0;
    _pendingPinnedOrderCount = 0;
    _needsChannelReconcile = false;
    _channelsOrderQueue = Future<void>.value();
    _playlists = const [];
    _loadedTabs.clear();
    _loadingTabs.clear();
    _tabErrors.clear();
    _notify();
    await Future.wait([loadTab(_activeTab, refresh: true), checkForUpdatesSilent()]);
  }

  Future<void> checkForUpdatesSilent() async {
    final generation = _serverGeneration;
    try {
      final info = await updateService.checkForUpdates(proxyClient.baseUrl);
      if (_disposed || _serverGeneration != generation) return;
      _updateInfo = info;
      _notify();
    } catch (e) {
      // Silent background update check: clear any stale badge on transient error.
      LogService.instance.log('[FEED] Silent update check failed: $e');
      if (_disposed || _serverGeneration != generation) return;
      if (_updateInfo != null) {
        _updateInfo = null;
        _notify();
      }
    }
  }

  void selectTab(FeedTab tab) {
    if (_activeTab != tab) {
      if (_activeTab == FeedTab.channels && _confirmedHiddenChannelKeys.isNotEmpty) {
        _channels = _channels
            .where((c) => !_confirmedHiddenChannelKeys.contains(c.stableKey))
            .toList();
      }
      _activeTab = tab;
      if (tab != FeedTab.home) _homeManageMode = false;
      if (tab != FeedTab.channels) _channelsManageMode = false;
      _notify();
    }
    if (!_loadedTabs.contains(tab) && !_loadingTabs.contains(tab)) {
      unawaited(loadTab(tab));
    }
  }

  Future<void> loadTab(FeedTab tab, {bool refresh = false, bool silent = false}) async {
    final requestId = (_tabRequestId[tab] ?? 0) + 1;
    _tabRequestId[tab] = requestId;
    final generation = _serverGeneration;
    bool isStale() =>
        _disposed || _serverGeneration != generation || _tabRequestId[tab] != requestId;

    if (!silent) {
      _loadingTabs.add(tab);
      _tabErrors.remove(tab);
      _notify();
    }
    try {
      if (tab == FeedTab.channels) {
        final items = await proxyClient.fetchWatchedChannels(refresh: refresh);
        if (isStale()) return;
        if (_activeChannelMutations > 0) {
          _confirmedChannels = items
              .where((c) => !_confirmedHiddenChannelKeys.contains(c.stableKey))
              .toList();
          if (_pendingPinnedOrderCount > 0) {
            _needsChannelReconcile = true;
          } else {
            _channels = items.where((c) => !_hiddenChannelKeys.contains(c.stableKey)).toList();
          }
        } else {
          _channels = items;
          _confirmedChannels = items;
          _hiddenChannelKeys.clear();
          _confirmedHiddenChannelKeys.clear();
        }
        _tabErrors.remove(tab);
        _loadedTabs.add(tab);
        _loadingTabs.remove(tab);
        _notify();
      } else if (tab == FeedTab.playlists) {
        final items = await proxyClient.fetchPlaylists(refresh: refresh);
        if (isStale()) return;
        _playlists = items;
        _tabErrors.remove(tab);
        _loadedTabs.add(tab);
        _loadingTabs.remove(tab);
        _notify();
      } else {
        final List<RecommendedVideo> items;
        if (tab == FeedTab.home) {
          items = await proxyClient.fetchRecommendations(refresh: refresh);
        } else if (tab == FeedTab.subscriptions) {
          items = await proxyClient.fetchSubscriptions(refresh: refresh);
        } else {
          items = await proxyClient.fetchHistory(refresh: refresh);
        }
        if (isStale()) return;
        if (refresh) {
          proxyClient.watchProgress.reconcileWithServer(items);
        }
        if (tab == FeedTab.home) {
          _homeBaseVideos = items;
          _videoTabs[tab] = _applyHomeFeedbackOverlays(items);
        } else {
          _videoTabs[tab] = items;
        }
        _tabErrors.remove(tab);
        _loadedTabs.add(tab);
        _loadingTabs.remove(tab);
        _notify();
      }
    } catch (e) {
      if (isStale()) return;
      if (refresh &&
          !proxyClient.hasSavedBaseUrl &&
          !proxyClient.isConnected &&
          ProxyHttpTransport.isRetryableTransportError(e)) {
        final discovered = await proxyClient.discoverOnLan(
          timeout: const Duration(milliseconds: 2000),
        );
        if (isStale()) return;
        if (discovered != null) {
          return loadTab(tab, refresh: refresh, silent: silent);
        }
      }
      if (silent && hasContentFor(tab)) {
        if (_loadingTabs.remove(tab)) _notify();
        return;
      }
      final message = e.toString();
      _tabErrors[tab] = message;
      _loadingTabs.remove(tab);
      _notify();
      if (hasContentFor(tab) && _activeTab == tab) {
        onRefreshFailed?.call(tab, message);
      }
    }
  }

  bool _matchesHomeFeedback(
    RecommendedVideo candidate,
    RecommendedVideo target,
    VideoFeedbackAction action,
  ) {
    if (action == VideoFeedbackAction.notInterested) {
      return candidate.id == target.id;
    }
    if (target.channelId.isNotEmpty) {
      return candidate.channelId == target.channelId;
    }
    final lowerChannel = target.channel.trim().toLowerCase();
    if (lowerChannel.isNotEmpty) {
      return candidate.channel.trim().toLowerCase() == lowerChannel;
    }
    return candidate.id == target.id;
  }

  List<RecommendedVideo> _applyHomeFeedbackOverlays(List<RecommendedVideo> base) {
    if (_activeHomeFeedback.isEmpty) return base;
    return base
        .where(
          (candidate) => !_activeHomeFeedback.any(
            (overlay) => _matchesHomeFeedback(candidate, overlay.video, overlay.action),
          ),
        )
        .toList();
  }

  void _invalidateTabRequests(FeedTab tab) {
    _tabRequestId[tab] = (_tabRequestId[tab] ?? 0) + 1;
    if (_loadingTabs.remove(tab)) {
      _notify();
    }
  }

  Future<void> submitHomeVideoFeedback(RecommendedVideo video, VideoFeedbackAction action) async {
    final generation = _serverGeneration;
    final mutationId = ++_homeFeedbackMutationSeq;
    _invalidateTabRequests(FeedTab.home);
    _activeHomeFeedback.add((id: mutationId, video: video, action: action));
    final updated = _applyHomeFeedbackOverlays(_homeBaseVideos);
    _videoTabs[FeedTab.home] = updated;
    if (!updated.any((v) => v.canMarkNotInterested || v.canDontRecommendChannel)) {
      _homeManageMode = false;
    }
    _notify();

    try {
      await proxyClient.submitVideoFeedback(
        videoId: video.id,
        action: action,
        channelId: video.channelId,
        channel: video.channel,
      );
      if (_disposed || _serverGeneration != generation) return;
      _activeHomeFeedback.removeWhere((m) => m.id == mutationId);
      _homeBaseVideos = _homeBaseVideos
          .where((candidate) => !_matchesHomeFeedback(candidate, video, action))
          .toList();
      _videoTabs[FeedTab.home] = _applyHomeFeedbackOverlays(_homeBaseVideos);
      _notify();
      final label = action == VideoFeedbackAction.notInterested
          ? 'Removed from Home feed'
          : "Won't recommend ${video.channel.isNotEmpty ? video.channel : 'channel'}";
      onShowMessage?.call(label);
    } catch (e) {
      if (_disposed || _serverGeneration != generation) return;
      _activeHomeFeedback.removeWhere((m) => m.id == mutationId);
      _videoTabs[FeedTab.home] = _applyHomeFeedbackOverlays(_homeBaseVideos);
      _notify();
      final actionLabel = action == VideoFeedbackAction.notInterested
          ? 'mark not interested'
          : 'hide channel recommendations';
      onActionError?.call(actionLabel, e);
    }
  }

  Future<void> hideChannel(WatchedChannelSummary channel) async {
    final generation = _serverGeneration;
    final mutationSeq = ++_channelMutationSeq;
    _activeChannelMutations++;
    _invalidateTabRequests(FeedTab.channels);
    _hiddenChannelKeys.add(channel.stableKey);
    _channels = _channels.where((c) => c.stableKey != channel.stableKey).toList();
    _notify();
    try {
      await proxyClient.hideWatchedChannel(channelId: channel.channelId, name: channel.name);
      if (!_disposed && _serverGeneration == generation) {
        _confirmedHiddenChannelKeys.add(channel.stableKey);
        _confirmedChannels = _confirmedChannels
            .where((c) => c.stableKey != channel.stableKey)
            .toList();
      }
    } catch (e) {
      if (_disposed || _serverGeneration != generation) return;
      _hiddenChannelKeys.remove(channel.stableKey);
      if (_channelMutationSeq == mutationSeq && _activeChannelMutations == 1) {
        _channels = _confirmedChannels
            .where((c) => !_hiddenChannelKeys.contains(c.stableKey))
            .toList();
        _notify();
      } else {
        _needsChannelReconcile = true;
      }
      onActionError?.call('hide channel', e);
    } finally {
      if (_serverGeneration == generation) {
        _activeChannelMutations--;
        if (!_disposed && _activeChannelMutations == 0 && _needsChannelReconcile) {
          _needsChannelReconcile = false;
          unawaited(loadTab(FeedTab.channels, refresh: true, silent: true));
        }
      }
    }
  }

  Future<bool> confirmSwipeHideChannel(WatchedChannelSummary channel) async {
    final generation = _serverGeneration;
    ++_channelMutationSeq;
    _activeChannelMutations++;
    _invalidateTabRequests(FeedTab.channels);
    try {
      await proxyClient.hideWatchedChannel(channelId: channel.channelId, name: channel.name);
      if (!_disposed && _serverGeneration == generation) {
        _confirmedHiddenChannelKeys.add(channel.stableKey);
        _confirmedChannels = _confirmedChannels
            .where((c) => c.stableKey != channel.stableKey)
            .toList();
        return true;
      }
      return false;
    } catch (e) {
      if (!_disposed && _serverGeneration == generation) {
        _hiddenChannelKeys.remove(channel.stableKey);
        if (!_channels.any((c) => c.stableKey == channel.stableKey)) {
          _needsChannelReconcile = true;
        }
        onActionError?.call('hide channel', e);
      }
      return false;
    } finally {
      if (_serverGeneration == generation) {
        _activeChannelMutations--;
        if (!_disposed && _activeChannelMutations == 0 && _needsChannelReconcile) {
          _needsChannelReconcile = false;
          unawaited(loadTab(FeedTab.channels, refresh: true, silent: true));
        }
      }
    }
  }

  int get serverGeneration => _serverGeneration;

  void completeSwipeHideChannel(WatchedChannelSummary channel, {int? generation}) {
    if (_disposed || (generation != null && generation != _serverGeneration)) return;
    ++_channelMutationSeq;
    _hiddenChannelKeys.add(channel.stableKey);
    _invalidateTabRequests(FeedTab.channels);
    _channels = _channels.where((c) => c.stableKey != channel.stableKey).toList();
    _notify();
  }

  Future<void> _applyPinnedOrder(List<WatchedChannelSummary> optimistic, List<String> pinnedIds) {
    if (_disposed) return Future<void>.value();
    final generation = _serverGeneration;
    final mutationSeq = ++_channelMutationSeq;
    _activeChannelMutations++;
    _pendingPinnedOrderCount++;
    _invalidateTabRequests(FeedTab.channels);
    _channels = optimistic;
    _notify();

    final next = _channelsOrderQueue.then((_) async {
      if (_disposed || _serverGeneration != generation) return;
      try {
        await proxyClient.updatePinnedChannels(pinnedIds);
        if (!_disposed && _serverGeneration == generation) {
          _confirmedChannels = optimistic
              .where((c) => !_confirmedHiddenChannelKeys.contains(c.stableKey))
              .toList();
        }
      } catch (e) {
        if (_disposed || _serverGeneration != generation) return;
        if (_channelMutationSeq == mutationSeq && _activeChannelMutations == 1) {
          _channels = _confirmedChannels
              .where((c) => !_hiddenChannelKeys.contains(c.stableKey))
              .toList();
          _notify();
        } else {
          _needsChannelReconcile = true;
        }
        onActionError?.call('save channel order', e);
      } finally {
        if (_serverGeneration == generation) {
          _pendingPinnedOrderCount--;
          _activeChannelMutations--;
          if (!_disposed && _activeChannelMutations == 0 && _needsChannelReconcile) {
            _needsChannelReconcile = false;
            unawaited(loadTab(FeedTab.channels, refresh: true, silent: true));
          }
        }
      }
    });
    _channelsOrderQueue = next;
    return next;
  }

  void _applyPinnedIds(List<String> nextPinnedIds) {
    final nextSet = nextPinnedIds.toSet();
    final byKey = {for (final c in _channels) c.stableKey: c};
    final optimistic = [
      for (final id in nextPinnedIds)
        if (byKey.containsKey(id)) byKey[id]!.copyWith(isPinned: true),
      for (final c in _channels)
        if (!nextSet.contains(c.stableKey)) c.copyWith(isPinned: false),
    ];
    unawaited(_applyPinnedOrder(optimistic, nextPinnedIds));
  }

  void reorderPhoneChannel(int oldIndex, int newIndex) {
    final result = computeReorderedPinnedChannels(_channels, oldIndex, newIndex);
    if (identical(result.channels, _channels)) return;
    unawaited(_applyPinnedOrder(result.channels, result.pinnedIds));
  }

  void togglePinChannel(WatchedChannelSummary channel) {
    final pinnedIds = _channels.where((c) => c.isPinned).map((c) => c.stableKey).toList();
    final nextPinnedIds = channel.isPinned
        ? pinnedIds.where((id) => id != channel.stableKey).toList()
        : [...pinnedIds, channel.stableKey];
    _applyPinnedIds(nextPinnedIds);
  }

  void movePinnedChannel(WatchedChannelSummary channel, int delta) {
    final pinnedIds = _channels.where((c) => c.isPinned).map((c) => c.stableKey).toList();
    final idx = pinnedIds.indexOf(channel.stableKey);
    if (idx < 0) return;
    final target = idx + delta;
    if (target < 0 || target >= pinnedIds.length) return;
    final nextPinnedIds = List<String>.from(pinnedIds);
    final moved = nextPinnedIds.removeAt(idx);
    nextPinnedIds.insert(target, moved);
    _applyPinnedIds(nextPinnedIds);
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
