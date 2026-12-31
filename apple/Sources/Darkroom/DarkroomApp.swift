import AppKit
import DarktableKit
import SwiftUI
import UniformTypeIdentifiers

@main
enum Main {
  @MainActor static func main() {
    TestRun.ensure()
    // AppKit's own Edit > Emoji & Symbols has the key 🌐E, and took a plain
    // E before View > Adjust got it
    UserDefaults.standard.register(defaults: ["NSDisabledCharacterPaletteMenuItem": true])
    DarkroomApp.main()
  }
}

struct DarkroomApp: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate
  // the delegate's, not the window's: the menu bar's commands act on it
  // too, and the delegate saves it at quit
  private var model: EditorModel { delegate.model }

  var body: some Scene {
    // one window: the engine holds one open image, and a WindowGroup let
    // macOS restore an earlier window beside the new one, each running its
    // own render loop on the same pipe
    Window("Darkroom", id: "darkroom") {
      ContentView(model: model)
    }
    .windowToolbarStyle(.unified)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button(Shortcut.open.name) { model.choose(.files) }
          .keyboardShortcut(.open)
        NewAlbumItem(model: model)
        ShownAlbumItems(model: model)
        Button("Add Folder to Library…") { model.choose(.folder) }
        LocateFolderItem(model: model)
        RemoveFolderItem(model: model)
        ImportPhotosItem(model: model)
      }
      // ⇧⌘E, as Photos exports
      CommandGroup(replacing: .importExport) {
        ExportItems(model: model)
        Divider()
        ShowInFinderItem(model: model)
      }
      ChromeCommands(model: model)
      // under the system's Select All (AppDelegate.aimSelectAll)
      CommandGroup(after: .pasteboard) {
        DeselectItem(model: model)
        Divider()
        SettingsCommandItems(model: model)
      }
      CommandGroup(after: .textEditing) {
        Button(Shortcut.find.name) { model.find() }
          .keyboardShortcut(.find)
      }
      HiddenSettingsCommands()
      ZoomCommands(model: model)
      ImageCommands(model: model)
      ModuleCommands(model: model)
      // the app has no help book. no key: Command-? opens this menu, in every app
      CommandGroup(replacing: .help) {
        Button("Keyboard Shortcuts") { ShortcutsPanel.show() }
        // the licenses of the libraries in the app: scripts/bundle-libraries has
        // it written as the app is packaged
        if let file = Bundle.main.url(forResource: "Acknowledgments", withExtension: "txt") {
          Button("Acknowledgments") { NSWorkspace.shared.open(file) }
        }
      }
    }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let model = EditorModel()

  // darktable starts on a worker as the app launches, while AppKit and
  // SwiftUI put up the window
  func applicationWillFinishLaunching(_ notification: Notification) {
    model.start()
    automation = Automation.start(model: model)
    // a key is looked up in the menus before they are up to date
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [model] event in
      MainActor.assumeIsolated { AppDelegate.takes(event, model) } ? nil : event
    }
    NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [model] event in
      MainActor.assumeIsolated { if event.window?.isKeyWindow == true { AppDelegate.pressed(event, model) } }
      return event
    }
    NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification,
                                           object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(menusWillOpen), name: NSMenu.didBeginTrackingNotification,
                                           object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(menuGotItem), name: NSMenu.didAddItemNotification,
                                           object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(toolbarWillAdd), name: NSToolbar.willAddItemNotification,
                                           object: nil)
  }

  private var sidebarTooltip: NSKeyValueObservation?

  /// the sidebar's button is the system's, and says nothing of its key. its
  /// tooltip changes as the sidebar opens and closes
  @objc private func toolbarWillAdd(_ notification: Notification) {
    guard let item = notification.userInfo?["item"] as? NSToolbarItem, item.itemIdentifier.rawValue.hasSuffix("toggleSidebar") else { return }
    sidebarTooltip = item.observe(\.toolTip, options: .initial) { item, _ in
      MainActor.assumeIsolated {
        guard let words = item.toolTip, !words.isEmpty, !words.hasSuffix(")") else { return }
        item.toolTip = Shortcut.tooltip(words, .sidebar)
      }
    }
  }

  /// the sidebar's own list, not one of the inspector
  static func isSidebar(_ list: NSTableView) -> Bool {
    let chain = sequence(first: list as NSResponder, next: \.nextResponder)
    guard let split = chain.lazy.compactMap({ $0 as? NSSplitViewController }).first else { return false }
    return split.splitViewItems.contains { $0.behavior == .sidebar && list.isDescendant(of: $0.viewController.view) }
  }

  /// the sidebar's row that is chosen, clicked again: its list tells only of
  /// another row, and a photo may be in the window
  static func pressed(_ event: NSEvent, _ model: EditorModel) {
    guard !model.gridShown, let window = event.window, window === model.window else { return }
    var hit = window.contentView?.superview.flatMap { $0.hitTest($0.convert(event.locationInWindow, from: nil)) }
    // it opens the row's menu
    if event.modifierFlags.contains(.control) { return }
    // a year's triangle
    if hit is NSButton { return }
    while let view = hit, !(view is NSTableView) { hit = view.superview }
    guard let list = hit as? NSTableView, isSidebar(list) else { return }
    let row = list.row(at: list.convert(event.locationInWindow, from: nil))
    if row >= 0, row == list.selectedRow { model.choose(model.library.selection) }
  }

  /// a key press, before anything else gets it: true if that is all it does
  static func takes(_ event: NSEvent, _ model: EditorModel) -> Bool {
    let focus = event.window?.firstResponder, flags = event.heldKeys
    if takesDelete(event, model) { return true }
    if flags == .command, event.charactersIgnoringModifiers?.lowercased() == String(Shortcut.selectAll.key) {
      // with a folder just chosen too: the sidebar's list would take it
      if event.window === model.window, !(focus is NSText), model.canSelectAll {
        model.selectAll()
        return true
      }
      aimSelectAll(model)
    }
    if event.window === model.window, !(focus is NSText) {
      // here, as the active window swallows an arrow key that a focused view
      // leaves
      let arrows: ClosedRange<UInt16> = focus is NSTableView ? 123...124 : 123...126
      if arrows.contains(event.keyCode), !usesArrows(focus), model.extendSelection(event) { return true }
      if flags.isEmpty, let arrow = [123: TreeRow<PhotoSource>.Arrow.left, 124: .right][event.keyCode], let list = focus as? NSTableView,
         isSidebar(list), model.moveInTree(arrow, in: list) { return true }
      if model.gridShown, focus is NSTableView, [123, 124, 36, 76].contains(event.keyCode), model.grid?.take(event) == true { return true }
    }
    if let list = focus as? NSTableView {
      // Z, X and 3 are the menus': with a folder just clicked they chose the
      // one whose name they begin
      if list.allowsTypeSelect { list.allowsTypeSelect = false }
      // an outline swallows left and right, which fold its rows: outside a tree
      // (moveInTree) they step through the photos.
      // not in the list's onKeyPress, which got them before a field in it
      // nor of a list in a popover
      if event.window === model.window, let step = [123: -1, 124: 1][event.keyCode], flags.isEmpty {
        model.view?.arrow(step)
        return true
      }
    }
    // a box just moved with the arrow keys is what ⌘Z takes back
    if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z", !(focus is NSText) {
      model.settleCropBox()
    }
    if event.modifierFlags.contains(.command) || !(focus is NSText) {
      updateMenus(for: event.charactersIgnoringModifiers ?? "")
    }
    // after that: Deselect All is in Edit too, whose items are then new ones
    if event.charactersIgnoringModifiers == "d" {
      setDictationKey(focus is NSText || event.modifierFlags.contains(.function))
    }
    return false
  }

  /// a control beside the photos has the focus, and may have a use for the
  /// arrow keys, with Shift or Command too: a slider, a header that folds, a
  /// curve
  static func usesArrows(_ focus: NSResponder?) -> Bool {
    guard let view = focus as? NSView else { return false }
    return !(view is NSCollectionView || view is NSTableView || view is MetalImageView)
  }

  @objc private func menusWillOpen(_ notification: Notification) {
    guard notification.object as? NSMenu === NSApp.mainMenu else { return }
    Self.aimSelectAll(model)
    model.finder.ask(model.selection)
  }
  /// SwiftUI makes the items anew as their menu opens
  @objc private func menuGotItem(_ notification: Notification) {
    guard let menu = notification.object as? NSMenu, let at = notification.userInfo?["NSMenuItemIndex"] as? Int, menu.items.indices.contains(at) else { return }
    Self.aim(menu.items[at], model)
  }

  /// Edit > Select All is the system's, and goes to what has the focus: text
  /// has a use for it. it means the photos everywhere else, but the sidebar's
  /// list would keep it from them
  static func aimSelectAll(_ model: EditorModel) {
    for item in menus.flatMap(\.items) { aim(item, model) }
  }
  private static func aim(_ item: NSMenuItem, _ model: EditorModel) {
    guard item.action == #selector(NSResponder.selectAll) else { return }
    let isForText = model.window?.attachedSheet != nil || model.window?.firstResponder is NSText
    item.target = isForText ? nil : model.selectsAll
  }

  /// Edit > Start Dictation has Globe-D, but AppKit gives it a plain D too,
  /// before View > Detail, which then never got its key
  static func setDictationKey(_ on: Bool) {
    for item in menus.flatMap(\.items) where item.action == Selector(("startDictation:")) {
      item.keyEquivalent = on ? "d" : ""
    }
  }

  /// SwiftUI brings its menu items up to date as their menu opens. until
  /// then R, disabled at launch with no image open, still was with one, and
  /// AppKit played the alert sound for it. only the menus with such an
  /// item: all of them took up to 25 ms. X moves from one item to another as
  /// crop mode starts and ends (ImageCommands), and G with the grid's style
  static func updateMenus(for key: String) {
    let key = key.lowercased()
    guard !key.isEmpty else { return }
    let moves = [PhotoFlag.reject.key, Shortcut.grid.key].map(String.init).contains(key)
    for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? []
    where withSubmenus(menu).contains(where: { $0.items.contains { (moves || !$0.isEnabled) && $0.keyEquivalent.lowercased() == key } }) {
      update(menu)
    }
  }

  /// a submenu's items follow only once the menu it is in has been updated:
  /// by itself, Rating stayed as at launch, off, and its digits beeped
  private static func update(_ menu: NSMenu) {
    menu.delegate?.menuNeedsUpdate?(menu)
    for submenu in menu.items.compactMap(\.submenu) { update(submenu) }
  }

  private static func withSubmenus(_ menu: NSMenu) -> [NSMenu] {
    [menu] + menu.items.compactMap(\.submenu).flatMap(withSubmenus)
  }

  /// the menu bar's menus, and theirs
  static var menus: [NSMenu] { (NSApp.mainMenu?.items.compactMap(\.submenu) ?? []).flatMap(withSubmenus) }

  // the edit is safe once the user turns away from it
  func applicationDidResignActive(_ notification: Notification) { model.autosaveNow() }
  // back from making room on the disk, maybe
  func applicationDidBecomeActive(_ notification: Notification) { model.saveUnsaved() }
  @objc private func windowWillClose(_ notification: Notification) {
    model.autosaveNow()
    // the app ends with its window, which this would outlive
    if notification.object as? NSWindow === model.window { ShortcutsPanel.close() }
  }

  /// the test-only channel, when DARKROOM_AUTOMATION asks for it
  private var automation: Automation?

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // asked already
    guard model.quitAlert == nil else { return .terminateCancel }
    guard let question = QuitQuestion(isExporting: model.export.isInterruptible, card: model.copying.copyingFrom,
                                      isImporting: model.photosImport.isRunning && !model.photosImport.isStopping) else {
      return quit(sender)
    }
    let alert = NSAlert()
    alert.messageText = question.title
    alert.informativeText = question.message
    alert.addButton(withTitle: "Quit When Finished")
    alert.addButton(withTitle: "Quit Now")
    alert.addButton(withTitle: "Cancel")
    model.quitAlert = alert
    // closed, minimized or with a sheet, the window cannot show it
    guard let window = model.window, window.isVisible, !window.isMiniaturized, window.attachedSheet == nil else {
      let answer = alert.runModal()
      model.quitAlert = nil
      if answer == .alertFirstButtonReturn { model.quitWhenFinished() }
      return answer == .alertSecondButtonReturn ? quit(sender) : .terminateCancel
    }
    alert.beginSheetModal(for: window) { [self] answer in
      // now: its window is about to go, and it would stay without it
      alert.window.orderOut(nil)
      model.quitAlert = nil
      if answer == .alertFirstButtonReturn { model.quitWhenFinished() }
      guard answer == .alertSecondButtonReturn else { return sender.reply(toApplicationShouldTerminate: false) }
      if quit(sender) == .terminateNow { sender.reply(toApplicationShouldTerminate: true) }
    }
    return .terminateLater
  }

  // exiting while darktable starts would run its libraries' exit handlers
  // under it: put the window away, and quit once it has started. likewise
  // while the last image's session closes, which saves its edit
  private func quit(_ sender: NSApplication) -> NSApplication.TerminateReply {
    model.endTyping()
    model.finishCrop()
    if !model.starting, !model.isBusyToQuit, model.save() { return .terminateNow }
    // a sheet goes with its window, and the alert before this one is over
    let windows = sender.windows.filter { $0.isVisible && $0.sheetParent == nil }
    for window in windows { window.orderOut(nil) }
    Task {
      await model.waitUntilStarted()
      // before anything is ended for good, so that Cancel leaves all as it is
      guard await mayQuit(windows) else { return sender.reply(toApplicationShouldTerminate: false) }
      for window in sender.windows where window.isVisible { window.orderOut(nil) }
      await model.finishToQuit()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  /// everything is done and saved, or the user gives up what is not
  private func mayQuit(_ windows: [NSWindow]) async -> Bool {
    func show() {
      for window in windows { window.orderFront(nil) }
      // one that was closed too: Cancel goes on in it
      if let window = model.window, !window.isMiniaturized { window.orderFront(nil) }
    }
    let undone = await model.finishCommands()
    if !undone.isEmpty {
      show()
      guard await ask("Not everything was done.", undone.joined(separator: "\n\n"), ["Quit Anyway", "Cancel"]) == "Quit Anyway" else { return false }
    }
    while await !model.saveToQuit() {
      show()
      switch await ask("The latest changes could not be saved.", "The startup disk may be full. If you quit now, these changes will be lost.",
                       ["Try Again", "Quit Anyway", "Cancel"]) {
      case "Try Again": continue
      case "Quit Anyway": return true
      default: return false
      }
    }
    return true
  }

  /// answers the title of the button
  private func ask(_ title: String, _ message: String, _ buttons: [String]) async -> String {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    for button in buttons { alert.addButton(withTitle: button).hasDestructiveAction = button == "Quit Anyway" }
    func pressed(_ answer: NSApplication.ModalResponse) -> String {
      let i = answer.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
      return buttons.indices.contains(i) ? buttons[i] : "Cancel"
    }
    model.quitAlert = alert
    defer { model.quitAlert = nil }
    if let window = model.window, window.isVisible, window.attachedSheet == nil { return pressed(await alert.beginSheetModal(for: window)) }
    return pressed(await withCheckedContinuation { answered in
      // not within this task: the main actor's others would wait for the answer
      RunLoop.main.perform(inModes: [.common, .modalPanel]) { MainActor.assumeIsolated { answered.resume(returning: alert.runModal()) } }
    })
  }

  // the session is never released at quit, so its own save on close would
  // not run: edits were lost
  func applicationWillTerminate(_ notification: Notification) {
    model.saveChrome()
    _ = model.save()
  }
}

/// the references to an image's render loop, and the photo before the edit,
/// that the main thread held, handed to a worker that lets them go there: the
/// loop holds the session (LeftPhoto)
private final class Retired: @unchecked Sendable {
  private var loop: RenderLoop?
  private var before: BeforeAfter.Render?

  init(loop: RenderLoop?, before: BeforeAfter.Render?) { (self.loop, self.before) = (loop, before) }

  func release() {
    before = nil
    loop = nil
  }
}

enum Paths {
  // the app runs from the source tree: the engine's data and plugins are
  // in darktable's build directory
  static let repo = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  static let support: URL = {
    let url = URL.applicationSupportDirectory.appending(path: "DarktableApple")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }()
  /// darktable's modules and data: in the app itself where scripts/release put
  /// them, or else as they were built
  static let engine: URL = {
    let own = Bundle.main.bundleURL.appending(path: "Contents/Resources/engine")
    return FileManager.default.fileExists(atPath: own.path) ? own : repo.appending(path: "build")
  }()
}

/// the film data and table an edit names; zeros before the module is used
struct FilmHashes: Hashable, Sendable {
  let pack, table, upsampling: UInt32

  init(_ values: [String: Double]) {
    func hash(_ name: String) -> UInt32 { (values[name] ?? 0).integer(as: UInt32.self) ?? 0 }
    (pack, table, upsampling) = (hash("pack_hash"), hash("lut_hash"), hash("upsampling_hash"))
  }

  init(_ modules: [ModuleInfo]) {
    let fields = modules.first { $0.id == "spektrafilm#0" }?.fields ?? []
    self.init(Dictionary(fields.map { ($0.name, $0.value) }) { a, _ in a })
  }

  /// as the engine has them: it records the data an edit is made with
  init(_ session: EditSession) {
    self.init(Dictionary(uniqueKeysWithValues: ["pack_hash", "lut_hash", "upsampling_hash"].map {
      ($0, session.get(op: "spektrafilm", field: $0) ?? 0)
    }))
  }
}

/// spektrafilm's data as it was read: nil for none
struct FilmData: Sendable { let pack: SpektrafilmPack? }

extension Engine {
  func spektrafilmPack(_ hashes: FilmHashes) -> SpektrafilmPack? {
    spektrafilmPack(pack: hashes.pack, table: hashes.table, upsampling: hashes.upsampling)
  }
}

/// the controls' values, as undo keeps them: per module, in the order of
/// EditorModel.modules, and what goes with them
struct EditorSnapshot {
  struct Module {
    /// the instance, and what the engine said of it then: undo brings back
    /// instances deleted since, renumbered or moved
    var state: ModuleState
    var info: ModuleInfo
    var enabled: Bool
    var fields: [Double]
    var arrays: [Double]
    var texts: [String: String]
  }
  var modules: [Module] = []
  /// per image, the view transforms spektrafilm replaced
  var replaced: [Int: [String]] = [:]
  var negativeBase: Negadoctor.FilmBase.Source?
  /// FilmLevels' curve was being made, and `modules` lacks it
  var makingFilmLevels = false
}

/// what negadoctor measures on an area drawn on the canvas
enum NegativePick: Hashable {
  /// Sample Film Base: the film base
  case filmBase
  /// Auto Adjust: the film base, then the print settings
  case autoAdjust
}

@MainActor @Observable
final class EditorModel {
  /// the pipe's modules, with the values the controls show. edits update
  /// them at once; the engine applies them at its next pass
  private(set) var modules: [ModuleState] = [] { didSet { markFocused() } }
  /// what kind of image is open: some settings apply to some sensors only
  private(set) var image: ImageTraits = []
  /// the modules' order: some settings apply in some places only
  private(set) var pipe: PipeOrder?
  var title = "No image"
  var renderTime: Duration?
  var latency: Duration?
  /// the last thing that went wrong, until something succeeds
  private(set) var error: (title: String, message: String, action: AlertAction?)?
  /// the error is being shown; dismissing it keeps `error`
  var showingError = false
  /// an image is open in the engine
  private(set) var imageOpen = false
  /// it is in the window, and not the grid
  var photoShown: Bool { imageOpen && !gridShown }
  /// the edit leaves the image as it starts (EditSession.atDefaults), as
  /// of the last frame: Reset All Settings has nothing to do
  private(set) var atDefaults = false
  /// counts the images opened
  private(set) var opened = 0
  /// what the inspector shows while a photo opens. half a second: a step
  /// takes a quarter, the rest after a run of them included, and the canvas
  /// lets go of the last photo then too (open(_:name:marks:))
  let hold = PanelHold(delay: openingPause)
  /// for test scripts: the skeleton stands in the shown pane's place
  @ObservationIgnored var skeletonShown = false
  private static let openingPause = Duration.milliseconds(500)
  /// what an export can be converted to, from darktable's list
  private(set) var outputProfiles: [ColorProfile] = []
  /// colorin's working profiles, from darktable's list
  private(set) var workProfiles: [ColorProfile] = []
  /// colorin's input profiles for the open image
  private(set) var inputProfiles: [ColorProfile] = []

  func profiles(for slot: ProfileSlot) -> [ColorProfile] {
    switch slot {
    case .input: inputProfiles
    case .work: workProfiles
    case .export: outputProfiles
    }
  }
  /// white balance's data for the open image: its camera's multipliers,
  /// presets and matrix
  private(set) var whiteBalance: WhiteBalance?
  /// the multipliers last set by hand, which white balance's Custom
  /// brings back (temperature.c mod_coeff). the image's at first
  @ObservationIgnored var customWhiteBalance: [Double] = []
  /// the temperature and tint last set, and the multipliers they gave.
  /// shown while the multipliers are still those: around 4000 K two
  /// temperatures give the same multipliers, and the one dragged to stays
  @ObservationIgnored private var lastTemperature: (temperature: Double, tint: Double, coefficients: [Double])?

  /// a temperature and tint set by hand, and the multipliers they gave
  func setTemperature(_ temperature: Double, tint: Double, coefficients: [Double]) {
    lastTemperature = (temperature, tint, coefficients)
    customWhiteBalance = coefficients
  }

  /// the temperature and tint multipliers stand for: the ones last set,
  /// if they gave these, or else darktable's conversion. it takes tens of
  /// microseconds
  func temperatureAndTint(of coefficients: [Double], in wb: WhiteBalance) -> (Double, Double) {
    if let last = lastTemperature,
       zip(last.coefficients.prefix(3), coefficients.prefix(3)).allSatisfy({ $0 == $1 }) {
      return (last.temperature, last.tint)
    }
    let converted = wb.temperature(of: coefficients)
    return (converted.temperature, converted.tint)
  }

  /// spektrafilm's data pack for the open edit, nil until it is read
  private(set) var film: SpektrafilmPack?
  /// a download of it
  private(set) var filmDownload: Engine.DownloadState = .idle
  /// the open panel is showing, for files and folders, or for a folder to add
  enum Choosing: Equatable {
    case files, folder
    /// a photo, or a folder of the sidebar, and where it was
    case missing(Int, String), missingFolder(String)
  }
  var importing = false
  private(set) var choosing = Choosing.files
  func choose(_ what: Choosing) {
    choosing = what
    importing = true
  }
  /// files and folders on their way into the library
  let adding = PhotoAdding()
  let notifications = Notifications()
  let pasting = SettingsPasting()
  /// photos on their way to the Trash, out of the library, or back
  let removing = PhotoRemoving(trash: .of(ProcessInfo.processInfo.environment, home: NSHomeDirectory()))
  let albums = PhotoAlbums()
  /// the sidebar's folders, as the user adds and removes them
  let folderRows: FolderRows
  /// what is new in them on its way into the library
  let newPhotos: NewPhotos
  /// missing photos on their way to their files
  let locating: PhotoLocating
  /// the sections of the sidebar that are not collapsed
  var openSections = SidebarSection.open()
  /// an album is being given a name in the sidebar
  var naming: AlbumNaming?
  /// photos on a card, that the sheet asks about
  var card: CardOffer?
  /// a card on its way to the Mac
  let copying: CardCopying
  let photosGate = Photos.of(ProcessInfo.processInfo.environment, home: NSHomeDirectory())
  /// photos being chosen in Photos, and where they are to go
  var photosOffer: PhotosOffer?
  @ObservationIgnored private(set) lazy var photosImport = PhotosImporting(from: photosGate, in: Paths.support)
  /// Edit > Find asked for the inspector's search field; it takes the
  /// keyboard focus and clears this
  var findRequested = false
  /// Edit > Find waits for the inspector to start sliding in (find)
  @ObservationIgnored private var findWhenShown = false
  /// the inspector's search field, while it is in the window
  @ObservationIgnored weak var searchField: PanelSearchField?

  /// Edit > Find: the search field takes the keyboard focus before this
  /// returns, so that keys typed straight after ⌘F reach it. through
  /// findRequested, the next SwiftUI update, they reached the canvas when
  /// typed quickly. the field is in Modules, which any other mode gives way
  /// to first, crop as with Done; a hidden inspector is shown, and its
  /// field takes the focus when it appears
  func find() {
    let wasShown = chrome.inspectorPresented
    changeChrome { $0.revealSearch() }
    if !inspectorPresented {
      // not sliding in yet: one still sliding out would take the focus out
      // with it
      findWhenShown = true
    } else if wasShown, let field = searchField, field.window != nil, !field.isHiddenOrHasHiddenAncestor {
      field.takeFocus()
    } else {
      findRequested = true
    }
  }
  /// the inspector's search and open modules
  let inspector = InspectorState()
  /// the focused module (FocusedModule.swift): at a launch the one that
  /// starts open
  var focus = ModuleFocus(id: "exposure#0") {
    didSet { if focus.id != oldValue.id { markFocused() } }
  }
  /// the instance being renamed, its sheet up, and the name typed so far
  var renaming: ModuleState?
  var newName = ""
  /// Adjust's histogram, and the line under it
  let histogram = HistogramModel()
  private(set) var exposure = ExposureInfo()
  /// what the Info pane shows of the open image, and edits
  let details = PhotoDetails()
  /// its stars, flag and color label
  let marks = CurrentMarks()
  /// of the context menu that is open, or was last
  @ObservationIgnored var menuWatch: PhotoMenuWatch?
  /// the photos being dragged. not observed: nothing in the window changes with it
  @ObservationIgnored var dragged: [Int]?
  /// Show in Finder
  let finder = FinderFiles { NSWorkspace.shared.activateFileViewerSelecting($0) }
  /// the marks can be changed now: not in crop mode, where X is the crop's
  var canMark: Bool { marks.image != nil && (!cropping || gridShown) }
  /// from a menu item, which may not be up to date (updateMenus). `only` as in
  /// `targets`
  func mark(_ only: Int? = nil, _ change: (CurrentMarks) -> Void) { if only.map(isTarget) ?? canMark { change(marks) } }

  /// Image > Auto-Advance: a pick or a reject goes on to the next photo
  static let autoAdvanceKey = "autoAdvance"

  /// a flag's key or menu item. while an area is to be drawn on the photo it
  /// stays in the window, as with the arrow keys
  func flag(_ flag: PhotoFlag, _ only: Int? = nil) {
    if let only { return mark(only) { $0.set(flag, only: only) } }
    guard canMark else { return }
    // several stay selected
    let advance = picking == nil && selection.photos.count == 1 && UserDefaults.standard.object(forKey: Self.autoAdvanceKey) as? Bool ?? true
    marks.cull(flag, advance: advance, next: { library.list.photo(from: selection.current, by: 1) }) { next in
      if gridShown { return selectInGrid(next.id) }
      direction = 1
      open(next)
    }
  }

  func showHistogram(_ shown: Bool) {
    // the frames on the canvas are the last image's until its first
    histogram.setShown(shown, frames: framesArrived > 0 ? view?.frames ?? [] : [])
  }

  /// what the window shows around the image: the inspector's modes, and
  /// the View menu's Hide Interface
  private(set) var chrome = atLaunch
  /// the grid, but for an image to open (ContentView)
  private static let atLaunch = ChromeVisibility.load(grid: ProcessInfo.processInfo.environment["DARKROOM_OPEN"] == nil)
  /// what the views read, apart: a view that reads only one is not
  /// updated when another changes
  private(set) var inspectorPresented = false
  private(set) var sidebarPresented = atLaunch.sidebarPresented
  private(set) var filmstripShown = atLaunch.filmstripShown
  private(set) var gridShown = atLaunch.grid
  private(set) var filmstripHeight = FilmstripLayout(height: UserDefaults.standard.object(forKey: FilmstripLayout.heightKey) as? Double
                                                       ?? FilmstripLayout.standard).height
  @ObservationIgnored weak var filmstrip: FilmstripView?
  private(set) var pane = atLaunch.pane
  private(set) var interfaceHidden = false
  private(set) var barShown = true
  /// the bottom bar. the marks are the library's: a photo whose file is gone
  /// has them too
  var showsBar: Bool { barShown && (gridShown || imageOpen || problem != nil) }
  /// File > Export, and an export running
  let export = ExportModel()
  /// File > Export and the item after it, which needs a preset too
  var canExport: Bool {
    (gridShown ? hasSelection : photoShown || severalSelected != nil) && !export.running && !export.showingSheet
  }
  /// darktable is starting on a worker. the window is up meanwhile, and
  /// an image asked for opens once it has started
  private(set) var starting = true
  /// an image being opened
  private(set) var busy: String?

  private var engine: Task<Engine?, Never>?
  /// per image, the view transforms spektrafilm replaced, for turning it
  /// off to bring back. from the edit's history as it opens
  private var replacedTransforms: [Int: [String]] = [:]
  /// spektrafilm was on when the image opened: its edit keeps its film
  private var filmInUseAtOpen = false
  /// spektrafilm went on before its data pack was there, so the view
  /// transforms stayed on: the pack arriving switches them off
  private var filmSwitchWaiting = false
  /// how the launch went: when the window, darktable and the first frame
  /// came, and how the main thread kept up meanwhile
  @ObservationIgnored let launch = LaunchTiming()
  /// nil while OpenCL starts; renders use the CPU until then
  private(set) var gpu: Bool?
  /// what the Adjust panel shows, apart from the settings it is worked out
  /// from (AdjustPanel.swift). made in start(): made while a view is drawn,
  /// the view would watch those settings itself. it follows out of sight
  /// too: Adjust is then as it should be when it is switched to. working it
  /// out takes 0.8 ms, too much of a display frame for each tick of a drag
  @ObservationIgnored private(set) lazy var adjustLayout = Derived(every: .milliseconds(50)) { [weak self] in
    self?.adjustEntries() ?? [:]
  }

  /// the modules the list is made of: it is worked out again only when one
  /// comes, goes or moves, not for every photo and edit
  @ObservationIgnored private(set) lazy var moduleCandidates = Derived { [weak self] in
    self.map(InspectorState.candidates) ?? []
  }
  /// both, as a photo or its film's data came. the pane shown has it at once
  /// and whole; what the other needs made waits for a frame of its own
  private func refreshPanes() {
    if pane == .modules { moduleCandidates.refresh() } else { moduleCandidates.refresh(after: Self.unseen) }
    if pane == .modules { adjustLayout.refresh(after: Self.unseen) } else { adjustLayout.refresh() }
  }
  private static let unseen = Duration.milliseconds(50)

  // no side effects in init: SwiftUI evaluates a @State initial value each
  // time it re-creates the view and keeps only the first, so work started
  // here ran twice (two OpenCL starts at once corrupted Apple's compiler)
  init() {
    let saved = SavedFolders(in: Paths.support)
    (folderRows, newPhotos, copying, locating) = (FolderRows(saved), NewPhotos(saved), CardCopying(saved), PhotoLocating(saved))
  }

  /// start darktable, once, on a worker: about 1.7 s, while the window
  /// comes up. the app delegate calls it as the app launches
  func start() {
    guard engine == nil else { return }
    _ = adjustLayout
    _ = moduleCandidates
    export.gate = photosGate
    export.saved = folderRows.saved
    export.engine = { [weak self] in await self?.engine?.value }
    export.selected = { [weak self] in
      guard let self else { return ([], nil) }
      return (library.list.inOrder(selection.photos), gridShown ? selection.current : photo)
    }
    export.save = { [weak self] in await self?.saveForExport($0) ?? false }
    engine = Task {
      // the environment and locale are set here, on the main thread;
      // dt_init then runs on a worker. OpenCL, the slow part on a first
      // launch, starts after
      var engine: Engine?, inUse: LibraryInUse?
      do {
        engine = try await Engine.start(
          root: Paths.engine.path,
          configDirectory: Paths.support.path,
          library: Paths.support.appending(path: "library.db").path)
      } catch { inUse = error as? LibraryInUse }
      starting = false
      launch.engine = LaunchTiming.sinceLaunch()
      if engine == nil || !openRequested { launch.finish() }
      if let inUse {
        fail(inUse)
      } else if engine == nil {
        fail("darktable could not start.",
             "Check that darktable is built in \(Paths.engine.path).")
      }
      if let engine {
        // before the photo a launch may open
        await Task.detached { [saved = folderRows.saved] in saved.begin() }.value
        openLibrary()
        outputProfiles = engine.outputProfiles()
        Task { workProfiles = await Task.detached { engine.workProfiles() }.value }
        Task {
          gpu = await engine.startOpenCLAsync()
          launch.openCL = LaunchTiming.sinceLaunch()
        }
      }
      return engine
    }
  }

  private(set) var framesPresented = 0
  /// frames the engine rendered of the open image and the canvas took,
  /// whether or not the display showed them: a window that is covered or
  /// on another Space presents nothing
  @ObservationIgnored private(set) var framesArrived = 0
  @ObservationIgnored private var lastFrameGeneration: UInt64 = 0
  /// the curve modules' input histograms by module id, drawn behind their
  /// curves: read after the full-resolution passes that change them
  private(set) var curveHistograms: [String: CurveHistogram] = [:]
  /// the engine's histogram serial they were read at
  @ObservationIgnored private var histogramSerial: UInt64 = 0
  @ObservationIgnored private var readingHistograms = false
  /// while a benchmark runs
  @ObservationIgnored var measurements: Measurements?
  private var session: EditSession?
  private var loop: RenderLoop?
  /// the open image's, of the edit
  @ObservationIgnored private var live: LiveHistogram?
  /// the photo without the edit, on the canvas instead of it
  let before = BeforeAfter()
  /// the window's, for Edit > Undo and Redo
  @ObservationIgnored weak var undoManager: UndoManager? {
    didSet {
      undo?.undoManager = undoManager
      details.undoManager = undoManager
      marks.undoManager = undoManager
      removing.undoManager = undoManager
      locating.undoManager = undoManager
      pasting.undoManager = undoManager
      albums.undoManager = undoManager
      folderRows.undoManager = undoManager
    }
  }
  /// each edit of the open image as a step of undo
  @ObservationIgnored private var undo: EditUndo<EditorSnapshot>?
  private(set) weak var view: MetalImageView?
  // when each queued generation was asked for, to measure edit-to-photon
  private var edits: [(generation: UInt64, at: ContinuousClock.Instant)] = []

  func attach(_ view: MetalImageView) {
    self.view = view
    view.onMenu = { [weak self] in self?.menu(of: nil) }
    view.onPixelSize = { [weak self] size, zoom in
      let change: (EditSession) -> Void = { session in
        session.setViewport(width: Int(size.width), height: Int(size.height))
        if let zoom { session.setZoom(zoom) }
      }
      if let session = self?.session { change(session) }
      // the picture on the canvas is sharper than a draft
      self?.kickShown(sharp: true, change)
    }
    view.onArrow = { [weak self] step in self?.step(by: step) }
    view.onPhotosKey = { [weak self] event in self?.gridShown == true ? self?.grid?.take(event) == true : self?.extendSelection(event) == true }
    view.onPresented = { [weak self] generation in self?.presented(generation) }
    // only the latest view is rendered: a request replaces one the engine
    // has not started on
    view.onZoom = { [weak self] request in
      self?.session?.setZoom(request)
      self?.kickShown { $0.setZoom(request) }
    }
    view.onPick = { [weak self] area in self?.picked(area) }
    view.onCancelPick = { [weak self] in self?.cancelPick() }
    view.onPickWhole = { [weak self] in self?.pickWholeImage() }
    view.onEscape = { [weak self] in self?.escapeInterface() ?? false }
    view.onEndCrop = { [weak self] done in self?.endCrop(done: done) }
    view.onCropBox = { [weak self] box in self?.commitCropBox(box) }
    view.cropRatio = { [weak self] size in self?.cropRatio(for: size) }
    view.cropAligners = { [weak self] in self?.cropAligners ?? (0, 0) }
    view.cropGuide = cropGuide
    view.onCropKey = { [weak self] key in
      switch key {
      case .nextGuide: self?.cycleCropGuide()
      case .swapOrientation: self?.swapCropOrientation()
      }
    }
    view.onStraighten = { [weak self] a, b, shortest in self?.straighten(from: a, to: b, shortest: shortest) }
    view.straightenAngle = { [weak self] a, b, shortest in
      guard let self, let by = Straighten.levelling(from: a, to: b, shortest: shortest) else { return nil }
      return (cropAngle + by).held(to: Straighten.range)
    }
    view.onStraightenDone = { [weak self] in
      if self?.straightening == true { self?.straightening = false }
    }
    // from the first drawing of a test run on: Automation, placements
    if getenv("DARKROOM_AUTOMATION") != nil {
      view.placements = []
      view.photo = { [weak self] in self?.photo }
    }
    view.onFirstDraw = { [weak self] isPreview in self?.note(isPreview ? \.preview : \.sharp) }
    view.onZoomState = { [weak self] state in
      if self?.zoomState != state { self?.zoomState = state }
    }
  }

  /// the canvas shows another part or size: what is on it renders again,
  /// the edit or the photo before it (`change`). the edit follows as it
  /// comes back
  private func kickShown(sharp: Bool = false, _ change: (EditSession) -> Void) {
    if before.shown { return before.kick(change) }
    if session != nil {
      // the size may be the one it had: no frame comes then
      let settled = settled
      setCanvasBusy(!settled)
      if settled { prepareNext() }
    }
    if sharp { loop?.renderSharpNext() } else { loop?.kick() }
  }

  /// what the bottom bar and View > Zoom In and the others show and can do
  private(set) var zoomState = ZoomState()
  var canZoomIn: Bool { zoomState.canZoomIn && !gridShown }
  /// Zoom to Fit too
  var canZoomOut: Bool { zoomState.canZoomOut && !gridShown }
  var canZoomToActual: Bool { zoomState.hasImage && !zoomState.isActualSize && !gridShown }

  func zoomIn() { view?.zoomIn() }
  func zoomOut() { view?.zoomOut() }
  func zoomToFit() { view?.zoomToFit() }
  func actualSize() { view?.actualSize() }
  func zoom(toStop stop: Double) { view?.zoom(toStop: stop) }

  /// not in crop mode, which shows the photo uncropped, nor while an area
  /// is to be drawn on the edit
  var canShowBefore: Bool { photoShown && busy == nil && !cropping && picking == nil }

  /// the bar's button, \\ and View > Before/After. the edit goes on as it
  /// is, and an edit made meanwhile shows the edit again
  func toggleBefore() {
    if before.shown { return showEdit() }
    guard canShowBefore, let session, let view else { return }
    before.show(of: session, on: view, histogram: histogram)
  }

  /// back from the photo before the edit, if it is shown. `editing`: a
  /// change asks for the frame itself
  private func showEdit(editing: Bool = false) {
    guard before.shown, let view else { return }
    before.end(on: view)
    if let live {
      histogram.follow(live)
      for frame in view.frames { frame.count(in: live) }
    }
    // where the canvas was moved meanwhile
    if !editing, let session, lastFrameGeneration < session.generation { loop?.renderSharpNext() }
  }

  /// a mode's button, key or menu item: switches it on, or off to Preview
  func press(_ mode: InspectorMode) {
    guard mode != .crop || canCrop else { return }
    let isGrid = gridShown
    if isGrid {
      openInGrid(nil)
      // nothing is selected
      guard !gridShown else { return }
      if mode != .crop { return changeChrome { $0.reveal(mode) } }
    }
    if mode == .crop, session == nil {
      cropsOnceOpen = isGrid || !cropsOnceOpen
      return
    }
    changeChrome { $0.press(mode) }
  }
  /// what a search found is in this mode
  func reveal(_ mode: InspectorMode) { changeChrome { $0.reveal(mode) } }
  func toggleInspector() { changeChrome { $0.toggleInspector() } }
  func toggleInterface() {
    if gridShown {
      openInGrid(nil)
      guard !gridShown, !chrome.allHidden else { return }
    }
    changeChrome { $0.toggleAll() }
  }
  /// Esc on the canvas: false when nothing was hidden
  func escapeInterface() -> Bool {
    var c = chrome
    guard c.escape() else { return false }
    changeChrome { $0 = c }
    return true
  }

  func toggleFilmstrip() { changeChrome { $0.setFilmstrip(!$0.filmstripShown) } }

  /// how often the filmstrip slid (slideFilmstrip)
  private(set) var filmstripSlides = 0

  /// in withMotion. with changes made before it still pending, SwiftUI
  /// brings the views up to date from within the first one here, before it is
  /// stored: a view that then reads it has the old value, and never hears of
  /// the new one. so the first is one the panel can miss
  private func slideFilmstrip() {
    guard filmstripShown != chrome.filmstripShown else { return }
    filmstripSlides += 1
    filmstripShown = chrome.filmstripShown
    if filmstripShown { filmstrip?.willShow() } else { filmstrip?.hidden() }
  }

  enum StripDrag { case began, moved(up: Double), ended }
  @ObservationIgnored private var stripDrag: Double?

  /// the filmstrip's edge dragged: well past its smallest height it closes,
  /// and opens again on the way back
  func filmstripDrag(_ drag: StripDrag) {
    switch drag {
    case .began:
      stripDrag = filmstripHeight
      view?.holdsSize = true
    case .moved(let up):
      guard let from = stripDrag else { return }
      let (height, isShown) = FilmstripLayout.dragged(from: from, up: up)
      if filmstripHeight != height { filmstripHeight = height }
      if chrome.filmstrip != isShown { changeChrome { $0.setFilmstrip(isShown) } }
    case .ended:
      stripDrag = nil
      view?.holdsSize = false
      UserDefaults.standard.set(filmstripHeight, forKey: FilmstripLayout.heightKey)
    }
  }

  func toggleSidebar() { changeChrome { $0.setSidebar(!$0.sidebarPresented) } }
  @ObservationIgnored private var sidebarSlide = InspectorSlide()

  /// as slideInspector(), and SwiftUI drops a change made during a slide of
  /// this too
  private func slideSidebar() {
    guard sidebarPresented != chrome.sidebarPresented, sidebarSlide.start() else { return }
    if !chrome.sidebarPresented { view?.takeFocusFromSidebar() }
    withMotion { sidebarPresented = chrome.sidebarPresented }
  }

  /// as setInspector(_:): by the toolbar's button, or its edge dragged
  func setSidebar(_ shown: Bool) {
    if sidebarSlide.ended(shown: shown, going: sidebarPresented) {
      if shown != chrome.sidebarPresented { Task { slideSidebar() } }
      return
    }
    guard shown != chrome.sidebarPresented else { return }
    if !shown { view?.takeFocusFromSidebar() }
    sidebarPresented = shown
    changeChrome { $0.setSidebar(shown) }
  }

  @ObservationIgnored private var slide = InspectorSlide()

  /// slides the inspector to what `chrome` says; during a slide, once that
  /// has ended (setInspector)
  private func slideInspector() {
    guard inspectorPresented != chrome.inspectorPresented, slide.start() else { return }
    withMotion { inspectorPresented = chrome.inspectorPresented }
    if inspectorPresented { paneMoved() }
    if inspectorPresented, findWhenShown { findRequested = true }
    findWhenShown = false
  }

  /// the inspector, closed or opened by its own means: it animates itself.
  /// or the end of a slide of ours
  func setInspector(_ shown: Bool) {
    if slide.ended(shown: shown, going: inspectorPresented) {
      // asked for since
      if shown != chrome.inspectorPresented { Task { slideInspector() } }
      return
    }
    guard shown != chrome.inspectorPresented else { return }
    // there already: nothing is left to slide
    inspectorPresented = shown
    changeChrome { $0.setInspector(shown) }
  }

  // animated as the system shows and hides an inspector, with the canvas
  // resizing beside it: CanvasZoom keeps the image fitted, or the point at
  // its center, at every step. crop mode starts and ends with its mode;
  // `keepCrop`: as Done ends it, not as Cancel
  private func changeChrome(keepCrop: Bool = true, _ change: (inout ChromeVisibility) -> Void) {
    var c = chrome
    change(&c)
    guard c != chrome else { return }
    let interface = interfaceHidden != c.interfaceHidden
    func swap() {
      chrome = c
      if gridShown != c.grid { showsGrid(c.grid) }
      if barShown != c.barShown, !interface { barShown = c.barShown }
      if c.mode == .crop, !cropping { beginCrop() }
      if c.mode != .crop, cropping { leaveCrop(done: keepCrop) }
      if pane != c.pane {
        // typing goes on in no field that is out of sight
        if window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
        details.commit()
        pane = c.pane
        paneMoved()
      }
    }
    // in the slide's own animation when there is one: a change left
    // pending before it laid the window out twice, ~12 ms more. the panes
    // themselves do not animate (Aside). but crop mode's start, with its
    // prompt and overlays, goes before the slide, and so does another pane
    let entersCrop = c.mode == .crop && !cropping
    let goesFirst = entersCrop || c.inspectorPresented && !inspectorPresented && pane != c.pane
    if !interface, !goesFirst, c.inspectorPresented != inspectorPresented {
      withMotion { swap() }
    } else {
      swap()
    }
    chromeSave.after { [weak self] in self?.chrome.save() }
    if !interface, filmstripShown != c.filmstripShown { withMotion { slideFilmstrip() } }
    if interface { withMotion { showInterface(!c.interfaceHidden) } }
    if !c.inspectorPresented { findWhenShown = false }
    guard interface || goesFirst else {
      slideSidebar()
      return slideInspector()
    }
    // a few frames after the rest: in one update the two stalled the main
    // thread 50-70 ms, each alone 30-45
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(30))
      slideSidebar()
      slideInspector()
    }
  }

  /// the last mode but crop, stored once the inspector has slid and
  /// its rows are in: UserDefaults tells every view that reads a default,
  /// about 7 ms more of the frame that shows it
  @ObservationIgnored private let chromeSave = DelayedWork(delay: 1)

  /// stores it now if it is still to be stored, as when the app quits
  func saveChrome() { chromeSave.now() }

  private func showInterface(_ shown: Bool) {
    interfaceHidden = !shown
    notifications.isHidden = !shown
    slideFilmstrip()
    barShown = chrome.barShown
    marks.tellsChanges = !shown
    marks.tellSelected()
    view?.interfaceHidden = !shown
    showTitleBar(shown)
  }

  // the image alone: the toolbar goes, and the title bar turns into canvas,
  // its title and buttons hidden. through AppKit: SwiftUI's
  // .toolbar(.hidden, for: .windowToolbar) rebuilt the window's toolbar
  // each time, a 20-53 ms stall on the main thread
  private func showTitleBar(_ shown: Bool) {
    guard let window else { return }
    window.toolbar?.isVisible = shown
    window.titleVisibility = shown ? .visible : .hidden
    window.titlebarAppearsTransparent = !shown
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      window.standardWindowButton(button)?.isHidden = !shown
    }
  }

  /// wait for darktable to have started, or failed to
  func waitUntilStarted() async {
    _ = await engine?.value
  }

  /// the photos left, their sessions closing on a worker: closing saves an
  /// edit to the library and the sidecar, and waits for a render pass in
  /// progress, on the main thread 3-4 ms of a switch's own frame at best
  @ObservationIgnored private let closings = ClosingPhotos()

  private func close(_ left: LeftPhoto, _ retired: Retired? = nil, of photo: Int, autosave: Autosave? = nil, crop: Task<Void, Never>? = nil,
                     edited: Bool = false, frame: MTLTexture? = nil) {
    closings.add(photo, left) { [weak self] in
      await crop?.value
      await autosave?.stop()
      await self?.pasting.settled(photo)
      if let retired { await Task.detached(priority: .userInitiated) { retired.release() }.value }
    } saved: { [weak self] in
      await self?.saved(photo, edited: edited, frame: frame)
    }
  }

  /// the library has the edit of a photo that was left
  private func saved(_ photo: Int, edited: Bool = true, frame: MTLTexture? = nil) async {
    if edited {
      await measured(photo)
      thumbnails.changed(photo)
    }
    previews?.saved(photo, frame: frame)
  }

  /// what the library does not take is told once, kept, and tried again
  private func followSaves() {
    let unsaved = notifications.line()
    func tell() {
      unsaved.ended(.init("The latest changes could not be saved. The startup disk may be full. They’re kept until you quit.", isProblem: true, offers: [
        .init("Try Again", applies: { [closings] in closings.isFailing }) { [closings] in
          unsaved.withdraw()
          Task {
            await closings.saveAgain()
            if closings.isFailing { tell() }
          }
        },
      ]))
    }
    closings.onTrouble = { [weak self] isFailing in
      if isFailing { return tell() }
      unsaved.withdraw()
      // the list shows such marks by itself until then
      self?.library.gave([:])
    }
    closings.onSaved = { [weak self] in await self?.saved($0) }
    closings.saveOthers = { [weak self] in
      guard let self else { return }
      if closings.isFailing(.marks) { await marks.flushed() }
      guard let photo else { return }
      if closings.isFailing(.texts(photo)) { _ = await details.flushed() }
      if let session, session.libraryID == photo, closings.isFailing(.edit(photo)) { await saveEdit(session) }
    }
    marks.tell { [closings] in closings.tried(.marks, isInLibrary: $0) }
  }

  /// tries again what the library did not take
  func saveUnsaved() { if closings.isFailing { Task { await closings.saveAgain() } } }

  /// writes the texts and tags of a photo that opens
  private func writer(for session: EditSession) -> MetadataWriter {
    let writer = MetadataWriter(session: session), photo = session.libraryID
    writer.tell { [closings] in closings.tried(.texts(photo), isInLibrary: $0) }
    return writer
  }

  /// asks whether to quit (AppDelegate)
  @ObservationIgnored var quitAlert: NSAlert?
  /// the app quits once these are done
  private(set) var quitting: Task<Void, Never>?

  /// what quitting would end goes on, and the app quits after it, unless
  /// something went wrong, which the user would not hear of
  func quitWhenFinished() {
    quitting?.cancel()
    let (exports, copies, imports) = (export.isInterruptible, copying.isRunning, photosImport.isRunning)
    quitting = Task { [self] in
      while export.running || copying.isRunning || photosImport.isRunning {
        await copying.finished()
        await photosImport.finished()
        await export.finished()
      }
      guard !Task.isCancelled else { return }
      quitting = nil
      let wentWell = (!exports || export.phase.endedWell) && (!copies || copying.phase.endedWell) && (!imports || photosImport.phase.endedWell)
      if wentWell { AppDelegate.terminate() }
    }
    notifications.post(.init("Darkroom will quit when it’s finished.", offers: [
      .init("Don’t Quit", applies: { [weak self] in self?.quitting != nil }) { [weak self] in
        self?.quitting?.cancel()
        self?.quitting = nil
      },
    ]))
  }

  /// what quitting waits for after the photos' own, in this order
  private var workToQuit: [(isRunning: Bool, finished: () async -> Void)] {
    [(removing.isRunning, removing.finished), (locating.isRunning, locating.finished), (pasting.isRunning, pasting.finished), (albums.isRunning, albums.finished),
     (folderRows.isRunning, folderRows.finished), (newPhotos.isRunning, newPhotos.finished), (adding.isRunning, adding.finished), (copying.isRunning, copying.finished),
     (photosImport.isRunning, photosImport.finished), (export.running, export.finished)]
  }

  /// something of a photo is still to be saved, or to be opened
  var isBusyToQuit: Bool {
    !closings.isEmpty || marks.isWriting || workToQuit.contains(where: \.isRunning) || opening || (cropping && cropCommit != nil)
  }

  /// what was asked for before quitting is done first: each is whole by itself.
  /// answers what went wrong, which no one would see with the windows gone
  func finishCommands() async -> [String] {
    let (removes, pastes, changesAlbums) = (removing.isRunning, pasting.isRunning, albums.isRunning)
    for finished in [removing.finished, locating.finished, pasting.finished, albums.finished] { await finished() }
    var undone: [String] = []
    if removes, let trouble = removing.trouble { undone.append(trouble.summary) }
    if pastes, let trouble = pasting.trouble, trouble.hasUnpasted {
      // of several, the summary gives no reason
      let reason = trouble.failures.count > 1 ? trouble.failures.first.map { " " + $0.reason } ?? "" : ""
      undone.append("Paste Edit Settings: " + trouble.summary + reason)
    }
    // of sidecars alone it is not asked
    if changesAlbums, albums.unsaved.isEmpty, let trouble = albums.trouble { undone.append(trouble) }
    return undone
  }

  /// everything done so far is tried once more: false if the library does not
  /// take it. a crop goes on as it stands, as with Done
  func saveToQuit() async -> Bool {
    await cropCommit?.value
    let areTextsIn = await details.finished(), areMarksIn = await marks.flushed(), areLeftIn = await closings.closed()
    guard areTextsIn, areMarksIn, areLeftIn else { return false }
    guard let session else { return true }
    return await Task.detached(priority: .userInitiated) { session.saveToLibrary() }.value
  }

  /// what quitting waits for. photos, marks and commands were seen to before
  /// (finishCommands(), saveToQuit()): of those nothing new is left to fail
  func finishToQuit() async {
    opens.cancel()
    // what was added or copied stays, and the rest of a folder follows some day
    isQuitting = true
    newPhotos.stop()
    adding.cancel()
    copying.cancel()
    photosImport.cancel()
    export.cancel()
    // ends the one being made
    previews?.isCanvasBusy = true
    await cropCommit?.value
    await opens.finished()
    await closings.closed()
    // many at once take a while: about 1 ms each
    await marks.flushed()
    // all that was asked for: each is whole by itself
    for work in workToQuit { await work.finished() }
  }

  /// the arrow keys move the crop's box ahead of the engine
  func finishCrop() {
    guard cropping else { return }
    view?.finishCrop()
    if angleDrag != nil {
      angleDragging(false)
      dragging(false)
    }
  }

  @ObservationIgnored private var isQuitting = false

  /// an image was asked for during the launch: it ends once that is on
  /// screen
  @ObservationIgnored private var openRequested = false
  /// opens asked for, one at a time: the last asked for is the one shown.
  /// two at once could both finish, the earlier last
  @ObservationIgnored private let opens = OpenQueue()
  /// the engine opens one
  @ObservationIgnored private var opening = false

  // MARK: the library's photos

  /// the sidebar's lists and folders, and the photos of the one chosen: what
  /// the filmstrip shows and the window steps through
  @ObservationIgnored private(set) lazy var library = LibraryBrowser(folderRows.saved)
  /// the photo in the window, from the moment it is asked for: its session
  /// comes later
  private(set) var photo: Int? {
    didSet { filmstrip?.photoChanged() }
  }
  /// why it cannot be opened; .present for a file that is no photo
  private(set) var problem: FileState?

  @ObservationIgnored lazy var thumbnails: ThumbnailQueue = {
    let queue = ThumbnailQueue(directory: Paths.support.appending(path: "thumbnails"))
    queue.onReady = { [weak self] photo in
      if photo == self?.photo { self?.showPreview() }
      self?.filmstrip?.refresh(photo)
      self?.grid?.refresh(photo)
    }
    return queue
  }()
  /// pictures that fill the window, for the photos around the one shown
  @ObservationIgnored lazy var previews: LargePreviews? = {
    guard let device = MTLCreateSystemDefaultDevice(),
          let previews = LargePreviews(directory: Paths.support.appending(path: "previews"), device: device) else { return nil }
    previews.onReady = { [weak self] photo in
      if photo == self?.photo { self?.showPreview() }
    }
    thumbnails.onWorking = { previews.areThumbnailsWorking = $0 }
    return previews
  }()
  /// the large preview on the canvas, or the last one that was
  @ObservationIgnored private var shownLarge: MTLTexture?
  /// the open photo's edit has come to rest
  @ObservationIgnored private var settling: Task<Void, Never>?
  /// what isCanvasBusy of the queues above was set to
  @ObservationIgnored private(set) var canvasBusy = false
  /// which way the photos are stepped through: 1 or -1
  @ObservationIgnored private var direction = 1
  @ObservationIgnored private var lastSwitch: ContinuousClock.Instant?
  /// how large the photos around are in full, read ahead of time
  @ObservationIgnored private var fullSizes: [Int: CGSize] = [:]
  /// the photo being made ready to open, or made ready last
  @ObservationIgnored private var prepared: Int?
  /// a preview is on its way to the canvas, and the image last put there
  @ObservationIgnored private var makingPreview = false
  @ObservationIgnored private var previewed: (photo: Int, image: CGImage)?
  /// of the photos that were in the window: undo can go back to them
  @ObservationIgnored private var names: [Int: String] = [:]
  /// let go of for a moment (readyToLocate())
  @ObservationIgnored private var reopens: Int?
  /// R pressed before the photo was open
  @ObservationIgnored private var cropsOnceOpen = false
  /// something was changed since the photo was opened
  @ObservationIgnored private var editedSinceOpen = false
  /// cropped when it was left: a box on its way to its params still counts
  @ObservationIgnored private weak var leftCropping: EditSession?
  /// for test scripts: how much longer a photo takes to open
  @ObservationIgnored var openingDelay = Duration.zero
  /// for test scripts: how long the last switches took
  @ObservationIgnored var switchTimes: [SwitchTime]?

  struct SwitchTime {
    let photo: Int
    let asked: ContinuousClock.Instant
    var preview, opened, sharp: Duration?
    /// a picture that fills the window, and whether it is darktable's render
    var large: Duration?
    var largeIsRender = false
    /// of the main thread: leaving the last photo, and taking this one's
    /// session
    var leaving, taking: Duration?
  }

  private func note(_ what: WritableKeyPath<SwitchTime, Duration?>) {
    guard let last = switchTimes?.last, last.photo == photo, last[keyPath: what] == nil else { return }
    switchTimes![switchTimes!.count - 1][keyPath: what] = .now - last.asked
  }

  /// once darktable has started
  private func openLibrary() {
    followSaves()
    library.marksWritten = { [weak self] in await self?.marks.tried() ?? true }
    library.onChange = { [weak self] change in
      guard let self else { return }
      filmstrip?.listChanged(change)
      if change == .source || change == .photos { followList(change) }
      grid?.listChanged(change)
      if change == .source || change == .photos {
        wantThumbnails()
        measure()
      }
    }
    marks.onChange = { [weak self] in self?.library.gave($0) }
    marks.listed = { [weak self] photo in self?.listed(photo)?.marks }
    marks.goTo = { [weak self] photo in self?.goBack(to: photo) }
    marks.goToAll = { [weak self] in self?.goBack(toAll: $0) }
    removing.prepare = { [weak self] in await self?.readyToRemove($0, $1) ?? [] }
    removing.onLeaving = { [weak self] in self?.leaves($0) }
    removing.onReturning = { [weak self] in self?.spotAtUndo = self?.spot }
    removing.onOut = { [weak self] in await self?.left($0, stayed: $1) }
    removing.onBack = { [weak self] in await self?.cameBack($0, stayed: $1) }
    locating.prepare = { [weak self] in await self?.readyToLocate($0) }
    locating.onChange = { [weak self] in await self?.relocated($0, isBack: $1) }
    albums.onLeaving = { [weak self] in self?.leavesAlbum($0, $1) == true }
    albums.onReturning = { [weak self] in self?.spotAtUndo = self?.spot }
    albums.onChange = { [weak self] in await self?.albumChanged($0, left: $1, isBack: $2) }
    pasting.open = { [weak self] in self?.openEdit($0) }
    pasting.prepare = { [weak self] in await self?.closings.closed($0) ?? true }
    pasting.unsaved = { [weak self] in self?.closings.unsaved($0)?.session }
    pasting.onChange = { [weak self] in await self?.pasted($0) }
    pasting.onReturning = { [weak self] in self?.goBack(toAll: $0) }
    // a folder's disk
    for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
      NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.tryAgain()
          // one folder can be another's now
          Task { await self?.library.load() }
          if name == NSWorkspace.didMountNotification { self?.newPhotos.look() }
        }
      }
    }
    adding.onAdded = { [weak self] _ in self?.listSoon() }
    adding.onFinished = { [weak self] report in
      guard let self else { return }
      if report.isCanceled, !isQuitting {
        folderRows.leaveRest(of: addingFrom)
        newPhotos.look()
      }
      if !adding.isRunning { addingFrom = [] }
      added(report, since: lookingAtStart)
    }
    folderRows.onChange = { [weak self] in await self?.library.load() }
    newPhotos.hold = { [weak self] in
      guard let self else { return }
      for work in [folderRows.finished, adding.finished, folderRows.finished, copying.finished, photosImport.finished, export.finished, removing.finished, locating.finished] {
        await work()
      }
    }
    newPhotos.onAdded = { [weak self] _ in self?.listSoon() }
    newPhotos.onFinished = { [weak self] in self?.found($0) }
    newPhotos.onLocated = { [weak self] in self?.found($0) }
    copying.onAdded = { [weak self] in self?.listSoon() }
    copying.onFinished = { [weak self] in self?.added($0.library, since: self?.lookingAtCopy) }
    photosImport.onAdded = { [weak self] in self?.listSoon() }
    photosImport.onFinished = { [weak self] in self?.added($0.library, since: self?.lookingAtPhotos) }
    tellNotifications()
    tellLocating()
    tellUnclear()
    if let last = LastImport(in: Paths.support) { library.imported(last.source) }
    Task {
      await library.load()
      newPhotos.look()
      let folders = ["thumbnails", "previews"].map { Paths.support.appending(path: $0) }
      Task.detached(priority: .background) { await PhotoLibrary.sweep(pictures: folders) }
    }
  }

  /// a row of the sidebar, by the user: its photos are in the grid, also if a
  /// photo was in the window. once they are listed, as the grid would show the
  /// last ones first, and select among them
  func choose(_ source: PhotoSource) {
    Task {
      await library.choose(source)
      if library.selection == source { showGrid(keepsFocus: true) }
      if let folder = library.folder(source) { newPhotos.look(in: folder.path, asks: true) }
    }
  }

  /// the photo that many places on in the list; nil past its ends
  func photo(by step: Int) -> LibraryPhoto? { library.list.photo(from: photo, by: step) }

  /// to the next photo or the one before. false at the list's end. several
  /// selected are one again
  @discardableResult func step(by step: Int) -> Bool {
    guard let next = photo(by: step) else {
      if let photo { selectOne(photo) }
      return false
    }
    direction = step < 0 ? -1 : 1
    selectOne(next.id)
    open(next)
    return true
  }

  // MARK: the selection

  /// the grid's and the filmstrip's: what is selected in one is in the other.
  /// the marks go to all of them. while the grid does not show, the current
  /// one is the photo in the window
  @ObservationIgnored private(set) var selection = PhotoSelection()
  /// apart: the menus, the toolbar and the bar read only these
  private(set) var hasSelection = false
  /// how many, if more than one
  private(set) var severalSelected: Int?

  /// not in crop mode, whose filmstrip takes no clicks either
  var canSelectAll: Bool { (gridShown || photo != nil && !cropping) && !library.list.photos.isEmpty }
  var canDeselect: Bool { gridShown ? hasSelection : severalSelected != nil && !cropping }

  func selectAll() {
    guard canSelectAll else { return }
    var all = selection
    all.selectAll(of: library.list)
    select(all)
  }

  /// none in the grid; the photo in the window stays selected
  func deselect() {
    guard canDeselect else { return }
    var one = selection
    one.select(gridShown ? nil : photo)
    select(one)
  }

  /// Edit > Select All's target
  @MainActor final class SelectsAll: NSObject, NSMenuItemValidation {
    fileprivate weak var model: EditorModel?
    @objc func selectAll(_ sender: Any?) { model?.selectAll() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { model?.canSelectAll == true }
  }
  @ObservationIgnored private(set) lazy var selectsAll: SelectsAll = {
    let target = SelectsAll()
    target.model = self
    return target
  }()

  /// a photo pressed in the filmstrip. as in Lightroom the one in the window
  /// stays there with Command and Shift, unless it is taken out
  func click(_ clicked: LibraryPhoto, _ flags: NSEvent.ModifierFlags = []) {
    var next = selection
    if flags.contains(.shift) {
      next.extend(to: clicked.id, in: library.list, keepingCurrent: true)
    } else if flags.contains(.command) {
      next.toggle(clicked.id, in: library.list, keepingCurrent: true)
    } else {
      next.select(clicked.id)
      select(next)
      return open(clicked)
    }
    openCurrent(of: next)
  }

  /// Shift or Command and an arrow key: on to the next photo, which is selected
  /// too. false where the key means something else
  func extendSelection(_ event: NSEvent) -> Bool {
    guard let pressed = event.shortcut, Shortcut.extendSelection.contains(pressed) else { return false }
    if gridShown { return grid?.take(event) == true }
    guard photo != nil, !cropping, picking == nil else { return false }
    // up and down have no use, as without a key held
    guard let step = [Shortcut.previousPhoto.key: -1, Shortcut.nextPhoto.key: 1][pressed.key], let to = photo(by: step) else { return true }
    direction = step
    var next = selection
    next.extend(to: to.id, in: library.list)
    openCurrent(of: next)
    return true
  }

  /// selected in the filmstrip: the current one is opened, if it is another
  private func openCurrent(of next: PhotoSelection) {
    select(next)
    if let current = next.current, current != photo, let photo = listed(current) { open(photo) }
  }

  /// what was pressed in the filmstrip is dragged: `last` is selected again, and
  /// its photo opened
  func unclick(to last: PhotoSelection) {
    // else the one pressed stays: there is nothing to go back to
    guard let current = last.current, current == photo || listed(current) != nil else { return }
    openCurrent(of: last)
  }

  private func selectOne(_ photo: Int) {
    var one = selection
    one.select(photo)
    select(one)
  }

  /// a photo is in the window: it is the current one, of several if it is
  /// among them, and the marks are for those
  private func selectOpened() {
    guard let photo else { return }
    if selection.current != photo {
      var next = selection
      next.makeCurrent(photo)
      select(next)
    }
    marks.others = selection.photos
  }

  // MARK: the grid

  @ObservationIgnored weak var grid: GridView?
  /// the grid leaves the focus to the sidebar, whose rows up and down go on
  /// through
  @ObservationIgnored private(set) var gridKeepsFocus = false
  /// the photos that undo of a mark went back to, and may bring into the list
  /// again
  @ObservationIgnored private var selectsOnceListed: [Int] = []

  func listed(_ photo: Int) -> LibraryPhoto? { library.list.place(of: photo).map { library.list.photos[$0] } }

  /// the window's title over the grid
  var sourceTitle: String { library.title(of: library.selection) }

  /// `isReturning`: photos that undo went back to may still come into the list
  func select(_ next: PhotoSelection, isReturning: Bool = false) {
    if !isReturning { selectsOnceListed = [] }
    let last = selection
    guard next != last else { return }
    selection = next
    if hasSelection == next.isEmpty { hasSelection = !next.isEmpty }
    let several = next.photos.count > 1 ? next.photos.count : nil
    if severalSelected != several { severalSelected = several }
    finder.follow(next)
    if gridShown { markSelection() } else if marks.image == next.current { marks.others = next.photos }
    grid?.selectionChanged(from: last)
    filmstrip?.selectionChanged(from: last)
  }

  private func selectReturned() {
    let listed = selectsOnceListed.filter { self.listed($0) != nil || !gridShown && $0 == photo }
    guard let first = listed.first else { return }
    var next = PhotoSelection()
    next.select(listed)
    if !gridShown, let photo { next.makeCurrent(photo) }
    select(next, isReturning: true)
    if listed.count == selectsOnceListed.count { selectsOnceListed = [] }
    if gridShown { grid?.reveal(first) }
  }

  private func selectInGrid(_ photo: Int) {
    selectOne(photo)
    grid?.reveal(photo)
  }

  /// the marks shown and given are the selected photos'
  private func markSelection() {
    if let current = selection.current, let photo = listed(current) {
      names[current] = photo.name
      if marks.image != current { marks.show(current, expected: photo.marks) }
      marks.others = selection.photos
    } else if let image = marks.image, !selectsOnceListed.contains(image) {
      marks.show(PhotoMarks(), of: nil)
    }
    // the photo that would be opened
    previews?.want(selection.current, near: [])
  }

  private func followList(_ change: LibraryBrowser.Change) {
    var next = selection
    let open = gridShown ? nil : photo
    if change == .source {
      // what was selected elsewhere would be marked unseen
      next.select(next.current.flatMap { $0 != open && listed($0) == nil ? nil : $0 })
    } else {
      next.follow(library.list, keeping: open)
    }
    select(next, isReturning: true)
    selectReturned()
    if gridShown { markSelection() }
  }

  static let gridStyleKey = "gridStyle", gridHeightKey = "gridRowHeight"
  private(set) var gridStyle = PhotoGridLayout.Style(rawValue: UserDefaults.standard.string(forKey: gridStyleKey) ?? "") ?? .photo
  /// the slider's: kept as it is let go
  private(set) var gridHeight = clamped(height: UserDefaults.standard.object(forKey: gridHeightKey) as? Double)

  private static func clamped(height: Double?) -> Double {
    guard let height, height.isFinite else { return PhotoGridLayout.standard }
    return height.held(to: PhotoGridLayout.heights)
  }
  func setGrid(height: Double) {
    let height = Self.clamped(height: height.rounded())
    guard gridHeight != height else { return }
    gridHeight = height
    grid?.needsLayout = true
  }
  func keepGridHeight() { UserDefaults.standard.set(gridHeight, forKey: Self.gridHeightKey) }

  /// no `style`: the one it had last
  func showGrid(_ style: PhotoGridLayout.Style? = nil, keepsFocus: Bool = false) {
    gridKeepsFocus = keepsFocus
    if let style, style != gridStyle {
      gridStyle = style
      UserDefaults.standard.set(style.rawValue, forKey: Self.gridStyleKey)
      grid?.needsLayout = true
    }
    changeChrome { $0.showGrid() }
  }

  func sort(by order: PhotoOrder) { Task { await library.sort(by: order) } }

  /// a photo of the grid is opened, as the window was before the grid; none
  /// given: the current one, or if none is selected the one opened last
  func openInGrid(_ asked: Int?) {
    guard gridShown else { return }
    if let next = asked ?? selection.current, let photo = listed(next) { return open(photo) }
    if photo != nil { changeChrome { $0.showPhoto() } }
  }

  /// the grid is in the photo's place now, or no longer (changeChrome). the
  /// open photo stays open, and does not render meanwhile
  private func showsGrid(_ shown: Bool) {
    gridShown = shown
    guard shown else {
      let hadFocus = grid?.hasFocus == true
      grid?.hidden()
      // with the interface hidden the canvas takes it
      if hadFocus, !chrome.interfaceHidden { window?.makeFirstResponder(nil) }
      if let photo {
        if marks.image != photo { marks.show(photo, expected: listed(photo)?.marks ?? PhotoMarks()) }
        selectOpened()
      }
      loop?.resume()
      if session != nil, !settled { setCanvasBusy(true) }
      openAgain()
      return wantThumbnails()
    }
    cropsOnceOpen = false
    if picking != nil { cancelPick() }
    showEdit()
    loop?.pause()
    setCanvasBusy(false)
    autosaveNow()
    thumbnails.want("photo", visible: [], pixels: 1)
    // the photo may have left the list while it was in the window
    var next = selection
    next.follow(library.list)
    select(next, isReturning: true)
    markSelection()
    grid?.willShow()
  }

  /// files may be there again: whoever gave up on a photo tries once more
  private func tryAgain() {
    thumbnails.retryFailed()
    previews?.retryFailed()
    unmeasurable = []
    measure()
    openAgain()
  }

  /// the photo in the window could not be opened: it is once its file is there
  private func openAgain() {
    guard !gridShown, let photo, problem == .offline || problem == .missing else { return }
    Task {
      let state = await Task.detached { PhotoLibrary.state(of: photo) }.value
      guard state == .present, !gridShown, photo == self.photo, problem != nil else { return }
      open(photo, name: names[photo] ?? title, marks: marks.marks)
    }
  }

  /// the photos whose proportions could not be told
  @ObservationIgnored private var unmeasurable: Set<Int> = []
  @ObservationIgnored private var measuring: Task<Void, Never>?

  /// after a save, which may have cropped it. it is known already for an edit
  /// that did not
  private func measured(_ photo: Int) async {
    let (aspect, full) = await Task.detached(priority: .utility) { (PhotoLibrary.measure(photo), PhotoLibrary.fullSize(of: photo)) }.value
    fullSizes[photo] = full
    if let aspect { library.measured([photo: aspect]) }
  }

  /// photos edited before the library kept their proportions, one by one,
  /// while nothing renders: each is decoded for it. they are told a few at
  /// a time, as rows after them move
  private func measure() {
    guard measuring == nil else { return }
    measuring = Task {
      var found: [Int: Double] = [:], told = ContinuousClock.now
      while let next = library.unmeasured.first(where: { found[$0] == nil && !unmeasurable.contains($0) }) {
        while canvasBusy { try? await Task.sleep(for: .milliseconds(200)) }
        let aspect = await Task.detached(priority: .utility) { PhotoLibrary.measure(next) }.value
        if let aspect { found[next] = aspect } else { unmeasurable.insert(next) }
        if .now - told > .seconds(1) {
          library.measured(found)
          (found, told) = ([:], .now)
        }
      }
      if !found.isEmpty { library.measured(found) }
      measuring = nil
    }
  }

  /// longer than it takes to press a key again: a switch after this opens at
  /// once, and one before it once the photo has rested
  private static let steppingPause = Duration.milliseconds(400)
  private static let rest = Duration.milliseconds(150)

  // MARK: to the Trash, and back

  func name(of photo: Int) -> String { listed(photo)?.name ?? names[photo] ?? "" }
  func names(of photos: [Int]) -> [Int: String] { Dictionary(uniqueKeysWithValues: photos.map { ($0, name(of: $0)) }) }

  /// what the window shows, by which it is told whether the user went on to
  /// something else
  private struct Spot: Equatable {
    let photo: Int?
    let selection: PhotoSelection
    let grid: Bool
  }
  private var spot: Spot { Spot(photo: photo, selection: selection, grid: gridShown) }
  /// once photos had left, and as they were called back
  @ObservationIgnored private var spotAfterLeaving: Spot?
  @ObservationIgnored private var spotAtUndo: Spot?

  /// they are to go: the next one is in their place at once, and the rest
  /// follows on a worker
  private func leaves(_ photos: [Int]) {
    let going = Set(photos), current = gridShown ? selection.current : photo
    let next = current.flatMap { going.contains($0) ? library.list.photo(after: $0, without: going) : nil }
    if let photo, going.contains(photo) {
      if !gridShown, let next {
        selectOne(next.id)
        open(next)
      } else {
        closePhoto()
      }
    }
    library.hide(photos)
    if gridShown, let current, going.contains(current) {
      var one = PhotoSelection()
      one.select(next?.id)
      select(one)
      if let next { grid?.reveal(next.id) }
    }
    spotAfterLeaving = spot
  }

  /// no photo is in the window: the grid is
  private func closePhoto() {
    // it may be opening still
    opens.cancel()
    leave()
    photo = nil
    title = ""
    imageOpen = false
    busy = nil
    renderTime = nil
    latency = nil
    hold.failed()
    modules = []
    image = []
    view?.clear()
    setCanvasBusy(false)
    shownLarge = nil
    changeChrome { $0.showGrid() }
  }

  /// what may still write beside them ends first. one whose edit the library
  /// does not take stays: nor would it take that the photo went
  private func readyToRemove(_ photos: [Int], _ kind: PhotoRemoving.Kind) async -> Set<Int> {
    await export.letsGo(of: photos)
    var unsaved: Set<Int> = []
    for photo in photos where await !closings.closed(photo) { unsaved.insert(photo) }
    await marks.flushed()
    // before they go: a look must not find them out of the library otherwise
    await Task.detached { [saved = folderRows.saved] in
      saved.leaveOut(photos.compactMap(PhotoLibrary.path(of:)), trashed: kind == .trash)
    }.value
    return unsaved
  }

  private func areBack(_ photos: [Int]) async {
    guard !photos.isEmpty else { return }
    await Task.detached { [saved = folderRows.saved] in saved.forget(photos.compactMap(PhotoLibrary.path(of:))) }.value
  }

  private func left(_ photos: [Int], stayed: [Int]) async {
    await areBack(stayed)
    library.unhide(stayed)
    await library.load()
    // nothing went: as it was, unless the user has gone on
    if stayed.count == photos.count, spot == spotAfterLeaving { goBack(toAll: stayed) }
  }

  private func cameBack(_ photos: [Int], stayed: [Int]) async {
    let out = Set(stayed), back = photos.filter { !out.contains($0) }
    await areBack(back)
    library.unhide(back)
    await library.load()
    guard !back.isEmpty else { return }
    tryAgain()
    // whoever has gone on to something else stays there
    guard spot == spotAtUndo else { return }
    goBack(toAll: back)
    // the next undo may have been asked for before this
    spotAtUndo = spot
  }

  /// a photo in the window of one of these files is let go of: it is open again
  /// once they are another's (relocated())
  private func readyToLocate(_ files: [String]) async {
    await marks.flushed()
    // one that is kept has its photo in use
    await closings.closed()
    guard let photo else { return }
    let isIt = await Task.detached { files.contains { PhotoLibrary.isFile($0, of: photo) } }.value
    guard isIt, photo == self.photo else { return }
    reopens = photo
    opens.cancel()
    leave()
    await closings.closed(photo)
  }

  /// photos have their files again, or with undo are without
  private func relocated(_ photos: [RelocatedPhoto], isBack: Bool) async {
    let again = reopens
    reopens = nil
    await library.load()
    thumbnails.retryFailed()
    previews?.retryFailed()
    unmeasurable = []
    measure()
    finder.follow(selection)
    guard let photo else { return }
    // one that was at that place is this one now
    let now = isBack ? photo : photos.first { $0.gone.contains(photo) }?.now ?? photo
    guard now != photo || again == photo || problem != nil else { return }
    if gridShown {
      if again == photo { closePhoto() }
      return
    }
    let name = await Task.detached { PhotoLibrary.path(of: now) }.value.map { ($0 as NSString).lastPathComponent }
    guard photo == self.photo else { return }
    if now != photo { selectOne(now) }
    open(now, name: name ?? title, marks: listed(now)?.marks ?? marks.marks, again: again == photo)
  }

  /// true if they are listed, and go as those to the Trash do
  private func leavesAlbum(_ photos: [Int], _ album: Int) -> Bool {
    guard library.selection == .album(album) else { return false }
    leaves(photos)
    return true
  }

  private func albumChanged(_ photos: [Int], left: Bool, isBack: Bool) async {
    if left { library.unhide(photos) }
    await library.load()
    // whoever has gone on to something else stays there
    guard isBack, !photos.isEmpty, case .album = library.selection, spot == (left ? spotAfterLeaving : spotAtUndo) else { return }
    goBack(toAll: photos)
    if !left { spotAtUndo = spot }
  }

  /// undo or redo of a mark given to another photo. it may have left the list
  private func goBack(to photo: Int) {
    // it could not be brought back
    guard !library.hides(photo) else { return }
    if gridShown {
      selectsOnceListed = [photo]
      selectReturned()
      if marks.image != photo { marks.show(photo, expected: PhotoMarks()) }
      return
    }
    guard photo != self.photo else { return }
    direction = 1
    open(photo, name: names[photo] ?? "", marks: PhotoMarks())
  }

  /// the same of a mark given to several: they are selected again
  private func goBack(toAll photos: [Int]) {
    let photos = photos.filter { !library.hides($0) }
    if !gridShown, let first = photos.first, !photos.contains(where: { $0 == photo }) {
      direction = 1
      open(first, name: names[first] ?? listed(first)?.name ?? "", marks: listed(first)?.marks ?? PhotoMarks())
    }
    selectsOnceListed = photos
    selectReturned()
  }

  func open(_ next: LibraryPhoto) { open(next.id, name: next.name, marks: next.marks) }

  /// a photo of the library: its preview at once, its render once that is
  /// there. the last photo's edit is saved meanwhile
  /// - again: it is in the window, without its session
  private func open(_ next: Int, name: String, marks expected: PhotoMarks, again: Bool = false) {
    guard next != photo || problem != nil || again else { return changeChrome { $0.showPhoto() } }
    defer { changeChrome { $0.showPhoto() } }
    if !launch.over { openRequested = true }
    start()
    switchTimes?.append(SwitchTime(photo: next, asked: .now))
    let isStepping = lastSwitch.map { .now - $0 < Self.steppingPause } ?? false
    lastSwitch = .now
    leave()
    hold.asked()
    photo = next
    names[next] = name
    // a frame later: the title bar's layout takes 7 ms of the main thread
    Task {
      try? await Task.sleep(for: .milliseconds(16))
      if photo == next { title = name }
    }
    // written only where they differ: the window's views would update
    if !imageOpen { imageOpen = true }
    if busy != nil { busy = nil }
    if error != nil { error = nil }
    marks.show(next, expected: expected)
    selectOpened()
    view?.nextPhoto()
    setCanvasBusy(true)
    shownLarge = nil
    wantThumbnails()
    showPreview()
    openSession(after: isStepping ? Self.rest : .zero)
    note(\.leaving)
    Task {
      // nothing of it yet: not the last photo under this one's name
      try? await Task.sleep(for: Self.openingPause)
      guard photo == next, problem == nil, view?.isWaiting == true else { return }
      view?.clear()
      busy = "Opening \(name)…"
      busyWith = next
    }
  }

  /// the photo of the library `busy` tells of: its preview ends it, or its
  /// render, which can come first for one just added
  @ObservationIgnored private var busyWith: Int?
  /// a file, which the grid too waits for
  var opensFile: Bool { busyWith == nil }

  private func setCanvasBusy(_ busy: Bool) {
    // out of sight it renders nothing
    let busy = busy && !gridShown
    guard busy != canvasBusy else { return }
    canvasBusy = busy
    thumbnails.isCanvasBusy = busy
    previews?.isCanvasBusy = busy
  }

  /// a photo's until its large preview is there, 20-30 ms later: small, as
  /// it is only seen for a moment when photos are flipped through fast
  private static let quickPixels = 1024

  /// the photo's until it has rendered, and those around it: more of them
  /// the way the photos are stepped through
  private func wantThumbnails() {
    guard photo != nil, !gridShown else { return }
    let near = [1, 2, -1, 3, 4].compactMap { photo(by: $0 * direction)?.id }
    let shown = framesArrived == 0 ? photo.map { [$0] } ?? [] : []
    thumbnails.want("photo", visible: shown, near: near, pixels: Self.quickPixels)
    previews?.want(shown.first, near: [1, 2, -1, -2].compactMap { photo(by: $0 * direction)?.id })
    let unknown = (shown + near).filter { fullSizes[$0] == nil }
    guard !unknown.isEmpty else { return }
    // the library may be busy: no preview waits for it
    for photo in unknown { fullSizes[photo] = .zero }
    Task {
      let sizes = await Task.detached(priority: .utility) { unknown.map { PhotoLibrary.fullSize(of: $0) } }.value
      // one that was edited meanwhile has its new size
      for (photo, size) in zip(unknown, sizes) where fullSizes[photo] == .zero { fullSizes[photo] = size }
    }
  }

  private func showPreview() {
    guard let photo, framesArrived == 0, let view else { return }
    if let large = previews?.preview(of: photo) {
      guard shownLarge !== large.texture,
            view.show(preview: view.uploader.frame(of: large, full: fullSizes[photo])) else { return }
      shownLarge = large.texture
      busy = nil
      note(\.large)
      if large.isRender, switchTimes?.last?.photo == photo { switchTimes![switchTimes!.count - 1].largeIsRender = true }
      return
    }
    // the edit just left would seem to be gone, until the render
    guard !makingPreview, shownLarge == nil, previews?.isUnsaved(photo) != true,
          let image = thumbnails.thumbnail(of: photo, pixels: Self.quickPixels, current: true)?.image,
          previewed?.photo != photo || previewed?.image !== image else { return }
    makingPreview = true
    previewed = (photo, image)
    let uploader = view.uploader, full = fullSizes[photo]
    Task {
      let made = await Task.detached(priority: .userInteractive) { uploader.texture(for: image, full: full) }.value
      makingPreview = false
      if photo == self.photo, framesArrived == 0, shownLarge == nil, let made, view.show(preview: made) { busy = nil }
      // another photo by now, or a better preview
      showPreview()
    }
  }

  /// once the photo is there: the next one's file is read ahead
  private func prepareNext() {
    guard let next = photo(by: direction)?.id, next != prepared else { return }
    prepared = next
    Task {
      guard let engine = await engine?.value, prepared == next else { return }
      _ = await Task.detached(priority: .utility) { engine.prepare(photo: next) }.value
    }
  }

  /// for test scripts: the photo's file is read again when it is opened
  func forget(photo: Int) async {
    guard let engine = await engine?.value else { return }
    await Task.detached { engine.forget(photo: photo) }.value
    prepared = nil
  }

  private func openSession(after rest: Duration) {
    opens.enqueue(after: rest) { [weak self] latest in
      guard let self, let photo else { return }
      guard let engine = await engine?.value else { return hold.failed() }
      opening = true
      defer { opening = false }
      await closings.closed(photo)
      if openingDelay > .zero { try? await Task.sleep(for: openingDelay) }
      guard latest() else { return }
      let filmRead = filmRead, filmPacks = filmPacks
      // the library has an older edit than one that is kept
      let kept = keptEdit(of: photo)
      let (made, state) = await Task.detached(priority: .userInitiated) { () -> (Opened?, FileState) in
        // it does not notice by itself that its file is gone
        if kept != nil, case let state = PhotoLibrary.state(of: photo), state != .present { return (nil, state) }
        guard let session = kept?.session ?? engine.open(photo: photo) else { return (nil, PhotoLibrary.state(of: photo)) }
        return (Opened(session, writer: kept?.writer, isReused: kept != nil, path: PhotoLibrary.path(of: photo) ?? "", engine: engine, film: filmRead, packs: filmPacks), .present)
      }.value
      guard latest() else {
        if let made { close(LeftPhoto(made.session, writer: made.writer), of: photo) }
        return
      }
      note(\.opened)
      let start = ContinuousClock.now
      if let made { take(made) } else { cannotOpen(state) }
      if switchTimes?.isEmpty == false { switchTimes![switchTimes!.count - 1].taking = .now - start }
    }
  }

  /// a photo that was left, if the library did not take its edit
  private func keptEdit(of photo: Int) -> (session: EditSession, writer: MetadataWriter?)? {
    guard let left = closings.unsaved(photo), let session = left.session else { return nil }
    return (session, left.writer)
  }

  private func cannotOpen(_ state: FileState) {
    problem = state
    busy = nil
    renderTime = nil
    latency = nil
    imageOpen = false
    hold.failed()
    modules = []
    image = []
    if view?.isWaiting == true { view?.clear() }
    setCanvasBusy(false)
    launch.finish()
  }

  /// the whole photo with its edit as it is now, if the canvas shows that
  private var editFrame: UploadedFrame? {
    guard let session, !before.shown, !cropping, lastFrameGeneration == session.generation,
          let frame = view?.frames.last, frame.region.isWhole, frame.crop == nil, view?.showsFullResolution == true else { return nil }
    return frame
  }

  /// a frame that will do as the large preview: a photo of 3:2 is 2946 pixels
  /// wide over the whole display
  private static func large(_ frame: UploadedFrame) -> MTLTexture? {
    max(frame.texture.width, frame.texture.height) * 10 >= LargePreview.side * 9 || frame.region.scale >= 0.99 ? frame.texture : nil
  }

  /// the open photo's edit was saved. its large preview is made once nothing
  /// more is changed for a while, for the next launch: leaving the photo
  /// makes one too
  private func settle(_ photo: Int, _ session: EditSession) {
    previews?.changed(photo)
    settling?.cancel()
    let generation = session.generation
    settling = Task {
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled, session === self.session, session.generation == generation, !cropping else { return }
      previews?.saved(photo, frame: editFrame.flatMap(Self.large))
    }
  }

  /// the photo in the window is left: its edit is saved on a worker. crop mode
  /// ends with it, its changes kept, as Done keeps them. the inspector keeps
  /// its rows until the next one's are there, and changes nothing
  private func leave() {
    cropsOnceOpen = false
    if problem != nil { problem = nil }
    // the angle is typed too: before the crop ends
    endTyping()
    finishCrop()
    if cropping {
      editedSinceOpen = true
      if cropCommit != nil { leftCropping = session }
    }
    let frame = editFrame
    if let photo, session != nil {
      // its picture is shown again before the save is done
      if let region = frame?.region { fullSizes[photo] = CGSize(width: region.imageWidth, height: region.imageHeight) }
      previews?.left(photo, showing: frame.map { LargePreview(texture: $0.texture, isRender: true) }, edited: editedSinceOpen)
    }
    settling?.cancel()
    controls.photoChanged()
    loop?.stop()
    let retired = Retired(loop: loop, before: before.close()), writer = details.close()
    if let photo, let session {
      close(LeftPhoto(session, writer: writer), retired, of: photo, autosave: autosave, crop: cropping ? cropCommit : nil, edited: editedSinceOpen,
            frame: frame.flatMap(Self.large))
    }
    session = nil
    loop = nil
    live = nil
    autosave = nil
    editedSinceOpen = false
    // undo of an edit is per image: the steps hold the last image's session.
    // the marks' stay
    undo?.forget()
    undo = nil
    if let photo { pasting.left(photo) }
    if cropping {
      cropping = false
      straightening = false
      view?.cropping = false
    }
    changeChrome { $0.endCrop() }
    if armed != nil { armed = nil }
    if !pickedAreas.isEmpty { pickedAreas = [:] }
    edits = []
    framesArrived = 0
    lastFrameGeneration = 0
  }

  /// files and folders, opened or dropped: one file opens, and more are added
  /// to the library. of what is on a memory card, the sheet asks first
  func open(_ urls: [URL]) {
    Task {
      let cards = await Task.detached(priority: .userInitiated) { urls.map(Card.init(of:)) }.value
      let onCards = zip(urls, cards).filter { $1 != nil }
      openInPlace(zip(urls, cards).filter { $1 == nil }.map(\.0))
      guard !onCards.isEmpty else { return }
      // the sheet that is open asks about both
      let urls = (card?.urls ?? []) + onCards.map(\.0)
      var all = card?.cards ?? []
      for (_, card) in onCards { if let card, !all.contains(card) { all.append(card) } }
      card?.close()
      let offer = CardOffer(urls, on: all, settingsIn: Paths.support)
      card = offer
      start()
      // the dates are read with darktable
      guard await engine?.value != nil else { return }
      await offer.read()
    }
  }

  func closeCard() {
    card?.close()
    card = nil
  }

  func copyCard(_ offer: CardOffer) {
    guard offer.canCopy, let files = offer.files else { return }
    lookingAtCopy = looking
    if copying.copy(files, by: offer.settings, card: offer.name) { closeCard() }
  }

  var canImportPhotos: Bool { photosOffer == nil && !photosImport.isRunning }

  /// File > Import from Photos…: the first time, macOS asks whether the app may
  /// see them
  func importFromPhotos() {
    guard canImportPhotos else { return }
    let offer = PhotosOffer(settingsIn: Paths.support)
    Task {
      guard await photosGate.mayRead() else {
        return fail("Darkroom isn’t allowed to see your photos.",
                    "To import from Photos, allow full access for Darkroom in System Settings. Darkroom only copies photos: it doesn’t change or delete any.",
                    .photosSettings)
      }
      guard canImportPhotos else { return }
      if let chosen = photosGate.chosen { offer.choose(chosen) }
      photosOffer = offer
    }
  }

  func closePhotos() { photosOffer = nil }

  func importPhotos(_ offer: PhotosOffer) {
    guard offer.canImport, let ids = offer.ids, !photosImport.isRunning else { return }
    closePhotos()
    start()
    Task {
      // what they are is read with darktable
      guard await engine?.value != nil else { return }
      lookingAtPhotos = looking
      photosImport.start(ids, by: offer.to.settings)
    }
  }

  func addWithoutCopying(_ offer: CardOffer) {
    closeCard()
    openInPlace(offer.urls)
  }

  private func openInPlace(_ urls: [URL]) {
    guard let first = urls.first else { return }
    Task {
      let isFile = await Task.detached(priority: .userInitiated) {
        (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
      }.value
      if urls.count == 1, isFile { open(first) } else { add(urls) }
    }
  }

  /// what the window showed as photos began to be added
  private struct Looking: Equatable {
    let photo: Int?
    let source: PhotoSource
    let edit: UInt64?
    /// in the grid, what is selected
    let selected: PhotoSelection?
  }
  private var looking: Looking { Looking(photo: photo, source: library.selection, edit: session?.generation, selected: gridShown ? selection : nil) }
  @ObservationIgnored private var lookingAtStart: Looking?
  /// what is being added
  @ObservationIgnored private var addingFrom: [URL] = []
  @ObservationIgnored private var lookingAtCopy: Looking?
  @ObservationIgnored private var lookingAtPhotos: Looking?
  /// the sidebar's lists are being read, and photos came since
  @ObservationIgnored private var listing: Task<Void, Never>?
  @ObservationIgnored private var listAgain = false

  func add(_ urls: [URL]) {
    start()
    Task {
      guard await engine?.value != nil else { return }
      let urls = await folderRows.take(urls)
      if !adding.isRunning { lookingAtStart = looking }
      addingFrom += urls
      adding.add(urls)
    }
  }

  /// photos came into the library: they show, a second apart, as each time the
  /// lists are read whole
  private func listSoon() {
    listAgain = true
    guard listing == nil else { return }
    listing = Task {
      while listAgain {
        listAgain = false
        await library.load()
        try? await Task.sleep(for: .seconds(1))
      }
      listing = nil
    }
  }

  private func added(_ report: AddReport, since was: Looking?) {
    previews?.make(report.added)
    // files the library missed may be there again
    if !report.known.isEmpty { tryAgain() }
    if let last = report.last {
      library.imported(last.source)
      let directory = Paths.support
      Task.detached { last.save(in: directory) }
    }
    Task {
      await library.load()
      // whoever has gone on to something else stays there
      guard let source = library.source(of: report), was == looking else { return }
      show(source)
    }
  }

  /// new photos came by themselves: the user stays where they are
  private func found(_ report: AddReport) {
    previews?.make(report.added)
    notifications.post(.init(report.summary, offers: offers(of: report)))
    Task { await library.load() }
  }

  /// what was added, as its note's Show does too
  func show(_ source: PhotoSource) {
    if !gridShown, !chrome.filmstripShown { changeChrome { $0.setFilmstrip(true) } }
    Task { await library.choose(source) }
  }

  func open(_ url: URL) {
    if !launch.over { openRequested = true }
    start()
    // the last photo stays, with its panel, until this one is open
    if session == nil, photo == nil || problem != nil { hold.asked() }
    busy = "Opening \(url.lastPathComponent)…"
    busyWith = nil
    opens.enqueue { [weak self] latest in await self?.openAsync(url, latest: latest) }
  }

  /// a photo's session, and what the window shows of it: describing every
  /// module takes milliseconds, more than a frame
  private struct Opened: @unchecked Sendable {
    let session: EditSession
    /// of a photo whose edit was kept: it may have something to write still
    let writer: MetadataWriter?
    /// its session was open before
    let isReused: Bool
    let path: String
    let modules: [ModuleInfo]
    let inputProfiles: [ColorProfile]
    let whiteBalance: WhiteBalance?
    let info: PhotoInfo
    let tags: [String]
    let marks: PhotoMarks
    let atDefaults: Bool
    /// the view transforms its film replaced, maybe in an earlier launch
    let replaced: [String]
    /// the edit's film data, if it names other data than the last photo's:
    /// the inspector then has it at once. nil: the same
    let film: FilmData?

    /// `film`: what the last photo's edit names; nil if nothing was read yet.
    /// `packs`: what was read already
    init(_ session: EditSession, writer: MetadataWriter? = nil, isReused: Bool, path: String, engine: Engine, film: FilmHashes?, packs: [FilmHashes: FilmData]) {
      self.session = session
      self.writer = writer
      self.isReused = isReused
      self.path = path
      modules = session.modules()
      inputProfiles = session.inputProfiles()
      whiteBalance = session.whiteBalance()
      info = session.photoInfo(path: path).with(writer?.unwritten ?? [])
      tags = EditSession.libraryTags()
      marks = PhotoMarks.read(image: session.libraryID) ?? PhotoMarks()
      let hashes = FilmHashes(modules)
      self.film = film == nil || film == hashes ? nil : packs[hashes] ?? FilmData(pack: engine.spektrafilmPack(hashes))
      atDefaults = session.atDefaults
      replaced = ViewTransforms.replaced(in: session.history)
    }
  }

  /// a file: the last photo stays until it is open
  private func openAsync(_ url: URL, latest: () -> Bool) async {
    guard let engine = await engine?.value else {
      if latest() { busy = nil }
      if session == nil { hold.failed() }
      return
    }
    opening = true
    defer { opening = false }
    await closings.closed()
    await marks.flushed()
    // asked for since: this one is not wanted any more
    guard latest() else { return }
    // the photo in the window stays as it is: read again, it would lack what
    // was changed since its last save
    if problem == nil, let photo,
       await Task.detached(priority: .userInitiated, operation: { PhotoLibrary.isFile(url.path, of: photo) }).value {
      guard latest() else { return }
      busy = nil
      error = nil
      changeChrome { $0.showPhoto() }
      // its own opening gave way to this one
      if session == nil { openSession(after: .zero) }
      return
    }
    guard latest() else { return }
    let filmRead = filmRead, filmPacks = filmPacks
    // one that is kept: the library and the sidecar have an older edit
    let unsaved = closings.unsaved
    let known = await Task.detached(priority: .userInitiated) { unsaved.first { PhotoLibrary.isFile(url.path, of: $0) } }.value
    let kept = known.flatMap(keptEdit)
    let made = await Task.detached(priority: .userInitiated) {
      (kept?.session ?? engine.open(path: url.path)).map { Opened($0, writer: kept?.writer, isReused: kept != nil, path: url.path, engine: engine, film: filmRead, packs: filmPacks) }
    }.value
    let unwritten = if let made { await marks.unwritten(of: made.session.libraryID) } else { PhotoMarks?.none }
    guard latest() else {
      // closing saves its sidecar: on a worker, as a shown one's is
      if let made { close(LeftPhoto(made.session, writer: made.writer), of: made.session.libraryID) }
      return
    }
    busy = nil
    guard let made else {
      launch.finish()
      fail("The file “\(url.lastPathComponent)” could not be opened.",
           "darktable could not read this file as an image.")
      // it was asked for before the photo in the window had opened
      if session == nil {
        if photo != nil, problem == nil { openSession(after: .zero) } else { hold.failed() }
      }
      if photo == nil { changeChrome { $0.showGrid() } }
      return
    }
    error = nil
    leave()
    photo = made.session.libraryID
    title = url.lastPathComponent
    names[made.session.libraryID] = title
    imageOpen = true
    changeChrome { $0.showPhoto() }
    marks.show(unwritten ?? made.marks, of: made.session.libraryID)
    selectOpened()
    view?.nextPhoto()
    setCanvasBusy(true)
    take(made)
    wantThumbnails()
    // it may be new to it
    Task { await library.load() }
  }

  /// saves the open photo's edit while it goes on
  private func saveEdit(_ session: EditSession) async {
    let photo = session.libraryID
    // the crop is not saved before it is done: the edit crop mode began
    // with is
    let start = cropping ? undo?.taskStart : nil
    let isSaved = await Task.detached(priority: .utility) {
      if let start { session.saveToLibrary(at: start) } else { session.saveToLibrary() }
    }.value
    // left meanwhile, its closing tells
    if session === self.session { closings.tried(.edit(photo), isInLibrary: isSaved) }
    guard isSaved else { return }
    if !cropping { await measured(photo) }
    thumbnails.changed(photo)
    if session === self.session { settle(photo, session) }
  }

  /// the photo in the window is open: its edit is shown and can be changed
  private func take(_ opened: Opened) {
    let session = opened.session, infos = opened.modules
    // what was pressed or typed while it opened was the last one's
    controls.photoChanged()
    self.session = session
    let photo = session.libraryID
    autosave = Autosave { [weak self, weak session] in
      if let self, let session { await saveEdit(session) }
    }
    if opened.isReused {
      closings.reopened(photo)
      session.startOver()
      editedSinceOpen = true
      autosave?.changed()
    }
    negativeBase = nil
    atDefaults = opened.atDefaults
    curveHistograms = [:]
    histogramSerial = 0
    let last = Dictionary(modules.map { ($0.id, $0) }) { a, _ in a }
    let changed = Set(infos.filter { last[$0.id]?.isAs($0) != true }.map(\.op))
    let states = infos.map { info in last[info.id].flatMap { $0.adopt(info) ? $0 : nil } ?? ModuleState(info) }
    if !states.elementsEqual(modules, by: ===) { modules = states }
    renaming = nil
    inspector.imageOpened()
    focus.imageOpened(infos.map { .init(id: $0.id, op: $0.op, instance: $0.instance, enabled: $0.enabled) },
                      expanded: inspector.expanded)
    self.opened += 1
    nameInstances()
    changingInstances = false
    filmLevelsMade = nil
    inputProfiles = opened.inputProfiles
    whiteBalance = opened.whiteBalance
    lastTemperature = nil
    if let wb = opened.whiteBalance, let temperature = firstInstance(of: "temperature") {
      customWhiteBalance = wb.applied(in: temperature)
    }
    let spektrafilm = filmModule
    filmInUseAtOpen = spektrafilm?.enabled ?? false
    replacedTransforms[photo] = opened.replaced
    filmSwitchWaiting = false
    spektrafilm?.startingValues = SpektrafilmPack.defaultFilm(hash: Engine.spektrafilmStockHash)
    let pipe = PipeOrder(infos), exposure = session.exposure
    var sections = changed
    if self.pipe != pipe || image != session.image { sections = Set(infos.map(\.op)) }
    if self.pipe != pipe { self.pipe = pipe }
    if image != session.image { image = session.image }
    if self.exposure != exposure { self.exposure = exposure }
    _ = details.open(opened.info, writer: opened.writer ?? writer(for: session))
    details.libraryTags = opened.tags
    cameraOrientation = session.imageOrientation
    view?.adopt(shownOrientation)
    let undo = EditUndo(session: session, capture: { [weak self] in self?.snapshot() ?? EditorSnapshot() },
                        apply: { [weak self] in
      // of the photo out of sight: it is there to be seen
      self?.changeChrome { $0.showPhoto() }
      self?.show($0)
    })
    // a step of several photos leaves the grid where it is
    undo.applyPlace = { [weak self] in self?.show($0) }
    undo.undoManager = undoManager
    self.undo = undo
    if let film = opened.film {
      show(film, of: FilmHashes(infos))
      sections.insert("spektrafilm")
    }
    if filmRead == nil { readsFilm = true }
    cropInput = nil
    // the inspector changes to this photo in one update
    for module in modules where sections.contains(module.info.op)
      || !sections.isDisjoint(with: ParamRules.consulted(by: module.info.op)) { module.refreshLayout() }
    refreshPanes()
    hold.arrived()
    // a pack may have been installed since
    Task { await readFilmPack() }
    guard let view else { return }
    let size = view.bounds.size, scale = view.window?.backingScaleFactor ?? 2
    session.setViewport(width: Int(size.width * scale), height: Int(size.height * scale))
    // its preview may have been zoomed into
    let hasPreview = !view.isWaiting && view.hasTexture
    if hasPreview, let zoom = view.zoom { session.setZoom(zoom.request) }
    let uploader = view.uploader
    // the histogram on screen stays until another photo's: it does not keep
    // this one open
    let readCurves: @Sendable () -> Void = { [weak self, weak session] in
      guard let session else { return }
      let histograms = session.histogramSerial
      Task { @MainActor in if session === self?.session { self?.readHistograms(at: histograms) } }
    }
    let live = LiveHistogram(device: uploader.device) { [weak session] live in
      if let session { HistogramWorker.shared.kick(session, overview: live, done: readCurves) }
    } show: { [weak self] live, reading in
      self?.histogram.show(reading, of: live)
    }
    self.live = live
    histogram.follow(live)
    loop = RenderLoop(session: session) { [weak self] frame, took in
      let clock = ContinuousClock()
      let start = clock.now
      guard let uploaded = uploader.texture(for: frame) else { return }
      let uploaded_at = clock.now
      // out of sight while the photo before the edit is shown: showEdit()
      // counts it
      uploaded.count(in: live)
      // a counter read without a lock: drafts leave it where it was
      let histograms = session.histogramSerial
      let atDefaults = session.atDefaults
      let film = FilmHashes(session)
      Task { @MainActor in
        // the photo may have been left during the pass
        guard let self, session === self.session else { return }
        if self.atDefaults != atDefaults { self.atDefaults = atDefaults }
        if uploaded.generation == session.generation { self.recorded(film) }
        self.readHistograms(at: histograms)
        if !self.before.takes(edited: uploaded) { self.view?.show(uploaded) }
        self.framesArrived += 1
        if self.busy != nil, self.busyWith == self.photo { self.busy = nil }
        self.lastFrameGeneration = uploaded.generation
        self.mapRawClipping()
        self.noteCropInput()
        self.renderTime = took
        // the last photo's
        if self.framesArrived == 1, self.latency != nil { self.latency = nil }
        self.measurements?.passes.append((uploaded.region, took, uploaded_at - start, clock.now - uploaded_at))
        if self.framesArrived == 1 { self.wantThumbnails() }
        if self.settled {
          self.setCanvasBusy(false)
          self.prepareNext()
        }
      }
    } onHistograms: { readCurves() }
    if gridShown { loop?.pause() }
    // a draft would take the sharp preview's place for a moment
    if hasPreview { loop?.renderSharpNext() } else { loop?.kick() }
    if cropsOnceOpen {
      cropsOnceOpen = false
      press(.crop)
    }
  }

  /// the curve modules' histograms, once the engine has new ones. it
  /// reads them on a worker; the serial is read first, so a change made
  /// while they are read is read again
  func readHistograms(at serial: UInt64) {
    guard serial != histogramSerial, !readingHistograms, let session else { return }
    let curves = modules.filter { CurveLayout.of($0.info.op) != nil }.map { ($0.id, $0.info.op, $0.info.instance) }
    readingHistograms = true
    Task {
      let (read, histograms) = await Task.detached(priority: .userInitiated) {
        let read = session.histogramSerial
        var histograms: [String: CurveHistogram] = [:]
        for (id, op, instance) in curves { histograms[id] = session.histogram(op: op, instance: instance) }
        return (read, histograms)
      }.value
      readingHistograms = false
      // the image may have changed meanwhile
      guard session === self.session else { return }
      histogramSerial = read
      if histograms != curveHistograms { curveHistograms = histograms }
      // collected again while these were read: no frame may follow
      let now = session.histogramSerial
      if now != read { readHistograms(at: now) }
    }
  }

  /// View > Show Raw Clipping can mark this image: the engine reads a
  /// 16-bit integer raw's photosites
  var canShowRawClipping: Bool { photoShown && image.contains(.integerRaw) }
  @ObservationIgnored private var rawClippingOn = false
  /// a mask being made, off the main actor
  @ObservationIgnored private var mappingRawClipping = false

  /// View > Show Raw Clipping changed, or was read at launch
  func showRawClipping(_ on: Bool) {
    guard on != rawClippingOn else { return }
    rawClippingOn = on
    mapRawClipping()
  }

  /// make the raw clipping mask for the geometry on screen, if it is
  /// wanted and there is none. the mask comes from the full-resolution
  /// pipe's geometry: drafts of a new crop show none until the sharp frame
  /// that follows them has rendered and the mask is made for it. it takes
  /// tens of ms on a worker; nothing waits for it
  func mapRawClipping() {
    guard rawClippingOn, canShowRawClipping, !mappingRawClipping, let session,
          let view, let shown = view.shownGeometry, shown != view.rawMask?.geometry else { return }
    mappingRawClipping = true
    let uploader = view.uploader
    let have = view.rawMask?.geometry
    Task {
      let mask = await Task.detached(priority: .userInitiated) { () -> RawClippingTexture? in
        // the full pipe's geometry: what a mask would be mapped through.
        // still the mask's while drafts show a new one
        let geometry = session.geometry
        guard geometry != 0, geometry != have else { return nil }
        return session.rawClipping().flatMap { uploader.texture(for: $0) }
      }.value
      mappingRawClipping = false
      // the image may have changed meanwhile
      guard session === self.session else { return }
      if let mask {
        view.rawMask = mask
        // the geometry may have moved on while it was made
        mapRawClipping()
      }
    }
  }

  /// says who has the library: another copy of this app, most likely
  private func fail(_ inUse: LibraryInUse) {
    guard let other = inUse.process.flatMap({ NSRunningApplication(processIdentifier: $0) }) else {
      let who = inUse.process.map { "Another program (process \($0))" } ?? "Another program"
      return fail("Your library is in use.", "\(who) has it open.", AlertAction("Try Again") { AppDelegate.startOver() })
    }
    let isCopy = other.bundleIdentifier == Bundle.main.bundleIdentifier
    let place = other.bundleURL.map { " It’s at \(($0.path as NSString).abbreviatingWithTildeInPath)." } ?? ""
    let action = AlertAction(isCopy ? "Quit Other Copy and Continue" : "Quit It and Continue") { [weak self] in self?.takeOver(from: other, inUse) }
    if isCopy {
      fail("Another copy of Darkroom is open.", "Only one copy can use your library at a time.\(place)", action)
    } else {
      fail("Your library is in use.", "“\(other.localizedName ?? "Another app")” has it open.", action)
    }
  }

  /// the other one quits as if asked by the user: it saves, and may ask first
  private func takeOver(from other: NSRunningApplication, _ inUse: LibraryInUse) {
    other.terminate()
    if !TestRun.isOn { other.activate() }
    Task {
      let end = ContinuousClock.now + .seconds(30)
      while !other.isTerminated, .now < end { try? await Task.sleep(for: .milliseconds(100)) }
      if other.isTerminated { AppDelegate.startOver() } else { fail(inUse) }
    }
  }

  func fail(_ title: String, _ message: String, _ action: AlertAction? = nil) {
    error = (title, message, action)
    showingError = true
  }

  /// `action` names the undo step, the module's name if nil: an Adjust
  /// control's name for it. `focus` false: the Adjust panel's control for
  /// the setting, which leaves the module focus where it is
  func set(_ module: ModuleState, _ field: FieldState, value: Double, action: String? = nil, focus: Bool = true) {
    if module.info.op == LocalContrast.op, field.info.name == "mode", field.value != value {
      return setLocalContrastMode(module, value)
    }
    // an edge of a crop held to a ratio: the box keeps it (crop.c
    // gui_changed, 1160-1181), named as a setting's step is
    if module.info.op == CropAspect.op, CropAspect.boxFields.contains(field.info.name), let cropInput,
       let moved = CropAspect.moving(field.info.name, to: value, values: module.values, input: cropInput) {
      return set(module, moved, focus: focus)
    }
    // an end of a tone mapper's range: what darktable moves with it
    if let moved = ToneRange.moving(field.info.name, of: module.info.op, to: value, values: module.values) {
      return set(module, moved, action: action, focus: focus)
    }
    guard session != nil, field.value != value || !module.enabled else { return }
    if focus { focusEdited(module) }
    let fresh = module.untouched
    step(action ?? module.title) {
      guard store(value, in: field, of: module) else { return false }
      // as in the engine: changing a setting switches the module on
      switchOn(module, fresh: fresh, keeping: [field.info.name])
      return true
    }
  }

  /// queue a setting's value, in the caller's batch, and show the one the
  /// engine keeps, held to the field's range: the model holds what the image
  /// does. false if refused. the engine switches the module on with it, which
  /// the caller follows (switchOn) or takes back
  @discardableResult private func store(_ value: Double, in field: FieldState, of module: ModuleState) -> Bool {
    guard let stored = session?.store(op: module.info.op, instance: module.info.instance, field: field.info.name,
                                      value: value) else { return false }
    field.value = stored
    return true
  }

  /// every setting with a control back to the image's default. as in
  /// darktable, a reset module is switched on
  func reset(_ module: ModuleState) {
    step("Reset \(module.title)") { resetting(module) }
  }

  /// reset(_:)'s changes, in the caller's batch
  private func resetting(_ module: ModuleState) -> Bool {
    var changed = false
    for field in module.editable where field.value != module.startingValue(of: field) {
      if store(module.startingValue(of: field), in: field, of: module) { changed = true }
    }
    if resetTexts(of: module) { changed = true }
    if changed { switchOn(module) }
    return changed
  }

  private func resetTexts(of module: ModuleState) -> Bool {
    var changed = false
    for text in module.info.textFields where module.texts[text.name] != text.defaultValue {
      guard session?.setText(op: module.info.op, instance: module.info.instance, field: text.name, value: text.defaultValue) == true
      else { continue }
      module.texts[text.name] = text.defaultValue
      changed = true
    }
    return changed
  }

  /// a sub-group's reset: what its controls shown now own goes back to the
  /// image's defaults (Adjust.owned), as one step of undo named for the
  /// sub-group. switches stay as they are, as a reset in Lightroom moves
  /// only its sliders: a module that is off stays off
  func resetAdjust(_ group: Adjust.Group) {
    guard let session else { return }
    let adjusted = adjustModules(live: true), mapper = adjusted.toneMapper
    // each module once, in the panel's order: all of it, or the settings
    var scopes: [(module: ModuleState, whole: Bool, fields: [String])] = []
    for control in Adjust.controls(in: group) where adjustVisibility(control, in: adjusted) == .shown {
      guard let module = adjustModule(control, in: adjusted) else { continue }
      let owned = Adjust.owned(by: control, toneMapper: mapper)
      if owned == .nothing { continue }
      let i = scopes.firstIndex { $0.module === module } ?? {
        scopes.append((module, false, []))
        return scopes.count - 1
      }()
      switch owned {
      case .module: scopes[i].whole = true
      case .fields(let names): scopes[i].fields += names.filter { !scopes[i].fields.contains($0) }
      case .filmLevel, .nothing: break
      }
    }
    let levels = group == .light && mapper == .film && !filmLevels.isZero
    step("Reset \(group.title)") {
      var changed = levels && write(.init())
      for (module, whole, fields) in scopes {
        let editable = module.editable
        let values = Dictionary(editable.map { ($0.info.name, $0.value) }, uniquingKeysWith: { a, _ in a })
        let change = Adjust.resetting(whole ? editable.map(\.info.name) : fields, of: module.info.op,
                                      values: values) { name in
          module.field(named: name).map { module.startingValue(of: $0) } ?? values[name] ?? 0
        }
        var touched = false
        for (name, value) in change {
          if let field = module.field(named: name), store(value, in: field, of: module) { touched = true }
        }
        if whole, resetTexts(of: module) { touched = true }
        // the engine switched it on with the change (EditorModel.set)
        if touched, !module.enabled {
          _ = session.setEnabled(op: module.info.op, instance: module.info.instance, false)
        }
        changed = changed || touched
      }
      return changed
    }
  }

  /// a profile's type and file name, as one choice and one step of undo
  /// named for the menu
  func setProfile(_ module: ModuleState, _ slot: ProfileSlot, _ profile: ColorProfile) {
    guard let session, let type = module.field(named: slot.typeField),
          module.texts[slot.fileField] != profile.filename || type.value != Double(profile.type)
    else { return }
    focusEdited(module)
    step(DisplayText.title(slot.label)) {
      guard session.setProfile(slot, profile) else { return false }
      module.texts[slot.fileField] = profile.filename
      type.value = Double(profile.type)
      switchOn(module)
      return true
    }
  }

  /// several settings of one module, set together: what one of the
  /// hand-made controls changes. `action` names the undo step, the
  /// module's name if nil, `focus` as above. `turningOff`: what would undo it
  /// goes off in the same step
  func set(_ module: ModuleState, _ values: [String: Double], action: String? = nil, focus: Bool = true, turningOff others: [ModuleState] = []) {
    guard session != nil,
          !module.enabled || !others.isEmpty || values.contains(where: { module.field(named: $0.key)?.value != $0.value })
    else { return }
    if focus { focusEdited(module) }
    let fresh = module.untouched
    step(action ?? module.title) {
      var changed = false
      for other in others where session?.setEnabled(op: other.info.op, instance: other.info.instance, false) == true {
        switched(other, on: false)
        changed = true
      }
      for (name, value) in values {
        if let field = module.field(named: name), store(value, in: field, of: module) { changed = true }
      }
      if changed { switchOn(module, fresh: fresh, keeping: Set(values.keys)) }
      return changed
    }
  }

  /// crop's aspect ratio, the box fitted to it: one step of undo
  func setCropAspect(_ module: ModuleState, _ preset: CropAspect.Preset) {
    settleCropBox()
    let shown = cropFrameShown
    let change = (shown.map { (Double($0.bounds.width), Double($0.bounds.height)) } ?? cropInput)
      .map { CropAspect.choosing(preset, values: module.values, input: $0) }
      ?? ["ratio_d": Double(preset.d), "ratio_n": Double(preset.n)]
    set(module, held(change, module, in: shown), action: "\(module.title) Aspect")
  }

  /// crop's box turned from landscape to portrait or back, at its ratio
  func turnCrop(_ module: ModuleState) {
    settleCropBox()
    let shown = cropFrameShown
    let change = (shown.map { (Double($0.bounds.width), Double($0.bounds.height)) } ?? cropInput)
      .map { CropAspect.turning(values: module.values, input: $0) }
      ?? ["ratio_d": -(module.field(named: "ratio_d")?.value ?? 0)]
    set(module, held(change, module, in: shown), action: "\(module.title) Aspect")
  }

  /// the frame of crop mode on the canvas, turned as the edit is: the
  /// image crop is given as it is now, and the picture's corners
  private var cropFrameShown: CropFrame? {
    guard cropping, let view, let crop = view.shownCrop, view.shownFrameOrientation == shownOrientation,
          crop.bounds.width > 0, crop.bounds.height > 0 else { return nil }
    return crop
  }

  /// under an angle, the box the aspect menu or X gives kept inside the
  /// turned picture, as a drag keeps it. outside crop mode no frame has
  /// the picture's corners, and the bounds hold the box as before
  private func held(_ change: [String: Double], _ module: ModuleState, in shown: CropFrame?) -> [String: Double] {
    guard let shown else { return change }
    return CropAspect.held(change, values: module.values, in: Straighten.picture(shown.image), bounds: shown.bounds)
  }

  /// crop mode: the canvas shows the whole image and the inspector the
  /// Crop pane, until Done or Cancel (design-adjust.md 4). it follows
  /// chrome's mode, and ends later when a box is still on its way to crop
  private(set) var cropping = false
  @ObservationIgnored private let paneFocus = PaneFocus()

  /// a pane came in or went aside, or let in a control: out of sight, its
  /// controls refuse the focus. only a later layout puts the panes' views
  /// where they go, and no one callback came after it every time (a
  /// transaction's completion missed it at times), so the views are
  /// looked for again a few times; a look costs about 0.05 ms
  func paneMoved() {
    updatePaneFocus()
    Task { [self] in
      // the last once the inspector has slid in with them
      for wait in [0, 50, 250, 500] {
        try? await Task.sleep(for: .milliseconds(wait))
        updatePaneFocus()
      }
    }
  }

  private func updatePaneFocus() {
    if inspectorPresented { paneFocus.update(modulesCovered: pane != .modules, in: view?.window) }
  }

  func firstInstance(of op: String) -> ModuleState? {
    let id = "\(op)#0"
    return modules.first { $0.id == id }
  }

  /// crop's instance, which crop mode edits: crop has one
  /// (crop.c flags(), IOP_FLAGS_ONE_INSTANCE)
  var cropModule: ModuleState? { firstInstance(of: CropAspect.op) }

  /// Image > Crop can enter crop mode, or leave it
  var canCrop: Bool { gridShown ? hasSelection : imageOpen && cropModule != nil }

  /// crop mode starts: what it changes until it ends is one step of undo.
  /// the canvas keeps the frame it shows until a sharp frame of the whole
  /// image replaces it, with no draft between (RenderLoop.renderSharpNext)
  private func beginCrop() {
    guard !cropping, canCrop, let session else { return }
    if picking != nil { cancelPick() }
    showEdit(editing: true)
    undo?.beginTask()
    session.setCropEditing(true)
    cropping = true
    view?.cropping = true
    loop?.renderSharpNext()
  }

  /// crop mode's Done and Cancel: back to where it was entered from
  func endCrop(done: Bool) {
    // not a second time while a Done waits for the box
    guard cropping, chrome.mode == .crop else { return }
    changeChrome(keepCrop: done) { $0.endCrop() }
  }

  /// crop mode ends: Done keeps what it changed as one step named "Crop",
  /// Cancel takes it all back. the canvas returns to the cropped image as
  /// it entered: one sharp frame
  private func leaveCrop(done: Bool) {
    guard cropping, let session else { return }
    // Return keeps the box its angle gives while the slider is held, and one
    // the arrow keys just moved
    if done { finishCrop() } else { overtakeCropBox() }
    if done, let pending = cropCommit {
      Task {
        await pending.value
        // entered again meanwhile: it goes on
        if chrome.mode != .crop { leaveCrop(done: true) }
      }
      return
    }
    if done { undo?.endTask("Crop") } else { undo?.cancelTask() }
    autosave?.changed()
    editedSinceOpen = true
    angleDrag = nil
    straightening = false
    session.setCropEditing(false)
    cropping = false
    view?.cropping = false
    loop?.renderSharpNext()
  }

  /// the lines over the crop box while it is held: Image > Crop Overlay,
  /// and O steps through them as Lightroom's. kept between launches
  var cropGuide = CropGuide(rawValue: UserDefaults.standard.string(forKey: CropGuide.key) ?? "") ?? .thirds {
    didSet {
      guard cropGuide != oldValue else { return }
      UserDefaults.standard.set(cropGuide.rawValue, forKey: CropGuide.key)
      view?.cropGuide = cropGuide
      if cropping { view?.flashGuide() }
    }
  }

  /// O in crop mode: the next overlay, shown a moment
  func cycleCropGuide() {
    guard cropping else { return }
    cropGuide = cropGuide.next
  }

  /// X in crop mode, as Lightroom's: a box held to a ratio turns between
  /// landscape and portrait. freehand and square have no orientation
  var canSwapCropOrientation: Bool {
    guard cropping, let crop = cropModule else { return false }
    return CropAspect.turns(d: crop.field(named: "ratio_d")?.value ?? 0, n: crop.field(named: "ratio_n")?.value ?? 0)
  }

  func swapCropOrientation() {
    guard canSwapCropOrientation, let crop = cropModule else { return }
    turnCrop(crop)
  }

  /// crop mode's prompt is this tall over the canvas's bottom, in points
  func cropPromptHeight(_ height: CGFloat) {
    if view?.cropPromptHeight != height { view?.cropPromptHeight = height }
  }

  /// the width over the height crop's aspect holds the box to, on an
  /// image of `size`; nil for freehand
  func cropRatio(for size: CGSize) -> Double? {
    guard let crop = cropModule else { return nil }
    return CropAspect.ratio(d: crop.field(named: "ratio_d")?.value ?? 0, n: crop.field(named: "ratio_n")?.value ?? 0,
                            input: (size.width, size.height))
  }

  /// crop's ratio_d and ratio_n where they hold the box to a ratio, 0, 0
  /// where they do not: what the box is aligned to on commit
  var cropAligners: (d: Int, n: Int) {
    guard let crop = cropModule else { return (0, 0) }
    let d = crop.field(named: "ratio_d")?.value ?? 0, n = crop.field(named: "ratio_n")?.value ?? 0
    // freehand, the original ratio (n is 0) and the default -1:-1 are not
    // aligned (crop.c:364); -1:-1 would otherwise read as square
    let held = CropAspect.preset(d: d, n: n) != CropAspect.freehand && n != 0
    return held ? (d: Int(d), n: Int(n)) : (d: 0, n: 0)
  }

  /// the box drawn on the canvas becomes crop's params, as darktable's
  /// crop GUI commits it when a drag ends (crop.c _commit_box): one step
  /// inside crop mode's task. the params are worked out on a worker, as
  /// they wait on the history lock; the canvas keeps the box it drew
  /// until a frame with the params arrives
  func commitCropBox(_ box: CGRect) {
    guard cropping, let session, cropModule != nil else {
      view?.releaseCropHold(after: 0)
      return
    }
    let ratio = cropAligners
    let previous = cropCommit
    let id = cropBoxes.begin()
    cropCommit = Task {
      await previous?.value
      let params = await Task.detached(priority: .userInitiated) { session.cropParams(box: box, ratio: ratio) }.value
      defer { if cropBoxes.isLast(id) { cropCommit = nil } }
      guard session === self.session else {
        // the photo was left meanwhile: the crop is kept, as Done keeps it
        guard session === leftCropping, cropBoxes.isWanted(id), let params else { return }
        _ = session.batch {
          var changed = false
          for (name, value) in params where session.store(op: CropAspect.op, instance: 0, field: name, value: value) != nil {
            changed = true
          }
          return changed
        }
        return
      }
      // a change made since started from the box drawn: this would undo it
      if cropping, cropBoxes.isWanted(id), let params, let crop = cropModule { set(crop, params, action: crop.title) }
      // the box drawn is of the last
      if cropBoxes.isLast(id) { view?.releaseCropHold(after: session.generation) }
    }
  }

  /// whatever is on its way to crop is not wanted: the crop changes now
  private func overtakeCropBox() {
    view?.dropNudge()
    cropBoxes.overtake()
  }

  /// a box on its way becomes crop's now, as a step of its own, for a change
  /// that starts from crop's params. they are worked out as an angle's are,
  /// without waiting for the history lock
  func settleCropBox() {
    guard cropping, let session, let crop = cropModule, view?.isNudged == true || cropCommit != nil && cropBoxes.hasWanted,
          let start = angleGeometry() else { return }
    let box = Straighten.turned(start, to: cropAngle)
    guard box.box.width > 0, box.box.height > 0 else { return }
    overtakeCropBox()
    _ = set([(crop, box.params)], action: crop.title)
    view?.releaseCropHold(after: session.generation)
  }
  /// a box on its way to crop's params: Done waits for it, so that a
  /// Return right after a drag or the arrow keys keeps what they did
  @ObservationIgnored private var cropCommit: Task<Void, Never>?
  @ObservationIgnored private var cropBoxes = BoxCommits()

  /// the Crop pane's Reset: no crop, no aspect and no angle, as a new
  /// image has, as one step. orientation stays: it is not a crop
  func resetCrop() {
    guard let crop = cropModule else { return }
    settleCropBox()
    // one that is off gives no angle, and a change would switch it on
    let angle = ashiftModule.flatMap { m in m.enabled ? m.field(named: Straighten.field).map { (m, $0) } : nil }
    step("Reset \(crop.title)") {
      var changed = resetting(crop)
      if let (ashift, field) = angle, field.value != 0, let session,
         session.set(op: ashift.info.op, instance: ashift.info.instance, field: field.info.name, value: 0) {
        field.value = 0
        changed = true
      }
      return changed
    }
  }

  /// the Crop pane's Reset has something to take back
  var cropAtDefaults: Bool { (cropModule?.atDefaults ?? true) && cropAngle == 0 }

  // MARK: the angle (crop mode, design-adjust.md 4, C4)

  /// rotation: ashift's first instance, whose angle crop mode sets
  var ashiftModule: ModuleState? { firstInstance(of: Straighten.op) }

  /// the angle as the Crop pane shows it, clockwise in degrees as
  /// Lightroom's: ashift's rotation through the orientation. 0 with
  /// ashift off
  var cropAngle: Double {
    guard let m = ashiftModule, m.enabled, let field = m.field(named: Straighten.field) else { return 0 }
    return Straighten.shown(field.value, orientation: shownOrientation)
  }

  private struct AngleDrag {
    /// what it works from: the geometry of the frame on the canvas when it
    /// started, as a box drag works from its start box. nil until there is one
    var start: Straighten.Start?
    /// it changed the angle: its box goes to crop on release
    var turned = false
  }
  /// the drag under way
  @ObservationIgnored private var angleDrag: AngleDrag?

  /// the geometry the canvas shows now, if a frame of crop mode turned
  /// as the edit is lies on top. the box drawn, which a drag or the
  /// arrow keys may have moved ahead of the engine, is the one kept
  func angleGeometry() -> Straighten.Start? {
    guard cropping, let view, let crop = view.shownCrop, view.shownFrameOrientation == shownOrientation else { return nil }
    return Straighten.Start(crop, box: view.cropBox, near: cropAngle)
  }

  /// the Crop pane's straighten tool is chosen: the next drag on the
  /// canvas draws a line to level, as Lightroom's
  var straightening = false {
    didSet { if view?.straightenArmed != straightening { view?.straightenArmed = straightening } }
  }

  /// the Angle slider is held, or let go: its changes are one step, and
  /// the canvas shows a fine grid meanwhile, as Lightroom's does. while
  /// it is held only the angle goes to the engine, and the canvas draws
  /// the box each frame's angle gives (MetalImageView.cropPreview); crop's
  /// box follows on release, in the same step, as darktable's crop
  /// commits its box when let go (crop.c:1915-1935). a module changed
  /// other than the history's top one makes a history item of its own and
  /// has the pipes synch every module (develop.c:1466-1509): two each
  /// tick kept the history lock from the main thread for 3-8 ms
  func angleDragging(_ active: Bool) {
    if active {
      angleDrag = AngleDrag(start: angleGeometry())
      view?.straightenGrid = true
      return
    }
    guard let drag = angleDrag else { return }
    angleDrag = nil
    if let start = drag.start, drag.turned { turnCrop(to: cropAngle, from: start, action: "Angle") }
    view?.cropPreview = nil
    view?.readout = nil
    view?.straightenGrid = false
  }

  /// the angle, as the Crop pane's slider and field set it, Lightroom's
  /// -45...45. the box keeps its shape and its place in the picture and
  /// stays inside it (Straighten.turned). in a drag, from where it started
  func setCropAngle(_ shown: Double, action: String = "Angle") {
    // a drag that began before a frame of crop mode arrived starts here
    if angleDrag != nil, angleDrag?.start == nil { angleDrag?.start = angleGeometry() }
    guard let start = angleDrag?.start ?? angleGeometry() else { return }
    if angleDrag != nil {
      rotate(to: shown, from: start)
    } else {
      turnCrop(to: shown, from: start, action: action)
    }
  }

  /// a line drawn along a horizon or an upright, in the canvas's image
  /// pixels: the picture turns to level it, as Lightroom's straighten
  /// tool and darktable's do (ashift.c:5066-5076). `shortest` is the
  /// shortest line taken, 25 points as darktable's, in image pixels
  func straighten(from a: CGPoint, to b: CGPoint, shortest: Double) {
    guard let by = Straighten.levelling(from: a, to: b, shortest: shortest), let start = angleGeometry() else { return }
    turnCrop(to: cropAngle + by, from: start, action: "Straighten")
  }

  /// ashift's settings for the angle shown: its rotation, and its own
  /// cropping off, as ashift.c do_crop needs its GUI; crop owns the box
  /// (design-adjust.md 4)
  private func rotation(_ shown: Double, _ ashift: ModuleState) -> [String: Double] {
    // no angle on a module that is off: nothing to switch it on for
    if shown == 0, !ashift.enabled { return [:] }
    var values = [Straighten.field: Straighten.stored(shown, orientation: shownOrientation)]
    if let mode = ashift.field(named: "cropmode"), mode.value != 0 { values["cropmode"] = 0 }
    return values
  }

  /// a tick of the Angle slider's drag: the angle only, and the box the
  /// canvas draws for each frame's angle
  private func rotate(to shown: Double, from start: Straighten.Start) {
    guard cropping, let ashift = ashiftModule else { return }
    let shown = shown.held(to: Straighten.range)
    guard Straighten.turned(start, to: shown).box.width > 0 else { return }
    if view?.cropPreview == nil {
      view?.cropPreview = { crop in
        // the angle this frame was rendered at, from its picture's corners
        let t = Straighten.turned(start, to: Straighten.shownAngle(of: crop.image, near: start.angle))
        return t.box.offsetBy(dx: crop.bounds.minX - t.bounds.minX, dy: crop.bounds.minY - t.bounds.minY)
      }
    }
    if set([(ashift, rotation(shown, ashift))], action: "Angle") {
      overtakeCropBox()
      angleDrag?.turned = true
    }
    // the angle over the box, as the slider moves it
    view?.showAngle(shown)
  }

  /// ashift's rotation and crop's box for the angle `shown`, in one batch
  /// and one step
  private func turnCrop(to shown: Double, from start: Straighten.Start, action: String) {
    guard cropping, let session, let ashift = ashiftModule, let crop = cropModule else { return }
    let shown = shown.held(to: Straighten.range)
    let turned = Straighten.turned(start, to: shown)
    guard turned.box.width > 0, turned.box.height > 0 else { return }
    guard set([(ashift, rotation(shown, ashift)), (crop, turned.params)], action: action) else { return }
    overtakeCropBox()
    // the box comes with the frames that have the new angle
    view?.releaseCropHold(after: session.generation)
  }

  /// settings of several modules, in one batch and one step named
  /// `action`. each module changed switches on, as in the engine
  private func set(_ edits: [(ModuleState, [String: Double])], action: String) -> Bool {
    guard session != nil else { return false }
    let fresh = edits.map { $0.0.untouched }
    return step(action) {
      var changed = false
      for ((module, values), fresh) in zip(edits, fresh) {
        var touched = false
        for (name, value) in values {
          if let field = module.field(named: name), field.value != value || !module.enabled,
             store(value, in: field, of: module) { touched = true }
        }
        if touched { switchOn(module, fresh: fresh, keeping: Set(values.keys)) }
        changed = changed || touched
      }
      return changed
    }
  }

  /// the size of the image crop is given, as the frame on the canvas was
  /// laid out: what its aspect ratios are fitted to. nil before a render.
  /// not read from the full pipe: a draft of a new angle shows before that
  /// pipe lays the angle out
  private(set) var cropInput: (width: Double, height: Double)?

  /// a frame was shown: crop's input as it was laid out
  private func noteCropInput() {
    guard let size = view?.shownCropInput else { return }
    // set only when it changes: the aspect control reads it
    if cropInput?.width != size.width || cropInput?.height != size.height { cropInput = size }
  }

  /// local contrast's filter. the two read sigma_r and sigma_s as other
  /// settings, so the new mode gets values of its own with it, as darktable
  /// gives them (bilat.c gui_changed, 380-391): one batch, one step of undo
  func setLocalContrastMode(_ module: ModuleState, _ mode: Double) {
    let change = LocalContrast.switching(to: mode, from: module.values, memory: &module.localContrast)
    set(module, change, action: "\(module.title) Mode")
  }

  /// a curve module's mode: linked or independent channels. rgb curve,
  /// switched to independent channels, starts G and B from the linked
  /// curve while they are straight, as darktable does
  func setCurveMode(_ module: ModuleState, _ layout: CurveLayout, _ mode: Double) {
    var values = [layout.mode: mode]
    if mode.integer() == layout.independent {
      values.merge(layout.independentStart { module.field(named: $0)?.value }) { $1 }
    }
    set(module, values, action: "Curve Mode")
  }

  /// rgb curve's "compensate middle gray": darktable moves every node to
  /// the new scale with it, so the curve keeps its effect (rgbcurve.c
  /// gui_changed, 401-430). nothing changes if the working profile is
  /// unknown
  func setCompensateMiddleGray(_ module: ModuleState, _ layout: CurveLayout, _ on: Bool) {
    guard let session, let field = module.field(named: "compensate_middle_grey"),
          (field.value != 0) != on else { return }
    var names: [String] = []
    for c in layout.channels.indices {
      let n = layout.curve(c) { module.field(named: $0)?.value }.nodes.count
      for k in 0..<n { names += [layout.x(c, k), layout.y(c, k)] }
    }
    guard let mapped = session.middleGrey(
      op: module.info.op, instance: module.info.instance, names.map { module.field(named: $0)?.value ?? 0 }, compensate: on)
    else { return }
    var values = Dictionary(uniqueKeysWithValues: zip(names, mapped))
    values[field.info.name] = on ? 1 : 0
    set(module, values, action: "Compensate Middle Gray")
  }

  /// negadoctor's film base is being measured
  private(set) var measuringNegative = false
  /// what negadoctor's last measure of the film base found it from: a
  /// rebate, the user's area, or an estimate from the shadows, which the
  /// inspector says is one. nil until one is measured on this image
  private(set) var negativeBase: Negadoctor.FilmBase.Source?
  /// a negadoctor measure waiting for an area to be drawn on the canvas
  var picking: NegativePick? { armed?.pick }
  private var armed: (pick: NegativePick, module: ModuleState)?
  /// the last area each measure was drawn on, in fractions of the image
  /// as it was turned then; none measures the whole image. kept while the
  /// image is open
  @ObservationIgnored private var pickedAreas: [NegativePick: (area: CGRect, orientation: Orientation)] = [:]

  /// a picked area where it lies on the image as it is turned now, so that
  /// it stays on the same part of the picture through a rotation or flip
  private func pickedArea(_ pick: NegativePick) -> CGRect? {
    guard let picked = pickedAreas[pick] else { return nil }
    return shownOrientation.relative(to: picked.orientation).map(picked.area)
  }
  /// negadoctor is open in the inspector: its areas show on the canvas
  @ObservationIgnored var showsPickedAreas = false {
    didSet { if showsPickedAreas != oldValue { showPickedAreas() } }
  }

  /// wait for an area to be drawn on the canvas for a negadoctor measure
  func arm(_ pick: NegativePick, _ module: ModuleState) {
    guard session != nil, !measuringNegative else { return }
    focusEdited(module)
    showEdit()
    armed = (pick, module)
    view?.picking = true
    showPickedAreas()
  }

  /// stop waiting for an area
  func cancelPick() {
    armed = nil
    view?.picking = false
    showPickedAreas()
  }

  /// measure the whole image instead of an area
  func pickWholeImage() {
    guard let (pick, module) = armed else { return }
    pickedAreas[pick] = nil
    cancelPick()
    measureNegative(module, pick)
  }

  /// an area was drawn on the canvas
  func picked(_ area: CGRect) {
    guard let (pick, module) = armed else { return }
    pickedAreas[pick] = (area, shownOrientation)
    cancelPick()
    measureNegative(module, pick)
  }

  private func showPickedAreas() {
    view?.pickedAreas = showsPickedAreas || picking != nil ? pickedAreas.keys.compactMap(pickedArea) : []
  }

  /// measure negadoctor's film base on the image as it enters the module,
  /// as darktable's picker does on an area of it, and for Auto Adjust the
  /// print settings too (Negadoctor). the base is measured on its own
  /// area if one was picked, else on the whole image; the print on Auto
  /// Adjust's area or the whole image. rendering the input takes about a
  /// first render's time, on a worker
  func measureNegative(_ module: ModuleState, _ pick: NegativePick) {
    guard let session, !measuringNegative else { return }
    measuringNegative = true
    let op = module.info.op
    let values = Dictionary(uniqueKeysWithValues: module.editable.map { ($0.info.name, $0.value) })
    let baseArea = pickedArea(.filmBase), printArea = pick == .autoAdjust ? pickedArea(.autoAdjust) : nil
    Task {
      let measured = await Task.detached(priority: .userInitiated) {
        () -> (values: [String: Double], base: Negadoctor.FilmBase.Source)? in
        let size = 1024
        var whole: PixelBuffer?
        func input(_ area: CGRect?) -> PixelBuffer? {
          if let area { return session.moduleInput(op: op, area: area, maxSize: size) }
          if whole == nil { whole = session.moduleInput(op: op, maxSize: size) }
          return whole
        }
        guard let baseInput = input(baseArea),
              let base = baseArea == nil ? Negadoctor.filmBase(in: baseInput) : Negadoctor.filmBase(inArea: baseInput)
        else { return nil }
        var result = Negadoctor.sampledFilmBase(base.color)
        if pick == .autoAdjust {
          guard let printInput = input(printArea) else { return nil }
          result.merge(Negadoctor.autoPrint(in: printInput, base: base.color, values.merging(result) { $1 })) { $1 }
        }
        return (result, base.source)
      }.value
      measuringNegative = false
      // it was measured on another photo
      guard session === self.session else { return }
      guard let measured else {
        fail("The film base could not be measured.",
             baseArea != nil || printArea != nil
               ? "The area picked holds too little of the image. Pick a larger one."
               : "darktable could not render the image for negadoctor.")
        return
      }
      negativeBase = measured.base
      set(module, measured.values, action: pick == .autoAdjust ? "Auto Adjust" : "Sample Film Base")
    }
  }

  private var filmModule: ModuleState? { firstInstance(of: ViewTransforms.film) }
  private var filmHashes: FilmHashes { FilmHashes(filmModule?.values ?? [:]) }
  /// what `film` was read for; nil before the first
  @ObservationIgnored private var filmRead: FilmHashes?
  /// what was read last for each: photos with film and without are stepped
  /// through without reading it again
  @ObservationIgnored private var filmPacks: [FilmHashes: FilmData] = [:]
  /// the first photo's film data is being read: the inspector's rows depend
  /// on it
  private(set) var readsFilm = false

  /// read spektrafilm's data pack, on a worker: it parses every profile
  func readFilmPack() async {
    guard let engine = await engine?.value,
          modules.contains(where: { $0.info.op == "spektrafilm" }) else { return readsFilm = false }
    let hashes = filmHashes, photo = opened
    let pack = await Task.detached(priority: .utility) { engine.spektrafilmPack(hashes) }.value
    guard hashes == filmHashes else {
      // an edit named other data meanwhile. another photo has its own read
      if photo == opened { await readFilmPack() }
      return
    }
    show(FilmData(pack: pack), of: hashes)
    if readsFilm {
      refreshPanes()
      readsFilm = false
    }
    if film?.usable == true, filmSwitchWaiting { filmArrived() }
    await readFilmTones(engine)
  }

  private func show(_ read: FilmData, of hashes: FilmHashes) {
    var pack = read.pack
    if let directory = pack?.directory, let tones = filmTones[directory] { pack?.tones = tones }
    if film != pack { film = pack }
    filmRead = hashes
    filmPacks[hashes] = read
  }

  /// the engine recorded the film data in the edit, with its first change:
  /// the same data as shown
  private func recorded(_ hashes: FilmHashes) {
    guard hashes != filmHashes, let module = filmModule else { return }
    if filmRead == filmHashes {
      filmPacks[hashes] = filmPacks[filmHashes]
      filmRead = hashes
    }
    module.field(named: "pack_hash")?.value = Double(hashes.pack)
    module.field(named: "lut_hash")?.value = Double(hashes.table)
  }

  /// the pack's tones, once for each: they take longer than the pack, and
  /// only Whites and Blacks need them (FilmLevels)
  private func readFilmTones(_ engine: Engine) async {
    guard let pack = film, pack.usable, pack.tones.isEmpty else { return }
    let hashes = filmHashes
    let read = await Task.detached(priority: .utility) { () -> [UInt32: StockTones] in
      engine.spektrafilmTones(pack: hashes.pack, table: hashes.table, upsampling: hashes.upsampling)
    }.value
    guard film?.directory == pack.directory else { return }
    filmTones[pack.directory] = read
    film?.tones = read
  }

  /// each pack's tones, by its folder
  @ObservationIgnored private var filmTones: [String: [UInt32: StockTones]] = [:]

  /// spektrafilm's data is there now: the switch from the view transforms
  /// that waited for it happens, as its own step of undo
  private func filmArrived() {
    filmSwitchWaiting = false
    guard let session, let photo else { return }
    let involved = viewTransformModules
    let result = ViewTransforms.filmArrived(
      enabled: Dictionary(uniqueKeysWithValues: involved.map { ($0.info.op, $0.enabled) }))
    guard let first = result.others.keys.sorted().first,
          let title = involved.first(where: { $0.info.op == first })?.title else { return }
    step("Turn Off \(title)") {
      var any = false
      for (other, state) in result.others {
        guard let m = involved.first(where: { $0.info.op == other }), session.setEnabled(op: other, state)
        else { continue }
        m.enabled = state
        any = true
      }
      if any {
        replacedTransforms[photo] = result.remembered
        followFilm(on: true)
      }
      return any
    }
  }

  /// instance 0 of spektrafilm and of the view transforms it replaces
  private var viewTransformModules: [ModuleState] {
    modules.filter {
      $0.info.instance == 0 && ($0.info.op == ViewTransforms.film || ViewTransforms.replaced.contains($0.info.op))
    }
  }

  /// as if no pack were installed, until it is read again: for tests
  func forgetFilmPack() {
    film = SpektrafilmPack(state: .none, directory: "", table: "", stocks: [])
  }

  /// download the pack from darktable's data repository, then show the
  /// image with it
  func downloadFilmPack() {
    Task {
      guard let engine = await engine?.value else { return }
      let hashes = filmHashes
      // an edit of a new image asks for the pack a new edit uses
      engine.downloadSpektrafilmPack(pack: hashes.pack, table: hashes.table, upsampling: hashes.upsampling)
      while true {
        filmDownload = engine.spektrafilmDownload
        guard case .running = filmDownload else { break }
        try? await Task.sleep(for: .milliseconds(250))
      }
      guard filmDownload == .done else { return }
      await readFilmPack()
      session?.reprocess()
      loop?.kick()
    }
  }

  /// all that was done with these photos is in the library: false if it could
  /// not be written. what is being typed is done, and the crop, as with Done. on
  /// a worker: a save waits for a render pass
  private func saveForExport(_ photos: [Int]) async -> Bool {
    // the one in the window, beneath the grid too
    let session = photo.map(photos.contains) == true ? session : nil
    endTyping()
    let areDetailsIn = await details.finished()
    if cropping, let session, session === self.session {
      finishCrop()
      endCrop(done: true)
      // it ends once its box is there (leaveCrop)
      while cropping, chrome.mode != .crop {
        await cropCommit?.value
        await Task.yield()
      }
    }
    let areMarksIn = await marks.flushed()
    guard areDetailsIn, areMarksIn else { return false }
    await pasting.finished()
    // their edits may still be on the way there
    for photo in photos where await !closings.closed(photo) { return false }
    guard let session else { return true }
    return await Task.detached(priority: .userInitiated) { session.saveToLibrary() }.value
  }

  /// write the edit to the library and the image's sidecar. it waits for
  /// a render pass in progress, up to a few hundred ms. false if the library
  /// does not take everything
  func save() -> Bool {
    let areTextsIn = details.finish(), areMarksIn = marks.flush()
    return session?.saveToLibrary() != false && areTextsIn && areMarksIn
  }

  /// what the open image's pipes hold in their caches
  var cacheBytes: (full: UInt64, draft: UInt64)? { session?.cacheBytes }

  /// saves the open image's edit while it goes on
  @ObservationIgnored private var autosave: Autosave?

  /// save what is not saved yet now, on a worker
  func autosaveNow() {
    details.saveDrafts()
    autosave?.now()
  }

  /// what is typed in the inspector is done, and stored for this photo
  func endTyping() {
    if controls.finishTyping() || pane == .info && window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
    details.commit()
  }

  /// the live settings of the modules a module's rules read. a view that
  /// calls this redraws when they change, so it asks for those only
  func others(consultedBy op: String) -> [String: [ParamRules.OtherModule]] {
    ParamRules.others(consultedBy: op) { op in
      modules.filter { $0.info.op == op }.map { ParamRules.OtherModule(enabled: $0.enabled, values: $0.values) }
    }
  }

  /// an instance being made, removed, renamed or moved: until the engine
  /// has applied it and the modules are read back, no other can start
  private(set) var changingInstances = false

  /// a new instance of the module, right after it in the pipe, at its
  /// defaults or with its settings (duplicate), as darktable's module menu
  /// makes one. it opens in the inspector
  func newInstance(of module: ModuleState, duplicate: Bool) {
    let op = module.info.op, instance = module.info.instance
    changeInstances(duplicate ? "Duplicate \(module.title)" : "New \(module.title) Instance",
                    open: op) {
      $0.newInstance(op: op, instance: instance, duplicate: duplicate)
    }
  }

  /// remove an instance; a module's only one stays. undo brings it back,
  /// so nothing asks first. the next instance, or the last one before it,
  /// opens with the focus, as in darktable (imageop.c:645-675)
  func deleteInstance(_ module: ModuleState) {
    let op = module.info.op, instance = module.info.instance
    let place = modules.filter { $0.info.op == op }.firstIndex { $0 === module } ?? 0
    changeInstances("Delete \(module.title)", next: { infos in
      let left = infos.filter { $0.op == op }
      return left.isEmpty ? nil : left[min(place, left.count - 1)].id
    }) { $0.deleteInstance(op: op, instance: instance) }
  }

  /// name an instance; an empty name gives back its number
  func renameInstance(_ module: ModuleState, to name: String) {
    let op = module.info.op, instance = module.info.instance
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    guard trimmed != (module.label.named ? module.label.suffix ?? "" : "") else { return }
    changeInstances("Rename \(module.title)") { $0.renameInstance(op: op, instance: instance, name: trimmed) }
  }

  /// move an instance up the inspector's list, which is later in the pipe,
  /// or down, past the next module darktable shows
  func moveInstance(_ module: ModuleState, up: Bool) {
    let op = module.info.op, instance = module.info.instance
    changeInstances("Move \(module.title) \(up ? "Up" : "Down")") {
      $0.moveInstance(op: op, instance: instance, later: up)
    }
  }

  /// Image > Reset All Settings can take the edit back to the image's
  /// start, and the edit is not there already
  var canResetAll: Bool { photoShown && !cropping && !changingInstances && !atDefaults }

  /// Image > Reset All Settings, as Lightroom's Reset: every module back to
  /// what the image starts with, the presets darktable applies by itself
  /// included, as darktable's history reset discards the history
  /// (libs/history.c gui_reset). one step of undo. what spektrafilm
  /// replaced is forgotten: the view transforms come back with the reset
  func resetAll() {
    guard canResetAll else { return }
    let photo = photo
    changeInstances("Reset All Settings", values: true) { session in
      guard session.discardHistory() else { return false }
      if let photo { replacedTransforms[photo] = nil }
      return true
    }
  }

  /// Whites and Blacks with film on: FilmLevels' curve, if there is one
  var filmLevelsModule: ModuleState? {
    modules.last { FilmLevels.isOurs($0.info) }
  }

  /// where the two sliders were put while the curve is being made
  private var filmLevelsMade: FilmLevels.Positions?

  /// the tones the film and paper chosen now can have
  private var stockTones: StockTones {
    guard let film, let module = filmModule else { return .typical }
    return film.tones(module.values)
  }

  private func curveValues(_ module: ModuleState) -> [String: Double] {
    module.arrays.reduce(into: [:]) { $0[$1.info.name] = $1.value }
  }

  /// Whites and Blacks as they stand; 0 while the curve is switched off
  var filmLevels: FilmLevels.Positions {
    if let filmLevelsMade { return filmLevelsMade }
    guard let module = filmLevelsModule, module.enabled else { return .init() }
    return FilmLevels.positions(curveValues(module), tones: stockTones)
  }

  /// move Whites or Blacks to `position`, -1...1, with film on
  func setFilmLevel(_ control: Adjust.Control, _ position: Double) {
    var levels = filmLevels
    guard levels[control] != position else { return }
    levels[control] = min(max(position, -1), 1)
    step(control.undoName) { write(levels) }
  }

  /// the curve at `levels`, in the caller's batch: on while either is off
  /// 0, and made the first time one is. false if nothing could be set
  private func write(_ levels: FilmLevels.Positions, enabled: Bool = true) -> Bool {
    guard let session else { return false }
    let tones = stockTones
    let on = enabled && !levels.isZero
    if let module = filmLevelsModule {
      for (name, value) in FilmLevels.setting(levels, values: curveValues(module), tones: tones) {
        if let field = module.field(named: name) { store(value, in: field, of: module) }
      }
      // the engine switched it on with the change
      _ = session.setEnabled(op: FilmLevels.op, instance: module.info.instance, on)
      module.enabled = on
      return true
    }
    if filmLevelsMade == nil {
      // right after the last tone curve, one of the user's perhaps
      guard !levels.isZero, !changingInstances, let after = modules.last(where: { $0.info.op == FilmLevels.op }),
            session.newInstance(op: FilmLevels.op, instance: after.info.instance, duplicate: false) else { return false }
      session.renameInstance(op: FilmLevels.op, instance: EditSession.newest, name: FilmLevels.name)
      changingInstances = true
      readFilmLevels()
    }
    // the engine has it, or will once a pass applied it, before the module
    // list shows it: a drag goes on meanwhile
    filmLevelsMade = levels
    for (name, value) in FilmLevels.curve(levels, tones: tones) {
      session.set(op: FilmLevels.op, instance: EditSession.newest, field: name, value: value)
    }
    return true
  }

  /// the modules once the engine has applied what was changed: on a worker,
  /// as it waits for a pass in progress
  private static func applied(_ session: EditSession) async -> [ModuleInfo] {
    await Task.detached(priority: .userInitiated) {
      session.sync()
      return session.modules()
    }.value
  }

  /// the modules with FilmLevels' new curve, once the engine has made it
  private func readFilmLevels() {
    guard let session else { return }
    Task {
      let infos = await Self.applied(session)
      guard session === self.session else { return }
      changingInstances = false
      let levels = filmLevelsMade
      filmLevelsMade = nil
      showInstances(infos, renumbered: false)
      // what the sliders moved to since belongs to the step that made the
      // curve. an undo since took the curve away
      if let levels, filmLevelsModule != nil, filmLevels != levels {
        _ = session.batch { write(levels) }
      }
      edited()
    }
  }

  /// film went on or off: its Whites and Blacks with it, in the caller's
  /// batch. their curve keeps where they were
  private func followFilm(on: Bool) {
    guard let session, let module = filmLevelsModule else { return }
    let on = on && !FilmLevels.positions(curveValues(module), tones: stockTones).isZero
    guard module.enabled != on, session.setEnabled(op: FilmLevels.op, instance: module.info.instance, on) else { return }
    module.enabled = on
  }

  /// queue a change to the instances, as one step of undo named `name`,
  /// then read the modules back (applied()). `open` names the op whose
  /// new instance the inspector opens, `next` picks one there was to open.
  /// `values`: the change set values too, which are read back with the
  /// modules
  private func changeInstances(_ name: String, open: String? = nil, values: Bool = false,
                               next: (([ModuleInfo]) -> String?)? = nil,
                               _ queue: (EditSession) -> Bool) {
    guard let session, !changingInstances else { return }
    if picking != nil { cancelPick() }
    let pending: EditUndo<EditorSnapshot>.Pending?
    if let undo {
      guard let prepared = undo.prepare({ queue(session) }) else { return }
      pending = prepared
    } else {
      guard session.batch({ queue(session) }) else { return }
      pending = nil
    }
    changingInstances = true
    let before = Set(modules.map(\.id))
    Task {
      let infos = await Self.applied(session)
      guard session === self.session else { return }
      changingInstances = false
      showInstances(infos, renumbered: !values)
      if values { showValues(infos) }
      // to be set up
      if let open, let made = infos.first(where: { $0.op == open && !before.contains($0.id) }) { openModule(made.id) }
      if let id = next?(infos) { openModule(id) }
      if let undo, let pending { undo.commit(pending, name) }
      edited()
    }
  }

  /// the modules as the engine lists them after a change to instances.
  /// an instance keeps its state while it keeps its number and settings:
  /// one of the op that changed is read anew, as deleting instance 0
  /// gives its number to another. undo keeps the old states.
  /// `renumbered` false: the change kept every remaining instance's
  /// number (a reset retires the others), so each keeps its state, and
  /// an open module is not made again
  private func showInstances(_ infos: [ModuleInfo], renumbered: Bool = true) {
    let kept = Dictionary(modules.map { ($0.id, $0) }) { first, _ in first }
    let changed = !renumbered ? [] : Set(infos.filter { kept[$0.id] == nil }.map(\.op))
      .union(modules.filter { m in !infos.contains { $0.id == m.id } }.map(\.info.op))
    modules = infos.map { info in
      guard !changed.contains(info.op), let state = kept[info.id] else { return ModuleState(info) }
      if state.info.multiName != info.multiName || state.info.multiNameHandEdited != info.multiNameHandEdited
        || state.info.iopOrder != info.iopOrder || state.info.canMoveEarlier != info.canMoveEarlier
        || state.info.canMoveLater != info.canMoveLater {
        state.info = info
      }
      return state
    }
    pipe = PipeOrder(infos)
    nameInstances()
  }

  /// the values the engine lists, where they differ from the controls'.
  /// only what differs is set, so that only the controls that change
  /// redraw
  private func showValues(_ infos: [ModuleInfo]) {
    for (module, info) in zip(modules, infos) where module.id == info.id {
      if module.enabled != info.enabled { module.enabled = info.enabled }
      for (field, f) in zip(module.fields, info.fields) where field.value != f.value { field.value = f.value }
      for (field, f) in zip(module.arrays, info.arrayFields) where field.value != f.value { field.value = f.value }
      let texts = Dictionary(uniqueKeysWithValues: info.textFields.map { ($0.name, $0.value) })
      if module.texts != texts { module.texts = texts }
    }
  }

  func openEdit(_ photo: Int) -> (any OpenEdit)? { photo == self.photo ? undo : nil }

  /// a photo got the copied settings, or its own back
  private func pasted(_ photo: Int) async {
    if photo == self.photo, let session {
      var generation: UInt64, infos: [ModuleInfo], replaced: [String]
      repeat {
        generation = session.generation
        (infos, replaced) = await Task.detached(priority: .userInitiated) {
          session.sync()
          return (session.modules(), ViewTransforms.replaced(in: session.history))
        }.value
        // the next undo has shown what is newer than this
      } while session === self.session && session.generation != generation
      if session === self.session {
        showInstances(infos, renumbered: false)
        showValues(infos)
        replacedTransforms[photo] = replaced
        overtakeCropBox()
        edited()
        previews?.changed(photo)
        settle(photo, session)
      }
    } else {
      previews?.saved(photo, frame: nil)
    }
    thumbnails.changed(photo)
    // it is decoded for it: the next photo does not wait
    Task { await measured(photo) }
  }

  /// each instance's label, from the module list
  private func nameInstances() {
    let labels = InstanceNames.labels(of: modules.map(\.info))
    var counts: [String: Int] = [:]
    for m in modules { counts[m.info.op, default: 0] += 1 }
    for m in modules {
      let label = labels[m.id] ?? .init()
      if m.label != label { m.label = label }
      let count = counts[m.info.op] ?? 1
      if m.instances != count { m.instances = count }
    }
  }

  /// switch a module on or off, with what comes with that (switched()).
  /// `action` names the undo step, "Turn On" or "Turn Off" the module if
  /// nil: an Adjust switch's name for it
  func setEnabled(_ module: ModuleState, _ enabled: Bool, action: String? = nil) {
    guard let session, module.enabled != enabled else { return }
    let fresh = module.untouched
    step(action ?? "\(enabled ? "Turn On" : "Turn Off") \(module.title)") {
      guard session.setEnabled(op: module.info.op, instance: module.info.instance, enabled) else { return false }
      switched(module, on: enabled, fresh: fresh)
      return true
    }
  }

  /// a setting changed, which switches its module on (the engine does)
  private func switchOn(_ module: ModuleState, fresh: Bool = false, keeping: Set<String> = []) {
    if !module.enabled { switched(module, on: true, fresh: fresh, keeping: keeping) }
  }

  /// what comes with a module switching on or off, queued in the caller's
  /// batch so that all of it renders, and later undoes, as one edit:
  /// - spektrafilm replaces the view transforms, so either switched on
  ///   switches the other off, and spektrafilm switched off brings back
  ///   the ones it replaced (ViewTransforms)
  /// - spektrafilm, switched on for the first time on an image (on at no
  ///   point since it opened, every setting at darktable's default), starts
  ///   on the default film, Double-X printed on 2302. `fresh` is whether it
  ///   was untouched before the caller's change, and `keeping` the settings
  ///   the caller set, which the default does not overwrite. the film is
  ///   named by hash, so with no pack installed the default is set anyway
  ///   and renders once the pack is downloaded
  /// it sets module.enabled; the engine is already switching the module
  private func switched(_ module: ModuleState, on: Bool, fresh: Bool = false, keeping: Set<String> = []) {
    guard let session else { return }
    let op = module.info.op
    defer { module.enabled = on }
    // it stays in the list for this photo, to be seen off and put on again
    if !on, module.info.deprecated { inspector.pinned.insert(module.id) }
    guard module.info.instance == 0 else { return }
    if on, op == ViewTransforms.film, fresh, !filmInUseAtOpen {
      for (name, value) in SpektrafilmPack.defaultFilm(hash: Engine.spektrafilmStockHash)
      where !keeping.contains(name) {
        if let field = module.field(named: name) { store(value, in: field, of: module) }
      }
    }
    let involved = viewTransformModules
    let photo = photo ?? 0
    let usable = film?.usable == true
    if op == ViewTransforms.film { filmSwitchWaiting = on && !usable }
    let result = ViewTransforms.switching(
      op, on: on, enabled: Dictionary(uniqueKeysWithValues: involved.map { ($0.info.op, $0.enabled) }),
      remembered: replacedTransforms[photo] ?? [], filmUsable: usable)
    replacedTransforms[photo] = result.remembered
    for (other, state) in result.others {
      guard let m = involved.first(where: { $0.info.op == other }), session.setEnabled(op: other, state)
      else { continue }
      m.enabled = state
    }
    if op == ViewTransforms.film {
      followFilm(on: on && usable)
    } else if result.others[ViewTransforms.film] == false {
      followFilm(on: false)
    }
  }

  /// the orientation the camera recorded, which the orientation module
  /// applies by default
  private var cameraOrientation = Orientation.none

  var orientationModule: ModuleState? { firstInstance(of: "flip") }

  /// Image > Rotate Left and the rest can turn the open image
  var canTurn: Bool { photoShown && orientationModule != nil }

  /// how the edit turns the image
  var shownOrientation: Orientation {
    guard let flip = orientationModule, let field = flip.field(named: "orientation") else { return .none }
    return Orientation.effective(stored: field.value, enabled: flip.enabled, image: cameraOrientation)
  }

  /// rotate or flip the image as shown: Image > Rotate Left and the rest,
  /// and the orientation module's buttons. one step of undo named for the
  /// turn. as in darktable, a crop turns with the image (crop.c:1301-1316)
  /// and the module switches on; unlike darktable, a module switched off
  /// turns from upright, which is what is shown, not from the camera's
  /// orientation
  func turn(_ turn: Orientation.Turn) {
    guard let session, let flip = orientationModule, let field = flip.field(named: "orientation") else { return }
    if picking != nil { cancelPick() }
    settleCropBox()
    let next = Double(shownOrientation.applying(turn).rawValue)
    step(turn.title) {
      guard session.set(op: flip.info.op, field: field.info.name, value: next) else { return false }
      field.value = next
      switchOn(flip)
      turnCrop(turn)
      return true
    }
  }

  /// crop's rectangle, turned with the image, in the caller's batch. its
  /// switch stays as it was, as crop.c's handler adds its history item
  /// with the module's own enabled state
  private func turnCrop(_ turn: Orientation.Turn) {
    guard let session, let crop = cropModule else { return }
    let fields = ["cx", "cy", "cw", "ch"].compactMap { crop.field(named: $0) }
    guard fields.count == 4 else { return }
    let v = fields.map(\.value)
    guard v != [0, 0, 1, 1] else { return }
    let e = Orientation.cropEdges((v[0], v[1], v[2], v[3]), after: turn)
    for (field, value) in zip(fields, [e.left, e.top, e.right, e.bottom]) {
      store(value, in: field, of: crop)
    }
    // the engine switches a module on when a setting changes
    if !crop.enabled { _ = session.setEnabled(op: crop.info.op, false) }
  }

  /// one edit, one step of undo named `name`, if `body` changed something,
  /// with what follows an edit. its changes are queued as one batch
  @discardableResult private func step(_ name: String, _ body: () -> Bool) -> Bool {
    let body = {
      let levels = self.filmLevelsModule.map { (curve: self.curveValues($0), tones: self.stockTones) }
      let changed = body()
      // another film or paper: Whites and Blacks keep their places, measured
      // from its white and black
      if changed, let (curve, tones) = levels, self.stockTones != tones, let module = self.filmLevelsModule,
         self.curveValues(module) == curve {
        let levels = FilmLevels.positions(curve, tones: tones)
        if !levels.isZero { _ = self.write(levels, enabled: module.enabled) }
      }
      return changed
    }
    let changed = if let undo { undo.edit(name, body) } else { session?.batch(body) ?? false }
    if changed { edited() }
    return changed
  }

  /// the inspector's controls as they are held and typed in
  @ObservationIgnored private(set) lazy var controls = HeldControls(
    began: { [weak self] in self?.dragging(true) },
    ended: { [weak self] canceled in if canceled { self?.cancelDragging() } else { self?.dragging(false) } })

  /// a slider is being dragged: its edits are one step of undo
  func dragging(_ active: Bool) {
    if active { undo?.beginGesture() } else { undo?.endGesture() }
    autosave?.dragging(active)
  }

  /// what the drag under way changed is taken back, with no step of undo
  func cancelDragging() {
    undo?.cancelGesture()
    autosave?.dragging(false)
    edited()
  }

  /// what undo keeps of the controls' values, besides the engine's history
  private func snapshot() -> EditorSnapshot {
    EditorSnapshot(
      modules: modules.map {
        .init(state: $0, info: $0.info, enabled: $0.enabled, fields: $0.fields.map(\.value),
              arrays: $0.arrays.map(\.value), texts: $0.texts)
      },
      replaced: replacedTransforms, negativeBase: negativeBase, makingFilmLevels: filmLevelsMade != nil)
  }

  /// show the values a snapshot kept: undo or redo restored the engine's
  /// history to match. only what differs is set, so that only the
  /// controls that change redraw
  private func show(_ snapshot: EditorSnapshot) {
    overtakeCropBox()
    // the instances there were: the engine restores them, numbers and
    // order too, with the history
    if !modules.elementsEqual(snapshot.modules, by: { $0 === $1.state }) {
      modules = snapshot.modules.map(\.state)
      pipe = PipeOrder(snapshot.modules.map(\.info))
    }
    for kept in snapshot.modules where kept.state.info != kept.info { kept.state.info = kept.info }
    nameInstances()
    for (module, kept) in zip(modules, snapshot.modules) {
      if module.enabled != kept.enabled { module.enabled = kept.enabled }
      for (field, value) in zip(module.fields, kept.fields) where field.value != value { field.value = value }
      for (field, value) in zip(module.arrays, kept.arrays) where field.value != value { field.value = value }
      if module.texts != kept.texts { module.texts = kept.texts }
    }
    replacedTransforms = snapshot.replaced
    if negativeBase != snapshot.negativeBase { negativeBase = snapshot.negativeBase }
    filmLevelsMade = nil
    if snapshot.makingFilmLevels {
      changingInstances = true
      readFilmLevels()
    }
    edited()
    if cropping, let session { view?.releaseCropHold(after: session.generation) }
  }

  private func edited() {
    guard let session else { return }
    showEdit(editing: true)
    // the canvas turns what it shows at once, ahead of the render
    let shown = shownOrientation
    if let view, view.orientation != shown {
      view.orientation = shown
      showPickedAreas()
    }
    setCanvasBusy(true)
    edits.append((session.generation, .now))
    autosave?.changed()
    editedSinceOpen = true
    loop?.kick()
  }

  var hasImage: Bool { view?.hasTexture ?? false }

  /// for test scripts: RenderLoop.holdDrafts
  func holdDrafts(_ hold: Bool) { loop?.holdDrafts(hold) }

  /// every edit has rendered, and the canvas holds a draft
  var drafted: Bool {
    guard let session, let view else { return false }
    return framesArrived > 0 && lastFrameGeneration >= session.generation && !view.showsFullResolution
  }

  /// every edit has rendered, and the canvas holds the full-resolution
  /// frame, not a draft
  var settled: Bool {
    guard let session, let view, !view.isResizing else { return false }
    if before.shown { return before.settled && view.showsFullResolution }
    return framesArrived > 0 && lastFrameGeneration >= session.generation && view.showsFullResolution
  }

  /// the canvas: the frame on top, its size and scale
  var shownFrame: String { view?.shownFrame ?? "-" }
  /// the frame on top was rendered in crop mode: the image uncropped, the
  /// crop's box in it
  var canvasCrop: CropFrame? { view?.shownCrop }
  /// the crop box the canvas draws, in the image's pixels
  var shownCropBox: CGRect? { view?.cropBox }
  /// the view as the canvas draws it now, an animation's frame included
  var drawnZoom: CanvasZoom? { view?.drawnZoom }
  var canvasAnimating: Bool { view?.animating ?? false }
  var cropPromptHeightShown: CGFloat? { view?.cropPromptHeight }
  var lastCanvasReadout: String? { view?.lastReadout }
  /// the canvas's frame on screen in points, top-left origin
  var canvasOnScreen: CGRect? {
    guard let view, let window = view.window, let screen = window.screen ?? NSScreen.screens.first else { return nil }
    let r = window.convertToScreen(view.convert(view.bounds, to: nil))
    let top = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
    return CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
  }

  /// the canvas drawn into an image instead of the screen
  func canvasSnapshot() async -> CGImage? { await view?.snapshot() }

  /// the canvas's view of the image
  var canvasZoom: CanvasZoom? { view?.zoom }

  /// the window holding the canvas
  var window: NSWindow? { view?.window }

  private func presented(_ generation: UInt64) {
    if !launch.over, hasImage {
      launch.framePresented()
      launch.finish()
    }
    // its frames have numbers of their own
    guard !before.shown, let last = edits.last(where: { $0.generation <= generation }) else { return }
    latency = .now - last.at
    measurements?.latencies.append(.now - last.at)
    framesPresented += 1
    edits.removeAll { $0.generation <= generation }
  }
}

/// the image, what floats over it, and the bar below. a view of its own,
/// apart from the window's root: hiding the interface changes it alone,
/// where read by the root it updated the inspector's List as well, a
/// 20-60 ms stall
struct CanvasArea: View {
  let model: EditorModel
  @AppStorage(ZoomCommands.highlightClippingKey) private var showHighlights = false
  @AppStorage(ZoomCommands.shadowClippingKey) private var showShadows = false
  @AppStorage(ZoomCommands.rawClippingKey) private var showRawClipping = false
  @AppStorage(StatsView.key) private var showStats = StatsView.isShownAtFirst
  @AppStorage(ZoomCommands.backgroundKey) private var background = CanvasBackground.standard

  var body: some View {
    VStack(spacing: 0) {
      ZStack {
        canvas
          // it keeps its picture and zoom beneath
          .opacity(model.gridShown ? 0 : 1)
          .allowsHitTesting(!model.gridShown)
          .accessibilityHidden(model.gridShown)
        GridPanel(model: model)
      }
      .overlay {
        if let busy = model.busy, !model.gridShown || model.opensFile {
          ProgressView(busy)
            .padding(20)
            .overlayPanel()
        }
      }
      FilmstripPanel(model: model)
      if model.showsBar { BottomBar(model: model) }
    }
  }

  @ViewBuilder private var canvas: some View {
    // with no image the canvas keeps its default gray: the empty state's
    // text is drawn for it, and would vanish on white or black
    let marked = (showHighlights ? ClippingEnds.highlights : []).union(showShadows ? .shadows : [])
    ImageView(model: model, markedClipping: marked, showRawClipping: showRawClipping,
              background: model.imageOpen ? background : .standard)
      .ignoresSafeArea(.container, edges: model.interfaceHidden ? .top : [])
      // not in crop mode: over the room crop mode keeps around the image,
      // it covered the box's top-left handle
      .overlay(alignment: .topLeading) {
        if showStats, !model.interfaceHidden, !model.cropping { StatsView(model: model) }
      }
      .overlay(alignment: .bottom) {
        if let pick = model.picking { PickPrompt(model: model, pick: pick) }
      }
      .overlay(alignment: .bottom) { CropPrompt(model: model) }
      .overlay(alignment: .bottom) { MarkBadge(current: model.marks) }
      .overlay(alignment: .top) { BeforeLabel(before: model.before) }
      .overlay {
        if model.busy == nil, let problem = model.problem {
          ContentUnavailableView {
            Label {
              Text(problem.title(of: model.title)).foregroundStyle(.readableSecondary)
            } icon: {
              Image(systemName: "exclamationmark.triangle").foregroundStyle(.readableTertiary)
            }
          } description: {
            Text(problem.message).foregroundStyle(.readableSecondary)
          } actions: {
            if problem == .missing, let photo = model.photo, model.isTarget(photo) {
              Button(PhotoLocating.title) { model.locate(photo) }
              Button(PhotoRemoving.Kind.library.title(1)) { model.remove(.library, photo) }
            }
          }
          .fixedSize()
          .padding(24)
          .overlayPanel()
        }
      }
  }
}

extension FileState {
  /// what the canvas says of a photo that cannot be opened
  func title(of name: String) -> String {
    switch self {
    case .present: "“\(name)” Can’t Be Opened"
    case .missing: "“\(name)” Can’t Be Found"
    case .offline: "“\(name)” Is on a Disk That Isn’t Connected"
    }
  }
  var message: String {
    switch self {
    case .present: "darktable could not read this file as an image."
    case .missing: "The file was moved, renamed or deleted."
    case .offline: "Connect the disk to edit this photo."
    }
  }
}

struct ContentView: View {
  @Bindable var model: EditorModel
  private var inspectorPresented: Binding<Bool> {
    Binding { model.inspectorPresented } set: { model.setInspector($0) }
  }
  private var columns: Binding<NavigationSplitViewVisibility> {
    Binding { model.sidebarPresented ? .all : .detailOnly } set: { model.setSidebar($0 != .detailOnly) }
  }
  @Environment(\.undoManager) private var undoManager

  var body: some View {
    NavigationSplitView(columnVisibility: columns) {
      Sidebar(model: model)
        .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 400)
    } detail: {
      CanvasArea(model: model)
        // a window 1120 wide, as a new one is, has room for this, the
        // narrowest sidebar and the widest inspector. as the column's and not
        // a frame's: the sidebar then gives way before the window grows
        .navigationSplitViewColumnWidth(min: 460, ideal: 580)
        // at the end of the photo's part of the toolbar: the inspector pushes it
        // to the left as it opens
        .toolbar {
          ToolbarSpacer(.flexible)
          ToolbarItem { NotificationsItem(model: model) }
        }
    }
      .inspector(isPresented: inspectorPresented) {
        InspectorRoot(model: model)
          // without a maximum, dragged until the photo has its least width, it
          // sets AppKit's layout off without end, which ends the app
          .inspectorColumnWidth(min: 260, ideal: 320, max: 480)
          // in the inspector's part of the toolbar, which the system keeps the
          // window's title out of: it is cut short before it
          .toolbar { WindowToolbar(model: model) }
      }
      .modifier(ShowsTitle(model: model))
      .alert(model.error?.title ?? "", isPresented: $model.showingError) {
        AlertButtons(action: model.error?.action)
      } message: {
        Text(model.error?.message ?? "")
      }
      .sheet(isPresented: Bindable(model.export).showingSheet) {
        ExportSheet(export: model.export, profiles: model.outputProfiles, imageCount: model.export.chosen.count)
      }
      .sheet(item: $model.card) { CardSheet(model: model, offer: $0) }
      .sheet(item: $model.photosOffer) { PhotosSheet(model: model, offer: $0) }
      .modifier(RenameSheetHost(model: model))
      .alert(model.export.failure?.title ?? "", isPresented: Bindable(model.export).showingFailure) {
        AlertButtons(action: model.export.failure?.action)
      } message: {
        Text(model.export.failure?.message ?? "")
      }
      // one for both: of two on a view only the last works
      .fileImporter(isPresented: $model.importing,
                    allowedContentTypes: model.choosing.types,
                    allowsMultipleSelection: !model.choosing.isOne) { result in
        if case .success(let urls) = result { model.chosen(urls) }
      }
      .fileDialogMessage(model.choosing.message.map(Text.init(verbatim:)))
      .fileDialogDefaultDirectory(model.choosing.start)
      .fileDialogConfirmationLabel(model.choosing == .folder ? "Add" : "Open")
      .dropDestination(for: URL.self) { urls, _ in
        guard model.dragged == nil else { return false }
        model.open(urls)
        return !urls.isEmpty
      }
      // its own photos are there already
      .dropConfiguration { _ in DropConfiguration(operation: model.dragged == nil ? .copy : .forbidden) }
      .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
      .onAppear { model.launch.windowAppeared() }
      .task {
        model.start()
        // run.sh passes an image to open this way: a path given to `open`
        // as a document stops SwiftUI from opening its window
        if let path = ProcessInfo.processInfo.environment["DARKROOM_OPEN"] {
          model.open(URL(filePath: path))
        }
        if let out = ProcessInfo.processInfo.environment["DARKROOM_BENCH"] {
          try? await model.runBenchmark().write(toFile: out, atomically: true, encoding: .utf8)
        }
      }
  }
}

