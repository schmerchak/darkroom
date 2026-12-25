import Darwin
import Foundation

/// a test run never uses the user's library: 410 test photos had ended up in
/// it, as only scripts that knew to name another home were given one. the
/// app sees to it itself, whichever script launched it
public enum TestHome: Equatable, Sendable {
  /// the home it was launched with: the user's own, or one a test named
  case asLaunched
  /// a test without a home: this one, kept between runs, as a test may
  /// launch the app again after a crash
  case use(String)
  case refuse(String)

  /// the scripts' launches: with the automation channel, or a benchmark
  static let marks = ["DARKROOM_AUTOMATION", "DARKROOM_BENCH"]
  static func isTest(_ environment: [String: String]) -> Bool { marks.contains { environment[$0]?.isEmpty == false } }
  /// what Foundation takes for the home, if it is set as the process starts
  public static let variable = "CFFIXED_USER_HOME"

  public static func of(_ environment: [String: String], user: String, temporary: String) -> TestHome {
    guard isTest(environment) else { return .asLaunched }
    guard let home = environment[variable], !home.isEmpty else {
      return .use((temporary as NSString).appendingPathComponent("darkroom-test-home"))
    }
    func real(_ path: String) -> String { URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL.path }
    return real(home) != real(user) ? .asLaunched
      : .refuse("a test is not to use the library in \(user): give it a DARKROOM_HOME of its own")
  }

  /// what the app keeps in a home
  public static let support = "Library/Application Support/DarktableApple"

  /// the folder of a test's home whose folders are its drives (MacRoots)
  static let drives = "Volumes"

  /// a test's home gets the film data the user has: it is not downloaded
  /// again, and what a test does to it stays there. on one disk the copies
  /// share their blocks
  public static func prepare(_ home: String, from user: String) throws {
    let film = support + "/darktable/spektrafilm"
    let from = URL(filePath: user).appending(path: film), to = URL(filePath: home).appending(path: film)
    try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard FileManager.default.fileExists(atPath: from.path), !FileManager.default.fileExists(atPath: to.path) else { return }
    try FileManager.default.copyItem(at: from, to: to)
  }
}
