import 'package:flutter/material.dart';

import '../models/video_models.dart';
import 'app_theme.dart';
import 'feed_chrome_widgets.dart';
import 'tv_focusable.dart';

class FeedChannelsTab extends StatelessWidget {
  final bool isTv;
  final List<WatchedChannelSummary> channels;
  final bool manageMode;
  final VoidCallback onToggleManageMode;
  final Future<void> Function() onRefresh;
  final ValueChanged<WatchedChannelSummary> onOpenChannel;
  final ValueChanged<WatchedChannelSummary> onTogglePin;
  final void Function(WatchedChannelSummary channel, int delta) onMovePinned;
  final ValueChanged<WatchedChannelSummary> onHideChannel;
  final Future<bool> Function(WatchedChannelSummary channel) onConfirmSwipeHide;
  final ValueChanged<WatchedChannelSummary> onCompleteSwipeHide;
  final void Function(int oldIndex, int newIndex) onReorderPhoneChannel;

  const FeedChannelsTab({
    super.key,
    required this.isTv,
    required this.channels,
    required this.manageMode,
    required this.onToggleManageMode,
    required this.onRefresh,
    required this.onOpenChannel,
    required this.onTogglePin,
    required this.onMovePinned,
    required this.onHideChannel,
    required this.onConfirmSwipeHide,
    required this.onCompleteSwipeHide,
    required this.onReorderPhoneChannel,
  });

