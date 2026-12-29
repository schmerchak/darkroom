import AppKit
import DarktableKit
import SwiftUI
import UniformTypeIdentifiers

/// the app's side of the automation channel (DarktableKit's
/// AutomationChannel): test scripts send it the commands a user gives with
/// the mouse and keyboard, and it carries them out through the same code
/// the controls and menus call, so that a test needs neither the screen
/// nor the keyboard focus. off unless DARKROOM_AUTOMATION names a socket.
/// every command answers at once; `wait` is how a script waits
@MainActor
final class Automation {
  let model: EditorModel
  private var channel: AutomationChannel?
  /// App Nap would slow a background app's timers and render thread
  private var activity: NSObjectProtocol?

  private init(model: EditorModel) { self.model = model }

  static func start(model: EditorModel) -> Automation? {
    guard let path = AutomationChannel.socketPath() else { return nil }
    guard AlertMute.swallowed != nil else {
      FileHandle.standardError.write(Data("automation channel off: the alert sound is not muted\n".utf8))
      return nil
    }
    let automation = Automation(model: model)
    do {
      automation.channel = try AutomationChannel(path: path) { [automation] request in
        await automation.handle(request)
      }
    } catch {
      FileHandle.standardError.write(Data("automation channel off: \(error)\n".utf8))
      return nil
    }
    // the user's Mac may still sleep; only App Nap is held off
    automation.activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "automated test run")
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                           queue: .main) { [automation] _ in
      MainActor.assumeIsolated { automation.channel?.stop() }
    }
    automation.protectUserWindow()
    return automation
  }

  /// a test run moves and resizes the window: none of that may become
  /// the frame the user's next launch restores. run.sh starts automation
  /// runs with -ApplePersistenceIgnoreState YES, so that they neither
  /// restore nor save the window's state (a window made unrestorable
  /// instead left a state with no window to reopen, and the user's next
  /// launch came up with none). each run starts at the benchmark's size
  private func protectUserWindow() {
    Task {
      while model.window == nil { try? await Task.sleep(for: .milliseconds(20)) }
      model.window?.setFrameAutosaveName("")
      model.pinViewport(EditorModel.benchViewport)
    }
  }

  func handle(_ r: AutomationRequest) async -> AutomationResponse {
    defer { endEvent() }
    switch r.command {
    case "ping": return .success(["pid": .number(Double(getpid()))])
    case "state": return .success(state())
    case "modules": return .success(["modules": .array(model.modules.map(describe))])
    case "get": return get(r)
    case "set": return set(r)
    case "type": return typeIn(r)
    case "reset": return reset(r)
    case "aspect": return aspect(r)
    case "enable", "toggle": return await enable(r)
    case "expand": return await expand(r)
    case "instance": return instance(r)
    case "open": return r.bool("stall") == true ? await openMeasuringStall(r) : open(r)
    case "add": return await add(r)
    case "look":
      // as a disk that comes, or a click on the "folder"
      model.newPhotos.look(in: r.string("folder"), asks: r.string("folder") != nil)
      return .success([:])
    case "card": return card(r)
    case "photosapp": return photosApp(r)
    case "photos": return await photos(r)
    case "photo": return photo(r)
    case "library": return library(r)
    case "switches": return await switches(r)
    case "previews": return previews(r)
    case "placements": return placements(r)
    case "panel": return panel(r)
    case "wait": return await wait(r)
    case "search": return search(r)
    case "results": return .success(results())
    case "listed": return listing(r)
    case "favorites": return favorites(r)
    case "pipeline": return pipeline(r)
    case "section": return section(r)
    case "select": return select(r)
    case "undo", "redo": return await undo(r.command == "redo", r)
    case "rotate": return rotate(r)
    case "zoom": return zoom(r)
    case "mode": return await mode(r)
    case "chrome": return await chrome(r)
    case "crop": return await crop(r)
    case "cropdrag": return await cropDrag(r)
    case "cropangle": return await cropAngle(r)
    case "pinch": return await pinch(r)
    case "pan": return await pan(r)
    case "scroll": return await scroll(r)
    case "menu": return await menu(r)
    case "snapshot": return await snapshot(r)
    case "draft": return draft(r)
    case "window": return window(r)
    case "appearance": return appearance(r)
    case "pick": return pick(r)
    case "film": return await film(r)
    case "profile": return profile(r)
    case "tint": return tint(r)
    case "adjust": return adjust(r)
    case "histogram": return histogram(r)
    case "info": return info(r)
    case "marks": return await marks(r)
    case "settings": return settings(r)
    case "albums": return albums(r)
    case "mac": return await mac(r)
    case "before": return before(r)
    case "choices": return choices(r)
    case "click": return click(r)
    case "hold": return hold(r)
    case "key": return await key(r)
    case "keyloop": return keyLoop()
    case "focus": return focus(r)
    case "strip": return await strip(r)
    case "grid": return await grid(r)
    case "context": return await context(r)
    case "drag": return await drag(r)
    case "notifications": return await notifications(r)
    case "bench": return await bench(r)
    case "dismiss": return dismiss(r)
    case "export": return await export(r)
    case "quit":
      Task {
        try? await Task.sleep(for: .milliseconds(50))
        // from the run loop, as ⌘Q comes: a quit that waits (for the last
        // image to close) runs a loop of its own, and inside a task the
        // main queue it waits on would never run
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
      }
      return .success([:])
    default: return .failure("unknown command \"\(r.command)\"; apple/scripts/appstate has them")
    }
  }

  /// each command is one user action, so one step of undo. the window's
  /// undo manager groups what is registered during one event, and AppKit
  /// closes the group once it has handled the event: commands come with
  /// none, so the group stayed open and two edits sent a second apart
  /// were undone together. an application-defined event, posted to this
  /// app only, ends each command as a click's end would. (closing the
  /// group by hand, endUndoGrouping, threw at the next registration)
  private func endEvent() {
    guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                         context: nil, subtype: 0, data1: 0, data2: 0) else { return }
    NSApp.postEvent(event, atStart: false)
  }

  // MARK: reading

  /// what a person would see: the window and whether it shows, any alert,
  /// the image and its frames, the inspector, undo
  func state() -> [String: JSONValue] {
    var s: [String: JSONValue] = [
      "pid": .number(Double(getpid())),
      "active": .bool(NSApp.isActive),
      "frontmost": .string(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"),
      "title": .string(model.title),
      "starting": .bool(model.starting),
      "imageOpen": .bool(model.imageOpen),
      "framesArrived": .number(Double(model.framesArrived)),
      "framesPresented": .number(Double(model.framesPresented)),
      "rendered": .bool(model.framesArrived > 0 && model.busy == nil),
      "settled": .bool(model.settled),
      "frame": .string(model.shownFrame),
      "gpu": model.gpu.map { .bool($0) } ?? .null,
      "zoom": .object(["canZoomIn": .bool(model.zoomState.canZoomIn), "canZoomOut": .bool(model.zoomState.canZoomOut),
                       "actualSize": .bool(model.zoomState.isActualSize), "fit": .bool(model.zoomState.isFit),
                       "stop": model.zoomState.stop.map { .number($0) } ?? .null]),
      "before": beforeState(),
      "orientation": .string(String(describing: model.shownOrientation)),
      "canvasBusy": .bool(model.canvasBusy),
      "beeps": .number(Double(AlertMute.swallowed ?? 0)),
    ]
    if let photo = model.photo { s["photo"] = .number(Double(photo)) }
    if let problem = model.problem { s["problem"] = .string(String(describing: problem)) }
    if let busy = model.busy { s["busy"] = .string(busy) }
    if let t = model.renderTime { s["renderMs"] = .number(milliseconds(t)) }
    if let l = model.latency { s["latencyMs"] = .number(milliseconds(l)) }
    if let alert = alert() { s["alert"] = alert }
    if !model.finder.shown.isEmpty { s["shownInFinder"] = .array(model.finder.shown.map { .string($0) }) }
    if let window = model.window {
      s["window"] = .object([
        "visible": .bool(window.occlusionState.contains(.visible)),
        "onActiveSpace": .bool(window.isOnActiveSpace),
        "key": .bool(window.isKeyWindow),
        "frame": .string(NSStringFromRect(window.frame)),
        "number": .number(Double(window.windowNumber)),
        "minimized": .bool(window.isMiniaturized),
        "focused": .string(window.firstResponder.map { String(describing: type(of: $0)) } ?? "-"),
        "focusedView": focusedView(in: window),
      ])
    }
    let inspector = model.inspector
    var search: [String: JSONValue] = ["text": .string(inspector.filter)]
    if inspector.searching {
      search["results"] = .number(Double(currentResults().count))
      if let selection = inspector.selection { search["selection"] = .string(selection) }
    }
    s["search"] = .object(search)
    s["expanded"] = .array(inspector.expanded.sorted().map { .string($0) })
    s["focusedModule"] = model.focusedModule.map { .string($0.id) } ?? .null
    if let r = inspector.revealed { s["revealed"] = .string(r.id) }
    s["export"] = exportState()
    s["chrome"] = chromeState()
    s["crop"] = cropState()
    s["marks"] = marksState()
    s["removing"] = removingState()
    s["pasting"] = pastingState()
    s["albums"] = albumsState()
    if let u = model.undoManager {
      s["undo"] = .object(["canUndo": .bool(u.canUndo), "undoName": .string(u.undoActionName),
                           "canRedo": .bool(u.canRedo), "redoName": .string(u.redoActionName)])
    }
    return s
  }

  private func failuresJSON(_ failures: [FileFailure]) -> JSONValue {
    .array(failures.map { .object(["name": .string($0.name), "reason": .string($0.reason)]) })
  }

  /// photos on their way to the Trash, out of the library or back, and what a
  /// notification says
  private func removingState() -> JSONValue {
    let removing = model.removing
    return .object([
      "running": .bool(removing.isRunning),
      "progress": removing.progress.map { .string($0.summary) } ?? .null,
      "trouble": removing.trouble.map { .string($0.summary) } ?? .null,
      "failures": failuresJSON(removing.trouble?.failures ?? []),
    ])
  }

  /// the button in the toolbar, its toast and its history. "do": "open" or
  /// "close" the history, "clear" it, "click" the toast, "details" of the newest
  /// with failures; "press" a button by its
  /// title, of the newest one that has it. "pointer": over the toast or not.
  /// "stays": a toast's seconds from now on. for what no feature tells just now:
  /// "post" a message, with "details" and "problem", or "running", a text, with
  /// "fraction", and "ended", with a text or null, both of "line" (1). with
  /// `stall` the main thread is watched
  private func notifications(_ r: AutomationRequest) async -> AutomationResponse {
    let all = model.notifications
    var problem: String?
    let answer = await measuringStall(r) {
      if let stays = r.number("stays") { all.toastStays = .seconds(stays) }
      if let on = r.bool("pointer") { all.hold(.pointer, on) }
      let line = testLines[r.count("line", default: 1, limit: 9), default: all.line()]
      testLines[r.count("line", default: 1, limit: 9)] = line
      let details = r.arguments["details"]?.array?.compactMap(\.string) ?? [], isProblem = r.bool("problem") == true
      func message(_ text: String) -> Notifications.Message {
        .init(text, details: details, isProblem: isProblem, failures: isProblem ? [FileFailure(path: "/a/a.jpg", reason: "It can’t be read.")] + (r.arguments["files"]?.array?.compactMap(\.string) ?? []).map { FileFailure(path: $0, reason: "It can’t be opened.") } : [])
      }
      if let text = r.string("post") { all.post(message(text)) }
      if let text = r.string("running") { line.running(text, r.number("fraction"), stop: .init(help: "Stop.") { line.ended(message("Stopped.")) }) }
      if let ended = r.arguments["ended"] { line.ended(ended.string.map(message)) }
      if let title = r.string("press") {
        let offer = all.history.lazy.flatMap { all.offers(of: $0) }.first { $0.title == title }
        if let offer { all.take(offer) } else if let stop = all.history.lazy.compactMap({ $0.progress?.stop }).first(where: { $0.title == title }) { stop() } else {
          problem = "no button \(title)"
        }
      }
      switch r.string("do") {
      case nil: break
      case "open": all.open()
      case "close": all.close()
      case "clear": all.clear()
      case "click": if let toast = all.toast { all.open(at: toast.id) } else { problem = "no toast" }
      case "details": if let entry = all.history.first(where: { $0.message?.failures.isEmpty == false }) { all.toggleFailures(of: entry.id) } else { problem = "no failures" }
      default: problem = "do: open, close, clear, click or details"
      }
    }
    if let problem { return .failure(problem) }
    return .success(answer.merging(notificationsState()) { a, _ in a })
  }

  private func notificationsState() -> [String: JSONValue] {
    let all = model.notifications, button = NotificationsButton.current
    func describe(_ entry: Notifications.Entry) -> JSONValue {
      let progress = entry.progress, message = entry.message
      return .object([
        "text": .string(progress?.text ?? message?.text ?? ""), "running": .bool(entry.isRunning), "fraction": progress?.fraction.map { .number($0) } ?? .null,
        "details": .array(message?.details.map { .string($0) } ?? []), "problem": .bool(message?.isProblem == true), "failures": failuresJSON(message?.failures ?? []),
        "buttons": .array((progress?.stop.map { [$0.title] } ?? all.offers(of: entry).map(\.title)).map { .string($0) }),
      ])
    }
    let ring: JSONValue = switch all.ring {
    case .none: .null
    case .unknown: "unknown"
    case .part(let done): .number(done)
    }
    func onScreen(_ view: NSView) -> JSONValue {
      view.window.map { .string(NSStringFromRect($0.convertToScreen(view.convert(view.bounds, to: nil)))) } ?? .null
    }
    return [
      "toast": all.toast.map(describe) ?? .null, "unseen": .bool(all.hasUnseen), "ring": ring, "open": .bool(all.isOpen),
      "history": .array(all.history.map(describe)), "unfolded": .number(Double(all.unfolded.count)),
      // what is in the window of it
      "button": button.map(onScreen) ?? .null, "said": button.flatMap { $0.accessibilityValue() as? String }.map { .string($0) } ?? .null,
      "toastWindow": button?.toast.window.map { .object(["frame": .string(NSStringFromRect($0.frame)), "number": .number(Double($0.windowNumber)), "alpha": .number($0.alphaValue)]) } ?? .null,
      "historyWindow": button?.history?.contentViewController?.view.window.map { .object(["frame": .string(NSStringFromRect($0.frame)), "number": .number(Double($0.windowNumber))]) } ?? .null,
    ]
  }
  private lazy var testLines: [Int: Notifications.Line] = [:]

  private func albumsState() -> JSONValue {
    .object([
      "albums": .object(Dictionary(uniqueKeysWithValues: model.library.albums.map { ($0.name, .number(Double($0.count))) })),
      "naming": model.naming.map { .string($0.name) } ?? .null,
      "running": .bool(model.albums.isRunning),
      "trouble": model.albums.trouble.map { .string($0) } ?? .null,
    ])
  }

  /// "do": new, the button at the section; rename and delete, the context
  /// menu of `album`; add, its item in Image > Add to Album; name, what was
  /// typed in the field, with Return
  private func albums(_ r: AutomationRequest) -> AutomationResponse {
    let album = model.library.albums.first { $0.name == r.string("album") }
    switch (r.string("do"), album) {
    case (nil, _): break
    case ("new", _): model.newAlbum()
    case ("name", _):
      guard model.naming != nil, let name = r.string("name") else { return .failure("nothing is being named, or no name") }
      model.endNaming(name)
    case ("rename", let album?): model.rename(album)
    case ("delete", let album?): model.albums.delete(album)
    case ("add", let album?):
      guard model.canRemove else { return .failure("the menu item is off") }
      model.add(to: album)
    default: return .failure("do: new, name, or rename, delete or add with an album")
    }
    return .success(["albums": albumsState()])
  }

  /// This Mac in the sidebar: its rows, and the folder that is looked at.
  /// "open" and "close": a triangle, by its folder's path; "drives": as macOS
  /// tells of one that came or went. a click on a row is library's "choose"
  private func mac(_ r: AutomationRequest) async -> AutomationResponse {
    if let path = r.string("open") ?? r.string("close") {
      guard let folder = model.macs.rows.first(where: { $0.path == path }) else { return .failure("no row \(path)") }
      if r.string("open") != nil { await model.macs.open(folder) } else { model.macs.close(folder) }
    }
    if r.bool("drives") == true { await model.drivesChanged() }
    let browsed = model.browsed
    return .success([
      "rows": .array(model.macs.rows.map {
        .object(["path": .string($0.path), "name": .string($0.name), "open": .bool($0.isOpen),
                 "trouble": $0.trouble.map { .string(String(describing: $0)) } ?? .null])
      }),
      "path": browsed.path.map { .string($0) } ?? .null,
      "reading": .bool(browsed.isReading),
      "trouble": browsed.trouble.map { .string(String(describing: $0)) } ?? .null,
      "adding": .bool(model.admission.isRunning),
      "canCopy": .bool(model.canCopySettings),
    ])
  }

  private func pastingState() -> JSONValue {
    let pasting = model.pasting
    return .object([
      "groups": .array(SettingsGroups.each.filter { pasting.groups.contains($0.group) }.map { .string($0.title) }),
      "hasCopy": .bool(pasting.hasCopy),
      "running": .bool(pasting.isRunning),
      "progress": pasting.progress.map { .string($0.summary) } ?? .null,
      "trouble": pasting.trouble.map { .string($0.summary) } ?? .null,
    ])
  }

  /// "groups": the titles checked in the bar's gear menu. "do": copy, its
  /// button; paste, its menu item; stop, its notification's button
  private func settings(_ r: AutomationRequest) -> AutomationResponse {
    if case .array(let titles)? = r.arguments["groups"] {
      let named = titles.compactMap { title in SettingsGroups.each.first { .string($0.title) == title }?.group }
      guard named.count == titles.count else { return .failure("groups: \(SettingsGroups.each.map(\.title))") }
      model.pasting.groups = SettingsGroups(named)
    }
    switch r.string("do") {
    case nil: break
    case "copy":
      guard model.barShown, model.canCopySettings else { return .failure("the button is not there, or off") }
      model.copySettings()
    case "paste":
      guard model.canPasteSettings else { return .failure("the menu item is off") }
      model.pasteSettings()
    case "stop": model.pasting.stop()
    default: return .failure("do: copy, paste or stop")
    }
    return .success(["pasting": pastingState()])
  }

  /// a click in the bottom bar: "star" 1 to 5, "flag" pick or reject, or
  /// "label" by its name or none. "stall" as in grid
  private func marks(_ r: AutomationRequest) async -> AutomationResponse {
    let marks = model.marks
    var answer: [String: JSONValue] = [:]
    let star = r.arguments["star"]?.number.map(Int.init), flag = r.string("flag"), label = r.string("label")
    if star != nil || flag != nil || label != nil {
      guard model.barShown, marks.image != nil else { return .failure("the bottom bar is not there") }
    }
    if let star {
      guard PhotoMarks.ratings.dropFirst().contains(star) else { return .failure("star: 1 to 5") }
      answer = await measuringStall(r) { marks.click(star: star) }
    }
    if let flag {
      guard let f = [PhotoFlag.pick, .reject].first(where: { String(describing: $0) == flag }) else { return .failure("flag: pick or reject") }
      answer = await measuringStall(r) { model.flag(marks.clicked(f)) }
    }
    if let label {
      let l = ColorLabel.allCases.first { String(describing: $0) == label }
      guard l != nil || label == "none" else { return .failure("no label \"\(label)\"") }
      answer = await measuringStall(r) { marks.set(l) }
    }
    answer["marks"] = marksState()
    return .success(answer)
  }

  /// the bottom bar's Before/After button: "shown" true or false clicks it
  /// if it is the other way
  private func before(_ r: AutomationRequest) -> AutomationResponse {
    if let to = r.bool("shown"), to != model.before.shown {
      guard model.barShown, model.canShowBefore else { return .failure("Before/After is disabled, or the bottom bar is not there") }
      model.toggleBefore()
    }
    return .success(["before": beforeState()])
  }

  /// asked for, and on the canvas
  private func beforeState() -> JSONValue {
    .object(["shown": .bool(model.before.shown), "onCanvas": .bool(model.before.onCanvas)])
  }

  /// the photo's marks as the bottom bar and the menus have them, and what
  /// is told of a change where the bar is hidden
  private func marksState() -> JSONValue {
    let m = model.marks.marks
    return .object(["stars": .number(Double(m.stars)), "flag": .string(String(describing: m.flag)),
                    "label": m.label.map { .string(String(describing: $0)) } ?? .null,
                    "bar": .bool(model.showsBar),
                    "badge": model.marks.badge.map { .string(($0.content.map { String(describing: $0) } ?? "selected") + ($0.photos > 1 ? " \($0.photos)" : "")) } ?? .null])
  }

  /// the app's error alert, or any sheet or modal window, with its text
  private func alert() -> JSONValue? {
    if model.showingError, let error = model.error {
      return .object(["title": .string(error.title), "message": .string(error.message)])
    }
    if model.export.showingFailure, let failure = model.export.failure {
      return .object(["title": .string(failure.title), "message": .string(failure.message)])
    }
    if let alert = model.quitAlert { return .object(["title": .string(alert.messageText), "message": .string(alert.informativeText)]) }
    if let sheet = model.window?.attachedSheet { return .object(["sheet": .string(sheet.title)]) }
    if let modal = NSApp.modalWindow { return .object(["modal": .string(modal.title)]) }
    return nil
  }

  private func describe(_ m: ModuleState) -> JSONValue {
    .object(["id": .string(m.id), "op": .string(m.info.op), "title": .string(m.title), "enabled": .bool(m.enabled)])
  }

  /// by id ("exposure#0"), by op (its first instance), or by title
  private func module(_ name: String?) -> ModuleState? {
    guard let name else { return nil }
    return model.modules.first { $0.id == name }
      ?? model.firstInstance(of: name)
      ?? model.modules.first { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }
  }

  private func noModule(_ r: AutomationRequest) -> AutomationResponse {
    model.imageOpen
      ? .failure("no module \"\(r.string("module") ?? "")\"; `modules` lists them")
      : .failure("no image is open")
  }

  private func field(_ r: AutomationRequest, of m: ModuleState) -> FieldState? {
    r.string("field").flatMap { m.field(named: $0) }
  }

  private func noField(_ r: AutomationRequest, of m: ModuleState) -> AutomationResponse {
    .failure("\(m.id) has no field \"\(r.string("field") ?? "")\"")
  }

  private func wasSet(_ m: ModuleState, _ field: FieldState) -> [String: JSONValue] {
    ["module": .string(m.id), "field": .string(field.info.name), "value": .number(field.value)]
  }

  /// what a module header's disclosure does: open or close the module,
  /// or with "all" every module listed, as an Option-click. "stall" as chrome
  private func expand(_ r: AutomationRequest) async -> AutomationResponse {
    guard let m = module(r.string("module")) else { return noModule(r) }
    let ids = listed().map(\.id)
    var answer = await measuringStall(r) {
      model.disclose(m, open: r.bool("on") ?? true, all: r.bool("all") == true, listed: ids)
    }
    answer["expanded"] = .array(model.inspector.expanded.sorted().map { .string($0) })
    return .success(answer)
  }

  private func get(_ r: AutomationRequest) -> AutomationResponse {
    guard let m = module(r.string("module")) else { return noModule(r) }
    var fields: [String: JSONValue] = [:]
    for f in m.fields where r.string("field") == nil || f.info.name == r.string("field") {
      fields[f.info.name] = .number(f.value)
    }
    if let name = r.string("field"), fields.isEmpty { return .failure("\(m.id) has no field \"\(name)\"") }
    var answer = describe(m).object ?? [:]
    answer["fields"] = .object(fields)
    if let name = r.string("field"), let field = m.field(named: name) {
      answer.merge(presentation(m, field)) { $1 }
    }
    return .success(answer)
  }

  /// a number as its row shows it: the text in its field and the span of
  /// its slider, in the parameter's units, as FieldControl lays them out
  /// `adjust`: shown as that Adjust control shows it, else as the module's row
  private func presentation(_ m: ModuleState, _ field: FieldState,
                            adjust: (Adjust.Control, Adjust.ToneMapper?)? = nil) -> [String: JSONValue] {
    let values = m.values
    let rowDisplay = ParamRules.display(of: field.info, op: m.info.op, values: values)
    let display = adjust.map { Adjust.display(of: $0.0, field: field.info, row: rowDisplay, toneMapper: $0.1) } ?? rowDisplay
    var out: [String: JSONValue] = [
      "shown": .string(ValueFormat.of(field.info, display: display).format(display?.shown(field.value) ?? field.value)
                       + (display?.unit ?? "")),
    ]
    if let row = SliderRange.of(field.info, op: m.info.op, display: rowDisplay) {
      let range = adjust.map { Adjust.span(of: $0.0, row: row) } ?? row
      let span = range.span(showing: field.value)
      out["slider"] = .array([.number(span.lowerBound), .number(span.upperBound)])
      // a centered slider's knob, -1...1 (CenteredSlider)
      if let (control, mapper) = adjust,
         let center = Adjust.sliderCenter(of: control, field: field.info, row: rowDisplay, toneMapper: mapper) {
        out["position"] = .number(CenteredSlider(center: center).position(of: field.value, in: span))
      }
      out["limits"] = .array([.number(range.limits.lowerBound), .number(range.limits.upperBound)])
    }
    return out
  }

  /// text typed into a setting's number field and committed: read in the
  /// units it shows, kept exactly, held to the parameter's limits
  private func typeIn(_ r: AutomationRequest) -> AutomationResponse {
    guard let m = module(r.string("module")) else { return noModule(r) }
    guard let field = field(r, of: m) else { return noField(r, of: m) }
    let values = m.values
    let display = ParamRules.display(of: field.info, op: m.info.op, values: values)
    guard let range = ParamRules.sliderRange(of: field.info, op: m.info.op, values: values) else {
      return .failure("\(m.id) \(field.info.name) has no number field with a slider")
    }
    guard let text = r.string("text"),
          let value = range.typed(text, display: display, format: ValueFormat.of(field.info, display: display)) else {
      return .failure("type needs \"text\" that is a number")
    }
    model.set(m, field, value: value)
    return .success(wasSet(m, field).merging(presentation(m, field)) { $1 })
  }

  /// a setting's Reset to Default (its context menu), or with no field
  /// the module's reset button
  private func reset(_ r: AutomationRequest) -> AutomationResponse {
    guard let m = module(r.string("module")) else { return noModule(r) }
    guard r.string("field") != nil else {
      model.reset(m)
      return .success(["module": .string(m.id)])
    }
    guard let field = field(r, of: m) else { return noField(r, of: m) }
    let display = ParamRules.display(of: field.info, op: m.info.op, values: m.values)
    model.set(m, field, value: display?.defaultValue ?? field.info.defaultValue)
    return .success(wasSet(m, field).merging(presentation(m, field)) { $1 })
  }

  /// crop's aspect menu, by name ("3:2, 4x6, 35mm"), the start of one
  /// ("3:2", "square"), or "turn" for its landscape/portrait switch
  private func aspect(_ r: AutomationRequest) -> AutomationResponse {
    guard let m = module(r.string("module") ?? CropAspect.op), m.info.op == CropAspect.op else {
      return .failure("aspect is crop's; no crop module")
    }
    guard let choice = r.string("aspect") else {
      return .failure("aspect needs \"aspect\": a name from the menu, the start of one, or turn")
    }
    if choice == "turn" {
      let d = m.field(named: "ratio_d")?.value ?? 0, n = m.field(named: "ratio_n")?.value ?? 0
      guard CropAspect.turns(d: d, n: n) else { return .failure("the orientation switch is hidden: freehand or square") }
      model.turnCrop(m)
    } else {
      guard let preset = CropAspect.presets.first(where: { $0.name.localizedCaseInsensitiveCompare(choice) == .orderedSame })
              ?? CropAspect.presets.first(where: { $0.name.lowercased().hasPrefix(choice.lowercased()) })
      else { return .failure("no aspect \"\(choice)\": \(CropAspect.presets.map(\.name).joined(separator: "; "))") }
      model.setCropAspect(m, preset)
    }
    let values = m.values
    let d = values["ratio_d"] ?? 0, n = values["ratio_n"] ?? 0
    var answer: [String: JSONValue] = [
      "module": .string(m.id),
      "aspect": .string(CropAspect.preset(d: d, n: n)?.name ?? CropAspect.customName(d: d, n: n)),
      "fields": .object(values.filter { ["ratio_d", "ratio_n"] .contains($0.key) || CropAspect.boxFields.contains($0.key) }
        .mapValues { .number($0) }),
    ]
    if let input = model.cropInput {
      answer["input"] = .array([.number(input.width), .number(input.height)])
      if CropAspect.turns(d: d, n: n) { answer["portrait"] = .bool(CropAspect.portrait(d: d, input: input)) }
    }
    return .success(answer)
  }

  // MARK: acting, as the controls do

  /// a slider or other control set to a value: EditorModel.set, as the
  /// inspector's controls call it, so one step of undo
  private func set(_ r: AutomationRequest) -> AutomationResponse {
    guard let m = module(r.string("module")) else { return noModule(r) }
    guard let field = field(r, of: m) else { return noField(r, of: m) }
    guard let value = r.number("value") else { return .failure("set needs a number \"value\"") }
    model.set(m, field, value: value)
    return .success(wasSet(m, field).merging(["enabled": .bool(m.enabled)]) { $1 })
  }

  /// a module's switch in its header. "stall" as chrome
  private func enable(_ r: AutomationRequest) async -> AutomationResponse {
    guard let m = module(r.string("module")) else { return noModule(r) }
    let on = r.command == "toggle" ? !m.enabled : (r.bool("on") ?? true)
    var answer = await measuringStall(r) { model.switchFromHeader(m, on: on) }
    answer["module"] = .string(m.id)
    answer["enabled"] = .bool(m.enabled)
    return .success(answer)
  }

  /// a module header's instance menu: what the engine makes of it shows
  /// in `modules` once it has been applied
  private func instance(_ r: AutomationRequest) -> AutomationResponse {
    guard let m = module(r.string("module")) else { return noModule(r) }
    guard !model.changingInstances else { return .failure("an instance change is still being applied (its menu is disabled)") }
    switch r.string("action") {
    case "new", "duplicate":
      guard m.info.canMultiInstance else { return .failure("\(m.id) cannot have instances (New Instance is disabled)") }
      model.newInstance(of: m, duplicate: r.string("action") == "duplicate")
    case "delete":
      guard m.instances > 1 else { return .failure("\(m.id) is its module's only instance (Delete is disabled)") }
      model.deleteInstance(m)
    case "up", "down":
      let up = r.string("action") == "up"
      guard up ? m.info.canMoveLater : m.info.canMoveEarlier else { return .failure("Move \(up ? "Up" : "Down") is disabled") }
      model.moveInstance(m, up: up)
    case "rename":
      // the Rename… sheet's name, as its Rename button takes it
      model.renameInstance(m, to: r.string("name") ?? "")
    case "hide", "show":
      // Hide Module / Show Module: a preference, by op
      model.inspector.setHidden(m.info.op, r.string("action") == "hide")
      return .success(["module": .string(m.id), "hiddenOps": .array(model.inspector.hiddenOps.sorted().map { .string($0) })])
    case "favorite", "unfavorite":
      // Add to Favorites / Remove from Favorites: a preference, by op
      model.inspector.setFavorite(m.info.op, r.string("action") == "favorite")
      return .success(["module": .string(m.id), "favorites": .array(model.inspector.favorites.map { .string($0) }),
                       "hiddenOps": .array(model.inspector.hiddenOps.sorted().map { .string($0) })])
    default: return .failure("instance needs \"action\": new, duplicate, delete, up, down, rename, hide, show, favorite or unfavorite")
    }
    return .success(["module": .string(m.id), "action": .string(r.string("action") ?? "")])
  }

  /// what File > Open does with the file the panel returns
  private func open(_ r: AutomationRequest) -> AutomationResponse {
    guard let path = r.string("path") else { return .failure("open needs a \"path\"") }
    guard FileManager.default.fileExists(atPath: path) else { return .failure("no file at \(path)") }
    model.open(URL(filePath: path))
    return .success(["opening": .string(path)])
  }

  /// File > Open, or a drop, of `paths`, files and folders; `cancel`: its
  /// notification's button. what is being added, or came of it. with `stall` it
  /// answers the main thread's worst stall in `after` seconds from then on
  private func add(_ r: AutomationRequest) async -> AutomationResponse {
    if r.bool("cancel") == true { model.adding.cancel() }
    var answer: [String: JSONValue] = [:]
    if let paths = r.arguments["paths"]?.array {
      let urls = paths.compactMap(\.string).map { URL(filePath: $0) }
      guard !urls.isEmpty else { return .failure("add needs \"paths\"") }
      if r.bool("stall") == true {
        answer = await measuringStall(after: r.seconds("after", default: 2)) { model.open(urls) }
      } else {
        model.open(urls)
      }
    }
    switch model.adding.phase {
    case .idle: answer["phase"] = "idle"
    case .running(let done, let found, let isLooking):
      answer["phase"] = "running"
      answer["done"] = .number(Double(done))
      answer["found"] = .number(Double(found))
      answer["looking"] = .bool(isLooking)
    case .finished(let report):
      answer["phase"] = "finished"
      answer["summary"] = .string(report.summary)
      answer["added"] = .number(Double(report.added.count))
      answer["known"] = .number(Double(report.known.count))
      answer["canceled"] = .bool(report.isCanceled)
      answer["failed"] = failuresJSON(report.failures)
    }
    return .success(answer)
  }

  /// File > Open with the main thread watched until `after` seconds (default
  /// 1.5) past the opened image's first frame, so that the inspector filling
  /// in counts too
  private func openMeasuringStall(_ r: AutomationRequest) async -> AutomationResponse {
    guard let path = r.string("path") else { return .failure("open needs a \"path\"") }
    guard FileManager.default.fileExists(atPath: path) else { return .failure("no file at \(path)") }
    let name = URL(filePath: path).lastPathComponent
    guard name != model.title else { return .failure("\(name) is open already: open another file to tell the two apart") }
    let clock = ContinuousClock(), timeout = Duration.seconds(r.seconds("timeout", default: 30))
    var start = clock.now, framed: Duration?, alerted: JSONValue?
    var answer = await measuringStall(after: r.seconds("after", default: 1.5)) {
      start = clock.now
      model.open(URL(filePath: path))
    } until: {
      while clock.now - start < timeout {
        alerted = alert()
        if alerted != nil { return false }
        if model.imageOpen, model.title == name, model.busy == nil, model.framesArrived > 0 {
          framed = clock.now - start
          return true
        }
        try? await Task.sleep(for: .milliseconds(10))
      }
      return false
    }
    if let alerted { return .failure("an alert is open", ["alert": alerted, "state": .object(state())]) }
    guard let framed else { return .failure("timed out waiting for \(name) to open", ["state": .object(state())]) }
    answer["frameMs"] = .number(milliseconds(framed))
    return .success(answer)
  }

  /// the library's photos by name, or those of the folder that ends in
  /// `folder`, which gets a row in the sidebar: the window steps through them from now on
  private func photos(_ r: AutomationRequest) async -> AutomationResponse {
    var source = PhotoSource.all
    if let name = r.string("folder") {
      guard let folder = await PhotoLibrary.folders().first(where: { $0.path.hasSuffix(name) }) else {
        return .failure("no folder \(name)")
      }
      source = .folder(folder.path)
      // a photo opened by itself adds no row, and only a row can be chosen
      if model.library.folder(source) == nil {
        guard let row = await model.folderRows.take([URL(filePath: folder.path)]).first else { return .failure("no row") }
        source = .folder(row.path)
        await model.library.load()
      }
    }
    await model.library.choose(source, by: PhotoOrder(key: .name))
    return .success(["photos": .array(model.library.list.photos.map {
      .object(["id": .number(Double($0.id)), "name": .string($0.name), "version": .number(Double($0.version))])
    })])
  }

  /// a click on a row of the sidebar: what the app does with the press, and
  /// then the list's own part, which a window in the background leaves out.
  /// what went wrong, or nil
  private func click(_ source: PhotoSource) -> String? {
    guard let list = sidebar() else { return "no sidebar" }
    let library = model.library
    // a section's header is a row too, and all there is of a collapsed one
    let open = model.openSections
    func section(_ section: SidebarSection, _ sources: [PhotoSource?]) -> [PhotoSource?] { [nil] + (open.contains(section) ? sources : []) }
    let rows = section(.library, library.libraryRows)
      + section(.ratings, PhotoSource.ratings)
      + (library.years.isEmpty ? [] : section(.date, library.dateRows))
      + section(.albums, library.albums.map { .album($0.id) } + (model.naming.map { $0.album == nil ? [nil] : [] } ?? []))
      + (library.folders.isEmpty ? [] : section(.folders, library.folders.map(\.source)))
    let row = rows.firstIndex(of: source) ?? (open.contains(.mac) ? macRow(source, in: list) : nil)
    guard let row, row < list.numberOfRows else { return "no such row" }
    list.scrollRowToVisible(row)
    let r = list.rect(ofRow: row), at = list.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
    guard let down = list.window?.mouse(.leftMouseDown, at) else { return "no event" }
    AppDelegate.pressed(down, model)
    list.window?.makeFirstResponder(list)
    if list.selectedRow != row { list.selectRowIndexes([row], byExtendingSelection: false) }
    return nil
  }

  /// counted from the end, where This Mac is: a folder with trouble has a row
  /// for it
  private func macRow(_ source: PhotoSource, in list: NSTableView) -> Int? {
    var rows: [PhotoSource?] = []
    for folder in model.macs.rows {
      rows.append(folder.source)
      if folder.isOpen, folder.trouble != nil || folder.isSlow { rows.append(nil) }
    }
    return rows.firstIndex(of: source).map { list.numberOfRows - rows.count + $0 }
  }

  private func sidebar() -> NSTableView? {
    guard model.sidebarPresented, let window = model.window else { return nil }
    return views(under: window.contentView).lazy.compactMap { $0 as? NSTableView }.first(where: AppDelegate.isSidebar)
  }

  /// the sidebar: its rows and which is chosen, and the photos listed.
  /// "choose": a click on a row (`click`): all, picked, rejected,
  /// recentlyAdded, lastImport, "rated:" and the stars, "date:2026" or "date:2026-12", the end of a folder's path or "album:" and its name. "show": the same by a note's Show, with which the
  /// photo in the window stays. "collapse" and "expand": a section, whose open
  /// ones are "sections". it answers at once
  private func library(_ r: AutomationRequest) -> AutomationResponse {
    let library = model.library
    let names: [(String, PhotoSource)] = [("all", .all), ("picked", .picked), ("rejected", .rejected), ("recentlyAdded", .recentlyAdded)]
      + PhotoSource.ratings.enumerated().map { ("rated:\(5 - $0.offset)", $0.element) }
      + (library.lastImport.map { [("lastImport", $0)] } ?? []) + library.folders.map { ($0.path, $0.source) }
      + library.albums.map { ("album:\($0.name)", .album($0.id)) } + model.macs.rows.map { ("mac:\($0.path)", $0.source) }
    let dates = library.years.flatMap { y in
      [("date:\(y.year)", y.source, y.count)] + y.months.map { ("date:\(y.year)-\($0.month)", $0.source, $0.count) }
    }
    if let name = r.string("choose") ?? r.string("show") {
      guard let row = (names + dates.map { ($0.0, $0.1) }).first(where: { $0.0 == name }) ?? names.first(where: { $0.0.hasPrefix("/") && $0.0.hasSuffix(name) }) else {
        return .failure("no row \(name)")
      }
      if r.string("show") != nil { model.show(row.1) } else if !model.sidebarPresented { model.choose(row.1) } else if let failure = click(row.1) { return .failure(failure) }
    }
    if let name = r.string("collapse") ?? r.string("expand") {
      guard let section = SidebarSection(rawValue: name) else { return .failure("sections: \(SidebarSection.allCases.map(\.rawValue))") }
      model.setOpen(section, r.string("expand") != nil)
    }
    return .success([
      "loaded": .bool(library.isLoaded),
      "sections": .array(SidebarSection.allCases.filter(model.openSections.contains).map { .string($0.rawValue) }),
      // as drawn: the row that is marked as chosen, of how many
      "row": .number(Double(sidebar()?.selectedRow ?? -1)),
      "rowCount": .number(Double(sidebar()?.numberOfRows ?? 0)),
      "rowInSight": .bool(sidebar().map { $0.selectedRow >= 0 && $0.visibleRect.contains($0.rect(ofRow: $0.selectedRow)) } ?? false),
      "selection": .string(names.first { $0.1 == library.selection }?.0 ?? dates.first { $0.1 == library.selection }?.0 ?? "-"),
      "counts": .object(Dictionary(uniqueKeysWithValues: names.filter { !$0.0.hasPrefix("/") && !$0.0.hasPrefix("album:") && !$0.0.hasPrefix("mac:") }.map { ($0.0, .number(Double(library.counts[$0.1] ?? -1))) })),
      "dates": .object(Dictionary(uniqueKeysWithValues: dates.map { ($0.0, .number(Double($0.2))) })),
      "openYears": .array(library.openYears.sorted().map { .number(Double($0)) }),
      "folders": .array(library.folders.map {
        .object(["path": .string($0.path), "count": .number(Double($0.count)), "detail": .string(library.details[$0.path] ?? ""),
                 "state": .string(library.states[$0.id].map { String(describing: $0) } ?? "-")])
      }),
      "photos": .array(library.list.photos.map {
        .object(["id": .number(Double($0.id)), "name": .string($0.name), "stars": .number(Double($0.marks.stars)),
                 "flag": .string(String(describing: $0.marks.flag)), "label": .string($0.marks.label?.title ?? "")])
      }),
    ])
  }

  /// to a photo of that list, by its id or so many places on. it answers at
  /// once: `wait settled` follows. "delay": from now on each takes so many
  /// seconds more to open
  private func photo(_ r: AutomationRequest) -> AutomationResponse {
    if let delay = r.number("delay") {
      model.openingDelay = .seconds(delay)
    } else if let by = r.number("by") {
      guard model.step(by: Int(by)) else { return .failure("the list ends here, or the photo is not in it") }
    } else {
      guard let id = r.number("id"), let next = model.library.list.photos.first(where: { $0.id == Int(id) }) else {
        return .failure("id: one that `photos` lists")
      }
      model.open(next)
    }
    return .success(["photo": model.photo.map { .number(Double($0)) } ?? .null, "title": .string(model.title)])
  }

  /// steps through the list `count` times. with `every`, so many ms apart, as
  /// a key held down does; without, each once the last photo is sharp and has
  /// rested for `rest` seconds. it answers per step the ms to the preview, to
  /// the open session and to the sharp frame, each as it was handed to the
  /// display, and the main thread's worst stall. `forget`: each photo's file
  /// is read anew. the list is walked back and forth
  private func switches(_ r: AutomationRequest) async -> AutomationResponse {
    guard model.library.list.photos.count > 1, model.photo != nil else { return .failure("no list: `photos`, then `photo`") }
    let count = r.count("count", default: 20, limit: 500)
    var by = Int(r.number("by") ?? 1)
    var stalls: [JSONValue] = [], busy: [JSONValue] = [], spells: [JSONValue] = [], stuck = 0
    model.switchTimes = []
    defer { model.switchTimes = nil }
    func step() {
      if !model.step(by: by) { by = -by; model.step(by: by) }
    }
    if let every = r.number("every") {
      let answer = await measuringStall(after: every * Double(count) / 1000 + r.seconds("after", default: 2)) {
        Task { @MainActor in
          let clock = ContinuousClock(), start = clock.now
          for i in 0..<count {
            step()
            try? await clock.sleep(until: start + .milliseconds(every) * (i + 1))
          }
        }
      }
      stalls = [answer["worstStallMs"] ?? .null]
      busy = [answer["busyMs"] ?? .null]
    } else {
      for _ in 0..<count {
        if r.bool("forget") == true, let next = model.photo(by: by) { await model.forget(photo: next.id) }
        let answer = await measuringStall(after: r.seconds("rest", default: 1)) { step() }
        let start = ContinuousClock.now
        while !model.settled, model.problem == nil, .now - start < .seconds(10) { try? await Task.sleep(for: .milliseconds(20)) }
        if !model.settled { stuck += 1 }
        stalls.append(answer["worstStallMs"] ?? .null)
        busy.append(answer["busyMs"] ?? .null)
        spells.append(answer["spells"] ?? .null)
      }
    }
    func ms(_ d: Duration?) -> JSONValue { d.map { .number(milliseconds($0)) } ?? .null }
    return .success(["steps": .array((model.switchTimes ?? []).map {
      .object(["photo": .number(Double($0.photo)), "preview": ms($0.preview), "opened": ms($0.opened), "sharp": ms($0.sharp),
               "leaving": ms($0.leaving), "taking": ms($0.taking), "large": ms($0.large), "render": .bool($0.largeIsRender)])
    }), "stalls": .array(stalls), "busy": .array(busy), "spells": .array(spells), "stuck": .number(Double(stuck)), "memory": .string(model.memoryReport()),
       "title": .string(model.title), "settled": .bool(model.settled)])
  }

  /// the large previews: `make` has one made of every photo listed, `forget`
  /// drops those in memory. whether anything is left to be made
  private func previews(_ r: AutomationRequest) -> AutomationResponse {
    guard let previews = model.previews else { return .failure("no GPU, or no window") }
    if r.bool("make") == true { previews.make(model.library.list.photos.map(\.id)) }
    if r.bool("forget") == true { previews.forgetAll() }
    return .success(["idle": .bool(previews.isIdle), "remaining": .number(Double(previews.remaining))])
  }

  /// where the canvas has put the photo in each drawing since the last call
  /// with `start`, or since the launch. "waits": the last photo, still
  private func placements(_ r: AutomationRequest) -> AutomationResponse {
    guard let view = model.view else { return .failure("no canvas") }
    let noted = view.placements ?? []
    view.placements = r.bool("start") == true ? [] : nil
    guard let first = noted.first?.at else { return .success(["drawn": .array([])]) }
    func numbers(_ v: Double...) -> JSONValue { .array(v.map { .number($0) }) }
    return .success(["drawn": .array(noted.map { p in
      .object(["ms": .number(milliseconds(p.at - first)), "photo": p.photo.map { .number(Double($0)) } ?? .null,
               "fade": .number(p.fade), "waits": .bool(p.isWaiting),
               "canvas": numbers(p.canvas.minX, p.canvas.minY, p.canvas.width, p.canvas.height),
               "drawable": numbers(p.drawable.width, p.drawable.height),
               "frames": .array(p.frames.map { f in
                 .object(["source": .string(f.source), "edges": numbers(f.rect.minX, f.rect.minY, f.rect.maxX, f.rect.maxY),
                          "texture": numbers(f.texture.width, f.texture.height),
                          "region": numbers(Double(f.region.x), Double(f.region.y), Double(f.region.width), Double(f.region.height)),
                          "scale": .number(f.region.scale), "image": numbers(f.region.imageSize.width, f.region.imageSize.height)])
               })])
    })])
  }

  /// what the inspector shows, and has since the last call with "start": each time
  /// it changed, when, whether that is the skeleton, how many of AppKit's
  /// views are in sight there, how tall the scrolled content is, and all of
  /// them with their places and values as one number
  private func panel(_ r: AutomationRequest) -> AutomationResponse {
    let noted = panelLooks, now = lookAtPanel()
    panelLooks = []
    panelWatch?.link?.invalidate()
    panelWatch = nil
    if r.bool("start") == true, let view = model.window?.contentView {
      let start = ContinuousClock.now
      panelWatch = EachFrame(of: view) { [weak self] in
        // not between an update and its drawing: the fields have the new
        // photo's values by then, in the last one's rows, and none of it is
        // on the screen
        guard let self, model.window?.viewsNeedDisplay == false else { return }
        let look = lookAtPanel()
        if panelLooks.last?.look != look { panelLooks.append((.now - start, look)) }
      }
    }
    return .success(["skeleton": .bool(now.skeleton), "views": .number(Double(now.views)), "looks": .array(noted.map { at, look in
      .object(["ms": .number(milliseconds(at).rounded()), "skeleton": .bool(look.skeleton), "views": .number(Double(look.views)),
               "height": .number(look.height), "look": .number(Double(look.digest))])
    })])
  }

  private struct PanelLook: Equatable {
    var skeleton = false
    var views = 0
    var height = 0.0
    var digest = 0
  }
  private var panelLooks: [(at: Duration, look: PanelLook)] = []
  private var panelWatch: EachFrame?

  /// before each frame of the display, when what was changed for the last one
  /// is laid out: between the two a change is seen in part
  @MainActor private final class EachFrame: NSObject {
    private(set) var link: CADisplayLink?
    private let run: () -> Void

    init(of view: NSView, _ run: @escaping () -> Void) {
      self.run = run
      super.init()
      let link = view.displayLink(target: self, selector: #selector(frame))
      link.add(to: .main, forMode: .common)
      self.link = link
    }

    @objc private func frame() { run() }
  }

  private func lookAtPanel() -> PanelLook {
    var look = PanelLook()
    // the split view's last part, beside the canvas
    var beside: NSView?, above: NSView? = model.view
    while let view = above, beside == nil {
      if let split = view as? NSSplitView, let last = split.arrangedSubviews.last,
         model.view?.isDescendant(of: last) == false { beside = last }
      above = view.superview
    }
    guard model.inspectorPresented, let panel = beside else { return look }
    look.skeleton = model.skeletonShown
    var hasher = Hasher()
    var stack = [panel]
    while let view = stack.popLast() {
      // a pane under another is all but transparent
      if view.isHidden || view.alphaValue < 0.1 || (view.layer?.opacity ?? 1) < 0.1 { continue }
      stack.append(contentsOf: view.subviews)
      let frame = view.convert(view.bounds, to: panel)
      // it is narrower as it slides in, over its content. the panes that wait
      // beside the window are farther off
      guard frame.minX >= 0, frame.minX < 480, frame.maxY > 0, frame.minY < panel.bounds.height else { continue }
      if let scroll = view as? NSScrollView, let document = scroll.documentView, !(document is NSTextView) {
        look.height = document.frame.height.rounded()
      }
      // scrollers come and go by themselves
      guard view.subviews.isEmpty || view is NSControl, !(view is NSScroller) else { continue }
      look.views += 1
      hasher.combine(String(describing: type(of: view)))
      for v in [frame.minX, frame.minY, frame.width, frame.height] { hasher.combine(Int(v.rounded())) }
      if let control = view as? NSControl { hasher.combine(control.stringValue) }
    }
    look.digest = abs(hasher.finalize() % 100_000)
    return look
  }

  /// typed into the search field, which is in Modules
  private func search(_ r: AutomationRequest) -> AutomationResponse {
    guard model.pane == .modules else { return .failure("no search field in \(model.pane.title); it is in Modules") }
    model.inspector.filter = r.string("text") ?? ""
    return .success(results())
  }

  private var showHidden: Bool { UserDefaults.standard.bool(forKey: HiddenSettings.key) }
  private var showHiddenModules: Bool { UserDefaults.standard.bool(forKey: HiddenModules.showKey) }

  /// the modules the inspector lists now, top down
  private func listed() -> [ModuleState] {
    model.inspector.visible(model, showHidden: showHidden, showHiddenModules: showHiddenModules)
  }

  /// the inspector's list: each module with whether the user hid it, as
  /// its header shows ("Hidden", grayed with Show Hidden Modules)
  private func listing(_ r: AutomationRequest) -> AutomationResponse {
    let hidden = model.inspector.hiddenOps
    let g = model.inspector.groups(model, showHidden: showHidden, showHiddenModules: showHiddenModules)
    return .success([
      "listed": .array(g.modules.map { m in
        var o: [String: JSONValue] = ["id": .string(m.id), "enabled": .bool(m.enabled),
                                      "group": .string(g.groups.group(of: m.id)?.rawValue ?? "")]
        if hidden.contains(m.info.op) { o["hidden"] = true; o["grayed"] = .bool(showHiddenModules) }
        return .object(o)
      }),
      "favorites": .array(model.inspector.favorites.map { .string($0) }),
      "pipeline": .array(g.groups.pipeline.map { .string($0) }),
      "pipelineOpen": .bool(g.pipelineOpen),
      "favoritesOpen": .bool(g.favoritesOpen),
      "modulesOpen": .bool(g.restOpen),
      "hiddenOps": .array(hidden.sorted().map { .string($0) }),
      "showHiddenModules": .bool(showHiddenModules),
    ])
  }

  /// the window's key view loop as Tab walks it from the first responder
  /// (nextValidKeyView), once round: each view's class, frame and whether
  /// it lies in the inspector's list (a table) or is its search field
  private func keyLoop() -> AutomationResponse {
    guard let window = model.window else { return .failure("no window yet") }
    var view = focus(in: window) ?? window.contentView
    var seen = Set<ObjectIdentifier>()
    var loop: [JSONValue] = []
    while let v = view?.nextValidKeyView, seen.insert(ObjectIdentifier(v)).inserted, loop.count < 500 {
      var o = describe(v, in: window)
      var a = v.superview
      while let s = a, !(s is NSTableView) { a = s.superview }
      if a != nil { o["inList"] = true }
      if v is PanelSearchField { o["searchField"] = true }
      loop.append(.object(o))
      view = v
    }
    // what could take the focus out of sight: SwiftUI moves it among its
    // own views without AppKit's loop, so the loop alone misses these
    let away = views(under: window.contentView).filter { $0.canBecomeKeyView && !isInSight($0) }
    return .success(["loop": .array(loop), "away": .array(away.map { .object(describe($0, in: window)) }),
                     "views": .array(focusable(in: window).map { .object(describe($0, in: window)) })])
  }

  /// what the keyboard focus can be on, of what is in sight
  private func focusable(in window: NSWindow) -> [NSView] {
    views(under: window.contentView).filter { $0.canBecomeKeyView && isInSight($0) }
  }

  /// `root` and what is in it, each view before its own and in their order,
  /// without what is in those `into` refuses
  private func views(under root: NSView?, into: (NSView) -> Bool = { _ in true }) -> [NSView] {
    var stack = root.map { [$0] } ?? [], found: [NSView] = []
    while let view = stack.popLast() {
      found.append(view)
      if into(view) { stack.append(contentsOf: view.subviews.reversed()) }
    }
    return found
  }

  private func isInSight(_ view: NSView) -> Bool {
    view.window?.contentView.map { view.convert(view.bounds, to: nil).intersects($0.bounds) } == true
  }

  /// the view the keys go to, the control for one that a field editor edits
  private func focus(in window: NSWindow) -> NSView? {
    let view = window.firstResponder as? NSView
    if let editor = view as? NSTextView, editor.isFieldEditor, let owner = editor.delegate as? NSView { return owner }
    return view
  }

  private func describe(_ view: NSView, in window: NSWindow) -> [String: JSONValue] {
    let frame = view.convert(view.bounds, to: nil)
    let height = window.contentView?.bounds.height ?? 0
    var o: [String: JSONValue] = [
      "class": .string(String(describing: type(of: view))),
      "frame": .array([frame.minX, height - frame.maxY, frame.width, frame.height].map { .number($0.rounded()) }),
    ]
    if let control = view as? NSControl { o["enabled"] = .bool(control.isEnabled) }
    return o
  }

  /// where the keyboard focus is: the view's frame in the window's
  /// content (points from its top left), the control a field editor edits
  /// for it, and whether it is enabled. tells a crop pane control from one
  /// of the panel under it
  private func focusedView(in window: NSWindow) -> JSONValue {
    focus(in: window).map { .object(describe($0, in: window)) } ?? .null
  }

  /// the favorite ops in order; "move" puts one at an index, as a drag
  /// among the favorites does
  private func favorites(_ r: AutomationRequest) -> AutomationResponse {
    if r.string("action") == "move" {
      guard let m = module(r.string("module")) else { return noModule(r) }
      guard model.inspector.favorites.contains(m.info.op) else { return .failure("\(m.info.op) is not a favorite") }
      model.inspector.moveFavorite(m.info.op, to: r.index("index") ?? 0)
    }
    return .success(["favorites": .array(model.inspector.favorites.map { .string($0) })])
  }

  /// the Image Pipeline group's disclosure, as clicking it does
  private func pipeline(_ r: AutomationRequest) -> AutomationResponse {
    let g = model.inspector.groups(model, showHidden: showHidden, showHiddenModules: showHiddenModules)
    if let open = r.bool("open") { model.inspector.setPipelineOpen(open, modified: g.pipelineModified) }
    let now = model.inspector.groups(model, showHidden: showHidden, showHiddenModules: showHiddenModules)
    return .success(["open": .bool(now.pipelineOpen), "modified": .bool(now.pipelineModified),
                     "stored": .bool(model.inspector.pipelineStored)])
  }

  /// the Favorites or Modules group's disclosure, as clicking it does
  private func section(_ r: AutomationRequest) -> AutomationResponse {
    let group: ModuleGroups.Group
    switch r.string("group") {
    case "favorites": group = .favorites
    case "modules": group = .rest
    // one of Adjust's sub-groups: "adjust.light"
    case let name? where name.hasPrefix("adjust."):
      guard let sub = Adjust.Group(rawValue: String(name.dropFirst("adjust.".count))) else {
        return .failure("no Adjust group \"\(name)\": \(Adjust.Group.allCases.map { "adjust.\($0.rawValue)" }.joined(separator: ", "))")
      }
      if let open = r.bool("open") { model.inspector.setAdjustOpen(sub, open) }
      return .success(["open": .bool(model.inspector.adjustOpen(sub))])
    default: return .failure("section takes \"group\": favorites, modules or adjust.<group>")
    }
    if let open = r.bool("open") { model.inspector.setSectionOpen(group, open) }
    return .success(["open": .bool(model.inspector.sectionOpen(group)),
                     "stored": .bool(model.inspector.sectionStored[group] ?? true)])
  }

  private func currentResults() -> [InspectorSearch.Result] {
    model.inspector.results(in: model, showHidden: showHidden)
  }

  private func results() -> [String: JSONValue] {
    let selection = model.inspector.selection
    return ["text": .string(model.inspector.filter), "results": .array(currentResults().map { r in
      var o: [String: JSONValue] = ["id": .string(r.id), "title": .string(r.title)]
      if let reason = r.reason { o["hidden"] = .string(reason) }
      if r.id == selection { o["selected"] = true }
      return .object(o)
    })]
  }

  /// a result clicked, or picked with the arrows and Return
  private func select(_ r: AutomationRequest) -> AutomationResponse {
    let results = currentResults()
    guard !results.isEmpty else { return .failure("no search results; `search` first") }
    let pick: InspectorSearch.Result?
    if let index = r.index("index") {
      pick = results.indices.contains(index) ? results[index] : nil
    } else if let id = r.string("id") {
      pick = results.first { $0.id == id } ?? results.first { $0.title.localizedCaseInsensitiveCompare(id) == .orderedSame }
    } else {
      pick = results.first
    }
    guard let pick else { return .failure("no such result; `results` lists them") }
    model.inspector.open(pick, in: model)
    return .success(["opened": .string(pick.id), "expanded": .array(model.inspector.expanded.sorted().map { .string($0) })])
  }

  /// Edit > Undo and Redo act on the window's undo manager
  private func undo(_ redo: Bool, _ r: AutomationRequest) async -> AutomationResponse {
    guard let u = model.undoManager else { return .failure("no undo manager: is the window up?") }
    let name = redo ? u.redoActionName : u.undoActionName
    guard redo ? u.canRedo : u.canUndo else { return .failure("nothing to \(redo ? "redo" : "undo")") }
    model.settleCropBox()
    var answer = await measuringStall(r) { if redo { u.redo() } else { u.undo() } }
    answer[redo ? "redid" : "undid"] = .string(name)
    return .success(answer)
  }

  /// the Image menu's items
  private func rotate(_ r: AutomationRequest) -> AutomationResponse {
    let turns: [String: Orientation.Turn] = ["left": .rotateLeft, "right": .rotateRight,
                                             "flipH": .flipHorizontal, "flipV": .flipVertical]
    guard let turn = turns[r.string("turn") ?? ""] else { return .failure("rotate needs \"turn\": left, right, flipH or flipV") }
    guard model.canTurn else { return .failure("the image cannot be turned now (the menu item is disabled)") }
    model.turn(turn)
    return .success(["orientation": .string(String(describing: model.shownOrientation))])
  }

  /// the View menu's zoom items, refused when the menu disables them
  private func zoom(_ r: AutomationRequest) -> AutomationResponse {
    switch r.string("to") {
    case "in": guard model.canZoomIn else { return .failure("Zoom In is disabled") }; model.zoomIn()
    case "out": guard model.canZoomOut else { return .failure("Zoom Out is disabled") }; model.zoomOut()
    case "fit": guard model.canZoomOut else { return .failure("Zoom to Fit is disabled") }; model.zoomToFit()
    case "actual":
      guard model.canZoomToActual else { return .failure("Actual Size is disabled") }
      model.actualSize()
    // the bottom bar's menu, by a stop's title
    case let title?:
      guard let stop = CanvasZoom.stops.first(where: { ZoomState.title(stop: $0) == title }) else { fallthrough }
      guard model.zoomState.allows(stop: stop) else { return .failure("\(title) is disabled") }
      model.zoom(toStop: stop)
    default: return .failure("zoom needs \"to\": in, out, fit, actual or a percentage of the bar's menu")
    }
    return .success(["zoom": state()["zoom"] ?? .null])
  }

  private func chromeState() -> JSONValue {
    var c: [String: JSONValue] = [
      "inspector": .bool(model.chrome.inspectorPresented), "interfaceHidden": .bool(model.chrome.interfaceHidden),
      "mode": .string(model.chrome.mode?.rawValue ?? "preview"), "panel": .string(model.chrome.panel.rawValue),
      "pane": .string(model.pane.rawValue), "shown": .bool(model.inspectorPresented),
    ]
    c["toolbar"] = .bool(model.chrome.toolbarShown)
    c["sidebar"] = .bool(model.sidebarPresented)
    c["filmstrip"] = .bool(model.filmstripShown)
    // the sidebar, the inspector, the filmstrip: as asked for, and in the window
    c["asked"] = .array([.bool(model.chrome.sidebarPresented), .bool(model.chrome.inspectorPresented), .bool(model.chrome.filmstripShown)])
    if let canvas = model.view.map({ $0.convert($0.bounds, to: nil) }), let width = model.window?.contentView?.bounds.width {
      c["visible"] = .array([.bool(canvas.minX > 100), .bool(canvas.maxX < width - 100),
                             .bool(canvas.minY > 60)])
    }
    c["sliding"] = .bool(model.view?.isResizing ?? false)
    c["undrawn"] = .number(Double(model.view?.layoutsUndrawn ?? 0))
    if let z = model.canvasZoom {
      c["canvas"] = .array([.number(z.canvas.width), .number(z.canvas.height)])
      c["scale"] = .number(z.scale)
      c["center"] = .array([.number(z.center.x), .number(z.center.y)])
      c["fitting"] = .bool(z.fitting)
    }
    return .object(c)
  }

  /// the inspector's modes as the toolbar's buttons switch them: a mode's
  /// is clicked unless it is on, and for "preview" the one that is on.
  /// "press" clicks whichever way it goes. "stall" as chrome
  private func mode(_ r: AutomationRequest) async -> AutomationResponse {
    let name = r.string("mode") ?? ""
    if name.isEmpty { return .success(["chrome": chromeState()]) }
    let to = InspectorMode(rawValue: name)
    guard to != nil || name == "preview" else { return .failure("mode takes adjust, crop, modules, info or preview") }
    guard to != .crop || model.canCrop else { return .failure("Crop is disabled: no image, or no crop module") }
    let on = model.chrome.allHidden ? nil : model.chrome.shownMode
    var answer = await measuringStall(r) {
      if let button = to ?? on, r.bool("press") == true || to != on { model.press(button) }
    }
    answer["chrome"] = chromeState()
    return .success(answer)
  }

  /// the View menu's Hide Inspector and Hide Interface, or Esc on the
  /// canvas, as the canvas gets it. with "stall", the main thread's worst
  /// stall from the action until "after" seconds past it (the animation
  /// and the canvas's resize), and the view before and after
  private func chrome(_ r: AutomationRequest) async -> AutomationResponse {
    let before = chromeState()
    let act: () -> Void
    switch r.string("action") ?? "" {
    case "inspector": act = { self.model.toggleInspector() }
    case "sidebar": act = { self.model.toggleSidebar() }
    case "filmstrip": act = { self.model.toggleFilmstrip() }
    case "interface":
      guard model.imageOpen || model.chrome.allHidden else { return .failure("Hide Interface is disabled: no image") }
      act = { self.model.toggleInterface() }
    case "esc":
      guard let window = model.window else { return .failure("no window yet") }
      guard takes(53, "\u{1b}", in: window) else { return .failure("nothing takes Esc now") }
      act = {
        // to the window's first responder, as a key press would go
        if let e = window.key(.keyDown, 53, "\u{1b}") { window.sendEvent(e) }
      }
    case "": return .success(["chrome": before])
    default: return .failure("chrome needs \"action\": inspector, sidebar, filmstrip, interface or esc")
    }
    var answer = await measuringStall(r, act)
    answer["before"] = before
    answer["chrome"] = chromeState()
    return .success(answer)
  }

  /// crop mode as a person enters and leaves it: Image > Crop (toggle), the
  /// toolbar's Crop, Done and Cancel, the pane's Reset. no action: where it
  /// stands. with "stall", the main thread's worst stall from the action
  /// until "after" seconds past it
  private func crop(_ r: AutomationRequest) async -> AutomationResponse {
    let act: () -> Void
    switch r.string("action") ?? "" {
    case "enter":
      guard model.canCrop else { return .failure("Crop is disabled: no image, or no crop module") }
      guard !model.cropping else { return .failure("already in crop mode") }
      act = { self.model.press(.crop) }
    case "toggle":
      guard model.canCrop else { return .failure("Image > Crop is disabled") }
      act = { self.model.press(.crop) }
    case "done", "cancel":
      guard model.cropping else { return .failure("not in crop mode") }
      let done = r.string("action") == "done"
      act = { self.model.endCrop(done: done) }
    case "reset":
      guard model.cropping else { return .failure("the Crop pane's Reset shows in crop mode only") }
      act = { self.model.resetCrop() }
    case "": return .success(["crop": cropState()])
    default: return .failure("crop needs \"action\": enter, done, cancel, toggle or reset")
    }
    var answer = await measuringStall(r, act)
    answer["crop"] = cropState()
    return .success(answer)
  }

  /// the most events a gesture plays: a minute at 120 Hz
  private static let events = 7200

  /// the crop box dragged as the mouse drags it (EditorModel.cropDrag),
  /// at 120 Hz: "grab" is move, left, top, right, bottom or a corner
  /// (topleft, ...); "dx", "dy" in canvas points; "events" (480 = 4 s);
  /// "hold" seconds held at the end before the release
  private func cropDrag(_ r: AutomationRequest) async -> AutomationResponse {
    guard model.cropping else { return .failure("not in crop mode") }
    let names: [String: CropBox.Grab] = [
      "move": .move, "left": .left, "top": .top, "right": .right, "bottom": .bottom,
      "topleft": [.left, .top], "topright": [.right, .top], "bottomleft": [.left, .bottom], "bottomright": [.right, .bottom],
    ]
    guard let grab = names[r.string("grab") ?? "move"] else { return .failure("grab: one of \(names.keys.sorted())") }
    let events = r.count("events", default: 480, limit: Self.events)
    guard let t = await model.cropDrag(grab, by: CGVector(dx: r.number("dx") ?? 0, dy: r.number("dy") ?? 0), events: events,
                                       shift: r.bool("shift") ?? false, option: r.bool("option") ?? false,
                                       hold: r.seconds("hold", default: 0))
    else { return .failure("the crop box is not on the canvas yet") }
    var answer = gestureAnswer(t)
    // the release's commit: the params set, and what they change on screen
    if r.bool("stall") == true { answer["released"] = .object(await measuringStall(after: r.seconds("after", default: 1)) {}) }
    answer["crop"] = cropState()
    return .success(answer)
  }

  /// crop mode's angle, as the Crop pane and the canvas set it: "set" a
  /// value as typed, "drag" the slider to "angle" and back at 120 Hz over
  /// "events", "line" from x0, y0 to x1, y1 in the canvas's image pixels
  /// as the straighten tool draws it, "tool" on or off as its button
  private func cropAngle(_ r: AutomationRequest) async -> AutomationResponse {
    guard model.cropping else { return .failure("not in crop mode") }
    guard model.ashiftModule != nil else { return .failure("no rotation (ashift) module") }
    var answer: [String: JSONValue] = [:]
    switch r.string("action") ?? "" {
    case "set":
      guard let angle = r.number("angle") else { return .failure("set needs \"angle\"") }
      model.setCropAngle(angle)
    case "drag":
      guard let angle = r.number("angle") else { return .failure("drag needs \"angle\"") }
      guard let t = await model.angleDrag(to: angle, events: r.count("events", default: 480, limit: Self.events)) else {
        return .failure("the crop box is not on the canvas yet")
      }
      answer = gestureAnswer(t)
    case "line":
      guard let x0 = r.number("x0"), let y0 = r.number("y0"), let x1 = r.number("x1"), let y1 = r.number("y1"),
            let zoom = model.canvasZoom
      else { return .failure("line needs x0, y0, x1, y1, and the image on the canvas") }
      let a = zoom.canvasPoint(CGPoint(x: x0, y: y0)), b = zoom.canvasPoint(CGPoint(x: x1, y: y1))
      // "mouse": as mouse events to the window, Command held with "command"
      let drawn = r.bool("mouse") == true
        ? model.straightenByMouse(from: a, to: b, steps: 12, command: r.bool("command") ?? false)
        : model.straightenLine(from: a, to: b)
      guard drawn else { return .failure("the crop box is not on the canvas yet") }
    case "tool":
      model.straightening = r.bool("on") ?? !model.straightening
    case "": break
    default: return .failure("cropangle needs \"action\": set, drag, line or tool")
    }
    answer["crop"] = cropState()
    return .success(answer)
  }

  private func cropState() -> JSONValue {
    var c: [String: JSONValue] = ["mode": .bool(model.cropping), "canCrop": .bool(model.canCrop)]
    func rect(_ r: CGRect) -> JSONValue { .array([r.minX, r.minY, r.width, r.height].map { .number(($0 * 10).rounded() / 10) }) }
    // what the canvas shows: the uncropped image (a frame of crop mode) or
    // not, whatever the mode is: the two differ until a frame arrives
    if let f = model.canvasCrop {
      c["canvas"] = .object(["uncropped": .bool(true), "box": rect(f.box), "bounds": rect(f.bounds)])
    } else {
      c["canvas"] = .object(["uncropped": .bool(false)])
    }
    // the box the canvas draws, which leads the frames while it is dragged
    if let box = model.shownCropBox { c["shown"] = rect(box) }
    // where the canvas lies on screen, top-left origin as CGEvents take
    // points, for a real-mouse check of the box
    if let r = model.canvasOnScreen { c["canvasScreen"] = rect(r) }
    if let f = model.canvasCrop {
      c["image"] = .array(f.image.flatMap { [Double($0.x), Double($0.y)] }.map { JSONValue.number(($0 * 10).rounded() / 10) })
    }
    c["angle"] = .number((model.cropAngle * 1000).rounded() / 1000)
    c["straightenTool"] = .bool(model.straightening)
    c["guide"] = .string(model.cropGuide.rawValue)
    c["canSwapOrientation"] = .bool(model.canSwapCropOrientation)
    // where the image is drawn on the canvas, in points, and the room crop
    // mode keeps around it (F81)
    if let z = model.drawnZoom {
      let px = model.window?.backingScaleFactor ?? 2
      let r = z.canvasRect(CGRect(origin: .zero, size: z.image))
      c["drawn"] = .object(["image": rect(CGRect(x: r.minX / px, y: r.minY / px, width: r.width / px, height: r.height / px)),
                            "canvas": rect(CGRect(origin: .zero, size: CGSize(width: z.canvas.width / px, height: z.canvas.height / px))),
                            "insets": .array([z.insets.top, z.insets.left, z.insets.bottom, z.insets.right].map { .number($0 / px) }),
                            "animating": .bool(model.canvasAnimating)])
    }
    if let h = model.cropPromptHeightShown { c["promptHeight"] = .number(Double(h)) }
    // the readout shown over the canvas during the last drag
    if let text = model.lastCanvasReadout { c["lastReadout"] = .string(text) }
    if let a = model.ashiftModule {
      c["ashift"] = .object(["enabled": .bool(a.enabled),
                             "rotation": .number(a.field(named: Straighten.field)?.value ?? .nan),
                             "cropmode": .number(a.field(named: "cropmode")?.value ?? .nan)])
    }
    if let m = model.cropModule {
      c["resetEnabled"] = .bool(!model.cropAtDefaults)
      c["params"] = .object(m.values.filter { CropAspect.boxFields.contains($0.key) || $0.key.hasPrefix("ratio") }
        .mapValues { .number($0) })
      c["enabled"] = .bool(m.enabled)
    }
    return .object(c)
  }

  /// `act`, measured if the request has "stall"
  private func measuringStall(_ r: AutomationRequest, _ act: () -> Void) async -> [String: JSONValue] {
    guard r.bool("stall") == true else {
      act()
      return [:]
    }
    return await measuringStall(after: r.seconds("after", default: 1), act)
  }

  /// the main thread's worst stall while `act` runs and until `after` seconds
  /// past it, or past the end of `until` if that says true, from a 4 ms
  /// heartbeat on the main actor. the beats come late by themselves, up to
  /// about 11 ms: "busyMs" is the longest the main run loop went without
  /// waiting for something to do
  private func measuringStall(after: Double, _ act: () -> Void,
                              until arrived: () async -> Bool = { true }) async -> [String: JSONValue] {
    let busy = BusyTime()
    defer { busy.stop() }
    let clock = ContinuousClock()
    var acts = 0.0
    var worst = Duration.zero
    var worstAt = Duration.zero
    // every beat later than 20 ms, as [ended at, length] past the action
    var late: [JSONValue] = []
    var start = clock.now
    var beating = true
    let heartbeat = Task { @MainActor in
      var last = clock.now
      while beating {
        try? await Task.sleep(for: .milliseconds(4))
        let now = clock.now
        if now - last > worst { worst = now - last; worstAt = now - start }
        if now - last > .milliseconds(20) {
          late.append(.array([.number(milliseconds(now - start).rounded()), .number(milliseconds(now - last).rounded())]))
        }
        last = now
      }
    }
    // a beat first, so the action's own time is measured
    try? await Task.sleep(for: .milliseconds(20))
    start = clock.now
    acts = CACurrentMediaTime()
    act()
    let acted = clock.now - start
    if await arrived() { try? await Task.sleep(for: .seconds(after)) }
    beating = false
    await heartbeat.value
    return ["worstStallMs": .number(milliseconds(worst)), "worstStallEndedMs": .number(milliseconds(worstAt)),
            "busyMs": .number(busy.longest * 1000),
            "spells": .array(busy.spells.map { .array([.number((($0.start - acts) * 1000).rounded()), .number(($0.length * 1000).rounded())]) }), "actionMs": .number(milliseconds(acted)), "late": .array(late)]
  }

  /// a view scrolled by `step` so many times at 120 Hz, with the main thread's
  /// worst stall
  private func fling(_ events: Int?, _ step: @escaping @MainActor () -> Void) async -> [String: JSONValue] {
    let events = max(events ?? 60, 1)
    var fling: Task<Void, Never>?
    let answer = await measuringStall(after: Double(events) / 120 + 0.3) {
      fling = Task {
        for _ in 1...events {
          step()
          try? await Task.sleep(for: .milliseconds(1000 / 120))
        }
      }
    }
    // on a busy machine it takes longer
    await fling?.value
    return answer
  }

  /// a pinch about the canvas's center, as trackpad events at 120 Hz
  /// reach the canvas: to a scale (1 is 100%) or by a factor
  private func pinch(_ r: AutomationRequest) async -> AutomationResponse {
    guard model.zoomState.hasImage, let scale = model.canvasZoom?.scale else { return .failure("no image on the canvas") }
    let events = r.count("events", default: 30, limit: Self.events)
    let timing: EditorModel.GestureTiming
    if let to = r.number("to"), to > 0 {
      timing = await model.pinch(to: to, events: events)
    } else if let by = r.number("by"), by > 0 {
      timing = await model.pinch(to: scale * by, events: events)
    } else {
      return .failure("pinch needs \"to\" (a scale, 1 is 100%) or \"by\" (a factor)")
    }
    return .success(gestureAnswer(timing))
  }

  /// a two-finger scroll, as trackpad events at 120 Hz reach the canvas:
  /// the image moves by dx, dy canvas pixels in all
  private func pan(_ r: AutomationRequest) async -> AutomationResponse {
    guard let zoom = model.canvasZoom else { return .failure("no image on the canvas") }
    guard !zoom.fitting else { return .failure("the image is fitted: a pan does nothing") }
    guard let dx = r.number("dx"), let dy = r.number("dy") else { return .failure("pan needs \"dx\" and \"dy\" in canvas pixels") }
    let events = r.count("events", default: 30, limit: Self.events)
    let step = CGVector(dx: dx / Double(events), dy: dy / Double(events))
    let timing = await model.gesture(events: events) { view, _ in view.pan(by: step) }
    return .success(gestureAnswer(timing))
  }

  /// the inspector's shown pane scrolled down and back up, `speed` points a
  /// display frame, and what each frame cost the main thread. "pointer":
  /// with the pointer resting on it
  private func scroll(_ r: AutomationRequest) async -> AutomationResponse {
    guard let window = model.window else { return .failure("no window yet") }
    guard let pane = ScrollMeasure.pane(in: window) else { return .failure("no pane shows more than fits it") }
    guard let speed = r.number("speed"), speed > 0 else { return .failure("scroll needs \"speed\" in points a frame") }
    let pointer = r.bool("pointer") == true ? SimulatedPointer() : nil
    let measure = ScrollMeasure(pane, speed: speed, events: r.count("events", default: 480, limit: Self.events)) {
      pointer?.moved(to: pane.contentView.bounds.minY)
    }
    await measure.run()
    pointer?.end()
    let work = measure.work.sorted()
    func at(_ part: Double) -> JSONValue {
      .number(work.isEmpty ? 0 : (work[min(work.count - 1, Int(Double(work.count) * part))] * 100).rounded() / 100)
    }
    return .success([
      "frames": .number(Double(work.count)),
      "lateFrames": .number(Double(measure.length.filter { $0 > ScrollMeasure.late }.count)),
      "workMs": .object(["p50": at(0.5), "p95": at(0.95), "worst": at(1)]),
      // which frames were late, and the work in each
      "late": .array(measure.length.indices.filter { measure.length[$0] > ScrollMeasure.late }.map {
        .array([.number(Double($0)), .number((measure.work[$0] * 10).rounded() / 10)])
      }),
      "points": .number(measure.distance.rounded()),
      "visible": .bool(window.occlusionState.contains(.visible)),
    ])
  }

  private func gestureAnswer(_ t: EditorModel.GestureTiming) -> [String: JSONValue] {
    var answer: [String: JSONValue] = [
      "events": .number(Double(t.events)), "lateTicks": .number(Double(t.lateTicks)),
      "worstTickMs": .number(milliseconds(t.worstTick)), "worstEventMs": .number(milliseconds(t.worstWork)),
    ]
    if let z = model.canvasZoom {
      answer["scale"] = .number(z.scale)
      answer["center"] = .array([.number(z.center.x.rounded()), .number(z.center.y.rounded())])
    }
    return answer
  }

  /// a menu bar item by its titles, e.g. ["View", "Show Clipping"] or
  /// ["View", "Background", "White"], performed as a click on it would
  /// be; a menu's or submenu's title alone lists it
  private func menu(_ r: AutomationRequest) async -> AutomationResponse {
    let path = r.arguments["path"]?.array?.compactMap(\.string) ?? []
    guard let main = NSApp.mainMenu, let top = path.first else { return .failure("menu needs a \"path\" of titles") }
    func plain(_ s: String) -> String { s.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "") }
    // as when the menu bar is clicked
    AppDelegate.aimSelectAll(model)
    guard var menu = main.items.first(where: { $0.title == top })?.submenu else {
      return .failure("no menu \"\(top)\"; menus: \(main.items.map(\.title).joined(separator: ", "))")
    }
    var shown = top
    for (n, title) in path.dropFirst().enumerated() {
      // SwiftUI sets its items' enabled state as the menu opens: without
      // this they kept the state from the last time it was shown
      menu.delegate?.menuNeedsUpdate?(menu)
      menu.update()
      guard let index = menu.items.firstIndex(where: { plain($0.title) == plain(title) }) else {
        return .failure("no item \"\(title)\" in \(shown)")
      }
      let item = menu.items[index]
      guard item.isEnabled else { return .failure("\(shown) > \(item.title) is disabled") }
      shown += " > \(item.title)"
      if let sub = item.submenu {
        menu = sub
        continue
      }
      guard n == path.count - 2 else { return .failure("\(shown) has no submenu") }
      // with "stall", the main thread's worst stall from the item until
      // "after" seconds past it
      let performing = menu
      var answer = await measuringStall(r) { performing.performActionForItem(at: index) }
      answer["performed"] = .string(shown)
      return .success(answer)
    }
    menu.delegate?.menuNeedsUpdate?(menu)
    menu.update()
    return .success(["items": .array(menu.items.filter { !$0.isSeparatorItem }.map {
      .object(["title": .string($0.title), "enabled": .bool($0.isEnabled), "checked": .bool($0.state == .on),
               "key": .string(Self.keyEquivalent($0))])
    })])
  }

  /// an item's shortcut, such as ⌥⌘I
  private static func keyEquivalent(_ item: NSMenuItem) -> String {
    guard let key = item.keyEquivalent.first else { return "" }
    let m = item.keyEquivalentModifierMask, held: [(NSEvent.ModifierFlags, Shortcut.Modifiers)] = [(.control, .control), (.option, .option), (.shift, .shift), (.command, .command)]
    return Shortcut(key, Shortcut.Modifiers(held.filter { m.contains($0.0) }.map(\.1))).title
  }

  /// the alert, answered after the script has read it: its only button is OK
  /// `button`: another than the one that changes nothing
  private func dismiss(_ r: AutomationRequest) -> AutomationResponse {
    if let alert = model.quitAlert {
      let name = r.string("button") ?? "Cancel"
      guard let button = alert.buttons.first(where: { $0.title == name }) else { return .failure("no button \(name)") }
      // from the run loop, as a click comes (quit)
      RunLoop.main.perform(inModes: [.common, .modalPanel]) { MainActor.assumeIsolated { button.performClick(nil) } }
      return .success(["dismissed": .string(alert.messageText)])
    }
    if model.export.showingFailure, let failure = model.export.failure {
      model.export.showingFailure = false
      return .success(["dismissed": .string(failure.title)])
    }
    guard model.showingError, let error = model.error else { return .failure("no alert is open") }
    model.showingError = false
    return .success(["dismissed": .string(error.title)])
  }

  // MARK: export

  /// the export sheet, and an export running or done
  private func exportState() -> JSONValue {
    let export = model.export
    var s: [String: JSONValue] = ["sheet": .bool(export.showingSheet)]
    switch export.phase {
    case .idle: s["phase"] = "idle"
    case .running(let done, let count):
      s["phase"] = "running"
      s["done"] = .number(Double(done))
      s["count"] = .number(Double(count))
    case .finished(let result):
      s["phase"] = "finished"
      s["result"] = describe(result)
      s["summary"] = .string(result.summary(toPhotos: export.isToPhotos))
    }
    s["presets"] = .array(export.presets.all.map { preset in
      var o: [String: JSONValue] = ["id": .string(preset.id), "name": .string(preset.name),
                                    "builtIn": .bool(preset.isBuiltIn)]
      if let reason = export.unavailableReason(preset) { o["unavailable"] = .string(reason) }
      return .object(o)
    })
    if let last = export.presets.lastUsedID { s["lastPreset"] = .string(last) }
    if let quick = export.quickPreset { s["quickPreset"] = .string(quick.name) }
    if export.showingSheet {
      s["photos"] = .number(Double(export.chosen.count))
      s["preset"] = .string(export.presetTitle)
      s["edited"] = .bool(export.presetEdited)
      s["settings"] = settingsValue(export.settings)
      if let names = export.names { s["names"] = .array(names.map { .array($0.map { .string($0) }) }) }
    }
    return .object(s)
  }

  private func describe(_ result: ExportResult) -> JSONValue {
    .object([
      "canceled": .bool(result.canceled),
      "images": .array(result.images.map { image in
        var o: [String: JSONValue] = ["source": .string(image.source), "status": .string(image.status.rawValue),
                                      "files": .array(image.files.map { .string($0) })]
        if image.changed == true { o["changed"] = true }
        if let error = image.error { o["error"] = .string(error) }
        return .object(o)
      }),
    ])
  }

  /// settings with the request's `settings` laid over them
  private func merged(_ settings: ExportSettings, _ r: AutomationRequest) -> ExportSettings? {
    var merged = settingsValue(settings).object ?? [:]
    for (key, value) in r.arguments["settings"]?.object ?? [:] { merged[key] = value }
    guard let data = try? JSONEncoder().encode(JSONValue.object(merged)) else { return nil }
    return try? JSONDecoder().decode(ExportSettings.self, from: data)
  }

  private func settingsValue(_ settings: ExportSettings) -> JSONValue {
    (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(settings))) ?? .null
  }

  /// export the selected photos as the sheet's Export button does, with the
  /// last used settings changed by `settings` (ExportSettings' keys:
  /// format, quality, bitDepth, sizeMode, longEdge, folder, template,
  /// conflict...). `wait` returns once it is done, with what it did
  /// (`timeout` seconds, 120 by default); `cancel` stops one running.
  /// with `sheet`: "cancel" or "export" presses the open sheet's button,
  /// "set" changes its settings as its controls do, "preset" (`name` or
  /// `id`) chooses a preset, "savePreset"/"renamePreset" (`name`),
  /// "updatePreset" and "deletePreset" are the preset menu's commands.
  /// `lastPreset` is File > Export with “<preset>”
  private func export(_ r: AutomationRequest) async -> AutomationResponse {
    let export = model.export
    if let button = r.string("sheet") {
      guard export.showingSheet else { return .failure("the export sheet is not open") }
      switch button {
      case "cancel": export.showingSheet = false
      case "export": export.start(export.settings)
      case "set":
        guard let settings = merged(export.settings, r) else { return .failure("bad export settings") }
        export.settings = settings
        return .success(["settings": settingsValue(settings)])
      case "preset":
        // the menu's preset items, by name or id
        let id = r.string("id") ?? export.presets.all.first { $0.name == r.string("name") }?.id
        guard let preset = export.presets.preset(id) else { return .failure("no such preset") }
        if let reason = export.unavailableReason(preset) { return .failure(reason) }
        export.choose(preset.id)
        return .success(["preset": .string(export.presetTitle), "settings": settingsValue(export.settings)])
      case "savePreset", "renamePreset":
        // the name sheet's Save and Rename
        let name = r.string("name") ?? ""
        if let problem = export.presets.problem(naming: name, except: button == "renamePreset" ? export.presetID : nil) {
          return .failure(problem == .taken ? "a preset of that name exists" : "the name is empty")
        }
        let done = button == "savePreset" ? export.saveAsPreset(name) : export.renamePreset(name)
        guard done else { return .failure("a built-in preset cannot be renamed") }
        return .success(["preset": .string(export.presetTitle)])
      case "updatePreset", "deletePreset":
        // the menu's Update Preset, and Delete Preset… once confirmed
        let done = button == "updatePreset" ? export.updatePreset() : export.deletePreset()
        guard done else { return .failure("no user preset is chosen") }
        return .success(["preset": .string(export.presetTitle)])
      default: return .failure("sheet takes cancel, export, set, preset, savePreset, updatePreset, renamePreset or deletePreset")
      }
      return .success(["pressed": .string(button)])
    }
    if r.bool("lastPreset") == true {
      // File > Export with “<preset>”
      guard model.canExport, export.quickPreset != nil else { return .failure("export with the last preset is not available") }
      export.exportWithLastPreset()
      return .success(["started": true])
    }
    if r.bool("cancel") == true {
      guard export.running else { return .failure("no export is running") }
      export.cancel()
      return .success(["canceled": true])
    }
    guard model.gridShown ? model.hasSelection : model.imageOpen else { return .failure("no image is open") }
    guard !export.running else { return .failure("an export is running") }
    guard let settings = merged(ExportSettings.load(), r) else { return .failure("bad export settings") }
    export.start(settings, export.selected().photos)
    guard r.bool("wait") == true else { return .success(["started": true]) }
    let deadline = ContinuousClock.now + .seconds(r.seconds("timeout", default: 120))
    while ContinuousClock.now < deadline {
      if case .finished(let result) = export.phase {
        var answer: [String: JSONValue] = ["result": describe(result)]
        if let alert = alert() { answer["alert"] = alert }
        return .success(answer)
      }
      if case .idle = export.phase, let alert = alert() { return .failure("alert", ["alert": alert]) }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return .failure("the export did not finish in time")
  }

  // MARK: waiting

  /// File > Import from Photos…, of the test's photos: "do" chooses the menu
  /// item, "import", presses "start" or "cancel" in the sheet, or "stop"s the
  /// import. "folder" sets the sheet's
  private func photosApp(_ r: AutomationRequest) -> AutomationResponse {
    if let folder = r.string("folder") { model.photosOffer?.to.settings.folder = folder }
    switch r.string("do") {
    case nil: break
    case "import":
      guard model.canImportPhotos else { return .failure("Import from Photos is disabled") }
      model.importFromPhotos()
    case "start":
      guard let offer = model.photosOffer, offer.canImport else { return .failure("Import is disabled") }
      model.importPhotos(offer)
    case "cancel": model.closePhotos()
    case "stop": model.photosImport.cancel()
    default: return .failure("photosapp \"do\": import, start, cancel or stop")
    }
    var answer: [String: JSONValue] = [:]
    if let offer = model.photosOffer {
      let sheet: [String: JSONValue] = [
        "photos": .number(Double(offer.ids?.count ?? 0)), "folder": .string(offer.to.settings.folder),
        "canImport": .bool(offer.canImport), "problem": offer.to.problem.map { JSONValue.string($0) } ?? JSONValue.null]
      answer["sheet"] = .object(sheet)
    }
    switch model.photosImport.phase {
    case .idle: answer["phase"] = "idle"
    case .running: answer["phase"] = "running"
    case .finished(let report):
      answer["phase"] = "finished"
      answer["summary"] = .string(report.summary)
      answer["problems"] = failuresJSON(report.problems)
    }
    return .success(answer)
  }

  /// photos on a card: what the sheet shows, then the copy. "folder",
  /// "backup" (null for none) and "organize" set it, "do" presses "copy",
  /// "add" or "cancel" in it, and "stop" stops the copy
  private func card(_ r: AutomationRequest) -> AutomationResponse {
    if let offer = model.card {
      var settings = offer.settings
      if let folder = r.string("folder") { settings.folder = folder }
      if let backup = r.arguments["backup"] {
        settings.backsUp = backup != .null
        if let folder = backup.string { settings.backupFolder = folder }
      }
      if let organize = r.string("organize") {
        guard let organize = CardOrganize(rawValue: organize) else { return .failure("organize: byDate or oneFolder") }
        settings.organize = organize
      }
      offer.settings = settings
    }
    if let press = r.string("do") {
      guard press == "stop" || model.card != nil else { return .failure("no sheet") }
      switch press {
      case "copy":
        guard let offer = model.card, offer.canCopy, !model.copying.isRunning else { return .failure("Copy is disabled") }
        model.copyCard(offer)
      case "add": model.card.map(model.addWithoutCopying)
      case "cancel": model.closeCard()
      case "stop": model.copying.cancel()
      default: return .failure("card \"do\": copy, add, cancel or stop")
      }
    }
    var answer: [String: JSONValue] = [:]
    if let offer = model.card {
      var sheet: [String: JSONValue] = [
        "name": .string(offer.name), "folder": .string(offer.settings.folder), "organize": .string(offer.settings.organize.rawValue),
        "backup": offer.backup.map { .string($0) } ?? .null, "canCopy": .bool(offer.canCopy && !model.copying.isRunning),
        "isReading": .bool(offer.files == nil || offer.isChecking), "problem": offer.problem.map { .string($0) } ?? .null,
        "backupProblem": offer.backupProblem.map { .string($0) } ?? .null]
      if let files = offer.files {
        sheet["photos"] = .number(Double(files.photos))
        sheet["others"] = .number(Double(files.others))
        sheet["folders"] = .object(Dictionary(uniqueKeysWithValues: files.folders(offer.settings.organize).map { ($0.path, .number(Double($0.photos))) }))
      }
      answer["sheet"] = .object(sheet)
    }
    switch model.copying.phase {
    case .idle: answer["phase"] = "idle"
    case .running(let done, let count, let fraction):
      answer["phase"] = "running"
      answer["done"] = .number(Double(done))
      answer["count"] = .number(Double(count))
      answer["fraction"] = .number(fraction)
    case .finished(let report, let card):
      answer["phase"] = "finished"
      answer["headline"] = .string(report.headline(card: card))
      answer["details"] = .array(report.details.map { .string($0) })
      answer["safe"] = .bool(report.isSafeToEject)
      for (name, count) in [("files", report.files), ("copied", report.copied), ("skipped", report.skipped), ("left", report.left),
                            ("backedUp", report.backedUp), ("notBackedUp", report.notBackedUp), ("added", report.library.added.count),
                            ("known", report.library.known.count)] { answer[name] = .number(Double(count)) }
      answer["problems"] = failuresJSON(report.problems)
    }
    return .success(answer)
  }

  /// wait until something holds, without holding the main thread:
  /// - started: darktable is up
  /// - open: an image is open (named `name`, if given) with a frame of it
  /// - rendered: a frame of the open image has arrived
  /// - settled: every edit has rendered, at full resolution
  /// - drafted: every edit has rendered, as a draft (`draft hold`)
  /// every wait but `alert` stops at an alert and returns its text
  private func wait(_ r: AutomationRequest) async -> AutomationResponse {
    let what = r.string("for") ?? "settled"
    let timeout = r.seconds("timeout", default: 10)
    let name = r.string("name")
    let clock = ContinuousClock()
    let start = clock.now
    while clock.now - start < .seconds(timeout) {
      if what != "alert", let alert = alert() {
        return .failure("an alert is open", ["alert": alert, "state": .object(state())])
      }
      let done: Bool
      switch what {
      case "started": done = !model.starting
      case "open":
        done = model.imageOpen && model.busy == nil && model.framesArrived > 0 && (name == nil || model.title == name)
      case "rendered": done = model.framesArrived > 0 && model.busy == nil
      case "settled": done = model.busy == nil && model.settled
      case "drafted": done = model.busy == nil && model.drafted
      case "alert": done = alert() != nil
      case "copied": done = !model.copying.isRunning && model.copying.phase != .idle
      case "grid": done = model.gridShown && model.grid?.isLaidOut == true && model.grid?.cells.allSatisfy { $0.cell.drawn?.image != nil || $0.cell.drawn?.hasProblem == true } == true
      case "added": done = !model.adding.isRunning && model.adding.phase != .idle
      case "looked": done = !model.newPhotos.isRunning
      case "pasted": done = !model.pasting.isRunning && !model.pasting.isCopying
      case "exported": done = !model.export.running
      case "removed": done = !model.removing.isRunning
      case "albums": done = !model.albums.isRunning
      default: return .failure("wait for started, open, added, looked, copied, pasted, exported, removed, albums, rendered, settled, drafted, grid or alert")
      }
      if done {
        var answer = state()
        answer["waitedMs"] = .number(milliseconds(clock.now - start))
        return .success(answer)
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return .failure("timed out after \(timeout) s waiting for \(what)", ["state": .object(state())])
  }

  // MARK: pictures and numbers

  /// a PNG of the canvas, drawn offscreen as it would be on screen
  private func snapshot(_ r: AutomationRequest) async -> AutomationResponse {
    guard let path = r.string("path"), path.hasPrefix("/") else { return .failure("snapshot needs an absolute \"path\"") }
    // only the canvas: AppKit's offscreen drawing of the window's other
    // views (cacheDisplay, CALayer.render) came out with wrong colors and
    // rows missing. scripts capture the window itself with screencapture -l
    // and its number from `state`, which needs no focus
    guard let image = await model.canvasSnapshot() else { return .failure("nothing to snapshot: no canvas yet") }
    guard let out = CGImageDestinationCreateWithURL(URL(filePath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return .failure("cannot write \(path)") }
    CGImageDestinationAddImage(out, image, nil)
    guard CGImageDestinationFinalize(out) else { return .failure("cannot write \(path)") }
    return .success(["path": .string(path), "width": .number(Double(image.width)), "height": .number(Double(image.height))])
  }

  /// keep drafts on the canvas (hold) instead of settling to full
  /// resolution, until release: `wait drafted`, snapshot, release, `wait
  /// settled`, snapshot compares a draft with the frame replacing it
  private func draft(_ r: AutomationRequest) -> AutomationResponse {
    switch r.string("hold") {
    case "hold": model.holdDrafts(true)
    case "release": model.holdDrafts(false)
    default: return .failure("draft needs \"hold\": hold or release")
    }
    return .success(["drafts": .string(r.string("hold") ?? "")])
  }

  /// the window, for runs that should not show it at all: "behind" puts
  /// it behind every other window for `appstate shot`; "minimized"
  /// takes it off the screen (the engine keeps rendering, and `snapshot`
  /// and the waits keep working, but the display presents a few frames a
  /// second at most), "onscreen" brings it back. "frame": [x, y, w, h]
  /// moves it. it is never ordered front or made key. moving it past the
  /// screen's edge does not hide it: AppKit keeps part of it on screen
  private func window(_ r: AutomationRequest) -> AutomationResponse {
    guard let window = model.window else { return .failure("no window yet") }
    switch r.string("place") {
    case "minimized": window.miniaturize(nil)
    case "onscreen": if window.isMiniaturized { window.deminiaturize(nil) }
    // with Stage Manager on, a background app's window waits in the
    // strip, and screencapture -l and ScreenCaptureKit return its
    // thumbnail. one level below normal windows Stage Manager leaves it
    // alone: full size, at its frame, behind every other app's windows
    case "behind":
      window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
      window.orderBack(nil)
    case nil, "":
      guard let f = r.arguments["frame"]?.array?.compactMap(\.number), f.count == 4 else {
        return .failure("window needs \"place\" (minimized or onscreen) or \"frame\": [x, y, w, h]")
      }
      window.setFrame(NSRect(x: f[0], y: f[1], width: f[2], height: f[3]), display: true)
    default: return .failure("window \"place\": minimized, onscreen or behind")
    }
    return .success(["window": state()["window"] ?? .null])
  }

  /// negadoctor's Sample Film Base and Auto Adjust, as their buttons and
  /// the canvas do them: armed (the canvas waits for an area), then an
  /// area drawn ("area": [x, y, w, h] in fractions of the image as shown),
  /// the whole image (Return), or "cancel" (Esc)
  private func pick(_ r: AutomationRequest) -> AutomationResponse {
    let what: NegativePick
    switch r.string("what") {
    case "filmBase": what = .filmBase
    case "autoAdjust": what = .autoAdjust
    default: return .failure("pick filmBase or autoAdjust")
    }
    guard let m = module("negadoctor") else { return noModule(r) }
    if r.bool("cancel") == true {
      model.cancelPick()
    } else {
      if model.picking != what { model.arm(what, m) }
      guard model.picking == what else { return .failure("could not arm the pick: is a measure running?") }
      if r.bool("whole") == true {
        model.pickWholeImage()
      } else if let a = r.arguments["area"]?.array?.compactMap(\.number), a.count == 4 {
        model.picked(CGRect(x: a[0], y: a[1], width: a[2], height: a[3]))
      }
    }
    return .success(["picking": .string(model.picking.map { "\($0)" } ?? "none")])
  }

  /// spektrafilm's data pack as the app knows it: "missing" makes the app
  /// behave as with none installed, without touching the installed one
  /// (other apps of the user's share it); "read" reads it again, as a
  /// finished download does
  private func film(_ r: AutomationRequest) async -> AutomationResponse {
    switch r.string("pack") {
    case "missing": model.forgetFilmPack()
    case "read": await model.readFilmPack()
    default: return .failure("film missing or read")
    }
    return .success(["film": .string(model.film.map { "\($0.state)" } ?? "unread")])
  }

  /// a profile menu (colorin's input and working, colorout's export):
  /// without "name" the choices it offers, with the selected one marked;
  /// with it, the choice of that name picked as the menu picks it
  private func profile(_ r: AutomationRequest) -> AutomationResponse {
    let slots: [String: ProfileSlot] = ["input": .input, "work": .work, "export": .export]
    guard let slot = slots[r.string("slot") ?? ""] else { return .failure("profile input, work or export") }
    guard let m = module(slot.op) else { return noModule(r) }
    let profiles = model.profiles(for: slot)
    let type = m.field(named: slot.typeField)?.value.integer()
    let selected = type.flatMap { ColorProfile.selected(in: profiles, type: $0, filename: m.texts[slot.fileField] ?? "") }
    let offered = ColorProfile.offered(profiles, selected: selected)
    if let name = r.string("name"), !name.isEmpty {
      guard let pick = offered.first(where: { DisplayText.sentence($0.name).caseInsensitiveCompare(name) == .orderedSame
                                              || $0.name.caseInsensitiveCompare(name) == .orderedSame })
      else { return .failure("the \(slot.label.lowercased()) menu offers no \"\(name)\"") }
      model.setProfile(m, slot, pick)
      return .success(["picked": .string(DisplayText.sentence(pick.name))])
    }
    return .success(["choices": .array(offered.map { .string(($0 == selected ? "✓ " : "  ") + DisplayText.sentence($0.name)) })])
  }

  /// white balance's tint: without arguments as its field shows it, with
  /// "text" typed into its field, with "reset" its Reset to Default. the
  /// same calls the slider, the field and its context menu make
  private func tint(_ r: AutomationRequest) -> AutomationResponse {
    guard let m = module("temperature"), let wb = model.whiteBalance, wb.convertible else {
      return .failure("no white balance with a temperature and tint")
    }
    let format = WhiteBalance.signedTintFormat()
    func read() -> (Double, Double) { model.temperatureAndTint(of: wb.applied(in: m), in: wb) }
    let (temperature, _) = read()
    if r.bool("reset") == true {
      guard model.setTint(m, wb, temperature: temperature, signed: 0) else { return .failure("refused") }
    } else if let text = r.string("text"), !text.isEmpty {
      guard let signed = try? format.parseStrategy.parse(text) else { return .failure("\"\(text)\" is not a number") }
      guard model.setTint(m, wb, temperature: temperature, signed: signed) else {
        return .failure("the camera cannot represent that light")
      }
    }
    let (t, tint) = read()
    return .success(["temperature": .number(t), "tint": .number(tint),
                     "signed": .number(WhiteBalance.signedTint(tint)),
                     "shown": .string(format.format(WhiteBalance.signedTint(tint)))])
  }

  /// Adjust's histogram as last shown: whether it is counted now and how
  /// many frames were, the scale it is drawn at and the one its own pixels
  /// give, the ends that clip and those marked on the canvas, and the line
  /// under it. "toggle", shadows or highlights: a click on
  /// that triangle
  private func histogram(_ r: AutomationRequest) -> AutomationResponse {
    let keys = ["shadows": ZoomCommands.shadowClippingKey, "highlights": ZoomCommands.highlightClippingKey]
    let defaults = UserDefaults.standard
    if let end = r.string("toggle") {
      guard let key = keys[end] else { return .failure("shadows or highlights") }
      defaults.set(!defaults.bool(forKey: key), forKey: key)
    }
    let h = model.histogram
    var o: [String: JSONValue] = [
      "shown": .bool(h.shown), "counted": .number(Double(h.counted)), "idle": .bool(h.isIdle),
      "marked": .array(keys.keys.sorted().filter { defaults.bool(forKey: keys[$0]!) }.map { .string($0) }),
      "exposure": .array(model.exposure.items.map { .string($0.text) }),
    ]
    if let reading = h.reading {
      let c = reading.histogram.channels.map { $0.map(Double.init) }
      o["means"] = .array(c.map { bins in
        .number(bins.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element } / max(1, bins.reduce(0, +)))
      })
      o["pixels"] = .number(c[0].reduce(0, +))
      o["scale"] = .number(reading.scale)
      o["ownScale"] = .number(reading.histogram.scale)
      o["highlights"] = .number(Double(reading.histogram.highlights))
      o["shadows"] = .number(Double(reading.histogram.shadows))
      o["neutral"] = .bool(reading.drawing.neutral)
      o["clips"] = .array([(ClippingEnds.highlights, "highlights"), (.shadows, "shadows")]
        .filter { h.clipping.contains($0.0) }.map { .string($0.1) })
    }
    return .success(o)
  }

  /// what the Info pane shows, top down. "focus" with a field's name puts
  /// the keyboard there, as a click does; "remove" a tag, as its button
  private func info(_ r: AutomationRequest) -> AutomationResponse {
    guard model.imageOpen else { return .failure("no image is open") }
    if let name = r.string("focus") {
      guard model.pane == .info, model.inspectorPresented, let window = model.window, let content = window.contentView
      else { return .failure("Info is not on") }
      // SwiftUI's fields do not tell their names to AppKit: by their order
      var found = views(under: content) { !($0 is NSTableView) }.compactMap { $0 as? NSTextField }
        .filter { $0.isEditable && !($0 is PanelSearchField) && $0.convert($0.bounds, to: nil).minX < content.bounds.maxX }
      found.sort { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
      let names = PhotoInfo.Field.allCases.map { $0.name.lowercased() } + ["tags"]
      guard let i = names.firstIndex(of: name), i < found.count, window.makeFirstResponder(found[i])
      else { return .failure("no field \"\(name)\" among \(found.count)") }
    }
    if let tag = r.string("remove") {
      guard model.details.photo.tags.contains(tag) else { return .failure("no tag \"\(tag)\"") }
      model.details.remove(tag: tag)
    }
    let p = model.details.photo
    func rows(_ rows: [PhotoInfo.Row]) -> JSONValue {
      .array(rows.map { .array([.string($0.label), .string($0.value)]) })
    }
    func texts(_ of: (PhotoInfo.Field) -> String) -> JSONValue {
      .object(Dictionary(uniqueKeysWithValues: PhotoInfo.Field.allCases.map { ($0.name.lowercased(), .string(of($0))) }))
    }
    var o: [String: JSONValue] = [
      "shown": .bool(model.inspectorPresented && model.pane == .info),
      "summary": rows(p.summary), "file": rows(p.file()), "more": rows(p.more()),
      "tags": .array(p.tags.map { .string($0) }),
      // as the fields show them, and "stored" what the photo has
      "fields": texts { model.details.text($0) }, "stored": texts { p[$0] },
    ]
    o["completions"] = .array(model.details.tagCompletions.map { .string($0) })
    if let editor = model.window?.firstResponder as? NSText { o["editing"] = .string(editor.string) }
    for (key, value) in ["camera": p.camera, "lens": p.lens, "pixels": p.pixels, "size": p.fileSize, "type": p.fileType] {
      if let value { o[key] = .string(value) }
    }
    return .success(o)
  }

  /// the Adjust panel: with no control, its sub-groups as listed, each
  /// control with its module and whether it shows (why not); with one, that
  /// control, and with a "value" set as its slider sets it: a number
  /// control's parameter (as `set` takes it), temperature in kelvin, tint
  /// on the signed scale
  private func adjust(_ r: AutomationRequest) -> AutomationResponse {
    guard model.imageOpen else { return .failure("no image is open") }
    let modules = model.adjustModules(live: true)
    func describe(_ control: Adjust.Control) -> [String: JSONValue] {
      var o: [String: JSONValue] = ["control": .string(control.rawValue), "label": .string(control.label)]
      if case .hidden(let why) = model.adjustVisibility(control, in: modules) { o["hidden"] = .string(why) }
      // Whites and Blacks after film, their curve made or not
      if modules.backing(of: control)?.binding == .filmLevel {
        let position = model.filmLevels[control]
        o["position"] = .number(position)
        o["shown"] = .string("\((position * 100).rounded().formatted())%")
      }
      guard let m = model.adjustModule(control, in: modules) else { return o }
      o["module"] = .string(m.id)
      o["enabled"] = .bool(m.enabled)
      if let backing = modules.backing(of: control),
         let name = backing.field, let field = m.field(named: name) {
        o["field"] = .string(name)
        o["value"] = .number(field.value)
        if case .number = backing.binding { o.merge(presentation(m, field, adjust: (control, modules.toneMapper))) { $1 } }
        // AgX's Whites and Blacks as the slider shows them: a position, -1...1
        if let end = model.agxEnd(control, m) {
          let position = end.position(m.values)
          o["position"] = .number(position)
          o["shown"] = .string("\((position * 100).rounded().formatted())%")
          o.removeValue(forKey: "slider")
          o.removeValue(forKey: "limits")
        }
        // the strength while grain is on, else 0, as GrainControl shows it
        if control == .grain {
          let amount = Adjust.grainAmount(m.values)
          o["value"] = .number(amount)
          o["shown"] = .string(ValueFormat.of(field.info, display: nil).format(amount))
          o["grainOn"] = .bool(m.field(named: "grain_on")?.value != 0)
        }
      }
      // film's menus, as they read
      if let pack = model.film, pack.usable {
        let values = m.values
        switch control {
        case .filmStock: if let s = pack.film(values) { o["shown"] = .string(s.name) }
        case .paper:
          switch pack.paperChoice(values) {
          case .scan: o["shown"] = .string("None (scan the film)")
          case .automatic: o["shown"] = .string("Automatic" + (pack.autoPaper(for: pack.film(values)).map { " (\($0.name))" } ?? ""))
          case .stock: if let s = pack.paper(values) { o["shown"] = .string(s.name) }
          }
        case .filmFormat:
          let mm = values["film_format_mm"] ?? 36
          o["shown"] = .string(FilmFormat.preset(for: mm)?.label ?? "Custom (\(mm) mm)")
        case .filmDevelopment, .paperDevelopment:
          let stock = control == .filmDevelopment ? pack.film(values) : pack.paper(values)
          if let stock { o["choices"] = .array(stock.developmentTimes.map { .number($0) }) }
        default: break
        }
      }
      return o
    }
    // as the sub-group header's reset shows it, and pressed
    func groupModified(_ g: Adjust.Listed) -> Bool {
      return g.controls.contains { c in
        guard model.adjustVisibility(c, in: modules) == .shown, let m = model.adjustModule(c, in: modules) else { return false }
        return model.adjustModified(c, toneMapper: modules.toneMapper, in: m)
      }
    }
    if let name = r.string("reset") {
      guard let group = Adjust.Group(rawValue: name) ?? Adjust.Group.allCases.first(where: {
        $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame
      }) else {
        return .failure("no Adjust group \"\(name)\": \(Adjust.Group.allCases.map(\.rawValue).joined(separator: ", "))")
      }
      guard let g = model.inspector.adjust(model, showHidden: false, live: true).first(where: { $0.group == group }),
            groupModified(g) else { return .failure("\(group.title) has nothing to reset (its reset is hidden)") }
      model.resetAdjust(group)
      return .success(["reset": .string(group.rawValue)])
    }
    guard let name = r.string("control") else {
      let listed = model.inspector.adjust(model, showHidden: showHidden, live: true)
      return .success([
        "groups": .array(listed.map { g in
          .object(["group": .string(g.group.rawValue), "title": .string(g.group.title), "open": .bool(g.open),
                   "modified": .bool(groupModified(g)),
                   "controls": .array(g.controls.map { .object(describe($0)) })])
        }),
      ])
    }
    // a slider's drag: the values set until its end are one step of undo
    if let drag = r.bool("drag") { model.dragging(drag) }
    guard let control = Adjust.Control.named(name) else {
      return .failure("no Adjust control \"\(name)\": \(Adjust.Control.allCases.map(\.rawValue).joined(separator: ", "))")
    }
    if let choice = r.string("choice") {
      if case .hidden(let why) = model.adjustVisibility(control, in: modules) {
        return .failure("\(control.label) is hidden: \(why)")
      }
      if let failure = chooseFilm(control, choice, modules) { return .failure(failure) }
    } else if let value = r.number("value") {
      if case .hidden(let why) = model.adjustVisibility(control, in: modules) {
        return .failure("\(control.label) is hidden: \(why)")
      }
      switch control {
      case .film:
        guard let m = model.adjustModule(control, in: modules) else { return .failure("no spektrafilm module") }
        model.setEnabled(m, value != 0, action: control.undoName)
      case .filmDevelopment, .paperDevelopment:
        guard let m = model.adjustModule(control, in: modules), let pack = model.film,
              let stock = control == .filmDevelopment ? pack.film(m.values) : pack.paper(m.values),
              let name = Adjust.backing(of: control, toneMapper: nil)?.field else { return .failure("no stock") }
        // as the menu offers them: the stock's times
        let time = stock.development(at: value)
        model.set(m, [name: time], action: control.undoName, focus: false)
      case .filmFormat:
        // a preset's size, or any other, as the menu and its Custom size set it
        guard let m = model.adjustModule(control, in: modules), let field = m.field(named: "film_format_mm") else {
          return .failure("no spektrafilm module")
        }
        model.set(m, ["film_format_mm": field.info.held(value)], action: control.undoName, focus: false)
      case .filmStock, .paper:
        return .failure("pick \(control.label.lowercased()) by name: adjust \(control.rawValue) <name>")
      case .temperature, .tint:
        guard let m = model.adjustModule(control, in: modules), let wb = model.whiteBalance else {
          return .failure("no white balance")
        }
        let (temperature, tint) = model.temperatureAndTint(of: wb.applied(in: m), in: wb)
        let done = control == .temperature
          ? model.setWhiteBalance(m, wb, temperature: value, tint: tint, action: control.undoName, focus: false)
          : model.setTint(m, wb, temperature: temperature, signed: value, focus: false)
        guard done else { return .failure("the camera cannot represent that light") }
      case .whiteBalancePreset:
        return .failure("pick a white balance preset in the module; Adjust shows the same menu")
      default:
        guard model.setAdjust(control, value: value) else { return .failure("\(control.label) has no module to set") }
      }
    }
    var answer = describe(control)
    if control == .temperature || control == .tint, let wb = model.whiteBalance,
       let m = model.adjustModule(control, in: modules) {
      let (t, tint) = model.temperatureAndTint(of: wb.applied(in: m), in: wb)
      answer["temperature"] = .number(t)
      answer["tint"] = .number(WhiteBalance.signedTint(tint))
      answer["enabled"] = .bool(m.enabled)
    }
    return .success(answer)
  }

  /// film's stock menus, chosen by a stock's name or id; the paper also
  /// "automatic" or "scan". as StockPickers sets them. nil when done
  private func chooseFilm(_ control: Adjust.Control, _ choice: String, _ modules: Adjust.Modules) -> String? {
    guard let m = model.adjustModule(control, in: modules), let pack = model.film, pack.usable else {
      return "no film data"
    }
    let values = m.values
    func stock(printing: Bool) -> SpektrafilmPack.Stock? {
      pack.stocks.first { $0.printing == printing
        && ($0.stock == choice || $0.name.localizedCaseInsensitiveCompare(choice) == .orderedSame) }
    }
    switch control {
    case .filmStock:
      guard let new = stock(printing: false) else { return "no film \"\(choice)\"" }
      model.set(m, pack.choose(film: new, values), action: control.undoName, focus: false)
    case .paper:
      let picked: SpektrafilmPack.PaperChoice
      switch choice.lowercased() {
      case "automatic": picked = .automatic
      case "scan", "none": picked = .scan
      default:
        guard let new = stock(printing: true) else { return "no paper \"\(choice)\"" }
        picked = .stock(new.hash)
      }
      model.set(m, pack.choose(paper: picked, values), action: control.undoName, focus: false)
    default:
      return "\(control.label) takes a number"
    }
    return nil
  }

  /// a setting's menu as the inspector lists it: each choice, and for
  /// one that is grayed out, why. SwiftUI builds the menu itself only when
  /// it opens, so this reads what the inspector hands its pop-up
  private func choices(_ r: AutomationRequest) -> AutomationResponse {
    guard let m = module(r.string("module")) else { return noModule(r) }
    guard let name = r.string("field"), let field = m.field(named: name), field.info.kind == .choice else {
      return .failure("\(m.id) has no menu \"\(r.string("field") ?? "")\"")
    }
    let list = ParamRules.choices(of: field.info, in: model.context(of: m), showHidden: showHidden)
    return .success(["showHidden": .bool(showHidden), "choices": .array(list.map { c in
      var o: [String: JSONValue] = ["value": .number(Double(c.option.value)),
                                    "title": .string(DisplayText.sentence(c.option.label)),
                                    "selected": .bool(Double(c.option.value) == field.value)]
      switch c.offer {
      case .offered, .never: o["enabled"] = .bool(true)
      case .unavailable(let why): o["enabled"] = .bool(false); o["help"] = .string(why); o["kind"] = .string("unavailable")
      case .hidden(let why): o["enabled"] = .bool(false); o["help"] = .string(why); o["kind"] = .string("hidden")
      }
      return .object(o)
    })])
  }

  /// a click at a point of the window's content (points, from its top
  /// left), as AppKit would deliver one: sent to the window within this
  /// app, never to the system, so the pointer, the focus
  /// and the frontmost app stay the user's. "count" 2 is a double-click
  /// (a click, then one with clickCount 2). the window stays inactive, so
  /// only views that take a first click get it (text fields do; the
  /// canvas and the curve graph do not, as for a person clicking into an
  /// inactive window)
  private func click(_ r: AutomationRequest) -> AutomationResponse {
    guard let window = model.window, let content = window.contentView else { return .failure("no window yet") }
    guard let x = r.number("x"), let y = r.number("y") else { return .failure("click needs \"x\" and \"y\"") }
    guard x >= 0, y >= 0, x < content.bounds.width, y < content.bounds.height else {
      return .failure("\(x), \(y) is outside the window's content (\(content.bounds.size))")
    }
    let at = NSPoint(x: x, y: content.bounds.height - y)
    let count = r.count("count", default: 1, limit: 3)
    let flags: NSEvent.ModifierFlags = r.bool("option") == true ? .option : []
    // on a curve: an inactive window keeps a first click from a view that
    // wants none (acceptsFirstMouse)
    if r.bool("curve") == true {
      guard let view = content.superview?.hitTest(at) as? CurveGraphView, let down = window.mouse(.leftMouseDown, at, flags: flags),
            let up = window.mouse(.leftMouseUp, at, flags: flags) else { return .failure("no curve there") }
      view.mouseDown(with: down)
      view.mouseUp(with: up)
      return .success([:])
    }
    // straight to the window: NSApp routes a press in an inactive window
    // to activating it, which a test must not do. the release is queued
    // first, for a control that tracks the press until it comes
    for n in 1...count {
      guard let down = window.mouse(.leftMouseDown, at, clicks: n, flags: flags),
            let up = window.mouse(.leftMouseUp, at, clicks: n, flags: flags) else {
        return .failure("could not make the event")
      }
      NSApp.postEvent(up, atStart: false)
      window.sendEvent(down)
    }
    return .success(["clicked": .array([.number(x), .number(y)]), "count": .number(Double(count))])
  }

  /// a control held with the mouse: "at" "down" at x, y, "drag" to there and
  /// "up", each a command of its own, so that others can come in between. it
  /// answers the number fields and curves in sight, and what the fields show.
  /// not with the screen locked: the inspector then never ends sliding in, and
  /// stays beside the window, where nothing is hit
  private func hold(_ r: AutomationRequest) -> AutomationResponse {
    guard let window = model.window, let content = window.contentView else { return .failure("no window yet") }
    if let phase = r.string("at") {
      let types: [String: NSEvent.EventType] = ["down": .leftMouseDown, "drag": .leftMouseDragged, "up": .leftMouseUp]
      guard let type = types[phase], let x = r.number("x"), let y = r.number("y"),
            phase != "down" || content.bounds.contains(CGPoint(x: x, y: y)),
            let event = window.mouse(type, NSPoint(x: x, y: content.bounds.height - y))
      else { return .failure("hold needs \"at\": down, drag or up, and \"x\" and \"y\" in the window") }
      // an inactive window keeps a press from a curve (click)
      if phase == "down" { heldCurve = content.superview?.hitTest(event.locationInWindow) as? CurveGraphView }
      switch (heldCurve, type) {
      case (let curve?, .leftMouseDown): curve.mouseDown(with: event)
      case (let curve?, .leftMouseDragged): curve.mouseDragged(with: event)
      case (let curve?, _): curve.mouseUp(with: event)
      default: window.sendEvent(event)
      }
    }
    return .success(["controls": .array(views(under: content).compactMap { v in
      guard isInSight(v), !v.isHiddenOrHasHiddenAncestor else { return nil }
      var o = describe(v, in: window)
      if let field = v as? NSTextField, field.isEditable {
        o["text"] = .string(field.stringValue)
        o["focused"] = .bool(field.currentEditor() != nil)
      } else if !(v is CurveGraphView) {
        return nil
      }
      return .object(o)
    })])
  }
  private weak var heldCurve: CurveGraphView?

  /// a key typed, within this app: esc, return, tab, delete, or text (one
  /// key per character). "command" adds ⌘, "option" ⌥, "shift" ⇧. it goes where AppKit takes it:
  /// the menu bar's item with that key, or the window's first responder.
  /// one that nothing would take is refused, not sent: AppKit plays the
  /// alert sound for it
  private func key(_ r: AutomationRequest) async -> AutomationResponse {
    // to the sheet when one is up, as the user's keys go: Esc sent to the
    // window behind it closed nothing, and beeped
    guard let window = model.window?.attachedSheet ?? model.window else { return .failure("no window yet") }
    guard let name = r.string("key"), !name.isEmpty else { return .failure("key needs \"key\"") }
    let named: [String: (UInt16, String)] = [
      "esc": (53, "\u{1b}"), "return": (36, "\r"), "tab": (48, "\t"), "delete": (51, "\u{7f}"),
      "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "up": (126, "\u{F700}"), "down": (125, "\u{F701}"),
      "space": (49, " "), "home": (115, "\u{F729}"), "end": (119, "\u{F72B}"), "pageup": (116, "\u{F72C}"), "pagedown": (121, "\u{F72D}"),
    ]
    let codes: [Character: UInt16] = ["c": 8, "v": 9]
    let keys: [(UInt16, String)] = named[name].map { [$0] } ?? name.map { (codes[$0] ?? 0, String($0)) }
    let held: [(String, NSEvent.ModifierFlags)] = [("command", .command), ("option", .option), ("shift", .shift)]
    let flags = held.reduce(into: NSEvent.ModifierFlags()) { if r.bool($1.0) == true { $0.formUnion($1.1) } }
    if r.bool("real") == true || flags.isEmpty && [123, 124].contains(keys[0].0) { return await press(keys, flags, in: window) }
    for (code, chars) in keys {
      guard var press = window.key(.keyDown, code, chars, flags) else { return .failure("could not make the event") }
      if flags == [.shift, .command] {
        // one made of characters finds the item with Command alone. this is
        // made, not posted
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
        e?.flags = [.maskShift, .maskCommand]
        guard codes[Character(chars)] == code, let e, let made = NSEvent(cgEvent: e) else { return .failure("Shift-Command goes with \(codes.keys.sorted())") }
        press = made
      }
      if AppDelegate.takes(press, model) { continue }
      let text = window.firstResponder as? NSText
      if code == 48, text == nil {
        // what Tab does outside a field, whose editor takes it itself
        let focus = window.firstResponder
        window.selectNextKeyView(nil)
        guard window.firstResponder !== focus else { return .failure("Tab has nowhere to go") }
        continue
      }
      // Edit > Undo is off in the background. it goes to the field, whose
      // editor keeps the typing's undo to itself, or to the edits'
      if flags == .command, chars == "z" {
        if let text {
          guard text.undoManager?.canUndo == true else { return .failure("no typing to undo") }
          guard text.tryToPerform(Selector(("undo:")), with: nil) else { return .failure("the field takes no undo") }
        } else {
          guard let undo = model.undoManager, undo.canUndo else { return .failure("nothing to undo") }
          undo.undo()
        }
        continue
      }
      // a field takes plain keys before the menus do
      if text == nil || !flags.isEmpty, window === model.window {
        let items = AppDelegate.menus.flatMap(\.items)
          .filter { $0.keyEquivalent == chars.lowercased() && $0.keyEquivalentModifierMask == flags }
        // AppKit sounds the alert for a disabled one
        if !items.isEmpty, !items.contains(where: \.isEnabled) {
          return .failure("\(items[0].title), with the key \"\(name)\", is disabled")
        }
        if NSApp.mainMenu?.performKeyEquivalent(with: press) == true { continue }
      }
      guard text != nil || takes(code, chars, in: window) else {
        return .failure("nothing takes the key \"\(name)\" now: the focus is on \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing")")
      }
      let alerts = AlertMute.swallowed
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard let e = window.key(type, code, chars, flags) else { return .failure("could not make the event") }
        // to the window itself: NSApp sends keys to the key window, which
        // a background app has none of
        window.sendEvent(e)
      }
      guard AlertMute.swallowed == alerts else { return .failure("nothing took the key \"\(name)\": it would have sounded an alert") }
    }
    return .success(["typed": .string(name)])
  }

  /// "real": keys as events alone, in the app's queue at once, so that
  /// each finds what the one before it left, and is a step of undo of its own:
  /// the focused view comes before the menus. it answers how many alert sounds
  /// that made, and how often the arrow keys were left for the photo
  private func press(_ keys: [(UInt16, String)], _ flags: NSEvent.ModifierFlags, in window: NSWindow) async -> AutomationResponse {
    let alerts = AlertMute.swallowed ?? 0, arrows = model.view?.arrowsLeft ?? 0
    var left = keys.count * 2
    // NSApp gives keys to the key window, which a background app has none of:
    // after the app's own look at them, which this one comes before, they go
    // to the window
    let watch = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [model] event in
      MainActor.assumeIsolated {
        left -= 1
        if event.type != .keyDown || !AppDelegate.takes(event, model) { window.sendEvent(event) }
      }
      return nil
    }
    defer { if let watch { NSEvent.removeMonitor(watch) } }
    for (code, chars) in keys {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard let e = window.key(type, code, chars, flags) else { return .failure("could not make the event") }
        NSApp.postEvent(e, atStart: false)
      }
    }
    for _ in 0..<500 where left > 0 { try? await Task.sleep(for: .milliseconds(2)) }
    return .success(["beeps": .number(Double((AlertMute.swallowed ?? 0) - alerts)), "steps": .number(Double((model.view?.arrowsLeft ?? 0) - arrows)),
                     "left": .number(Double(left)), "focused": focusedView(in: window)])
  }

  /// the keyboard focus "on" the photo, as a click on it gives it, or the
  /// sidebar's list
  private func focus(_ r: AutomationRequest) -> AutomationResponse {
    guard let window = model.window, let canvas = model.view else { return .failure("no window yet") }
    var to: NSView?
    // one of those `keyloop` answers as "views"
    if let index = r.index("view") {
      let views = focusable(in: window)
      guard views.indices.contains(index), window.makeFirstResponder(views[index]) else { return .failure("it takes no focus") }
      return .success(["focused": focusedView(in: window)])
    }
    switch r.string("on") {
    case "photo": break
    case "sidebar":
      to = sidebar()
      if to == nil { return .failure("no sidebar") }
    case "filmstrip":
      guard model.filmstripShown, let strip = model.filmstrip?.strip else { return .failure("no filmstrip") }
      to = strip
    default: return .failure("focus \"on\": photo, sidebar or filmstrip")
    }
    guard window.makeFirstResponder(to), to == nil || window.firstResponder === to else { return .failure("it takes no focus") }
    return .success(["focused": .string(window.firstResponder.map { String(describing: type(of: $0)) } ?? "-")])
  }

  /// the filmstrip: its height, where it is scrolled to and the cells in
  /// sight as drawn, and the selection as in the grid. "click" a photo's id
  /// among them, with "command" or "shift", "scroll" to a place,
  /// "drag" its edge up by so many points in "events" steps at 120 Hz, "fling"
  /// as in grid
  private func strip(_ r: AutomationRequest) async -> AutomationResponse {
    guard let strip = model.filmstrip else { return .failure("the filmstrip was not shown yet") }
    var answer: [String: JSONValue] = [:]
    if let id = r.number("click") {
      guard let cell = strip.cells.first(where: { $0.photo.id == Int(id) })?.cell.view else { return .failure("not in sight") }
      let at = cell.convert(NSPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: nil)
      // where the click lands, as the window finds it
      let hit = strip.window?.contentView?.superview.flatMap { $0.hitTest($0.convert(at, from: nil)) }
      guard let hit, hit.isDescendant(of: strip), let event = strip.window?.mouse(.leftMouseDown, at, flags: held(r))
      else { return .failure("the click goes to \(String(describing: hit))") }
      hit.mouseDown(with: event)
      if let up = strip.window?.mouse(.leftMouseUp, at, flags: held(r)) { hit.mouseUp(with: up) }
    }
    if let x = r.number("scroll") { strip.scrolledTo = x }
    if let by = r.number("fling") { answer = await fling(r.index("events")) { strip.scrolledTo += by } }
    if let up = r.number("drag") {
      let events = max(r.index("events") ?? 30, 1)
      answer = await measuringStall(after: Double(events) / 120 + 1) {
        self.model.filmstripDrag(.began)
        Task {
          for i in 1...events {
            try? await Task.sleep(for: .milliseconds(1000 / 120))
            self.model.filmstripDrag(.moved(up: up * Double(i) / Double(events)))
          }
          self.model.filmstripDrag(.ended)
        }
      }
    }
    answer.merge(selection()) { $1 }
    answer["height"] = .number(model.filmstripHeight)
    answer["shown"] = .bool(model.filmstripShown)
    answer["scrolled"] = .number(strip.scrolledTo)
    // as wide as its cells, or nobody could scroll to the last
    answer["length"] = .number(strip.strip.frame.width)
    answer["cells"] = .array(strip.cells.map { photo, cell in
      let d = cell.drawn
      return .object(describe(photo, d?.marks, dimmed: d?.isDimmed, image: d?.image).merging([
                      "current": .bool(d?.selected == .current), "selected": .string(d.map { String(describing: $0.selected) } ?? "-"),
                      // another one, once it was made again
                      "made": .string(d?.image.map { String(UInt(bitPattern: Unmanaged.passUnretained($0).toOpaque()), radix: 16) } ?? ""),
                      "x": .number(cell.view.convert(cell.view.bounds, to: strip).minX), "width": .number(cell.view.bounds.width)]) { $1 })
    })
    return .success(answer)
  }

  /// a photo's context menu, as a right click "on" the grid's or the strip's
  /// photo "id", or on the canvas, gets it, or the sidebar's row "id". it is not put up, which would take
  /// the screen: what it lists, submenus too, and the photos marked meanwhile.
  /// "choose" an item by its titles, "held" open for so many seconds
  private func context(_ r: AutomationRequest) async -> AutomationResponse {
    let photos = r.string("on") == "strip" ? model.filmstrip?.cells.map { ($0.photo, $0.cell.view) }
      : r.string("on") == "grid" ? model.grid?.cells.map { ($0.photo, $0.cell.view) } : []
    let row = r.string("on") == "sidebar" ? r.index("id").flatMap { i in sidebar().flatMap { i < $0.numberOfRows ? $0.rowView(atRow: i, makeIfNecessary: false) : nil } } : nil
    let to = row ?? r.number("id").flatMap { id in photos?.first { $0.0.id == Int(id) }?.1 } ?? model.view
    guard let to, let window = to.window else { return .failure("not in sight") }
    let shown = to.visibleRect.intersection(to.bounds), at = to.convert(NSPoint(x: shown.midX, y: shown.midY), to: nil)
    var hit = window.contentView?.superview.flatMap { $0.hitTest($0.convert(at, from: nil)) }
    guard let event = window.mouse(.rightMouseDown, at) else { return .failure("could not make the event") }
    let first = hit.map { String(describing: type(of: $0)) } ?? "-"
    var menu: NSMenu?
    while let view = hit, menu == nil { (menu, hit) = (view.menu(for: event), view.superview) }
    guard let menu else { return .success(["menu": .null, "hit": .string(first)]) }
    func list(_ menu: NSMenu) -> JSONValue {
      menu.delegate?.menuNeedsUpdate?(menu)
      menu.update()
      return .array(menu.items.map { item in
        if item.isSeparatorItem { return .string("-") }
        var o: [String: JSONValue] = ["title": .string(item.title)]
        if !item.isEnabled { o["enabled"] = false }
        if item.state == .on { o["checked"] = true }
        if item.image != nil { o["image"] = true }
        if !item.keyEquivalent.isEmpty { o["key"] = .string(Self.keyEquivalent(item)) }
        if let submenu = item.submenu { o["items"] = list(submenu) }
        return .object(o)
      })
    }
    var answer: [String: JSONValue] = ["menu": list(menu)]
    menu.delegate?.menuWillOpen?(menu)
    let marked = (model.grid?.cells.filter { $0.cell.isTarget }.map(\.photo) ?? []) + (model.filmstrip?.cells.filter { $0.cell.isTarget }.map(\.photo) ?? [])
    answer["marked"] = .array(marked.map { .number(Double($0.id)) })
    if let held = r.number("held") { try? await Task.sleep(for: .seconds(held)) }
    menu.delegate?.menuDidClose?(menu)
    if let path = r.arguments["choose"]?.array?.compactMap(\.string), !path.isEmpty {
      var last: NSMenu? = menu
      for (n, title) in path.enumerated() {
        guard let menu = last, let i = menu.items.firstIndex(where: { $0.title == title && $0.isEnabled }) else { return .failure("no item \(title)", answer) }
        if n == path.count - 1 { menu.performActionForItem(at: i) }
        last = menu.items[i].submenu
      }
    }
    return .success(answer)
  }

  /// a photo in the "grid" or the "strip" ("on"), by its "id", is pressed and
  /// moved "by" so many points (10), with "command" or "shift", and "let go" if
  /// that began no drag. a real one would follow the user's pointer: what it
  /// takes is told, and the window is asked as AppKit asks it, over an "album" by
  /// its name, another "row" of the sidebar by its place, or "x" and "y" from
  /// the window's top left. "drop" it there, or else it leaves. "foreign": what is
  /// dragged is another app's, a file at that path
  private func drag(_ r: AutomationRequest) async -> AutomationResponse {
    guard let window = model.window, let content = window.contentView, let root = content.superview else { return .failure("no window yet") }
    var answer: [String: JSONValue] = [:], held: (PhotoDragger, [NSDraggingItem], NSView)?
    PhotoDragger.begins = { held = ($0, $1, $2) }
    defer { PhotoDragger.begins = nil }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    if let path = r.string("foreign") {
      board.writeObjects([URL(filePath: path) as NSURL])
    } else {
      let cells = r.string("on") == "strip" ? model.filmstrip?.cells.map { ($0.photo, $0.cell.view) } : model.grid?.cells.map { ($0.photo, $0.cell.view) }
      guard let cell = cells?.first(where: { $0.0.id == r.number("id").map { Int($0) } })?.1 else { return .failure("not in sight") }
      let shown = cell.visibleRect.intersection(cell.bounds), at = cell.convert(NSPoint(x: shown.midX, y: shown.midY), to: nil)
      let to = NSPoint(x: at.x + (r.number("by") ?? 10), y: at.y), flags = self.held(r)
      guard let hit = root.hitTest(root.convert(at, from: nil)), let down = window.mouse(.leftMouseDown, at, flags: flags),
            let moved = window.mouse(.leftMouseDragged, to, flags: flags), let up = window.mouse(.leftMouseUp, to, flags: flags)
      else { return .failure("the press lands nowhere") }
      hit.mouseDown(with: down)
      answer["pressed"] = .object(selection())
      hit.mouseDragged(with: moved)
      for _ in 0..<100 where held == nil { try? await Task.sleep(for: .milliseconds(5)) }
      guard let held else {
        hit.mouseUp(with: up)
        return .success(answer.merging(["began": false, "after": .object(selection())]) { a, _ in a })
      }
      board.writeObjects(held.1.compactMap { $0.item as? NSPasteboardWriting })
      answer["began"] = true
      answer["during"] = .object(selection())
      answer["photos"] = .array((model.dragged ?? []).map { .number(Double($0)) })
      let written = board.pasteboardItems ?? []
      answer["first"] = written.first?.string(forType: PhotoDragger.type).map { .string($0) } ?? .null
      answer["files"] = .array(written.map { $0.string(forType: .fileURL).flatMap { URL(string: $0) }.map { .string($0.path) } ?? .null })
      answer["frame"] = held.1.first.map { .array([.number($0.draggingFrame.width), .number($0.draggingFrame.height)]) } ?? .null
      // from the pointer to the picture's top left corner, to the right and down
      answer["corner"] = held.1.first.map {
        let frame = held.2.convert($0.draggingFrame, to: nil)
        return .array([.number((frame.minX - at.x).rounded()), .number((at.y - frame.maxY).rounded())])
      } ?? .null
    }
    defer { held?.0.ended() }
    let table = sidebar(), row = r.string("album").flatMap { name in albumRow(name) } ?? r.index("row")
    let place = row.flatMap { row in table.flatMap { row < $0.numberOfRows ? $0.convert($0.rect(ofRow: row), to: nil) : nil } }
    let to = place.map { NSPoint(x: $0.midX, y: r.bool("edge") == true ? $0.minY + 1 : $0.midY) }
      ?? r.number("x").flatMap { x in r.number("y").map { NSPoint(x: x, y: content.bounds.height - $0) } }
    guard let to else { return .success(answer) }
    let info = TestDrag(board, at: to, in: window)
    /// the innermost view there that takes what is dragged
    func target(_ view: NSView) -> NSView? {
      guard !view.isHidden, view.bounds.contains(view.convert(to, from: nil)) else { return nil }
      for inner in view.subviews.reversed() { if let found = target(inner) { return found } }
      return board.availableType(from: view.registeredDraggedTypes) == nil ? nil : view
    }
    func rows() -> JSONValue {
      .array(views(under: table).compactMap { $0 as? AlbumDrop.Area }.filter(\.isTarget).map { .number(Double(table?.row(for: $0) ?? -1)) })
    }
    guard let view = target(root) else { return .success(answer.merging(["target": .null, "takes": false]) { a, _ in a }) }
    answer["target"] = .string(String(describing: type(of: view)))
    var takes = view.draggingEntered(info)
    info.last = takes
    for _ in 0..<3 {
      try? await Task.sleep(for: .milliseconds(20))
      takes = view.draggingUpdated(info)
      info.last = takes
    }
    answer["takes"] = .bool(takes.contains(.copy))
    answer["lit"] = rows()
    if let wait = r.number("held") { try? await Task.sleep(for: .seconds(wait)) }
    if r.bool("drop") == true, !takes.isEmpty {
      answer["dropped"] = .bool(view.prepareForDragOperation(info) && view.performDragOperation(info))
      view.concludeDragOperation(info)
    } else {
      view.draggingExited(info)
    }
    view.draggingEnded(info)
    answer["litAfter"] = rows()
    return .success(answer)
  }

  /// where an album is in the sidebar
  private func albumRow(_ name: String) -> Int? {
    guard let table = sidebar(), let place = model.library.albums.firstIndex(where: { $0.name == name }) else { return nil }
    let areas = views(under: table).compactMap { $0 as? AlbumDrop.Area }
    return areas.first { $0.album?.id == model.library.albums[place].id }.map { table.row(for: $0) }.flatMap { $0 < 0 ? nil : $0 }
  }

  private func held(_ r: AutomationRequest) -> NSEvent.ModifierFlags {
    r.bool("shift") == true ? .shift : r.bool("command") == true ? .command : []
  }

  private func selection() -> [String: JSONValue] {
    let selection = model.selection
    return ["selected": .array(model.library.list.photos.filter { selection.photos.contains($0.id) }.prefix(200).map { .number(Double($0.id)) }),
            "count": .number(Double(selection.photos.count)), "current": selection.current.map { .number(Double($0)) } ?? .null,
            // what the bar says, and whose marks it shows
            "several": model.severalSelected.map { .number(Double($0)) } ?? .null,
            "marked": model.marks.image.map { .number(Double($0)) } ?? .null]
  }

  /// a photo's cell, as drawn, in the filmstrip or the grid
  private func describe(_ photo: LibraryPhoto, _ marks: PhotoMarks?, dimmed: Bool?, image: CGImage?) -> [String: JSONValue] {
    ["id": .number(Double(photo.id)), "name": .string(photo.name), "stars": .number(Double(marks?.stars ?? -1)),
     "flag": .string(marks.map { String(describing: $0.flag) } ?? "-"), "label": .string(marks?.label?.title ?? ""),
     "dimmed": .bool(dimmed ?? false), "image": .array([.number(Double(image?.width ?? 0)), .number(Double(image?.height ?? 0))])]
  }

  /// the grid: what it shows, the selection, and with "cells" those in sight as
  /// drawn, their frames in the whole grid. "style" photo or square, "size"
  /// the slider, "sort" by a key, "show" as G, "open" as Return,
  /// "click" a photo in sight, "box" a rectangle from one point in sight to
  /// another, "scroll" to a height, "fling" by so many points in each of
  /// "events" steps at 120 Hz, with the main thread's worst stall. "pinch" by a
  /// factor in so many "events", with the pointer at "x" and "y" in sight: which
  /// photo was there, how many sizes were shown on the way, and how far from the
  /// pointer the photo's height got
  private func grid(_ r: AutomationRequest) async -> AutomationResponse {
    var answer: [String: JSONValue] = [:]
    if let name = r.string("style") {
      guard let style = PhotoGridLayout.Style(rawValue: name) else { return .failure("style: photo or square") }
      answer = await measuringStall(r) { self.model.showGrid(style) }
    }
    // as the slider, moved and let go
    if let height = r.number("size") {
      answer = await measuringStall(r) { self.model.setGrid(height: height) }
      model.keepGridHeight()
    }
    if let name = r.string("sort") {
      guard let order = PhotoOrder(stored: name) else { return .failure("sort: captured, name, added or stars, with - before it for the other way") }
      await model.library.sort(by: order)
    }
    if r.bool("show") == true { answer = await measuringStall(r) { self.model.showGrid() } }
    if r.bool("open") == true { answer = await measuringStall(r) { self.model.openInGrid(nil) } }
    guard let view = model.grid, let window = view.window else {
      answer["shown"] = .bool(model.gridShown)
      return .success(answer)
    }
    let flags = held(r)
    /// where a press there lands, as the window finds it
    func hit(_ at: NSPoint) -> NSView? {
      window.contentView?.superview.flatMap { $0.hitTest($0.convert(at, from: nil)) }.flatMap { $0.isDescendant(of: view) ? $0 : nil }
    }
    if let id = r.number("click") {
      guard let cell = view.cells.first(where: { $0.photo.id == Int(id) })?.cell.view else { return .failure("not in sight") }
      let shown = cell.visibleRect.intersection(cell.bounds), at = cell.convert(NSPoint(x: shown.midX, y: shown.midY), to: nil)
      for n in 1...r.count("count", default: 1, limit: 2) {
        guard let to = hit(at), let down = window.mouse(.leftMouseDown, at, clicks: n, flags: flags),
              let up = window.mouse(.leftMouseUp, at, clicks: n, flags: flags) else { return .failure("the click does not reach the grid") }
        to.mouseDown(with: down)
        to.mouseUp(with: up)
      }
    }
    if r.number("x0") != nil {
      guard let x0 = r.number("x0"), let y0 = r.number("y0"), let x1 = r.number("x1"), let y1 = r.number("y1") else { return .failure("box needs x0 y0 x1 y1") }
      let from = view.convert(NSPoint(x: x0, y: y0), to: nil), to = view.convert(NSPoint(x: x1, y: y1), to: nil)
      guard let target = hit(from), let down = window.mouse(.leftMouseDown, from, flags: flags) else { return .failure("the press does not reach the grid") }
      target.mouseDown(with: down)
      for i in 1...10 {
        let f = Double(i) / 10
        if let e = window.mouse(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f), flags: flags) { target.mouseDragged(with: e) }
        try? await Task.sleep(for: .milliseconds(8))
      }
      if let held = r.number("held") { try? await Task.sleep(for: .seconds(held)) }
      if let e = window.mouse(.leftMouseUp, to, flags: flags) { target.mouseUp(with: e) }
    }
    if let y = r.number("scroll") { view.scrolledTo = y }
    if let by = r.number("fling") {
      answer = await fling(r.index("events")) { view.scrolledTo += by }
    }
    if let factor = r.number("pinch"), factor > 0 {
      let x = r.number("x") ?? view.bounds.midX, y = r.number("y") ?? view.bounds.midY, at = view.convert(NSPoint(x: x, y: y), to: nil)
      guard let to = hit(at) else { return .failure("the pinch does not reach the grid") }
      let events = r.count("events", default: 30, limit: Self.events)
      let by = pow(factor, 1 / (Double(events) * CanvasZoom.pinchGain)) - 1
      let photos = model.library.list
      let under = view.layoutOfPhotos.place(nearest: CGPoint(x: x, y: y + view.scrolledTo))
      var step = 0, sizes = Set<Double>(), strayed = 0.0
      func look() {
        sizes.insert(view.layoutOfPhotos.metrics.rowHeight)
        guard let under else { return }
        let frame = view.layoutOfPhotos.frame(of: under), y = y + view.scrolledTo
        strayed = max(strayed, frame.minY - y, y - frame.maxY)
      }
      to.magnify(with: PinchEvent(0, .began, at))
      answer = await fling(events) {
        look()
        step += 1
        to.magnify(with: PinchEvent(by, .changed, at))
      }
      look()
      to.magnify(with: PinchEvent(0, .ended, at))
      answer["under"] = under.map { .number(Double(photos.photos[$0].id)) } ?? .null
      answer["sizes"] = .number(Double(sizes.count))
      answer["strayed"] = .number(strayed)
    }
    answer["shown"] = .bool(model.gridShown)
    answer["style"] = .string(model.gridStyle.rawValue)
    answer["rowHeight"] = .number(model.gridHeight)
    answer["sort"] = .string(model.library.order.stored)
    answer["laidOut"] = .bool(view.isLaidOut)
    answer["photos"] = .number(Double(model.library.list.photos.count))
    answer["title"] = .string(window.title)
    answer.merge(selection()) { $1 }
    answer["scrolled"] = .number(view.scrolledTo)
    answer["height"] = .number(view.layoutOfPhotos.height)
    answer["visible"] = .array([.number(view.bounds.width), .number(view.visibleHeight)])
    answer["focused"] = .bool(view.hasFocus)
    answer["unmeasured"] = .number(Double(model.library.unmeasured.count))
    // passes begun of the open photo
    answer["frames"] = .number(Double(model.framesArrived))
    if r.bool("cells") == true {
      // as they come next, before their thumbnails
      view.layOutCells()
      answer["cells"] = .array(view.cells.map { photo, cell in
        let d = cell.drawn, f = cell.view.frame
        return .object(describe(photo, d?.marks, dimmed: d?.isDimmed, image: d?.image).merging([
          "selected": .string(d.map { String(describing: $0.selected) } ?? "-"), "problem": .bool(d?.hasProblem ?? false),
          "frame": .array([f.minX, f.minY, f.width, f.height].map { .number($0) })]) { $1 })
      })
    }
    return .success(answer)
  }

  /// whether the window's first responder, or a button with the key, takes
  /// a plain key
  private func takes(_ code: UInt16, _ chars: String, in window: NSWindow) -> Bool {
    if let canvas = window.firstResponder as? MetalImageView, canvas.takes(code, chars) { return true }
    // space presses a focused button, switch or pop-up
    // the ones nothing in the window takes end at the canvas's LeftoverKeys
    if (123...126).contains(code) || code == 53 { return true }
    if code == 49, let control = window.firstResponder as? NSControl { return control.isEnabled }
    // Return: Done, or a sheet's button
    if model.gridShown, code == 36 { return true }
    guard code == 36 else { return false }
    return views(under: window.contentView).contains {
      guard let button = $0 as? NSButton else { return false }
      return button.isEnabled && !button.isHiddenOrHasHiddenAncestor && button.keyEquivalent == chars
    }
  }

  /// the app's appearance, light or dark, for checking contrast in each
  /// without changing the user's system setting, or back to the system's.
  /// Increase Contrast cannot be had this way: the accessibility
  /// appearances cannot be made by name (NSAppearance(named:) gives plain
  /// Aqua for them), and system colors follow only the system setting
  private func appearance(_ r: AutomationRequest) -> AutomationResponse {
    switch r.string("name") ?? "" {
    case "system": NSApp.appearance = nil
    case "light": NSApp.appearance = NSAppearance(named: .aqua)
    case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
    default: return .failure("appearance: light, dark or system")
    }
    return .success(["appearance": .string(NSApp.effectiveAppearance.name.rawValue)])
  }

  /// the benchmark, as bench.sh runs it, without the screen: the report
  /// tells whether the window could be seen meanwhile
  private func bench(_ r: AutomationRequest) async -> AutomationResponse {
    guard model.imageOpen else { return .failure("no image is open") }
    var options = EditorModel.BenchOptions()
    options.mode = r.string("mode") ?? ""
    options.film = r.bool("film") ?? false
    options.actualSize = r.bool("actual") ?? false
    options.drag = r.string("drag") ?? ""
    // all the list's thumbnails, over and over: as a grid that scrolls
    let photos = model.library.list.photos.map(\.id), thumbnails = model.thumbnails
    let load = r.bool("thumbnails") != true ? nil : Task {
      thumbnails.want("bench", visible: photos, pixels: 512)
      while !Task.isCancelled {
        for photo in photos { thumbnails.changed(photo) }
        try? await Task.sleep(for: .milliseconds(200))
      }
      thumbnails.want("bench", visible: [], pixels: 512)
    }
    defer { load?.cancel() }
    return .success(["report": .string(await model.runBenchmark(options))])
  }
}

