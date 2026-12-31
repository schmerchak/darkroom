import CDTEngine
import Foundation

public struct EngineError: Error, CustomStringConvertible {
  public let description: String
}

/// another process has the library open, which one at a time can
public struct LibraryInUse: Error, Equatable {
  /// the process darktable's lock names
  public let process: Int32?

  /// darktable locks data.db first, and lets go of it if library.db is locked
  init(configDirectory: String, library: String) {
    process = LibraryLock.files(configDirectory: configDirectory, library: library).lazy
      .compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }
      .compactMap { Int32($0.prefix { $0.isNumber }) }.first
  }
}

/// the files that keep a second process out of the library
enum LibraryLock {
  static func files(configDirectory: String, library: String) -> [String] { [configDirectory + "/data.db.lock", library + ".lock"] }

  /// after a crash another process can have the number in them, and darktable,
  /// which only asks whether that is alive, would not start. whoever wrote one
  /// started before it: one that names a later process, or none, is left over
  static func clear(configDirectory: String, library: String) {
    for file in files(configDirectory: configDirectory, library: library) where isLeftOver(file) { unlink(file) }
  }

  static func isLeftOver(_ file: String, now: Date = .now) -> Bool {
    guard let text = try? String(contentsOfFile: file, encoding: .utf8),
          let written = try? FileManager.default.attributesOfItem(atPath: file)[.modificationDate] as? Date else { return false }
    // it is empty for an instant while it is made
    guard let process = Int32(text.prefix { $0.isNumber }) else { return now.timeIntervalSince(written) > 10 }
    // one that is gone is darktable's to see
    guard let started = start(of: process) else { return false }
    return started.timeIntervalSince(written) > 2
  }

  private static func start(of process: Int32) -> Date? {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
    guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let time = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1e6)
  }
}

/// darktable's core, started without a GUI. one per process
public final class Engine: Sendable {
  /// start darktable: about 1.7 s. any thread once prepare has run on the
  /// main thread; without it this prepares itself, safely on the main
  /// thread only. one per process: a later call gets the running one
  public init(root: String, configDirectory: String, library: String) throws {
    LibraryLock.clear(configDirectory: configDirectory, library: library)
    switch dte_init(root, configDirectory, library) {
    case 0: break
    case 2: throw LibraryInUse(configDirectory: configDirectory, library: library)
    default: throw EngineError(description: "darktable failed to start (root \(root))")
    }
  }

  /// the part of darktable's startup that changes what other threads
  /// read, the environment and the C locale: on the main thread, before
  /// init. quick
  @MainActor public static func prepare(configDirectory: String) {
    dte_prepare(configDirectory)
  }

  /// import an image and open it for editing
  public func open(path: String) -> EditSession? {
    dte_session_open(path).map(EditSession.init)
  }

  /// a photo of the library, by its id: as the library has it, where a path
  /// has its sidecar read again and reaches no duplicate. from a worker
  public func open(photo: Int) -> EditSession? { dte_session_open_photo(Int32(photo)).map(EditSession.init) }

  /// decodes a photo that is likely to be opened next, so that opening it
  /// finds it in memory. from a worker
  @discardableResult
  public func prepare(photo: Int) -> Bool { dte_photo_prepare(Int32(photo)) != 0 }

  /// what prepare or an opening left in memory goes, once nothing uses it
  public func forget(photo: Int) { _ = dte_image_decoded(Int32(photo), 1) }

  /// the profiles darktable offers for export, in its menu's order
  public func outputProfiles() -> [ColorProfile] { decoded(dte_output_profiles_json()) ?? [] }

  /// the working profiles colorin offers, in its menu's order
  public func workProfiles() -> [ColorProfile] { decoded(dte_work_profiles_json()) ?? [] }
}

/// a text the engine made, copied and released
func engineData(_ text: UnsafeMutablePointer<CChar>?) -> Data? {
  guard let text else { return nil }
  defer { dte_free(text) }
  return Data(bytes: text, count: strlen(text))
}

/// JSON the engine made, decoded and released
func decoded<T: Decodable>(_ json: UnsafeMutablePointer<CChar>?) -> T? {
  engineData(json).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
}

