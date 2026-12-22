import 'package:wakelock_plus/wakelock_plus.dart';

/// Keeps the screen awake while a scan or a PDF build runs.
///
/// A scan page can take minutes. The device must not lock during it.
abstract interface class ScreenWakelock {
  Future<void> acquire();
  Future<void> release();
}

/// Uses the `wakelock_plus` plugin. A plugin failure never breaks a scan.
class PluginWakelock implements ScreenWakelock {
  const PluginWakelock();

  @override
  Future<void> acquire() => _quietly(WakelockPlus.enable);

  @override
  Future<void> release() => _quietly(WakelockPlus.disable);

  static Future<void> _quietly(Future<void> Function() action) async {
    try {
      await action();
    } on Object {
      // A screen that locks is not worth failing the scan.
    }
  }
}