/// a modifier of its own, as FillsPanes: the title changes with each photo
/// stepped to, and the window's root need not be evaluated for it
private struct ShowsTitle: ViewModifier {
  let model: EditorModel
  func body(content: Content) -> some View { content.navigationTitle(model.gridShown ? model.sourceTitle : model.title) }
}

/// what the canvas shows while it waits for an area to be drawn: what to
/// drag over, and the ways out. Return measures the whole image instead,
/// Esc stops waiting
struct PickPrompt: View {
  let model: EditorModel
  let pick: NegativePick

  var body: some View {
    HStack(spacing: 12) {
      Text(pick == .filmBase
           ? "Drag over clear film, such as the rebate between frames."
           : "Drag over the picture, leaving out the rebate and sprocket holes.")
      Button("Whole Image") { model.pickWholeImage() }
        .keyboardShortcut(.confirm)
        .help("Whole Image", .confirm)
      Button("Cancel") { model.cancelPick() }
        .keyboardShortcut(.cancel)
        .help("Cancel", .cancel)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .overlayPanel()
    .padding(.bottom, 16)
  }
}

/// View menu: zoom. ⌘0 fits and ⌘1 shows actual size, as in Photoshop
/// and Pixelmator Pro; ⌘+ and ⌘- step through the zoom stops. then what is
/// marked on the canvas: clipping, toggled with J as in Lightroom, and
/// with ⇧J where the sensor clipped, each with a checkmark as Show Hidden
/// Settings has, the render stats over the canvas, and the gray around
/// the image. a plain letter as a key equivalent does not reach the
/// menu while a text field is being typed in: the field editor takes it
/// first
struct ZoomCommands: Commands {
  static let highlightClippingKey = "showHighlightClipping"
  static let shadowClippingKey = "showShadowClipping"
  static let rawClippingKey = "showRawClipping"
  static let backgroundKey = "canvasBackground"
  let model: EditorModel
  @AppStorage(highlightClippingKey) private var showHighlights = false
  @AppStorage(shadowClippingKey) private var showShadows = false
  @AppStorage(rawClippingKey) private var showRawClipping = false
  @AppStorage(StatsView.key) private var showStats = StatsView.isShownAtFirst
  @AppStorage(backgroundKey) private var background = CanvasBackground.standard

