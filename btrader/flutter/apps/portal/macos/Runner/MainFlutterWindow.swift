import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // Burjex Prime Terminal: 1440 x 900 (or the screen, if smaller), centred; never smaller than 1024 x 700.
    let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let size = NSSize(width: min(1440, visible.width), height: min(900, visible.height))
    self.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                         width: size.width, height: size.height), display: true)
    self.contentMinSize = NSSize(width: 1024, height: 700)
    self.title = "Burjex Prime Terminal"

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
