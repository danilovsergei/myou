import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'app_theme.dart';

/// Scales a TV grid card's aspect ratio to accommodate enlarged system font sizes.
double tvScaledAspectRatio(BuildContext context, double baseRatio) {
  final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0);
  return baseRatio / (0.65 + 0.35 * textScale);
}

/// Default hold duration for TV remote long-press OK actions.
const Duration kTvLongPressDuration = Duration(milliseconds: 450);

/// Returns true for TV remote select/confirm keys.
bool isTvSelectKey(LogicalKeyboardKey key) {
  return key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.gameButtonSelect ||
      key == LogicalKeyboardKey.space ||
      key == LogicalKeyboardKey.numpadEnter;
}

/// Provides a default long-press OK/Select handler to descendant [TvFocusable] widgets.
class TvLongPressActionScope extends InheritedWidget {
  final VoidCallback? onLongPress;
  final Duration longPressDuration;

  const TvLongPressActionScope({
    super.key,
    required this.onLongPress,
    this.longPressDuration = kTvLongPressDuration,
    required super.child,
  });

  static TvLongPressActionScope? maybeOf(BuildContext context) {
    return context.getInheritedWidgetOfExactType<TvLongPressActionScope>();
  }

  @override
  bool updateShouldNotify(covariant TvLongPressActionScope oldWidget) {
    return onLongPress != oldWidget.onLongPress || longPressDuration != oldWidget.longPressDuration;
  }
}

/// Visual styling options for [TvFocusable].
class TvFocusableStyle {
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final Color? normalBackgroundColor;
  final Color? normalBorderColor;
  final Color? focusedBackgroundColor;
  final Color? focusedBorderColor;
  final double? focusedBorderWidth;
  final double? scaleFactor;

  const TvFocusableStyle({
    this.borderRadius,
    this.padding,
    this.margin,
    this.normalBackgroundColor,
    this.normalBorderColor,
    this.focusedBackgroundColor,
    this.focusedBorderColor,
    this.focusedBorderWidth,
    this.scaleFactor,
  });
}

class TvFocusable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final bool autoFocus;
  final bool allowFocusWhenDisabled;
  final FocusNode? focusNode;
  final TvFocusableStyle style;

  const TvFocusable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onLeft,
    this.onRight,
    this.onUp,
    this.onDown,
    this.autoFocus = false,
    this.allowFocusWhenDisabled = false,
    this.focusNode,
    this.style = const TvFocusableStyle(),
  });

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class TvLongPressTimer {
  Timer? _timer;
  bool _selectDown = false;
  bool _fired = false;

  bool get isActive => _selectDown || _fired;
  bool get shouldTapOnRelease => _selectDown && !_fired;

  void start(Duration duration, bool Function() isValid, VoidCallback onLongPress) {
    cancel();
    _selectDown = true;
    _timer = Timer(duration, () {
      if (!isValid() || !_selectDown) return;
      _fired = true;
      _selectDown = false;
      _timer = null;
      onLongPress();
    });
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _selectDown = false;
    _fired = false;
  }
}

class _TvFocusableState extends State<TvFocusable> {
  late FocusNode _focusNode;
  bool _isFocused = false;
  final TvLongPressTimer _longPress = TvLongPressTimer();

  void _cancelLongPressTimer() => _longPress.cancel();

  @override
  void initState() {
    super.initState();
    _focusNode = widget.focusNode ?? FocusNode();
    _configureFocusNode(_focusNode);
  }