  var body: some Commands {
    // before the inspector's group, with a divider of its own: a Section
    // after the empty toolbar group drew one above and two below
    CommandGroup(before: .sidebar) {
      Button(Shortcut.zoomIn.name) { model.zoomIn() }
        .keyboardShortcut(.zoomIn)
        .disabled(!model.canZoomIn)
      Button(Shortcut.zoomOut.name) { model.zoomOut() }
        .keyboardShortcut(.zoomOut)
        .disabled(!model.canZoomOut)
      Button(Shortcut.zoomToFit.name) { model.zoomToFit() }
        .keyboardShortcut(.zoomToFit)
        .disabled(!model.canZoomOut)
      Button(Shortcut.actualSize.name) { model.actualSize() }
        .keyboardShortcut(.actualSize)
        .disabled(!model.canZoomToActual)
      Divider()
      Toggle(Shortcut.beforeAfter.name, isOn: Binding(get: { model.before.shown }, set: { _ in model.toggleBefore() }))
        .keyboardShortcut(.beforeAfter)
        .disabled(!model.canShowBefore)
      Divider()
      // both ends; a dash while Adjust's triangles have one of them on
      Toggle(Shortcut.clipping.name, sources: [$showHighlights, $showShadows], isOn: \.self)
        .keyboardShortcut(.clipping)
      // a JPEG or a camera-demosaiced raw has no photosites to read
      Toggle(Shortcut.rawClipping.name, isOn: $showRawClipping)
        .keyboardShortcut(.rawClipping)
        .disabled(!model.canShowRawClipping)
      // a pair of titles, as Show Toolbar / Hide Toolbar, not a checkmark:
      // it shows or hides a thing on screen rather than turning on a mode
      Button(showStats ? "Hide Render Stats" : "Show Render Stats") { showStats.toggle() }
      Divider()
      // one of several, so a submenu with a checkmark on the current one.
      // no shortcut: one key cannot pick among six, and cycling through
      // them with a key would pass white on the way from gray to black
      Picker("Background", selection: $background) {
        Text(CanvasBackground.standard.title).tag(CanvasBackground.standard)
        Divider()
        ForEach(CanvasBackground.allCases.filter { $0 != .standard }) { Text($0.title).tag($0) }
      }
      Divider()
    }
  }
}

/// a view of its own, as DeselectItem: an import tells often how far it is
private struct ImportPhotosItem: View {
  let model: EditorModel