/// what AppKit tells a view of a drag, without one
@MainActor private final class TestDrag: NSObject, NSDraggingInfo {
  let draggingPasteboard: NSPasteboard, draggingLocation: NSPoint
  weak var draggingDestinationWindow: NSWindow?
  let draggingSourceOperationMask: NSDragOperation = .copy
  var draggedImageLocation: NSPoint { draggingLocation }
  let draggedImage: NSImage? = nil
  let draggingSource: Any? = nil
  let draggingSequenceNumber = Int.random(in: 1..<1_000_000)
  var draggingFormation = NSDraggingFormation.pile
  var animatesToDestination = false
  var numberOfValidItemsForDrop: Int
  let springLoadingHighlight = NSSpringLoadingHighlight.none
  /// what the view last answered. a view without a draggingUpdated of its own has
  /// AppKit's, which asks its own NSDragDestination for this
  @objc(_lastDragDestinationOperation) var last: NSDragOperation = []

  init(_ board: NSPasteboard, at point: NSPoint, in window: NSWindow) {
    (draggingPasteboard, draggingLocation, draggingDestinationWindow) = (board, point, window)
    numberOfValidItemsForDrop = board.pasteboardItems?.count ?? 0
  }

  func slideDraggedImage(to screenPoint: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
                              searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                              using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

/// input as AppKit delivers it, for this window only
extension NSWindow {
  func mouse(_ type: NSEvent.EventType, _ at: NSPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent? {
    NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                       windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                       pressure: type == .leftMouseUp ? 0 : 1)
  }

  func key(_ type: NSEvent.EventType, _ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent? {
    NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                     windowNumber: windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                     isARepeat: false, keyCode: code)
  }
}

/// AppKit makes none
private final class PinchEvent: NSEvent {
  private let by: Double, part: NSEvent.Phase, at: NSPoint

  init(_ by: Double, _ part: NSEvent.Phase, _ at: NSPoint) {
    (self.by, self.part, self.at) = (by, part, at)
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("not archived") }

  override var type: NSEvent.EventType { .magnify }
  override var magnification: CGFloat { by }
  override var phase: NSEvent.Phase { part }
  override var locationInWindow: NSPoint { at }
}

private func milliseconds(_ d: Duration) -> Double {
  (d / .milliseconds(1) * 10).rounded() / 10
}

/// how long the main run loop goes without waiting, at the longest
@MainActor private final class BusyTime {
  private(set) var longest = 0.0
  /// each over 5 ms: when it began, and its length
  private(set) var spells: [(start: CFTimeInterval, length: Double)] = []
  private var woke: CFTimeInterval?
  private var observer: CFRunLoopObserver?

  init() {
    observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.afterWaiting, .beforeWaiting]).rawValue, true, .max) { [weak self] _, activity in
      MainActor.assumeIsolated {
        guard let self else { return }
        if activity == .afterWaiting { self.woke = CACurrentMediaTime(); return }
        if let woke = self.woke {
          let now = CACurrentMediaTime()
          self.longest = max(self.longest, now - woke)
          if now - woke > 0.005 { self.spells.append((woke, now - woke)) }
        }
        self.woke = nil
      }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  func stop() { if let observer { CFRunLoopObserverInvalidate(observer) } }
}
