// appchannel: appstate's default mode. It drives our app through its
// automation channel (a unix socket the app opens only when launched with
// DARKROOM_AUTOMATION), so it needs neither the screen nor the keyboard
// focus: the app stays in the background and the user keeps working. See
// the appstate wrapper for usage; `appstate --interactive ...` is the old
// Accessibility and synthetic-event path, for what still needs the screen.
import AppKit
import CoreGraphics
import Foundation

setvbuf(stdout, nil, _IONBF, 0)
let env = ProcessInfo.processInfo.environment
let socketPath = env["APPSTATE_SOCKET"] ?? (NSTemporaryDirectory() + "darkroom-automation/sock")
let exePath = env["APPSTATE_EXE"] ?? ""
var args = Array(CommandLine.arguments.dropFirst())

func die(_ code: Int32, _ msg: String) -> Never { print(msg); exit(code) }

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

// MARK: the socket

/// one command, one answer. nil: nothing listens (the app is not running,
/// or was started without the channel)
func send(_ command: [String: Any], quiet: Bool = false) -> [String: Any]? {
  let c = socket(AF_UNIX, SOCK_STREAM, 0)
  guard c >= 0 else { return nil }
  defer { close(c) }
  var on: Int32 = 1
  setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let bytes = Array(socketPath.utf8)
  guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { die(2, "socket path too long: \(socketPath)") }
  withUnsafeMutableBytes(of: &address.sun_path) { b in
    b.copyBytes(from: bytes)
    b[bytes.count] = 0
  }
  let ok = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(c, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
  }
  guard ok == 0 else { return nil }
  var line = try! JSONSerialization.data(withJSONObject: command)
  line.append(UInt8(ascii: "\n"))
  _ = line.withUnsafeBytes { write(c, $0.baseAddress, $0.count) }
  var answer = Data()
  var buffer = [UInt8](repeating: 0, count: 65536)
  while !answer.contains(UInt8(ascii: "\n")) {
    let n = read(c, &buffer, buffer.count)
    guard n > 0 else { break }
    answer.append(contentsOf: buffer[0..<n])
  }
  return (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any]
}

func request(_ command: [String: Any]) -> [String: Any] {
  guard let answer = send(command) else {
    die(2, "NOT RUNNING: nothing answers on \(socketPath). Start the app with `appstate launch <image>` (or DARKROOM_AUTOMATION=<socket> apple/run.sh)")
  }
  return answer
}

// MARK: printing

func ms(_ v: Any?) -> String { (v as? Double).map { String(format: "%.1f ms", $0) } ?? "-" }

