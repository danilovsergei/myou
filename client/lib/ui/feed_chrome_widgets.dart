import 'package:flutter/material.dart';

import '../services/app_update_service.dart';
import 'app_theme.dart';
import 'tv_focusable.dart';

enum FeedTab { home, channels, subscriptions, history, playlists }

class FeedTabMeta {
  final FeedTab tab;
  final Key key;
  final String label;
  final IconData icon;
  final IconData activeIcon;
  final String errorTitle;
  final String emptyMessage;

  const FeedTabMeta({
    required this.tab,
    required this.key,
    required this.label,
    required this.icon,
    required this.activeIcon,
    required this.errorTitle,
    required this.emptyMessage,
  });
}

const List<FeedTabMeta> kFeedTabs = [
  FeedTabMeta(
    tab: FeedTab.home,
    key: Key('feed_tab_home'),
    label: 'Home',
    icon: Icons.home_outlined,
    activeIcon: Icons.home_rounded,
    errorTitle: 'Unable to load recommendations',
    emptyMessage: 'No recommended videos found.',
  ),
  FeedTabMeta(
    tab: FeedTab.channels,
    key: Key('feed_tab_channels'),
    label: 'Channels',
    icon: Icons.people_outline_rounded,
    activeIcon: Icons.people_rounded,
    errorTitle: 'Unable to load channels',
    emptyMessage: 'No watched channels yet.',
  ),
  FeedTabMeta(
    tab: FeedTab.subscriptions,
    key: Key('feed_tab_subscriptions'),
    label: 'Subscriptions',
    icon: Icons.subscriptions_outlined,
    activeIcon: Icons.subscriptions_rounded,
    errorTitle: 'Unable to load subscriptions',
    emptyMessage: 'No subscription videos found.',
  ),
  FeedTabMeta(
    tab: FeedTab.history,
    key: Key('feed_tab_history'),
    label: 'History',
    icon: Icons.history_outlined,
    activeIcon: Icons.history_rounded,
    errorTitle: 'Unable to load history',
    emptyMessage: 'No watch history found.',
  ),
  FeedTabMeta(
    tab: FeedTab.playlists,
    key: Key('feed_tab_playlists'),
    label: 'Playlists',
    icon: Icons.playlist_play_outlined,
    activeIcon: Icons.playlist_play_rounded,
    errorTitle: 'Unable to load playlists',
    emptyMessage: 'No playlists found.',
  ),
];

class FeedPhoneBottomBar extends StatelessWidget {
  final FeedTab activeTab;
  final ValueChanged<FeedTab> onSelectTab;