  void _configureFocusNode(FocusNode node) {
    _isFocused = node.hasFocus;
    node.addListener(_onFocusChange);
    node.onKeyEvent = (_, event) {
      final isDown = event is KeyDownEvent;
      final isRepeat = event is KeyRepeatEvent;
      final isUp = event is KeyUpEvent;

      if (isTvSelectKey(event.logicalKey)) {
        final scope = mounted ? TvLongPressActionScope.maybeOf(context) : null;
        final effectiveLongPress = widget.onLongPress ?? scope?.onLongPress;
        if (effectiveLongPress == null) {
          if (isDown && widget.onTap != null) {
            widget.onTap!();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        }

        final effectiveDuration = scope?.longPressDuration ?? kTvLongPressDuration;

        if (isDown) {
          _longPress.start(effectiveDuration, () => mounted, effectiveLongPress);
          return KeyEventResult.handled;
        }
        if (isRepeat) {
          return _longPress.isActive ? KeyEventResult.handled : KeyEventResult.ignored;
        }
        if (isUp) {
          final shouldTap = _longPress.shouldTapOnRelease;
          _longPress.cancel();
          if (shouldTap) {
            widget.onTap?.call();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      }

      if (!isDown && !isRepeat) return KeyEventResult.ignored;

      if (event.logicalKey == LogicalKeyboardKey.arrowLeft && widget.onLeft != null) {
        widget.onLeft!();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight && widget.onRight != null) {
        widget.onRight!();
        return KeyEventResult.handled;
      }
      if (isDown && event.logicalKey == LogicalKeyboardKey.arrowUp && widget.onUp != null) {
        widget.onUp!();
        return KeyEventResult.handled;
      }
      if (isDown && event.logicalKey == LogicalKeyboardKey.arrowDown && widget.onDown != null) {
        widget.onDown!();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };
  }

  void _releaseFocusNode(FocusNode node, {required bool owned}) {
    node.removeListener(_onFocusChange);
    node.onKeyEvent = null;
    if (owned) {
      node.dispose();
    }
  }

  @override
  void didUpdateWidget(TvFocusable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focusNode != oldWidget.focusNode) {
      _cancelLongPressTimer();
      _releaseFocusNode(_focusNode, owned: oldWidget.focusNode == null);
      _focusNode = widget.focusNode ?? FocusNode();
      _configureFocusNode(_focusNode);
    }
  }

  @override
  void dispose() {
    _cancelLongPressTimer();
    _releaseFocusNode(_focusNode, owned: widget.focusNode == null);
    super.dispose();
  }

  void _onFocusChange() {
    if (!mounted) return;
    final hasFocus = _focusNode.hasFocus;
    if (!hasFocus) {
      _cancelLongPressTimer();
    }
    setState(() => _isFocused = hasFocus);
    if (hasFocus) {
      Scrollable.ensureVisible(
        context,
        alignment: 0.5,
        duration: const Duration(milliseconds: 140),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.style;
    final radius = s.borderRadius ?? BorderRadius.circular(10);
    final accent = s.focusedBorderColor ?? AppColors.tvFocusBlue;

    final isEnabled = widget.onTap != null || widget.onLongPress != null;
    return Semantics(
      button: true,
      enabled: isEnabled,
      child: Focus(
        focusNode: _focusNode,
        autofocus: widget.autoFocus,
        canRequestFocus: isEnabled || widget.allowFocusWhenDisabled,
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            margin: s.margin,
            padding: s.padding,
            transform: _isFocused && s.scaleFactor != null
                ? Matrix4.diagonal3Values(s.scaleFactor!, s.scaleFactor!, 1.0)
                : null,
            transformAlignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: radius,
              color: _isFocused
                  ? (s.focusedBackgroundColor ?? accent.withValues(alpha: 0.22))
                  : (s.normalBackgroundColor ?? Colors.transparent),
              border: Border.all(
                color: _isFocused ? accent : (s.normalBorderColor ?? Colors.transparent),
                width: _isFocused ? (s.focusedBorderWidth ?? 2.5) : 1.0,
              ),
              boxShadow: _isFocused
                  ? [
                      BoxShadow(
                        color: accent.withValues(alpha: 0.45),
                        blurRadius: 14,
                        spreadRadius: 2,
                      ),
                    ]
                  : null,
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
