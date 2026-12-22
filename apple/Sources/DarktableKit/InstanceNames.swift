import Foundation

/// how the inspector names a module's instances: "Exposure" for the
/// first, "Exposure 2", "Exposure 3" for the others in the order they were
/// made, or the name one was given. darktable numbers its own from 1
/// ("exposure 1") by multi_priority, which skips the numbers of deleted
/// instances; a rank does not
public enum InstanceNames {
  public struct Label: Equatable, Sendable {
    /// the instance's part: nil for a module's first or only instance, its
    /// rank, or the name it was given
    public let suffix: String?
    /// suffix is a name given by hand, which stands for the whole title
    public let named: Bool

    public init(suffix: String? = nil, named: Bool = false) {
      self.suffix = suffix
      self.named = named
    }

    /// as an undo step names it: "Exposure 2", or the name given
    public func title(_ module: String) -> String { text(DisplayText.title(module)) }
    /// as the inspector's header shows it: "Color balance RGB 2"
    public func sentence(_ module: String) -> String { text(DisplayText.sentence(module)) }
    /// what a search looks in: the name given and the module's
    public func searchable(_ module: String) -> String {
      named ? "\(suffix ?? "") \(module)" : sentence(module)
    }

    private func text(_ module: String) -> String {
      guard let suffix else { return module }
      return named ? suffix : "\(module) \(suffix)"
    }
  }

  /// every instance's label, by ModuleInfo.id
  public static func labels(of modules: [ModuleInfo]) -> [String: Label] {
    var instances: [String: [Int]] = [:]
    for m in modules { instances[m.op, default: []].append(m.instance) }
    var labels: [String: Label] = [:]
    for m in modules {
      let named = m.multiNameHandEdited && !m.multiName.isEmpty
      let rank = rank(of: m.instance, among: instances[m.op] ?? [])
      labels[m.id] = Label(suffix: named ? m.multiName : rank > 1 ? "\(rank)" : nil, named: named)
    }
    return labels
  }

  /// 1 for the first made, by multi_priority
  static func rank(of instance: Int, among instances: [Int]) -> Int {
    instances.filter { $0 < instance }.count + 1
  }
}
