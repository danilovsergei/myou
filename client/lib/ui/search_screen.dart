import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:myou_protocol/myou_protocol.dart';
import '../services/app_settings_service.dart';
import '../services/proxy_client.dart';
import '../services/voice_input_service.dart';
import 'app_theme.dart';
import 'channel_screen.dart';
import 'search_results_widgets.dart';
import 'tv_focusable.dart';
import 'video_search_controller.dart';

/// Full-screen YouTube-style search page for both Phone and Google TV.
/// On TV, shows a single top-bar search pill (short-press OK to type, hold OK anywhere
/// to voice search) and auto-searches after voice input while keeping focus on the bar.
class SearchScreen extends StatefulWidget {
  final ProxyClient proxyClient;
  final AppSettingsService? settingsService;
  final bool isTv;
  final ValueChanged<RecommendedVideo> onSelectVideo;
  final VoiceInputService? voiceInputService;
  final bool autoStartVoice;

  const SearchScreen({
    super.key,
    required this.proxyClient,
    this.settingsService,
    required this.isTv,
    required this.onSelectVideo,
    this.voiceInputService,
    this.autoStartVoice = false,
  });

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> with WidgetsBindingObserver {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'search_query_field');
  final FocusNode _voiceFocusNode = FocusNode(debugLabel: 'search_voice_button');
  final FocusNode _queryButtonFocusNode = FocusNode(debugLabel: 'search_query_button');
  final FocusNode _firstResultFocusNode = FocusNode(debugLabel: 'search_first_result');
  final FocusNode _retryFocusNode = FocusNode(debugLabel: 'search_retry');
  final FocusNode _rootFocusNode = FocusNode(debugLabel: 'search_root');

  late final VoiceInputService _voiceService;
  late final bool _ownsVoiceService;
  late final VideoSearchController _searchController;

  final TvLongPressTimer _rootLongPress = TvLongPressTimer();

