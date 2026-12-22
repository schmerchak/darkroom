extension BinaryFloatingPoint {
  /// an integer setting (a menu's choice, a count, a hash) read from its
  /// stored value, truncated as Int(_:) does. nil where Int(_:) traps: NaN,
  /// an infinity or past the type's range, which an edit written elsewhere
  /// or a setting derived from others can hold
  public func integer<T: FixedWidthInteger>(as _: T.Type = Int.self) -> T? {
    T(exactly: rounded(.towardZero))
  }
}