/// an item of an edit's history, or of a pipe as it last took them from it:
/// a module, whether it is on, and darktable's hash of its params and
/// blending
public struct HistoryItem: Decodable, Equatable, Sendable {
  public let op: String
  public let instance: Int
  public let enabled: Bool
  public let hash: String
}

/// one image open for editing. setters may be called from any thread;
/// render() blocks and belongs on a worker
public final class EditSession: @unchecked Sendable {
  let handle: OpaquePointer

  init(_ handle: OpaquePointer) { self.handle = handle }
  deinit { dte_session_close(handle) }

  /// write the edit, queued changes included, to the library and the
  /// image's XMP sidecar, if they do not hold it yet. it waits for a
  /// render pass in progress; a pass does not wait while it writes. false
  /// if either could not be written: the next save tries again
  @discardableResult
  public func save() -> Bool { dte_session_save(handle) == 0 }

  /// save(), for what reads the library: true also if only the sidecar could
  /// not be written
  public func saveToLibrary() -> Bool { dte_session_save(handle) != 1 }

  /// the same of the edit at a checkpoint. true also of one that was let go:
  /// it is no edit any more
  public func saveToLibrary(at checkpoint: Checkpoint) -> Bool {
    checkpoint.session === self && dte_session_save_checkpoint(handle, checkpoint.id) != 1
  }

  /// its pipes' caches go, until it renders again: from a worker
  func freeCaches() { dte_session_free_caches(handle) }

  /// save the edit as it was at a checkpoint, not what changed since
  @discardableResult
  public func save(at checkpoint: Checkpoint) -> Bool {
    checkpoint.session === self && dte_session_save_checkpoint(handle, checkpoint.id) == 0
  }

  /// the photo without the user's edit, cropped and turned as this one is:
  /// to render beside it and look at only. nothing of it is ever saved.
  /// from a worker: it takes some 100 ms
  public func before() -> EditSession? { dte_session_before(handle).map(EditSession.init) }

  /// for a before(): crop and turn it as `session` stands now. true if that
  /// changed it. it waits for a pass of either
  @discardableResult
  public func followGeometry(of session: EditSession) -> Bool {
    dte_session_follow_geometry(handle, session.handle) != 0
  }

  public func setViewport(width: Int, height: Int) {
    dte_session_set_viewport(handle, Int32(width), Int32(height))
  }

  /// render the part of the image a canvas shows, at its scale (viewport
  /// pixels per image pixel), or the whole image fitted at fit. applied at
  /// the next pass; a later call replaces an earlier one not yet rendered
  public func setZoom(_ request: ZoomRequest) {
    switch request {
    case .fit: dte_session_set_zoom(handle, 0, 0.5, 0.5)
    case .region(let scale, let x, let y): dte_session_set_zoom(handle, Float(scale), Float(x), Float(y))
    }
  }

  /// render the same view at a fraction of the viewport's resolution, a
  /// quick draft while a setting is dragged; 1 for full resolution. the
  /// next render() applies it
  public func setDraft(_ fraction: Double) {
    dte_session_set_draft(handle, Float(fraction))
  }

  /// the bytes the full-resolution and draft pipes' caches hold, for
  /// diagnostics
  public var cacheBytes: (full: UInt64, draft: UInt64) {
    var full: UInt64 = 0, draft: UInt64 = 0
    dte_session_cache_bytes(handle, &full, &draft)
    return (full, draft)
  }

  /// each module of the full pipe, or the draft pipe, as it was last
  /// synchronized from the history. it waits for a pass in progress: for
  /// tests
  public func pipeState(draft: Bool) -> [HistoryItem] {
    decoded(dte_session_pipe_json(handle, draft ? 1 : 0)) ?? []
  }

  /// queue a value for a scalar params field (float, int, bool as 0/1,
  /// enum as its value) of a module's instance, its first by default; it
  /// is applied at the start of the next render
  @discardableResult
  public func set(op: String, instance: Int = 0, field: String, value: Double) -> Bool {
    store(op: op, instance: instance, field: field, value: value) != nil
  }

  /// set(), answering the value queued: held to the field's range, an
  /// integer rounded, a bool 0 or 1, as the field will hold it. nil if
  /// refused: no such field, NaN, or not one of an enum's values
  public func store(op: String, instance: Int = 0, field: String, value: Double) -> Double? {
    var value = value
    return dte_session_set_value(handle, op, Int32(instance), field, &value) == 0 ? value : nil
  }

