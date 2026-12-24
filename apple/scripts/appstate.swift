// appstate: see the wrapper script beside this file for usage.
//
// It only ever talks to our own app: the process whose executable is
// APPSTATE_EXE (apple/.build/Darkroom.app/Contents/MacOS/Darkroom). Other
// apps are named Darkroom too, so nothing here goes by name. Accessibility
// reads and AXPress target that pid; synthetic mouse and key events go out
// only after the guards pass (our pid frontmost, the point inside our
// window and not under another app's window, no alert in the way)
import AppKit
import ApplicationServices
import CoreGraphics

setvbuf(stdout, nil, _IONBF, 0)
let env = ProcessInfo.processInfo.environment
let exePath = env["APPSTATE_EXE"] ?? ""
let bundleID = "local.darktable.darkroom"
var args = Array(CommandLine.arguments.dropFirst())

func die(_ code: Int32, _ msg: String) -> Never { print(msg); exit(code) }

/// waits with the run loop running: NSWorkspace learns of launches, exits and
/// the frontmost app only there, and answers as before without it
func pause(_ seconds: Double) {
  let end = Date().addingTimeInterval(seconds)
  repeat {
    // with nothing to wait for it returns at once
    if CFRunLoopRunInMode(.defaultMode, end.timeIntervalSinceNow, false) == .finished { usleep(1000) }
  } while Date() < end
}

// MARK: our process

func ourApp() -> NSRunningApplication? {
  NSWorkspace.shared.runningApplications.first {
    $0.executableURL?.resolvingSymlinksInPath().path == exePath && $0.bundleIdentifier == bundleID
  }
}

var running: NSRunningApplication! = ourApp()
var pid: pid_t { running.processIdentifier }
var app: AXUIElement!

func attach() {
  guard let r = ourApp() else { die(2, "NOT RUNNING: no process runs \(exePath) (start it with `appstate launch <image>`)") }
  running = r
  app = AXUIElementCreateApplication(r.processIdentifier)
  // a hung main thread shows as AX timeouts, reported as such, instead of
  // stalling every call for the default 6 s
  AXUIElementSetMessagingTimeout(app, 1.5)
}

// MARK: AX helpers

var axTimedOut = false
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
  var v: AnyObject?
  let err = AXUIElementCopyAttributeValue(e, a as CFString, &v)
  if err == .cannotComplete { axTimedOut = true }
  return err == .success ? v : nil
}
func str(_ e: AXUIElement, _ a: String) -> String? { attr(e, a) as? String }
func role(_ e: AXUIElement) -> String { str(e, kAXRoleAttribute) ?? "" }
func subrole(_ e: AXUIElement) -> String { str(e, kAXSubroleAttribute) ?? "" }
func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func frame(_ e: AXUIElement) -> CGRect {
  var p = CGPoint.zero, s = CGSize.zero
  if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
  if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
  return CGRect(origin: p, size: s)
}
func valueText(_ e: AXUIElement) -> String? {
  guard let v = attr(e, kAXValueAttribute) else { return nil }
  if CFGetTypeID(v) == AXUIElementGetTypeID() { return nil }
  if let n = v as? NSNumber { return n.stringValue }
  return v as? String
}
/// description, title, or the identifier, whichever names the element
func label(_ e: AXUIElement) -> String {
  for a in [kAXDescriptionAttribute, kAXTitleAttribute] as [String] {
    if let s = str(e, a), !s.isEmpty { return s }
  }
  return ""
}
func ident(_ e: AXUIElement) -> String { str(e, "AXIdentifier") ?? "" }
func walk(_ e: AXUIElement, depth: Int = 0, maxDepth: Int = 40, _ f: (AXUIElement, Int) -> Bool) {
  guard f(e, depth), depth < maxDepth else { return }
  for c in children(e) { walk(c, depth: depth + 1, maxDepth: maxDepth, f) }
}
func first(_ e: AXUIElement, _ pred: (AXUIElement) -> Bool) -> AXUIElement? {
  var found: AXUIElement?
  walk(e) { c, _ in
    if found != nil { return false }
    if pred(c) { found = c; return false }
    return true
  }
  return found
}
func short(_ s: String, _ n: Int = 60) -> String {
  let one = s.replacingOccurrences(of: "\n", with: " ⏎ ")
  return one.count > n ? String(one.prefix(n - 1)) + "…" : one
}
func fmt(_ r: CGRect) -> String { String(format: "%.0f,%.0f %.0fx%.0f", r.minX, r.minY, r.width, r.height) }

// MARK: what is on screen

