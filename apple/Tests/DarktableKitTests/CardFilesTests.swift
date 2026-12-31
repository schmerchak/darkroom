import Foundation
import Testing
@testable import DarktableKit

struct CardTests {
  @Test func aCardIsToldFromADrive() {
    // an SD card, in a reader or in the Mac's own slot
    #expect(VolumeTraits(isRemovable: true).isCard(at: "/anything"))
    #expect(VolumeTraits(isRemovable: true, isInternal: true, hasDCIM: true).isCard(at: ""))
    // a drive with photos on it
    #expect(!VolumeTraits().isCard(at: ""))
    #expect(!VolumeTraits().isCard(at: "/Photos/2026"))
    // a fast card that comes as a drive: only what the camera wrote
    let drive = VolumeTraits(hasDCIM: true)
    #expect(drive.isCard(at: "") && drive.isCard(at: "/DCIM/100MSDCF/a.ARW") && drive.isCard(at: "/dcim"))
    #expect(!drive.isCard(at: "/Photos/2026") && !drive.isCard(at: "/DCIM old/a.ARW"))
    // the Mac's own disk, and a server
    #expect(!VolumeTraits(isInternal: true, hasDCIM: true).isCard(at: "/DCIM"))
    #expect(!VolumeTraits(isRemovable: true, isLocal: false, hasDCIM: true).isCard(at: "/DCIM"))
  }

  @Test func theMacsDiskIsNone() {
    #expect(Card(of: emptyFolder()) == nil)
    #expect(Card(of: URL(filePath: "/not/there")) == nil)
  }

  @Test func theDayIsTheCamerasOwn() {
    #expect(CaptureDay(camera: "2026:12:24 23:59:59")?.folder == "2026/2026-12-24")
    #expect(CaptureDay(camera: "2026:12:25 00:00:00")?.folder == "2026/2026-12-25")
    #expect(CaptureDay(camera: "2027:01:01 00:00:01")?.folder == "2027/2027-01-01")
    for none in ["", "0000:00:00 00:00:00", "2026:13:01 00:00:00", "2026:00:10 00:00:00", "    :  :     :  :  ", "2026-12-24"] {
      #expect(CaptureDay(camera: none) == nil, "\(none)")
    }
    // a file's date is told where the Mac is
    let midnight = Date(timeIntervalSince1970: 1_798_156_800) // 2026-12-25 00:00 UTC
    #expect(CaptureDay(midnight, in: TimeZone(secondsFromGMT: 0)!).folder == "2026/2026-12-25")
    #expect(CaptureDay(midnight, in: TimeZone(secondsFromGMT: -3600)!).folder == "2026/2026-12-24")
  }
}

struct CardFilesTests {
  let root = emptyFolder("card")

  func read(_ urls: [URL]? = nil, times: [String: String] = [:]) -> CardFiles {
    CardFiles(in: urls ?? [root], time: { times[($0 as NSString).lastPathComponent] })
  }
  func names(_ files: CardFiles) -> [[String]] { files.groups.map { $0.files.map(\.name) } }

  @Test func whatBelongsTogetherIsOneGroup() {
    for name in ["DCIM/100MSDCF/A.ARW", "DCIM/100MSDCF/A.JPG", "DCIM/100MSDCF/A.ARW.xmp", "DCIM/100MSDCF/a.xmp",
                 "DCIM/100MSDCF/A_01.ARW.xmp", "DCIM/100MSDCF/B_01.ARW", "DCIM/100MSDCF/B_01.ARW.xmp", "DCIM/100MSDCF/lone.xmp",
                 "DCIM/101MSDCF/A.ARW", "DCIM/101MSDCF/C.JPG", "DCIM/101MSDCF/._C.JPG", "PRIVATE/M4ROOT/CLIP/C0001.MP4",
                 "PRIVATE/M4ROOT/CLIP/C0001M01.XML", "INDEX.BDM"] { makeFile(root.appending(path: name)) }
    let files = read()
    #expect(names(files) == [["A.ARW", "A.JPG", "A.ARW.xmp", "A_01.ARW.xmp", "a.xmp"], ["B_01.ARW", "B_01.ARW.xmp"], ["A.ARW"], ["C.JPG"]])
    #expect(files.others == 1 && files.photos == 5 && files.files == 9 && files.closed.isEmpty)
  }