  /// the field's value, a queued one if there is one
  public func get(op: String, instance: Int = 0, field: String) -> Double? {
    var value = 0.0
    return dte_session_get_value(handle, op, Int32(instance), field, &value) == 0 ? value : nil
  }

  /// queue a value for a text params field, such as colorout's ICC file
  /// name. false if the field is not text or the value does not fit
  @discardableResult
  public func setText(op: String, instance: Int = 0, field: String, value: String) -> Bool {
    dte_session_set_text(handle, op, Int32(instance), field, value) == 0
  }

  /// the text field's value, a queued one if there is one
  public func text(op: String, instance: Int = 0, field: String) -> String? {
    guard let text = dte_session_get_text(handle, op, Int32(instance), field) else { return nil }
    defer { dte_free(text) }
    return String(cString: text)
  }

  /// the input profiles colorin offers for this image, in its menu's
  /// order: the image's own first. it reads the image cache, so it
  /// belongs off the main thread
  public func inputProfiles() -> [ColorProfile] { decoded(dte_session_input_profiles_json(handle)) ?? [] }

  /// the image's white balance data, read at load. cheap, but it walks
  /// darktable's preset list: read it with the modules
  public func whiteBalance() -> WhiteBalance? {
    decoded(dte_session_white_balance_json(handle))
  }

  /// queue a profile for a slot, its type and file name as one edit
  @discardableResult
  public func setProfile(_ slot: ProfileSlot, _ profile: ColorProfile) -> Bool {
    batch {
      setText(op: slot.op, field: slot.fileField, value: profile.filename)
        && set(op: slot.op, field: slot.typeField, value: Double(profile.type))
    }
  }

  /// queue switching a module's instance on or off
  @discardableResult
  public func setEnabled(op: String, instance: Int = 0, _ enabled: Bool) -> Bool {
    dte_session_set_enabled(handle, op, Int32(instance), enabled ? 1 : 0) == 0
  }

  /// queue a new instance of a module, right after this one in the pipe,
  /// at the image's defaults or with this one's settings (duplicate). the
  /// module list shows it once applied: sync() then modules(). false for
  /// a module darktable keeps to one instance
  @discardableResult
  public func newInstance(op: String, instance: Int = 0, duplicate: Bool) -> Bool {
    dte_session_new_instance(handle, op, Int32(instance), duplicate ? 1 : 0) == 0
  }

  /// the instance newInstance() made last, for set(), setEnabled() and
  /// renameInstance(): to name it and set it in the batch that makes it
  public static let newest = Int(DTE_NEWEST_INSTANCE)

  /// queue removing an instance; false for a module's only one. removing
  /// instance 0 makes the next instance 0
  @discardableResult
  public func deleteInstance(op: String, instance: Int) -> Bool {
    dte_session_delete_instance(handle, op, Int32(instance)) == 0
  }

  /// queue naming an instance; an empty name gives back darktable's own
  @discardableResult
  public func renameInstance(op: String, instance: Int, name: String) -> Bool {
    dte_session_rename_instance(handle, op, Int32(instance), name) == 0
  }

  /// queue moving an instance past the module after it in the pipe
  /// (later) or before it, where darktable's rules allow
  @discardableResult
  public func moveInstance(op: String, instance: Int, later: Bool) -> Bool {
    dte_session_move_instance(handle, op, Int32(instance), later ? 1 : 0) == 0
  }

  /// apply what is queued, waiting for a render pass in progress: a
  /// module list read after it shows the instances queued before. it
  /// blocks up to a pass, so it belongs on a worker
  public func sync() { dte_session_sync(handle) }

  /// queue several changes as one edit: a render pass that starts
  /// meanwhile renders without any of them, and the next one with all
  public func batch<T>(_ body: () throws -> T) rethrows -> T {
    dte_session_hold(handle, 1)
    defer { dte_session_hold(handle, 0) }
    return try body()
  }

  /// the edit as it stands once what is queued so far is applied, for
  /// undo: restore(_:) brings its history back. queued in line with the
  /// changes, so it never waits for a render. released when no undo or
  /// redo holds it any more
  public final class Checkpoint: @unchecked Sendable {
    let id: UInt64
    // it outlives neither its session nor the session's checkpoints
    let session: EditSession

