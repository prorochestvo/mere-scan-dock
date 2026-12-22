import 'dart:async';

import 'package:flutter/material.dart';

import '../document/document.dart';
import 'scan_progress.dart';
import 'scan_session.dart';

/// The single screen: address, settings, page count, and actions.
class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key, required this.session, this.doneKey});

  final ScanSession session;

  /// Key of the Done button. The share sheet anchors to its render box.
  final GlobalKey? doneKey;

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> with WidgetsBindingObserver {
  final _address = TextEditingController();

  ScanSession get _s => widget.session;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _s.restoreAddress().then((_) {
      if (mounted && _address.text.isEmpty) _address.text = _s.address;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _address.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) unawaited(_s.stopForBackground());
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _s,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('Mere Scan Dock')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _addressRow(),
            if (_s.capabilities != null) ..._settings(),
            const SizedBox(height: 16),
            _actions(),
            const SizedBox(height: 16),
            if (_s.busy) LinearProgressIndicator(value: _s.progress?.fraction),
            if (_s.progress case final progress?)
              Text(formatProgress(progress), key: const Key('progress')),
            const SizedBox(height: 8),
            SelectableText(
              _s.status,
              key: const Key('status'),
              style: _s.statusIsError
                  ? TextStyle(color: Theme.of(context).colorScheme.error)
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _addressRow() {
    final locked = _s.busy || _s.capabilities != null && _s.pageCount > 0;
    return Row(
      children: [
        Expanded(
          child: TextField(
            key: const Key('address'),
            controller: _address,
            enabled: !locked,
            decoration: const InputDecoration(
              labelText: 'Scanner address',
              hintText: '192.0.2.10 or 192.0.2.10:3911',
            ),
            onSubmitted: (v) => _s.connect(v),
          ),
        ),
        const SizedBox(width: 8),
        FilledButton(
          onPressed: locked ? null : () => _s.connect(_address.text),
          child: const Text('Connect'),
        ),
      ],
    );
  }

  List<Widget> _settings() {
    final caps = _s.capabilities!;
    final locked = _s.phase != SessionPhase.ready;
    return [
      const SizedBox(height: 16),
      Row(
        children: [
          Expanded(
            child: DropdownButtonFormField<String>(
              key: const Key('colorMode'),
              initialValue: _s.colorMode,
              decoration: const InputDecoration(labelText: 'Color'),
              items: [
                for (final c in caps.colorModes)
                  DropdownMenuItem(value: c, child: Text(_colorLabel(c))),
              ],
              onChanged: locked ? null : (v) => _s.setColorMode(v!),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: DropdownButtonFormField<int>(
              key: const Key('resolution'),
              initialValue: _s.resolution,
              decoration: const InputDecoration(labelText: 'Resolution'),
              items: [
                for (final r in _s.resolutions)
                  DropdownMenuItem(value: r, child: Text('$r DPI')),
              ],
              onChanged: locked ? null : (v) => _s.setResolution(v!),
            ),
          ),
        ],
      ),
      if (_s.timeHint case final hint?)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('This setting takes $hint.', key: const Key('timeHint')),
        ),
      const SizedBox(height: 8),
      Text(
        'Scan area limit: ${_inches(caps.maxWidth)} x '
        '${_inches(caps.maxHeight)} in (Letter size on the HP).',
        key: const Key('areaLimit'),
      ),
      _slider(
        label: 'Brightness',
        key: const Key('brightness'),
        value: _s.tonal.brightness,
        min: -1,
        max: 1,
        onChanged: locked
            ? null
            : (v) => _s.setTonal(
                TonalAdjustment(brightness: v, contrast: _s.tonal.contrast),
              ),
      ),
      _slider(
        label: 'Contrast',
        key: const Key('contrast'),
        value: _s.tonal.contrast,
        min: 0,
        max: 4,
        onChanged: locked
            ? null
            : (v) => _s.setTonal(
                TonalAdjustment(brightness: _s.tonal.brightness, contrast: v),
              ),
      ),
    ];
  }

  Widget _slider({
    required String label,
    required Key key,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double>? onChanged,
  }) {
    return Row(
      children: [
        SizedBox(width: 90, child: Text(label)),
        Expanded(
          child: Slider(
            key: key,
            value: value,
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(width: 48, child: Text(value.toStringAsFixed(2))),
      ],
    );
  }

  Widget _actions() {
    final ready = _s.phase == SessionPhase.ready;
    final hasPages = _s.pageCount > 0;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilledButton(
          onPressed: ready ? _s.scanNextPage : null,
          child: const Text('Scan next page'),
        ),
        OutlinedButton(
          onPressed: _s.phase == SessionPhase.scanning ? _s.cancel : null,
          child: const Text('Cancel'),
        ),
        FilledButton.tonal(
          key: widget.doneKey,
          onPressed: ready && hasPages
              ? () => _s.export(
                  ExportOptions(
                    format: ExportFormat.pdf,
                    baseName: _s.documentName,
                  ),
                )
              : null,
          child: const Text('Done'),
        ),
        if (_s.canRetry)
          FilledButton.tonal(
            key: const Key('retry'),
            onPressed: () => _s.retry(address: _address.text),
            child: const Text('Retry'),
          ),
        TextButton(
          onPressed: ready && hasPages ? _s.newDocument : null,
          child: const Text('Discard'),
        ),
        Text('Pages: ${_s.pageCount}', key: const Key('pageCount')),
      ],
    );
  }

  static String _inches(int thousandths) =>
      (thousandths / 1000).toStringAsFixed(1);

  static String _colorLabel(String mode) => switch (mode) {
    'Grayscale8' => 'Gray',
    'RGB24' => 'Color',
    'BlackAndWhite1' => 'Black and white',
    _ => mode,
  };
}