func printState(_ s: [String: Any]) {
  let win = s["window"] as? [String: Any]
  print("app       pid \(s["pid"] ?? "?"), \((s["active"] as? Bool) == true ? "ACTIVE (it took the focus)" : "in the background"); frontmost: \(s["frontmost"] ?? "-")")
  if let w = win {
    let shown = (w["visible"] as? Bool) == true ? "visible" : ((w["minimized"] as? Bool) == true ? "minimized" : "occluded")
    print("window    \"\(s["title"] ?? "")\" \(w["frame"] ?? ""), \(shown), focus on \(w["focused"] ?? "-")")
  } else {
    print("window    NONE (no window yet, or it closed)")
  }
  if let a = s["alert"] as? [String: Any] {
    print("ALERT     \(a["title"] ?? a["sheet"] ?? a["modal"] ?? "")")
    if let m = a["message"] { print("            text: \(m)") }
    print("            (read it, then `appstate dismiss`)")
  } else {
    print("alert     none")
  }
  if (s["starting"] as? Bool) == true { print("engine    starting") }
  if let busy = s["busy"] { print("busy      \(busy)") }
  let rendered = (s["rendered"] as? Bool) == true
  print("canvas    \(rendered ? "frame rendered" : "NO FRAME YET")\(rendered ? ", \((s["settled"] as? Bool) == true ? "settled" : "drafts or edits pending")" : ""): \(s["frame"] ?? "-"); render \(ms(s["renderMs"])), edit->screen \(ms(s["latencyMs"])); frames from the engine \(s["framesArrived"] ?? 0), presented \(s["framesPresented"] ?? 0)")
  if let z = s["zoom"] as? [String: Any] {
    print("view      \(s["orientation"] ?? ""); \((z["actualSize"] as? Bool) == true ? "actual size" : (z["canZoomOut"] as? Bool) == true ? "zoomed" : "fit")")
  }
  if let search = s["search"] as? [String: Any] {
    let text = search["text"] as? String ?? ""
    if text.isEmpty {
      print("inspector search \"\", expanded: \((s["expanded"] as? [String])?.joined(separator: ", ") ?? "none")")
    } else {
      print("inspector search \"\(text)\", \(search["results"] ?? 0) results\(search["selection"].map { ", selected \($0)" } ?? "")")
    }
  }
  if let c = s["crop"] as? [String: Any], (c["mode"] as? Bool) == true || ((c["canvas"] as? [String: Any])?["uncropped"] as? Bool) == true {
    let canvas = c["canvas"] as? [String: Any]
    func rect(_ v: Any?) -> String { ((v as? [Any]) ?? []).map { "\($0)" }.joined(separator: " ") }
    print("crop      mode \((c["mode"] as? Bool) == true ? "ON" : "off"); canvas shows the image \((canvas?["uncropped"] as? Bool) == true ? "uncropped, box \(rect(canvas?["box"])) (x y w h) of \(rect(canvas?["bounds"]))" : "cropped")")
  }
  if let u = s["undo"] as? [String: Any] {
    print("undo      \((u["canUndo"] as? Bool) == true ? "Undo \(u["undoName"] ?? "")" : "nothing to undo"); \((u["canRedo"] as? Bool) == true ? "Redo \(u["redoName"] ?? "")" : "nothing to redo")")
  }
}

/// an action's answer, then the state it left: read both
func report(_ answer: [String: Any], what: String) -> Never {
  var shown = answer
  shown["ok"] = nil
  let state = shown.removeValue(forKey: "state") as? [String: Any]
  if (answer["ok"] as? Bool) == true {
    let detail = (try? JSONSerialization.data(withJSONObject: shown, options: [.sortedKeys]))
      .map { String(decoding: $0, as: UTF8.self) } ?? ""
    print("OK        \(what) \(shown.isEmpty ? "" : detail)")
    printState(request(["cmd": "state"]))
    exit(0)
  }
  print("FAILED    \(what): \(answer["error"] ?? "?")")
  if let alert = shown["alert"] as? [String: Any] { print("ALERT     \(alert)") }
  printState(state ?? request(["cmd": "state"]))
  exit(1)
}

// MARK: commands

let cmd = args.isEmpty ? "state" : args.removeFirst()
let timeout = Double(option("--timeout") ?? "") ?? 10

switch cmd {
case "state":
  printState(request(["cmd": "state"]))

case "json":
  // the raw answer to a command given as JSON, e.g. appstate json '{"cmd":"modules"}'
  guard let text = args.first, let data = text.data(using: .utf8),
        let command = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
    die(2, "usage: appstate json '{\"cmd\": ...}'")
  }
  let answer = request(command)
  let out = try! JSONSerialization.data(withJSONObject: answer, options: [.prettyPrinted, .sortedKeys])
  print(String(decoding: out, as: UTF8.self))
  exit((answer["ok"] as? Bool) == true ? 0 : 1)

case "photos":
  // photos [folder]
  var command: [String: Any] = ["cmd": "photos"]
  if let folder = args.first { command["folder"] = folder }
  let answer = request(command)
  for p in answer["photos"] as? [[String: Any]] ?? [] { print(p["id"] ?? "-", p["name"] ?? "-", p["version"] ?? "-") }
  exit((answer["ok"] as? Bool) == true ? 0 : 1)

case "ping":
  // exit 0 once the channel answers; for scripts that wait for a launch
  exit(send(["cmd": "ping"]) != nil ? 0 : 2)

case "wait":
  guard let what = args.first else { die(2, "usage: appstate wait started|open [name]|rendered|settled|alert [--timeout s]") }
  var c: [String: Any] = ["cmd": "wait", "for": what, "timeout": timeout]
  if args.count > 1 { c["name"] = args[1] }
  report(request(c), what: "wait \(args.joined(separator: " "))")

