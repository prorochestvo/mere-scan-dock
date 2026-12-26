import Cocoa
import FlutterMacOS

/// The Scanners window of the app (the Settings window).
///
/// It runs its own `FlutterEngine` with the `settingsMain` entry point. The
/// store, the controller and the scan session stay on the main engine. This
/// class forwards calls between the two engines on one channel:
///
/// - main to Settings: `snapshot`, `closed`;
/// - Settings to main: `ready`, `command`;
/// - host to main: `opened`, `closed`;
/// - main to host: `show`.
final class SettingsWindowHost: NSObject, NSWindowDelegate {
  static let channelName = "dev.seilbekskindirov.merescan/settings"

  private let mainChannel: FlutterMethodChannel
  private var settingsChannel: FlutterMethodChannel?
  private var engine: FlutterEngine?
  private var window: NSWindow?
  private weak var mainWindow: NSWindow?
  private var mainWindowObserver: NSObjectProtocol?

  init(mainMessenger: FlutterBinaryMessenger, mainWindow: NSWindow) {
    mainChannel = FlutterMethodChannel(
      name: SettingsWindowHost.channelName, binaryMessenger: mainMessenger)
    self.mainWindow = mainWindow
    super.init()
    mainChannel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterMethodNotImplemented); return }
      switch call.method {
      case "show":
        self.open()
        result(nil)
      case "snapshot", "closed":
        self.forwardToSettings(call, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    // The main window closing ends the app, so the Settings window goes too.
    mainWindowObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: mainWindow, queue: .main
    ) { [weak self] _ in self?.window?.close() }
  }

  deinit {
    if let observer = mainWindowObserver {
      NotificationCenter.default.removeObserver(observer)
    }
  }

  /// Shows the window, or raises it when it is open. Settings and ⌘, call it.
  @objc func open() {
    let window = ensureWindow()
    let wasVisible = window.isVisible
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    if !wasVisible {
      mainChannel.invokeMethod("opened", arguments: nil)
    }
  }

  private func ensureWindow() -> NSWindow {
    if let window { return window }
    let engine = FlutterEngine(
      name: "settings", project: nil, allowHeadlessExecution: true)
    let controller = FlutterViewController(
      engine: engine, nibName: nil, bundle: nil)
    // Set the handler first: Dart sends `ready` when it starts.
    let channel = FlutterMethodChannel(
      name: SettingsWindowHost.channelName,
      binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterMethodNotImplemented); return }
      self.forwardToMain(call, result: result)
    }
    RegisterGeneratedPlugins(registry: controller)
    engine.run(withEntrypoint: "settingsMain")

    let window = NSWindow(contentViewController: controller)
    window.title = "Scanners"
    window.styleMask = [.titled, .closable, .miniaturizable]
    window.isReleasedWhenClosed = false
    window.setContentSize(NSSize(width: 640, height: 480))
    window.center()
    window.delegate = self
    window.setFrameAutosaveName("ScannersSettingsWindow")
    self.engine = engine
    self.settingsChannel = channel
    self.window = window
    return window
  }

  private func forwardToSettings(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let channel = settingsChannel else { result(nil); return }
    channel.invokeMethod(call.method, arguments: call.arguments) { reply in
      result(reply is FlutterError ? nil : reply)
    }
  }

  private func forwardToMain(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    mainChannel.invokeMethod(call.method, arguments: call.arguments) { reply in
      result(reply)
    }
  }

  func windowWillClose(_ notification: Notification) {
    mainChannel.invokeMethod("closed", arguments: nil)
    settingsChannel?.invokeMethod("closed", arguments: nil)
  }
}