    init(_ session: EditSession) {
      self.session = session
      id = dte_session_checkpoint(session.handle)
    }

    deinit { dte_session_forget(session.handle, id) }
  }

  public func checkpoint() -> Checkpoint { Checkpoint(self) }

  /// queue going back to a checkpoint's edit, history and all: a save
  /// then writes the history the edit had there. what get(op:field:)
  /// reads follows once a pass, or a save, has applied it
  public func restore(_ checkpoint: Checkpoint) {
    guard checkpoint.session === self else { return }
    dte_session_restore(handle, checkpoint.id)
  }

  /// queue discarding the image's history, as darktable's history reset
  /// does: every module back to what the image starts with, its
  /// auto-applied presets included, one instance of each. what
  /// get(op:field:) and modules() read follows once it is applied (sync())
  @discardableResult
  public func discardHistory() -> Bool {
    dte_session_discard_history(handle) == 0
  }

  /// the edit leaves the image as it starts: as it opened unedited, or as
  /// discardHistory() left it. it follows what is applied (sync())
  public var atDefaults: Bool { dte_session_at_defaults(handle) != 0 }

  /// the history as applied, oldest first, up to its end
  public var history: [HistoryItem] {
    decoded(dte_session_history_json(handle)) ?? []
  }

  public func isEnabled(op: String, instance: Int = 0) -> Bool? {
    var enabled: Int32 = 0
    return dte_session_get_enabled(handle, op, Int32(instance), &enabled) == 0 ? enabled != 0 : nil
  }

  /// the size of the image a module is given, in full-resolution pixels,
  /// as the last render laid it out; nil before one. it renders nothing,
  /// but waits on the history lock a render holds now and then: call it
  /// from a worker
  public func moduleInputSize(op: String, instance: Int = 0) -> (width: Int, height: Int)? {
    var width: Int32 = 0, height: Int32 = 0
    guard dte_session_module_input_size(handle, op, Int32(instance), &width, &height) != 0 else { return nil }
    return (Int(width), Int(height))
  }

  /// the image as it enters a module, in the module's input color space,
  /// scaled to fit maxSize pixels: what darktable's color pickers sample.
  /// it renders a pipe of its own, about as long as a first render, so
  /// it belongs on a worker. it reads the edit as applied, not what is
  /// queued
  public func moduleInput(op: String, instance: Int = 0, maxSize: Int) -> PixelBuffer? {
    var width: Int32 = 0, height: Int32 = 0
    let pixels = dte_session_module_input(handle, op, Int32(instance), Int32(maxSize), &width, &height)
    return PixelBuffer(taking: pixels, width: width, height: height)
  }

  /// an area of the module's input, as moduleInput(op:maxSize:) renders
  /// it whole: `area` is in fractions of the image the window shows (the
  /// pipe's output), taken back through the modules from this one on.
  /// a small area is rendered at up to full resolution. nil if the area
  /// misses the image
  public func moduleInput(op: String, instance: Int = 0, area: CGRect, maxSize: Int) -> PixelBuffer? {
    var width: Int32 = 0, height: Int32 = 0
    let box: [Float] = [Float(area.minX), Float(area.minY), Float(area.maxX), Float(area.maxY)]
    let pixels = dte_session_module_input_area(handle, op, Int32(instance), box, Int32(maxSize), &width, &height)
    return PixelBuffer(taking: pixels, width: width, height: height)
  }

  /// rgb curve's middle gray compensation: values in the module's working
  /// RGB mapped to Lab lightness / 100 (compensate), as its nodes are
  /// stored while it is on, or back. it reads the working profile the
  /// module has now. nil without one
  public func middleGrey(op: String, instance: Int = 0, _ values: [Double], compensate: Bool) -> [Double]? {
    var v = values.map(Float.init)
    guard dte_session_middle_grey(handle, op, Int32(instance), &v, Int32(v.count), compensate ? 1 : 0) == 0
    else { return nil }
    return v.map(Double.init)
  }