case "open":
  let stall = flag("--stall")
  guard let path = args.first else { die(2, "usage: appstate open <path> [--stall]") }
  let full = URL(filePath: path).standardizedFileURL.path
  if stall {
    // the main thread's worst stall from the open until its image's first
    // frame has been on screen 1.5 s
    report(request(["cmd": "open", "path": full, "stall": true, "timeout": max(timeout, 30)]), what: "open \(full)")
  }
  let opening = request(["cmd": "open", "path": full])
  guard (opening["ok"] as? Bool) == true else { report(opening, what: "open \(full)") }
  report(request(["cmd": "wait", "for": "open", "name": URL(filePath: full).lastPathComponent, "timeout": max(timeout, 30)]),
         what: "open \(full)")

case "listed":
  // the inspector's list as shown: hidden modules marked
  let answer = request(["cmd": "listed"])
  guard (answer["ok"] as? Bool) == true else { report(answer, what: "listed") }
  print("hidden: \((answer["hiddenOps"] as? [String] ?? []).joined(separator: " ")); show hidden modules: \(answer["showHiddenModules"] ?? "")")
  print("favorites \((answer["favoritesOpen"] as? Bool) == false ? "closed" : "open"), modules \((answer["modulesOpen"] as? Bool) == false ? "closed" : "open")")
  print("favorites: \((answer["favorites"] as? [String] ?? []).joined(separator: " ")); image pipeline \((answer["pipelineOpen"] as? Bool) == true ? "open" : "closed"): \((answer["pipeline"] as? [String] ?? []).joined(separator: " "))")
  var group = ""
  for m in answer["listed"] as? [[String: Any]] ?? [] {
    if let g = m["group"] as? String, g != group { group = g; print("-- \(g)") }
    let mark = (m["hidden"] as? Bool) == true ? ((m["grayed"] as? Bool) == true ? "  (hidden, grayed)" : "  (hidden)") : ""
    print("\((m["enabled"] as? Bool) == true ? "[x]" : "[ ]") \(m["id"] ?? "")\(mark)")
  }

case "favorites":
  // favorites [move <module> <index>]
  var c: [String: Any] = ["cmd": "favorites"]
  if args.first == "move" {
    guard args.count == 3, let index = Int(args[2]) else { die(2, "usage: appstate favorites [move <module> <index>]") }
    c["action"] = "move"; c["module"] = args[1]; c["index"] = index
  }
  report(request(c), what: "favorites \(args.joined(separator: " "))")

case "pipeline":
  // pipeline [open|close]: the Image Pipeline group's disclosure
  var c: [String: Any] = ["cmd": "pipeline"]
  if let a = args.first { c["open"] = a == "open" }
  report(request(c), what: "pipeline \(args.joined(separator: " "))")

case "section":
  // section favorites|modules [open|close]: the group's disclosure
  guard let group = args.first else { die(2, "usage: appstate section favorites|modules|adjust|adjust.<group> [open|close]") }
  var c: [String: Any] = ["cmd": "section", "group": group]
  if args.count > 1 { c["open"] = args[1] == "open" }
  report(request(c), what: "section \(args.joined(separator: " "))")

case "adjust":
  // adjust [<control> [value]]: the Adjust panel, or one control set as its
  // slider sets it
  var c: [String: Any] = ["cmd": "adjust"]
  if args.first == "reset" {
    // adjust reset <group>: the sub-group's reset, as its header's button
    guard args.count == 2 else { die(2, "usage: appstate adjust reset whiteBalance|light|color|film") }
    report(request(["cmd": "adjust", "reset": args[1]]), what: "adjust reset")
  }
  if let control = args.first { c["control"] = control }
  if args.count > 1 {
    // a number, on/off for a switch, or a menu's choice by name
    let text = args.dropFirst().joined(separator: " ")
    switch text {
    case "on": c["value"] = 1.0
    case "off": c["value"] = 0.0
    default:
      if let value = Double(text) { c["value"] = value } else { c["choice"] = text }
    }
  }
  let answer = request(c)
  guard (answer["ok"] as? Bool) == true, args.isEmpty else { report(answer, what: "adjust \(args.joined(separator: " "))") }
  for g in answer["groups"] as? [[String: Any]] ?? [] {
    print("-- \(g["title"] ?? "") \((g["open"] as? Bool) == false ? "(closed)" : "")\((g["modified"] as? Bool) == true ? " (modified)" : "")")
    for o in g["controls"] as? [[String: Any]] ?? [] {
      var line = "  \(o["label"] ?? ""): \(o["module"] ?? "-")"
      if let field = o["field"] { line += ".\(field) = \(o["value"] ?? "")" }
      if let shown = o["shown"] { line += " (\(shown))" }
      if (o["enabled"] as? Bool) == false { line += " [off]" }
      if let hidden = o["hidden"] { line += "  hidden: \(hidden)" }
      print(line)
    }
  }

