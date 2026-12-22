import 'dart:io';

import 'package:flutter/material.dart';

import '../theme.dart';
import 'dashed_border.dart';
import 'page_strip.dart' show thumbnailWidth;

/// Platen aspect ratio (A4-like glass) used for the preview outline.
const double _platenAspect = 8.5 / 11.7;

/// Drops the cached images of a deleted page file.
void evictPageImage(File file) {
  FileImage(file).evict();
  ResizeImage(FileImage(file), width: thumbnailWidth).evict();
}

/// Shows one page, rotated by [quarterTurns] clockwise quarter turns.
///
/// With [actualSize] false the page fits the area and is decoded at the
/// display size. With [actualSize] true one image pixel is one logical pixel
/// in a scroll view. [previewDpi] marks the file as a preview scan: the page
/// gets a dashed platen outline and the caption "Preview, N dpi".
class PageViewer extends StatelessWidget {
  const PageViewer({
    super.key,
    required this.file,
    this.quarterTurns = 0,
    this.actualSize = false,
    this.previewDpi,
  });

  final File file;
  final int quarterTurns;
  final bool actualSize;
  final int? previewDpi;

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    final dpi = previewDpi;
    if (actualSize) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SingleChildScrollView(
          child: RotatedBox(
            quarterTurns: quarterTurns,
            child: Image.file(file, errorBuilder: _error),
          ),
        ),
      );
    }
    final fit = LayoutBuilder(
      builder: (context, constraints) {
        final ratio = MediaQuery.devicePixelRatioOf(context);
        final longest = constraints.biggest.longestSide;
        // The long edge of the page is at most the long edge of the area for
        // every rotation, so one cache width serves all of them.
        final ImageProvider provider = longest.isFinite
            ? ResizeImage(
                FileImage(file),
                width: (longest * ratio).ceil(),
                allowUpscaling: false,
              )
            : FileImage(file);
        return RotatedBox(
          quarterTurns: quarterTurns,
          child: Image(
            image: provider,
            fit: BoxFit.contain,
            errorBuilder: _error,
          ),
        );
      },
    );
    if (dpi == null) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.paper,
          boxShadow: const [
            BoxShadow(
              color: Color(0x29000000),
              blurRadius: 24,
              offset: Offset(0, 6),
            ),
          ],
        ),
        child: fit,
      );
    }
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: AspectRatio(
            aspectRatio: _platenAspect,
            child: DashedBorder(
              color: colors.muted,
              child: Padding(padding: const EdgeInsets.all(2), child: fit),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Preview, $dpi dpi',
          style: TextStyle(color: colors.muted, fontSize: 12),
        ),
      ],
    );
  }

  Widget _error(BuildContext context, Object error, StackTrace? stack) =>
      const Center(child: Icon(Icons.broken_image_outlined));
}