  // macOS knows none of these videos
  @Test(arguments: ["Z8_0001.NEV", "A001.CRM", "A001.R3D", "A001.braw", "VID_1.insv", "GS010001.360", "C0001.MP4", "IMG_1.insp", "new.xyz"])
  func aVideoOfAnyKindIsTold(_ name: String) {
    makeFile(root.appending(path: "DCIM/100/" + name))
    #expect(read().others == 1)
  }

  @Test func camerasHelpersAreNotTold() {
    for name in ["DCIM/100GOPRO/GX010001.MP4", "DCIM/100GOPRO/GX010001.THM", "DCIM/100GOPRO/GL010001.LRV", "DCIM/DJI_001/DJI_1.LRF",
                 "DCIM/DJI_001/DJI_1.SRT", "DCIM/CANONMSC/M0100.CTG", "DCIM/NIKON001.DSC", "MISC/version.txt", "MISC/AUTPRINT.MRK",
                 "PRIVATE/SONY/SONYCARD.IND", "PRIVATE/AVCHD/BDMV/CLIPINF/00000.CPI", "PRIVATE/M4ROOT/MEDIAPRO.XML", "DCIM/fileinfo_list.list",
                 "DCIM/100GOPRO/.hidden.NEV", "System Volume Information/IndexerVolumeGuid"] { makeFile(root.appending(path: name)) }
    #expect(read().others == 1)
  }

  @Test func aNumberIsTheGroups() {
    for name in ["A.ARW", "A.JPG", "A.ARW.xmp", "A_01.ARW.xmp", "a.xmp"] { makeFile(root.appending(path: name)) }
    let group = read().groups[0]
    #expect(group.files.map { group.name(of: $0, number: 1) } == group.files.map(\.name))
    #expect(group.files.map { group.name(of: $0, number: 2) } == ["A-2.ARW", "A-2.JPG", "A-2.ARW.xmp", "A-2_01.ARW.xmp", "A-2.xmp"])
  }

  @Test func aPhotoByItselfBringsWhatIsIts() {
    for name in ["A.ARW", "A.JPG", "A.ARW.xmp", "A.JPG.xmp", "B.ARW"] { makeFile(root.appending(path: name)) }
    #expect(names(read([root.appending(path: "A.ARW")])) == [["A.ARW", "A.JPG", "A.ARW.xmp", "A.JPG.xmp"]])
    #expect(names(read([root.appending(path: "A.JPG")])) == [["A.JPG", "A.JPG.xmp"]])
    #expect(names(read([root.appending(path: "B.ARW"), root.appending(path: "B.ARW")])) == [["B.ARW"]])
  }

  @Test func theFoldersToCome() throws {
    for name in ["1.ARW", "1.JPG", "2.ARW", "3.JPG", "4.ARW"] { makeFile(root.appending(path: name)) }
    var day = DateComponents(year: 2026, month: 3, day: 9, hour: 0, minute: 1)
    day.calendar = Calendar(identifier: .gregorian)
    try FileManager.default.setAttributes([.modificationDate: day.date!], ofItemAtPath: root.appending(path: "4.ARW").path)
    // the raw's date goes for its JPEG
    let files = read(times: ["1.ARW": "2026:12:24 23:59:59", "1.JPG": "2026:12:25 00:00:00", "2.ARW": "2026:12:25 00:00:00",
                             "3.JPG": "2026:12:24 08:00:00"])
    #expect(files.folders(.byDate) == [.init(path: "2026/2026-03-09", photos: 1), .init(path: "2026/2026-12-24", photos: 3),
                                       .init(path: "2026/2026-12-25", photos: 1)])
    #expect(files.folders(.oneFolder) == [.init(path: "", photos: 5)])
    #expect(files.groups.filter { !$0.isDated }.map(\.stem) == ["4"])
  }

  @Test func aFolderThatCannotBeReadIsTold() throws {
    makeFile(root.appending(path: "a/1.jpg"))
    let closed = root.appending(path: "a")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
    #expect(read().closed == [closed.path])
  }
}