  /// what kind of image this is: modules offer settings by it
  public var image: ImageTraits { ImageTraits(rawValue: dte_session_image_traits(handle)) }
  /// how the camera took it
  public var exposure: ExposureInfo {
    var iso: Float = 0, focalLength: Float = 0, aperture: Float = 0, shutter: Float = 0
    dte_session_exposure(handle, &iso, &focalLength, &aperture, &shutter)
    return ExposureInfo(iso: Double(iso), focalLength: Double(focalLength), aperture: Double(aperture),
                        shutter: Double(shutter))
  }
  /// the orientation the camera recorded, which the orientation module
  /// applies by default
  public var imageOrientation: Orientation { Orientation(rawValue: dte_session_image_orientation(handle)) }

  /// every module in pipeline order, with its editable parameters and
  /// their current values. never waits for a render pass
  public func modules() -> [ModuleInfo] {
    decoded(dte_session_modules_json(handle)) ?? []
  }

  /// moves with every queued change
  public var generation: UInt64 { dte_session_generation(handle) }

  /// the next pass renders from scratch, as after new data was installed
  public func reprocess() { dte_session_reprocess(handle) }

  /// crop mode: while on, frames show the image uncropped, as darktable's
  /// canvas does while crop has the focus, and carry the crop's box
  /// (Frame.crop). it writes no history and changes no setting; the next
  /// pass applies it. it never waits for a pass: any thread
  public func setCropEditing(_ on: Bool) { dte_session_set_crop_editing(handle, on ? 1 : 0) }

  /// of one that was left and is opened again: it shows the photo as one just
  /// opened does, whole and out of crop mode. the rest is set by its canvas and
  /// its render loop
  public func startOver() {
    setZoom(.fit)
    setCropEditing(false)
  }

  /// crop's params cx, cy, cw, ch for a box drawn in crop mode, in the
  /// coordinates of CropFrame.box, as darktable's crop GUI makes them when
  /// a drag ends (crop.c _commit_box): mapped back through the modules
  /// after crop, held to the ratio d:n (0 and 0 for none) and aligned to
  /// it. sets nothing. it takes the history lock: off the main thread
  public func cropParams(box: CGRect, ratio: (d: Int, n: Int)) -> [String: Double]? {
    let b = [Double(box.minX), Double(box.minY), Double(box.maxX), Double(box.maxY)]
    var p = [Double](repeating: 0, count: 4)
    guard dte_session_crop_params(handle, b, Int32(clamping: ratio.d), Int32(clamping: ratio.n), &p) != 0
    else { return nil }
    return ["cx": p[0], "cy": p[1], "cw": p[2], "ch": p[3]]
  }

  public func render() -> Frame? {
    dte_session_render(handle).map(Frame.init)
  }

  /// the geometry of the full-resolution pipe's last pass, as
  /// Frame.geometry names it; 0 before its first. cheap, any thread
  public var geometry: UInt64 { dte_session_geometry(handle) }

  /// where the sensor clipped, mapped onto the image as the full-resolution
  /// pipe last rendered it. it reads the raw and renders nothing, in tens
  /// of ms: call it from a worker. nil for an image that is not a 16-bit
  /// integer raw, before the first pass, or when the geometry changed
  /// meanwhile
  public func rawClipping() -> RawClippingMask? {
    var width: Int32 = 0, height: Int32 = 0
    var geometry: UInt64 = 0
    return dte_session_raw_clipping(handle, &width, &height, &geometry).map {
      RawClippingMask($0, width: Int(width), height: Int(height), geometry: geometry)
    }
  }
}

extension EditSession {
  /// the module's input histogram over the whole image, at every zoom, as
  /// renderHistograms() last collected it. nil before that, and while the
  /// module is off. it never waits for a pass; still, call it from a
  /// worker, as everything that crosses into the engine
  public func histogram(op: String, instance: Int = 0) -> CurveHistogram? {
    var bins = [UInt32](repeating: 0, count: 4 * CurveHistogram.binCount)
    let ok = bins.withUnsafeMutableBufferPointer {
      dte_session_histogram(handle, op, Int32(instance), $0.baseAddress) == 0
    }
    return ok ? CurveHistogram(bins: bins) : nil
  }

  /// moves whenever a histogram changes. lock-free, any thread
  public var histogramSerial: UInt64 { dte_session_histogram_serial(handle) }

