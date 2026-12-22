import 'package:wakelock_plus/wakelock_plus.dart';

/// Keeps the screen awake while a scan or a PDF build runs.
///
/// A scan page can take minutes. The device must not lock during it.
abstract interface class ScreenWakelock {
  Future<void> acquire();
  Future<void> release();
}

/// Uses the `wakelock_plus` plugin.
class PluginWakelock implements ScreenWakelock {
  const PluginWakelock();

  @override
  Future<void> acquire() => WakelockPlus.enable();

  @override
  Future<void> release() => WakelockPlus.disable();
}
