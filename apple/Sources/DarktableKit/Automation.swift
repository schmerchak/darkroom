import Foundation

/// a JSON value, for the automation channel's commands and answers
public enum JSONValue: Sendable, Equatable, Codable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let b = try? c.decode(Bool.self) { self = .bool(b) }
    else if let n = try? c.decode(Double.self) { self = .number(n) }
    else if let s = try? c.decode(String.self) { self = .string(s) }
    else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
    else { self = .object(try c.decode([String: JSONValue].self)) }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case .bool(let b): try c.encode(b)
    case .number(let n): try c.encode(n)
    case .string(let s): try c.encode(s)
    case .array(let a): try c.encode(a)
    case .object(let o): try c.encode(o)
    }
  }

  public static func parse(_ text: String) -> JSONValue? {
    try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
  }

  /// on one line, keys sorted
  public var text: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? "null"
  }

  public var object: [String: JSONValue]? { if case .object(let o) = self { o } else { nil } }
  public var string: String? { if case .string(let s) = self { s } else { nil } }
  public var number: Double? { if case .number(let n) = self { n } else { nil } }
  public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
  public var array: [JSONValue]? { if case .array(let a) = self { a } else { nil } }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByFloatLiteral,
  ExpressibleByIntegerLiteral {
  public init(stringLiteral value: String) { self = .string(value) }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(floatLiteral value: Double) { self = .number(value) }
  public init(integerLiteral value: Int) { self = .number(Double(value)) }
}

/// a command: {"cmd": "<name>", ...its arguments}
public struct AutomationRequest: Sendable {
  public let command: String
  public let arguments: [String: JSONValue]

  public init?(_ line: String) {
    guard var object = JSONValue.parse(line)?.object, let command = object.removeValue(forKey: "cmd")?.string
    else { return nil }
    self.command = command
    arguments = object
  }

  public func string(_ key: String) -> String? { arguments[key]?.string }
  public func number(_ key: String) -> Double? { arguments[key]?.number }
  public func bool(_ key: String) -> Bool? { arguments[key]?.bool }

  // numbers come from a script: a huge or negative one must not trap
  // where an Int or a Duration is made of it

  /// an index, truncated as Int(_:) does, one past Int held to it (no
  /// list has such an index); nil if missing
  public func index(_ key: String) -> Int? {
    guard let n = number(key), !n.isNaN else { return nil }
    return n.integer(as: Int.self) ?? (n > 0 ? Int.max : Int.min)
  }

  /// a count of events or clicks, held to 1...limit; `default` if missing
  public func count(_ key: String, default value: Int, limit: Int) -> Int {
    guard let n = number(key), !n.isNaN else { return value }
    return Int(min(max(n, 1), Double(limit)).rounded(.towardZero))
  }

  /// a time in seconds, held to 0...limit (an hour by default); `default`
  /// if missing
  public func seconds(_ key: String, default value: Double, limit: Double = 3600) -> Double {
    guard let n = number(key), !n.isNaN else { return value }
    return min(max(n, 0), limit)
  }
}

/// an answer: {"ok": true, ...} or {"ok": false, "error": "..."}
public enum AutomationResponse: Sendable {
  case success([String: JSONValue])
  case failure(String, [String: JSONValue] = [:])

  var line: String {
    switch self {
    case .success(var o):
      o["ok"] = true
      return JSONValue.object(o).text
    case .failure(let why, var o):
      o["ok"] = false
      o["error"] = .string(why)
      return JSONValue.object(o).text
    }
  }
}

/// a channel test scripts drive the app through, so that they need neither
/// the screen nor the keyboard focus. off unless DARKROOM_AUTOMATION names
/// a socket; it listens on that unix socket only, never on the network, in
/// a directory only its user can enter, and answers its user only. one
/// JSON command per line, one JSON answer per line
public final class AutomationChannel: @unchecked Sendable {
  public typealias Handler = @Sendable (AutomationRequest) async -> AutomationResponse

  public enum Failure: Error, CustomStringConvertible {
    case unsafeDirectory(String)
    case unsafePath(String)
    case socket(String)

    public var description: String {
      switch self {
      case .unsafeDirectory(let why), .unsafePath(let why), .socket(let why): why
      }
    }
  }

