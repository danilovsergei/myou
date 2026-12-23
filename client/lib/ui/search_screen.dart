import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/video_models.dart';
import '../services/proxy_client.dart';
import '../services/video_share_service.dart';
import '../services/voice_input_service.dart';
import 'channel_screen.dart';
import 'tv_focusable.dart';
import 'video_thumbnail_card.dart';

/// Full-screen YouTube-style search page for both Phone and Google TV.
/// On TV, shows a single top-bar search pill (short-press OK to type, hold OK anywhere
/// to voice search) and auto-searches after voice input while keeping focus on the bar.
class SearchScreen extends StatefulWidget {
  final ProxyClient proxyClient;
  final bool isTv;
  final ValueChanged<RecommendedVideo> onSelectVideo;
  final VoiceInputService? voiceInputService;
  final bool autoStartVoice;

  const SearchScreen({
    super.key,
    required this.proxyClient,
    required this.isTv,
    required this.onSelectVideo,
    this.voiceInputService,
    this.autoStartVoice = false,
  });

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'search_query_field');
  final FocusNode _voiceFocusNode = FocusNode(debugLabel: 'search_voice_button');
  final FocusNode _queryButtonFocusNode = FocusNode(debugLabel: 'search_query_button');
  final FocusNode _firstResultFocusNode = FocusNode(debugLabel: 'search_first_result');
  final FocusNode _retryFocusNode = FocusNode(debugLabel: 'search_retry');
  final FocusNode _rootFocusNode = FocusNode(debugLabel: 'search_root');

  late final VoiceInputService _voiceService;
  late final bool _ownsVoiceService;

  Timer? _rootLongPressTimer;
  bool _rootSelectDown = false;
  bool _rootLongPressFired = false;

  bool _tvEditingQuery = false;
  int _searchGeneration = 0;
  String _activeQuery = '';
  List<SearchChannel> _channels = const [];
  List<RecommendedVideo> _videos = const [];
  bool _loading = false;
  bool _hasSearched = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _ownsVoiceService = widget.voiceInputService == null;
    _voiceService = widget.voiceInputService ?? VoiceInputService(proxyClient: widget.proxyClient);
    _voiceService.addListener(_onVoiceStateChanged);
    _voiceService.setVoiceKeyCallback(_handleVoiceButtonTap);
    if (widget.autoStartVoice) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_handleVoiceButtonTap());
        }
      });
    }
  }

  void _onVoiceStateChanged() {
    if (mounted) setState(() {});
  }

  void _cancelRootLongPress() {
    _rootLongPressTimer?.cancel();
    _rootLongPressTimer = null;
    _rootSelectDown = false;
    _rootLongPressFired = false;
  }

  @override
  void dispose() {
    _cancelRootLongPress();
    _voiceService.setVoiceKeyCallback(null);
    _voiceService.removeListener(_onVoiceStateChanged);
    if (_ownsVoiceService) {
      _voiceService.dispose();
    }
    _controller.dispose();
    _focusNode.dispose();
    _voiceFocusNode.dispose();
    _queryButtonFocusNode.dispose();
    _firstResultFocusNode.dispose();
    _retryFocusNode.dispose();
    _rootFocusNode.dispose();
    super.dispose();
  }

  void _enterTvEditMode() {
    if (!widget.isTv) return;
    _cancelRootLongPress();
    setState(() => _tvEditingQuery = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tvEditingQuery) {
        _focusNode.requestFocus();
        _controller.selection = TextSelection.collapsed(offset: _controller.text.length);
      }
    });
  }

  void _scheduleTvQueryButtonFocus() {
    if (!widget.isTv) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.isTv && !_tvEditingQuery) {
        _queryButtonFocusNode.requestFocus();
      }
    });
  }

  void _exitTvEditMode() {
    if (!widget.isTv || !_tvEditingQuery) return;
    _focusNode.unfocus();
    setState(() => _tvEditingQuery = false);
    _scheduleTvQueryButtonFocus();
  }

  void _focusBelowTopBar() {
    if (_channels.isNotEmpty || _videos.isNotEmpty) {
      _firstResultFocusNode.requestFocus();
    } else if (_error != null) {
      _retryFocusNode.requestFocus();
    }
  }

  void _openChannel(SearchChannel channel) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChannelScreen(
          channelId: channel.channelId,
          initialChannelName: channel.name,
          proxyClient: widget.proxyClient,
          isTv: widget.isTv,
          onSelectVideo: widget.onSelectVideo,
        ),
      ),
    );
  }

  void _handleBackOrEscape() {
    if (_voiceService.state != VoiceInputState.idle) {
      unawaited(_voiceService.cancel());
      _scheduleTvQueryButtonFocus();
      return;
    }
    if (widget.isTv && _tvEditingQuery) {
      _exitTvEditMode();
      return;
    }
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  KeyEventResult _handleRootKeyEvent(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
      _handleBackOrEscape();
      return KeyEventResult.handled;
    }

    if (!widget.isTv || _tvEditingQuery || !isTvSelectKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }

    if (event is KeyDownEvent) {
      _cancelRootLongPress();
      _rootSelectDown = true;
      _rootLongPressTimer = Timer(kTvLongPressDuration, () {
        if (!mounted || !_rootSelectDown || _tvEditingQuery) return;
        _rootLongPressFired = true;
        _rootSelectDown = false;
        _rootLongPressTimer = null;
        unawaited(_handleVoiceButtonTap());
      });
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) {
      return (_rootSelectDown || _rootLongPressFired)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      _cancelRootLongPress();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _handleVoiceButtonTap() async {
    if (_voiceService.state == VoiceInputState.listening) {
      await _voiceService.stopListening();
      return;
    }
    if (_voiceService.state == VoiceInputState.transcribing) {
      return;
    }

    _focusNode.unfocus();
    final wasTvEditing = widget.isTv && _tvEditingQuery;
    if (wasTvEditing) {
      setState(() => _tvEditingQuery = false);
      _scheduleTvQueryButtonFocus();
    } else if (widget.isTv) {
      _queryButtonFocusNode.requestFocus();
    }

    try {
      final result = await _voiceService.captureSpeech();
      if (!mounted || result.cancelled) return;
      final text = result.text.trim();
      if (text.isEmpty) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text("Didn't catch that. Try speaking again.")),
          );
        return;
      }
      _controller.text = text;
      _controller.selection = TextSelection.collapsed(offset: text.length);
      if (widget.isTv && _tvEditingQuery) {
        setState(() => _tvEditingQuery = false);
      }
      await _runSearch();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(e.toString()),
            backgroundColor: const Color(0xFF8B1D1D),
          ),
        );
    }
  }

  void _clearQuery() {
    _controller.clear();
    _focusNode.requestFocus();
  }

  Future<void> _runSearch({bool refresh = false}) async {
    final rawText = _controller.text.trim();
    final query = (refresh && rawText.isEmpty) ? _activeQuery : rawText;
    if (query.isEmpty) return;

    _focusNode.unfocus();
    if (widget.isTv && _tvEditingQuery) {
      setState(() => _tvEditingQuery = false);
    }
    final gen = ++_searchGeneration;
    final isSameQueryRefresh = refresh && query == _activeQuery;

    setState(() {
      _activeQuery = query;
      _hasSearched = true;
      _loading = true;
      _error = null;
      if (!isSameQueryRefresh) {
        _channels = const [];
        _videos = const [];
      }
    });

    _scheduleTvQueryButtonFocus();

    try {
      final results = await widget.proxyClient.searchVideos(query, refresh: refresh);
      if (!mounted || gen != _searchGeneration) return;
      final channels = widget.proxyClient.channelsForSearch(query);
      if (refresh) {
        widget.proxyClient.watchProgress.reconcileWithServer(results);
      }
      setState(() {
        _channels = channels;
        _videos = results;
        _loading = false;
      });
      _scheduleTvQueryButtonFocus();
    } catch (e) {
      if (!mounted || gen != _searchGeneration) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
      if (_channels.isNotEmpty || _videos.isNotEmpty) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Search failed: $e'),
              backgroundColor: const Color(0xFF8B1D1D),
              action: SnackBarAction(
                label: 'Retry',
                textColor: Colors.white,
                onPressed: () => _runSearch(refresh: true),
              ),
            ),
          );
      }
    }
  }

  Widget _buildQueryTextField({required bool isTvEdit}) {
    return TextField(
      key: const Key('search_query_field'),
      controller: _controller,
      focusNode: _focusNode,
      autofocus: true,
      textInputAction: TextInputAction.search,
      onSubmitted: (_) {
        if (isTvEdit) {
          _exitTvEditMode();
        }
        unawaited(_runSearch());
      },
      style: const TextStyle(color: Colors.white, fontSize: 16),
      cursorColor: const Color(0xFFFF0033),
      decoration: InputDecoration(
        hintText: 'Search YouTube...',
        hintStyle: TextStyle(color: Colors.grey[500]),
        filled: true,
        fillColor: const Color(0xFF222228),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        suffixIcon: ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (_, value, _) {
            if (value.text.isEmpty) return const SizedBox.shrink();
            return IconButton(
              key: const Key('search_clear_button'),
              tooltip: 'Clear',
              onPressed: _clearQuery,
              icon: const Icon(Icons.close, color: Colors.white70, size: 20),
            );
          },
        ),
      ),
    );
  }

  Widget _buildTvTopBar() {
    if (_tvEditingQuery) {
      return _buildQueryTextField(isTvEdit: true);
    }

    final voiceState = _voiceService.state;
    final isListening = voiceState == VoiceInputState.listening;
    final isTranscribing = voiceState == VoiceInputState.transcribing;
    final queryText = _controller.text.trim();

    final Color bg;
    final Color focusedBg;
    final String label;
    final Color labelColor;
    final Widget leading;
    final VoidCallback onTap;

    if (isListening) {
      bg = const Color(0xFF7F1D1D);
      focusedBg = const Color(0xFFB91C1C);
      label = 'Listening... Speak now (OK to stop)';
      labelColor = Colors.white;
      leading = const Icon(Icons.stop_circle, color: Colors.white, size: 20);
      onTap = _handleVoiceButtonTap;
    } else if (isTranscribing) {
      bg = const Color(0xFF1E3A8A);
      focusedBg = const Color(0xFF1D4ED8);
      label = 'Transcribing with Gemini...';
      labelColor = Colors.white;
      leading = _buildVoiceIcon();
      onTap = () {};
    } else {
      bg = const Color(0xFF222228);
      focusedBg = const Color(0xFF2B2B36);
      label = queryText.isNotEmpty ? queryText : 'Press OK to type • Hold OK to speak';
      labelColor = queryText.isNotEmpty ? Colors.white : Colors.grey[400]!;
      leading = Icon(Icons.search, color: Colors.grey[300], size: 20);
      onTap = _enterTvEditMode;
    }

    return TvFocusable(
      key: const Key('search_query_button'),
      focusNode: _queryButtonFocusNode,
      autoFocus: true,
      onDown: _focusBelowTopBar,
      borderRadius: BorderRadius.circular(24),
      normalBackgroundColor: bg,
      normalBorderColor: Colors.white24,
      focusedBackgroundColor: focusedBg,
      focusedBorderColor: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      onTap: onTap,
      child: Row(
        children: [
          leading,
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: labelColor, fontSize: 15),
            ),
          ),
          if (!isListening && !isTranscribing) ...[
            const SizedBox(width: 8),
            Icon(Icons.mic_none, color: Colors.grey[400], size: 20),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleBackOrEscape();
        }
      },
      child: TvLongPressActionScope(
        onLongPress: (widget.isTv && !_tvEditingQuery) ? _handleVoiceButtonTap : null,
        longPressDuration: kTvLongPressDuration,
        child: Focus(
          focusNode: _rootFocusNode,
          onKeyEvent: _handleRootKeyEvent,
          child: Scaffold(
            backgroundColor: const Color(0xFF0F0F0F),
            appBar: AppBar(
              automaticallyImplyLeading: !widget.isTv,
              backgroundColor: const Color(0xFF0F0F0F),
              surfaceTintColor: Colors.transparent,
              titleSpacing: widget.isTv ? 20 : 0,
              title: widget.isTv
                  ? Padding(
                      padding: const EdgeInsets.only(right: 20),
                      child: _buildTvTopBar(),
                    )
                  : Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: _buildQueryTextField(isTvEdit: false),
                    ),
              actions: widget.isTv
                  ? null
                  : [
                      IconButton(
                        key: const Key('search_voice_button'),
                        focusNode: _voiceFocusNode,
                        tooltip: _voiceService.state == VoiceInputState.listening
                            ? 'Stop listening'
                            : 'Voice search',
                        focusColor: const Color(0x4DFFFFFF),
                        onPressed: _voiceService.state == VoiceInputState.transcribing
                            ? null
                            : _handleVoiceButtonTap,
                        visualDensity: VisualDensity.compact,
                        icon: _buildVoiceIcon(),
                      ),
                    ],
            ),
            body: Column(
              children: [
                if (_voiceService.state != VoiceInputState.idle) _buildVoiceBanner(),
                Expanded(child: _buildBody()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVoiceIcon() {
    return switch (_voiceService.state) {
      VoiceInputState.listening => const Icon(Icons.stop_circle, color: Color(0xFFFF3B30), size: 20),
      VoiceInputState.transcribing => const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: Colors.white,
          ),
        ),
      VoiceInputState.idle => const Icon(Icons.mic, color: Colors.white, size: 20),
    };
  }

  Widget _buildVoiceBanner() {
    final isListening = _voiceService.state == VoiceInputState.listening;
    final progressBar = LinearProgressIndicator(
      value: isListening ? _voiceService.level.clamp(0.05, 1.0) : null,
      minHeight: 3,
      backgroundColor: Colors.white12,
      color: isListening ? const Color(0xFFFF3B30) : const Color(0xFF60A5FA),
    );
    if (widget.isTv) {
      return Container(
        key: const Key('voice_listening_banner'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
        color: const Color(0xFF0F0F0F),
        child: progressBar,
      );
    }
    return Container(
      key: const Key('voice_listening_banner'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: const Color(0xFF1E1E26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                isListening ? Icons.mic : Icons.auto_awesome,
                size: 18,
                color: isListening ? const Color(0xFFFF3B30) : const Color(0xFF60A5FA),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isListening
                      ? 'Listening... Speak now (press OK to stop)'
                      : 'Transcribing with Gemini...',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          progressBar,
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (!_hasSearched && !_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: widget.isTv
              ? [
                  Icon(Icons.mic, size: 56, color: Colors.grey[500]),
                  const SizedBox(height: 12),
                  Text(
                    'Hold OK anywhere to voice search',
                    style: TextStyle(color: Colors.grey[300], fontSize: 16),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Short-press OK on the search bar to type',
                    style: TextStyle(color: Colors.grey[500], fontSize: 13),
                  ),
                ]
              : [
                  Icon(Icons.search, size: 56, color: Colors.grey[700]),
                  const SizedBox(height: 12),
                  Text(
                    'Search YouTube videos',
                    style: TextStyle(color: Colors.grey[400], fontSize: 16),
                  ),
                ],
        ),
      );
    }

    if (_loading && _channels.isEmpty && _videos.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: Color(0xFFFF0033)),
      );
    }

    if (_error != null && _channels.isEmpty && _videos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, color: Color(0xFFFF5252), size: 44),
                const SizedBox(height: 12),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey[300], fontSize: 13),
                ),
                const SizedBox(height: 16),
                if (widget.isTv)
                  TvFocusable(
                    key: const Key('search_retry_button'),
                    focusNode: _retryFocusNode,
                    onUp: () => _queryButtonFocusNode.requestFocus(),
                    borderRadius: BorderRadius.circular(24),
                    normalBackgroundColor: const Color(0xFFFF0033),
                    focusedBackgroundColor: const Color(0xFFFF1A47),
                    focusedBorderColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                    onTap: () => _runSearch(refresh: true),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.refresh, color: Colors.white, size: 20),
                        SizedBox(width: 8),
                        Text(
                          'Retry',
                          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  )
                else
                  ElevatedButton.icon(
                    key: const Key('search_retry_button'),
                    focusNode: _retryFocusNode,
                    onPressed: () => _runSearch(refresh: true),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFF0033),
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry'),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    if (_channels.isEmpty && _videos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'No videos found for "$_activeQuery".',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey[400], fontSize: 15),
          ),
        ),
      );
    }

    return ListenableBuilder(
      listenable: widget.proxyClient.watchProgress,
      builder: (context, _) {
        if (widget.isTv) {
          return CustomScrollView(
            key: const Key('search_tv_grid'),
            slivers: [
              if (_channels.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(24, 20, 24, _videos.isNotEmpty ? 4 : 24),
                  sliver: SliverList.separated(
                    itemCount: _channels.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final channel = _channels[index];
                      return TvFocusable(
                        key: Key('search_channel_${channel.channelId}'),
                        focusNode: index == 0 ? _firstResultFocusNode : null,
                        onUp: index == 0 ? () => _queryButtonFocusNode.requestFocus() : null,
                        normalBackgroundColor: const Color(0xFF18181E),
                        normalBorderColor: Colors.white12,
                        focusedBackgroundColor: const Color(0xFF242430),
                        focusedBorderColor: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                        onTap: () => _openChannel(channel),
                        child: _buildChannelCardContent(channel, isTv: true),
                      );
                    },
                  ),
                ),
              if (_videos.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.all(24),
                  sliver: SliverGrid(
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 20,
                      crossAxisSpacing: 20,
                      childAspectRatio: 16 / 14,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final video = widget.proxyClient.watchProgress.applyTo(_videos[index]);
                        return TvFocusable(
                          focusNode:
                              (_channels.isEmpty && index == 0) ? _firstResultFocusNode : null,
                          onUp: (_channels.isEmpty && index < 3)
                              ? () => _queryButtonFocusNode.requestFocus()
                              : null,
                          scaleFactor: 1.03,
                          normalBackgroundColor: const Color(0xFF181818),
                          focusedBackgroundColor: const Color(0xFF22222A),
                          focusedBorderColor: Colors.white,
                          onTap: () => widget.onSelectVideo(video),
                          child: VideoThumbnailCard(
                            video: video,
                            compact: false,
                            showChannelRow: true,
                          ),
                        );
                      },
                      childCount: _videos.length,
                    ),
                  ),
                ),
            ],
          );
        }

        final totalCount = _channels.length + _videos.length;
        return RefreshIndicator(
          color: const Color(0xFFFF0033),
          onRefresh: () => _runSearch(refresh: true),
          child: ListView.builder(
            key: const Key('search_video_list'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 24),
            itemCount: totalCount,
            itemBuilder: (context, index) {
              if (index < _channels.length) {
                final channel = _channels[index];
                return Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                  child: Material(
                    color: const Color(0xFF18181E),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: const BorderSide(color: Colors.white12),
                    ),
                    child: InkWell(
                      key: Key('search_channel_${channel.channelId}'),
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _openChannel(channel),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: _buildChannelCardContent(channel, isTv: false),
                      ),
                    ),
                  ),
                );
              }
              final video = widget.proxyClient.watchProgress
                  .applyTo(_videos[index - _channels.length]);
              return InkWell(
                onTap: () => widget.onSelectVideo(video),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: VideoThumbnailCard(
                    video: video,
                    compact: true,
                    showChannelRow: true,
                    onShare: () => VideoShareService.shareVideoWithFeedback(
                      context,
                      videoId: video.id,
                      title: video.title,
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildChannelCardContent(SearchChannel channel, {required bool isTv}) {
    final avatarSize = isTv ? 60.0 : 48.0;
    final subParts = <String>[
      if (channel.handle.isNotEmpty) channel.handle,
      if (channel.formattedSubscriberCount.isNotEmpty) channel.formattedSubscriberCount,
    ];
    final subtitle = subParts.join(' • ');

    return Row(
      children: [
        ClipOval(
          child: SizedBox(
            width: avatarSize,
            height: avatarSize,
            child: channel.avatarUrl.isNotEmpty
                ? Image.network(
                    channel.avatarUrl,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => _channelAvatarFallback(avatarSize),
                  )
                : _channelAvatarFallback(avatarSize),
          ),
        ),
        SizedBox(width: isTv ? 16 : 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      channel.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: isTv ? 18 : 15,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF0033).withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: const Color(0xFFFF0033).withValues(alpha: 0.6),
                      ),
                    ),
                    child: const Text(
                      'CHANNEL',
                      style: TextStyle(
                        color: Color(0xFFFF8A9B),
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ],
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.grey[400], fontSize: isTv ? 13 : 12),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 8),
        Icon(Icons.chevron_right, color: Colors.grey[400], size: isTv ? 26 : 22),
      ],
    );
  }

  Widget _channelAvatarFallback(double size) => Container(
        width: size,
        height: size,
        color: const Color(0xFF282834),
        child: Icon(Icons.person, color: Colors.white60, size: size * 0.55),
      );
}