  /// brings the histograms up to date with what render() applied: a small
  /// pass over the whole image on darktable's preview pipe, run only while
  /// a curve module is on, the edit changed since the last and no change
  /// waits for its frame. it runs beside render(), not under its lock:
  /// call it on a thread of its own once a frame is handed on. true if it
  /// rendered
  @discardableResult
  public func renderHistograms() -> Bool { dte_session_render_histograms(handle) != 0 }

  /// the whole image as edited, small, at every zoom: the frame of the
  /// pass renderHistograms() makes, which it brings up to date too. for
  /// measuring the image, not for the canvas. on renderHistograms()'s
  /// thread; nil before the first render()
  public func renderOverview() -> Frame? { dte_session_render_overview(handle).map(Frame.init) }
}

/// one byte per pixel of the image as the pipe outputs it, 255 where the
/// sensor clipped (EditSession.rawClipping()). immutable
public final class RawClippingMask: @unchecked Sendable {
  private let handle: UnsafeMutablePointer<UInt8>
  public let width: Int
  public let height: Int
  /// the frames it lines up with have this geometry
  public let geometry: UInt64
  public let pixels: UnsafeBufferPointer<UInt8>

  init(_ handle: UnsafeMutablePointer<UInt8>, width: Int, height: Int, geometry: UInt64) {
    self.handle = handle
    self.width = width
    self.height = height
    self.geometry = geometry
    pixels = UnsafeBufferPointer(start: handle, count: width * height)
  }

  deinit { dte_free(handle) }

  public subscript(x: Int, y: Int) -> Bool { pixels[y * width + x] != 0 }
}

/// float RGBA pixels, row by row
public struct PixelBuffer: Sendable {
  public let width: Int
  public let height: Int
  public let pixels: [Float]

  public init(width: Int, height: Int, pixels: [Float]) {
    precondition(pixels.count == width * height * 4)
    self.width = width
    self.height = height
    self.pixels = pixels
  }

  /// pixels the engine made, copied and released
  fileprivate init?(taking pixels: UnsafeMutablePointer<Float>?, width: Int32, height: Int32) {
    guard let pixels else { return nil }
    defer { dte_free(pixels) }
    let count = Int(width) * Int(height) * 4
    self.init(width: Int(width), height: Int(height), pixels: Array(UnsafeBufferPointer(start: pixels, count: count)))
  }
}

/// where crop lies in a frame rendered in crop mode, in image pixels at
/// full resolution, as FrameRegion's left and top are: crop's input and
/// the part it keeps, mapped through the modules after it
public struct CropFrame: Equatable, Sendable {
  /// the area the crop keeps
  public var box: CGRect
  /// the whole image it crops
  public var bounds: CGRect
  /// the picture's corners in it: a rotation leaves empty corners inside
  /// bounds (dte_frame_crop_image). bounds' corners without one
  public var image: [CGPoint]

  public init(box: CGRect, bounds: CGRect, image: [CGPoint]? = nil) {
    self.box = box
    self.bounds = bounds
    self.image = image ?? CropBox.corners(bounds)
  }
}

/// float RGBA in extended linear sRGB, 1.0 at reference white. immutable
public final class Frame: @unchecked Sendable {
  private let handle: OpaquePointer
  public let width: Int
  public let height: Int
  public let generation: UInt64
  /// names what it shows, at any size and region: two frames of a session
  /// with the same one show the same edit
  public let edit: UInt64
  /// rendered at a fraction of the resolution (EditSession.setDraft(_:)). a
  /// photo's first never is
  public let isDraft: Bool
  public let pixels: UnsafeBufferPointer<Float>
  /// where it lies in the image
  public let region: FrameRegion
  /// darktable's hash of the settings of the modules that move pixels:
  /// frames, and a RawClippingMask, with the same one map image points
  /// alike
  public let geometry: UInt64
  /// how its pass turned and mirrored the image
  public let orientation: Orientation
  /// where the crop lies in it, for a frame rendered in crop mode
  /// (EditSession.setCropEditing(_:)); nil otherwise
  public let crop: CropFrame?
  /// crop's input in full-resolution pixels, as the pass that made the
  /// frame laid it out: what crop's aspect ratios are fitted to. nil
  /// without crop
  public let cropInput: (width: Double, height: Double)?