case "modules":
  let answer = request(["cmd": "modules"])
  for m in answer["modules"] as? [[String: Any]] ?? [] {
    print("\((m["enabled"] as? Bool) == true ? "[x]" : "[ ]") \(m["id"] ?? "")  \(m["title"] ?? "")")
  }

case "get":
  guard let module = args.first else { die(2, "usage: appstate get <module> [field]") }
  var c: [String: Any] = ["cmd": "get", "module": module]
  if args.count > 1 { c["field"] = args[1] }
  let answer = request(c)
  guard (answer["ok"] as? Bool) == true else { report(answer, what: "get") }
  print("\(answer["id"] ?? "") \((answer["enabled"] as? Bool) == true ? "on" : "off")")
  for (k, v) in (answer["fields"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) { print("  \(k) = \(v)") }
  // one field: as its row shows it
  if let shown = answer["shown"] { print("  shown \(shown)") }
  if let slider = answer["slider"] as? [Double], let limits = answer["limits"] as? [Double] {
    print("  slider \(slider[0])...\(slider[1]), typed up to \(limits[0])...\(limits[1])")
  }

case "set":
  guard args.count == 3, let value = Double(args[2]) else { die(2, "usage: appstate set <module> <field> <number>") }
  report(request(["cmd": "set", "module": args[0], "field": args[1], "value": value]), what: "set \(args.joined(separator: " "))")

case "type":
  // text typed into a setting's number field, in the units it shows
  guard args.count == 3 else { die(2, "usage: appstate type <module> <field> <text>") }
  report(request(["cmd": "type", "module": args[0], "field": args[1], "text": args[2]]), what: "type \(args.joined(separator: " "))")

case "reset":
  guard let module = args.first else { die(2, "usage: appstate reset <module> [field]") }
  var c: [String: Any] = ["cmd": "reset", "module": module]
  if args.count > 1 { c["field"] = args[1] }
  report(request(c), what: "reset \(args.joined(separator: " "))")

case "aspect":
  // crop's aspect menu, or its landscape/portrait switch
  guard let choice = args.first else { die(2, "usage: appstate aspect <name|start of one|turn>") }
  report(request(["cmd": "aspect", "aspect": args.joined(separator: " ")]), what: "aspect \(choice)")

case "expand":
  // expand <module> on|off [all] [--stall]
  let stall = flag("--stall")
  guard let module = args.first else { die(2, "usage: appstate expand <module> on|off [all] [--stall]") }
  var c: [String: Any] = ["cmd": "expand", "module": module, "on": args.count < 2 || args[1] == "on"]
  if args.dropFirst(2).contains("all") { c["all"] = true }
  if stall { c["stall"] = true }
  report(request(c), what: "expand \(args.joined(separator: " "))")
case "enable", "toggle":
  let stall = flag("--stall")
  guard let module = args.first else { die(2, "usage: appstate enable <module> on|off | toggle <module>") }
  var c: [String: Any] = ["cmd": cmd, "module": module]
  if cmd == "enable" { c["on"] = args.count < 2 || args[1] == "on" }
  if stall { c["stall"] = true }
  report(request(c), what: "\(cmd) \(args.joined(separator: " "))")

case "instance":
  if args.count >= 2, args[0] == "rename" {
    // instance rename <module> [name...]: an empty name numbers it again
    report(request(["cmd": "instance", "action": "rename", "module": args[1],
                    "name": args.dropFirst(2).joined(separator: " ")]), what: "instance \(args.joined(separator: " "))")
  }
  guard args.count == 2, ["new", "duplicate", "delete", "up", "down", "hide", "show", "favorite", "unfavorite"].contains(args[0]) else {
    die(2, "usage: appstate instance new|duplicate|delete|up|down|hide|show|favorite|unfavorite <module> | rename <module> [name]")
  }
  report(request(["cmd": "instance", "action": args[0], "module": args[1]]), what: "instance \(args.joined(separator: " "))")

case "profile":
  // profile input|work|export [name...]: list the menu, or pick
  let answer = request(["cmd": "profile", "slot": args.first ?? "", "name": args.dropFirst().joined(separator: " ")])
  if let choices = answer["choices"] as? [String] {
    print("OK        profile \(args.first ?? "")")
    for c in choices { print("  \(c)") }
    exit(0)
  }
  report(answer, what: "profile \(args.joined(separator: " "))")

case "search":
  let answer = request(["cmd": "search", "text": args.joined(separator: " ")])
  guard (answer["ok"] as? Bool) == true else { report(answer, what: "search") }
  let results = answer["results"] as? [[String: Any]] ?? []
  print("OK        search \"\(answer["text"] ?? "")\": \(results.count) results")
  for (i, r) in results.enumerated() {
    print("  \(i)  \(r["id"] ?? "")  \(r["title"] ?? "")\(r["hidden"].map { "  (hidden: \($0))" } ?? "")\((r["selected"] as? Bool) == true ? "  *selected*" : "")")
  }

case "results":
  let answer = request(["cmd": "results"])
  for (i, r) in (answer["results"] as? [[String: Any]] ?? []).enumerated() {
    print("  \(i)  \(r["id"] ?? "")  \(r["title"] ?? "")\(r["hidden"].map { "  (hidden: \($0))" } ?? "")")
  }

case "select":
  var c: [String: Any] = ["cmd": "select"]
  if let a = args.first { if let i = Int(a) { c["index"] = i } else { c["id"] = args.joined(separator: " ") } }
  report(request(c), what: "select \(args.joined(separator: " "))")

case "undo", "redo":
  report(request(["cmd": cmd]), what: cmd)

case "rotate":
  report(request(["cmd": "rotate", "turn": args.first ?? ""]), what: "rotate \(args.first ?? "")")

case "zoom":
  report(request(["cmd": "zoom", "to": args.first ?? ""]), what: "zoom \(args.first ?? "")")

case "before":
  // before [on|off]
  var c: [String: Any] = ["cmd": "before"]
  if let to = args.first { c["shown"] = to == "on" }
  report(request(c), what: "before \(args.first ?? "")")

case "mode":
  // mode [adjust|crop|modules|preview] [--press] [--stall] [--after s]
  let stall = flag("--stall"), press = flag("--press")
  let after = option("--after").flatMap(Double.init)
  var c: [String: Any] = ["cmd": "mode", "mode": args.first ?? ""]
  if press { c["press"] = true }
  if stall { c["stall"] = true }
  if let after { c["after"] = after }
  report(request(c), what: "mode \(args.first ?? "")")

case "chrome":
  // chrome [inspector|sidebar|filmstrip|interface|esc] [--stall] [--after s]
  let stall = flag("--stall")
  let after = option("--after").flatMap(Double.init)
  var c: [String: Any] = ["cmd": "chrome", "action": args.first ?? ""]
  if stall { c["stall"] = true }
  if let after { c["after"] = after }
  report(request(c), what: "chrome \(args.first ?? "")")

case "crop":
  // crop [enter|done|cancel|toggle|reset] [--stall] [--after s]
  let stall = flag("--stall")
  let after = option("--after").flatMap(Double.init)
  var c: [String: Any] = ["cmd": "crop", "action": args.first ?? ""]
  if stall { c["stall"] = true }
  if let after { c["after"] = after }
  report(request(c), what: "crop \(args.first ?? "")")

case "cropdrag":
  // cropdrag <grab> <dx> <dy> [events] [--shift] [--option] [--stall] [--after s]
  let after = option("--after").flatMap(Double.init)
  let shift = flag("--shift"), option = flag("--option"), stall = flag("--stall")
  guard args.count >= 3, let dx = Double(args[1]), let dy = Double(args[2]) else {
    die(2, "usage: appstate cropdrag <move|left|top|right|bottom|topleft|...> <dx> <dy> [events] [--shift] [--option]")
  }
  var c: [String: Any] = ["cmd": "cropdrag", "grab": args[0], "dx": dx, "dy": dy]
  if args.count >= 4, let events = Int(args[3]) { c["events"] = events }
  if shift { c["shift"] = true }
  if option { c["option"] = true }
  if stall { c["stall"] = true }
  if let after { c["after"] = after }
  report(request(c), what: "cropdrag \(args[0])")

case "cropangle":
  // cropangle set <deg> | drag <deg> [events] | line <x0> <y0> <x1> <y1> [--mouse [--command]] | tool [on|off]
  let action = args.first ?? ""
  var c: [String: Any] = ["cmd": "cropangle", "action": action]
  let nums = args.dropFirst().compactMap(Double.init)
  switch action {
  case "set", "drag":
    guard let angle = nums.first else { die(2, "usage: appstate cropangle \(action) <degrees>\(action == "drag" ? " [events]" : "")") }
    c["angle"] = angle
    if action == "drag", nums.count > 1 { c["events"] = nums[nums.startIndex + 1] }
  case "line":
    guard nums.count == 4 else { die(2, "usage: appstate cropangle line <x0> <y0> <x1> <y1>  (image pixels)") }
    for (k, v) in zip(["x0", "y0", "x1", "y1"], nums) { c[k] = v }
    if flag("--mouse") { c["mouse"] = true }
    if flag("--command") { c["command"] = true }
  case "tool":
    if args.count > 1 { c["on"] = args[1] == "on" }
  default: break
  }
  report(request(c), what: "cropangle \(action)")

case "pinch":
  // pinch to <scale> | by <factor> [events]
  guard args.count >= 2, ["to", "by"].contains(args[0]), let value = Double(args[1]) else {
    die(2, "usage: appstate pinch to <scale> | by <factor> [events]")
  }
  var c: [String: Any] = ["cmd": "pinch", args[0]: value]
  if args.count > 2, let n = Int(args[2]) { c["events"] = n }
  report(request(c), what: "pinch \(args.joined(separator: " "))")

case "pan":
  guard args.count >= 2, let dx = Double(args[0]), let dy = Double(args[1]) else {
    die(2, "usage: appstate pan <dx> <dy> [events]")
  }
  var c: [String: Any] = ["cmd": "pan", "dx": dx, "dy": dy]
  if args.count > 2, let n = Int(args[2]) { c["events"] = n }
  report(request(c), what: "pan \(args.joined(separator: " "))")

case "scroll":
  let pointer = flag("--pointer")
  guard let speed = args.first.flatMap(Double.init) else { die(2, "usage: appstate scroll <speed> [events] [--pointer]") }
  var c: [String: Any] = ["cmd": "scroll", "speed": speed, "pointer": pointer]
  if args.count > 1, let n = Int(args[1]) { c["events"] = n }
  report(request(c), what: "scroll \(args.joined(separator: " "))")

case "menu":
  // menu <Menu> [Item] [--stall] [--after s]
  let stall = flag("--stall")
  let after = option("--after").flatMap(Double.init)
  var c: [String: Any] = ["cmd": "menu", "path": args]
  if stall { c["stall"] = true }
  if let after { c["after"] = after }
  let answer = request(c)
  if args.count == 1, (answer["ok"] as? Bool) == true {
    for i in answer["items"] as? [[String: Any]] ?? [] {
      print("  \((i["enabled"] as? Bool) == true ? " " : "-") \((i["checked"] as? Bool) == true ? "✓" : " ") \(i["title"] ?? "")\((i["key"] as? String).map { $0.isEmpty ? "" : "  \($0)" } ?? "")")
    }
    exit(0)
  }
  report(answer, what: "menu \(args.joined(separator: " > "))")

case "snapshot":
  // the canvas, drawn offscreen by the app: exact pixels, no screen needed
  guard let out = args.first else { die(2, "usage: appstate snapshot <file.png>") }
  report(request(["cmd": "snapshot", "path": URL(filePath: out).standardizedFileURL.path]), what: "snapshot")

case "shot":
  // the whole window as the window server has it, even behind other
  // windows: screencapture -l takes one window and needs no focus
  let out = args.first ?? "appstate.png"
  let s = request(["cmd": "state"])
  guard let w = s["window"] as? [String: Any], let number = w["number"] as? Double else { die(1, "no window to capture") }
  let p = Process()
  p.executableURL = URL(filePath: "/usr/sbin/screencapture")
  p.arguments = ["-o", "-x", "-l", "\(Int(number))", out]
  try p.run()
  p.waitUntilExit()
  guard p.terminationStatus == 0 else { die(1, "screencapture failed (\(p.terminationStatus)); Screen Recording permission?") }
  print("SHOT      \(out) (window \(Int(number)), \((w["visible"] as? Bool) == true ? "visible" : "NOT VISIBLE: the picture may be stale")); look at it")

case "draft":
  report(request(["cmd": "draft", "hold": args.first ?? ""]), what: "draft \(args.first ?? "")")

case "window":
  report(request(["cmd": "window", "place": args.first ?? ""]), what: "window \(args.first ?? "")")

case "click":
  // click x y [count]: window content points from the top left
  var c: [String: Any] = ["cmd": "click"]
  if args.count >= 2, let x = Double(args[0]), let y = Double(args[1]) { c["x"] = x; c["y"] = y }
  if args.count >= 3, let n = Double(args[2]) { c["count"] = n }
  if args.contains("option") { c["option"] = true }
  report(request(c), what: "click \(args.joined(separator: " "))")
case "key":
  // key esc|return|tab|delete|left|right|up|down|space|<text> [cmd]
  var c: [String: Any] = ["cmd": "key", "key": args.first ?? ""]
  if args.dropFirst().contains("cmd") { c["command"] = true }
  report(request(c), what: "key \(args.joined(separator: " "))")
case "film":
  // film missing|read
  report(request(["cmd": "film", "pack": args.first ?? ""]), what: "film \(args.first ?? "")")
case "pick":
  // pick filmBase|autoAdjust [whole | cancel | x y w h]
  var c: [String: Any] = ["cmd": "pick", "what": args.first ?? ""]
  let rest = Array(args.dropFirst())
  if rest.first == "whole" { c["whole"] = true } else if rest.first == "cancel" { c["cancel"] = true }
  else if rest.count == 4 { c["area"] = rest.compactMap { Double($0) } }
  report(request(c), what: "pick \(args.joined(separator: " "))")

case "appearance":
  report(request(["cmd": "appearance", "name": args.first ?? ""]), what: "appearance \(args.first ?? "")")

case "dismiss":
  report(request(["cmd": "dismiss"]), what: "dismiss")

case "bench":
  var c: [String: Any] = ["cmd": "bench"]
  for a in args {
    switch a {
    case "zoom", "curve", "settle": c["mode"] = a
    case "film": c["film"] = true
    case "actual": c["actual"] = true
    case let a where a.contains("."): c["drag"] = a
    default: die(2, "usage: appstate bench [zoom|curve|settle] [film] [actual] [<op>.<field>]")
    }
  }
  let answer = request(c)
  guard (answer["ok"] as? Bool) == true else { report(answer, what: "bench") }
  print(answer["report"] as? String ?? "")

case "quit":
  _ = send(["cmd": "quit"])
  print("QUIT      asked our app to quit")

case "watch-front":
  // log the frontmost app at the start and at every change until killed:
  // a check that our app never took the focus. polled every 20 ms, and on
  // each activation notice
  var last = ""
  func check() {
    let app = NSWorkspace.shared.frontmostApplication
    let id = app.map { "\($0.bundleIdentifier ?? "?") pid \($0.processIdentifier) \($0.executableURL?.path ?? "")" } ?? "-"
    guard id != last else { return }
    last = id
    print(String(format: "%.3f ", Date().timeIntervalSince1970) + id + (app?.executableURL?.path == exePath ? "  <- OUR APP" : ""))
  }
  check()
  NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in check() }
  Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in check() }
  RunLoop.main.run()

case "time":
  let clock = ContinuousClock()
  let start = clock.now
  for _ in 0..<10 { _ = request(["cmd": "state"]) }
  print("one state read takes \((clock.now - start) / 10)")

default:
  die(2, "unknown command \(cmd); see apple/scripts/appstate")
}
