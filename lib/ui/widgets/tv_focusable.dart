import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme.dart';

/// A reusable D-Pad / keyboard focus wrapper that provides:
/// - Consistent high-contrast focus border & glow for Android TV and keyboard navigation
/// - Automatic scrolling into view via [Scrollable.ensureVisible] when focused
/// - Unified Enter / Select / NumpadEnter / GameButtonA activation (only when primary focus)
/// - Unified touch/mouse [InkWell] tap handling without creating duplicate focus stops
class TvFocusable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final ValueChanged<bool>? onFocusChange;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool canRequestFocus;
  final BorderRadius borderRadius;
  final Color focusBorderColor;
  final Color? focusBackgroundColor;
  final double focusBorderWidth;
  final bool showFocusGlow;
  final bool ensureVisibleOnFocus;
  final EdgeInsetsGeometry? margin;
  final String? tooltip;

  const TvFocusable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onFocusChange,
    this.focusNode,
    this.autofocus = false,
    this.canRequestFocus = true,
    this.borderRadius = const BorderRadius.all(Radius.circular(10)),
    this.focusBorderColor = Colors.white,
    this.focusBackgroundColor,
    this.focusBorderWidth = 2.0,
    this.showFocusGlow = true,
    this.ensureVisibleOnFocus = true,
    this.margin,
    this.tooltip,
  });

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  bool _isFocused = false;

  void _handleFocusChange(bool hasFocus) {
    if (_isFocused != hasFocus) {
      setState(() => _isFocused = hasFocus);
    }
    if (hasFocus && widget.ensureVisibleOnFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Scrollable.ensureVisible(
          context,
          alignment: 0.35,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      });
    }
    widget.onFocusChange?.call(hasFocus);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.select ||
            event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter ||
            event.logicalKey == LogicalKeyboardKey.gameButtonA)) {
      if (widget.onTap != null) {
        widget.onTap!();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    Widget content = AnimatedContainer(
      duration: const Duration(milliseconds: 130),
      margin: widget.margin,
      decoration: BoxDecoration(
        color: _isFocused ? widget.focusBackgroundColor : null,
        borderRadius: widget.borderRadius,
        boxShadow: (_isFocused && widget.showFocusGlow)
            ? [
                BoxShadow(
                  color: TvTheme.primaryAccent.withValues(alpha: 0.45),
                  blurRadius: 10,
                  spreadRadius: 0.5,
                ),
              ]
            : null,
      ),
      foregroundDecoration: _isFocused
          ? BoxDecoration(
              borderRadius: widget.borderRadius,
              border: Border.all(
                color: widget.focusBorderColor,
                width: widget.focusBorderWidth,
              ),
            )
          : null,
      child: Material(
        color: Colors.transparent,
        borderRadius: widget.borderRadius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: false,
          borderRadius: widget.borderRadius,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: widget.child,
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      content = Tooltip(message: widget.tooltip!, child: content);
    }

    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      canRequestFocus: widget.canRequestFocus,
      onFocusChange: _handleFocusChange,
      onKeyEvent: _handleKeyEvent,
      child: content,
    );
  }
}