func windows() -> [AXUIElement] { (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] }
func mainWindow() -> AXUIElement? {
  let ws = windows()
  return ws.first { subrole($0) == "AXStandardWindow" } ?? ws.first
}
func frontmost() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
func frontmostDesc() -> String {
  guard let f = NSWorkspace.shared.frontmostApplication else { return "nothing" }
  return f.processIdentifier == pid ? "ours" : "another app (pid \(f.processIdentifier), \(f.bundleIdentifier ?? "?"))"
}

/// an alert, sheet or dialog: a sheet on a window, or a window of its own
struct Modal {
  let element: AXUIElement
  let kind: String
  let texts: [String]
  let buttons: [String]
  let fields: [String]
  let selected: [String]
}
func modals() -> [Modal] {
  var out: [Modal] = []
  var candidates: [(AXUIElement, String)] = []
  for w in windows() {
    let sr = subrole(w)
    if sr == "AXDialog" || sr == "AXSystemDialog" || sr == "AXFloatingWindow" { candidates.append((w, "dialog window")) }
    for c in children(w) where role(c) == "AXSheet" { candidates.append((c, "sheet")) }
  }
  for (m, kind) in candidates {
    var texts: [String] = [], buttons: [String] = [], fields: [String] = [], selected: [String] = []
    var count = 0
    walk(m) { c, _ in
      count += 1
      if count > 600 { return false }
      let r = role(c)
      // an open panel's file browser holds thousands of rows: skip them,
      // but say what is selected
      if r == "AXBrowser" || r == "AXOutline" || r == "AXTable" || r == "AXList" {
        if label(c) != "sidebar" {
          for row in (attr(c, kAXSelectedRowsAttribute) as? [AXUIElement]) ?? [] {
            if let t = first(row, { ["AXTextField", "AXStaticText"].contains(role($0)) && !(valueText($0) ?? "").isEmpty }) {
              selected.append(valueText(t)!)
            }
          }
        }
        return false
      }
      switch r {
      case "AXStaticText": if let v = valueText(c), !v.isEmpty { texts.append(v) }
      case "AXButton":
        let l = label(c)
        if !l.isEmpty { buttons.append((attr(c, kAXEnabledAttribute) as? Bool) == false ? "\(l) (disabled)" : l) }
      case "AXTextField", "AXTextArea", "AXComboBox":
        fields.append("\(label(c).isEmpty ? r : label(c))=\"\(valueText(c) ?? "")\"")
      default: break
      }
      return true
    }
    let panel = ident(m) == "open-panel"
    out.append(Modal(element: m, kind: panel ? "\(kind), open panel" : kind, texts: texts, buttons: buttons, fields: fields, selected: selected))
  }
  return out
}

struct Inspector {
  var search: AXUIElement?
  var searchText = ""
  var rows: [String] = []
  var moduleCount = 0
  /// the search's results list, while it shows: nil otherwise
  var resultCount: Int?
  var expanded: [String] = []
  var placeholder = ""
}

/// the inspector: the split group's pane that holds the search field
func inspector(_ win: AXUIElement) -> (pane: AXUIElement?, canvas: AXUIElement?) {
  guard let split = first(win, { role($0) == "AXSplitGroup" }) else { return (nil, nil) }
  let panes = children(split).filter { role($0) == "AXGroup" }
  var pane: AXUIElement?, canvas: AXUIElement?
  for p in panes {
    if first(p, { role($0) == "AXTextField" && (subrole($0) == "AXSearchField" || children($0).contains { label($0) == "Search" }) }) != nil
      || first(p, { role($0) == "AXOutline" }) != nil {
      pane = p
    } else if canvas == nil { canvas = p }
  }
  return (pane, canvas)
}

func isSearchField(_ e: AXUIElement) -> Bool {
  role(e) == "AXTextField" && (subrole(e) == "AXSearchField" || children(e).contains { role($0) == "AXButton" && label($0) == "Search" })
}

