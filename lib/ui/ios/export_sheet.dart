import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../document/document.dart';
import '../scan_session.dart';
import '../theme.dart';

/// Shows the export sheet. Returns the options when the user taps Export, else
/// null.
Future<ExportOptions?> showExportSheet(
  BuildContext context, {
  required String documentName,
  required bool canSelectPage,
}) => showCupertinoModalPopup<ExportOptions>(
  context: context,
  builder: (_) =>
      ExportSheet(documentName: documentName, canSelectPage: canSelectPage),
);

/// Format, JPEG quality, pages and name, then Export.
class ExportSheet extends StatefulWidget {
  const ExportSheet({
    super.key,
    required this.documentName,
    required this.canSelectPage,
  });

  final String documentName;

  /// False when no page is selected; the scope is then always all pages.
  final bool canSelectPage;

  @override
  State<ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<ExportSheet> {
  late final TextEditingController _name = TextEditingController(
    text: widget.documentName,
  );
  ExportFormat _format = ExportFormat.pdf;
  double _quality = 90;
  ExportScope _scope = ExportScope.all;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  static String _label(ExportFormat f) => switch (f) {
    ExportFormat.pdf => 'PDF',
    ExportFormat.png => 'PNG',
    ExportFormat.jpeg => 'JPEG',
  };

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    final images = _format != ExportFormat.pdf;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              16,
              12,
              16,
              16 + MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Export',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton(
                      key: const Key('export-cancel'),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text('Format'),
                const SizedBox(height: 6),
                CupertinoSlidingSegmentedControl<ExportFormat>(
                  key: const Key('export-format'),
                  groupValue: _format,
                  children: {
                    for (final f in ExportFormat.values)
                      f: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(_label(f)),
                      ),
                  },
                  onValueChanged: (v) {
                    if (v != null) setState(() => _format = v);
                  },
                ),
                if (_format == ExportFormat.jpeg) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Text('Quality'),
                      Expanded(
                        child: CupertinoSlider(
                          key: const Key('export-quality'),
                          value: _quality,
                          min: 50,
                          max: 100,
                          divisions: 50,
                          onChanged: (v) => setState(() => _quality = v),
                        ),
                      ),
                      SizedBox(
                        width: 32,
                        child: Text(
                          '${_quality.round()}',
                          key: const Key('export-quality-value'),
                        ),
                      ),
                    ],
                  ),
                ],
                if (images) ...[
                  const SizedBox(height: 12),
                  const Text('Pages'),
                  const SizedBox(height: 6),
                  CupertinoSlidingSegmentedControl<ExportScope>(
                    key: const Key('export-scope'),
                    groupValue: widget.canSelectPage ? _scope : ExportScope.all,
                    children: {
                      ExportScope.all: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: Text('All'),
                      ),
                      if (widget.canSelectPage)
                        ExportScope.selected: const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 8),
                          child: Text('Selected page'),
                        ),
                    },
                    onValueChanged: (v) {
                      if (v != null) setState(() => _scope = v);
                    },
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  key: const Key('export-name'),
                  controller: _name,
                  decoration: const InputDecoration(labelText: 'Name'),
                ),
                const SizedBox(height: 6),
                Text(
                  images
                      ? 'One file per page, named "<name> 1", "<name> 2".'
                      : 'One PDF file with all pages.',
                  style: TextStyle(color: colors.muted, fontSize: 12.5),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  key: const Key('export-confirm'),
                  onPressed: () => Navigator.of(context).pop(
                    ExportOptions(
                      format: _format,
                      jpegQuality: _quality.round(),
                      scope: widget.canSelectPage ? _scope : ExportScope.all,
                      baseName: _name.text,
                    ),
                  ),
                  child: const Text('Export'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
