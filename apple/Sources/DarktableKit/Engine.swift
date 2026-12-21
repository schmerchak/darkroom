import CDTEngine

public struct EngineError: Error, CustomStringConvertible {
  public let description: String
}

/// darktable's core, started without a GUI. one per process
public final class Engine: Sendable {
  public init(root: String, configDirectory: String, library: String) throws {
    guard dte_init(root, configDirectory, library) == 0 else {
      throw EngineError(description: "darktable failed to start (root \(root))")
    }
  }

  /// import an image and open it for editing
  public func open(path: String) -> EditSession? {
    dte_session_open(path).map(EditSession.init)
  }
}

/// one image open for editing. setters may be called from any thread;
/// render() blocks and belongs on a worker
public final class EditSession: @unchecked Sendable {
  private let handle: OpaquePointer

  init(_ handle: OpaquePointer) { self.handle = handle }
  deinit { dte_session_close(handle) }

  public func setViewport(width: Int, height: Int) {
    dte_session_set_viewport(handle, Int32(width), Int32(height))
  }

  /// queue a value; it is applied at the start of the next render
  @discardableResult
  public func set(op: String, field: String, value: Float) -> Bool {
    dte_session_set_float(handle, op, field, value) == 0
  }

  public func get(op: String, field: String) -> Float? {
    var value: Float = 0
    return dte_session_get_float(handle, op, field, &value) == 0 ? value : nil
  }

  public func range(op: String, field: String) -> (min: Float, max: Float, default: Float)? {
    var lo: Float = 0, hi: Float = 0, def: Float = 0
    guard dte_session_float_range(handle, op, field, &lo, &hi, &def) == 0 else { return nil }
    return (lo, hi, def)
  }

  /// moves with every queued change
  public var generation: UInt64 { dte_session_generation(handle) }

  public func render() -> Frame? {
    dte_session_render(handle).map(Frame.init)
  }
}

/// float RGBA in extended linear sRGB, 1.0 at reference white. immutable
public final class Frame: @unchecked Sendable {
  private let handle: OpaquePointer
  public let width: Int
  public let height: Int
  public let generation: UInt64
  public let pixels: UnsafeBufferPointer<Float>

  init(_ handle: OpaquePointer) {
    self.handle = handle
    width = Int(dte_frame_width(handle))
    height = Int(dte_frame_height(handle))
    generation = dte_frame_generation(handle)
    pixels = UnsafeBufferPointer(start: dte_frame_pixels(handle), count: width * height * 4)
  }

  deinit { dte_frame_release(handle) }
}