  @override
  Widget build(BuildContext context) {
    if (isTv) {
      final tvPinnedIds = manageMode
          ? channels.where((c) => c.isPinned).map((c) => c.stableKey).toList()
          : const <String>[];
      return Column(
        children: [
          FeedTvManageToggle(
            toggleKey: const Key('tv_channels_manage_toggle'),
            manageMode: manageMode,
            onToggle: onToggleManageMode,
          ),
          Expanded(
            child: GridView.custom(
              key: const Key('tv_channels_grid'),
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 16,
                crossAxisSpacing: 16,
                childAspectRatio: manageMode ? 1.75 : 2.4,
              ),
              childrenDelegate: SliverChildBuilderDelegate(
                (context, index) {
                  final channel = channels[index];
                  final borderColor = channel.hasNewVideos
                      ? AppColors.brandRed.withValues(alpha: 0.45)
                      : (channel.isPinned ? Colors.amber.withValues(alpha: 0.55) : Colors.white12);
                  final cardKey = channel.channelId.isNotEmpty
                      ? Key('watched_channel_${channel.channelId}')
                      : ValueKey('watched_channel_name_${channel.stableKey}');
                  if (manageMode) {
                    final pinIdx = tvPinnedIds.indexOf(channel.stableKey);
                    final canMoveLeft = pinIdx > 0;
                    final canMoveRight = pinIdx >= 0 && pinIdx < tvPinnedIds.length - 1;
                    return Container(
                      key: cardKey,
                      decoration: BoxDecoration(
                        color: const Color(0xFF18181E),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: borderColor),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _buildChannelCardContent(channel, isTvCard: true),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              _buildTvManageAction(
                                actionKey: Key('tv_channel_pin_${channel.stableKey}'),
                                icon: channel.isPinned
                                    ? Icons.push_pin_rounded
                                    : Icons.push_pin_outlined,
                                color: channel.isPinned ? Colors.amber : Colors.white70,
                                onTap: () => onTogglePin(channel),
                              ),
                              if (channel.isPinned) ...[
                                const SizedBox(width: 6),
                                Opacity(
                                  opacity: canMoveLeft ? 1.0 : 0.35,
                                  child: _buildTvManageAction(
                                    actionKey: Key('tv_channel_move_up_${channel.stableKey}'),
                                    icon: Icons.arrow_back_rounded,
                                    color: Colors.white70,
                                    onTap: canMoveLeft
                                        ? () => onMovePinned(channel, -1)
                                        : () {},
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Opacity(
                                  opacity: canMoveRight ? 1.0 : 0.35,
                                  child: _buildTvManageAction(
                                    actionKey: Key('tv_channel_move_down_${channel.stableKey}'),
                                    icon: Icons.arrow_forward_rounded,
                                    color: Colors.white70,
                                    onTap: canMoveRight
                                        ? () => onMovePinned(channel, 1)
                                        : () {},
                                  ),
                                ),
                              ],
                              const SizedBox(width: 6),
                              _buildTvManageAction(
                                actionKey: Key('tv_channel_hide_${channel.stableKey}'),
                                icon: Icons.visibility_off_outlined,
                                color: const Color(0xFFFF8A9B),
                                onTap: () => onHideChannel(channel),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }
                  return TvFocusable(
                    key: cardKey,
                    autoFocus: index == 0,
                    scaleFactor: 1.03,
                    normalBackgroundColor: const Color(0xFF18181E),
                    normalBorderColor: borderColor,
                    focusedBackgroundColor: const Color(0xFF24242E),
                    focusedBorderColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    onTap: () => onOpenChannel(channel),
                    child: _buildChannelCardContent(channel, isTvCard: true),
                  );
                },
                childCount: channels.length,
                findChildIndexCallback: (key) {
                  for (var i = 0; i < channels.length; i++) {
                    final ch = channels[i];
                    final candidate = ch.channelId.isNotEmpty
                        ? Key('watched_channel_${ch.channelId}')
                        : ValueKey('watched_channel_name_${ch.stableKey}');
                    if (candidate == key) return i;
                  }
                  return null;
                },
              ),
            ),
          ),
        ],
      );
    }

    return RefreshIndicator(
      color: AppColors.brandRed,
      onRefresh: onRefresh,
      child: ReorderableListView.builder(
        key: const Key('phone_channels_list'),
        buildDefaultDragHandles: false,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        itemCount: channels.length,
        onReorder: onReorderPhoneChannel,
        itemBuilder: (context, index) {
          final channel = channels[index];
          final borderColor = channel.hasNewVideos
              ? AppColors.brandRed.withValues(alpha: 0.45)
              : (channel.isPinned ? Colors.amber.withValues(alpha: 0.55) : Colors.white12);
          return Padding(
            key: ValueKey('channel_item_${channel.stableKey}'),
            padding: const EdgeInsets.only(bottom: 8),
            child: Dismissible(
              key: ValueKey('channel_dismiss_${channel.stableKey}'),
              direction: DismissDirection.endToStart,
              background: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF8B1D1D),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.centerRight,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.visibility_off_outlined, color: Colors.white, size: 20),
                    SizedBox(width: 6),
                    Text(
                      'Hide',
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
              confirmDismiss: (_) => onConfirmSwipeHide(channel),
              onDismissed: (_) => onCompleteSwipeHide(channel),
              child: Material(
                color: const Color(0xFF18181E),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: borderColor),
                ),
                child: InkWell(
                  key: channel.channelId.isNotEmpty
                      ? Key('watched_channel_${channel.channelId}')
                      : null,
                  borderRadius: BorderRadius.circular(12),
                  onTap: channel.channelId.isNotEmpty ? () => onOpenChannel(channel) : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                    child: _buildChannelCardContent(channel, isTvCard: false, index: index),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTvManageAction({
    required Key actionKey,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return TvFocusable(
      key: actionKey,
      borderRadius: BorderRadius.circular(8),
      normalBackgroundColor: const Color(0xFF24242E),
      normalBorderColor: Colors.white12,
      focusedBackgroundColor: const Color(0xFF353545),
      focusedBorderColor: Colors.white,
      padding: const EdgeInsets.all(6),
      onTap: onTap,
      child: Icon(icon, color: color, size: 18),
    );
  }

  Widget _buildChannelCardContent(
    WatchedChannelSummary channel, {
    required bool isTvCard,
    int? index,
  }) {
    final avatarSize = isTvCard ? 50.0 : 42.0;
    final subtitleParts = <String>[
      if (channel.watchCount > 0) '${channel.watchCount} watched',
      if (channel.isSubscribed) 'Subscribed',
    ];
    final subtitle = subtitleParts.join(' • ');
    final badgeText = channel.newVideoCount > 1 ? '${channel.newVideoCount} NEW' : 'NEW';

    return Row(
      children: [
        if (!isTvCard && index != null)
          ReorderableDragStartListener(
            key: Key('channel_drag_${channel.stableKey}'),
            index: index,
            child: const Padding(
              padding: EdgeInsets.only(right: 6),
              child: Icon(Icons.drag_handle_rounded, color: Colors.white38, size: 20),
            ),
          ),
        Stack(
          clipBehavior: Clip.none,
          children: [
            ClipOval(
              child: SizedBox(
                width: avatarSize,
                height: avatarSize,
                child: channel.avatarUrl.isNotEmpty
                    ? Image.network(
                        channel.avatarUrl,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => _channelMonogram(channel.name, avatarSize),
                      )
                    : _channelMonogram(channel.name, avatarSize),
              ),
            ),
            if (channel.hasNewVideos)
              Positioned(
                right: -1,
                top: -1,
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: AppColors.brandRed,
                    shape: BoxShape.circle,
                    border: Border.all(color: const Color(0xFF18181E), width: 2),
                  ),
                ),
              ),
          ],
        ),
        SizedBox(width: isTvCard ? 12 : 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (channel.isPinned) ...[
                    if (!isTvCard)
                      InkWell(
                        key: Key('channel_pin_${channel.stableKey}'),
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => onTogglePin(channel),
                        child: const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Icon(Icons.push_pin_rounded, color: Colors.amber, size: 15),
                        ),
                      )
                    else
                      const Padding(
                        padding: EdgeInsets.only(right: 4),
                        child: Icon(Icons.push_pin_rounded, color: Colors.amber, size: 15),
                      ),
                  ],
                  Expanded(
                    child: Text(
                      channel.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: isTvCard ? 16 : 14,
                      ),
                    ),
                  ),
                ],
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.grey[400], fontSize: 12),
                ),
              ],
            ],
          ),
        ),
        if (channel.hasNewVideos) ...[
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.brandRed.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.brandRed.withValues(alpha: 0.7)),
            ),
            child: Text(
              badgeText,
              style: const TextStyle(
                color: Color(0xFFFF8A9B),
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
              ),
            ),
          ),
        ],
        if (!isTvCard)
          IconButton(
            key: Key('channel_hide_${channel.stableKey}'),
            tooltip: 'Hide channel',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            visualDensity: VisualDensity.compact,
            onPressed: () => onHideChannel(channel),
            icon: const Icon(Icons.visibility_off_outlined, color: Colors.white54, size: 18),
          )
        else if (channel.channelId.isNotEmpty && !manageMode) ...[
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right_rounded, color: Colors.white38, size: 20),
        ],
      ],
    );
  }

  Widget _channelMonogram(String name, double size) {
    final trimmed = name.trim();
    final initial = trimmed.isNotEmpty ? trimmed.characters.first.toUpperCase() : '?';
    return Container(
      width: size,
      height: size,
      color: const Color(0xFF2B2B36),
      alignment: Alignment.center,
      child: Text(
        initial,
        style: TextStyle(
          color: Colors.white70,
          fontWeight: FontWeight.w700,
          fontSize: size * 0.42,
        ),
      ),
    );
  }
}