func readInspector(_ pane: AXUIElement, maxRows: Int) -> Inspector {
  var ins = Inspector()
  ins.search = first(pane) { isSearchField($0) }
  if let s = ins.search { ins.searchText = valueText(s) ?? "" }
  // while searching, a flat list of results stands in for the modules
  if let list = first(pane, { ident($0) == "search-results" }) {
    var count = 0
    walk(list) { c, _ in
      guard role(c) == "AXButton" else { return true }
      count += 1
      let reason = valueText(c).map { $0.isEmpty ? "" : "  (hidden: \($0))" } ?? ""
      let selected = (attr(c, kAXSelectedAttribute) as? Bool) == true ? " *selected*" : ""
      ins.rows.append("result \(short(label(c), 70))\(reason)\(selected)")
      return false
    }
    ins.resultCount = count
    if ins.rows.count > maxRows {
      let n = ins.rows.count - maxRows
      ins.rows = Array(ins.rows.prefix(maxRows)) + ["      … \(n) more rows (--rows N)"]
    }
    return ins
  }
  guard let outline = first(pane, { role($0) == "AXOutline" || role($0) == "AXList" || role($0) == "AXTable" }) else {
    // nothing listed: say what stands in its place
    var texts: [String] = []
    walk(pane) { c, _ in
      if role(c) == "AXStaticText", let v = valueText(c), !v.isEmpty { texts.append(v) }
      return true
    }
    ins.placeholder = texts.joined(separator: " / ")
    return ins
  }
  var current: String?
  var settings = 0
  func closeModule() {
    if let c = current, settings > 0 { ins.expanded.append("\(c) (\(settings) visible)") }
  }
  for row in children(outline) where role(row) == "AXRow" {
    // a module header is a row whose cell holds a group with a checkbox
    var header: AXUIElement?
    var parts: [String] = []
    walk(row) { c, d in
      let r = role(c)
      if r == "AXCheckBox", header == nil, d <= 4,
         let g = children(row).first.flatMap({ children($0).first }), role(g) == "AXGroup",
         children(g).contains(where: { CFEqual($0, c) }) {
        header = c
        return false
      }
      switch r {
      case "AXStaticText": if let v = valueText(c), !v.isEmpty { parts.append(v) }
      case "AXTextField": parts.append("[\(valueText(c) ?? "")]")
      case "AXPopUpButton": parts.append("<\(valueText(c) ?? label(c))>")
      case "AXCheckBox": parts.append("\(valueText(c) == "1" ? "[x]" : "[ ]") \(label(c))")
      case "AXButton": let l = label(c); if !l.isEmpty { parts.append("(\(l))") }
      case "AXSlider": return false
      default: break
      }
      return true
    }
    if let h = header {
      closeModule()
      ins.moduleCount += 1
      current = label(h)
      settings = 0
      let disclosing = (attr(row, "AXDisclosing") as? Bool) ?? false
      ins.rows.append("\(valueText(h) == "1" ? "on " : "off") \(label(h))\(disclosing ? " ▾" : "")")
    } else {
      settings += 1
      // a selected row in a plain list (search results) is worth knowing
      let selected = (attr(row, kAXSelectedAttribute) as? Bool) == true ? " *selected*" : ""
      ins.rows.append("      \(short(parts.joined(separator: " "), 70))\(selected)")
    }
  }
  closeModule()
  if ins.rows.count > maxRows {
    let n = ins.rows.count - maxRows
    ins.rows = Array(ins.rows.prefix(maxRows)) + ["      … \(n) more rows (--rows N)"]
  }
  return ins
}

func canvasTexts(_ canvas: AXUIElement?) -> [String] {
  guard let canvas else { return [] }
  var texts: [String] = []
  walk(canvas) { c, _ in
    switch role(c) {
    case "AXStaticText": if let v = valueText(c), !v.isEmpty { texts.append(v) }
    case "AXProgressIndicator", "AXBusyIndicator": texts.append("busy: \(label(c))")
    case "AXButton": let l = label(c); if !l.isEmpty { texts.append("(\(l))") }
    default: break
    }
    return true
  }
  return texts
}

func describe(_ e: AXUIElement) -> String {
  var s = role(e)
  let sr = subrole(e)
  if !sr.isEmpty, sr != "AXUnknown" { s += "/\(sr)" }
  let l = label(e), id = ident(e)
  if !l.isEmpty { s += " \"\(short(l, 40))\"" }
  if !id.isEmpty { s += " id=\(short(id, 40))" }
  if let v = valueText(e) { s += " value=\"\(short(v, 40))\"" }
  return s
}

struct State {
  var title = ""
  var frame = CGRect.zero
  var hasWindow = false
  var modals: [Modal] = []
  var focused: AXUIElement?
  var focusedDesc = "none"
  var focusedIsSearch = false
  var ins = Inspector()
  var hasInspector = false
  var canvas: [String] = []
  var rendered: Bool { canvas.contains { $0.hasPrefix("render ") } }
  var busy: String? { canvas.first { $0.hasPrefix("Opening") || $0.hasPrefix("busy:") || $0 == "Starting…" } }
}

func readState(maxRows: Int = 40, inspectorToo: Bool = true) -> State {
  var st = State()
  guard let w = mainWindow() else { return st }
  st.hasWindow = true
  st.title = str(w, kAXTitleAttribute) ?? ""
  st.frame = frame(w)
  st.modals = modals()
  if let f = attr(app, kAXFocusedUIElementAttribute), CFGetTypeID(f) == AXUIElementGetTypeID() {
    let fe = f as! AXUIElement
    st.focused = fe
    st.focusedDesc = describe(fe)
    st.focusedIsSearch = isSearchField(fe)
  }
  let (pane, canvas) = inspector(w)
  st.canvas = canvasTexts(canvas)
  if inspectorToo, let pane {
    st.hasInspector = true
    st.ins = readInspector(pane, maxRows: maxRows)
  }
  return st
}