  var body: some View {
    Button("Import from Photos…") { model.importFromPhotos() }
      .disabled(!model.canImportPhotos)
  }
}

/// for what is selected, and so a view of its own too
private struct ExportItems: View {
  let model: EditorModel

  var body: some View {
    let several = model.severalSelected.map { "\($0.formatted()) Photos" }, preset = model.export.quickPreset
    Button(ExportModel.title(model.severalSelected ?? 1)) { model.export() }
      .keyboardShortcut(.export)
      .disabled(!model.canExport)
    // the last used preset as it is, without the sheet
    Button("Export \(several.map { "\($0) " } ?? "")with \(preset.map { "“\($0.name)”" } ?? "Preset")") { model.export.exportWithLastPreset() }
      .keyboardShortcut(.exportWithPreset)
      .disabled(!model.canExport || preset == nil)
  }
}

/// Edit > Deselect All. a view of its own: a change of the selection updates
/// no other command
private struct DeselectItem: View {
  let model: EditorModel

  var body: some View {
    Button(Shortcut.deselectAll.name) { model.deselect() }
      .keyboardShortcut(.deselectAll)
      .disabled(!model.canDeselect)
  }
}

/// View menu: the inspector's modes, with a checkmark on the one that is
/// on, then the inspector and the rest of the window's interface, as
/// toggling pairs. the modes' keys and F, which hides the toolbar,
/// inspector and overlays at once as Lightroom's F shows the image alone,
/// are plain: they do not reach the menu while a text field is being typed
/// in. ⌥⌘I is the HIG's standard shortcut for an inspector, and Keynote's
/// and Pages' for theirs; SwiftUI's own InspectorCommands item stayed
/// disabled while the window was in the background. not Tab for F, as
/// darktable and Photoshop have it: with keyboard navigation on, Tab moves
/// the focus between controls, and a menu item would take it from them
struct ChromeCommands: Commands {
  let model: EditorModel