  init(_ handle: OpaquePointer) {
    self.handle = handle
    width = Int(dte_frame_width(handle))
    height = Int(dte_frame_height(handle))
    generation = dte_frame_generation(handle)
    edit = dte_frame_edit(handle)
    isDraft = dte_frame_is_draft(handle) != 0
    geometry = dte_frame_geometry(handle)
    orientation = Orientation(rawValue: dte_frame_orientation(handle))
    var box = [Double](repeating: 0, count: 4), bounds = [Double](repeating: 0, count: 4)
    var image = [Double](repeating: 0, count: 8)
    crop = dte_frame_crop(handle, &box, &bounds) != 0
      ? CropFrame(box: CGRect(x: box[0], y: box[1], width: box[2] - box[0], height: box[3] - box[1]),
                  bounds: CGRect(x: bounds[0], y: bounds[1], width: bounds[2] - bounds[0],
                                 height: bounds[3] - bounds[1]),
                  image: dte_frame_crop_image(handle, &image) != 0
                    ? (0..<4).map { CGPoint(x: image[2 * $0], y: image[2 * $0 + 1]) } : nil)
      : nil
    var x: Int32 = 0, y: Int32 = 0, w: Int32 = 0, h: Int32 = 0
    cropInput = dte_frame_crop_input(handle, &w, &h) != 0 ? (Double(w), Double(h)) : nil
    var scale: Float = 0
    dte_frame_region(handle, &x, &y, &scale, &w, &h)
    var left = 0.0, top = 0.0
    dte_frame_origin(handle, &left, &top)
    region = FrameRegion(x: Int(x), y: Int(y), width: width, height: height, scale: Double(scale),
                         imageWidth: Int(w), imageHeight: Int(h), left: left, top: top)
    pixels = UnsafeBufferPointer(start: dte_frame_pixels(handle), count: width * height * 4)
  }

  deinit { dte_frame_release(handle) }
}

extension Engine {
  /// prepare on the main thread, then start darktable on a worker: the
  /// main thread stays free while it starts
  @MainActor
  public static func start(root: String, configDirectory: String, library: String) async throws -> Engine {
    prepare(configDirectory: configDirectory)
    return try await Task.detached(priority: .userInitiated) {
      try Engine(root: root, configDirectory: configDirectory, library: library)
    }.value
  }

  /// start OpenCL, blocking: seconds, longer on a first launch while its
  /// kernels compile. renders use the CPU until it returns. true if in use
  public func startOpenCL() -> Bool { dte_start_opencl() != 0 }

  /// startOpenCL() on a background thread
  public func startOpenCLAsync() async -> Bool {
    await Task.detached(priority: .userInitiated) { self.startOpenCL() }.value
  }

  /// open on a background thread: importing and loading a raw takes a while
  public func openAsync(path: String) async -> EditSession? {
    await Task.detached(priority: .userInitiated) { self.open(path: path) }.value
  }
}

/// a module of the pipe, as the engine describes it
public struct ModuleInfo: Decodable, Identifiable, Sendable, Hashable {
  public let op: String
  public let instance: Int
  /// darktable's name for it, lowercase
  public let name: String
  /// the instance's name: one given by hand (multiNameHandEdited), or
  /// darktable's own, its number or a preset's name
  public let multiName: String
  public let multiNameHandEdited: Bool
  /// its place in darktable's order
  public let iopOrder: Int
  /// darktable lets it have more than one instance
  public let canMultiInstance: Bool
  /// darktable's rules let it move past the module before it in the
  /// pipe, or after it
  public let canMoveEarlier: Bool
  public let canMoveLater: Bool
  public var enabled: Bool
  public let canDisable: Bool
  /// internal modules darktable never shows
  public let hidden: Bool
  public let deprecated: Bool
  public var fields: [ParamField]
  /// the elements of arrays of numbers, named "name[index]", such as
  /// negadoctor's per-channel film base. no generated control shows them:
  /// they are counted in otherFields, for hand-made controls to use
  public var arrayFields: [ParamField]
  /// text parameters: file names, labels
  public let textFields: [TextField]
  /// parameters with no generated control yet: curves, tables, structs
  public let otherFields: Int

  public var id: String { "\(op)#\(instance)" }

  /// each scalar's value, by name
  public var values: [String: Double] { Dictionary(fields.map { ($0.name, $0.value) }) { first, _ in first } }

