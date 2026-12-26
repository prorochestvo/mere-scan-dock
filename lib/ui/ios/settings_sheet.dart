import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../document/document.dart';
import '../scan_session.dart';
import '../theme.dart';

/// The label of a WSD color mode on the iPhone screen.
String colorModeLabel(String mode) => switch (mode) {
  'Grayscale8' => 'Gray',
  'RGB24' => 'Color',
  'BlackAndWhite1' => 'B&W',
  _ => mode,
};

/// Shows the scan settings as a Cupertino modal popup.
Future<void> showSettingsSheet(
  BuildContext context, {
  required ScanSession session,
  required TextEditingController address,
}) => showCupertinoModalPopup<void>(
  context: context,
  builder: (_) => SettingsSheet(session: session, address: address),
);

/// The settings sheet: mode, resolution, adjustments and the scanner address.
class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.session,
    required this.address,
  });

  final ScanSession session;
  final TextEditingController address;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  bool _adjustments = false;

  ScanSession get _s => widget.session;

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    final height = MediaQuery.sizeOf(context).height;
    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: height * 0.88),
        child: Material(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: false,
            child: ListenableBuilder(
              listenable: _s,
              builder: (context, _) => ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Scan settings',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        key: const Key('settings-done'),
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Done'),
                      ),
                    ],
                  ),
                  if (_s.capabilities != null) ..._scanGroup(colors),
                  if (_s.capabilities != null) _adjustmentsGroup(colors),
                  _scannerGroup(colors),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _group(ScanColors colors, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: colors.paper,
        borderRadius: BorderRadius.circular(cornerRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    ),
  );

  List<Widget> _scanGroup(ScanColors colors) {
    final caps = _s.capabilities!;
    final locked = _s.phase != SessionPhase.ready;
    final mode = _s.colorMode;
    return [
      _group(colors, [
        const Text('Mode', style: TextStyle(fontWeight: FontWeight.w500)),
        const SizedBox(height: 8),
        CupertinoSlidingSegmentedControl<String>(
          key: const Key('colorMode'),
          groupValue: mode,
          children: {
            for (final c in caps.colorModes)
              c: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(colorModeLabel(c)),
              ),
          },
          onValueChanged: (v) {
            if (!locked && v != null) _s.setColorMode(v);
          },
        ),
        const SizedBox(height: 12),
        const Text('Resolution', style: TextStyle(fontWeight: FontWeight.w500)),
        for (final r in _s.resolutions)
          InkWell(
            key: ValueKey('resolution-$r'),
            onTap: locked ? null : () => _s.setResolution(r),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Expanded(child: Text('$r dpi')),
                  if (r == _s.resolution)
                    const Icon(
                      CupertinoIcons.check_mark,
                      size: 18,
                      color: accentColor,
                    ),
                ],
              ),
            ),
          ),
        if (_s.timeHint case final hint?)
          Text(
            'This setting takes $hint.',
            key: const Key('timeHint'),
            style: TextStyle(color: colors.muted, fontSize: 12.5),
          ),
      ]),
    ];
  }

  Widget _adjustmentsGroup(ScanColors colors) {
    final locked = _s.phase != SessionPhase.ready;
    final tonal = _s.tonal;
    return _group(colors, [
      InkWell(
        key: const Key('adjustments-toggle'),
        onTap: () => setState(() => _adjustments = !_adjustments),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Adjustments',
                  style: TextStyle(fontWeight: FontWeight.w500),
                ),
              ),
              Icon(
                _adjustments
                    ? CupertinoIcons.chevron_up
                    : CupertinoIcons.chevron_down,
                size: 16,
                color: colors.muted,
              ),
            ],
          ),
        ),
      ),
      if (_adjustments) ...[
        _slider(
          label: 'Brightness',
          key: const Key('brightness'),
          value: tonal.brightness,
          min: -1,
          max: 1,
          onChanged: locked
              ? null
              : (v) => _s.setTonal(
                  TonalAdjustment(brightness: v, contrast: tonal.contrast),
                ),
        ),
        _slider(
          label: 'Contrast',
          key: const Key('contrast'),
          value: tonal.contrast,
          min: 0,
          max: 4,
          onChanged: locked
              ? null
              : (v) => _s.setTonal(
                  TonalAdjustment(brightness: tonal.brightness, contrast: v),
                ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const Key('adjustments-reset'),
            onPressed: locked || tonal.isNeutral
                ? null
                : () => _s.setTonal(const TonalAdjustment()),
            child: const Text('Reset'),
          ),
        ),
      ],
    ]);
  }

  Widget _slider({
    required String label,
    required Key key,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double>? onChanged,
  }) => Row(
    children: [
      SizedBox(width: 84, child: Text(label)),
      Expanded(
        child: CupertinoSlider(
          key: key,
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: onChanged,
        ),
      ),
      SizedBox(width: 40, child: Text(value.toStringAsFixed(2))),
    ],
  );

  Widget _scannerGroup(ScanColors colors) {
    final connected = _s.capabilities != null;
    final editable = !_s.busy && !connected;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.address,
      builder: (context, value, _) {
        final problem = editable ? addressProblem(value.text) : null;
        final canConnect =
            editable && value.text.trim().isNotEmpty && problem == null;
        return _group(colors, [
          const Text('Scanner', style: TextStyle(fontWeight: FontWeight.w500)),
          const SizedBox(height: 8),
          TextField(
            key: const Key('address'),
            controller: widget.address,
            enabled: editable,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'Scanner address',
              hintText: 'IP, host:port or URL',
              errorText: problem,
              errorMaxLines: 3,
            ),
            onSubmitted: (v) {
              if (canConnect) _s.connectAddress(v);
            },
          ),
          if (connected && !_s.canDisconnect && _s.pageCount > 0) ...[
            const SizedBox(height: 6),
            Text(
              'Start a new document to change the scanner.',
              key: const Key('scanner-locked'),
              style: TextStyle(color: colors.muted, fontSize: 12),
            ),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: connected
                ? OutlinedButton(
                    key: const Key('disconnect'),
                    onPressed: _s.canDisconnect ? _s.disconnect : null,
                    child: const Text('Disconnect'),
                  )
                : FilledButton(
                    key: const Key('connect'),
                    onPressed: canConnect
                        ? () => _s.connectAddress(widget.address.text)
                        : null,
                    child: const Text('Connect'),
                  ),
          ),
        ]);
      },
    );
  }
}
