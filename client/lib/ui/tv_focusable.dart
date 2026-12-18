import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class TvFocusable extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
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
      if (!isDown && !isRepeat) return KeyEventResult.ignored;

      if (isDown &&
          (event.logicalKey == LogicalKeyboardKey.select ||
              event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.gameButtonSelect ||
              event.logicalKey == LogicalKeyboardKey.space ||
              event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
        widget.onTap();
        return KeyEventResult.handled;
      }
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
    _focusNode.removeListener(_onFocusChange);
    if (widget.focusNode == null) {
      _focusNode.dispose();
    }
    super.dispose();
  }

  void _onFocusChange() {
    if (!mounted) return;
    final hasFocus = _focusNode.hasFocus;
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
