import 'package:flutter/material.dart';

import '../../document/image_export.dart';
import '../scan_session.dart';
import '../theme.dart';

/// Asks how to save the document. Returns the chosen options, or null when
/// the user cancels.
Future<ExportOptions?> showSaveAsDialog(
  BuildContext context, {
  required String name,
  required int pageCount,
  required bool hasSelection,
}) => showDialog<ExportOptions>(
  context: context,
  builder: (context) => SaveAsDialog(
    name: name,
    pageCount: pageCount,
    hasSelection: hasSelection,
  ),
);

/// The Save As panel: name, format, JPEG quality and pages.
class SaveAsDialog extends StatefulWidget {
  const SaveAsDialog({
    super.key,
    required this.name,
    required this.pageCount,
    required this.hasSelection,
  });

  final String name;
  final int pageCount;

  /// True when a page is selected, so "Selected page" is a valid choice.
  final bool hasSelection;

  @override
  State<SaveAsDialog> createState() => _SaveAsDialogState();
}

class _SaveAsDialogState extends State<SaveAsDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.name,
  );
  ExportFormat _format = ExportFormat.pdf;
  double _quality = 90;
  ExportScope _scope = ExportScope.all;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  String get _hint {
    if (_format == ExportFormat.pdf) {
      return 'PDF: one file with all pages.';
    }
    final ext = _format.extension;
    final base = sanitizeBaseName(_name.text) ?? 'Scan';
    final single = _scope == ExportScope.selected || widget.pageCount == 1;
    return single
        ? 'One file: "$base.$ext".'
        : 'One file per page, named "$base 1.$ext", "$base 2.$ext" and so on.';
  }

  void _save() {
    Navigator.of(context).pop(
      ExportOptions(
        format: _format,
        jpegQuality: _quality.round(),
        scope: _format == ExportFormat.pdf ? ExportScope.all : _scope,
        baseName: _name.text,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    final image = _format != ExportFormat.pdf;
    final allLabel = image && widget.pageCount > 1
        ? 'All (${widget.pageCount} files)'
        : 'All';
    Widget row(String label, Widget child) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(
              label,
              textAlign: TextAlign.end,
              style: TextStyle(color: colors.muted, fontSize: 13),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: child),
        ],
      ),
    );
    return Dialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(cornerRadius + 2),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                row(
                  'Save As:',
                  TextField(
                    key: const Key('saveName'),
                    controller: _name,
                    autofocus: true,
                    decoration: const InputDecoration(isDense: true),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _save(),
                  ),
                ),
                row(
                  'Format:',
                  SegmentedButton<ExportFormat>(
                    key: const Key('saveFormat'),
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: ExportFormat.pdf,
                        label: Text('PDF'),
                      ),
                      ButtonSegment(
                        value: ExportFormat.png,
                        label: Text('PNG'),
                      ),
                      ButtonSegment(
                        value: ExportFormat.jpeg,
                        label: Text('JPEG'),
                      ),
                    ],
                    selected: {_format},
                    onSelectionChanged: (s) =>
                        setState(() => _format = s.first),
                  ),
                ),
                if (_format == ExportFormat.jpeg)
                  row(
                    'Quality:',
                    Row(
                      children: [
                        Expanded(
                          child: Slider(
                            key: const Key('saveQuality'),
                            value: _quality,
                            min: 1,
                            max: 100,
                            divisions: 99,
                            onChanged: (v) => setState(() => _quality = v),
                          ),
                        ),
                        SizedBox(
                          width: 32,
                          child: Text(
                            '${_quality.round()}',
                            key: const Key('saveQualityValue'),
                            textAlign: TextAlign.end,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (image)
                  row(
                    'Pages:',
                    SegmentedButton<ExportScope>(
                      key: const Key('saveScope'),
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(
                          value: ExportScope.all,
                          label: Text(allLabel),
                        ),
                        ButtonSegment(
                          value: ExportScope.selected,
                          label: const Text('Selected page'),
                          enabled: widget.hasSelection,
                        ),
                      ],
                      selected: {_scope},
                      onSelectionChanged: (s) =>
                          setState(() => _scope = s.first),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(left: 92),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _hint,
                      key: const Key('saveHint'),
                      style: TextStyle(
                        color: colors.muted,
                        fontSize: 11.5,
                        height: 1.35,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      key: const Key('saveCancel'),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      key: const Key('saveConfirm'),
                      onPressed: _save,
                      child: const Text('Save'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
