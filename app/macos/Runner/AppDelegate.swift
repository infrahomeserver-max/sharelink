import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  static func main() {
    if CommandLine.arguments.dropFirst().first?.hasPrefix("--sharelink-") == true {
      let code = updateTool()
      if code >= 0 { exit(code) }
    }
    // What happens without this function, too.
    _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
  }

  /// Does what an update asks for, instead of opening a window. See
  /// crates/sharelink-bridge/src/tool.rs. Returns -1 to start as usual.
  private static func updateTool() -> Int32 {
    guard let folder = Bundle.main.privateFrameworksPath,
      let library = dlopen("\(folder)/sharelink_bridge.framework/sharelink_bridge", RTLD_NOW),
      let symbol = dlsym(library, "sharelink_update_tool")
    else { return 1 }
    return unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)()
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