  const FeedPhoneBottomBar({super.key, required this.activeTab, required this.onSelectTab});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('phone_bottom_nav'),
      decoration: const BoxDecoration(
        color: AppColors.scaffoldBg,
        border: Border(top: BorderSide(color: Colors.white12)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 52,
          child: Row(
            children: kFeedTabs.map((meta) {
              final selected = activeTab == meta.tab;
              return Expanded(
                child: Semantics(
                  button: true,
                  selected: selected,
                  label: meta.label,
                  child: Tooltip(
                    message: meta.label,
                    excludeFromSemantics: true,
                    child: InkWell(
                      key: meta.key,
                      onTap: () => onSelectTab(meta.tab),
                      child: Center(
                        child: Icon(
                          selected ? meta.activeIcon : meta.icon,
                          color: selected ? AppColors.brandRed : Colors.white60,
                          size: 26,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }
}

class FeedTvNavRail extends StatelessWidget {
  final FeedTab activeTab;
  final ValueChanged<FeedTab> onSelectTab;

  const FeedTvNavRail({super.key, required this.activeTab, required this.onSelectTab});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('tv_nav_rail'),
      width: 72,
      decoration: const BoxDecoration(
        color: AppColors.scaffoldBg,
        border: Border(right: BorderSide(color: Colors.white12)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
      child: Column(
        children: kFeedTabs.map((meta) {
          final selected = activeTab == meta.tab;
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Semantics(
              button: true,
              selected: selected,
              label: meta.label,
              child: Tooltip(
                message: meta.label,
                excludeFromSemantics: true,
                child: TvFocusable(
                  key: meta.key,
                  style: TvFocusableStyle(
                    normalBackgroundColor: selected
                        ? AppColors.brandRed.withValues(alpha: 0.14)
                        : Colors.transparent,
                    normalBorderColor: selected ? AppColors.brandRed : Colors.transparent,
                    focusedBackgroundColor: AppColors.surfaceHover,
                    focusedBorderColor: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    padding: const EdgeInsets.all(12),
                  ),
                  onTap: () => onSelectTab(meta.tab),
                  child: Center(
                    child: Icon(
                      selected ? meta.activeIcon : meta.icon,
                      color: selected ? AppColors.brandRed : Colors.white70,
                      size: 26,
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

class FeedActionIconButton extends StatelessWidget {
  final bool isTv;
  final Key? buttonKey;
  final String tooltip;
  final VoidCallback? onPressed;
  final Widget icon;

  const FeedActionIconButton({
    super.key,
    required this.isTv,
    this.buttonKey,
    required this.tooltip,
    required this.onPressed,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    if (isTv) {
      return Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: Semantics(
          button: true,
          enabled: onPressed != null,
          label: tooltip,
          child: TvFocusable(
            key: buttonKey,
            allowFocusWhenDisabled: true,
            style: const TvFocusableStyle(
              borderRadius: BorderRadius.all(Radius.circular(20)),
              focusedBackgroundColor: AppColors.surfaceHover,
              focusedBorderColor: Colors.white,
              margin: EdgeInsets.symmetric(horizontal: 2),
              padding: EdgeInsets.all(8),
            ),
            onTap: onPressed,
            child: Opacity(opacity: onPressed == null ? 0.4 : 1.0, child: icon),
          ),
        ),
      );
    }

    return IconButton(
      key: buttonKey,
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      visualDensity: VisualDensity.compact,
      icon: icon,
    );
  }
}

class FeedUpdateBanner extends StatelessWidget {
  final bool isTv;
  final AppUpdateInfo updateInfo;
  final VoidCallback onTap;

  const FeedUpdateBanner({
    super.key,
    required this.isTv,
    required this.updateInfo,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final content = Row(
      children: [
        const Icon(Icons.new_releases_rounded, color: AppColors.accentSky, size: 22),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Update available — Tap to open update page',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
              ),
              Text(
                'Current: ${updateInfo.currentDetails.displayString}  →  New: ${updateInfo.latestVersionDisplay}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppColors.bannerText, fontSize: 11),
              ),
            ],
          ),
        ),
        const Icon(Icons.arrow_forward_ios, color: AppColors.accentSky, size: 14),
      ],
    );

    if (isTv) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 10, 24, 4),
        child: TvFocusable(
          key: const Key('feed_update_banner'),
          style: const TvFocusableStyle(
            normalBackgroundColor: AppColors.bannerBg,
            normalBorderColor: AppColors.tvFocusBlue,
            focusedBackgroundColor: AppColors.bannerBgFocused,
            focusedBorderColor: Colors.white,
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          ),
          onTap: onTap,
          child: content,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Material(
        color: AppColors.bannerBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: AppColors.tvFocusBlue),
        ),
        child: InkWell(
          key: const Key('feed_update_banner'),
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: content,
          ),
        ),
      ),
    );
  }
}

class FeedTvManageToggle extends StatelessWidget {
  final Key toggleKey;
  final bool manageMode;
  final VoidCallback onToggle;

  const FeedTvManageToggle({
    super.key,
    required this.toggleKey,
    required this.manageMode,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TvFocusable(
            key: toggleKey,
            style: TvFocusableStyle(
              borderRadius: BorderRadius.circular(20),
              normalBackgroundColor: manageMode
                  ? AppColors.brandRed.withValues(alpha: 0.14)
                  : AppColors.surfaceBg,
              normalBorderColor: manageMode ? AppColors.brandRed : Colors.white24,
              focusedBackgroundColor: AppColors.surfaceHover,
              focusedBorderColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            ),
            onTap: onToggle,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  manageMode ? Icons.check_rounded : Icons.tune_rounded,
                  color: Colors.white,
                  size: 16,
                ),
                const SizedBox(width: 6),
                Text(
                  manageMode ? 'Done' : 'Manage',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
