import 'package:flutter/material.dart';

import 'package:myou_protocol/myou_protocol.dart';
import 'app_theme.dart';
import 'feed_chrome_widgets.dart';
import 'feed_controller.dart';
import 'media_collection_widgets.dart';
import 'tv_focusable.dart';

class FeedChannelsTab extends StatelessWidget {
  final bool isTv;
  final FeedController controller;
  final ValueChanged<WatchedChannelSummary> onOpenChannel;

  const FeedChannelsTab({
    super.key,
    required this.isTv,
    required this.controller,
    required this.onOpenChannel,
  });

  @override
  Widget build(BuildContext context) {
    final channels = controller.channels;
    final manageMode = controller.channelsManageMode;
    if (isTv) {
      final tvPinnedIds = manageMode
          ? channels.where((c) => c.isPinned).map((c) => c.stableKey).toList()
          : const <String>[];
      return Column(
        children: [
          FeedTvManageToggle(
            toggleKey: const Key('tv_channels_manage_toggle'),
            manageMode: manageMode,
            onToggle: () => controller.setChannelsManageMode(!manageMode),
          ),
          Expanded(
            child: GridView.custom(
              key: const Key('tv_channels_grid'),
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 16,
                crossAxisSpacing: 16,
                childAspectRatio: tvScaledAspectRatio(context, manageMode ? 1.75 : 2.4),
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
                        color: AppColors.surfaceBg,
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
                                label: channel.isPinned ? 'Unpin channel' : 'Pin channel',
                                color: channel.isPinned ? Colors.amber : Colors.white70,
                                onTap: () => controller.togglePinChannel(channel),
                              ),
                              if (channel.isPinned) ...[
                                const SizedBox(width: 6),
                                Opacity(
                                  opacity: canMoveLeft ? 1.0 : 0.35,
                                  child: _buildTvManageAction(
                                    actionKey: Key('tv_channel_move_up_${channel.stableKey}'),
                                    icon: Icons.arrow_back_rounded,
                                    label: 'Move channel left',
                                    color: Colors.white70,
                                    allowFocusWhenDisabled: true,
                                    onTap: canMoveLeft
                                        ? () => controller.movePinnedChannel(channel, -1)
                                        : null,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Opacity(
                                  opacity: canMoveRight ? 1.0 : 0.35,
                                  child: _buildTvManageAction(
                                    actionKey: Key('tv_channel_move_down_${channel.stableKey}'),
                                    icon: Icons.arrow_forward_rounded,
                                    label: 'Move channel right',
                                    color: Colors.white70,
                                    allowFocusWhenDisabled: true,
                                    onTap: canMoveRight
                                        ? () => controller.movePinnedChannel(channel, 1)
                                        : null,
                                  ),
                                ),
                              ],
                              const SizedBox(width: 6),
                              _buildTvManageAction(
                                actionKey: Key('tv_channel_hide_${channel.stableKey}'),
                                icon: Icons.visibility_off_outlined,
                                label: 'Hide channel',
                                color: AppColors.accentPinkSoft,
                                onTap: () => controller.hideChannel(channel),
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
                    style: TvFocusableStyle(
                      scaleFactor: 1.03,
                      normalBackgroundColor: AppColors.surfaceBg,
                      normalBorderColor: borderColor,
                      focusedBackgroundColor: AppColors.surfaceElevated,
                      focusedBorderColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    ),
                    onTap: channel.channelId.isNotEmpty ? () => onOpenChannel(channel) : null,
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
      onRefresh: () => controller.loadTab(FeedTab.channels, refresh: true),
      child: ReorderableListView.builder(
        key: const Key('phone_channels_list'),
        buildDefaultDragHandles: false,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        itemCount: channels.length,
        onReorder: controller.reorderPhoneChannel,
        itemBuilder: (context, index) {
          final channel = channels[index];
          final swipeGeneration = controller.serverGeneration;
          final borderColor = channel.hasNewVideos
              ? AppColors.brandRed.withValues(alpha: 0.45)
              : (channel.isPinned ? Colors.amber.withValues(alpha: 0.55) : Colors.white12);
          return Padding(
            key: ValueKey('channel_item_${channel.stableKey}'),
            padding: const EdgeInsets.only(bottom: 8),
            child: Dismissible(
              key: ValueKey('channel_dismiss_${swipeGeneration}_${channel.stableKey}'),
              direction: DismissDirection.endToStart,
              background: Container(
                decoration: BoxDecoration(
                  color: AppColors.dangerBg,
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
              confirmDismiss: (_) => controller.confirmSwipeHideChannel(channel),
              onDismissed: (_) =>
                  controller.completeSwipeHideChannel(channel, generation: swipeGeneration),
              child: Material(
                color: AppColors.surfaceBg,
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
    required String label,
    required Color color,
    bool allowFocusWhenDisabled = false,
    required VoidCallback? onTap,
  }) {
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        label: label,
        button: true,
        enabled: onTap != null,
        child: TvFocusable(
          key: actionKey,
          allowFocusWhenDisabled: allowFocusWhenDisabled,
          style: TvFocusableStyle(
            borderRadius: BorderRadius.circular(8),
            normalBackgroundColor: AppColors.surfaceElevated,
            normalBorderColor: Colors.white12,
            focusedBackgroundColor: AppColors.surfaceHover,
            focusedBorderColor: Colors.white,
            padding: const EdgeInsets.all(6),
          ),
          onTap: onTap,
          child: Icon(icon, color: color, size: 18),
        ),
      ),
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
          Tooltip(
            message: 'Reorder channel',
            excludeFromSemantics: true,
            child: Semantics(
              label: 'Reorder channel',
              child: ReorderableDragStartListener(
                key: Key('channel_drag_${channel.stableKey}'),
                index: index,
                child: const Padding(
                  padding: EdgeInsets.fromLTRB(6, 8, 10, 8),
                  child: Icon(Icons.drag_handle_rounded, color: Colors.white38, size: 20),
                ),
              ),
            ),
          ),
        Stack(
          clipBehavior: Clip.none,
          children: [
            ChannelAvatar(imageUrl: channel.avatarUrl, name: channel.name, size: avatarSize),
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
                    border: Border.all(color: AppColors.surfaceBg, width: 2),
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
                      Tooltip(
                        message: 'Unpin channel',
                        excludeFromSemantics: true,
                        child: Semantics(
                          label: 'Unpin channel',
                          button: true,
                          child: InkWell(
                            key: Key('channel_pin_${channel.stableKey}'),
                            borderRadius: BorderRadius.circular(18),
                            onTap: () => controller.togglePinChannel(channel),
                            child: const SizedBox(
                              width: 44,
                              height: 44,
                              child: Icon(Icons.push_pin_rounded, color: Colors.amber, size: 15),
                            ),
                          ),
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
                color: AppColors.accentPinkSoft,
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
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            visualDensity: VisualDensity.compact,
            onPressed: () => controller.hideChannel(channel),
            icon: const Icon(Icons.visibility_off_outlined, color: Colors.white54, size: 18),
          )
        else if (channel.channelId.isNotEmpty && !controller.channelsManageMode) ...[
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right_rounded, color: Colors.white38, size: 20),
        ],
      ],
    );
  }
}
