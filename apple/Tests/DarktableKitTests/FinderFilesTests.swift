import Foundation
import Testing
@testable import DarktableKit

@MainActor struct FinderFilesTests {
  final class Opened { var files: [[String]] = [] }
  let folder: URL, opened = Opened(), finder: FinderFiles

  /// photo n is n / 100 / n.jpg. odd ones are not there
  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(path: "finder-\(UUID().uuidString)")
    @Sendable func path(_ photo: Int, _ folder: URL) -> String { folder.appending(path: "\(photo / 100)/\(photo).jpg").path }
    for photo in [2, 4] + Array(stride(from: 100, to: 2000, by: 100)) {
      let file = URL(filePath: path(photo, folder))
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: file)
    }
    finder = FinderFiles(path: { [folder] in $0 < 0 ? nil : path($0, folder) }) { [opened] in opened.files.append($0.map(\.lastPathComponent)) }
  }

  func selected(_ photos: [Int]) -> PhotoSelection {
    var selection = PhotoSelection()
    selection.select(photos)
    return selection
  }

  @Test func showsThoseThatAreThere() async {
    #expect(await finder.show([4, 3, 2]) == nil)
    #expect(opened.files == [["4.jpg", "2.jpg"]])
    #expect(await finder.show([1, 3]) == .missing)
    #expect(await finder.show([-7]) == .missing)
    #expect(await finder.show(folder: folder.appending(path: "gone").path) == .missing)
    #expect(opened.files.count == 1)
    #expect(await finder.show(folder: folder.appending(path: "1").path) == nil)
    #expect(opened.files.last == ["1"])
    try? FileManager.default.removeItem(at: folder)
  }

  // each would be a window
  @Test func photosOfManyFoldersOpenAFew() async {
    let photos = [2] + Array(stride(from: 100, to: 2000, by: 100)) + [4]
    let found = await finder.files(of: photos)
    #expect(found.files.count == FinderFiles.folders + 1)
    #expect(found.files.first?.hasSuffix("/2.jpg") == true && found.files.last?.hasSuffix("/4.jpg") == true)
    try? FileManager.default.removeItem(at: folder)
  }

  // for a drag: two photos of one file are one copy
  @Test func eachFileThatIsThereOnce() async {
    let finder = FinderFiles(path: { [folder] in $0 < 0 ? nil : folder.appending(path: "0/\($0 % 10).jpg").path }) { _ in }
    let found = await finder.each(of: [4, 3, 12, 2, -1])
    #expect(found.mapValues { ($0 as NSString).lastPathComponent } == [4: "4.jpg", 12: "2.jpg"])
    try? FileManager.default.removeItem(at: folder)
  }

  @Test func theItemIsOffWithNoFile() async {
    finder.follow(selected([1, 3]))
    #expect(finder.isThere)
    await finder.asked()
    #expect(!finder.isThere)
    // on until the disk has answered
    finder.follow(selected([3, 2]))
    #expect(finder.isThere)
    await finder.asked()
    #expect(finder.isThere)
    // the file goes meanwhile
    try? FileManager.default.removeItem(at: folder)
    finder.ask(selected([3, 2]))
    await finder.asked()
    #expect(!finder.isThere)
  }
}
