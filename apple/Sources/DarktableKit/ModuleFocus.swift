/// the focused module, which the Module menu acts on: darktable's
/// (dt_iop_request_focus, develop/imageop.c:2884). opening a module, using
/// one of its settings or the keyboard focus on its header grants the
/// focus; closing it drops it, and so does the module leaving the list. it
/// stays on when the pointer or the keys go elsewhere
public struct ModuleFocus: Equatable, Sendable {
  /// the focused instance, ModuleInfo.id
  public private(set) var id: String?
  /// the header with the keyboard focus
  private var keys: String?

  public init(id: String? = nil) { self.id = id }

  /// a module opened or closed by its header, with `all` every listed one
  /// with it (imageop.c:3022-3042). one closed with the keys on its header
  /// keeps the focus: the Module menu then still acts on it
  public mutating func disclosed(_ module: String, open: Bool, all: Bool = false) {
    if open {
      id = module
    } else if (all || id == module) && (id == nil || id != keys) {
      id = nil
    }
  }

  /// a header's switch, reset or chevron got or lost the keyboard focus
  public mutating func keyboard(_ module: String, _ focused: Bool) {
    if focused {
      keys = module
      id = module
    } else if keys == module {
      keys = nil
    }
  }

  /// one of the module's own controls was used (bauhaus.c _request_focus)
  public mutating func edited(_ module: String, expanded: Set<String>) {
    if expanded.contains(module) { id = module }
  }

  /// the focused module left the list (modulegroups.c:1038-1043)
  public mutating func drop() { id = nil }

  /// an instance as another image has it
  public struct Candidate: Sendable {
    let id: String
    let op: String
    let instance: Int
    let enabled: Bool

    public init(id: String, op: String, instance: Int, enabled: Bool) {
      self.id = id
      self.op = op
      self.instance = instance
      self.enabled = enabled
    }
  }

  /// another image: the same module of it, while that is open. of several
  /// instances one that is on, then the lowest number (views/darkroom.c
  /// _find_focus_instance, 4034-4045)
  public mutating func imageOpened(_ modules: [Candidate], expanded: Set<String>) {
    guard let op = id?.prefix(while: { $0 != "#" }) else { return }
    let same = modules.filter { $0.op == op }.min {
      $0.enabled != $1.enabled ? $0.enabled : $0.instance < $1.instance
    }
    id = same.flatMap { expanded.contains($0.id) ? $0.id : nil }
  }
}