  bool _tvEditingQuery = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _searchController = VideoSearchController(proxyClient: widget.proxyClient);
    _ownsVoiceService = widget.voiceInputService == null;
    _voiceService = widget.voiceInputService ?? VoiceInputService(proxyClient: widget.proxyClient);
    _voiceService.addListener(_onVoiceStateChanged);
    if (widget.autoStartVoice) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_handleVoiceButtonTap());
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    _voiceService.setVoiceKeyCallback(isCurrent ? _handleVoiceButtonTap : null);
  }

  void _onVoiceStateChanged() {
    if (mounted) setState(() {});
  }

  void _cancelRootLongPress() => _rootLongPress.cancel();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused || state == AppLifecycleState.hidden) &&
        _voiceService.state == VoiceInputState.listening &&
        !_voiceService.isAwaitingStart) {
      unawaited(_voiceService.cancel());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelRootLongPress();
    _voiceService.setVoiceKeyCallback(null);
    _voiceService.removeListener(_onVoiceStateChanged);
    if (_ownsVoiceService) {
      _voiceService.dispose();
    }
    _searchController.dispose();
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
    if (_searchController.hasResults) {
      _firstResultFocusNode.requestFocus();
    } else if (_searchController.error != null) {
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
          settingsService: widget.settingsService,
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
      _rootLongPress.start(
        kTvLongPressDuration,
        () => mounted && !_tvEditingQuery,
        () => unawaited(_handleVoiceButtonTap()),
      );
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) {
      return _rootLongPress.isActive ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      _cancelRootLongPress();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _handleVoiceButtonTap() async {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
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
          ..showSnackBar(const SnackBar(content: Text("Didn't catch that. Try speaking again.")));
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
        ..showSnackBar(SnackBar(content: Text(e.toString()), backgroundColor: AppColors.dangerBg));
    }
  }

  void _clearQuery() {
    _controller.clear();
    _focusNode.requestFocus();
  }

  Future<void> _runSearch({bool refresh = false}) async {
    final rawText = _controller.text.trim();
    final query = (refresh && rawText.isEmpty) ? _searchController.activeQuery : rawText;
    if (query.isEmpty) return;

    _focusNode.unfocus();
    if (widget.isTv && _tvEditingQuery) {
      setState(() => _tvEditingQuery = false);
    }
    _scheduleTvQueryButtonFocus();

    await _searchController.search(query, refresh: refresh);
    if (!mounted) return;
    final err = _searchController.error;
    if (err != null && _searchController.hasResults) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Search failed: $err'),
            backgroundColor: AppColors.dangerBg,
            action: SnackBarAction(
              label: 'Retry',
              textColor: Colors.white,
              onPressed: () => _runSearch(refresh: true),
            ),
          ),
        );
    } else if (err == null) {
      _scheduleTvQueryButtonFocus();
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
      cursorColor: AppColors.brandRed,
      decoration: InputDecoration(
        hintText: 'Search YouTube...',
        hintStyle: TextStyle(color: Colors.grey[500]),
        filled: true,
        fillColor: AppColors.surfaceElevated,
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
    final VoidCallback? onTap;

    if (isListening) {
      bg = AppColors.dangerBg;
      focusedBg = AppColors.errorRed;
      label = 'Listening... Speak now (OK to stop)';
      labelColor = Colors.white;
      leading = const Icon(Icons.stop_circle, color: Colors.white, size: 20);
      onTap = _handleVoiceButtonTap;
    } else if (isTranscribing) {
      bg = AppColors.bannerBg;
      focusedBg = AppColors.tvFocusBlue;
      label = 'Transcribing with Gemini...';
      labelColor = Colors.white;
      leading = _buildVoiceIcon();
      onTap = null;
    } else {
      bg = AppColors.surfaceElevated;
      focusedBg = AppColors.surfaceHover;
      label = queryText.isNotEmpty ? queryText : 'Press OK to type • Hold OK to speak';
      labelColor = queryText.isNotEmpty ? Colors.white : Colors.grey[400]!;
      leading = Icon(Icons.search, color: Colors.grey[300], size: 20);
      onTap = _enterTvEditMode;
    }

    return TvFocusable(
      key: const Key('search_query_button'),
      focusNode: _queryButtonFocusNode,
      allowFocusWhenDisabled: isTranscribing,
      autoFocus: true,
      onDown: _focusBelowTopBar,
      style: TvFocusableStyle(
        borderRadius: BorderRadius.circular(24),
        normalBackgroundColor: bg,
        normalBorderColor: Colors.white24,
        focusedBackgroundColor: focusedBg,
        focusedBorderColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      ),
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
        child: Focus(
          focusNode: _rootFocusNode,
          onKeyEvent: _handleRootKeyEvent,
          child: Scaffold(
            backgroundColor: AppColors.scaffoldBg,
            appBar: AppBar(
              automaticallyImplyLeading: !widget.isTv,
              backgroundColor: AppColors.scaffoldBg,
              surfaceTintColor: Colors.transparent,
              titleSpacing: widget.isTv ? 20 : 0,
              title: widget.isTv
                  ? Padding(padding: const EdgeInsets.only(right: 20), child: _buildTvTopBar())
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
                        focusColor: Colors.white30,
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
                Expanded(
                  child: ListenableBuilder(
                    listenable: _searchController,
                    builder: (_, _) => SearchResultsBody(
                      controller: _searchController,
                      isTv: widget.isTv,
                      queryButtonFocusNode: _queryButtonFocusNode,
                      firstResultFocusNode: _firstResultFocusNode,
                      retryFocusNode: _retryFocusNode,
                      onRetry: _runSearch,
                      onOpenChannel: _openChannel,
                      onSelectVideo: widget.onSelectVideo,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVoiceIcon() {
    return switch (_voiceService.state) {
      VoiceInputState.listening => const Icon(
        Icons.stop_circle,
        color: AppColors.errorRed,
        size: 20,
      ),
      VoiceInputState.transcribing => const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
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
      color: isListening ? AppColors.errorRed : AppColors.accentSky,
    );
    if (widget.isTv) {
      return Container(
        key: const Key('voice_listening_banner'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
        color: AppColors.scaffoldBg,
        child: progressBar,
      );
    }
    return Container(
      key: const Key('voice_listening_banner'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: AppColors.surfaceElevated,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                isListening ? Icons.mic : Icons.auto_awesome,
                size: 18,
                color: isListening ? AppColors.errorRed : AppColors.accentSky,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isListening
                      ? 'Listening... Speak now (tap mic to stop)'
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
}
