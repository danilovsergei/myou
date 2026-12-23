import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
    return onLongPress != oldWidget.onLongPress ||
        longPressDuration != oldWidget.longPressDuration;
  }
}

class TvFocusable extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Duration? longPressDuration;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final bool autoFocus;
  final FocusNode? focusNode;
  final Color? normalBackgroundColor;
  final Color? normalBorderColor;
  final Color? focusedBackgroundColor;
  final Color? focusedBorderColor;
  final double? focusedBorderWidth;
  final double? scaleFactor;

  const TvFocusable({
    super.key,
    required this.child,
    required this.onTap,
    this.onLongPress,
    this.longPressDuration,
    this.onLeft,
    this.onRight,
    this.onUp,
    this.onDown,
    this.borderRadius,
    this.padding,
    this.margin,
    this.autoFocus = false,
    this.focusNode,
    this.normalBackgroundColor,
    this.normalBorderColor,
    this.focusedBackgroundColor,
    this.focusedBorderColor,
    this.focusedBorderWidth,
    this.scaleFactor,
  });

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  late FocusNode _focusNode;
  bool _isFocused = false;
  Timer? _longPressTimer;
  bool _selectDown = false;
  bool _longPressFired = false;

  void _cancelLongPressTimer() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
    _selectDown = false;
    _longPressFired = false;
  }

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
          if (isDown) {
            widget.onTap();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        }

        final effectiveDuration = widget.longPressDuration ??
            scope?.longPressDuration ??
            kTvLongPressDuration;

        if (isDown) {
          _cancelLongPressTimer();
          _selectDown = true;
          _longPressTimer = Timer(effectiveDuration, () {
            if (!mounted || !_selectDown) return;
            _longPressFired = true;
            _selectDown = false;
            _longPressTimer = null;
            effectiveLongPress();
          });
          return KeyEventResult.handled;
        }
        if (isRepeat) {
          return (_selectDown || _longPressFired)
              ? KeyEventResult.handled
              : KeyEventResult.ignored;
        }
        if (isUp) {
          final shouldTap = _selectDown && !_longPressFired;
          _cancelLongPressTimer();
          if (shouldTap) {
            widget.onTap();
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

  @override
  void didUpdateWidget(TvFocusable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focusNode != oldWidget.focusNode) {
      _cancelLongPressTimer();
      _focusNode.removeListener(_onFocusChange);
      if (oldWidget.focusNode == null) {
        _focusNode.dispose();
      }
      _focusNode = widget.focusNode ?? FocusNode();
      _configureFocusNode(_focusNode);
    }
  }

  @override
  void dispose() {
    _cancelLongPressTimer();
    _focusNode.removeListener(_onFocusChange);
    if (widget.focusNode == null) {
      _focusNode.dispose();
    }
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
    final radius = widget.borderRadius ?? BorderRadius.circular(10);
    final accent = widget.focusedBorderColor ?? const Color(0xFF0D7FF2);

    return Focus(
      focusNode: _focusNode,
      autofocus: widget.autoFocus,
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          margin: widget.margin,
          padding: widget.padding,
          transform: _isFocused && widget.scaleFactor != null
              ? Matrix4.diagonal3Values(widget.scaleFactor!, widget.scaleFactor!, 1.0)
              : null,
          transformAlignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: radius,
            color: _isFocused
                ? (widget.focusedBackgroundColor ?? accent.withValues(alpha: 0.22))
                : (widget.normalBackgroundColor ?? Colors.transparent),
            border: Border.all(
              color: _isFocused ? accent : (widget.normalBorderColor ?? Colors.transparent),
              width: _isFocused ? (widget.focusedBorderWidth ?? 2.5) : 1.0,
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
    );
  }
}
