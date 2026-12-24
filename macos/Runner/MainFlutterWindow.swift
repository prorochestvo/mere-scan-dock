import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var bonjourChannel: BonjourChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.contentMinSize = NSSize(width: 900, height: 600)
    self.setContentSize(NSSize(width: 1180, height: 740))
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)
    let channel = BonjourChannel()
    channel.register(messenger: flutterViewController.engine.binaryMessenger)
    bonjourChannel = channel

    super.awakeFromNib()
  }
}
