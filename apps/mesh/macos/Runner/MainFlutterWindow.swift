import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var directWifi: DirectWifi?
  private var directNetwork: DirectNetwork?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // The app draws up to the top edge and leaves room for the window buttons.
    self.styleMask.insert(.fullSizeContentView)
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.minSize = NSSize(width: 460, height: 560)
    self.setContentSize(NSSize(width: 1180, height: 780))
    self.center()
    self.setFrameAutosaveName("OrchardMeshMain")

    RegisterGeneratedPlugins(registry: flutterViewController)
    directWifi = DirectWifi(messenger: flutterViewController.engine.binaryMessenger)

    directNetwork = DirectNetwork(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}
