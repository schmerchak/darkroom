import Darwin
import DarktableKit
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

  /// adds the library to the environment the process starts over with, when
  /// it was launched for automation without it
  fileprivate static func prepare() -> Bool {
    let key = "DYLD_INSERT_LIBRARIES"
    guard getenv("DARKROOM_AUTOMATION") != nil, swallowed == nil,
          let library = Bundle.main.privateFrameworksURL?.appending(path: "libAlertMute.dylib").path,
          access(library, R_OK) == 0 else { return false }
    let others = getenv(key).map { String(cString: $0) } ?? ""
    // asked for already and still not in: not over and over
    guard !others.contains(library) else { return false }
    setenv(key, others.isEmpty ? library : "\(library):\(others)", 1)
    return true
  }
}

/// what a test run needs that only a process's start can give it: no alert
/// sound, and a home that is not the user's (TestHome). called before anything
/// else runs, it starts the process over with them; a run that would still
/// use the user's library ends here
enum TestRun {
  /// nothing is to come to the front
  static var isOn: Bool { getenv("DARKROOM_AUTOMATION") != nil }

  static func ensure() {
    guard let user = getpwuid(getuid()).map({ String(cString: $0.pointee.pw_dir) }) else { return }
    var again = false
    switch TestHome.of(ProcessInfo.processInfo.environment, user: user, temporary: NSTemporaryDirectory()) {
    case .asLaunched: break
    case .use(let home):
      setenv(TestHome.variable, home, 1)
      again = true
    case .refuse(let why): refuse(why)
    }
    again = AlertMute.prepare() || again
    if again, let app = Bundle.main.executablePath { execv(app, CommandLine.unsafeArgv) }
    if again { refuse("the app could not start over for a test: \(String(cString: strerror(errno)))") }
    guard let home = getenv(TestHome.variable).map({ String(cString: $0) }), !home.isEmpty, home != user else { return }
    do { try TestHome.prepare(home, from: user) } catch { refuse("no test home at \(home): \(error)") }
  }

  private static func refuse(_ why: String) -> Never {
    FileHandle.standardError.write(Data("Darkroom: \(why)\n".utf8))
    exit(78)
  }
}
