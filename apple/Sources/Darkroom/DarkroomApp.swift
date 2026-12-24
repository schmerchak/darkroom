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

/// the spike's app: open a raw, drag exposure, see it at display rate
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
        Button("Open…") { model.choose(.files) }
          .keyboardShortcut("o")
        Button("Add Folder to Library…") { model.choose(.folder) }
      }
      // ⇧⌘E, as Photos exports
      CommandGroup(replacing: .importExport) {
        Button("Export…") { model.export.present() }
          .keyboardShortcut("e", modifiers: [.command, .shift])
          .disabled(!model.imageOpen || model.gridShown || model.export.running || model.export.showingSheet)
        // the last used preset as it is, without the sheet
        Button(model.export.quickPreset.map { "Export with “\($0.name)”" } ?? "Export with Preset") {
          model.export.exportWithLastPreset()
        }
        .keyboardShortcut("e", modifiers: [.command, .shift, .option])
        .disabled(!model.imageOpen || model.gridShown || model.export.running || model.export.showingSheet
                  || model.export.quickPreset == nil)
      }
      ChromeCommands(model: model)
      CommandGroup(after: .textEditing) {
        Button("Find…") { model.find() }
          .keyboardShortcut("f")
      }
      HiddenSettingsCommands()
      ZoomCommands(model: model)
      ImageCommands(model: model)
      ModuleCommands(model: model)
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
    NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification,
                                           object: nil)
  }

  /// a key press, before anything else gets it: true if that is all it does
  static func takes(_ event: NSEvent, _ model: EditorModel) -> Bool {
    let focus = event.window?.firstResponder
    if model.gridShown, event.window === model.window, !(focus is NSText), let grid = model.grid {
      let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      // with a folder just chosen too: the sidebar's list would take it
      if flags == .command, event.charactersIgnoringModifiers == "a" {
        grid.selectAllPhotos()
        return true
      }
      if focus is NSTableView, [123, 124, 36, 76].contains(event.keyCode), grid.take(event) { return true }
    }
    if let list = focus as? NSTableView {
      // Z, X and 3 are the menus': with a folder just clicked they chose the
      // one whose name they begin
      if list.allowsTypeSelect { list.allowsTypeSelect = false }
      // an outline swallows left and right, which fold its rows, though none
      // of the sidebar's or the inspector's do: they step through the photos.
      // not in the list's onKeyPress, which got them before a field in it
      // nor of a list in a popover
      if event.window === model.window, let step = [123: -1, 124: 1][event.keyCode],
         event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) {
        model.view?.arrow(step)
        return true
      }
    }
    if event.charactersIgnoringModifiers == "d" {
      setDictationKey(focus is NSText || event.modifierFlags.contains(.function))
    }
    // a box just moved with the arrow keys is what ⌘Z takes back
    if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z", !(focus is NSText) {
      model.settleCropBox()
    }
    if event.modifierFlags.contains(.command) || !(focus is NSText) {
      updateMenus(for: event.charactersIgnoringModifiers ?? "")
    }
    return false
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
    let moves = key == String(PhotoFlag.reject.key) || key == "g"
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
  @objc private func windowWillClose(_ notification: Notification) { model.autosaveNow() }

  /// the test-only channel, when DARKROOM_AUTOMATION asks for it
  private var automation: Automation?

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // asked already
    guard model.quitAlert == nil else { return .terminateCancel }
    guard let question = QuitQuestion(isExporting: model.export.isInterruptible, card: model.copying.copyingFrom) else {
      return quit(sender)
    }
    let alert = NSAlert()
    alert.messageText = question.title
    alert.informativeText = question.message
    alert.addButton(withTitle: "Quit")
    alert.addButton(withTitle: "Cancel")
    model.quitAlert = alert
    // closed, minimized or with a sheet, the window cannot show it
    guard let window = model.window, window.isVisible, !window.isMiniaturized, window.attachedSheet == nil else {
      let answer = alert.runModal()
      model.quitAlert = nil
      return answer == .alertFirstButtonReturn ? quit(sender) : .terminateCancel
    }
    alert.beginSheetModal(for: window) { [self] answer in
      model.quitAlert = nil
      guard answer == .alertFirstButtonReturn else { return sender.reply(toApplicationShouldTerminate: false) }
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
    guard model.starting || model.isBusyToQuit else { return .terminateNow }
    for window in sender.windows { window.orderOut(nil) }
    Task {
      await model.waitUntilStarted()
      await model.finishToQuit()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  // the session is never released at quit, so its own save on close would
  // not run: edits were lost
  func applicationWillTerminate(_ notification: Notification) {
    model.saveChrome()
    model.save()
  }
}

/// the references to an image's render loop and session that the main
/// thread held, handed to a worker that lets them go there: the last one
/// let go closes the session (EditSession.deinit)
private final class Retired: @unchecked Sendable {
  private var loop: RenderLoop?
  private var session: EditSession?
  /// its last texts and tags are written first
  var writer: MetadataWriter?
  /// of the photo before the edit
  var before: BeforeAfter.Render?

  init(loop: RenderLoop?, session: EditSession?) {
    self.loop = loop
    self.session = session
  }

  func release() {
    writer?.flush()
    writer = nil
    before = nil
    loop = nil
    // not left to closing: a pass in progress holds the session too, and
    // closes it when it ends, after the photo was taken to be saved
    session?.save()
    session = nil
  }
}

enum Paths {
  // the spike runs from the source tree: the engine's data and plugins are
  // in darktable's build directory
  static let repo = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  static let support: URL = {
    let url = URL.applicationSupportDirectory.appending(path: "DarktableApple")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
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
  private(set) var error: (title: String, message: String)?
  /// the error is being shown; dismissing it keeps `error`
  var showingError = false
  /// an image is open in the engine
  private(set) var imageOpen = false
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
  enum Choosing { case files, folder }
  var importing = false
  private(set) var choosing = Choosing.files
  func choose(_ what: Choosing) {
    choosing = what
    importing = true
  }
  /// files and folders on their way into the library
  let adding = PhotoAdding()
  /// photos on a card, that the sheet asks about
  var card: CardOffer?
  /// a card on its way to the Mac
  let copying = CardCopying()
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
  /// the marks can be changed now: not in crop mode, where X is the crop's
  var canMark: Bool { marks.image != nil && (!cropping || gridShown) }
  /// from a menu item, which may not be up to date (updateMenus)
  func mark(_ change: (CurrentMarks) -> Void) { if canMark { change(marks) } }

  /// Image > Auto-Advance: a pick or a reject goes on to the next photo
  static let autoAdvanceKey = "autoAdvance"

  /// a flag's key or menu item. while an area is to be drawn on the photo it
  /// stays in the window, as with the arrow keys
  func flag(_ flag: PhotoFlag) {
    guard canMark else { return }
    let advance = picking == nil && UserDefaults.standard.object(forKey: Self.autoAdvanceKey) as? Bool ?? true
    if gridShown {
      // the next one is selected, and with several nothing is
      let current = gridSelection.photos.count == 1 ? gridSelection.current : nil
      return marks.cull(flag, advance: advance && current != nil, next: { library.list.photo(from: current, by: 1) }) { next in
        selectInGrid(next.id)
      }
    }
    marks.cull(flag, advance: advance, next: { photo(by: 1) }) { next in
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
  /// File > Export, and an export running
  let export = ExportModel()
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
  init() {}

  /// start darktable, once, on a worker: about 1.7 s, while the window
  /// comes up. the app delegate calls it as the app launches
  func start() {
    guard engine == nil else { return }
    _ = adjustLayout
    _ = moduleCandidates
    export.engine = { [weak self] in await self?.engine?.value }
    export.paths = { [weak self] in self?.photo.map { [String($0)] } ?? [] }
    export.save = { [weak self] in await self?.saveForExport() ?? false }
    engine = Task {
      // the environment and locale are set here, on the main thread;
      // dt_init then runs on a worker. OpenCL, the slow part on a first
      // launch, starts after
      let engine = try? await Engine.start(
        root: Paths.repo.appending(path: "build").path,
        configDirectory: Paths.support.path,
        library: Paths.support.appending(path: "library.db").path)
      starting = false
      launch.engine = LaunchTiming.sinceLaunch()
      if engine == nil || !openRequested { launch.finish() }
      if engine == nil {
        fail("darktable could not start.",
             "Check that darktable is built in \(Paths.repo.appending(path: "build").path).")
      }
      if let engine {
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
  private(set) var latencies: [Duration] = []
  /// a benchmark runs: nothing else reads the two lists
  @ObservationIgnored private var isMeasuring = false
  // per pass: render in the engine, texture upload, wait for the main thread
  private(set) var passTimes: [(render: Duration, upload: Duration, hop: Duration)] = []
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
    }
  }
  /// each edit of the open image as a step of undo
  @ObservationIgnored private var undo: EditUndo<EditorSnapshot>?
  private(set) weak var view: MetalImageView?
  // when each queued generation was asked for, to measure edit-to-photon
  private var edits: [(generation: UInt64, at: ContinuousClock.Instant)] = []

  func attach(_ view: MetalImageView) {
    self.view = view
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
    view.onGridKey = { [weak self] event in self?.gridShown == true && self?.grid?.take(event) == true }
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
      return clamped(cropAngle + by)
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

  func zoomIn() { view?.zoomIn() }
  func zoomOut() { view?.zoomOut() }
  func zoomToFit() { view?.zoomToFit() }
  func actualSize() { view?.actualSize() }
  func zoom(toStop stop: Double) { view?.zoom(toStop: stop) }

  /// not in crop mode, which shows the photo uncropped, nor while an area
  /// is to be drawn on the edit
  var canShowBefore: Bool { imageOpen && !gridShown && busy == nil && !cropping && picking == nil }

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

  private func slideFilmstrip() {
    guard filmstripShown != chrome.filmstripShown else { return }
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
    withAnimation { sidebarPresented = chrome.sidebarPresented }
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
    withAnimation { inspectorPresented = chrome.inspectorPresented }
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
    // prompt and overlays, goes before the slide
    let entersCrop = c.mode == .crop && !cropping
    if !interface, !entersCrop, c.inspectorPresented != inspectorPresented {
      withAnimation { swap() }
    } else {
      swap()
    }
    saveChromeLater()
    if !interface, filmstripShown != c.filmstripShown { withAnimation { slideFilmstrip() } }
    if interface { withAnimation { showInterface(!c.interfaceHidden) } }
    if !c.inspectorPresented { findWhenShown = false }
    guard interface || entersCrop else {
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
  @ObservationIgnored private var chromeSave: Task<Void, Never>?

  private func saveChromeLater() {
    chromeSave?.cancel()
    chromeSave = Task {
      try? await Task.sleep(for: .seconds(1))
      if !Task.isCancelled { saveChrome() }
    }
  }

  /// stores it now if it is still to be stored, as when the app quits
  func saveChrome() {
    guard let pending = chromeSave else { return }
    pending.cancel()
    chromeSave = nil
    chrome.save()
  }

  private func showInterface(_ shown: Bool) {
    interfaceHidden = !shown
    slideFilmstrip()
    barShown = chrome.barShown
    marks.tellsChanges = !shown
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

  private func close(_ retired: Retired, of photo: Int, autosave: Autosave? = nil, crop: Task<Void, Never>? = nil,
                     edited: Bool = false, frame: MTLTexture? = nil) {
    closings.add(photo) { [weak self] in
      await crop?.value
      await autosave?.stop()
      await Task.detached(priority: .userInitiated) { retired.release() }.value
      if edited {
        await self?.measured(photo)
        self?.thumbnails.changed(photo)
      }
      self?.previews?.saved(photo, frame: frame)
    }
  }

  /// asks whether to quit (AppDelegate)
  @ObservationIgnored var quitAlert: NSAlert?

  /// something of a photo is still to be saved, or to be opened
  var isBusyToQuit: Bool {
    !closings.isEmpty || adding.isRunning || copying.isRunning || export.running || opening || (cropping && cropCommit != nil)
  }

  /// what quitting waits for. a crop goes on as it stands, as with Done
  func finishToQuit() async {
    opens.cancel()
    // what was added or copied stays
    adding.cancel()
    copying.cancel()
    export.cancel()
    // ends the one being made
    previews?.isCanvasBusy = true
    await cropCommit?.value
    await opens.finished()
    await closings.closed()
    await adding.finished()
    await copying.finished()
    await export.finished()
  }

  /// the arrow keys move the crop's box ahead of the engine
  func finishCrop() {
    guard cropping else { return }
    view?.finishCrop()
    if angleDrag {
      angleDragging(false)
      dragging(false)
    }
  }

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
  let library = LibraryBrowser()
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
  @ObservationIgnored private var longSides: [Int: Int] = [:]
  /// the photo being made ready to open, or made ready last
  @ObservationIgnored private var prepared: Int?
  /// a preview is on its way to the canvas, and the image last put there
  @ObservationIgnored private var makingPreview = false
  @ObservationIgnored private var previewed: (photo: Int, image: CGImage)?
  /// of the photos that were in the window: undo can go back to them
  @ObservationIgnored private var names: [Int: String] = [:]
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
    library.marksWritten = { [weak self] in await self?.marks.flushed() }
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
    marks.goToAll = { [weak self] photos in
      guard let self, gridShown else { return }
      selectsOnceListed = photos
      selectReturned()
    }
    // a folder's disk
    for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
      NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.tryAgain()
          Task { await self?.library.readStates() }
        }
      }
    }
    adding.onAdded = { [weak self] _ in self?.listSoon() }
    adding.onFinished = { [weak self] in self?.added($0, since: self?.lookingAtStart) }
    copying.onAdded = { [weak self] in self?.listSoon() }
    copying.onFinished = { [weak self] in self?.added($0.library, since: self?.lookingAtCopy) }
    if let last = LastImport(in: Paths.support) { library.imported(last.source) }
    Task { await library.load() }
  }

  /// a row of the sidebar: its photos are in the grid, or listed in the
  /// filmstrip, and the photo in the window stays
  func choose(_ source: PhotoSource) {
    if !gridShown, !chrome.filmstripShown { changeChrome { $0.setFilmstrip(true) } }
    Task { await library.choose(source) }
  }

  /// the photo that many places on in the list; nil past its ends
  func photo(by step: Int) -> LibraryPhoto? { library.list.photo(from: photo, by: step) }

  /// to the next photo or the one before. false at the list's end
  @discardableResult func step(by step: Int) -> Bool {
    guard let next = photo(by: step) else { return false }
    direction = step < 0 ? -1 : 1
    open(next)
    return true
  }

  // MARK: the grid

  @ObservationIgnored weak var grid: GridView?
  /// it stays as a photo is opened, and is there on the way back
  @ObservationIgnored private(set) var gridSelection = GridSelection()
  /// apart: the menus and the toolbar read only this
  private(set) var gridHasSelection = false
  /// the photos that undo of a mark went back to, and may bring into the list
  /// again
  @ObservationIgnored private var selectsOnceListed: [Int] = []

  private func listed(_ photo: Int) -> LibraryPhoto? { library.list.place(of: photo).map { library.list.photos[$0] } }

  /// the window's title over the grid
  var sourceTitle: String {
    guard case .folder(let id) = library.selection else { return library.selection.title }
    return library.folders.first { $0.id == id }?.name ?? ""
  }

  func select(_ selection: GridSelection) {
    let last = gridSelection
    guard selection != last else { return }
    gridSelection = selection
    if let current = selection.current, !selectsOnceListed.contains(current) { selectsOnceListed = [] }
    if gridHasSelection == selection.isEmpty { gridHasSelection = !selection.isEmpty }
    if gridShown { markSelection() }
    grid?.selectionChanged(from: last)
  }

  private func selectReturned() {
    let listed = selectsOnceListed.filter { self.listed($0) != nil }
    guard let first = listed.first else { return }
    var selection = GridSelection()
    selection.select(listed)
    select(selection)
    if listed.count == selectsOnceListed.count { selectsOnceListed = [] }
    grid?.reveal(first)
  }

  private func selectInGrid(_ photo: Int) {
    var selection = gridSelection
    selection.select(photo)
    select(selection)
    grid?.reveal(photo)
  }

  /// the marks shown and given are the selected photos'
  private func markSelection() {
    if let current = gridSelection.current, let photo = listed(current) {
      names[current] = photo.name
      if marks.image != current { marks.show(current, expected: photo.marks) }
      marks.others = gridSelection.photos
    } else if let image = marks.image, !selectsOnceListed.contains(image) {
      marks.show(PhotoMarks(), of: nil)
    }
    // the photo that would be opened
    previews?.want(gridSelection.current, near: [])
  }

  private func followList(_ change: LibraryBrowser.Change) {
    var selection = gridSelection
    if change == .source {
      // what was selected elsewhere would be marked unseen
      selection.select(selection.current.flatMap { listed($0) == nil ? nil : $0 })
    } else {
      selection.follow(library.list)
    }
    select(selection)
    selectReturned()
    if gridShown { markSelection() }
  }

  static let gridStyleKey = "gridStyle", gridHeightKey = "gridRowHeight"
  private(set) var gridStyle = PhotoGridLayout.Style(rawValue: UserDefaults.standard.string(forKey: gridStyleKey) ?? "") ?? .photo
  /// the slider's: kept as it is let go
  private(set) var gridHeight = clamped(height: UserDefaults.standard.object(forKey: gridHeightKey) as? Double)

  private static func clamped(height: Double?) -> Double {
    guard let height, height.isFinite else { return PhotoGridLayout.standard }
    return min(max(height, PhotoGridLayout.heights.lowerBound), PhotoGridLayout.heights.upperBound)
  }
  func setGrid(height: Double) {
    let height = Self.clamped(height: height.rounded())
    guard gridHeight != height else { return }
    gridHeight = height
    grid?.needsLayout = true
  }
  func keepGridHeight() { UserDefaults.standard.set(gridHeight, forKey: Self.gridHeightKey) }

  /// no `style`: the one it had last
  func showGrid(_ style: PhotoGridLayout.Style? = nil) {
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
    if let next = asked ?? gridSelection.current, let photo = listed(next) { return open(photo) }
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
        marks.others = []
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
    if let photo, listed(photo) != nil, gridSelection.current != photo {
      var selection = gridSelection
      selection.makeCurrent(photo)
      select(selection)
    }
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
    let aspect = await Task.detached(priority: .utility) { PhotoLibrary.measure(photo) }.value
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

  /// undo or redo of a mark given to another photo. it may have left the list
  private func goBack(to photo: Int) {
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

  func open(_ next: LibraryPhoto) { open(next.id, name: next.name, marks: next.marks) }

  /// a photo of the library: its preview at once, its render once that is
  /// there. the last photo's edit is saved meanwhile
  private func open(_ next: Int, name: String, marks expected: PhotoMarks) {
    guard next != photo || problem != nil else { return changeChrome { $0.showPhoto() } }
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
    let unknown = (shown + near).filter { longSides[$0] == nil }
    guard !unknown.isEmpty else { return }
    // the library may be busy: no preview waits for it
    for photo in unknown { longSides[photo] = 0 }
    Task {
      let sides = await Task.detached(priority: .utility) { unknown.map { PhotoLibrary.longSide(of: $0) } }.value
      for (photo, side) in zip(unknown, sides) { longSides[photo] = side }
    }
  }

  private func showPreview() {
    guard let photo, framesArrived == 0, let view else { return }
    if let large = previews?.preview(of: photo) {
      guard shownLarge !== large.texture,
            view.show(preview: view.uploader.frame(of: large, side: longSides[photo].flatMap { $0 > 0 ? $0 : nil })) else { return }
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
    let uploader = view.uploader, side = longSides[photo].flatMap { $0 > 0 ? $0 : nil }
    Task {
      let made = await Task.detached(priority: .userInteractive) { uploader.texture(for: image, side: side) }.value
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
      let (made, state) = await Task.detached(priority: .userInitiated) { () -> (Opened?, FileState) in
        guard let session = engine.open(photo: photo) else { return (nil, PhotoLibrary.state(of: photo)) }
        return (Opened(session, path: PhotoLibrary.path(of: photo) ?? "", engine: engine, film: filmRead, packs: filmPacks), .present)
      }.value
      guard latest() else {
        if let made { close(Retired(loop: nil, session: made.session), of: photo) }
        return
      }
      note(\.opened)
      let start = ContinuousClock.now
      if let made { take(made) } else { cannotOpen(state) }
      if switchTimes?.isEmpty == false { switchTimes![switchTimes!.count - 1].taking = .now - start }
    }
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
      previews?.left(photo, showing: frame.map { LargePreview(texture: $0.texture, isRender: true) }, edited: editedSinceOpen)
    }
    settling?.cancel()
    controls.photoChanged()
    let retired = Retired(loop: loop, session: session)
    loop?.stop()
    retired.before = before.close()
    retired.writer = details.close()
    if let photo, session != nil {
      close(retired, of: photo, autosave: autosave, crop: cropping ? cropCommit : nil, edited: editedSinceOpen,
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
    if cropping {
      cropping = false
      angleStart = nil
      angleTurned = false
      straightening = false
      view?.cropping = false
    }
    changeChrome { $0.endCrop() }
    if picking != nil { picking = nil }
    if pickingModule != nil { pickingModule = nil }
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
    let selected: GridSelection?
  }
  private var looking: Looking { Looking(photo: photo, source: library.selection, edit: session?.generation, selected: gridShown ? gridSelection : nil) }
  @ObservationIgnored private var lookingAtStart: Looking?
  @ObservationIgnored private var lookingAtCopy: Looking?
  /// the sidebar's lists are being read, and photos came since
  @ObservationIgnored private var listing: Task<Void, Never>?
  @ObservationIgnored private var listAgain = false

  private func add(_ urls: [URL]) {
    start()
    Task {
      guard await engine?.value != nil else { return }
      if !adding.isRunning { lookingAtStart = looking }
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
      guard let source = report.source, was == looking else { return }
      show(source)
    }
  }

  /// what was added, as its note's Show does too
  func show(_ source: PhotoSource) { choose(source) }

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
    init(_ session: EditSession, path: String, engine: Engine, film: FilmHashes?, packs: [FilmHashes: FilmData]) {
      self.session = session
      self.path = path
      modules = session.modules()
      inputProfiles = session.inputProfiles()
      whiteBalance = session.whiteBalance()
      info = session.photoInfo(path: path)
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
    let made = await Task.detached(priority: .userInitiated) {
      engine.open(path: url.path).map { Opened($0, path: url.path, engine: engine, film: filmRead, packs: filmPacks) }
    }.value
    guard latest() else {
      // closing saves its sidecar: on a worker, as a shown one's is
      if let made { close(Retired(loop: nil, session: made.session), of: made.session.libraryID) }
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
    marks.show(made.marks, of: made.session.libraryID)
    view?.nextPhoto()
    setCanvasBusy(true)
    take(made)
    wantThumbnails()
    // it may be new to it
    Task { await library.load() }
  }

  /// the photo in the window is open: its edit is shown and can be changed
  private func take(_ opened: Opened) {
    let session = opened.session, infos = opened.modules
    // what was pressed or typed while it opened was the last one's
    controls.photoChanged()
    self.session = session
    let photo = session.libraryID
    autosave = Autosave { [weak self, weak session] in
      guard let self, let session else { return }
      // the crop is not saved before it is done: the edit crop mode began
      // with is
      let start = cropping ? undo?.taskStart : nil
      // a failed save is reported in darktable's log, and tried again with
      // the next change and when the image closes
      await Task.detached(priority: .utility) {
        if let start { _ = session.save(at: start) } else { _ = session.save() }
      }.value
      if !cropping { await measured(photo) }
      thumbnails.changed(photo)
      if session === self.session { settle(photo, session) }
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
    if let wb = opened.whiteBalance, let temperature = modules.first(where: { $0.info.id == "temperature#0" }) {
      let stored = WhiteBalance.channels.map { temperature.field(named: $0)?.value ?? 1 }
      customWhiteBalance = wb.applied(preset: WhiteBalance.preset(temperature.field(named: "preset")?.value), stored: stored)
    }
    let spektrafilm = modules.first { $0.info.id == "spektrafilm#0" }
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
    _ = details.open(opened.info, writer: MetadataWriter(session: session))
    details.libraryTags = opened.tags
    cameraOrientation = session.imageOrientation
    view?.adopt(shownOrientation)
    let undo = EditUndo(session: session, capture: { [weak self] in self?.snapshot() ?? EditorSnapshot() },
                        apply: { [weak self] in
      // of the photo out of sight: it is there to be seen
      self?.changeChrome { $0.showPhoto() }
      self?.show($0)
    })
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
    let readCurves: @Sendable () -> Void = { [weak self] in
      let histograms = session.histogramSerial
      Task { @MainActor in if session === self?.session { self?.readHistograms(at: histograms) } }
    }
    let live = LiveHistogram(device: uploader.device) { live in
      HistogramWorker.shared.kick(session, overview: live, done: readCurves)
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
        self.arrivedFrames?.append((uploaded.region, took))
        self.lastFrameGeneration = uploaded.generation
        self.mapRawClipping()
        self.noteCropInput()
        self.renderTime = took
        // the last photo's
        if self.framesArrived == 1, self.latency != nil { self.latency = nil }
        if self.isMeasuring { self.passTimes.append((took, uploaded_at - start, clock.now - uploaded_at)) }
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
  var canShowRawClipping: Bool { imageOpen && !gridShown && image.contains(.integerRaw) }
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

  private func fail(_ title: String, _ message: String) {
    error = (title, message)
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
    guard let session, field.value != value || !module.enabled else { return }
    if focus { focusEdited(module) }
    let fresh = module.untouched
    let changed = step(action ?? module.title) {
      // the value the engine keeps, held to the field's range: the model
      // holds what the image does
      guard let stored = session.store(op: module.info.op, instance: module.info.instance, field: field.info.name,
                                       value: value) else { return false }
      field.value = stored
      // as in the engine: changing a setting switches the module on
      switchOn(module, fresh: fresh, keeping: [field.info.name])
      return true
    }
    if changed { edited() }
  }

  /// every setting with a control back to the image's default. as in
  /// darktable, a reset module is switched on
  func reset(_ module: ModuleState) {
    let changed = step("Reset \(module.title)") { resetting(module) }
    if changed { edited() }
  }

  /// reset(_:)'s changes, in the caller's batch
  private func resetting(_ module: ModuleState) -> Bool {
    guard let session else { return false }
    var changed = false
    for field in module.editable where field.value != module.startingValue(of: field) {
      let value = module.startingValue(of: field)
      guard let stored = session.store(op: module.info.op, instance: module.info.instance, field: field.info.name,
                                       value: value) else { continue }
      field.value = stored
      changed = true
    }
    for text in module.info.textFields where module.texts[text.name] != text.defaultValue {
      guard session.setText(op: module.info.op, instance: module.info.instance, field: text.name, value: text.defaultValue)
      else { continue }
      module.texts[text.name] = text.defaultValue
      changed = true
    }
    if changed { switchOn(module) }
    return changed
  }

  /// a sub-group's reset: what its controls shown now own goes back to the
  /// image's defaults (Adjust.owned), as one step of undo named for the
  /// sub-group. switches stay as they are, as a reset in Lightroom moves
  /// only its sliders: a module that is off stays off
  func resetAdjust(_ group: Adjust.Group) {
    guard let session else { return }
    let infos = adjustModules(live: true)
    let mapper = Adjust.toneMapper(in: infos, film: film)
    // each module once, in the panel's order: all of it, or the settings
    var scopes: [(module: ModuleState, whole: Bool, fields: [String])] = []
    for control in Adjust.inPanel where control.group == group && adjustVisibility(control, in: infos) == .shown {
      guard let module = adjustModule(control, in: infos) else { continue }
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
    let changed = step("Reset \(group.title)") {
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
          guard let field = module.field(named: name),
                let stored = session.store(op: module.info.op, instance: module.info.instance, field: name, value: value)
          else { continue }
          field.value = stored
          touched = true
        }
        if whole {
          for text in module.info.textFields where module.texts[text.name] != text.defaultValue {
            guard session.setText(op: module.info.op, instance: module.info.instance, field: text.name,
                                  value: text.defaultValue) else { continue }
            module.texts[text.name] = text.defaultValue
            touched = true
          }
        }
        // the engine switched it on with the change (EditorModel.set)
        if touched, !module.enabled {
          _ = session.setEnabled(op: module.info.op, instance: module.info.instance, false)
        }
        changed = changed || touched
      }
      return changed
    }
    if changed { edited() }
  }

  /// a profile's type and file name, as one choice and one step of undo
  /// named for the menu
  func setProfile(_ module: ModuleState, _ slot: ProfileSlot, _ profile: ColorProfile) {
    guard let session, let type = module.fields.first(where: { $0.info.name == slot.typeField }),
          module.texts[slot.fileField] != profile.filename || type.value != Double(profile.type)
    else { return }
    focusEdited(module)
    let changed = step(DisplayText.title(slot.label)) {
      guard session.setProfile(slot, profile) else { return false }
      module.texts[slot.fileField] = profile.filename
      type.value = Double(profile.type)
      switchOn(module)
      return true
    }
    if changed { edited() }
  }

  /// several settings of one module, set together: what one of the
  /// hand-made controls changes. `action` names the undo step, the
  /// module's name if nil, `focus` as above
  func set(_ module: ModuleState, _ values: [String: Double], action: String? = nil, focus: Bool = true) {
    guard let session,
          !module.enabled || values.contains(where: { module.field(named: $0.key)?.value != $0.value })
    else { return }
    if focus { focusEdited(module) }
    let fresh = module.untouched
    let changed = step(action ?? module.title) {
      var changed = false
      for (name, value) in values {
        guard let field = module.field(named: name),
              let stored = session.store(op: module.info.op, instance: module.info.instance, field: name, value: value)
        else { continue }
        field.value = stored
        changed = true
      }
      if changed { switchOn(module, fresh: fresh, keeping: Set(values.keys)) }
      return changed
    }
    if changed { edited() }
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
  /// the module list under another pane, out of Tab's way meanwhile
  @ObservationIgnored private let coveredPanel = CoveredPanel()
  /// the panes beside the window, out of Tab's way meanwhile
  @ObservationIgnored private let awayPane = AwayPane()

  /// a pane came in or went aside, or let in a control: out of sight, its
  /// controls refuse the focus. only a later layout puts the panes' views
  /// where they go, and no one callback came after it every time (a
  /// transaction's completion missed it at times), so the views are
  /// looked for again a few times; a look costs about 0.05 ms
  func paneMoved() {
    coveredPanel.cover(pane != .modules, in: view?.window)
    Task { [self] in
      // the last once the inspector has slid in with them
      for wait in [0, 50, 250, 500] {
        try? await Task.sleep(for: .milliseconds(wait))
        guard inspectorPresented else { return }
        awayPane.look(in: view?.window)
        coveredPanel.cover(pane != .modules, in: view?.window)
      }
    }
  }

  /// crop's instance, which crop mode edits: crop has one
  /// (crop.c flags(), IOP_FLAGS_ONE_INSTANCE)
  var cropModule: ModuleState? { modules.first { $0.info.op == CropAspect.op && $0.info.instance == 0 } }

  /// Image > Crop can enter crop mode, or leave it
  var canCrop: Bool { gridShown ? gridHasSelection : imageOpen && cropModule != nil }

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
    angleStart = nil
    angleDrag = false
    angleTurned = false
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
    let changed = step("Reset \(crop.title)") {
      var changed = resetting(crop)
      if let (ashift, field) = angle, field.value != 0, let session,
         session.set(op: ashift.info.op, instance: ashift.info.instance, field: field.info.name, value: 0) {
        field.value = 0
        changed = true
      }
      return changed
    }
    if changed { edited() }
  }

  /// the Crop pane's Reset has something to take back
  var cropAtDefaults: Bool { (cropModule?.atDefaults ?? true) && cropAngle == 0 }

  // MARK: the angle (crop mode, design-adjust.md 4, C4)

  /// rotation: ashift's first instance, whose angle crop mode sets
  var ashiftModule: ModuleState? { modules.first { $0.info.op == Straighten.op && $0.info.instance == 0 } }

  /// the angle as the Crop pane shows it, clockwise in degrees as
  /// Lightroom's: ashift's rotation through the orientation. 0 with
  /// ashift off
  var cropAngle: Double {
    guard let m = ashiftModule, m.enabled, let field = m.field(named: Straighten.field) else { return 0 }
    return Straighten.shown(field.value, orientation: shownOrientation)
  }

  /// what an angle drag works from: the geometry of the frame on the
  /// canvas when it started, as a box drag works from its start box
  @ObservationIgnored private var angleStart: Straighten.Start?
  @ObservationIgnored private var angleDrag = false
  /// the drag under way changed the angle: its box goes to crop on release
  @ObservationIgnored private var angleTurned = false

  /// the geometry the canvas shows now, if a frame of crop mode turned
  /// as the edit is lies on top. the box drawn, which a drag or the
  /// arrow keys may have moved ahead of the engine, is the one kept
  private func angleGeometry() -> Straighten.Start? {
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
      angleDrag = true
      angleStart = angleGeometry()
      view?.straightenGrid = true
      return
    }
    guard angleDrag else { return }
    angleDrag = false
    if let start = angleStart, angleTurned { turnCrop(to: cropAngle, from: start, action: "Angle") }
    angleStart = nil
    angleTurned = false
    view?.cropPreview = nil
    view?.readout = nil
    view?.straightenGrid = false
  }

  /// the angle, as the Crop pane's slider and field set it, Lightroom's
  /// -45...45. the box keeps its shape and its place in the picture and
  /// stays inside it (Straighten.turned). in a drag, from where it started
  func setCropAngle(_ shown: Double, action: String = "Angle") {
    // a drag that began before a frame of crop mode arrived starts here
    if angleDrag, angleStart == nil { angleStart = angleGeometry() }
    guard let start = angleStart ?? angleGeometry() else { return }
    if angleDrag {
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

  private func clamped(_ shown: Double) -> Double {
    min(max(shown, Straighten.range.lowerBound), Straighten.range.upperBound)
  }

  /// a tick of the Angle slider's drag: the angle only, and the box the
  /// canvas draws for each frame's angle
  private func rotate(to shown: Double, from start: Straighten.Start) {
    guard cropping, let ashift = ashiftModule else { return }
    let shown = clamped(shown)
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
      angleTurned = true
    }
    // the angle over the box, as the slider moves it
    view?.showAngle(shown)
  }

  /// ashift's rotation and crop's box for the angle `shown`, in one batch
  /// and one step
  private func turnCrop(to shown: Double, from start: Straighten.Start, action: String) {
    guard cropping, let session, let ashift = ashiftModule, let crop = cropModule else { return }
    let shown = clamped(shown)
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
    guard let session else { return false }
    let fresh = edits.map { $0.0.untouched }
    let changed = step(action) {
      var changed = false
      for ((module, values), fresh) in zip(edits, fresh) {
        var touched = false
        for (name, value) in values {
          guard let field = module.field(named: name), field.value != value || !module.enabled,
                let stored = session.store(op: module.info.op, instance: module.info.instance, field: name, value: value)
          else { continue }
          field.value = stored
          touched = true
        }
        if touched { switchOn(module, fresh: fresh, keeping: Set(values.keys)) }
        changed = changed || touched
      }
      return changed
    }
    if changed { edited() }
    return changed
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
    let values = Dictionary(uniqueKeysWithValues: module.fields.map { ($0.info.name, $0.value) })
    let change = LocalContrast.switching(to: mode, from: values, memory: &module.localContrast)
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
  private(set) var picking: NegativePick?
  @ObservationIgnored private var pickingModule: ModuleState?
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
    picking = pick
    pickingModule = module
    view?.picking = true
    showPickedAreas()
  }

  /// stop waiting for an area
  func cancelPick() {
    picking = nil
    pickingModule = nil
    view?.picking = false
    showPickedAreas()
  }

  /// measure the whole image instead of an area
  func pickWholeImage() {
    guard let pick = picking, let module = pickingModule else { return }
    pickedAreas[pick] = nil
    cancelPick()
    measureNegative(module, pick)
  }

  /// an area was drawn on the canvas
  func picked(_ area: CGRect) {
    guard let pick = picking, let module = pickingModule else { return }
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

  private var filmHashes: FilmHashes {
    FilmHashes(modules.first { $0.info.id == "spektrafilm#0" }?.values ?? [:])
  }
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
    guard hashes != filmHashes, let module = modules.first(where: { $0.info.id == "spektrafilm#0" }) else { return }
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
    let changed = step("Turn Off \(title)") {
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
    if changed { edited() }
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

  /// all that the window shows of the photo is in the library: false if it
  /// could not be written. what is being typed is done, and the crop, as with
  /// Done. on a worker: a save waits for a render pass
  private func saveForExport() async -> Bool {
    guard let photo else { return false }
    let session = session
    endTyping()
    let areDetailsIn = await details.finished()
    if cropping, session === self.session {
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
    // not open yet: its edit may still be on its way there from last time
    guard let session else {
      await closings.closed(photo)
      return true
    }
    return await Task.detached(priority: .userInitiated) { session.saveToLibrary() }.value
  }

  /// write the edit to the library and the image's sidecar. it waits for
  /// a render pass in progress, up to a few hundred ms
  func save() {
    details.finish()
    marks.flush()
    session?.save()
  }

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
    var others: [String: [ParamRules.OtherModule]] = [:]
    for consulted in ParamRules.consulted(by: op) {
      others[consulted] = modules.filter { $0.info.op == consulted }.map { m in
        ParamRules.OtherModule(enabled: m.enabled,
                               values: Dictionary(uniqueKeysWithValues: m.fields.map { ($0.info.name, $0.value) }))
      }
    }
    return others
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

  /// the instance a new one was made for, to open in the inspector: an id
  /// the inspector clears once it opened it
  var openedInstance: String?

  /// Image > Reset All Settings can take the edit back to the image's
  /// start, and the edit is not there already
  var canResetAll: Bool { imageOpen && !gridShown && !cropping && !changingInstances && !atDefaults }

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
    modules.last { $0.info.op == FilmLevels.op && $0.info.multiNameHandEdited && $0.info.multiName == FilmLevels.name }
  }

  /// where the two sliders were put while the curve is being made
  private var filmLevelsMade: FilmLevels.Positions?

  /// the tones the film and paper chosen now can have
  private var stockTones: StockTones {
    guard let film, let module = modules.first(where: { $0.info.id == "spektrafilm#0" }) else { return .typical }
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
    if step(control.undoName, { write(levels) }) { edited() }
  }

  /// the curve at `levels`, in the caller's batch: on while either is off
  /// 0, and made the first time one is. false if nothing could be set
  private func write(_ levels: FilmLevels.Positions, enabled: Bool = true) -> Bool {
    guard let session else { return false }
    let tones = stockTones
    let on = enabled && !levels.isZero
    if let module = filmLevelsModule {
      for (name, value) in FilmLevels.setting(levels, values: curveValues(module), tones: tones) {
        guard let field = module.field(named: name),
              let stored = session.store(op: FilmLevels.op, instance: module.info.instance, field: name, value: value)
        else { continue }
        field.value = stored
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

  /// the modules with FilmLevels' new curve, once the engine has made it
  private func readFilmLevels() {
    guard let session else { return }
    Task {
      let infos = await Task.detached(priority: .userInitiated) { () -> [ModuleInfo] in
        session.sync()
        return session.modules()
      }.value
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
  /// then read the modules back once the engine has applied it: on a
  /// worker, as it waits for a pass in progress. `open` names the op whose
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
      let infos = await Task.detached(priority: .userInitiated) { () -> [ModuleInfo] in
        session.sync()
        return session.modules()
      }.value
      guard session === self.session else { return }
      changingInstances = false
      showInstances(infos, renumbered: !values)
      if values { showValues(infos) }
      if let open, let made = infos.first(where: { $0.op == open && !before.contains($0.id) }) {
        openedInstance = made.id
      }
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
    let changed = step(action ?? "\(enabled ? "Turn On" : "Turn Off") \(module.title)") {
      guard session.setEnabled(op: module.info.op, instance: module.info.instance, enabled) else { return false }
      switched(module, on: enabled, fresh: fresh)
      return true
    }
    if changed { edited() }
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
        guard let field = module.field(named: name), let stored = session.store(op: op, field: name, value: value)
        else { continue }
        field.value = stored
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

  private var orientationModule: ModuleState? {
    modules.first { $0.info.op == "flip" && $0.info.instance == 0 }
  }

  /// Image > Rotate Left and the rest can turn the open image
  var canTurn: Bool { imageOpen && !gridShown && orientationModule != nil }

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
    let changed = step(turn.title) {
      guard session.set(op: flip.info.op, field: field.info.name, value: next) else { return false }
      field.value = next
      switchOn(flip)
      turnCrop(turn)
      return true
    }
    if changed { edited() }
  }

  /// crop's rectangle, turned with the image, in the caller's batch. its
  /// switch stays as it was, as crop.c's handler adds its history item
  /// with the module's own enabled state
  private func turnCrop(_ turn: Orientation.Turn) {
    guard let session, let crop = modules.first(where: { $0.info.op == "crop" && $0.info.instance == 0 }) else { return }
    let fields = ["cx", "cy", "cw", "ch"].compactMap { crop.field(named: $0) }
    guard fields.count == 4 else { return }
    let v = fields.map(\.value)
    guard v != [0, 0, 1, 1] else { return }
    let e = Orientation.cropEdges((v[0], v[1], v[2], v[3]), after: turn)
    for (field, value) in zip(fields, [e.left, e.top, e.right, e.bottom]) {
      if let stored = session.store(op: crop.info.op, field: field.info.name, value: value) { field.value = stored }
    }
    // the engine switches a module on when a setting changes
    if !crop.enabled { _ = session.setEnabled(op: crop.info.op, false) }
  }

  /// one edit, one step of undo named `name`, if `body` changed something.
  /// its changes are queued as one batch
  private func step(_ name: String, _ body: () -> Bool) -> Bool {
    let body = {
      let tones = self.stockTones, curve = self.filmLevelsModule.map(self.curveValues)
      let changed = body()
      // another film or paper: Whites and Blacks keep their places, measured
      // from its white and black
      if changed, let curve, self.stockTones != tones, let module = self.filmLevelsModule,
         self.curveValues(module) == curve {
        let levels = FilmLevels.positions(curve, tones: tones)
        if !levels.isZero { _ = self.write(levels, enabled: module.enabled) }
      }
      return changed
    }
    if let undo { return undo.edit(name, body) }
    return session?.batch(body) ?? false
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

  /// the canvas size every benchmark runs at. render time follows the
  /// pixel count, and the window's size is whatever the user left it at:
  /// a 1176x881 pt canvas took 59 ms edit-to-screen where a small window
  /// had taken 24 ms, so runs at different sizes cannot be compared
  static let benchViewport = CGSize(width: 900, height: 600)

  /// how a benchmark runs: from the environment bench.sh sets, or from an
  /// automation command
  struct BenchOptions {
    /// "zoom": a pinch and pan gesture sweep; "curve": a tone curve point
    /// dragged; otherwise exposure
    var mode = ""
    /// full screen instead of the pinned benchViewport
    var fullScreen = false
    /// spektrafilm on, on its default film
    var film = false
    /// at 100%, about the center
    var actualSize = false
    /// "<op>.<field>": that setting dragged across its slider's span
    /// instead of exposure, on the op's last instance
    var drag = ""

    static var environment: BenchOptions {
      let env = ProcessInfo.processInfo.environment
      return BenchOptions(mode: env["DARKROOM_BENCH_MODE"] ?? "", fullScreen: env["DARKROOM_BENCH_WINDOW"] == "full",
                          film: env["DARKROOM_BENCH_FILM"] == "1", actualSize: env["DARKROOM_BENCH_ZOOM"] == "actual",
                          drag: env["DARKROOM_BENCH_DRAG"] ?? "")
    }
  }

  /// sweep exposure from the main thread at 120 Hz, as a fast drag would,
  /// and report latency, image updates and main thread stalls
  func benchmark(seconds: Double = 4, _ options: BenchOptions = .environment) async -> String {
    let setup = await prepareBenchmark(options)
    let memoryBefore = memoryReport()
    latencies = []
    passTimes = []
    isMeasuring = true
    defer { isMeasuring = false }
    framesPresented = 0
    let arrivedBefore = framesArrived
    let clock = ContinuousClock()
    let ticks = Int(seconds * 120)
    var worstTick = Duration.zero
    var lateTicks = 0
    var last = clock.now
    let exposure = modules.first { $0.info.id == "exposure#0" }
    let ev = exposure?.fields.first { $0.info.name == "exposure" }
    // DARKROOM_BENCH_MODE=curve: a point of tone curve's curve dragged up
    // and down instead, as the curve graph sends it
    let tone = options.mode == "curve"
      ? modules.first { $0.info.id == "tonecurve#0" } : nil
    let layout = CurveLayout.tonecurve
    // DARKROOM_BENCH_DRAG=<op>.<field>: that setting swept over the middle
    // of its slider's span, about its center
    let dragged: (module: ModuleState, field: FieldState, center: Double, amplitude: Double)? = {
      let parts = options.drag.split(separator: ".", maxSplits: 1).map(String.init)
      guard parts.count == 2, let module = modules.last(where: { $0.info.op == parts[0] }),
            let field = module.field(named: parts[1]),
            let range = SliderRange.of(field.info, op: module.info.op, display: nil)?.everyday else { return nil }
      return (module, field, (range.lowerBound + range.upperBound) / 2, (range.upperBound - range.lowerBound) * 0.4)
    }()
    let start = clock.now
    // as a slider drag is: one step of undo
    dragging(true)
    let slid = tone != nil ? nil : dragged?.field ?? ev
    slid?.slidFrom = slid?.value
    defer {
      slid?.slidFrom = nil
      dragging(false)
    }
    for i in 0..<ticks {
      let phase = Double(i) / Double(ticks) * 2 * .pi * 2
      if let tone {
        let value = { (name: String) in tone.field(named: name)?.value }
        var curve = layout.curve(0, value)
        let y = 0.5 + 0.2 * sin(phase)
        if let k = curve.nodes.firstIndex(where: { abs($0.x - 0.5) < 1e-6 }) {
          curve.move(k, to: CurvePoint(x: 0.5, y: y))
        } else {
          _ = curve.insert(CurvePoint(x: 0.5, y: y))
        }
        let values = layout.changes(0, to: curve, value)
        if !values.isEmpty { set(tone, values, action: tone.title) }
      } else if let dragged {
        set(dragged.module, dragged.field, value: dragged.center + dragged.amplitude * sin(phase))
      } else if let exposure, let ev { set(exposure, ev, value: 0.7 + 1.5 * sin(phase)) }
      try? await Task.sleep(until: start + .microseconds(8333 * (i + 1)), clock: clock)
      let now = clock.now
      worstTick = max(worstTick, now - last)
      if now - last > .microseconds(12500) { lateTicks += 1 }
      last = now
    }
    let elapsed = Double((clock.now - start).components.attoseconds) / 1e18
      + Double((clock.now - start).components.seconds)
    let arrived = framesArrived - arrivedBefore
    // the full-resolution frame that follows the drag's drafts
    let ended = clock.now
    var settled: Duration?
    while clock.now - ended < .seconds(3) {
      if view?.showsFullResolution == true { settled = clock.now - ended; break }
      try? await Task.sleep(for: .milliseconds(5))
    }
    try? await Task.sleep(for: .milliseconds(500))
    let sorted = latencies.sorted()
    func mean(_ d: [Duration]) -> String { d.isEmpty ? "-" : ms(d.reduce(.zero, +) / d.count) }
    func pct(_ p: Double) -> String { sorted.isEmpty ? "-" : ms(sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]) }
    return """
      sweep \(ticks) \(tone != nil ? "tone curve" : dragged != nil ? options.drag : "exposure") edits at 120 Hz, planned \(seconds)s, took \(String(format: "%.2f", elapsed))s
      image updates on screen: \(framesPresented) (\(String(format: "%.1f", Double(framesPresented) / elapsed)) per second)
      frames from the engine: \(arrived) (\(String(format: "%.1f", Double(arrived) / elapsed)) per second)
      edit->screen latency p50 \(pct(0.5)) p90 \(pct(0.9)) max \(pct(0.999))
      worst main-thread tick \(ms(worstTick)) (8.3 ms is on time), \(lateTicks) of \(ticks) ticks over 12.5 ms
      \(launch.report)
      per pass mean: render \(mean(passTimes.map(\.render))) upload \(mean(passTimes.map(\.upload))) main-thread hop \(mean(passTimes.map(\.hop)))
      viewport \(view.map { "\(Int($0.bounds.width))x\(Int($0.bounds.height)) pt" } ?? "-")\(setup)
      window \(windowReport)
      full resolution on screen \(settled.map(ms) ?? "never") after the last edit: \(view?.shownFrame ?? "-")
      memory before the sweep: \(memoryBefore)
      memory after: \(memoryReport())
      """
  }

  /// whether the window could be seen during the run, and whether the app
  /// was the active one: a covered window presents nothing
  private var windowReport: String {
    guard let window = view?.window else { return "-" }
    return "\(window.occlusionState.contains(.visible) ? "visible" : "occluded"), app \(NSApp.isActive ? "active" : "in the background")"
  }

  /// the process's resident size and footprint, and what the session's
  /// pipe caches hold, in MB
  func memoryReport() -> String {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    func mb(_ bytes: UInt64) -> String { "\(bytes / 1_000_000) MB" }
    let process = result == KERN_SUCCESS
      ? "RSS \(mb(info.resident_size)), footprint \(mb(info.phys_footprint))" : "RSS -"
    let cache = session.map { s in
      let bytes = s.cacheBytes
      return ", pipe cache full \(mb(bytes.full)) draft \(mb(bytes.draft))"
    } ?? ""
    return process + cache
  }

  /// wait for steady state (an image on screen, OpenCL started), then set
  /// the canvas up as the environment asks:
  /// - DARKROOM_BENCH_WINDOW=full: a full-screen window instead of the
  ///   pinned benchViewport
  /// - DARKROOM_BENCH_FILM=1: spektrafilm on, on its default film
  /// - DARKROOM_BENCH_ZOOM=actual: at 100%, about the center
  /// returns what was set up, for the report
  private func prepareBenchmark(_ options: BenchOptions) async -> String {
    while !hasImage || gpu == nil { try? await Task.sleep(for: .milliseconds(50)) }
    var setup = ""
    if options.fullScreen, let window = view?.window {
      // not restored at the next launch, which would start full screen
      window.isRestorable = false
      window.setFrameAutosaveName("")
      if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
      for _ in 0..<100 where !window.styleMask.contains(.fullScreen) {
        try? await Task.sleep(for: .milliseconds(50))
      }
      setup += ", full screen"
    } else {
      pinViewport(Self.benchViewport)
    }
    if options.film, let film = modules.first(where: { $0.info.id == "spektrafilm#0" }) {
      setEnabled(film, true)
      setup += ", spektrafilm on"
    }
    if options.actualSize {
      actualSize()
      setup += ", zoomed to 100%"
    }
    // settle, and let the changes render their frames
    try? await Task.sleep(for: .seconds(3))
    return setup
  }

  /// pinch in, pan around and pinch out at 120 Hz from the main thread, as
  /// a trackpad gesture does, and report how the main thread kept up and
  /// how many renders of the new view arrived meanwhile
  func benchmarkZoom(seconds: Double = 4, _ options: BenchOptions = .environment) async -> String {
    let setup = await prepareBenchmark(options)
    guard let view else { return "no view" }
    let clock = ContinuousClock()
    let ticks = Int(seconds * 120)
    var worstTick = Duration.zero, lateTicks = 0
    var gestureWork = Duration.zero, worstWork = Duration.zero
    let shown = (view.framesShown, view.regionsShown)
    let size = view.bounds.size, scale = view.window?.backingScaleFactor ?? 2
    let point = CGPoint(x: size.width * scale * 0.3, y: size.height * scale * 0.6)
    let zoomTicks = 0.25 * Double(ticks)
    var last = clock.now
    let start = clock.now
    for i in 0..<ticks {
      let t0 = clock.now
      switch Double(i) / Double(ticks) {
      // fit to about 100% and back, panning in circles between
      case ..<0.25: view.zoom(by: pow(1 / 0.15, 1 / zoomTicks), about: point)
      case ..<0.75:
        let a = Double(i) / 30
        view.pan(by: CGVector(dx: 40 * cos(a), dy: 40 * sin(a)))
      default: view.zoom(by: pow(0.15, 1 / zoomTicks), about: point)
      }
      let work = clock.now - t0
      gestureWork += work
      worstWork = max(worstWork, work)
      try? await Task.sleep(until: start + .microseconds(8333 * (i + 1)), clock: clock)
      let now = clock.now
      worstTick = max(worstTick, now - last)
      if now - last > .microseconds(12500) { lateTicks += 1 }
      last = now
    }
    let elapsed = Double((clock.now - start).components.attoseconds) / 1e18
      + Double((clock.now - start).components.seconds)
    return """
      gesture \(ticks) events at 120 Hz (pinch in, pan, pinch out), took \(String(format: "%.2f", elapsed))s
      frames from the engine meanwhile: \(view.framesShown - shown.0), zoomed regions among them \(view.regionsShown - shown.1)
      per event on the main thread: mean \(ms(gestureWork / ticks)) worst \(ms(worstWork))
      worst main-thread tick \(ms(worstTick)) (8.3 ms is on time), \(lateTicks) of \(ticks) ticks over 12.5 ms
      viewport \(Int(view.bounds.width))x\(Int(view.bounds.height)) pt\(setup)
      window \(windowReport)
      worst nextDrawable wait \(ms(MetalImageView.worstDrawableWait))
      """
  }

  /// how a gesture's events kept time on the main thread
  struct GestureTiming {
    var events = 0, lateTicks = 0
    var worstTick = Duration.zero, work = Duration.zero, worstWork = Duration.zero
    /// when the last event was handled
    var ended = ContinuousClock.now

    var summary: String {
      "\(lateTicks) of \(events) ticks over 12.5 ms, worst tick \(ms(worstTick)), per event mean \(ms(work / max(events, 1))) worst \(ms(worstWork))"
    }
  }

  /// `events` gesture events at 120 Hz from the main thread, each handled
  /// by `step` as the canvas's pinch and scroll handlers do
  func gesture(events: Int, _ step: (MetalImageView, Int) -> Void) async -> GestureTiming {
    var t = GestureTiming(events: events)
    guard let view else { return t }
    let clock = ContinuousClock()
    let start = clock.now
    var last = start
    for i in 0..<events {
      let t0 = clock.now
      step(view, i)
      let work = clock.now - t0
      t.work += work
      t.worstWork = max(t.worstWork, work)
      t.ended = clock.now
      try? await Task.sleep(until: start + .microseconds(8333 * (i + 1)), clock: clock)
      let now = clock.now
      t.worstTick = max(t.worstTick, now - last)
      if now - last > .microseconds(12500) { t.lateTicks += 1 }
      last = now
    }
    return t
  }

  /// a drag of the crop box in crop mode, as the mouse's would be: pressed
  /// on what `grab` names (the middle, an edge's middle or a corner),
  /// swung back and forth by up to `by` canvas points along a sine, ending
  /// out at `by`, then released. nil when the box is not on the canvas
  func cropDrag(_ grab: CropBox.Grab, by: CGVector, events: Int, shift: Bool, option: Bool,
                hold: Double = 0) async -> GestureTiming? {
    guard let view, let zoom = view.zoom, let box = view.cropBox else { return nil }
    // .move holds every edge: pressed in the middle, not at a corner
    let edge = grab == .move ? [] : grab
    let x = edge.contains(.left) ? box.minX : edge.contains(.right) ? box.maxX : box.midX
    let y = edge.contains(.top) ? box.minY : edge.contains(.bottom) ? box.maxY : box.midY
    let start = zoom.canvasPoint(CGPoint(x: x, y: y))
    let px = view.window?.backingScaleFactor ?? 2
    guard view.beginCropDrag(at: start) else { return nil }
    let timing = await gesture(events: events) { view, i in
      let swing = sin(Double.pi * 2.5 * Double(i + 1) / Double(events))
      view.moveCropDrag(to: CGPoint(x: start.x + by.dx * px * swing, y: start.y + by.dy * px * swing),
                        shift: shift, option: option)
    }
    // held where it ended, as a hand would at the canvas's edge
    if hold > 0 { try? await Task.sleep(for: .seconds(hold)) }
    view.endCropDrag()
    return timing
  }

  /// the Angle slider dragged as a person drags it: held, swung at 120 Hz
  /// along a sine up to `to` degrees and back, ending at `to`, let go
  func angleDrag(to angle: Double, events: Int) async -> GestureTiming? {
    guard cropping, angleGeometry() != nil else { return nil }
    let from = cropAngle
    let hold = controls.hold()
    defer { hold.end() }
    angleDragging(true)
    let timing = await gesture(events: events) { [self] _, i in
      let swing = sin(Double.pi * 2.5 * Double(i + 1) / Double(events))
      setCropAngle(from + (angle - from) * swing)
    }
    angleDragging(false)
    return timing
  }

  /// the straighten tool's line drawn from one canvas point to another
  func straightenLine(from a: CGPoint, to b: CGPoint) -> Bool {
    guard cropping, let view, angleGeometry() != nil else { return false }
    view.drawStraighten(from: a, to: b)
    return true
  }

  /// the same line drawn with mouse events sent to the window, as AppKit
  /// delivers a press, `steps` drags and a release: through the canvas's
  /// own mouse handling, without the screen's pointer. with the app in
  /// the background AppKit passes on a press with Command only (the click
  /// that would activate it otherwise does nothing)
  func straightenByMouse(from a: CGPoint, to b: CGPoint, steps: Int, command: Bool) -> Bool {
    guard cropping, let view, let window = view.window, angleGeometry() != nil else { return false }
    let scale = window.backingScaleFactor
    func location(_ p: CGPoint) -> NSPoint { view.convert(NSPoint(x: p.x / scale, y: p.y / scale), to: nil) }
    func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent? {
      NSEvent.mouseEvent(with: type, location: location(p), modifierFlags: command ? .command : [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
    }
    guard let down = event(.leftMouseDown, a) else { return false }
    window.sendEvent(down)
    for i in 1...max(1, steps) {
      let t = Double(i) / Double(max(1, steps))
      if let drag = event(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) {
        window.sendEvent(drag)
      }
    }
    if let up = event(.leftMouseUp, b) { window.sendEvent(up) }
    return true
  }

  /// a pinch about the canvas's center that ends at exactly `scale`
  func pinch(to scale: Double, events: Int) async -> GestureTiming {
    guard let view, let from = view.zoom?.scale, let canvas = view.zoom?.canvas else { return GestureTiming() }
    let point = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
    let factor = pow(scale / from, 1 / Double(events))
    return await gesture(events: events) { view, i in
      view.zoom(by: i == events - 1 ? scale / (view.zoom?.scale ?? scale) : factor, about: point)
    }
  }

  /// frames from the engine and how long each took to render, recorded
  /// while a benchmark asks
  @ObservationIgnored var arrivedFrames: [(region: FrameRegion, render: Duration)]?

  /// how long until every change has rendered and the canvas shows the
  /// full-resolution frame
  private func untilSettled(from start: ContinuousClock.Instant, limit: Duration = .seconds(5)) async -> Duration? {
    let clock = ContinuousClock()
    while clock.now - start < limit {
      if settled { return clock.now - start }
      try? await Task.sleep(for: .milliseconds(2))
    }
    return nil
  }

  /// zoom to 100% and pan there as gestures do, editing after each, and
  /// report how long each waits for the full-resolution frame and how big
  /// the regions the engine rendered were (bench mode "settle")
  func benchmarkSettle(rounds: Int = 3, _ options: BenchOptions = .environment) async -> String {
    var setup = await prepareBenchmark(options)
    guard let view, let exposure = modules.first(where: { $0.info.id == "exposure#0" }),
          let ev = exposure.fields.first(where: { $0.info.name == "exposure" }),
          let canvas = view.zoom?.canvas else { return "no image, or no exposure module" }
    setup += ", canvas \(Int(canvas.width))x\(Int(canvas.height)) px"
    let clock = ContinuousClock()
    var lines: [String] = []
    // the frames a phase brought: drafts, then the full-resolution one
    func frames() -> String {
      let f = arrivedFrames ?? []
      arrivedFrames = []
      guard !f.isEmpty else { return "no frames" }
      var groups: [(String, [Duration])] = []
      for (r, d) in f {
        let key = "\(r.width)x\(r.height)@\(String(format: "%.2f", r.scale))"
        if let i = groups.firstIndex(where: { $0.0 == key }) { groups[i].1.append(d) } else { groups.append((key, [d])) }
      }
      return groups.map { key, d in
        "\(d.count)x \(key) render \(d.count == 1 ? ms(d[0]) : "\(ms(d.min()!))-\(ms(d.max()!))")"
      }.joined(separator: "; ")
    }
    func t(_ d: Duration?) -> String { d.map(ms) ?? "never" }
    for round in 1...rounds {
      zoomToFit()
      _ = await untilSettled(from: clock.now)
      try? await Task.sleep(for: .milliseconds(300))
      arrivedFrames = []

      let zoom = await pinch(to: 1, events: 60)
      let zoomSettle = await untilSettled(from: zoom.ended)
      try? await Task.sleep(for: .milliseconds(300))
      let zoomFrames = frames()

      var start = clock.now
      set(exposure, ev, value: ev.value + 0.1)
      let editAfterZoom = await untilSettled(from: start)
      try? await Task.sleep(for: .milliseconds(300))
      let editAfterZoomFrames = frames()

      // to one side and down, a third and a sixth of the canvas
      let sign: Double = round % 2 == 0 ? -1 : 1
      let step = CGVector(dx: sign * canvas.width / 3 / 60, dy: canvas.height / 6 / 60)
      let pan = await gesture(events: 60) { view, _ in view.pan(by: step) }
      let panSettle = await untilSettled(from: pan.ended)
      try? await Task.sleep(for: .milliseconds(300))
      let panFrames = frames()

      start = clock.now
      set(exposure, ev, value: ev.value - 0.1)
      let editAfterPan = await untilSettled(from: start)
      try? await Task.sleep(for: .milliseconds(300))
      let editAfterPanFrames = frames()

      start = clock.now
      set(exposure, ev, value: ev.value + 0.05)
      let secondEdit = await untilSettled(from: start)
      try? await Task.sleep(for: .milliseconds(300))
      let secondEditFrames = frames()

      lines.append("""
        round \(round):
          pinch fit->100%: \(zoom.summary)
            full resolution \(t(zoomSettle)) after its last event; frames: \(zoomFrames)
          edit after the zoom: full resolution \(t(editAfterZoom)) after it; frames: \(editAfterZoomFrames)
          pan at 100%: \(pan.summary)
            full resolution \(t(panSettle)) after its last event; frames: \(panFrames)
          edit after the pan: full resolution \(t(editAfterPan)) after it; frames: \(editAfterPanFrames)
          another edit: full resolution \(t(secondEdit)) after it; frames: \(secondEditFrames)
        """)
    }
    arrivedFrames = nil
    zoomToFit()
    return """
      settle: \(rounds) rounds of pinch to 100% (60 events at 120 Hz), edit, pan (60 events), edit, edit
      viewport \(Int(view.bounds.width))x\(Int(view.bounds.height)) pt\(setup)
      window \(windowReport)
      \(lines.joined(separator: "\n"))
      memory after: \(memoryReport())
      """
  }

  /// resizes the window so the canvas is `size`, without saving that as
  /// the window's frame: a benchmark should not leave the user's window
  /// small
  func pinViewport(_ size: CGSize) {
    guard let view, let window = view.window else { return }
    window.setFrameAutosaveName("")
    var content = window.contentRect(forFrameRect: window.frame).size
    content.width += size.width - view.bounds.width
    content.height += size.height - view.bounds.height
    window.setContentSize(content)
  }

  private func presented(_ generation: UInt64) {
    if !launch.over, hasImage {
      launch.framePresented()
      launch.finish()
    }
    // its frames have numbers of their own
    guard !before.shown, let last = edits.last(where: { $0.generation <= generation }) else { return }
    latency = .now - last.at
    if isMeasuring { latencies.append(.now - last.at) }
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
  @AppStorage(StatsView.key) private var showStats = true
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
      .overlay(alignment: .bottomTrailing) {
        if !model.interfaceHidden {
          VStack(alignment: .trailing, spacing: 8) {
            AddingNote(model: model)
            CardNote(model: model)
            ExportProgress(export: model.export)
          }
          .padding(16)
        }
      }
      .overlay {
        if let busy = model.busy, !model.gridShown || model.opensFile {
          ProgressView(busy)
            .padding(20)
            .background(OverlayBackground(), in: .rect(cornerRadius: 12))
            .environment(\.colorScheme, .dark)
        }
      }
      FilmstripPanel(model: model)
      // the marks are the library's: a photo whose file is gone has them too
      if model.barShown, model.gridShown || model.imageOpen || model.problem != nil { BottomBar(model: model) }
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
          }
          .fixedSize()
          .padding(24)
          .background(OverlayBackground(), in: .rect(cornerRadius: 12))
          .environment(\.colorScheme, .dark)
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
        Button("OK") {}
      } message: {
        Text(model.error?.message ?? "")
      }
      .sheet(isPresented: Bindable(model.export).showingSheet) {
        ExportSheet(export: model.export, profiles: model.outputProfiles, imageCount: 1)
      }
      .sheet(item: $model.card) { CardSheet(model: model, offer: $0) }
      .modifier(RenameSheetHost(model: model))
      .alert(model.export.failure?.title ?? "", isPresented: Bindable(model.export).showingFailure) {
        Button("OK") {}
      } message: {
        Text(model.export.failure?.message ?? "")
      }
      // one for both: of two on a view only the last works
      .fileImporter(isPresented: $model.importing,
                    allowedContentTypes: model.choosing == .folder ? [.folder] : [.image, .rawImage, .folder],
                    allowsMultipleSelection: true) { result in
        if case .success(let urls) = result { model.open(urls) }
      }
      .fileDialogConfirmationLabel(model.choosing == .folder ? "Add" : "Open")
      .dropDestination(for: URL.self) { urls, _ in
        model.open(urls)
        return !urls.isEmpty
      }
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
          let report = switch ProcessInfo.processInfo.environment["DARKROOM_BENCH_MODE"] {
          case "zoom": await model.benchmarkZoom()
          case "settle": await model.benchmarkSettle()
          default: await model.benchmark()
          }
          try? report.write(toFile: out, atomically: true, encoding: .utf8)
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
        .keyboardShortcut(.defaultAction)
      Button("Cancel") { model.cancelPick() }
        .keyboardShortcut(.cancelAction)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(OverlayBackground(), in: .rect(cornerRadius: 12))
    .environment(\.colorScheme, .dark)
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
  @AppStorage(StatsView.key) private var showStats = true
  @AppStorage(backgroundKey) private var background = CanvasBackground.standard

  var body: some Commands {
    // before the inspector's group, with a divider of its own: a Section
    // after the empty toolbar group drew one above and two below
    CommandGroup(before: .sidebar) {
      Button("Zoom In") { model.zoomIn() }
        .keyboardShortcut("+")
        .disabled(!model.zoomState.canZoomIn || model.gridShown)
      Button("Zoom Out") { model.zoomOut() }
        .keyboardShortcut("-")
        .disabled(!model.zoomState.canZoomOut || model.gridShown)
      Button("Zoom to Fit") { model.zoomToFit() }
        .keyboardShortcut("0")
        .disabled(!model.zoomState.canZoomOut || model.gridShown)
      Button("Actual Size") { model.actualSize() }
        .keyboardShortcut("1")
        .disabled(!model.zoomState.hasImage || model.zoomState.isActualSize || model.gridShown)
      Divider()
      Toggle("Before/After", isOn: Binding(get: { model.before.shown }, set: { _ in model.toggleBefore() }))
        .keyboardShortcut("\\", modifiers: [])
        .disabled(!model.canShowBefore)
      Divider()
      // both ends; a dash while Adjust's triangles have one of them on
      Toggle("Show Clipping", sources: [$showHighlights, $showShadows], isOn: \.self)
        .keyboardShortcut("j", modifiers: [])
      // a JPEG or a camera-demosaiced raw has no photosites to read
      Toggle("Show Raw Clipping", isOn: $showRawClipping)
        .keyboardShortcut("j", modifiers: .shift)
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
      let hasPhoto = !model.gridShown || model.gridHasSelection
      // Lightroom's keys for both
      ForEach(PhotoGridLayout.Style.allCases, id: \.self) { style in
        // the key shows the grid as it was last
        Toggle(style.title, isOn: Binding(get: { model.gridShown && model.gridStyle == style }, set: { _ in model.showGrid(style) }))
          .keyboardShortcut(model.gridStyle == style ? KeyboardShortcut("g", modifiers: []) : nil)
      }
      Toggle("Detail", isOn: Binding(get: { !model.gridShown }, set: { _ in model.openInGrid(nil) }))
        .keyboardShortcut("d", modifiers: [])
        .disabled(!hasPhoto)
      Menu("Sort By") { SortItems(model: model) }
      Divider()
      ForEach(InspectorMode.allCases, id: \.self) { mode in
        Toggle(mode.title, isOn: Binding(get: { model.chrome.shownMode == mode }, set: { _ in model.press(mode) }))
          .keyboardShortcut(KeyEquivalent(mode.key), modifiers: [])
          .disabled(!hasPhoto || mode == .crop && !model.canCrop)
      }
      Divider()
      // the system's own key. its own item stays disabled while the window is
      // in the background, as the inspector's does
      Button(model.chrome.sidebarTitle) { model.toggleSidebar() }
        .keyboardShortcut("s", modifiers: [.command, .control])
      Button(model.chrome.filmstripTitle) { model.toggleFilmstrip() }
        .keyboardShortcut("/", modifiers: [])
        .disabled(model.gridShown)
      Button(model.chrome.inspectorTitle) { model.toggleInspector() }
        .keyboardShortcut("i", modifiers: [.command, .option])
        .disabled(model.gridShown)
      Button(model.chrome.allTitle) { model.toggleInterface() }
        .keyboardShortcut("f", modifiers: [])
        .disabled(model.gridShown ? !hasPhoto : !model.imageOpen && !model.chrome.allHidden)
    }
  }
}

/// render time and latency. its own view: they change every frame, and
/// read by the window's root view they re-laid out the whole window.
/// View > Hide Render Stats takes it out of the window, so nothing
/// observes them; the model still keeps them for the automation channel
/// and bench.sh
struct StatsView: View {
  /// shown, a preference kept across launches; on by default
  static let key = "showRenderStats"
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
    .background(OverlayBackground(), in: .rect(cornerRadius: 8))
    .environment(\.colorScheme, .dark)
    .padding()
  }

  private func ms(_ d: Duration) -> String { Darkroom.ms(d) }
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

/// an opaque neutral gray for panels over the image: a material would blur
/// the photo's colors into them, right where they are being judged. dark
/// in either appearance, as the canvas around the image is, so what is on
/// it is drawn in the dark appearance: in light, black text on it was
/// 1.9:1
struct OverlayBackground: ShapeStyle {
  func resolve(in environment: EnvironmentValues) -> Color {
    Color(.sRGBLinear, white: 0.05)
  }
}

func ms(_ d: Duration) -> String {
  String(format: "%.1f ms", Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
}