  var body: some Commands {
    CommandGroup(replacing: .sidebar) {
      let hasPhoto = !model.gridShown || model.hasSelection
      // Lightroom's keys for both
      ForEach(PhotoGridLayout.Style.allCases, id: \.self) { style in
        Toggle(style.title, isOn: Binding(get: { model.gridShown && model.gridStyle == style }, set: { _ in model.showGrid(style) }))
          .keyboardShortcut(model.shortcut(for: style))
      }
      Toggle(Shortcut.detail.name, isOn: Binding(get: { !model.gridShown }, set: { _ in model.openInGrid(nil) }))
        .keyboardShortcut(.detail)
        .disabled(!hasPhoto)
      Menu("Sort By") { SortItems(model: model) }
      Divider()
      ForEach(InspectorMode.allCases, id: \.self) { mode in
        Toggle(mode.title, isOn: Binding(get: { model.chrome.shownMode == mode }, set: { _ in model.press(mode) }))
          .keyboardShortcut(mode.shortcut)
          .disabled(!hasPhoto || mode == .crop && !model.canCrop)
      }
      Divider()
      // the system's own key. its own item stays disabled while the window is
      // in the background, as the inspector's does
      Button(model.chrome.sidebarTitle) { model.toggleSidebar() }
        .keyboardShortcut(.sidebar)
      Button(model.chrome.filmstripTitle) { model.toggleFilmstrip() }
        .keyboardShortcut(.filmstrip)
        .disabled(model.gridShown)
      Button(model.chrome.inspectorTitle) { model.toggleInspector() }
        .keyboardShortcut(.inspector)
        .disabled(model.gridShown)
      // as Safari's Show Downloads. a click on the menu closes it
      Button("Show Notifications") { model.notifications.open() }
        .disabled(model.chrome.interfaceHidden)
      Button(model.chrome.allTitle) { model.toggleInterface() }
        .keyboardShortcut(.interface)
        .disabled(model.gridShown ? !hasPhoto : !model.imageOpen && !model.chrome.allHidden)
    }
  }
}

/// render time and latency. its own view: they change every frame, and
/// read by the window's root view they re-laid out the whole window.
/// off in the View menu it is out of the window, so nothing
/// observes them; the model still keeps them for the automation channel
/// and bench.sh
struct StatsView: View {
  /// shown, a preference kept across launches
  static let key = "showRenderStats"
  /// off: they are for work on the app, not on photos
  static let isShownAtFirst = false
  let model: EditorModel

