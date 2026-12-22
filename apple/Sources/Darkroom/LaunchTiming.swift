import Darwin
import Foundation

/// how the launch went, timed from when the kernel started the process, so
/// that dyld's and AppKit's own startup count too. a heartbeat on the main
/// actor, from the window's appearance to the end of the launch (darktable
/// started, and the image passed in on screen), catches the main thread
/// stalling. DARKROOM_STARTUP=<file> writes the report there at the end
@MainActor
final class LaunchTiming {
  /// the app's code started running (dyld done), its window appeared, and
  /// the main thread next came back to its run loop: the window was drawn
  /// and takes input
  private(set) var main: Duration?
  private(set) var window: Duration?
  private(set) var responsive: Duration?
  var engine: Duration?
  var openCL: Duration?
  private(set) var firstFrame: Duration?
  /// the longest gap between two heartbeats, and when it ended
  private(set) var worstStall: Duration = .zero
  private(set) var worstStallAt: Duration?
  /// the launch is over; the heartbeat stops at its next beat
  private(set) var over = false
  private var beating = false

  init() { main = Self.sinceLaunch() }

  static let processStart: Date = {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return Date() }
    let t = info.kp_proc.p_starttime
    return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
  }()

  static func sinceLaunch() -> Duration { .seconds(Date().timeIntervalSince(processStart)) }

  func windowAppeared() {
    guard window == nil else { return }
    window = Self.sinceLaunch()
    beating = true
    Task { @MainActor in
      var last = ContinuousClock.now
      // a stall that ends the launch is caught by the beat after it
      while true {
        try? await Task.sleep(for: .milliseconds(4))
        let now = ContinuousClock.now
        if responsive == nil { responsive = Self.sinceLaunch() }
        if now - last > worstStall {
          worstStall = now - last
          worstStallAt = Self.sinceLaunch()
        }
        last = now
        if over { break }
      }
      write()
    }
  }

  func framePresented() {
    if firstFrame == nil { firstFrame = Self.sinceLaunch() }
  }

  /// the launch is over: stop the heartbeat, and write the report if asked
  func finish() {
    guard !over else { return }
    over = true
    if !beating { write() }
  }

  private func write() {
    if let out = ProcessInfo.processInfo.environment["DARKROOM_STARTUP"] {
      try? (report + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
  }

  var report: String {
    func t(_ d: Duration?) -> String { d.map(ms) ?? "-" }
    return "startup from process start: main \(t(main)), window \(t(window)), responsive \(t(responsive)), "
      + "engine \(t(engine)), OpenCL \(t(openCL)), first frame \(t(firstFrame)); "
      + "worst main-thread stall \(ms(worstStall)) (heartbeat 4 ms) ending at \(t(worstStallAt))"
  }
}
