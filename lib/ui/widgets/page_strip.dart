import 'dart:io';

import 'package:flutter/material.dart';

import '../theme.dart';
import 'dashed_border.dart';

/// Decode width of a thumbnail, in image pixels.
const int thumbnailWidth = 160;

const double _tileWidth = 72;
const double _tileHeight = 93;

/// One page in the [PageStrip].
@immutable
class PageStripItem {
  const PageStripItem(this.file, {this.quarterTurns = 0});

  final File file;
  final int quarterTurns;
}

/// A horizontal, reorderable strip of page thumbnails.
///
/// The busy tile (page in scanning) and the "+" tile are the list footer, so
/// they never take part in the item indexes of [onReorder], [onSelect] and
/// [onRemove].
class PageStrip extends StatelessWidget {
  const PageStrip({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelect,
    required this.onRemove,
    required this.onReorder,
    this.onAdd,
    this.busy = false,
    this.busyFraction,
    this.immediateDrag = true,
  });

  final List<PageStripItem> items;

  /// Index of the selected item, or null.
  final int? selected;
  final ValueChanged<int> onSelect;
  final ValueChanged<int> onRemove;

  /// Called with the final index of the moved item in the new order.
  final void Function(int oldIndex, int newIndex) onReorder;

  /// Starts a scan. The "+" tile is hidden when it is null.
  final VoidCallback? onAdd;

  /// Shows the busy tile for the page in scanning.
  final bool busy;

  /// Progress of the page in scanning in 0..1, or null when unknown.
  final double? busyFraction;

  /// Starts a drag at once (macOS). When false, a long press starts it (iOS).
  final bool immediateDrag;

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    final footer = <Widget>[
      if (busy) _BusyTile(number: items.length + 1, fraction: busyFraction),
      if (onAdd != null && !busy) _AddTile(onTap: onAdd!),
    ];
    return ColoredBox(
      color: colors.sidebar,
      child: SizedBox(
        height: 140,
        child: ReorderableListView.builder(
          scrollDirection: Axis.horizontal,
          buildDefaultDragHandles: false,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          itemCount: items.length,
          footer: footer.isEmpty
              ? null
              : Row(mainAxisSize: MainAxisSize.min, children: footer),
          onReorder: (oldIndex, newIndex) {
            final target = newIndex > oldIndex ? newIndex - 1 : newIndex;
            if (target != oldIndex) onReorder(oldIndex, target);
          },
          proxyDecorator: (child, index, animation) =>
              Material(color: Colors.transparent, child: child),
          itemBuilder: (context, index) {
            final tile = _Thumb(
              item: items[index],
              number: index + 1,
              selected: index == selected,
              onTap: () => onSelect(index),
              onRemove: () => onRemove(index),
            );
            return Padding(
              key: ValueKey(items[index].file.path),
              padding: const EdgeInsets.only(right: 14),
              child: immediateDrag
                  ? ReorderableDragStartListener(index: index, child: tile)
                  : ReorderableDelayedDragStartListener(
                      index: index,
                      child: tile,
                    ),
            );
          },
        ),
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({
    required this.item,
    required this.number,
    required this.selected,
    required this.onTap,
    required this.onRemove,
  });

  final PageStripItem item;
  final int number;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    return SizedBox(
      width: _tileWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Semantics(
                label: 'Page $number',
                selected: selected,
                button: true,
                excludeSemantics: true,
                onTap: onTap,
                child: GestureDetector(
                  key: ValueKey('page-thumb-$number'),
                  onTap: onTap,
                  child: Container(
                    width: _tileWidth,
                    height: _tileHeight,
                    decoration: BoxDecoration(
                      color: colors.paper,
                      borderRadius: BorderRadius.circular(3),
                      boxShadow: const [
                        BoxShadow(color: Color(0x26000000), blurRadius: 4),
                      ],
                    ),
                    foregroundDecoration: selected
                        ? BoxDecoration(
                            border: Border.all(color: accentColor, width: 3),
                            borderRadius: BorderRadius.circular(3),
                          )
                        : null,
                    child: RotatedBox(
                      quarterTurns: item.quarterTurns,
                      child: Image(
                        image: ResizeImage(
                          FileImage(item.file),
                          width: thumbnailWidth,
                        ),
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) =>
                            const Icon(Icons.broken_image_outlined, size: 18),
                      ),
                    ),
                  ),
                ),
              ),
              if (selected)
                Positioned(
                  top: -9,
                  right: -9,
                  child: IconButton(
                    tooltip: 'Remove page $number',
                    onPressed: onRemove,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 26,
                      height: 26,
                    ),
                    iconSize: 12,
                    style: IconButton.styleFrom(
                      backgroundColor: const Color(0xFF636366),
                      foregroundColor: Colors.white,
                      shape: const CircleBorder(),
                    ),
                    icon: const Icon(Icons.close),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text('$number', style: TextStyle(fontSize: 11, color: colors.muted)),
        ],
      ),
    );
  }
}

class _BusyTile extends StatelessWidget {
  const _BusyTile({required this.number, required this.fraction});

  final int number;
  final double? fraction;

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    final value = fraction?.clamp(0.0, 1.0);
    return Semantics(
      label: 'Scanning page $number',
      excludeSemantics: true,
      child: SizedBox(
        width: _tileWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              key: const ValueKey('busy-tile'),
              width: _tileWidth,
              height: _tileHeight,
              decoration: BoxDecoration(
                color: colors.paper,
                borderRadius: BorderRadius.circular(3),
              ),
              child: value == null
                  ? const Center(
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : Align(
                      alignment: Alignment.topCenter,
                      child: FractionallySizedBox(
                        key: const ValueKey('busy-fill'),
                        heightFactor: value,
                        widthFactor: 1,
                        child: ColoredBox(
                          color: accentColor.withValues(alpha: 0.18),
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 4),
            Text(
              '$number',
              style: TextStyle(fontSize: 11, color: colors.muted),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddTile extends StatelessWidget {
  const _AddTile({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    return Align(
      alignment: Alignment.topCenter,
      child: Tooltip(
        message: 'Scan a page',
        child: Semantics(
          label: 'Scan a page',
          button: true,
          excludeSemantics: true,
          onTap: onTap,
          child: GestureDetector(
            onTap: onTap,
            child: SizedBox(
              width: _tileWidth,
              height: _tileHeight,
              child: DashedBorder(
                color: colors.muted,
                child: const Center(
                  child: Icon(Icons.add, color: accentColor, size: 26),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
