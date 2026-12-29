import AppKit
import SwiftUI

/// what moves in the window by our doing, which with Reduce Motion is there at
/// once. a fade stays one: it has withAnimation itself
@MainActor
enum Motion {
  static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

@MainActor
func withMotion<Result>(_ animation: Animation = .default, _ body: () throws -> Result) rethrows -> Result {
  guard Motion.isReduced else { return try withAnimation(animation, body) }
  // told only that there is no animation, the system's inspector slides all the
  // same: it does not look at the setting
  var still = Transaction(animation: nil)
  still.disablesAnimations = true
  return try withTransaction(still, body)
}

extension View {
  /// the same for what a change of `value` moves
  func motion(value: some Equatable) -> some View { modifier(MovesWith(value: value)) }
}

private struct MovesWith<Value: Equatable>: ViewModifier {
  let value: Value
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View { content.animation(reduceMotion ? nil : .default, value: value) }
}