func printState(_ st: State, verbose: Bool) {
  print("app       pid \(pid), frontmost: \(frontmostDesc())")
  if axTimedOut { print("WARNING   AX requests timed out: the app's main thread is not responding") }
  guard st.hasWindow else { print("window    NONE (the app has no window yet, or it closed)"); return }
  print("window    \"\(st.title)\" at \(fmt(st.frame))")
  if st.modals.isEmpty {
    print("alert     none")
  } else {
    for m in st.modals {
      print("\(m.kind.contains("open panel") ? "SHEET    " : "ALERT    ") \(m.kind) at \(fmt(frame(m.element))) (actions refuse until it is answered; --alert acts on it)")
      for t in m.texts.prefix(12) { print("            text: \(short(t, 200))") }
      if !m.fields.isEmpty { print("            fields: \(m.fields.prefix(6).joined(separator: ", "))") }
      if !m.selected.isEmpty { print("            selected: \(m.selected.prefix(6).joined(separator: ", "))") }
      print("            buttons: \(m.buttons.prefix(12).map { "[\($0)]" }.joined(separator: " "))")
    }
  }
  print("focused   \(st.focusedDesc)\(st.focusedIsSearch ? " (the inspector search field)" : "")")
  let hud = st.canvas.filter { $0.hasPrefix("render ") || $0.hasPrefix("edit→screen") }
  let other = st.canvas.filter { !hud.contains($0) }
  print("canvas    \(st.rendered ? "frame rendered" : "NO FRAME YET")\(hud.isEmpty ? "" : ": " + hud.joined(separator: " | "))")
  if !other.isEmpty { print("          shows: \(other.joined(separator: " / "))") }
  if st.hasInspector {
    let i = st.ins
    if let n = i.resultCount {
      print("inspector search \"\(i.searchText)\", \(n) results listed (the modules are hidden)")
    } else {
      print("inspector search \"\(i.searchText)\", \(i.moduleCount) module rows visible, expanded: \(i.expanded.isEmpty ? "none" : i.expanded.joined(separator: ", "))")
    }
    if !i.placeholder.isEmpty { print("          shows: \(i.placeholder)") }
    if verbose { for r in i.rows { print("          \(r)") } }
  } else {
    print("inspector hidden")
  }
}

// MARK: guards and synthetic input

func refuse(_ why: String) -> Never {
  print("REFUSED   \(why)")
  print("--- state")
  printState(readState(), verbose: false)
  exit(1)
}

func ensureFront() {
  if !frontmost() {
    running.activate()
    for _ in 0..<20 where !frontmost() { pause(0.05) }
  }
  guard frontmost() else { refuse("our app is not frontmost (frontmost: \(frontmostDesc())) and did not come forward") }
}

