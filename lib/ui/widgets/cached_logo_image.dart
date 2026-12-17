import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../services/app_platform.dart';
import '../../services/logo_cache_service.dart';

/// Displays a remote channel/playlist logo using [LogoCacheService] so logos
/// are fetched once and reused from memory/disk across rebuilds and restarts.
class CachedLogoImage extends StatefulWidget {
  final String url;
  final BoxFit fit;
  final double? width;
  final double? height;
  final Widget fallback;

  const CachedLogoImage({
    super.key,
    required this.url,
    required this.fallback,
    this.fit = BoxFit.contain,
    this.width,
    this.height,
  });

  @override
  State<CachedLogoImage> createState() => _CachedLogoImageState();
}

class _CachedLogoImageState extends State<CachedLogoImage> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _loadLogo();
  }

  @override
  void didUpdateWidget(covariant CachedLogoImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _bytes = null;
      _loadLogo();
    }
  }

  void _loadLogo() {
    if (AppPlatform.isWeb || widget.url.trim().isEmpty) return;

    final mem = LogoCacheService.getCachedMemoryBytes(widget.url);
    if (mem != null) {
      _bytes = mem;
      return;
    }

    final targetUrl = widget.url;
    LogoCacheService.getLogoBytes(targetUrl).then((bytes) {
      if (mounted && widget.url == targetUrl && bytes != null) {
        setState(() => _bytes = bytes);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.url.trim().isEmpty) {
      return widget.fallback;
    }

    if (AppPlatform.isWeb) {
      return Image.network(
        widget.url,
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
        errorBuilder: (_, _, _) => widget.fallback,
      );
    }

    final bytes = _bytes ?? LogoCacheService.getCachedMemoryBytes(widget.url);
    if (bytes == null) {
      return widget.fallback;
    }

    return Image.memory(
      bytes,
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => widget.fallback,
    );
  }
}
