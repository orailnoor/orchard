import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var directWifi: DirectWifi?
  private var directNetwork: DirectNetwork?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    directWifi = DirectWifi(messenger: flutterViewController.engine.binaryMessenger)

    directNetwork = DirectNetwork(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}
