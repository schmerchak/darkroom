import Darwin
import Foundation

/// automation runs play no alert sound: a test in the background is not to
/// be heard. nothing in AppKit turns the sound off for one app, so
/// libAlertMute.dylib takes the calls that play it (Sources/AlertMute),
/// which only a library loaded as the process starts can do. the app sees
/// to it itself, whichever script launched it, and without it opens no
/// channel (Automation.start)
enum AlertMute {
  /// the alert sounds swallowed so far; nil: the sound is not muted
  static var swallowed: Int? { count.map { Int($0()) } }

  private static let count: (@convention(c) () -> Int32)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "darkroom_swallowed_alerts")
    .map { unsafeBitCast($0, to: (@convention(c) () -> Int32).self) }

  /// starts the process over with the library in it, when it was launched
  /// for automation. before anything else runs
  static func ensure() {
    let key = "DYLD_INSERT_LIBRARIES"
    guard getenv("DARKROOM_AUTOMATION") != nil, swallowed == nil,
          let library = Bundle.main.privateFrameworksURL?.appending(path: "libAlertMute.dylib").path,
          access(library, R_OK) == 0, let app = Bundle.main.executablePath else { return }
    let others = getenv(key).map { String(cString: $0) } ?? ""
    // asked for already and still not in: not over and over
    guard !others.contains(library) else { return }
    setenv(key, others.isEmpty ? library : "\(library):\(others)", 1)
    execv(app, CommandLine.unsafeArgv)
  }
}
