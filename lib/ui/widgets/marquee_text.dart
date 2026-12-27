import 'package:flutter/material.dart';

/// Displays [text] on a single line, smoothly scrolling horizontally (marquee)
/// back and forth whenever it overflows its available width.
class MarqueeText extends StatefulWidget {
  final String text;
  final TextStyle? style;
  final TextAlign textAlign;
  final Duration pauseDuration;
  final double pixelsPerSecond;

  const MarqueeText(
    this.text, {
    super.key,
    this.style,
    this.textAlign = TextAlign.start,
    this.pauseDuration = const Duration(milliseconds: 1400),
    this.pixelsPerSecond = 34.0,
  });

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText>
    with SingleTickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  late final AnimationController _animController;
  double _overflowExtent = 0;
  bool _isAnimating = false;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(vsync: this)
      ..addListener(() {
        if (_scrollController.hasClients && _overflowExtent > 0) {
          _scrollController.jumpTo(_animController.value * _overflowExtent);
        }
      });
  }

  @override
  void didUpdateWidget(covariant MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text || oldWidget.style != widget.style) {
      _stopMarquee();
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
      _overflowExtent = 0;
    }
  }

  void _stopMarquee() {
    _isAnimating = false;
    _animController.stop();
    _animController.value = 0;
  }

  Future<void> _startMarqueeLoop() async {
    if (_isAnimating || _overflowExtent <= 2) return;
    _isAnimating = true;
    final travelMs = ((_overflowExtent / widget.pixelsPerSecond) * 1000)
        .round()
        .clamp(1200, 12000);
    _animController.duration = Duration(milliseconds: travelMs);

    while (mounted && _isAnimating && _overflowExtent > 2) {
      await Future.delayed(widget.pauseDuration);
      if (!mounted || !_isAnimating) break;
      await _animController.animateTo(1.0, curve: Curves.easeInOut);
      if (!mounted || !_isAnimating) break;
      await Future.delayed(widget.pauseDuration);
      if (!mounted || !_isAnimating) break;
      await _animController.animateBack(0.0, curve: Curves.easeInOut);
    }
  }

  @override
  void dispose() {
    _isAnimating = false;
    _animController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final effectiveStyle = widget.style ?? DefaultTextStyle.of(context).style;
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        if (!maxWidth.isFinite || maxWidth <= 0) {
          return Text(
            widget.text,
            style: effectiveStyle,
            textAlign: widget.textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
        }

        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: effectiveStyle),
          maxLines: 1,
          textDirection: Directionality.of(context),
        )..layout();

        final overflow = (painter.width - maxWidth).clamp(0.0, double.infinity);

        if (overflow <= 2.0) {
          if (_isAnimating) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _stopMarquee();
            });
          }
          return SizedBox(
            width: maxWidth,
            child: Text(
              widget.text,
              style: effectiveStyle,
              textAlign: widget.textAlign,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          );
        }

        if ((_overflowExtent - overflow).abs() > 2.0 || !_isAnimating) {
          _overflowExtent = overflow;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _startMarqueeLoop();
          });
        }

        return SingleChildScrollView(
          controller: _scrollController,
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          child: Text(widget.text, style: effectiveStyle, maxLines: 1),
        );
      },
    );
  }
}