/// the topmost on-screen window at a point (screen coordinates, top-left origin)
func ownerOfTopWindow(at p: CGPoint) -> (pid: pid_t, name: String)? {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  for w in list {
    guard let b = w[kCGWindowBounds as String] as? [String: CGFloat],
          let layer = w[kCGWindowLayer as String] as? Int, layer < 1000,
          (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
    let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
    if r.contains(p) {
      return ((w[kCGWindowOwnerPID as String] as? pid_t) ?? 0, (w[kCGWindowOwnerName as String] as? String) ?? "?")
    }
  }
  return nil
}

func guardPoint(_ p: CGPoint, allowModal: Bool) {
  ensureFront()
  let st = readState(inspectorToo: false)
  guard st.hasWindow else { refuse("our app has no window") }
  let ms = st.modals
  if let m = ms.first {
    let inModal = frame(m.element).contains(p)
    if !(allowModal && inModal) {
      refuse("an alert is open; read it and deal with it deliberately (`appstate press <button>`): \(m.texts.prefix(3).joined(separator: " | "))")
    }
  }
  guard st.frame.contains(p) else {
    refuse(String(format: "point %.0f,%.0f is outside our window (%@)", p.x, p.y, fmt(st.frame)))
  }
  guard let top = ownerOfTopWindow(at: p) else { refuse("no on-screen window at the point") }
  guard top.pid == pid else { refuse("another app's window (pid \(top.pid)) covers the point") }
}

func click(_ p: CGPoint, count: Int = 1) {
  for n in 1...count {
    for t in [CGEventType.leftMouseDown, .leftMouseUp] {
      // re-checked per event: focus can move between them
      guard frontmost() else { refuse("lost frontmost mid-click") }
      let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!
      e.setIntegerValueField(.mouseEventClickState, value: Int64(n))
      e.post(tap: .cghidEventTap)
      pause(0.03)
    }
  }
}

let keyCodes: [String: CGKeyCode] = [
  "return": 36, "enter": 76, "tab": 48, "space": 49, "delete": 51, "escape": 53, "esc": 53,
  "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "fwddelete": 117,
  "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
  "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
  "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37,
  "j": 38, "k": 40, "n": 45, "m": 46, ",": 43, ".": 47, "/": 44,
]

func postKey(_ code: CGKeyCode, _ flags: CGEventFlags, text: String? = nil) {
  for down in [true, false] {
    guard frontmost() else { refuse("lost frontmost while typing") }
    let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
    e.flags = flags
    if let text {
      let u = Array(text.utf16)
      e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
    }
    // the HID tap, behind the frontmost guard: posting to the pid did not
    // reach SwiftUI's text fields
    e.post(tap: .cghidEventTap)
    pause(0.012)
  }
}

func parseKey(_ spec: String) -> (CGKeyCode, CGEventFlags)? {
  var flags: CGEventFlags = []
  var parts = spec.lowercased().split(separator: "+").map(String.init)
  guard let k = parts.popLast() else { return nil }
  for m in parts {
    switch m {
    case "cmd", "command": flags.insert(.maskCommand)
    case "shift": flags.insert(.maskShift)
    case "opt", "alt", "option": flags.insert(.maskAlternate)
    case "ctrl", "control": flags.insert(.maskControl)
    default: return nil
    }
  }
  guard let code = keyCodes[k] else { return nil }
  return (code, flags)
}

// MARK: finding targets

/// an element in our window (or its alert) by label, title, value or
/// identifier; "search" names the inspector's search field
func findTarget(_ name: String, in root: AXUIElement, roles: Set<String>? = nil) -> AXUIElement? {
  if name == "search" { return first(root) { isSearchField($0) } }
  return first(root) { e in
    let r = role(e)
    if let roles, !roles.contains(r) { return false }
    guard r != "AXRow", r != "AXCell", r != "AXGroup" || !ident(e).isEmpty else { return false }
    return label(e) == name || ident(e) == name || (r == "AXStaticText" || r == "AXPopUpButton") && valueText(e) == name
  }
}
let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

func targetRoot(allowModal: Bool) -> AXUIElement {
  guard let w = mainWindow() else { refuse("our app has no window") }
  if allowModal, let m = modals().first { return m.element }
  return w
}

// MARK: menus

func menuItems(_ title: String) -> (AXUIElement, [AXUIElement])? {
  guard let bar = attr(app, kAXMenuBarAttribute) else { return nil }
  for m in children(bar as! AXUIElement) where str(m, kAXTitleAttribute) == title {
    let sub = children(m).first
    return (m, sub.map(children) ?? [])
  }
  return nil
}

// MARK: wait

func waitFor(_ what: String, timeout: Double, _ check: (State) -> (done: Bool, failure: String?)) -> Never {
  let end = Date().addingTimeInterval(timeout)
  var last = State()
  let start = Date()
  repeat {
    guard ourApp()?.processIdentifier == pid else { die(1, "GONE      the app exited while waiting for \(what)") }
    axTimedOut = false
    last = readState()
    let r = check(last)
    if let f = r.failure {
      print("FAILED    waiting for \(what): \(f)")
      printState(last, verbose: false)
      exit(1)
    }
    if r.done {
      print(String(format: "OK        %@ after %.1f s", what, Date().timeIntervalSince(start)))
      printState(last, verbose: false)
      exit(0)
    }
    pause(0.1)
  } while Date() < end
  print(String(format: "TIMEOUT   %.1f s waiting for %@", timeout, what))
  printState(last, verbose: false)
  exit(1)
}

// MARK: commands

func option(_ name: String) -> String? {
  guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
  let v = args[i + 1]
  args.removeSubrange(i...(i + 1))
  return v
}
func flag(_ name: String) -> Bool {
  guard let i = args.firstIndex(of: name) else { return false }
  args.remove(at: i)
  return true
}

let timeout = option("--timeout").flatMap(Double.init) ?? 10
let maxRows = option("--rows").flatMap(Int.init) ?? 40
let allowAlert = flag("--alert")
let fieldOnly = flag("--field")
let quiet = flag("--quiet")
let cmd = args.first ?? "state"
let rest = Array(args.dropFirst())

func after(_ what: String) -> Never {
  // let the app react before reading it back
  pause((Double(env["APPSTATE_SETTLE_MS"] ?? "250") ?? 250) / 1000)
  print("DONE      \(what)")
  if !quiet { printState(readState(maxRows: maxRows), verbose: false) }
  exit(0)
}

switch cmd {
case "state", "rows":
  attach()
  let st = readState(maxRows: maxRows)
  printState(st, verbose: cmd == "rows" || flag("-v"))
  exit(axTimedOut ? 3 : 0)

case "pid":
  attach()
  print(pid)

case "tree":
  attach()
  let filter = rest.first ?? ""
  let root = targetRoot(allowModal: allowAlert)
  walk(root) { e, d in
    let help = str(e, kAXHelpAttribute) ?? ""
    let line = "\(String(repeating: " ", count: d))\(describe(e)) \(fmt(frame(e)))\(help.isEmpty ? "" : " help: \(help)")"
    if filter.isEmpty || line.localizedCaseInsensitiveContains(filter) { print(line) }
    return true
  }

case "menu":
  attach()
  guard let title = rest.first, let (_, items) = menuItems(title) else { die(1, "no menu \(rest.first ?? "") (usage: menu <Menu> [Item])") }
  if rest.count >= 2 {
    let name = rest[1]
    guard let item = items.first(where: { str($0, kAXTitleAttribute) == name }) else {
      die(1, "no item \"\(name)\" in \(title): \(items.compactMap { str($0, kAXTitleAttribute) }.filter { !$0.isEmpty })")
    }
    guard (attr(item, kAXEnabledAttribute) as? Bool) == true else { refuse("\(title) > \(name) is disabled") }
    if let m = modals().first, !allowAlert { refuse("an alert is open: \(m.texts.prefix(3).joined(separator: " | "))") }
    let err = AXUIElementPerformAction(item, kAXPressAction as CFString)
    guard err == .success else { die(1, "AXPress on \(title) > \(name) failed: \(err.rawValue)") }
    after("pressed \(title) > \(name)")
  }
  // enabled states are as last validated by AppKit
  for i in items {
    let t = str(i, kAXTitleAttribute) ?? ""
    if t.isEmpty { print("  ----"); continue }
    let enabled = (attr(i, kAXEnabledAttribute) as? Bool) ?? false
    let mark = (str(i, "AXMenuItemMarkChar") ?? "").isEmpty ? " " : "✓"
    var key = str(i, "AXMenuItemCmdChar") ?? ""
    if !key.isEmpty, let mods = attr(i, "AXMenuItemCmdModifiers") as? Int {
      // kAXMenuItemModifier: 1 shift, 2 option, 4 control, 8 no command
      key = (mods & 4 != 0 ? "⌃" : "") + (mods & 2 != 0 ? "⌥" : "") + (mods & 1 != 0 ? "⇧" : "") + (mods & 8 == 0 ? "⌘" : "") + key
    }
    print("  \(mark) \(enabled ? "   " : "off") \(t)\(key.isEmpty ? "" : "  \(key)")")
  }

case "press":
  // AXPress by label: goes to our pid, no synthetic event
  attach()
  guard let name = rest.first else { die(2, "usage: press <label> [--alert]") }
  let ms = modals()
  if let m = ms.first, !allowAlert {
    refuse("an alert is open; to answer it, read it, then `press \"\(name)\" --alert`. Alert: \(m.texts.prefix(3).joined(separator: " | "))")
  }
  let root = targetRoot(allowModal: allowAlert)
  guard let e = findTarget(name, in: root) else { refuse("nothing labeled \"\(name)\" in \(allowAlert && !ms.isEmpty ? "the alert" : "our window")") }
  print("TARGET    \(describe(e)) at \(fmt(frame(e)))")
  let err = AXUIElementPerformAction(e, kAXPressAction as CFString)
  guard err == .success else { die(1, "AXPress failed: \(err.rawValue)") }
  after("pressed \"\(name)\"")

case "click", "dclick":
  attach()
  var p: CGPoint
  var desc: String
  if rest.count >= 2, let x = Double(rest[0]), let y = Double(rest[1]) {
    p = CGPoint(x: x, y: y)
    desc = String(format: "%.0f,%.0f", x, y)
  } else if let name = rest.first {
    let root = targetRoot(allowModal: allowAlert)
    guard let e = findTarget(name, in: root, roles: fieldOnly ? textRoles : nil) else {
      refuse("nothing labeled \"\(name)\"\(fieldOnly ? " (text fields only)" : "") in our window")
    }
    let f = frame(e)
    p = CGPoint(x: f.midX, y: f.midY)
    desc = "\(describe(e)) at \(fmt(f))"
  } else { die(2, "usage: click <x> <y> | click <label>|search [--alert]") }
  guardPoint(p, allowModal: allowAlert)
  print("TARGET    \(desc)")
  click(p, count: cmd == "dclick" ? 2 : 1)
  after("\(cmd == "dclick" ? "double-clicked" : "clicked") \(String(format: "%.0f,%.0f", p.x, p.y))")

case "type":
  // type <text> [--into search|<label>]: refuses unless the target is focused
  attach()
  guard let text = rest.first else { die(2, "usage: type <text> [--into search|<label>]") }
  let into = option("--into") ?? "search"
  ensureFront()
  if let m = modals().first, !allowAlert { refuse("an alert is open, keys would go to it: \(m.texts.prefix(3).joined(separator: " | "))") }
  let root = targetRoot(allowModal: allowAlert)
  guard let target = findTarget(into, in: root, roles: textRoles) else { refuse("no text field \"\(into)\" in our window") }
  let focusedEl = attr(app, kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }
  // the focused element is the field itself, or its field editor inside it
  let focusedOK = focusedEl.map { f in CFEqual(f, target) || (frame(target).contains(frame(f)) && frame(f).width > 0) } ?? false
  guard focusedOK else {
    refuse("\(into) is not focused (focused: \(focusedEl.map(describe) ?? "none")); `appstate click \(into == "search" ? "search" : "\"\(into)\" --field")` first and read `focused`")
  }
  let before = valueText(target) ?? ""
  for ch in text { postKey(0, [], text: String(ch)) }
  // read it back: the field must show what was typed, and have changed. it
  // may have had the text before
  func typed(_ now: String) -> Bool { now.contains(text) && now != before }
  var now = before
  for _ in 0..<20 {
    now = valueText(target) ?? ""
    if typed(now) { break }
    pause(0.05)
  }
  if typed(now) {
    print("TYPED     \"\(text)\" into \(into): field now \"\(now)\"")
    after("typed")
  }
  print("TEXT MISSING typed \"\(text)\" into \(into) but the field shows \"\(now)\" (was \"\(before)\")")
  printState(readState(maxRows: maxRows), verbose: false)
  exit(1)

case "key":
  // key <spec>: cmd+f, escape, return, shift+cmd+z ...
  attach()
  guard let spec = rest.first, let (code, flags) = parseKey(spec) else { die(2, "usage: key <[cmd+][shift+][opt+][ctrl+]name>, names: \(keyCodes.keys.sorted().joined(separator: " "))") }
  ensureFront()
  if let m = modals().first, !allowAlert {
    refuse("an alert is open, the key would go to it; read it first and pass --alert to mean it: \(m.texts.prefix(3).joined(separator: " | "))")
  }
  postKey(code, flags)
  after("key \(spec)")

case "wait":
  attach()
  guard let what = rest.first else { die(2, "usage: wait window|title <s>|open <name>|rendered|alert|noalert|focused <search|label>|idle [--timeout s]") }
  let arg = rest.count > 1 ? rest[1] : ""
  // a wait for something else ends early on an alert: it will not go away
  // by itself, and it is the thing to read
  func alertFails(_ st: State) -> String? {
    st.modals.first.map { "an alert appeared: \($0.texts.prefix(3).joined(separator: " | "))" }
  }
  switch what {
  case "window": waitFor("a window", timeout: timeout) { ($0.hasWindow, nil) }
  case "title": waitFor("title containing \"\(arg)\"", timeout: timeout) { ($0.title.contains(arg), alertFails($0)) }
  case "rendered": waitFor("a rendered frame", timeout: timeout) { ($0.rendered && $0.busy == nil, alertFails($0)) }
  case "open":
    // the title names the file, nothing is busy, and a frame is up
    waitFor("\"\(arg)\" open with a frame", timeout: timeout) {
      ($0.title.contains(arg) && $0.rendered && $0.busy == nil, alertFails($0))
    }
  case "alert": waitFor("an alert", timeout: timeout) { (!$0.modals.isEmpty, nil) }
  case "noalert": waitFor("no alert", timeout: timeout) { ($0.modals.isEmpty, nil) }
  case "focused":
    waitFor("\(arg) focused", timeout: timeout) { st in
      guard let f = st.focused else { return (false, alertFails(st)) }
      if arg == "search" { return (st.focusedIsSearch, alertFails(st)) }
      return (label(f) == arg || ident(f) == arg, alertFails(st))
    }
  case "idle":
    // the main thread answers AX quickly again
    waitFor("an idle main thread", timeout: timeout) { _ in
      let t = Date()
      _ = attr(app, kAXFocusedUIElementAttribute)
      return (Date().timeIntervalSince(t) < 0.05, nil)
    }
  default: die(2, "unknown wait \(what)")
  }

case "shot":
  // our window only, never the screen
  attach()
  let out = rest.first ?? "appstate.png"
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
  guard let w = list.first(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }),
        let id = w[kCGWindowNumber as String] as? Int else { die(1, "no on-screen window of ours to capture") }
  let p = Process()
  p.executableURL = URL(filePath: "/usr/sbin/screencapture")
  p.arguments = ["-o", "-x", "-l", "\(id)", out]
  try p.run()
  p.waitUntilExit()
  guard p.terminationStatus == 0 else { die(1, "screencapture failed (\(p.terminationStatus)); Screen Recording permission?") }
  print("SHOT      \(out) (window \(id)); look at it")

case "open":
  // open <path>: File > Open…, Go to Folder, the path, Open, as a user
  // would, checking the state at each step and stopping at the first
  // surprise with what was seen
  attach()
  guard let path = rest.first else { die(2, "usage: open <path> [--timeout s]") }
  let name = URL(filePath: path).lastPathComponent
  func stop(_ step: String, _ why: String) -> Never {
    print("STOPPED   at \"\(step)\": \(why)")
    printState(readState(), verbose: false)
    exit(1)
  }
  func poll(_ seconds: Double, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    repeat { if cond() { return true }; pause(0.05) } while Date() < end
    return false
  }
  func panel() -> Modal? { modals().first { $0.kind.contains("open panel") } }
  if let m = modals().first { refuse("an alert is open: \(m.texts.prefix(3).joined(separator: " | "))") }
  guard let (_, items) = menuItems("File"), let item = items.first(where: { str($0, kAXTitleAttribute) == "Open…" }) else {
    stop("File > Open…", "no such menu item")
  }
  guard (attr(item, kAXEnabledAttribute) as? Bool) == true else { stop("File > Open…", "the item is disabled") }
  AXUIElementPerformAction(item, kAXPressAction as CFString)
  guard poll(5, { panel() != nil }) else { stop("File > Open…", "no open panel came up") }
  print("STEP      open panel is up")
  ensureFront()
  // Go to Folder takes a file path too, and selects the file
  postKey(5, [.maskCommand, .maskShift])
  func pathField() -> AXUIElement? { panel().flatMap { m in first(m.element) { ident($0) == "PathTextField" } } }
  func focusedIs(_ e: AXUIElement) -> Bool {
    guard let f = attr(app, kAXFocusedUIElementAttribute) else { return false }
    return CFEqual(f as! AXUIElement, e)
  }
  guard poll(3, { pathField().map(focusedIs) == true }), let field = pathField() else {
    stop("Go to Folder (⇧⌘G)", "its path field did not come up focused")
  }
  postKey(0, .maskCommand)
  for ch in path { postKey(0, [], text: String(ch)) }
  guard poll(2, { valueText(field) == path }) else {
    stop("typing the path", "the field shows \"\(valueText(field) ?? "")\", not the path")
  }
  print("STEP      path typed and confirmed in Go to Folder")
  postKey(36, [])
  guard poll(3, { pathField() == nil && panel()?.selected.contains(name) == true }) else {
    stop("Go to Folder: Return", "the panel did not select \(name) (does the file exist, and is its type one the panel accepts?)")
  }
  print("STEP      panel selected \(name)")
  guard let p = panel(), let ok = first(p.element, { role($0) == "AXButton" && (ident($0) == "OKButton" || label($0) == "Open") }) else {
    stop("Open button", "not found")
  }
  guard (attr(ok, kAXEnabledAttribute) as? Bool) == true else { stop("Open button", "disabled: the panel will not open this file") }
  // the HUD keeps the last image's render time until a new frame lands
  let hudBefore = readState(inspectorToo: false).canvas.first { $0.hasPrefix("render ") }
  AXUIElementPerformAction(ok, kAXPressAction as CFString)
  print("STEP      pressed Open")
  waitFor("\"\(name)\" open with a new frame", timeout: timeout) { st in
    let modal = st.modals.first.map { "an alert appeared: \($0.texts.prefix(3).joined(separator: " | "))" }
    let hud = st.canvas.first { $0.hasPrefix("render ") }
    return (st.title.contains(name) && st.rendered && st.busy == nil && hud != hudBefore, modal)
  }

case "time":
  // how long one state read takes, for the budget
  attach()
  let t = Date()
  _ = readState(maxRows: maxRows)
  print(String(format: "state read in %.0f ms", Date().timeIntervalSince(t) * 1000))

default:
  die(2, "unknown command \(cmd); see apple/scripts/appstate for usage")
}
