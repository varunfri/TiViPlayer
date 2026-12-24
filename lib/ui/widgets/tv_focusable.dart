import 'package:android_tv_text_field/native_textfield_tv.dart';
import 'package:custom_tv_text_field/custom_tv_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import '../../services/app_platform.dart';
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

/// Wraps a [TextField] so pressing D-Pad Select/Enter on Android TV attaches
/// the [EditableTextState] input connection and opens the on-screen keyboard.
class TvTextFieldFocus extends StatelessWidget {
  final Widget child;

  const TvTextFieldFocus({super.key, required this.child});

  static EditableTextState? _findEditable(Element root) {
    EditableTextState? found;
    void visit(Element el) {
      if (found != null) return;
      if (el is StatefulElement && el.state is EditableTextState) {
        found = el.state as EditableTextState;
        return;
      }
      el.visitChildren(visit);
    }

    root.visitChildren(visit);
    return found;
  }

  /// Attaches the nearest descendant [EditableTextState] input connection and
  /// opens the Android TV on-screen keyboard.
  static void requestKeyboardIn(BuildContext context) {
    if (context is Element) {
      final editable = _findEditable(context);
      if (editable != null) {
        editable.requestKeyboard();
        return;
      }
      final ancestor = context.findAncestorStateOfType<EditableTextState>();
      if (ancestor != null) {
        ancestor.requestKeyboard();
        return;
      }
    }
    SystemChannels.textInput.invokeMethod('TextInput.show');
  }

  /// Returns true when the native soft keyboard / IME is currently visible.
  static bool isSoftKeyboardVisible(BuildContext context) {
    try {
      if (KeyboardVisibilityController().isVisible) return true;
    } catch (_) {}
    return MediaQuery.viewInsetsOf(context).bottom > 0;
  }

  /// On Android TV, pressing Enter on a focused [TextField] while the IME is
  /// closed fires [onSubmitted] before [onKeyEvent]. Open the keyboard if it is
  /// closed, and only hide it when the user submits from an open IME.
  static void handleTvSubmit(BuildContext context) {
    if (isSoftKeyboardVisible(context)) {
      SystemChannels.textInput.invokeMethod('TextInput.hide');
    } else {
      requestKeyboardIn(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter ||
                event.logicalKey == LogicalKeyboardKey.gameButtonA)) {
          requestKeyboardIn(context);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    );
  }
}

/// Adaptive text input that uses [CustomTVTextField] (integrated D-Pad
/// on-screen keyboard) on Android TV and standard [TextField] elsewhere.
class TvAdaptiveTextField extends StatefulWidget {
  /// Tracks whether a native Android TV [NativeTextField] PlatformView
  /// currently holds IME focus so global shortcuts do not swallow input.
  static bool isAnyNativeFieldFocused = false;

  final TextEditingController controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool obscureText;
  final TextInputAction? textInputAction;
  final TextInputType? keyboardType;
  final bool isNumeric;
  final int? maxLength;
  final TextAlign textAlign;
  final TextStyle? style;
  final InputDecoration? decoration;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final TapRegionCallback? onTapOutside;
  final double borderRadius;
  final EdgeInsetsGeometry? contentPadding;

  const TvAdaptiveTextField({
    super.key,
    required this.controller,
    this.focusNode,
    this.autofocus = false,
    this.obscureText = false,
    this.textInputAction,
    this.keyboardType,
    this.isNumeric = false,
    this.maxLength,
    this.textAlign = TextAlign.start,
    this.style,
    this.decoration,
    this.onChanged,
    this.onSubmitted,
    this.onTapOutside,
    this.borderRadius = 10,
    this.contentPadding,
  });

  @override
  State<TvAdaptiveTextField> createState() => _TvAdaptiveTextFieldState();
}

class _TvAdaptiveTextFieldState extends State<TvAdaptiveTextField> {
  final GlobalKey<CustomTVTextFieldState> _tvFieldKey =
      GlobalKey<CustomTVTextFieldState>();
  final GlobalKey _nativeFieldKey = GlobalKey();
  late final NativeTextFieldController _nativeController;
  bool _isFocused = false;
  late String _lastText;

  bool get _useNativeAndroidTvField =>
      AppPlatform.isAndroid && AppPlatform.isAndroidTV;

  @override
  void initState() {
    super.initState();
    _lastText = widget.controller.text;
    _nativeController = NativeTextFieldController(text: widget.controller.text);
    _nativeController.addListener(_handleNativeControllerChanged);
    widget.controller.addListener(_handleControllerChanged);
  }