  enum CodingKeys: String, CodingKey {
    case op, instance, name, enabled, hidden, deprecated, fields
    case multiName = "multi_name", multiNameHandEdited = "multi_name_hand_edited", iopOrder = "iop_order"
    case canMultiInstance = "can_new_instance", canMoveEarlier = "can_move_earlier", canMoveLater = "can_move_later"
    case canDisable = "can_disable", otherFields = "other_fields", textFields = "text_fields"
    case arrayFields = "array_fields"
  }
}

/// a text parameter: a char array in the module's params
public struct TextField: Decodable, Identifiable, Sendable, Hashable {
  public let name: String
  public let label: String
  public let value: String
  public let defaultValue: String

  public var id: String { name }

  enum CodingKeys: String, CodingKey {
    case name, label, value
    case defaultValue = "default"
  }
}

public struct ParamField: Decodable, Identifiable, Sendable, Hashable {
  public enum Kind: String, Decodable, Sendable { case float, int, toggle, choice }
  public struct Option: Decodable, Sendable, Hashable {
    public let value: Int
    public let label: String
    /// kept for old edits; darktable leaves it out of its menus
    public let legacy: Bool
  }

  public let name: String
  public let label: String
  public let kind: Kind
  public let min: Double?
  public let max: Double?
  public let defaultValue: Double
  public var value: Double
  public let options: [Option]

  public var id: String { name }

  /// `value` within the parameter's own limits
  public func held(_ value: Double) -> Double { Swift.min(Swift.max(value, min ?? value), max ?? value) }

  enum CodingKeys: String, CodingKey {
    case name, label, kind, min, max, value, options
    case defaultValue = "default"
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decode(String.self, forKey: .name)
    label = try c.decode(String.self, forKey: .label)
    kind = try c.decode(Kind.self, forKey: .kind)
    min = try c.decodeIfPresent(Double.self, forKey: .min)
    max = try c.decodeIfPresent(Double.self, forKey: .max)
    // null for one that is no number, which an old edit can have
    defaultValue = try c.decodeIfPresent(Double.self, forKey: .defaultValue) ?? 0
    value = try c.decodeIfPresent(Double.self, forKey: .value) ?? defaultValue
    options = try c.decodeIfPresent([Option].self, forKey: .options) ?? []
  }
}

public struct ImageTraits: OptionSet, Sendable, Hashable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  public static let raw = ImageTraits(rawValue: UInt32(DTE_IMAGE_RAW))
  public static let bayer = ImageTraits(rawValue: UInt32(DTE_IMAGE_BAYER))
  public static let xtrans = ImageTraits(rawValue: UInt32(DTE_IMAGE_XTRANS))
  public static let bayer4 = ImageTraits(rawValue: UInt32(DTE_IMAGE_BAYER4))
  public static let monochrome = ImageTraits(rawValue: UInt32(DTE_IMAGE_MONOCHROME))
  public static let sraw = ImageTraits(rawValue: UInt32(DTE_IMAGE_SRAW))
  /// a single-channel 16-bit integer raw, which exposure can measure
  public static let integerRaw = ImageTraits(rawValue: UInt32(DTE_IMAGE_INTEGER_RAW))
  /// the camera held exposure back to protect highlights
  public static let highlightPreservation = ImageTraits(rawValue: UInt32(DTE_IMAGE_HIGHLIGHT_PRESERVATION))
  /// by one whole EV or more
  public static let wholeEVHighlightPreservation =
    ImageTraits(rawValue: UInt32(DTE_IMAGE_WHOLE_EV_HIGHLIGHT_PRESERVATION))
  /// DNG gain maps rawprepare can apply as a flat field
  public static let dngGainMap = ImageTraits(rawValue: UInt32(DTE_IMAGE_DNG_GAIN_MAP))
  /// lens corrections embedded as DNG opcodes
  public static let dngLensCorrection = ImageTraits(rawValue: UInt32(DTE_IMAGE_DNG_LENS_CORRECTION))
  /// of which a distortion correction
  public static let dngWarp = ImageTraits(rawValue: UInt32(DTE_IMAGE_DNG_WARP))
  /// and a vignetting correction
  public static let dngVignette = ImageTraits(rawValue: UInt32(DTE_IMAGE_DNG_VIGNETTE))
}
