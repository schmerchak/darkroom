import AppKit
import DarktableKit
import SwiftUI

/// what an alert can do about what it tells, so that the user need not
struct AlertAction {
  let title: String
  let perform: @MainActor () -> Void

  init(_ title: String, perform: @escaping @MainActor () -> Void) { (self.title, self.perform) = (title, perform) }

  static let photosSettings = AlertAction("Open System Settings") {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
  }
}

struct AlertButtons: View {
  let action: AlertAction?

  var body: some View {
    if let action {
      Button(action.title) { action.perform() }
      Button("Cancel", role: .cancel) {}
    } else {
      Button("OK") {}
    }
  }
}

extension AppDelegate {
  /// quits as Command-Q does, from the run loop: a quit that has to wait runs a
  /// loop of its own, and within a task or a block of the main queue nothing
  /// it waits for would run
  nonisolated static func terminate() { RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } } }

  /// darktable starts once in a process: another one takes this one's place
  static func startOver() {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.activates = !TestRun.isOn
    // a test's library, and not the user's
    configuration.environment = ProcessInfo.processInfo.environment.filter {
      $0.key.hasPrefix("DARKROOM_") || $0.key.hasPrefix("DTENGINE_") || $0.key == TestHome.variable
    }
    NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
      guard error == nil else { return }
      terminate()
    }
  }
}
