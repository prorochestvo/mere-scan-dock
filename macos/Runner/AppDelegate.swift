import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  /// The Settings… menu item and ⌘,.
  @IBAction func openSettings(_ sender: Any?) {
    (mainFlutterWindow as? MainFlutterWindow)?.settingsHost?.open()
  }
}