  /// the socket asked for, or nil: the channel is off
  public static func socketPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
    guard let path = environment["DARKROOM_AUTOMATION"], path.hasPrefix("/") else { return nil }
    return path
  }

  public let path: String
  private let handler: Handler
  private let fd: Int32
  private let lock = NSLock()
  private var stopped = false
  private var connections: Set<Int32> = []

  /// listen at `path`. its directory is made if missing, as the user's
  /// alone; an existing one must be a directory (not a link) of this user
  /// that no one else can enter. a socket left at `path` is replaced; any
  /// other file there is refused
  public init(path: String, handler: @escaping Handler) throws {
    self.path = path
    self.handler = handler
    let dir = (path as NSString).deletingLastPathComponent
    var st = stat()
    if lstat(dir, &st) != 0 {
      guard errno == ENOENT, mkdir(dir, 0o700) == 0 else {
        throw Failure.unsafeDirectory("cannot make \(dir): \(String(cString: strerror(errno)))")
      }
      guard lstat(dir, &st) == 0 else { throw Failure.unsafeDirectory("\(dir) vanished") }
    }
    guard st.st_mode & S_IFMT == S_IFDIR else { throw Failure.unsafeDirectory("\(dir) is not a directory") }
    guard st.st_uid == getuid() else { throw Failure.unsafeDirectory("\(dir) belongs to another user") }
    guard st.st_mode & 0o077 == 0 else {
      throw Failure.unsafeDirectory("\(dir) is open to others (mode \(String(st.st_mode & 0o777, radix: 8))); it must be 700")
    }
    if lstat(path, &st) == 0 {
      guard st.st_mode & S_IFMT == S_IFSOCK, st.st_uid == getuid() else {
        throw Failure.unsafePath("\(path) exists and is not our socket")
      }
      unlink(path)
    }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard bytes.count < capacity else { throw Failure.unsafePath("\(path) is longer than \(capacity - 1) bytes") }
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      buffer.copyBytes(from: bytes)
      buffer[bytes.count] = 0
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure.socket("socket: \(String(cString: strerror(errno)))") }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    // the directory keeps others out already. not by umask(), which is the
    // whole process's: files other threads made meanwhile were the owner's alone
    guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
      let why = String(cString: strerror(errno))
      close(fd)
      throw Failure.socket("bind \(path): \(why)")
    }
    self.fd = fd
    let thread = Thread { [self] in acceptLoop() }
    thread.name = "automation channel"
    thread.start()
  }

  /// stop listening and remove the socket
  public func stop() {
    stopListening()
    unlink(path)
  }

  /// stop listening, leaving the socket file as a crash would
  func stopListening() {
    lock.withLock {
      // the accept loop sees this within its poll and closes the listener
      stopped = true
      // while they are held open: once closed, a number may be another file's
      for c in connections { shutdown(c, SHUT_RDWR) }
    }
  }

  private var isStopped: Bool { lock.withLock { stopped } }

  private func acceptLoop() {
    defer { close(fd) }
    while !isStopped {
      var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      guard poll(&ready, 1, 100) > 0 else { continue }
      let c = accept(fd, nil, nil)
      guard c >= 0 else {
        // the client has gone, or no more files can be open for now
        if errno != EINTR { usleep(10_000) }
        continue
      }
      // only this user's processes: the directory keeps others out, and
      // this holds if it is ever loosened
      var uid = uid_t(), gid = gid_t()
      guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else {
        close(c)
        continue
      }
      var on: Int32 = 1
      setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
      let isServed = lock.withLock {
        if !stopped { connections.insert(c) }
        return !stopped
      }
      guard isServed else {
        close(c)
        return
      }
      let thread = Thread { [self] in serve(c) }
      thread.name = "automation connection"
      thread.start()
    }
  }

  /// a command at a time, each answered before the next is read
  private func serve(_ c: Int32) {
    defer {
      lock.withLock { _ = connections.remove(c) }
      close(c)
    }
    var pending = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
      while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
        let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
        pending.removeSubrange(pending.startIndex...newline)
        guard reply(to: line, on: c) else { return }
      }
      // a command is short; a megabyte without a newline is not one
      guard pending.count < 1 << 20 else { return }
      let n = read(c, &buffer, buffer.count)
      if n <= 0 {
        // a last command without its newline
        let rest = String(decoding: pending, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if n == 0, !rest.isEmpty { _ = reply(to: rest, on: c) }
        return
      }
      pending.append(contentsOf: buffer[0..<n])
    }
  }

  private func reply(to line: String, on c: Int32) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return true }
    let response: AutomationResponse
    if let request = AutomationRequest(trimmed) {
      // this thread waits; the handler runs where it likes, the main
      // actor's work included, which never waits for this thread
      let done = DispatchSemaphore(value: 0)
      let box = ResponseBox()
      let handler = handler
      Task {
        box.value = await handler(request)
        done.signal()
      }
      done.wait()
      response = box.value ?? .failure("no answer")
    } else {
      response = .failure(#"not a command: send {"cmd": "<name>", ...} as one line of JSON"#)
    }
    let data = Array((response.line + "\n").utf8)
    var sent = 0
    while sent < data.count {
      let n = data[sent...].withUnsafeBytes { write(c, $0.baseAddress, $0.count) }
      guard n > 0 else { return false }
      sent += n
    }
    return true
  }

  /// send lines to the channel at `path` and read the answers until it has
  /// one per line sent: for tests and scripts
  public static func send(_ lines: String, to path: String) throws -> String {
    let c = socket(AF_UNIX, SOCK_STREAM, 0)
    guard c >= 0 else { throw Failure.socket("socket") }
    defer { close(c) }
    var on: Int32 = 1
    setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.unsafePath(path) }
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      buffer.copyBytes(from: bytes)
      buffer[bytes.count] = 0
    }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(c, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else { throw Failure.socket("connect \(path): \(String(cString: strerror(errno)))") }
    let expected = lines.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    let out = Array((lines + "\n").utf8)
    var sent = 0
    while sent < out.count {
      let n = out[sent...].withUnsafeBytes { write(c, $0.baseAddress, $0.count) }
      guard n > 0 else { throw Failure.socket("write") }
      sent += n
    }
    var answer = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while answer.filter({ $0 == UInt8(ascii: "\n") }).count < expected {
      let n = read(c, &buffer, buffer.count)
      guard n > 0 else { break }
      answer.append(contentsOf: buffer[0..<n])
    }
    return String(decoding: answer, as: UTF8.self).trimmingCharacters(in: .newlines)
  }
}

private final class ResponseBox: @unchecked Sendable {
  var value: AutomationResponse?
}
