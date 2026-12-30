import 'dart:async';
import 'package:flutter/material.dart';
import 'package:toastification/toastification.dart';
import '../../services/app_platform.dart';
import '../theme.dart';

enum TvToastType { info, success, warning, error }

class TvToast {
  static OverlayEntry? _currentEntry;
  static Timer? _dismissTimer;

  static void show(
    BuildContext context,
    String message, {
    TvToastType type = TvToastType.info,
    IconData? icon,
    Duration duration = const Duration(milliseconds: 3000),
  }) {
    _dismissTimer?.cancel();
    _currentEntry?.remove();
    _currentEntry = null;

    Color accentColor;
    IconData defaultIcon;

    switch (type) {
      case TvToastType.success:
        accentColor = const Color(0xFF10B981);
        defaultIcon = Icons.check_circle_rounded;
        break;
      case TvToastType.warning:
        accentColor = const Color(0xFFF59E0B);
        defaultIcon = Icons.warning_amber_rounded;
        break;
      case TvToastType.error:
        accentColor = const Color(0xFFEF4444);
        defaultIcon = Icons.error_outline_rounded;
        break;
      case TvToastType.info:
        accentColor = TvTheme.primaryAccent;
        defaultIcon = Icons.info_outline_rounded;
        break;
    }

    final isMobileOrTv =
        MediaQuery.sizeOf(context).width < 700 || AppPlatform.isAndroidTV;
    try {
      final ToastificationType toastType;
      switch (type) {
        case TvToastType.success:
          toastType = ToastificationType.success;
          break;
        case TvToastType.warning:
          toastType = ToastificationType.warning;
          break;
        case TvToastType.error:
          toastType = ToastificationType.error;
          break;
        case TvToastType.info:
          toastType = ToastificationType.info;
          break;
      }
      toastification.dismissAll(delayForAnimation: false);
      toastification.show(
        context: context,
        type: toastType,
        style: ToastificationStyle.simple,
        alignment: isMobileOrTv ? Alignment.bottomCenter : Alignment.topRight,
        autoCloseDuration: duration,
        backgroundColor: const Color(0xD9161922),
        foregroundColor: Colors.white,
        primaryColor: accentColor,
        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        borderRadius: BorderRadius.circular(24),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        showProgressBar: false,
        showIcon: type != TvToastType.info,
        closeButton: const ToastCloseButton(showType: CloseButtonShowType.none),
        dragToClose: true,
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
        title: Text(
          message,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: Colors.white,
          ),
        ),
      );
      return;
    } catch (_) {}

    final overlay = Overlay.of(context, rootOverlay: true);

    final entry = OverlayEntry(
      builder: (context) => _TvToastWidget(
        message: message,
        accentColor: accentColor,
        icon: icon ?? defaultIcon,
        onDismiss: () {
          _dismissTimer?.cancel();
          _currentEntry?.remove();
          _currentEntry = null;
        },
      ),
    );

    _currentEntry = entry;
    overlay.insert(entry);

    _dismissTimer = Timer(duration, () {
      _currentEntry?.remove();
      _currentEntry = null;
    });
  }

  static void info(BuildContext context, String message, {IconData? icon}) {
    show(context, message, type: TvToastType.info, icon: icon);
  }

  static void success(BuildContext context, String message, {IconData? icon}) {
    show(context, message, type: TvToastType.success, icon: icon);
  }

  static void warning(BuildContext context, String message, {IconData? icon}) {
    show(context, message, type: TvToastType.warning, icon: icon);
  }

  static void error(BuildContext context, String message, {IconData? icon}) {
    show(context, message, type: TvToastType.error, icon: icon);
  }
}

class _TvToastWidget extends StatefulWidget {
  final String message;
  final Color accentColor;
  final IconData icon;
  final VoidCallback onDismiss;

  const _TvToastWidget({
    required this.message,
    required this.accentColor,
    required this.icon,
    required this.onDismiss,
  });

  @override
  State<_TvToastWidget> createState() => _TvToastWidgetState();
}

class _TvToastWidgetState extends State<_TvToastWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _fadeAnimation;
  late final Animation<Offset> _slideAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
    );

    _fadeAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOut,
    );
    _slideAnimation = Tween<Offset>(
      begin: const Offset(0.2, -0.2),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));

    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _dismissWithAnimation() async {
    await _controller.reverse();
    widget.onDismiss();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 24,
      right: 24,
      child: Material(
        color: Colors.transparent,
        child: FadeTransition(
          opacity: _fadeAnimation,
          child: SlideTransition(
            position: _slideAnimation,
            child: InkWell(
              onTap: _dismissWithAnimation,
              borderRadius: BorderRadius.circular(10),
              child: Container(
                constraints: const BoxConstraints(maxWidth: 360),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xD9161922),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.14),
                    width: 1,
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x40000000),
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(widget.icon, color: widget.accentColor, size: 15),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        widget.message,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          height: 1.2,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