  var body: some View {
    // nothing at all until there is a number: an empty panel showed as a dot
    if model.renderTime != nil || model.latency != nil { panel }
  }

  private var panel: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let t = model.renderTime {
        Text("render \(ms(t)) on \(model.gpu == true ? "GPU" : model.gpu == nil ? "CPU (GPU starting)" : "CPU")")
      }
      if let l = model.latency { Text("edit→screen \(ms(l))") }
    }
    .font(.caption.monospacedDigit())
    .padding(8)
    .overlayPanel(in: .rect(cornerRadius: 8))
    .padding()
  }
}

// grays for controls that would show the system accent, a saturated blue
// beside the photo whose colors are being judged. one tint does not fit
// all: light enough for a slider's fill to stand out from its track, it
// left white text on a selected segment unreadable
extension Color {
  /// slider fills and checkboxes. a checkbox's mark is white on it in the
  /// light appearance and dark in the dark: at 0.68, the white mark was
  /// 2.4:1; at 0.56 it is 3.2:1, and the dark one 4.4:1
  static let neutralControl = Color(white: 0.56)
  /// a selected segment, under white text
  static let neutralSelection = Color(white: 0.4)
}

extension View {
  /// on a panel over the image, an opaque neutral gray: a material would blur
  /// the photo's colors into it, right where they are being judged. dark in
  /// either appearance, as the canvas around the image is, so what is on it
  /// is drawn in the dark appearance: in light, black text on it was 1.9:1
  func overlayPanel(in shape: some Shape = .rect(cornerRadius: 12)) -> some View {
    background(Color(.sRGBLinear, white: 0.05), in: shape).environment(\.colorScheme, .dark)
  }
}

func ms(_ d: Duration) -> String {
  String(format: "%.1f ms", d / .milliseconds(1))
}