  @override
  void didUpdateWidget(TvAdaptiveTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleControllerChanged);
      _lastText = widget.controller.text;
      _nativeController.text = widget.controller.text;
      widget.controller.addListener(_handleControllerChanged);
    }
  }

  @override
  void dispose() {
    if (_isFocused) {
      TvAdaptiveTextField.isAnyNativeFieldFocused = false;
    }
    _nativeController.removeListener(_handleNativeControllerChanged);
    _nativeController.dispose();
    widget.controller.removeListener(_handleControllerChanged);
    super.dispose();
  }

  void _handleNativeControllerChanged() {
    if (!_useNativeAndroidTvField) return;
    final current = _nativeController.text;
    if (widget.controller.text != current) {
      widget.controller.text = current;
    }
    if (current != _lastText) {
      _lastText = current;
      widget.onChanged?.call(current);
    }
  }

  void _handleControllerChanged() {
    if (!AppPlatform.isAndroidTV) return;
    final current = widget.controller.text;
    if (_useNativeAndroidTvField && _nativeController.text != current) {
      _nativeController.text = current;
    }
    if (current != _lastText) {
      _lastText = current;
      widget.onChanged?.call(current);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!AppPlatform.isAndroidTV) {
      return TextField(
        controller: widget.controller,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        obscureText: widget.obscureText,
        textInputAction: widget.textInputAction,
        keyboardType: widget.keyboardType,
        maxLength: widget.maxLength,
        textAlign: widget.textAlign,
        style: widget.style,
        decoration: widget.decoration,
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
        onTapOutside: widget.onTapOutside,
      );
    }

    final dec = widget.decoration;
    final hint = dec?.hintText ?? dec?.labelText ?? '';

    if (_useNativeAndroidTvField) {
      final fillColor =
          dec?.fillColor ?? TvTheme.surfaceElevated.withValues(alpha: 0.85);
      return TvFocusable(
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        borderRadius: BorderRadius.circular(widget.borderRadius),
        focusBackgroundColor: TvTheme.surfaceFocus,
        onFocusChange: (hasFocus) {
          if (_isFocused != hasFocus) {
            setState(() => _isFocused = hasFocus);
          }
          if (!hasFocus) {
            TvAdaptiveTextField.isAnyNativeFieldFocused = false;
            try {
              (_nativeFieldKey.currentState as dynamic)?.clearFocus();
            } catch (_) {}
          }
        },
        onTap: () {
          TvAdaptiveTextField.isAnyNativeFieldFocused = true;
          try {
            (_nativeFieldKey.currentState as dynamic)?.requestFocus();
          } catch (_) {}
        },
        child: ExcludeFocus(
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: fillColor,
              borderRadius: BorderRadius.circular(widget.borderRadius),
              border: Border.all(
                color: _isFocused ? Colors.white : TvTheme.borderSubtle,
                width: _isFocused ? 2 : 1,
              ),
            ),
            child: Row(
              children: [
                if (dec?.prefixIcon != null) ...[
                  dec!.prefixIcon!,
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: NativeTextField(
                    key: _nativeFieldKey,
                    controller: _nativeController,
                    hint: hint,
                    obscureText: widget.obscureText,
                    backgroundColor: fillColor,
                    textColor: widget.style?.color ?? Colors.white,
                    height: 38,
                    onFocusChanged: (hasNativeFocus) {
                      TvAdaptiveTextField.isAnyNativeFieldFocused =
                          hasNativeFocus;
                    },
                    onSubmitted: widget.onSubmitted,
                  ),
                ),
                if (dec?.suffixIcon != null) dec!.suffixIcon!,
              ],
            ),
          ),
        ),
      );
    }

    return TvFocusable(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      borderRadius: BorderRadius.circular(widget.borderRadius),
      onFocusChange: (hasFocus) {
        if (_isFocused != hasFocus) {
          setState(() => _isFocused = hasFocus);
        }
      },
      onTap: () => _tvFieldKey.currentState?.openKeyboard(),
      child: ExcludeFocus(
        child: CustomTVTextField(
          key: _tvFieldKey,
          controller: widget.controller,
          isFocused: _isFocused,
          hint: hint,
          textStyle:
              widget.style ??
              const TextStyle(color: Colors.white, fontSize: 13),
          hintStyle:
              dec?.hintStyle ??
              const TextStyle(color: TvTheme.textMuted, fontSize: 12.5),
          prefixIcon: dec?.prefixIcon,
          suffixIcon: dec?.suffixIcon,
          filled: dec?.filled ?? true,
          fillColor:
              dec?.fillColor ?? TvTheme.surfaceElevated.withValues(alpha: 0.85),
          borderRadius: widget.borderRadius,
          borderColor: TvTheme.borderSubtle,
          focusedBorderColor: TvTheme.primaryAccent,
          contentPadding:
              widget.contentPadding as EdgeInsets? ??
              const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          keyboardType: widget.isNumeric
              ? KeyboardType.numeric
              : KeyboardType.alphabetic,
          textAlign: widget.textAlign,
          onFieldSubmitted: widget.onSubmitted,
        ),
      ),
    );
  }
}
